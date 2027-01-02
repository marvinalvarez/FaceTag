import Foundation

/// Intersection over union.
func overlap(_ a: CGRect, _ b: CGRect) -> CGFloat {
    let i = a.intersection(b); if i.isNull { return 0 }
    let v = i.width * i.height; return v / (a.width * a.height + b.width * b.height - v)
}

public struct ScanProgress: Sendable { public var total = 0, done = 0, errors = 0, faces = 0, named = 0; public var cancelled = false, offline = false
    public var grouped = 0               // goes up each time the faces found so far were grouped
    public var log: [String] = []        // newest last
    mutating func note(_ s: String) { log.append(s); if log.count > 200 { log.removeFirst(log.count - 200) } }
    public init(total: Int = 0) { self.total = total } }

/// Pause, resume and cancel from another thread.
public final class RunControl: @unchecked Sendable {
    private let c = NSCondition(); private var paused = false, stop = false
    public init() {}
    public var cancelled: Bool { c.lock(); defer { c.unlock() }; return stop }
    public func pause(_ on: Bool) { c.lock(); paused = on; c.broadcast(); c.unlock() }
    public func cancel() { c.lock(); stop = true; c.broadcast(); c.unlock() }
    /// Waits while paused. False means stop.
    func proceed() -> Bool { c.lock(); defer { c.unlock() }; while paused && !stop { c.wait() }; return !stop }
}

/// Finds photos and records faces. Never writes inside the photo folder.
public final class Scanner {
    static let types: Set<String> = ["nef", "dng", "jpg", "jpeg", "png", "heic", "tif", "tiff"]
    static let skipped: Set<String> = ["captureone", "#recycle", "@eadir", ".trashes"]
    let db: Database
    public init(db: Database) { self.db = db }

    /// One spelling per folder. Works for an offline folder too, by resolving the part of the path that exists.
    public static func clean(_ p: String) -> String {
        var url = URL(fileURLWithPath: p).standardizedFileURL, tail: [String] = []
        while true {
            if let r = realpath(url.path, nil) {
                defer { free(r) }
                let base = String(cString: r)
                return tail.isEmpty ? base : (base == "/" ? "" : base) + "/" + tail.reversed().joined(separator: "/")
            }
            if url.path == "/" { return p }
            tail.append(url.lastPathComponent); url.deleteLastPathComponent()
        }
    }

    static func isFolder(_ p: String) -> Bool { var d: ObjCBool = false; return FileManager.default.fileExists(atPath: p, isDirectory: &d) && d.boolValue }

    /// Which file this is and when anything about it last changed. Catches another photo of the same size and time under the same name,
    /// for example when a burst is renumbered. Only for drives that keep file numbers; nil elsewhere.
    static func mark(_ s: stat, _ keeps: Bool) -> String? { keeps ? "\(s.st_ino):\(s.st_ctimespec.tv_sec).\(s.st_ctimespec.tv_nsec)" : nil }
    static func keepsNumbers(_ folder: String) -> Bool {
        var f = statfs(); guard statfs(folder, &f) == 0 else { return false }
        return ["apfs", "hfs"].contains(withUnsafeBytes(of: &f.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) })
    }
    static let version = Embedder.modelID + " " + Embedder.catID         // in photo.model: what the photo was read with
    static let more = "more"         // in photo.model: look again, more thoroughly
    static let slack = 0.05          // seconds; drives round times a little

    func rootID(_ path: String) throws -> Int64 {
        for row in try db.run("SELECT path FROM library_root WHERE path<>? AND removed=0", [.text(path)]) {
            if case .text(let other) = row[0], (path + "/").hasPrefix(other + "/") || (other + "/").hasPrefix(path + "/") {
                throw DBError(description: "folder overlaps one already added: \(other)")
            }
        }
        try db.run("INSERT INTO library_root(path) VALUES(?) ON CONFLICT(path) DO UPDATE SET removed=0", [.text(path)])
        return try db.int("SELECT id FROM library_root WHERE path=?", [.text(path)])
    }

    public struct Listing { public var files = 0, seen = 0, added = 0, changed = 0, missing = 0, gone = 0, recognised = 0; public var complete = true }

    /// As Synchronize does in LightCraft: a photo whose file is gone leaves the catalog, with its faces and tags. A file moved
    /// inside the folder has been recognised by the listing before this, and keeps what was decided. Nothing is removed while
    /// no photo of the folder can be seen, so that a share that is not connected empties nothing.
    public func forgetMissing(root: Int64) throws -> [Int64] {
        guard let folder = try db.run("SELECT path FROM library_root WHERE id=?", [.int(root)]).first?[0].s,
              try db.int("SELECT count(*) FROM photo WHERE root_id=? AND missing=0", [.int(root)]) > 0 else { return [] }
        let gone = try db.run("SELECT id,rel_path FROM photo WHERE root_id=? AND missing<>0", [.int(root)])
            .filter { !FileManager.default.fileExists(atPath: folder + "/" + $0[1].s) }.map { $0[0].i }
        try db.transaction { for id in gone { try db.run("DELETE FROM photo WHERE id=?", [.int(id)]) } }
        return gone
    }

    /// Updates the photo list. Photos are marked missing only after a complete listing, so a NAS dropout is not a deletion.
    /// What is found is saved as the listing goes, and `saved` is told after each part: other work on the catalog, such as
    /// naming a face, goes in between, and the photos are there to be read before the last folder is listed.
    public func list(_ folder: String, saved: (_ root: Int64, _ sofar: Listing) throws -> Void = { _, _ in }) throws -> (Int64, Listing) {
        let root = Self.clean(folder)
        guard Self.isFolder(root) else { throw DBError(description: "folder not available: \(root)") }
        let state = Self.clean(URL(fileURLWithPath: db.path).deletingLastPathComponent().path) + "/"
        guard !state.hasPrefix(root + "/") else { throw DBError(description: "this folder contains FaceTag's own data; choose a photo folder") }
        let id = try rootID(root)
        var known: [String: (Int64, Int64, Double, Int64, String?)] = [:]; let keeps = Self.keepsNumbers(root)
        for r in try db.run("SELECT rel_path,id,size,mtime,missing,mark FROM photo WHERE root_id=?", [.int(id)]) {
            if case .text(let p) = r[0], case .int(let i) = r[1], case .int(let s) = r[2], case .real(let m) = r[3], case .int(let x) = r[4] { known[p] = (i, s, m, x, r[5].isNull ? nil : r[5].s) }
        }
        var out = Listing(), seen = Set<String>(), broken = false; let earlier = try decidedPhotos(); var sizes: [Int64: [(id: Int64, mtime: Double, name: String, path: String)]]?
        /// The same photo under another file name: the only one known with this size and time, and no longer there under its old name.
        func renamed(_ size: Int64, _ mtime: Double) throws -> [(id: Int64, mtime: Double)] {
            if sizes == nil {
                sizes = [:]
                for r in try db.run("SELECT p.id,p.size,p.mtime,p.rel_path,r.path FROM photo p JOIN library_root r ON r.id=p.root_id WHERE p.status='done' ORDER BY p.id DESC") { sizes![r[1].i, default: []].append((r[0].i, r[2].d, (r[3].s as NSString).lastPathComponent, r[4].s + "/" + r[3].s)) }
            }
            let same = sizes![size]?.filter { abs($0.mtime - mtime) <= 2 } ?? []; guard Set(same.map(\.name)).count == 1, !same.contains(where: { FileManager.default.fileExists(atPath: $0.path) }) else { return [] }
            let all = Set(earlier.values.flatMap { $0.map(\.id) }); return same.filter { all.contains($0.id) }.map { ($0.id, $0.mtime) }
        }
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        let walker = FileManager.default.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, _ in broken = true; return true })!
        // Reading the drive takes long: it is done outside any transaction, so that the catalog is free meanwhile.
        var found: [(rel: String, size: Int64, mtime: Double, mark: String?)] = [], told = Date()
        func save() throws {
            if !found.isEmpty {
                try db.transaction {
                    for (rel, size, mtime, mark) in found {
                        let m: SQLValue = mark.map { .text($0) } ?? .null
                        if let k = known[rel] {
                            if k.1 != size || abs(k.2 - mtime) > Self.slack || (mark != nil && k.4 != nil && mark != k.4) {
                                try db.run("UPDATE photo SET size=?,mtime=?,mark=?,status='pending',closer=0,missing=0 WHERE id=?", [.int(size), .real(mtime), m, .int(k.0)]); out.changed += 1
                            } else if k.3 != 0 || k.4 != mark { try db.run("UPDATE photo SET missing=0,mark=? WHERE id=?", [m, .int(k.0)]) }
                        } else {
                            try db.run("INSERT INTO photo(root_id,rel_path,stem,size,mtime,mark) VALUES(?,?,?,?,?,?)", [.int(id), .text(rel), .text((rel as NSString).deletingPathExtension.lowercased()), .int(size), .real(mtime), m]); out.added += 1
                            let e = try earlier[Self.key(rel, size)]?.filter({ abs($0.mtime - mtime) <= 2 }) ?? renamed(size, mtime); if !e.isEmpty { try takeOver(from: e.map(\.id), to: db.lastID); out.recognised += 1 }
                        }
                    }
                }
                found.removeAll(keepingCapacity: true)
            }
            told = Date()
            try saved(id, out)
        }
        for case let u as URL in walker {
            guard let v = try? u.resourceValues(forKeys: Set(keys)) else { broken = true; continue }
            if v.isDirectory == true { if Self.skipped.contains(u.lastPathComponent.lowercased()) { walker.skipDescendants() }; continue }
            if v.isRegularFile == true { out.files += 1 }
            guard v.isRegularFile == true, Self.types.contains(u.pathExtension.lowercased()) else { continue }
            guard let size = v.fileSize.map(Int64.init), let mtime = v.contentModificationDate?.timeIntervalSince1970 else { broken = true; continue }
            let full = u.path
            guard full.hasPrefix(root + "/") else { broken = true; continue }
            let rel = String(full.dropFirst(root.count + 1))
            var st = stat(); guard lstat(full, &st) == 0 else { broken = true; continue }
            seen.insert(rel); out.seen += 1
            found.append((rel, size, mtime, Self.mark(st, keeps)))
            if found.count >= 500 || -told.timeIntervalSinceNow > 2 { try save() }
        }
        try save()
        out.complete = !broken && Self.isFolder(root)
        if out.complete { try db.transaction { for (p, k) in known where !seen.contains(p) { try db.run("UPDATE photo SET missing=1 WHERE id=?", [.int(k.0)]); out.missing += 1; if k.3 != 1 { out.gone += 1 } } } }
        return (id, out)
    }

    private static func key(_ rel: String, _ size: Int64) -> String { "\(size)/" + (rel as NSString).lastPathComponent }
    /// Photos the user has decided something in, in any folder, also removed ones; the newest first. Where the names were all taken off, older places do not count.
    private func decidedPhotos() throws -> [String: [(id: Int64, mtime: Double)]] {
        var o: [String: [(id: Int64, mtime: Double)]] = [:], end: [String: [Double]] = [:]
        for r in try db.run("""
            SELECT id,rel_path,size,mtime,cleared FROM photo WHERE status='done' AND held=0 AND look IS NOT NULL
            AND (cleared=1 OR stars IS NOT NULL OR id IN (SELECT photo_id FROM photo_person) OR id IN (SELECT photo_id FROM face WHERE \(Self.mine))) ORDER BY id DESC
            """) {
            let k = Self.key(r[1].s, r[2].i); if end[k]?.contains(where: { abs($0 - r[3].d) <= 2 }) == true { continue }
            o[k, default: []].append((r[0].i, r[3].d)); if r[4].i == 1 { end[k, default: []].append(r[3].d) }
        }
        return o
    }
    private static let mine = "stale=0 AND (confirmed=1 OR manual=1 OR ignored<>0 OR id IN (SELECT face_id FROM face_rejection))"
    /// The same photo at another place, because it or its folder was moved, renamed or copied: same file name, size and time. What the user decided
    /// comes along, so nothing has to be named twice. If it was tagged in several places, the newest counts and older ones fill the gaps.
    /// The photo is still read, and if it looks different after all, the names are held back.
    private func takeOver(from old: [Int64], to new: Int64) throws {
        try db.run("UPDATE photo SET look=(SELECT look FROM photo WHERE id=?) WHERE id=?", [.int(old[0]), .int(new)])
        for o in old where try db.int("SELECT count(*) FROM photo WHERE id=? AND cleared=1", [.int(o)]) > 0 { try db.run("UPDATE photo SET cleared=1 WHERE id=?", [.int(new)]); break }
        // Stars that are written are in the .xmp file. The others come along; what the session at the new place says is not newer.
        for from in old { if let r = try db.run("SELECT stars,stars_file FROM photo WHERE id=? AND stars IS NOT NULL", [.int(from)]).first { if r[1].isNull || r[1].s != Stars.plain(String(r[0].i)) { try db.run("UPDATE photo SET stars=?,stars_file=? WHERE id=?", [r[0], r[1], .int(new)]) }; break } }
        var have: [(box: CGRect, cat: Bool)] = [], people = Set<Int64>()
        for o in old {
            var more: [(box: CGRect, cat: Bool)] = [], who = Set<Int64>()
            for f in try db.run("SELECT id,x,y,w,h,model,person_id FROM face WHERE photo_id=? AND \(Self.mine) ORDER BY id", [.int(o)]) {
                let b = CGRect(x: f[1].d, y: f[2].d, width: f[3].d, height: f[4].d), cat = f[5].s == Embedder.catID
                if have.contains(where: { $0.cat == cat && overlap($0.box, b) >= 0.5 }) || !f[6].isNull && people.contains(f[6].i) { continue }
                let n = SQLValue.int(try db.nextID("face")); more.append((b, cat)); if !f[6].isNull { who.insert(f[6].i) }
                try db.run("INSERT INTO face(id,photo_id,x,y,w,h,quality,model,embedding,thumb,person_id,confirmed,ignored,manual,exemplar) SELECT ?,?,x,y,w,h,quality,model,embedding,thumb,person_id,confirmed,ignored,manual,exemplar FROM face WHERE id=?", [n, .int(new), f[0]])
                try db.run("INSERT INTO face_rejection(face_id,person_id) SELECT ?,person_id FROM face_rejection WHERE face_id=?", [n, f[0]])
            }
            have += more; people.formUnion(who)
            try db.run("INSERT OR IGNORE INTO photo_person(photo_id,person_id) SELECT ?,person_id FROM photo_person WHERE photo_id=?", [.int(new), .int(o)])
        }
        try db.run("INSERT OR IGNORE INTO keyword SELECT ?,word,now FROM keyword WHERE photo_id=?", [.int(new), .int(old[0])])
        // Names taken off and not written yet: the .xmp file that came along still has them.
        try db.run("INSERT OR IGNORE INTO unsaved SELECT ?,name,0 FROM unsaved WHERE photo_id=? AND added=0", [.int(new), .int(old[0])])
    }

    /// Faces nobody decided about in this folder, but which were named, ignored or deleted in the same photo in another folder: the newest decision
    /// is used here too. `takeOver` only helps photos that are new; this is for photos that were already known here. What was decided here stays.
    /// Returns how many faces it settled.
    func catchUp(root id: Int64) throws -> Int {
        let rows = try db.run("""
            SELECT id,rel_path,size,mtime,look FROM photo p WHERE root_id=? AND status='done' AND held=0 AND cleared=0 AND missing=0 AND look IS NOT NULL
            AND (EXISTS(SELECT 1 FROM face WHERE photo_id=p.id AND NOT \(Self.decided)) OR NOT EXISTS(SELECT 1 FROM face WHERE photo_id=p.id))
            """, [.int(id)])
        if rows.isEmpty { return 0 }
        let earlier = try decidedPhotos(); var n = 0
        try db.transaction {
            for r in rows {
                let photo = r[0].i, same = earlier[Self.key(r[1].s, r[2].i)]?.filter { $0.id != photo && abs($0.mtime - r[3].d) <= 2 } ?? []
                for o in same {
                    guard let look = try db.run("SELECT look FROM photo WHERE id=?", [.int(o.id)]).first?[0].b, Detector.sameLook(look, r[4].b) else { continue }
                    for f in try db.run("SELECT f.id,x,y,w,h,model,person_id,confirmed,ignored,exemplar,manual,name FROM face f LEFT JOIN person n ON n.id=person_id WHERE photo_id=? AND stale=0 AND (confirmed=1 OR ignored<>0) ORDER BY f.id", [.int(o.id)]) {
                        let b = CGRect(x: f[1].d, y: f[2].d, width: f[3].d, height: f[4].d), cat = f[5].s == Embedder.catID
                        if f[7].i == 1, try db.int("SELECT count(*) FROM face WHERE photo_id=? AND person_id=? AND confirmed=1", [.int(photo), f[6]]) >= Library.limit(f[11].s) { continue }
                        let here = try db.run("SELECT id,x,y,w,h,model,\(Self.decided) FROM face WHERE photo_id=?", [.int(photo)])
                            .map { (id: $0[0], on: overlap(CGRect(x: $0[1].d, y: $0[2].d, width: $0[3].d, height: $0[4].d), b), cat: $0[5].s == Embedder.catID, decided: $0[6].i == 1) }
                        if let h = here.filter({ $0.on >= 0.5 && ($0.cat == cat || f[10].i == 1) }).max(by: { $0.on < $1.on }) {
                            if h.decided { continue }
                            try db.run("UPDATE face SET person_id=?,confirmed=?,ignored=?,exemplar=?,suggested_id=NULL WHERE id=?", [f[6], f[7], f[8], f[9], h.id]); n += 1
                        } else if f[10].i == 1, f[7].i == 1 {         // a box drawn by hand, where nothing was found here
                            try db.run("INSERT INTO face(id,photo_id,x,y,w,h,quality,model,embedding,thumb,person_id,confirmed,ignored,manual,exemplar) SELECT ?,?,x,y,w,h,quality,model,embedding,thumb,person_id,confirmed,ignored,manual,exemplar FROM face WHERE id=?", [.int(try db.nextID("face")), .int(photo), f[0]]); n += 1
                        }
                    }
                }
            }
        }
        return n
    }

    /// The photos to read. `closer`: the ones that were read, but where nobody was found and nobody was named, once each.
    func todo(root id: Int64, closer: Bool, only: Int64? = nil) throws -> [(Int64, String, more: Bool)] {
        let which = closer ? "status='done' AND closer=0 AND id NOT IN (SELECT photo_id FROM face) AND id NOT IN (SELECT photo_id FROM photo_person)" : "(status<>'done' OR model<>'\(Self.version)')"
        return try db.run("SELECT id,rel_path,model FROM photo WHERE root_id=? AND missing=0 AND \(which) AND (? IS NULL OR id=?) ORDER BY rel_path", [.int(id), .opt(only), .opt(only)]).map { ($0[0].i, $0[1].s, more: closer || $0[2].s == Self.more) }
    }

    /// Processes everything not done. Each batch is one transaction, so stopping at any point loses at most one batch.
    /// `closer` searches the photos without a face again, thoroughly.
    public func process(root id: Int64, model: URL, readers: Int, only: Int64? = nil, closer: Bool = false, control: RunControl = RunControl(), log: [String] = [], progress: (ScanProgress) -> Void) throws -> ScanProgress {
        guard let root = try db.run("SELECT path FROM library_root WHERE id=?", [.int(id)]).first?.first?.s else { throw DBError(description: "unknown folder") }
        let todo = try todo(root: id, closer: closer, only: only)
        let readers = todo.contains { $0.more } ? min(readers, 4) : readers        // full-size pictures need much more memory
        var p = ScanProgress(total: todo.count); p.log = log
        if todo.isEmpty { return p }
        progress(p)
        let engine = try Embedder(modelURL: model)
        let batch = todo.contains { $0.more } ? 8 : 32        // the thorough search is slow, so it shows and saves its results more often
        for start in stride(from: 0, to: todo.count, by: batch) {
            if !control.proceed() { p.cancelled = true; return p }
            let part = Array(todo[start..<min(start + batch, todo.count)])
            var found = [Result<([DetectedFace], (w: Int, h: Int, orientation: Int), Data), Error>?](repeating: nil, count: part.count)
            let lock = NSLock(); var next = 0
            DispatchQueue.concurrentPerform(iterations: max(1, readers)) { _ in
                while !control.cancelled {
                    lock.lock(); let i = next; next += 1; lock.unlock()
                    if i >= part.count { return }
                    let r = autoreleasepool { Result {
                        let u = URL(fileURLWithPath: root + "/" + part[i].1)
                        let img = try Detector.preview(u)
                        return (try part[i].more ? Detector.thorough(u, img) : Detector.everyone(Detector.faces(in: img), Detector.cats(in: img)), Detector.geometry(u), Detector.look(img))
                    } }
                    lock.lock(); found[i] = r; lock.unlock()
                }
            }
            // If the drive went away, stop and leave this batch pending rather than recording false errors.
            guard Self.isFolder(root) else { p.offline = true; return p }
            let vectors = try autoreleasepool { try engine.embed(found.flatMap { r -> [DetectedFace] in if case .success(let v)? = r { return v.0 }; return [] }) }
            var k = 0
            try db.transaction {
                for (i, item) in part.enumerated() {
                    switch found[i] {
                    case nil: continue                       // cancelled before this photo was read
                    case .failure(let e)?:
                        p.errors += 1; p.note("\(item.1): failed, \(e)")
                        try db.run("UPDATE photo SET status='error',error=? WHERE id=?", [.text("\(e)"), .int(item.0)])
                    case .success(let (faces, g, look))?:
                        try replaceFaces(photo: item.0, faces, Array(vectors[k..<(k + faces.count)]), look: look); k += faces.count; p.faces += faces.count; p.done += 1
                        p.note("\(item.1): \(faces.isEmpty ? "no faces" : faces.count == 1 ? "1 face" : "\(faces.count) faces")")
                        try db.run("UPDATE photo SET status='done',error=NULL,closer=?,model=?,width=?,height=?,orientation=? WHERE id=?", [.int(item.more ? 1 : 0), .text(Self.version), .int(Int64(g.w)), .int(Int64(g.h)), .int(Int64(g.orientation)), .int(item.0)])
                    }
                }
            }
            p.named += try readSidecars(root: id, only: Set(part.map(\.0)))
            p.named += try readSessions(root: id, only: Set(part.map(\.0)))
            progress(p)
        }
        p.cancelled = control.cancelled && p.done + p.errors < p.total
        return p
    }

    private static func similarity(_ a: Data, _ b: Data) -> Float { zip(Clusterer.floats(a), Clusterer.floats(b)).reduce(0) { $0 + $1.0 * $1.1 } }

    /// Which faces the user has decided about.
    static let decided = "(confirmed=1 OR manual=1 OR ignored<>0 OR locked=1 OR stale=1 OR id IN (SELECT face_id FROM face_rejection))"
    /// Faces the user has decided about are never dropped. A new detection at the same place updates them instead.
    /// If the file now holds a different photo, the old names stay in the database but are held back until the user has looked.
    func replaceFaces(photo: Int64, _ faces: [DetectedFace], _ vectors: [Data], look: Data) throws {
        guard let row = try db.run("SELECT look,held,status FROM photo WHERE id=?", [.int(photo)]).first else { return }
        struct Old { let id: Int64, box: CGRect, vector: Data?, manual: Bool, stale: Bool, cat: Bool }
        let decided = Self.decided
        let old = try db.run("SELECT id,x,y,w,h,embedding,manual,stale,model FROM face WHERE photo_id=? AND \(decided)", [.int(photo)]).map {
            Old(id: $0[0].i, box: CGRect(x: $0[1].d, y: $0[2].d, width: $0[3].d, height: $0[4].d), vector: $0[5].b.count == 1024 && [Embedder.modelID, Embedder.catID].contains($0[8].s) ? $0[5].b : nil, manual: $0[6].i == 1, stale: $0[7].i == 1, cat: $0[8].s == Embedder.catID) }
        let named = try db.int("SELECT (SELECT count(*) FROM face WHERE photo_id=? AND confirmed=1)+(SELECT count(*) FROM photo_person WHERE photo_id=?)", [.int(photo), .int(photo)]) > 0
        // A person and a cat at the same place are two faces, unless the box was drawn by hand and nothing is known about it.
        func match(_ f: DetectedFace, _ all: [Old]) -> Old? { let b = f.box, among = all.filter { $0.cat == f.cat || $0.vector == nil && $0.manual }; return among.max { overlap($0.box, b) < overlap($1.box, b) }.flatMap { overlap($0.box, b) >= 0.5 ? $0 : nil } }
        let agree = !zip(faces, vectors).contains { f, v in match(f, old.filter { !$0.stale }).flatMap(\.vector).map { !v.isEmpty && Self.similarity($0, v) < 0.5 } ?? false }
        // Still 'done' means the listing found the very same file: it is only read again, perhaps better than before, so nothing is in doubt.
        let same = row[2].s == "done" || !row[0].isNull && Detector.sameLook(row[0].b, look) && agree
        try db.run("UPDATE photo SET look=? WHERE id=?", [.blob(look), .int(photo)])
        try db.run("DELETE FROM face WHERE photo_id=? AND NOT \(decided)", [.int(photo)])
        var keep = old.filter { !$0.stale }
        if !same {
            if named { try db.run("UPDATE face SET stale=1 WHERE photo_id=?", [.int(photo)]); try db.run("UPDATE photo SET held=1 WHERE id=?", [.int(photo)]) }
            else { try db.run("DELETE FROM face WHERE photo_id=?", [.int(photo)]) }
            keep = []
        }
        var used = Set<Int64>()
        for (f, v) in zip(faces, vectors) {
            let geo: [SQLValue] = [.real(f.box.minX), .real(f.box.minY), .real(f.box.width), .real(f.box.height), .real(Double(f.quality)), .text(Embedder.id(cat: f.cat)), .blob(v), .blob(f.thumb)]
            if let m = match(f, keep.filter { !used.contains($0.id) }) {
                used.insert(m.id)
                try db.run("UPDATE face SET x=?,y=?,w=?,h=?,quality=?,model=?,embedding=?,thumb=? WHERE id=? AND manual=0", geo + [.int(m.id)])
            } else { try db.run("INSERT INTO face(id,x,y,w,h,quality,model,embedding,thumb,photo_id) VALUES(?,?,?,?,?,?,?,?,?,?)", [.int(try db.nextID("face"))] + geo + [.int(photo)]) }
        }
    }

    /// Points a folder at its new place, for example after moving it from the SSD to the NAS. Checks that the photos really are there.
    public func relocate(from: String, to: String) throws -> Int {
        let old = Self.clean(from), new = Self.clean(to)
        let id = try db.int("SELECT id FROM library_root WHERE path=?", [.text(old)])
        guard id != 0 else { throw DBError(description: "not a known folder: \(old)") }
        guard Self.isFolder(new) else { throw DBError(description: "folder not available: \(new)") }
        guard try db.int("SELECT count(*) FROM library_root WHERE path=?", [.text(new)]) == 0 else { throw DBError(description: "new folder was already added") }
        var n = 0, wrong = 0, now: [[SQLValue]] = []; let keeps = Self.keepsNumbers(new)
        for r in try db.run("SELECT rel_path,size,mtime,id FROM photo WHERE root_id=? AND missing=0", [.int(id)]) {
            guard case .text(let p) = r[0], case .int(let s) = r[1] else { continue }
            var st = stat(); guard lstat(new + "/" + p, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_size == s else { wrong += 1; continue }
            // A copy has a new number, and its time may be rounded differently. A time further off is left for the next scan to look at.
            let t = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9; n += 1
            if abs(t - r[2].d) <= 2 { now.append([.real(t), Self.mark(st, keeps).map { .text($0) } ?? .null, r[3]]) }
        }
        guard wrong == 0, n > 0 else { throw DBError(description: "\(wrong) photos missing or different in the new folder; nothing changed") }
        try db.transaction { for x in now { try db.run("UPDATE photo SET mtime=?,mark=? WHERE id=?", x) }; try db.run("UPDATE library_root SET path=? WHERE id=?", [.text(new), .int(id)]) }
        return n
    }
}
