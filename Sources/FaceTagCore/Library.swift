import CoreGraphics
import Foundation

public struct PersonRow: Identifiable, Hashable, Sendable { public let id: Int64, name: String, faces: Int, photos: Int, cover: Int64? }
public struct GroupRow: Identifiable, Hashable, Sendable { public let id: Int64, faces: Int, photos: Int, cover: Int64, suggestion: Int64?, suggestedName: String? }
public struct FaceRow: Identifiable, Hashable, Sendable {
    public let id: Int64, photo: Int64, file: String, box: CGRect, person: Int64?, name: String?, confirmed: Bool, fit: Double, suggestion: Int64?, score: Double, ignored: Bool, manual: Bool
}
public struct PhotoRow: Identifiable, Hashable, Sendable { public let id: Int64, file: String, path: String, faces: Int, status: String; public var held = false
    /// Faces that still need a name, and who is in the photo.
    public var open = 0, names: [String] = []
    /// Read, but with no face box and no name: somebody may have been missed. A photo where every face was ignored is decided.
    public var nobody: Bool { status == "done" && !held && faces == 0 && names.isEmpty } }
extension [FaceRow] {
    /// The next face that still needs a name, going right from `f` and then on from the left edge. Nil if there is none.
    public func open(after f: FaceRow) -> Int64? {
        let o = filter { !$0.confirmed && !$0.ignored && $0.id != f.id }
        return (o.first { $0.box.minX >= f.box.minX } ?? o.first)?.id
    }
}
/// The filters of the Photos page.
public enum PhotoFilter: String, CaseIterable, Sendable { case all = "All", open = "To name", named = "Named", none = "No faces", held = "Replaced", unread = "Not read"
    public func has(_ p: PhotoRow) -> Bool {
        switch self { case .all: true; case .open: p.open > 0; case .named: !p.names.isEmpty; case .none: p.status == "done" && p.faces == 0; case .held: p.held; case .unread: p.status != "done" }
    } }
public struct RootRow: Identifiable, Hashable, Sendable { public let id: Int64, path: String, photos: Int, done: Int
    public var name: String { (path as NSString).lastPathComponent } }

/// Everything the user can do to people and faces. All of it stays in the local database.
public final class Library {
    public let db: Database
    private var undoStack: [(String, () throws -> Void)] = []
    public init(db: Database) { self.db = db }
    public var undoTitle: String? { undoStack.last?.0 }
    public func undo() throws { if let u = undoStack.last { try db.transaction { try u.1(); try log("undo", 1) }; undoStack.removeLast() } }

    // MARK: reading

    /// The folders in the list. `all` adds the ones the user removed.
    public func roots(all: Bool = false) throws -> [RootRow] {
        try db.run("SELECT r.id,r.path,(SELECT count(*) FROM photo WHERE root_id=r.id AND missing=0),(SELECT count(*) FROM photo WHERE root_id=r.id AND missing=0 AND status='done') FROM library_root r WHERE removed=0 OR ? ORDER BY path", [.int(all ? 1 : 0)])
            .map { RootRow(id: $0[0].i, path: $0[1].s, photos: Int($0[2].i), done: Int($0[3].i)) }
    }
    /// Photos that were moved or deleted since the last scan. They are left out everywhere (missing = 2) until they are back or the folder is scanned
    /// again; names and .xmp files stay as they are. A folder that cannot be reached, or where nothing is left, says nothing about its photos.
    /// Returns how many of them the user has not acknowledged.
    @discardableResult public func look(_ r: RootRow) throws -> (gone: Int, changed: Bool) {
        func count() throws -> Int { Int(try db.int("SELECT count(*) FROM photo WHERE root_id=? AND missing=2", [.int(r.id)])) }
        guard Scanner.clean(r.path) == r.path, Scanner.isFolder(r.path) else { return (try count(), false) }
        var gone: [Int64] = [], back: [Int64] = [], here = 0
        for p in try db.run("SELECT id,rel_path,size,mtime,missing FROM photo WHERE root_id=? AND missing IN(0,2,3)", [.int(r.id)]) {
            var s = stat()
            if lstat(r.path + "/" + p[1].s, &s) == 0 {
                here += 1
                if p[4].i != 0, s.st_size == p[2].i, abs(Double(s.st_mtimespec.tv_sec) + Double(s.st_mtimespec.tv_nsec) / 1e9 - p[3].d) <= Scanner.slack { back.append(p[0].i) }
            } else if errno == ENOENT || errno == ENOTDIR { if p[4].i == 0 { gone.append(p[0].i) } } else { return (try count(), false) }
        }
        guard here > 0, Scanner.isFolder(r.path), !gone.isEmpty || !back.isEmpty else { return (try count(), false) }
        try db.transaction {
            for i in gone { try db.run("UPDATE photo SET missing=2 WHERE id=?", [.int(i)]) }
            for i in back { try db.run("UPDATE photo SET missing=0 WHERE id=?", [.int(i)]) }
        }
        return (try count(), true)
    }
    /// The user knows these photos are gone (missing = 3): no more warnings about them. They are still noticed if they come back.
    public func acknowledge(root: Int64) throws { try db.run("UPDATE photo SET missing=3 WHERE root_id=? AND missing=2", [.int(root)]) }

    /// Photos still to be read, per folder in the list. Photos that failed are not counted.
    public func unfinished() throws -> [(path: String, photos: Int)] {
        try db.run("SELECT r.path,count(*) FROM photo p JOIN library_root r ON r.id=p.root_id WHERE r.removed=0 AND p.missing=0 AND (p.status='pending' OR (p.status='done' AND p.model IN('','more'))) GROUP BY r.id ORDER BY r.path").map { ($0[0].s, Int($0[1].i)) }
    }
    /// `photos` counts the folders in the list only, so 0 means someone known from a removed folder. The cover comes from a listed
    /// folder if there is one; Suggestions still need a picture of the others.
    public func people() throws -> [PersonRow] {
        try db.run("""
            SELECT p.id,p.name,(SELECT count(*) FROM face WHERE person_id=p.id AND confirmed=1),
            (SELECT count(*) FROM photo q JOIN library_root r ON r.id=q.root_id AND r.removed=0 WHERE q.missing=0 AND q.id IN (SELECT photo_id FROM face WHERE person_id=p.id AND confirmed=1 UNION SELECT photo_id FROM photo_person WHERE person_id=p.id)),
            (SELECT f.id FROM face f JOIN photo q ON q.id=f.photo_id JOIN library_root r ON r.id=q.root_id WHERE f.person_id=p.id AND f.confirmed=1 ORDER BY r.removed=0 AND q.missing=0 DESC,f.quality DESC LIMIT 1) FROM person p ORDER BY p.name COLLATE NOCASE
            """).map { PersonRow(id: $0[0].i, name: $0[1].s, faces: Int($0[2].i), photos: Int($0[3].i), cover: $0[4].isNull ? nil : $0[4].i) }
    }

    /// Read from the index face_grouped alone: a face's own row holds its embedding and picture, and reading past them is slow.
    /// The cover is the group's best face; a group has a suggested name when more than half of its faces suggest it.
    public func groups(minFaces: Int = 1, only: Int64? = nil) throws -> [GroupRow] {
        let open = Self.open(one: only != nil), id = only.map { [SQLValue.int($0)] } ?? []
        return try db.run("""
            WITH g AS MATERIALIZED (SELECT f.cluster_id c,count(*) n,count(DISTINCT f.photo_id) m,f.id cover,max(f.quality) \(open) GROUP BY f.cluster_id HAVING count(*)>=?),
            h AS MATERIALIZED (SELECT f.cluster_id c,f.suggested_id s,count(*) n \(open) AND f.suggested_id IS NOT NULL GROUP BY f.cluster_id,f.suggested_id)
            SELECT g.c,g.n,g.m,g.cover,h.s,p.name FROM g LEFT JOIN h ON h.c=g.c AND h.n*2>g.n LEFT JOIN person p ON p.id=h.s ORDER BY g.m DESC,g.c
            """, id + [.int(Int64(minFaces))] + id).map { GroupRow(id: $0[0].i, faces: Int($0[1].i), photos: Int($0[2].i), cover: $0[3].i, suggestion: $0[4].isNull ? nil : $0[4].i, suggestedName: $0[5].isNull ? nil : $0[5].s) }
    }
    /// How many groups are a single face, without listing them.
    public func singleCount() throws -> Int { Int(try db.int("SELECT count(*) FROM (SELECT 1 \(Self.open(one: false)) GROUP BY f.cluster_id HAVING count(*)=1)")) }
    private static func open(one: Bool) -> String { "FROM face f CROSS JOIN photo p ON p.id=f.photo_id WHERE f.confirmed=0 AND f.ignored=0 AND \(one ? "f.cluster_id=?" : "f.cluster_id IS NOT NULL") AND p.missing=0 AND \(listed)" }

    /// Leaves out folders the user removed. What was decided there is kept, but must not be shown, grouped or changed.
    static let listed = "p.root_id IN (SELECT id FROM library_root WHERE removed=0)"
    private func faces(_ filter: String, _ args: [SQLValue]) throws -> [FaceRow] {
        try db.run("SELECT f.id,f.photo_id,p.rel_path,f.x,f.y,f.w,f.h,f.person_id,n.name,f.confirmed,coalesce(f.fit,1),f.suggested_id,coalesce(f.score,0),f.ignored,f.manual FROM face f JOIN photo p ON p.id=f.photo_id LEFT JOIN person n ON n.id=f.person_id WHERE \(filter)", args)
            .map { FaceRow(id: $0[0].i, photo: $0[1].i, file: $0[2].s, box: CGRect(x: $0[3].d, y: $0[4].d, width: $0[5].d, height: $0[6].d), person: $0[7].isNull ? nil : $0[7].i, name: $0[8].isNull ? nil : $0[8].s,
                           confirmed: $0[9].i == 1, fit: $0[10].d, suggestion: $0[11].isNull ? nil : $0[11].i, score: $0[12].d, ignored: $0[13].i == 1, manual: $0[14].i == 1) }
    }
    /// Best fit first, so the faces that belong together can be chosen in one Shift-click.
    public func faces(group: Int64) throws -> [FaceRow] { try faces("f.cluster_id=? AND f.confirmed=0 AND f.ignored=0 AND p.missing=0 AND \(Self.listed) ORDER BY f.fit DESC,f.id", [.int(group)]) }
    /// Only from folders in the list.
    public func faces(person: Int64) throws -> [FaceRow] { try faces("f.person_id=? AND f.confirmed=1 AND p.missing=0 AND \(Self.listed) ORDER BY p.rel_path", [.int(person)]) }
    public func faces(photo: Int64) throws -> [FaceRow] { try faces("f.photo_id=? AND f.ignored<>2 ORDER BY f.x", [.int(photo)]) }
    public func face(_ id: Int64) throws -> FaceRow? { try faces("f.id=?", [.int(id)]).first }
    public func ignored() throws -> [FaceRow] { try faces("f.ignored=1 AND p.missing=0 AND \(Self.listed) ORDER BY f.id", []) }
    /// Unnamed faces that look like someone already named, best first.
    public func suggestions() throws -> [(PersonRow, [FaceRow])] {
        let all = Dictionary(grouping: try faces("f.confirmed=0 AND f.ignored=0 AND f.suggested_id IS NOT NULL AND p.missing=0 AND \(Self.listed) ORDER BY f.score DESC", []), by: { $0.suggestion! })
        return try people().compactMap { p in all[p.id].map { (p, $0) } }
    }
    /// The numbers beside Likely and Ignored, and the names to choose from, without loading the faces or working out the People list.
    public func likelyCount() throws -> Int { Int(try db.int("SELECT count(*) FROM face f CROSS JOIN photo p ON p.id=f.photo_id CROSS JOIN person n ON n.id=f.suggested_id WHERE f.suggested_id IS NOT NULL AND f.confirmed=0 AND f.ignored=0 AND p.missing=0 AND \(Self.listed)")) }
    public func ignoredCount() throws -> Int { Int(try db.int("SELECT count(*) FROM face f CROSS JOIN photo p ON p.id=f.photo_id WHERE f.ignored=1 AND p.missing=0 AND \(Self.listed)")) }
    /// Everyone with a photo in a listed folder, in the order of `people()`.
    public func peopleNames() throws -> [String] {
        try db.run("""
            SELECT n.name FROM person n WHERE EXISTS(SELECT 1 FROM face f JOIN photo p ON p.id=f.photo_id WHERE f.person_id=n.id AND f.confirmed=1 AND p.missing=0 AND \(Self.listed))
            OR EXISTS(SELECT 1 FROM photo_person t JOIN photo p ON p.id=t.photo_id WHERE t.person_id=n.id AND p.missing=0 AND \(Self.listed)) ORDER BY n.name COLLATE NOCASE
            """).map { $0[0].s }
    }
    public func thumb(_ face: Int64) -> Data? { (try? db.run("SELECT thumb FROM face WHERE id=?", [.int(face)]))?.first?[0].b }
    public func photoTags(_ photo: Int64) throws -> [(Int64, String)] { try db.run("SELECT p.id,p.name FROM photo_person t JOIN person p ON p.id=t.person_id WHERE t.photo_id=? ORDER BY p.name", [.int(photo)]).map { ($0[0].i, $0[1].s) } }

    /// Every photo in the listed folders.
    public func photos() throws -> [PhotoRow] {
        var who: [Int64: [String]] = [:]
        for r in try db.run("SELECT q,n.name FROM (SELECT photo_id q,person_id w FROM face WHERE confirmed=1 AND stale=0 UNION SELECT photo_id,person_id FROM photo_person) JOIN person n ON n.id=w ORDER BY n.name COLLATE NOCASE") { who[r[0].i, default: []].append(r[1].s) }
        return try db.run("""
            SELECT p.id,p.rel_path,r.path,p.status,p.held,(SELECT count(*) FROM face WHERE photo_id=p.id AND stale=0 AND ignored<>2),(SELECT count(*) FROM face WHERE photo_id=p.id AND stale=0 AND confirmed=0 AND ignored=0)
            FROM photo p JOIN library_root r ON r.id=p.root_id WHERE r.removed=0 AND p.missing=0 ORDER BY r.path,p.rel_path
            """).map { PhotoRow(id: $0[0].i, file: $0[1].s, path: $0[2].s + "/" + $0[1].s, faces: Int($0[5].i), status: $0[3].s, held: $0[4].i == 1, open: Int($0[6].i), names: who[$0[0].i] ?? []) }
    }
    public func photo(_ id: Int64) throws -> PhotoRow? {
        try db.run("SELECT p.id,p.rel_path,r.path,0,p.status,p.held FROM photo p JOIN library_root r ON r.id=p.root_id WHERE p.id=?", [.int(id)]).first.map { PhotoRow(id: $0[0].i, file: $0[1].s, path: $0[2].s + "/" + $0[1].s, faces: 0, status: $0[4].s, held: $0[5].i == 1) }
    }

    public func photo(root: Int64, file: String) throws -> PhotoRow? { try db.run("SELECT id FROM photo WHERE root_id=? AND rel_path=?", [.int(root), .text(file)]).first.flatMap { try photo($0[0].i) } }

    // MARK: changing

    /// The next scan looks again, more thoroughly, for faces in these photos. Everything decided stays. Returns their folders.
    public func lookAgain(photos: [Int64]) throws -> [String] {
        var out: [String] = []
        try db.transaction {
            for i in photos { try db.run("UPDATE photo SET model=? WHERE id=? AND status='done'", [.text(Scanner.more), .int(i)]); if let p = try db.run("SELECT path FROM library_root WHERE id=(SELECT root_id FROM photo WHERE id=?)", [.int(i)]).first?[0].s, !out.contains(p) { out.append(p) } }
        }
        return out
    }
    public func lookAgain(root: Int64) throws { try db.run("UPDATE photo SET model=? WHERE root_id=? AND missing=0 AND status='done'", [.text(Scanner.more), .int(root)]) }

    /// Writes and undos in these folders that a crash or a lost drive cut short.
    public func interrupted(_ roots: [RootRow]) throws -> Int { try roots.reduce(0) { $0 + Int(try db.int("SELECT count(*) FROM xmp_txn WHERE root_id=? AND state IN('writing','undoing')", [.int($1.id)])) } }
    /// Takes folders out of the list: all of them or none. Everything the user decided stays, so people are still recognised and nothing
    /// decided is lost if a folder is added again; undecided faces and photos with nothing decided are dropped.
    /// Touches no file, unless `finish` allows an interrupted write or undo to be finished first. Without it, such a folder is refused.
    public func remove(_ roots: [RootRow], finish: Bool = false) throws {
        guard let l = Runs.Lock(db), let w = Runs.Lock(db, .write) else { throw DBError(description: "FaceTag is working. Wait until it has finished.") }; defer { withExtendedLifetime((l, w)) {} }
        if try interrupted(roots) > 0 {
            guard finish else { throw DBError(description: "An earlier write or undo was interrupted. It must be finished first, which can change .xmp files. Nothing was removed.") }
            for r in roots { _ = try SidecarWriter(db: db, root: r).recover() }; try Runs(db: db, model: URL(fileURLWithPath: "/")).recount()
            if let r = try roots.first(where: { try interrupted([$0]) > 0 }) { throw DBError(description: "A write in “\(r.name)” was interrupted. Connect its drive and try again, so FaceTag can finish it first. Nothing was removed.") }
        }
        try db.transaction {
            for r in roots {
                let id: [SQLValue] = [.int(r.id)], here = "photo_id IN (SELECT id FROM photo WHERE root_id=?)"
                try db.run("DELETE FROM face WHERE NOT \(Scanner.decided) AND \(here)", id)
                // Groups are numbered again without these faces. Only the ones the user split or merged keep their number.
                try db.run("UPDATE face SET cluster_id=NULL WHERE locked=0 AND \(here)", id)
                try db.run("DELETE FROM photo WHERE root_id=? AND NOT EXISTS(SELECT 1 FROM face WHERE photo_id=photo.id) AND NOT EXISTS(SELECT 1 FROM photo_person WHERE photo_id=photo.id) AND stars IS NULL AND cleared=0", id)
                // Read again if the folder comes back. Not 'pending': that would mean the file changed, and hold back its names.
                try db.run("UPDATE photo SET model='' WHERE root_id=?", id)
                try db.run("UPDATE library_root SET removed=1 WHERE id=?", id); try log("remove folder", 1)
            }
        }
        undoStack.removeAll()        // earlier steps may refer to faces that are gone
    }
    public func remove(root: RootRow, finish: Bool = false) throws { try remove([root], finish: finish) }

    /// Capture One splits keywords at commas and uses | for levels, so those cannot be part of a name.
    public static func clean(name: String) throws -> String {
        let n = name.precomposedStringWithCanonicalMapping.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard !n.isEmpty else { throw DBError(description: "Type a name first.") }
        guard n.rangeOfCharacter(from: CharacterSet(charactersIn: ",|;").union(.controlCharacters)) == nil else { throw DBError(description: "A name cannot contain , ; or | because Capture One would split it.") }
        guard n.count <= 100 else { throw DBError(description: "That name is too long.") }
        return n
    }
    func find(_ name: String) throws -> Int64? { let k = name.lowercased(); return try db.run("SELECT id,name FROM person").first { $0[1].s.lowercased() == k }?[0].i }
    public func person(named raw: String) throws -> Int64 {
        let n = try Self.clean(name: raw)
        if let p = try find(n) { return p }
        let id = try db.nextID("person"); try db.run("INSERT INTO person(id,name) VALUES(?,?)", [.int(id), .text(n)]); return id
    }
    /// Undoing an action also removes the person it added, if nothing refers to them any more.
    private func forget(_ p: Int64?) throws {
        if let p { try db.run("DELETE FROM person WHERE id=? AND NOT EXISTS(SELECT 1 FROM face WHERE person_id=person.id) AND NOT EXISTS(SELECT 1 FROM photo_person WHERE person_id=person.id)", [.int(p)]) }
    }
    /// How often a name may be in one photo: once, but "Max or Milo" stands for two who look alike, so twice.
    public static func limit(_ name: String) -> Int {
        let w = name.lowercased().split(separator: " "); return 1 + w.indices.filter { w[$0] == "or" && $0 > 0 && $0 < w.count - 1 }.count
    }
    /// The people who are not expected once more in the photo with these faces. In a collage, where one is there more often than usual, more can follow.
    public static func complete(_ faces: [FaceRow]) -> Set<Int64> {
        Set(Dictionary(grouping: faces.filter { $0.confirmed && $0.person != nil }, by: { $0.person! }).filter { $0.value.count == limit($0.value[0].name ?? "") }.keys)
    }
    /// What to do when a name would be in one photo more often than usual. That is mostly a mistake, but right in a collage or a mirror.
    public enum Twice { case ask, allow, skip }
    public var twice = Twice.ask
    /// The question to the user. `faces` of the `total` chosen ones are in such photos.
    public struct Clash: Error, CustomStringConvertible {
        public let name: String, photos: [(file: String, path: String)], faces: Int, total: Int
        public var description: String { "\(name.isEmpty ? "One person" : "“\(name)”") would be in the same photo \(name.isEmpty || Library.limit(name) == 1 ? "twice" : "more than \(Library.limit(name)) times"): \(photos.prefix(3).map(\.file).joined(separator: ", "))\(photos.count > 3 ? " and \(photos.count - 3) more photos" : "")" }
    }
    /// The faces to go on with. Once the user has allowed it in a photo, that photo is not asked about again for this name.
    private func checked(_ ids: [Int64], person: Int64?, name: String = "", new: Int = 0, photo: Int64? = nil) throws -> [Int64] {
        if twice == .allow { return ids }
        let chosen = Set(ids), most = Self.limit(name); var mine: [Int64: [Int64]] = [:], there: [Int64: Int] = [:]
        for i in chosen { if let p = try db.run("SELECT photo_id FROM face WHERE id=?", [.int(i)]).first?[0].i { mine[p, default: []].append(i) } }
        if let photo { mine[photo, default: []] += [] }
        if let person { for r in try db.run("SELECT id,photo_id FROM face WHERE person_id=? AND confirmed=1 AND stale=0", [.int(person)]) where !chosen.contains(r[0].i) && mine[r[1].i] != nil { there[r[1].i, default: 0] += 1 } }
        let bad = mine.filter { p, f in let t = there[p] ?? 0; return t <= most && t + f.count + new > most }
        if bad.isEmpty { return ids }
        let out = Set(bad.values.flatMap { $0 })
        if twice == .skip, out.count < chosen.count { return ids.filter { !out.contains($0) } }
        throw Clash(name: name, photos: try files(Array(bad.keys)), faces: out.count, total: chosen.count)
    }
    private func files(_ photos: [Int64]) throws -> [(file: String, path: String)] { try photos.compactMap { try photo($0) }.map { ($0.file, $0.path) }.sorted { $0.0 < $1.0 } }
    /// Photos where these people together are there more often than `name` allows, and are not already.
    private func tooMany(_ people: [Int64], _ name: String) throws {
        if twice == .allow { return }
        let l = people.map(String.init).joined(separator: ","), n = SQLValue.int(Int64(Self.limit(name)))
        let bad = try db.run("SELECT photo_id FROM face WHERE person_id IN (\(l)) AND confirmed=1 AND stale=0 GROUP BY photo_id HAVING count(*)>? AND (count(DISTINCT person_id)>1 OR \(people.count)=1)", [n]).map { $0[0].i }
        if !bad.isEmpty { throw Clash(name: name, photos: try files(bad), faces: 0, total: 0) }
    }

    func log(_ kind: String, _ n: Int) throws { try db.run("INSERT INTO action(kind,faces,time) VALUES(?,?,?)", [.text(kind), .int(Int64(n)), .real(Date().timeIntervalSince1970)]); try keepPairs() }

    /// Files of one photo, such as a raw file and its JPEG (same folder, same name), keep the same names: what was added to one or taken off
    /// it and is not written yet is done to the others too. Of two changes that disagree, the later one counts.
    /// `near`: only the names that concern these photos and their pairs. A photo just read changes nothing else, and going through
    /// every name still waiting to be written, after each photo, took most of the time of reading one in a large library.
    func keepPairs(near: Set<Int64>? = nil) throws {
        let these = near.map { " AND u.photo_id IN (SELECT b.id FROM photo a JOIN photo b ON b.root_id=a.root_id AND b.stem=a.stem WHERE a.id IN (\($0.map(String.init).joined(separator: ","))))" } ?? ""
        // By the photo, never by the person: someone with thousands of faces made this take seconds, after every change.
        func has(_ photo: String) -> String { "(EXISTS(SELECT 1 FROM face INDEXED BY face_photo WHERE photo_id=\(photo) AND person_id=n.id AND confirmed=1) OR EXISTS(SELECT 1 FROM photo_person WHERE photo_id=\(photo) AND person_id=n.id))" }
        func boxes(_ which: String, _ a: [SQLValue]) throws -> [(id: SQLValue, box: CGRect)] { try db.run("SELECT id,x,y,w,h FROM face WHERE stale=0 AND \(which)", a).map { ($0[0], CGRect(x: $0[1].d, y: $0[2].d, width: $0[3].d, height: $0[4].d)) } }
        for added in [0, 1] as [Int64] {       // removals first, so that a face that got another name is free for it
            let rows = try db.run("""
                SELECT p.id,q.id,n.id FROM unsaved u JOIN photo p ON p.id=u.photo_id JOIN photo q ON q.root_id=p.root_id AND q.stem=p.stem AND q.id<>p.id AND q.missing=0 AND q.held=0
                JOIN person n ON n.name=u.name WHERE u.added=?\(these) AND p.missing=0 AND p.held=0 AND \(added == 1 ? has("p.id") + " AND NOT " : "")\(has("q.id"))
                AND NOT EXISTS(SELECT 1 FROM unsaved v WHERE v.photo_id=q.id AND v.name=u.name AND v.added<>u.added AND v.rowid>u.rowid)
                """, [.int(added)])
            for r in rows {
                let p = r[0], q = r[1], n = r[2]
                if added == 0 {
                    try db.run("UPDATE face SET person_id=NULL,confirmed=0,suggested_id=NULL WHERE photo_id=? AND person_id=? AND confirmed=1", [q, n])
                    try db.run("DELETE FROM photo_person WHERE photo_id=? AND person_id=?", [q, n]); continue
                }
                if try db.int("SELECT count(*) FROM person n WHERE n.id=? AND \(has(String(q.i)))", [n]) > 0 { continue }
                // The same face in the other file, if it was found there; else the name goes to the photo.
                if let mine = try boxes("photo_id=? AND person_id=? AND confirmed=1", [p, n]).first,
                   let same = try boxes("photo_id=? AND confirmed=0 AND ignored=0", [q]).filter({ overlap($0.box, mine.box) >= 0.5 }).max(by: { overlap($0.box, mine.box) < overlap($1.box, mine.box) }) {
                    try db.run("UPDATE face SET person_id=?,confirmed=1,suggested_id=NULL WHERE id=?", [n, same.id]); try db.run("DELETE FROM face_rejection WHERE face_id=? AND person_id=?", [same.id, n])
                } else { try db.run("INSERT OR IGNORE INTO photo_person(photo_id,person_id) VALUES(?,?)", [q, n]) }
            }
        }
    }

    private func change(_ title: String, _ kind: String, _ ids: [Int64], count: Int? = nil, after: @escaping () throws -> Void = {}, _ body: () throws -> Void) throws {
        var before: [[SQLValue]] = [], no: [[SQLValue]] = []
        try db.transaction {
            for i in ids {
                before += try db.run("SELECT person_id,confirmed,cluster_id,locked,ignored,exemplar,id FROM face WHERE id=?", [.int(i)])
                no += try db.run("SELECT face_id,person_id FROM face_rejection WHERE face_id=?", [.int(i)])
            }
            guard before.count == ids.count else { throw DBError(description: "This photo was just read again, so its faces changed. Look at them once more and try again. Nothing was changed.") }
            try body(); try log(kind, count ?? ids.count)
        }
        push(title) { [db] in
            for r in before { try db.run("UPDATE face SET person_id=?,confirmed=?,cluster_id=?,locked=?,ignored=?,exemplar=? WHERE id=?", r) }
            for i in ids { try db.run("DELETE FROM face_rejection WHERE face_id=?", [.int(i)]) }
            for r in no { try db.run("INSERT OR IGNORE INTO face_rejection SELECT f.id,p.id FROM face f,person p WHERE f.id=? AND p.id=?", r) }
            try after()
        }
    }
    func push(_ t: String, _ f: @escaping () throws -> Void) { undoStack.append((t, f)); if undoStack.count > 50, !gathering { undoStack.removeFirst() } }
    private var gathering = false
    /// Several steps that are undone as one, also the ones done before a later one failed.
    private func together(_ title: String, _ body: () throws -> Void) throws {
        let was = undoStack; undoStack = []; gathering = true
        defer {
            let steps = undoStack; undoStack = was; gathering = false
            if !steps.isEmpty { push(title) { for s in steps.reversed() { try s.1() } } }
        }
        try body()
    }
    private func freshGroup() throws -> Int64 { try db.int("SELECT coalesce(max(cluster_id),0)+1 FROM face") }

    /// The main action: one name for any number of faces.
    @discardableResult public func name(_ all: [Int64], _ raw: String) throws -> Int64 {
        let n = try Self.clean(name: raw), known = try find(n); var p: Int64 = 0
        let ids = try checked(all, person: known, name: n)
        let fix = try !ids.isEmpty && db.int("SELECT count(*) FROM face WHERE confirmed=1 AND id IN (\(ids.map(String.init).joined(separator: ",")))") > 0
        try change("Name \(ids.count) as \(n)", fix ? "correct" : "confirm", ids, after: { [self] in if known == nil { try forget(p) } }) {
            p = try person(named: n)
            for i in ids {
                try db.run("UPDATE face SET person_id=?,confirmed=1,ignored=0 WHERE id=?", [.int(p), .int(i)])
                try db.run("DELETE FROM face_rejection WHERE face_id=? AND person_id=?", [.int(i), .int(p)])
            }
        }
        return p
    }
    /// "This is not Ana." Remembered, so Ana is not suggested for these faces again.
    public func reject(_ ids: [Int64], person: Int64) throws {
        try change("Not this person (\(ids.count))", "correct", ids) {
            let g = try freshGroup()
            for i in ids {
                try db.run("INSERT OR IGNORE INTO face_rejection VALUES(?,?)", [.int(i), .int(person)])
                try db.run("UPDATE face SET cluster_id=CASE WHEN confirmed=1 THEN ? ELSE cluster_id END,person_id=CASE WHEN person_id=? THEN NULL ELSE person_id END,confirmed=CASE WHEN person_id=? THEN 0 ELSE confirmed END,suggested_id=CASE WHEN suggested_id=? THEN NULL ELSE suggested_id END WHERE id=?", [.int(g), .int(person), .int(person), .int(person), .int(i)])
            }
        }
    }
/// Both halves are locked, so regrouping does not join them again.
    public func split(_ ids: [Int64]) throws {
        let chosen = Set(ids), from = Set(try ids.compactMap { try db.run("SELECT cluster_id FROM face WHERE id=?", [.int($0)]).first?[0].i })
        let rest = try from.flatMap { try faces(group: $0).map(\.id) }.filter { !chosen.contains($0) }
        try change("Split \(ids.count)", "split", ids + rest, count: ids.count) {
            let g = try freshGroup()
            for i in ids { try db.run("UPDATE face SET cluster_id=?,locked=1 WHERE id=?", [.int(g), .int(i)]) }
            for i in rest { try db.run("UPDATE face SET locked=1 WHERE id=?", [.int(i)]) }
        }
    }
    public func merge(groups: [Int64]) throws {
        guard let to = groups.first else { return }
        let ids = try groups.flatMap { try faces(group: $0).map(\.id) }
        _ = try checked(ids, person: nil)
        try change("Merge \(groups.count) groups", "merge", ids) { for i in ids { try db.run("UPDATE face SET cluster_id=?,locked=1 WHERE id=?", [.int(to), .int(i)]) } }
    }
    public func ignore(_ ids: [Int64], _ on: Bool = true) throws { try change(on ? "Ignore \(ids.count)" : "Restore \(ids.count)", "ignore", ids) { for i in ids {
        // A face from a folder that was removed and added again has no group any more. Without one it would not be shown.
        try db.run("UPDATE face SET ignored=?,confirmed=0,person_id=NULL,cluster_id=coalesce(cluster_id,?) WHERE id=?", [.int(on ? 1 : 0), .int(try freshGroup()), .int(i)])
    } } }
    /// Takes a wrong box off the photo, with its name if it has one. The row stays (ignored=2), so that reading the photo again does not bring the box back.
    public func delete(_ ids: [Int64]) throws { try change(ids.count == 1 ? "Delete Face" : "Delete \(ids.count) Faces", "delete", ids) { for i in ids {
        try db.run("UPDATE face SET ignored=2,confirmed=0,person_id=NULL WHERE id=?", [.int(i)])
    } } }
    /// Takes a person off one photo: every box with that name, and the name without a box. One step to undo.
    public func remove(person: Int64, photo: Int64) throws {
        let ids = try faces(photo: photo).filter { $0.confirmed && $0.person == person }.map(\.id), tag = try photoTags(photo).first { $0.0 == person }
        guard !ids.isEmpty || tag != nil else { return }
        try change("Remove Name", "delete", ids, count: max(1, ids.count), after: { [db] in if tag != nil { try db.run("INSERT OR IGNORE INTO photo_person VALUES(?,?)", [.int(photo), .int(person)]) } }) {
            for i in ids { try db.run("UPDATE face SET ignored=2,confirmed=0,person_id=NULL WHERE id=?", [.int(i)]) }
            try db.run("DELETE FROM photo_person WHERE photo_id=? AND person_id=?", [.int(photo), .int(person)])
        }
    }
    /// What `clear` would undo: names, the photos they are in, ignored and deleted faces, and photos it leaves alone because they were replaced and wait for the user.
    public func named(root: Int64) throws -> (names: Int, photos: Int, ignored: Int, deleted: Int, held: Int) {
        let q = "FROM (SELECT f.photo_id q FROM face f WHERE f.confirmed=1 UNION ALL SELECT photo_id FROM photo_person) JOIN photo p ON p.id=q WHERE p.root_id=? AND p.missing=0", id: [SQLValue] = [.int(root)]
        func off(_ n: Int64) throws -> Int { Int(try db.int("SELECT count(*) FROM face f JOIN photo p ON p.id=f.photo_id WHERE f.ignored=? AND p.root_id=? AND p.missing=0 AND p.held=0", [.int(n)] + id)) }
        return (Int(try db.int("SELECT count(*) \(q) AND p.held=0", id)), Int(try db.int("SELECT count(DISTINCT q) \(q) AND p.held=0", id)), try off(1), try off(2), Int(try db.int("SELECT count(DISTINCT q) \(q) AND p.held=1", id)))
    }
    /// A clean slate: forgets everything the user decided about the faces in a folder. Every face becomes an unnamed one again, also ignored and deleted ones, except
    /// boxes drawn by hand that were then ignored or deleted: those go. Stars stay. Touches no file: names FaceTag wrote leave the .xmp files at the next write. The photos are marked, so that a scan does not bring the same names back.
    public func clear(root: Int64) throws {
        guard let l = Runs.Lock(db), let w = Runs.Lock(db, .write) else { throw DBError(description: "FaceTag is working. Wait until it has finished.") }; defer { withExtendedLifetime((l, w)) {} }
        let id: [SQLValue] = [.int(root)], here = "photo_id IN (SELECT id FROM photo WHERE root_id=? AND missing=0 AND held=0)"
        let decided = "(confirmed=1 OR ignored<>0 OR locked=1 OR exemplar=0 OR id IN (SELECT face_id FROM face_rejection))"
        let faces = try db.run("SELECT * FROM face WHERE \(decided) AND \(here) ORDER BY id", id), tags = try db.run("SELECT photo_id,person_id FROM photo_person WHERE \(here)", id)
        guard !faces.isEmpty || !tags.isEmpty else { return }
        let cols = try db.run("PRAGMA table_info(face)").map { $0[1].s }, at = Dictionary(uniqueKeysWithValues: cols.enumerated().map { ($1, $0) }); func v(_ f: [SQLValue], _ c: String) -> SQLValue { f[at[c]!] }
        let no = try db.run("SELECT face_id,person_id FROM face_rejection WHERE face_id IN (SELECT id FROM face WHERE \(here))", id)
        let marked = try db.run("SELECT id FROM photo WHERE root_id=? AND missing=0 AND held=0 AND cleared=0", id)
        try db.transaction {
            // Each gets a group of its own until the faces are grouped again. Without one it would not be shown.
            var g = try freshGroup()
            for f in faces {
                if v(f, "manual").i == 1, v(f, "ignored").i != 0 { try db.run("DELETE FROM face WHERE id=?", [v(f, "id")]); continue }
                try db.run("UPDATE face SET person_id=NULL,confirmed=0,ignored=0,locked=0,exemplar=1,suggested_id=NULL,score=NULL,cluster_id=? WHERE id=?", [.int(g), v(f, "id")]); g += 1
            }
            for r in no { try db.run("DELETE FROM face_rejection WHERE face_id=? AND person_id=?", r) }
            try db.run("DELETE FROM photo_person WHERE \(here)", id)
            for p in marked { try db.run("UPDATE photo SET cleared=1 WHERE id=?", p) }
            try log("clear", faces.count + tags.count)
        }
        push("Remove All Tags") { [db] in
            for f in faces {
                let id = v(f, "id"), photo = v(f, "photo_id"); if try db.int("SELECT count(*) FROM photo WHERE id=?", [photo]) == 0 { continue }
                if try db.int("SELECT count(*) FROM face WHERE id=?", [id]) == 0 {       // the photo was read again meanwhile, which numbers unnamed faces anew
                    let b = CGRect(x: v(f, "x").d, y: v(f, "y").d, width: v(f, "w").d, height: v(f, "h").d)
                    for n in try db.run("SELECT id,x,y,w,h FROM face WHERE photo_id=? AND model=? AND NOT \(Scanner.decided)", [photo, v(f, "model")]) where overlap(CGRect(x: n[1].d, y: n[2].d, width: n[3].d, height: n[4].d), b) >= 0.5 { try db.run("DELETE FROM face WHERE id=?", [n[0]]) }
                    try db.run("INSERT INTO face(\(cols.joined(separator: ","))) VALUES(\(cols.map { _ in "?" }.joined(separator: ",")))", f)
                } else { try db.run("UPDATE face SET person_id=?,confirmed=?,cluster_id=?,locked=?,ignored=?,exemplar=?,suggested_id=NULL WHERE id=?", ["person_id", "confirmed", "cluster_id", "locked", "ignored", "exemplar"].map { v(f, $0) } + [id]) }
            }
            for r in no { try db.run("INSERT OR IGNORE INTO face_rejection SELECT f.id,p.id FROM face f,person p WHERE f.id=? AND p.id=?", r) }
            for t in tags { try db.run("INSERT OR IGNORE INTO photo_person SELECT q.id,p.id FROM photo q,person p WHERE q.id=? AND p.id=?", t) }
            for p in marked { try db.run("UPDATE photo SET cleared=0 WHERE id=?", p) }
        }
    }
    public func useAsExample(_ ids: [Int64], _ on: Bool) throws { try change("Change examples", "exemplar", ids) { for i in ids { try db.run("UPDATE face SET exemplar=? WHERE id=?", [.int(on ? 1 : 0), .int(i)]) } } }

    /// The person a face is named as, if `raw` would make it someone else and that person has other faces too. Only then is it
    /// a question whether one face was wrong or the person gets a new name.
    public func others(face: Int64, naming raw: String) throws -> PersonRow? {
        guard let f = try self.face(face), f.confirmed, let p = f.person, try find(Self.clean(name: raw)) != p else { return nil }
        return try people().first { $0.id == p && $0.faces > 1 }
    }
    /// Renames, or joins two people if the new name is already used.
    public func rename(person: Int64, to raw: String) throws {
        let n = try Self.clean(name: raw)
        let old = try db.run("SELECT name FROM person WHERE id=?", [.int(person)]).first?[0].s ?? ""
        if let other = try find(n), other != person { return try merge(person: person, into: other) }
        if Self.limit(n) < Self.limit(old) { try tooMany([person], n) }         // "Max or Milo", twice in a photo, becomes Max
        try db.run("UPDATE person SET name=? WHERE id=?", [.text(n), .int(person)]); try log("rename", 1)
        push("Rename \(old)") { [db] in try db.run("UPDATE person SET name=? WHERE id=?", [.text(old), .int(person)]) }
    }
    public func merge(person: Int64, into to: Int64) throws {
        guard person != to else { return }
        let old = try db.run("SELECT name FROM person WHERE id=?", [.int(person)]).first?[0].s ?? ""
        let f = try db.run("SELECT id FROM face WHERE person_id=?", [.int(person)]).map { $0[0] }
        let tags = try db.run("SELECT photo_id FROM photo_person WHERE person_id=?", [.int(person)]).map { $0[0] }
        let had = Set(try db.run("SELECT photo_id FROM photo_person WHERE person_id=?", [.int(to)]).map { $0[0].i })
        let no = try db.run("SELECT face_id FROM face_rejection WHERE person_id=?", [.int(person)]).map { $0[0] }
        let noToo = Set(try db.run("SELECT face_id FROM face_rejection WHERE person_id=?", [.int(to)]).map { $0[0].i })
        let name = try db.run("SELECT name FROM person WHERE id=?", [.int(to)]).first?[0].s ?? ""; try tooMany([person, to], name)
        try db.transaction {
            try db.run("UPDATE face SET person_id=? WHERE person_id=?", [.int(to), .int(person)])
            for t in tags { try db.run("INSERT OR IGNORE INTO photo_person VALUES(?,?)", [t, .int(to)]) }
            // "Not Ana" now means "not Zoë" too, except for faces already confirmed as Zoë.
            for f in no { try db.run("INSERT OR IGNORE INTO face_rejection SELECT id,? FROM face WHERE id=? AND NOT (confirmed=1 AND person_id=?)", [.int(to), f, .int(to)]) }
            try db.run("DELETE FROM person WHERE id=?", [.int(person)]); try log("merge", f.count)
        }
        push("Join \(old)") { [db] in
            try db.run("INSERT INTO person(id,name) VALUES(?,?)", [.int(person), .text(old)])
            for i in f { try db.run("UPDATE face SET person_id=? WHERE id=?", [.int(person), i]) }
            for t in tags { try db.run("INSERT OR IGNORE INTO photo_person VALUES(?,?)", [t, .int(person)]); if !had.contains(t.i) { try db.run("DELETE FROM photo_person WHERE photo_id=? AND person_id=?", [t, .int(to)]) } }
            for r in no {
                if !noToo.contains(r.i) { try db.run("DELETE FROM face_rejection WHERE face_id=? AND person_id=?", [r, .int(to)]) }
                try db.run("INSERT OR IGNORE INTO face_rejection SELECT id,? FROM face WHERE id=?", [.int(person), r])
            }
        }
    }

    /// A face the detector missed. `box` is normalised with the origin at the bottom left of the upright photo.
    @discardableResult public func addFace(photo: Int64, box: CGRect, name raw: String, embedding: Data = Data(), thumb: Data = Data(), quality: Double = 0, cat: Bool = false) throws -> Int64 {
        let r = box.standardized.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !r.isNull, r.width > 0.002, r.height > 0.002 else { throw DBError(description: "That box is too small.") }
        let name = try Self.clean(name: raw), known = try find(name)
        _ = try checked([], person: known, name: name, new: 1, photo: photo)
        var p: Int64 = 0, id: Int64 = 0
        try db.transaction {
            p = try person(named: name); id = try db.nextID("face")
            try db.run("INSERT INTO face(id,photo_id,x,y,w,h,quality,model,embedding,thumb,person_id,confirmed,manual) VALUES(?,?,?,?,?,?,?,?,?,?,?,1,1)",
                       [.int(id), .int(photo), .real(r.minX), .real(r.minY), .real(r.width), .real(r.height), .real(quality), .text(Embedder.id(cat: cat)), .blob(embedding), .blob(thumb), .int(p)])
            try log("addface", 1)
        }
        push("Add face") { [self, id, p] in try db.run("DELETE FROM face WHERE id=?", [.int(id)]); if known == nil { try forget(p) } }
        return id
    }
    /// Moves a box. The matching data must come from the new place, so it is replaced too (empty if no face was found there).
    public func resize(face: Int64, to box: CGRect, embedding: Data = Data(), thumb: Data = Data(), quality: Double = 0, cat: Bool = false) throws {
        let cols = "x=?,y=?,w=?,h=?,manual=?,embedding=?,thumb=?,quality=?,model=?,suggested_id=?,score=?"
        guard let o = try db.run("SELECT x,y,w,h,manual,embedding,thumb,quality,model,suggested_id,score FROM face WHERE id=?", [.int(face)]).first else { return }
        let r = box.standardized.intersection(CGRect(x: 0, y: 0, width: 1, height: 1)); guard !r.isNull, r.width > 0.002, r.height > 0.002 else { throw DBError(description: "That box is too small.") }
        try db.run("UPDATE face SET \(cols) WHERE id=?", [.real(r.minX), .real(r.minY), .real(r.width), .real(r.height), .int(1), .blob(embedding), .blob(thumb), .real(quality), .text(Embedder.id(cat: cat)), .null, .null, .int(face)]); try log("correct", 1)
        // A named box that moved: the file's box is to follow (3, see FromSidecars).
        try db.run("INSERT OR REPLACE INTO unsaved SELECT f.photo_id,n.name,3 FROM face f JOIN person n ON n.id=f.person_id WHERE f.id=? AND f.confirmed=1", [.int(face)])
        push("Resize box") { [db] in try db.run("UPDATE face SET \(cols) WHERE id=?", o + [.int(face)]) }
    }

    // MARK: photos that were replaced by a different one

    private func onPhoto(_ title: String, _ photo: Int64, _ body: () throws -> Void) throws {
        let id: [SQLValue] = [.int(photo)], faces = try db.run("SELECT * FROM face WHERE photo_id=?", id), tags = try db.run("SELECT * FROM photo_person WHERE photo_id=?", id)
        let no = try db.run("SELECT * FROM face_rejection WHERE face_id IN (SELECT id FROM face WHERE photo_id=?)", id), held = try db.int("SELECT held FROM photo WHERE id=?", id), stars = try db.run("SELECT stars,stars_c1,stars_file FROM photo WHERE id=?", id).first ?? [.null, .null, .null]
        try db.transaction { try body(); try db.run("UPDATE photo SET held=0 WHERE id=?", id); try log("correct", 1) }
        push(title) { [db] in
            try db.run("DELETE FROM face WHERE photo_id=?", id); try db.run("DELETE FROM photo_person WHERE photo_id=?", id)
            for f in faces { try db.run("INSERT INTO face VALUES(\(f.map { _ in "?" }.joined(separator: ",")))", f) }
            for t in tags { try db.run("INSERT INTO photo_person VALUES(?,?)", t) }; for r in no { try db.run("INSERT INTO face_rejection VALUES(?,?)", r) }
            try db.run("UPDATE photo SET held=?,stars=?,stars_c1=?,stars_file=? WHERE id=?", [.int(held)] + stars + id)
        }
    }
    /// The names still fit, for example after the photo was cropped or edited.
    public func keepNames(photo: Int64) throws {
        try onPhoto("Keep names", photo) {
            let f = try faces(photo: photo), old = Set(try db.run("SELECT id FROM face WHERE photo_id=? AND stale=1", [.int(photo)]).map { $0[0].i })
            for n in f where !old.contains(n.id) && !n.confirmed && f.contains(where: { old.contains($0.id) && overlap($0.box, n.box) >= 0.5 }) { try db.run("DELETE FROM face WHERE id=?", [.int(n.id)]) }
            try db.run("UPDATE face SET stale=0 WHERE photo_id=?", [.int(photo)])
        }
    }
    /// It is another photo: removes the names and boxes of the old one.
    public func clearNames(photo: Int64) throws {
        try onPhoto("Remove old names", photo) { try db.run("DELETE FROM face WHERE photo_id=? AND stale=1", [.int(photo)]); try db.run("DELETE FROM photo_person WHERE photo_id=?", [.int(photo)]); try db.run("UPDATE photo SET stars=NULL,stars_c1=NULL,stars_file=NULL WHERE id=?", [.int(photo)]) }
    }

    /// Takes a name out of FaceTag: off every photo in every folder. Its faces become unnamed ones again. The .xmp files lose it at the next write.
    public func deleteName(person: Int64) throws {
        guard let name = try db.run("SELECT name FROM person WHERE id=?", [.int(person)]).first?[0].s else { return }
        let id: [SQLValue] = [.int(person)]
        let faces = try db.run("SELECT person_id,confirmed,cluster_id,id FROM face WHERE person_id=?", id)
        let tags = try db.run("SELECT photo_id,person_id FROM photo_person WHERE person_id=?", id)
        let no = try db.run("SELECT face_id,person_id FROM face_rejection WHERE person_id=?", id)
        try db.transaction {
            for f in faces { try db.run("UPDATE face SET person_id=NULL,confirmed=0,cluster_id=coalesce(cluster_id,?) WHERE id=?", [.int(try freshGroup()), f[3]]) }
            try db.run("DELETE FROM photo_person WHERE person_id=?", id)
            try db.run("DELETE FROM person WHERE id=?", id); try log("correct", max(1, faces.count + tags.count))
        }
        push("Delete \(name)") { [db] in
            try db.run("INSERT INTO person(id,name) VALUES(?,?)", [.int(person), .text(name)])
            for f in faces { try db.run("UPDATE face SET person_id=?,confirmed=?,cluster_id=? WHERE id=?", f) }
            for t in tags { try db.run("INSERT OR IGNORE INTO photo_person VALUES(?,?)", t) }
            for r in no { try db.run("INSERT OR IGNORE INTO face_rejection SELECT id,? FROM face WHERE id=?", [r[1], r[0]]) }
        }
    }

    /// Several names and unnamed groups at once. The names go as with Delete Name, their faces stay; the faces of the groups are deleted.
    public func delete(people: [Int64], groups: [Int64]) throws {
        let ids = try groups.flatMap { try faces(group: $0).map(\.id) }          // before the names go: their faces may join these groups
        try together("Delete \(people.count + groups.count) Selected") {
            for p in people { try deleteName(person: p) }
            if !ids.isEmpty { try delete(ids) }
        }
    }

    /// Several names and unnamed groups at once: the names go, and all these faces are ignored.
    public func ignore(people: [Int64], groups: [Int64]) throws {
        var ids = try groups.flatMap { try faces(group: $0).map(\.id) }
        try together("Ignore \(people.count + groups.count) Selected") {
            for p in people {
                ids += try db.run("SELECT id FROM face WHERE person_id=? AND confirmed=1", [.int(p)]).map { $0[0].i }
                try deleteName(person: p)
            }
            if !ids.isEmpty { try ignore(ids) }
        }
    }

    /// Someone who is in the photo without a visible face.
    public func tag(photos: [Int64], name raw: String) throws {
        let known = try find(try Self.clean(name: raw))
        var p: Int64 = 0, new: [Int64] = []
        // In one step, so that a scan at work beside this cannot take the same number for someone else.
        try db.transaction {
            p = try person(named: raw)
            new = try photos.filter { try db.int("SELECT count(*) FROM photo_person WHERE photo_id=? AND person_id=?", [.int($0), .int(p)]) == 0 }
            for i in new { try db.run("INSERT INTO photo_person VALUES(?,?)", [.int(i), .int(p)]) }; try log("tagphoto", new.count)
        }
        push("Tag \(new.count) photos") { [self] in for i in new { try db.run("DELETE FROM photo_person WHERE photo_id=? AND person_id=?", [.int(i), .int(p)]) }; if known == nil { try forget(p) } }
    }
    public func untag(photo: Int64, person: Int64) throws {
        try db.run("DELETE FROM photo_person WHERE photo_id=? AND person_id=?", [.int(photo), .int(person)]); try log("correct", 1)
        push("Remove tag") { [db] in try db.run("INSERT OR IGNORE INTO photo_person VALUES(?,?)", [.int(photo), .int(person)]) }
    }
}

/// Which faces are ticked. Works with face numbers, not positions, so a list that changes underneath cannot select the wrong face.
public struct Selection: Equatable, Sendable {
    public var ids: Set<Int64> = [], anchor: Int64?
    public init(_ ids: Set<Int64> = []) { self.ids = ids }
    public mutating func click(_ id: Int64, shift: Bool, order: [Int64]) {
        if shift, let a = anchor.flatMap({ order.firstIndex(of: $0) }), let b = order.firstIndex(of: id) {
            let r = order[min(a, b)...max(a, b)]; if ids.contains(id) { ids.subtract(r) } else { ids.formUnion(r) }
        } else { ids.formSymmetricDifference([id]) }
        anchor = id
    }
    /// After a refresh: what is gone is no longer ticked, and nothing new is ticked.
    public mutating func refresh(_ order: [Int64]) { ids.formIntersection(order) }
}
