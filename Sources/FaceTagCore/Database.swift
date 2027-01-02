import Foundation
import SQLite3

public struct DBError: Error, CustomStringConvertible { public let description: String; public init(description: String) { self.description = description } }
public enum SQLValue { case int(Int64), real(Double), text(String), blob(Data), null }

/// Small SQLite wrapper. Calls are serialised; give long jobs their own instance.
public final class Database: @unchecked Sendable {
    private var handle: OpaquePointer?
    private let lock = NSRecursiveLock()
    private var cache: [String: OpaquePointer] = [:]
    public let path: String
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public init(path: String) throws {
        self.path = path
        try FileManager.default.createDirectory(at: URL(fileURLWithPath: path).deletingLastPathComponent(), withIntermediateDirectories: true)
        guard sqlite3_open(path, &handle) == SQLITE_OK else { throw DBError(description: "cannot open \(path)") }
        sqlite3_busy_timeout(handle, 5000)
        try run("PRAGMA journal_mode=WAL"); try run("PRAGMA foreign_keys=ON")
        try migrate()
    }
    deinit { cache.values.forEach { sqlite3_finalize($0) }; sqlite3_close_v2(handle) }

    private func failure() -> DBError { DBError(description: String(cString: sqlite3_errmsg(handle))) }

    @discardableResult
    public func run(_ sql: String, _ args: [SQLValue] = []) throws -> [[SQLValue]] {
        lock.lock(); defer { lock.unlock() }
        var st = cache.removeValue(forKey: sql)      // removed while in use, so nested use is safe
        if st == nil, sqlite3_prepare_v2(handle, sql, -1, &st, nil) != SQLITE_OK { throw failure() }
        defer { sqlite3_reset(st); sqlite3_clear_bindings(st); if cache[sql] == nil, cache.count < 100 { cache[sql] = st } else { sqlite3_finalize(st) } }
        for (i, a) in args.enumerated() {
            let n = Int32(i + 1)
            switch a {
            case .int(let v): sqlite3_bind_int64(st, n, v)
            case .real(let v): sqlite3_bind_double(st, n, v)
            case .text(let v): sqlite3_bind_text(st, n, v, -1, Self.transient)
            case .blob(let v): if v.isEmpty { sqlite3_bind_zeroblob(st, n, 0) } else { _ = v.withUnsafeBytes { sqlite3_bind_blob(st, n, $0.baseAddress, Int32(v.count), Self.transient) } }
            case .null: sqlite3_bind_null(st, n)
            }
        }
        var rows: [[SQLValue]] = []
        while true {
            let rc = sqlite3_step(st)
            if rc == SQLITE_DONE { return rows }
            guard rc == SQLITE_ROW else { throw failure() }
            rows.append((0..<sqlite3_column_count(st)).map { c in
                switch sqlite3_column_type(st, c) {
                case SQLITE_INTEGER: return .int(sqlite3_column_int64(st, c))
                case SQLITE_FLOAT: return .real(sqlite3_column_double(st, c))
                case SQLITE_TEXT: return .text(String(cString: sqlite3_column_text(st, c)))
                case SQLITE_BLOB: return .blob(sqlite3_column_blob(st, c).map { Data(bytes: $0, count: Int(sqlite3_column_bytes(st, c))) } ?? Data())
                default: return .null
                }
            })
        }
    }

    public func int(_ sql: String, _ args: [SQLValue] = []) throws -> Int64 {
        if case .int(let v)? = try run(sql, args).first?.first { return v }; return 0
    }
    /// A number no row of this table ever had, so undo can never reach a newer row by mistake.
    func nextID(_ table: String) throws -> Int64 { try int("SELECT max(coalesce((SELECT max(id) FROM \(table)),0),coalesce((SELECT last FROM counter WHERE name=?),0))+1", [.text(table)]) }
    public var lastID: Int64 { sqlite3_last_insert_rowid(handle) }

    public func transaction(_ body: () throws -> Void) throws {
        lock.lock(); defer { lock.unlock() }
        if sqlite3_get_autocommit(handle) == 0 { return try body() }      // already inside one
        try run("BEGIN IMMEDIATE")
        do { try body(); try run("COMMIT") } catch { _ = try? run("ROLLBACK"); throw error }
    }

    private func migrate() throws {
        if try int("PRAGMA user_version") < 1 { try transaction {
            try run("CREATE TABLE library_root(id INTEGER PRIMARY KEY, path TEXT NOT NULL UNIQUE)")
            try run("""
                CREATE TABLE photo(id INTEGER PRIMARY KEY, root_id INTEGER NOT NULL REFERENCES library_root(id) ON DELETE CASCADE,
                rel_path TEXT NOT NULL, stem TEXT NOT NULL, size INTEGER NOT NULL, mtime REAL NOT NULL,
                status TEXT NOT NULL DEFAULT 'pending' CHECK(status IN('pending','done','error')),
                missing INTEGER NOT NULL DEFAULT 0, model TEXT, error TEXT, UNIQUE(root_id, rel_path))
                """)
            try run("CREATE INDEX photo_status ON photo(root_id, status)")
            try run("CREATE INDEX photo_stem ON photo(root_id, stem)")
            try run("CREATE TABLE person(id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE)")
            try run("""
                CREATE TABLE face(id INTEGER PRIMARY KEY, photo_id INTEGER NOT NULL REFERENCES photo(id) ON DELETE CASCADE,
                x REAL, y REAL, w REAL, h REAL, quality REAL, model TEXT NOT NULL, embedding BLOB NOT NULL, thumb BLOB,
                person_id INTEGER REFERENCES person(id) ON DELETE SET NULL, confirmed INTEGER NOT NULL DEFAULT 0)
                """)
            try run("CREATE INDEX face_photo ON face(photo_id)")
            try run("CREATE INDEX face_person ON face(person_id)")
            try run("CREATE TABLE face_rejection(face_id INTEGER REFERENCES face(id) ON DELETE CASCADE, person_id INTEGER REFERENCES person(id) ON DELETE CASCADE, PRIMARY KEY(face_id, person_id))")
            try run("PRAGMA user_version=1")
        } }
        if try int("PRAGMA user_version") < 2 { try transaction {
            for c in ["width INTEGER NOT NULL DEFAULT 0", "height INTEGER NOT NULL DEFAULT 0", "orientation INTEGER NOT NULL DEFAULT 1"] { try run("ALTER TABLE photo ADD COLUMN \(c)") }
            for c in ["cluster_id INTEGER", "locked INTEGER NOT NULL DEFAULT 0", "ignored INTEGER NOT NULL DEFAULT 0", "manual INTEGER NOT NULL DEFAULT 0",
                      "exemplar INTEGER NOT NULL DEFAULT 1", "suggested_id INTEGER REFERENCES person(id) ON DELETE SET NULL", "score REAL", "fit REAL"] { try run("ALTER TABLE face ADD COLUMN \(c)") }
            try run("CREATE INDEX face_cluster ON face(cluster_id)")
            for c in ["in_c1 INTEGER NOT NULL DEFAULT 0", "pairs INTEGER NOT NULL DEFAULT 0"] { try run("ALTER TABLE library_root ADD COLUMN \(c)") }
            try run("CREATE TABLE photo_person(photo_id INTEGER NOT NULL REFERENCES photo(id) ON DELETE CASCADE, person_id INTEGER NOT NULL REFERENCES person(id) ON DELETE CASCADE, PRIMARY KEY(photo_id, person_id))")
            try run("CREATE TABLE sidecar(root_id INTEGER NOT NULL REFERENCES library_root(id) ON DELETE CASCADE, rel_path TEXT NOT NULL, managed TEXT NOT NULL, PRIMARY KEY(root_id, rel_path))")
            try run("CREATE TABLE run(id INTEGER PRIMARY KEY, kind TEXT NOT NULL, root_id INTEGER, started REAL NOT NULL, ended REAL, status TEXT NOT NULL, report TEXT NOT NULL)")
            try run("""
                CREATE TABLE xmp_txn(id INTEGER PRIMARY KEY, run_id INTEGER NOT NULL, root_id INTEGER NOT NULL, rel_path TEXT NOT NULL, staging TEXT NOT NULL,
                state TEXT NOT NULL, hash_before TEXT, hash_after TEXT NOT NULL, backup TEXT, copy TEXT NOT NULL, managed_before TEXT NOT NULL, managed_after TEXT NOT NULL, time REAL NOT NULL)
                """)
            try run("CREATE TABLE action(id INTEGER PRIMARY KEY, kind TEXT NOT NULL, faces INTEGER NOT NULL, time REAL NOT NULL)")
            try run("PRAGMA user_version=2")
        } }
        if try int("PRAGMA user_version") < 3 { try transaction {
            // look: tiny grey copy of the photo, to notice a different photo under the same name. held: names wait for the user.
            for c in ["look BLOB", "held INTEGER NOT NULL DEFAULT 0"] { try run("ALTER TABLE photo ADD COLUMN \(c)") }
            try run("ALTER TABLE face ADD COLUMN stale INTEGER NOT NULL DEFAULT 0")          // decided on the photo that was replaced
            try run("ALTER TABLE sidecar ADD COLUMN hash TEXT")                                // the file as FaceTag last left it
            try run("UPDATE sidecar SET hash=(SELECT hash_after FROM xmp_txn t WHERE t.root_id=sidecar.root_id AND t.rel_path=sidecar.rel_path AND t.state='done' ORDER BY t.id DESC LIMIT 1)")
            for c in ["target TEXT", "undo_stage TEXT"] { try run("ALTER TABLE xmp_txn ADD COLUMN \(c)") }
            try run("CREATE TABLE counter(name TEXT PRIMARY KEY, last INTEGER NOT NULL)")
            for t in ["person", "face"] {
                try run("INSERT INTO counter VALUES('\(t)',0)")
                try run("CREATE TRIGGER \(t)_gone AFTER DELETE ON \(t) BEGIN UPDATE counter SET last=max(last,old.id) WHERE name='\(t)'; END")
            }
            try run("PRAGMA user_version=3")
        } }
        if try int("PRAGMA user_version") < 4 { try transaction {
            try run("ALTER TABLE library_root ADD COLUMN removed INTEGER NOT NULL DEFAULT 0")   // out of the list; its named faces still teach
            try run("PRAGMA user_version=4")
        } }
        if try int("PRAGMA user_version") < 5 { try transaction {
            try run("ALTER TABLE photo ADD COLUMN mark TEXT")                                   // which file this was, see Scanner.mark
            // exchanged: 0 the staging file is still FaceTag's own, 1 an exchange may have put somebody else's file there, 2 not known (older version)
            try run("ALTER TABLE xmp_txn ADD COLUMN exchanged INTEGER NOT NULL DEFAULT 0"); try run("UPDATE xmp_txn SET exchanged=2")
            try run("PRAGMA user_version=5")
        } }
        if try int("PRAGMA user_version") < 6 { try transaction {
            // Before 0.7.1 these could be read from a tiny embedded thumbnail. The next scan reads them again; names stay in use.
            try run("UPDATE photo SET model='' WHERE status='done' AND lower(rel_path) NOT LIKE '%.nef' AND lower(rel_path) NOT LIKE '%.dng'")
            try run("PRAGMA user_version=6")
        } }
        if try int("PRAGMA user_version") < 7 { try transaction {
            try run("ALTER TABLE photo ADD COLUMN closer INTEGER NOT NULL DEFAULT 0")           // 1: also searched thoroughly for faces
            try run("PRAGMA user_version=7")
        } }
        if try int("PRAGMA user_version") < 8 { try transaction {
            try run("ALTER TABLE photo ADD COLUMN names TEXT")                                  // the names in its .xmp file when that was last read
            try run("PRAGMA user_version=8")
        } }
        if try int("PRAGMA user_version") < 9 { try transaction {
            // Stars given in FaceTag, and what Capture One's session and the .xmp file said then. See Stars.
            for c in ["stars INTEGER", "stars_c1 TEXT", "stars_file TEXT"] { try run("ALTER TABLE photo ADD COLUMN \(c)") }
            try run("PRAGMA user_version=9")
        } }
        if try int("PRAGMA user_version") < 10 { try transaction {
            // 1: the user took all names off this photo. Older names, from another folder or from FaceTag's own .xmp file, stay away.
            try run("ALTER TABLE photo ADD COLUMN cleared INTEGER NOT NULL DEFAULT 0")
            try run("PRAGMA user_version=10")
        } }
        if try int("PRAGMA user_version") < 11 { try transaction {
            // The names put on (added 1) or taken off (0) a photo and not written to its .xmp file yet. Triggers keep it, however the change is made.
            // Nothing is kept about what was written.
            try run("CREATE TABLE unsaved(photo_id INTEGER NOT NULL REFERENCES photo(id) ON DELETE CASCADE, name TEXT NOT NULL, added INTEGER NOT NULL, PRIMARY KEY(photo_id, name))")
            try run("CREATE TRIGGER unsaved_face_new AFTER INSERT ON face WHEN NEW.confirmed=1 AND NEW.person_id IS NOT NULL BEGIN DELETE FROM unsaved WHERE photo_id=NEW.photo_id AND name=(SELECT name FROM person WHERE id=NEW.person_id); INSERT INTO unsaved SELECT NEW.photo_id,name,1 FROM person WHERE id=NEW.person_id; END")
            try run("CREATE TRIGGER unsaved_face_left AFTER UPDATE OF person_id,confirmed ON face WHEN OLD.confirmed=1 AND OLD.person_id IS NOT NULL AND (NEW.confirmed=0 OR NEW.person_id IS NOT OLD.person_id) BEGIN DELETE FROM unsaved WHERE photo_id=OLD.photo_id AND name=(SELECT name FROM person WHERE id=OLD.person_id) AND NOT EXISTS(SELECT 1 FROM face WHERE photo_id=OLD.photo_id AND person_id=OLD.person_id AND confirmed=1) AND NOT EXISTS(SELECT 1 FROM photo_person WHERE photo_id=OLD.photo_id AND person_id=OLD.person_id); INSERT INTO unsaved SELECT OLD.photo_id,name,0 FROM person WHERE id=OLD.person_id AND EXISTS(SELECT 1 FROM photo WHERE id=OLD.photo_id) AND NOT EXISTS(SELECT 1 FROM face WHERE photo_id=OLD.photo_id AND person_id=OLD.person_id AND confirmed=1) AND NOT EXISTS(SELECT 1 FROM photo_person WHERE photo_id=OLD.photo_id AND person_id=OLD.person_id); END")
            try run("CREATE TRIGGER unsaved_face_named AFTER UPDATE OF person_id,confirmed ON face WHEN NEW.confirmed=1 AND NEW.person_id IS NOT NULL AND (OLD.confirmed=0 OR NEW.person_id IS NOT OLD.person_id) BEGIN DELETE FROM unsaved WHERE photo_id=NEW.photo_id AND name=(SELECT name FROM person WHERE id=NEW.person_id); INSERT INTO unsaved SELECT NEW.photo_id,name,1 FROM person WHERE id=NEW.person_id; END")
            try run("CREATE TRIGGER unsaved_face_gone AFTER DELETE ON face WHEN OLD.confirmed=1 AND OLD.person_id IS NOT NULL BEGIN DELETE FROM unsaved WHERE photo_id=OLD.photo_id AND name=(SELECT name FROM person WHERE id=OLD.person_id) AND NOT EXISTS(SELECT 1 FROM face WHERE photo_id=OLD.photo_id AND person_id=OLD.person_id AND confirmed=1) AND NOT EXISTS(SELECT 1 FROM photo_person WHERE photo_id=OLD.photo_id AND person_id=OLD.person_id); INSERT INTO unsaved SELECT OLD.photo_id,name,0 FROM person WHERE id=OLD.person_id AND EXISTS(SELECT 1 FROM photo WHERE id=OLD.photo_id) AND NOT EXISTS(SELECT 1 FROM face WHERE photo_id=OLD.photo_id AND person_id=OLD.person_id AND confirmed=1) AND NOT EXISTS(SELECT 1 FROM photo_person WHERE photo_id=OLD.photo_id AND person_id=OLD.person_id); END")
            try run("CREATE TRIGGER unsaved_tag_new AFTER INSERT ON photo_person BEGIN DELETE FROM unsaved WHERE photo_id=NEW.photo_id AND name=(SELECT name FROM person WHERE id=NEW.person_id); INSERT INTO unsaved SELECT NEW.photo_id,name,1 FROM person WHERE id=NEW.person_id; END")
            try run("CREATE TRIGGER unsaved_tag_gone AFTER DELETE ON photo_person BEGIN DELETE FROM unsaved WHERE photo_id=OLD.photo_id AND name=(SELECT name FROM person WHERE id=OLD.person_id) AND NOT EXISTS(SELECT 1 FROM face WHERE photo_id=OLD.photo_id AND person_id=OLD.person_id AND confirmed=1) AND NOT EXISTS(SELECT 1 FROM photo_person WHERE photo_id=OLD.photo_id AND person_id=OLD.person_id); INSERT INTO unsaved SELECT OLD.photo_id,name,0 FROM person WHERE id=OLD.person_id AND EXISTS(SELECT 1 FROM photo WHERE id=OLD.photo_id) AND NOT EXISTS(SELECT 1 FROM face WHERE photo_id=OLD.photo_id AND person_id=OLD.person_id AND confirmed=1) AND NOT EXISTS(SELECT 1 FROM photo_person WHERE photo_id=OLD.photo_id AND person_id=OLD.person_id); END")
            try run("CREATE TRIGGER unsaved_renamed AFTER UPDATE OF name ON person WHEN OLD.name<>NEW.name BEGIN DELETE FROM unsaved WHERE name IN (OLD.name,NEW.name) AND photo_id IN (SELECT photo_id FROM face WHERE person_id=OLD.id AND confirmed=1 UNION SELECT photo_id FROM photo_person WHERE person_id=OLD.id); INSERT INTO unsaved SELECT id,OLD.name,0 FROM photo WHERE id IN (SELECT photo_id FROM face WHERE person_id=OLD.id AND confirmed=1 UNION SELECT photo_id FROM photo_person WHERE person_id=OLD.id); INSERT INTO unsaved SELECT id,NEW.name,1 FROM photo WHERE id IN (SELECT photo_id FROM face WHERE person_id=OLD.id AND confirmed=1 UNION SELECT photo_id FROM photo_person WHERE person_id=OLD.id); END")
            try run("CREATE TRIGGER unsaved_person_gone BEFORE DELETE ON person BEGIN DELETE FROM unsaved WHERE name=OLD.name AND photo_id IN (SELECT photo_id FROM face WHERE person_id=OLD.id AND confirmed=1 UNION SELECT photo_id FROM photo_person WHERE person_id=OLD.id); INSERT INTO unsaved SELECT id,OLD.name,0 FROM photo WHERE id IN (SELECT photo_id FROM face WHERE person_id=OLD.id AND confirmed=1 UNION SELECT photo_id FROM photo_person WHERE person_id=OLD.id); END")
            // Names from before: written or not, the .xmp files will tell.
            try run("INSERT OR IGNORE INTO unsaved SELECT f.photo_id,n.name,1 FROM face f JOIN person n ON n.id=f.person_id WHERE f.confirmed=1")
            try run("INSERT OR IGNORE INTO unsaved SELECT t.photo_id,n.name,1 FROM photo_person t JOIN person n ON n.id=t.person_id")
            // The record of earlier writes is used this once: what it says was written is not waiting, and what it says was written but is no
            // longer on the photo is still to be taken out.
            try run("CREATE TEMP TABLE earlier AS SELECT p.id photo, j.value name FROM photo p JOIN sidecar s ON s.root_id=p.root_id AND (lower(s.rel_path)=lower(p.rel_path)||'.xmp' OR (lower(s.rel_path)=p.stem||'.xmp' AND NOT EXISTS(SELECT 1 FROM sidecar o WHERE o.root_id=p.root_id AND lower(o.rel_path)=lower(p.rel_path)||'.xmp'))), json_each(s.managed,'$.subject') j")
            try run("DELETE FROM unsaved WHERE EXISTS(SELECT 1 FROM temp.earlier e WHERE e.photo=unsaved.photo_id AND e.name=unsaved.name)")
            try run("INSERT OR IGNORE INTO unsaved SELECT photo,name,0 FROM temp.earlier e WHERE NOT EXISTS(SELECT 1 FROM face f JOIN person n ON n.id=f.person_id WHERE f.photo_id IN (SELECT o.id FROM photo o JOIN photo p ON p.root_id=o.root_id AND p.stem=o.stem WHERE p.id=e.photo) AND f.confirmed=1 AND n.name=e.name) AND NOT EXISTS(SELECT 1 FROM photo_person t JOIN person n ON n.id=t.person_id WHERE t.photo_id IN (SELECT o.id FROM photo o JOIN photo p ON p.root_id=o.root_id AND p.stem=o.stem WHERE p.id=e.photo) AND n.name=e.name)")
            try run("DROP TABLE temp.earlier")
            try run("PRAGMA user_version=11")
        } }
        if try int("PRAGMA user_version") < 12 { try transaction {
            // Keywords changed in FaceTag and not written yet, see Keywords.swift.
            try run("CREATE TABLE keyword(photo_id INTEGER NOT NULL REFERENCES photo(id) ON DELETE CASCADE, word TEXT NOT NULL, now TEXT NOT NULL, PRIMARY KEY(photo_id, word))")
            try run("PRAGMA user_version=12")
        } }
        if try int("PRAGMA user_version") < 13 { try transaction {
            // Names that were renamed or deleted here. A Capture One session that still has one must not put it back.
            try run("CREATE TABLE IF NOT EXISTS gone(name TEXT PRIMARY KEY)")
            try run("CREATE TRIGGER IF NOT EXISTS gone_deleted AFTER DELETE ON person BEGIN INSERT OR IGNORE INTO gone VALUES(OLD.name); END")
            try run("CREATE TRIGGER IF NOT EXISTS gone_renamed AFTER UPDATE OF name ON person WHEN OLD.name<>NEW.name BEGIN INSERT OR IGNORE INTO gone VALUES(OLD.name); END")
            // Those from before that are still to be taken out of a file.
            try run("INSERT OR IGNORE INTO gone SELECT name FROM unsaved WHERE added=0 AND name NOT IN (SELECT name FROM person)")
            try run("PRAGMA user_version=13")
        } }
        if try int("PRAGMA user_version") < 14 { try transaction {
            // What to do with face boxes in a file that were stated for another shape, see Boxes.swift.
            try run("CREATE TABLE IF NOT EXISTS box_fix(photo_id INTEGER PRIMARY KEY REFERENCES photo(id) ON DELETE CASCADE, how TEXT NOT NULL)")
            try run("PRAGMA user_version=14")
        } }
        if try int("PRAGMA user_version") < 15 { try transaction {
            // People tagged without a face box, looked up by person.
            try run("CREATE INDEX IF NOT EXISTS photo_person_person ON photo_person(person_id)")
            // For the two counts beside Likely and Ignored, without reading past each face's embedding and picture.
            // Partial, so that the queries for one group or person do not pick them up.
            try run("CREATE INDEX IF NOT EXISTS face_likely ON face(suggested_id, photo_id, confirmed, ignored) WHERE confirmed=0 AND ignored=0 AND suggested_id IS NOT NULL")
            try run("CREATE INDEX IF NOT EXISTS face_ignored ON face(photo_id, ignored) WHERE ignored=1")
            try run("PRAGMA user_version=15")
        } }
        if try int("PRAGMA user_version") < 16 { try transaction {
            // All that the People list reads of the unnamed faces.
            try run("CREATE INDEX IF NOT EXISTS face_grouped ON face(cluster_id, photo_id, quality, suggested_id, confirmed, ignored) WHERE confirmed=0 AND ignored=0 AND cluster_id IS NOT NULL")
            try run("PRAGMA user_version=16")
        } }
    }
}

public extension SQLValue {
    var i: Int64 { if case .int(let v) = self { return v }; if case .real(let v) = self { return Int64(v) }; return 0 }
    var d: Double { if case .real(let v) = self { return v }; if case .int(let v) = self { return Double(v) }; return 0 }
    var s: String { if case .text(let v) = self { return v }; return "" }
    var b: Data { if case .blob(let v) = self { return v }; return Data() }
    var isNull: Bool { if case .null = self { return true }; return false }
    static func opt(_ v: Int64?) -> SQLValue { v.map { .int($0) } ?? .null }
}
