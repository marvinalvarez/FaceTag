import CryptoKit
import Foundation

/// Keeps every face the user drew or resized by hand, with a copy of its photo, so face finding can be improved with real misses later.
/// Lives in "Manual Tags" beside the database: `log.jsonl` has one JSON object per line, `photos` the untouched copies. Never writes in a photo folder.
/// It compares the database with the log, so a tag made just before quitting, or while the drive was away, is added the next time.
public enum ManualLog {
    public struct Face: Codable, Equatable {
        public var id: Int64? = nil
        public var name: String? = nil
        public var box: [Double]
        public var quality: Double
        public var manual: Bool? = nil
        public var ignored: Bool? = nil
        public var inHandDrawnBox: Bool? = nil
    }
    public struct Entry: Codable {
        // tagged, moved (box changed), renamed, removed
        public var event: String
        // x, y, width, height as parts of the upright photo, from its bottom left
        public var time: Date
        public var face: Int64
        public var name: String? = nil
        public var box: [Double]? = nil
        // width, height and orientation of the photo as stored
        public var stored: [Int]? = nil
        public var photo: String? = nil
        public var source: String? = nil
        public var sha256: String? = nil
        public var bytes: Int64? = nil
        public var fileTime: Date? = nil
        // found or missed, by running both again now
        public var normalScan: String? = nil
        public var thoroughScan: String? = nil
        public var normalFaces: [Face]? = nil
        public var thoroughFaces: [Face]? = nil
        public var facesInPhoto: [Face]? = nil
        // a face could be recognised inside the box, so it helps to find this person elsewhere
        public var faceDataFromBox: Bool? = nil
        public var previewWidth: Int? = nil
        public var model: String? = nil
        public var app: String? = nil
        public var system: String? = nil
        public var note: String? = nil
    }
    private static let one = NSLock()
    public static func folder(_ db: Database) -> URL { URL(fileURLWithPath: db.path).deletingLastPathComponent().appendingPathComponent("Manual Tags") }
    private static func list(_ b: CGRect) -> [Double] { [b.minX, b.minY, b.width, b.height].map { ($0 * 1e5).rounded() / 1e5 } }

    /// Every entry, oldest first. A line that was cut off is left out.
    public static func entries(_ db: Database) -> [Entry] {
        guard let d = try? Data(contentsOf: folder(db).appendingPathComponent("log.jsonl")) else { return [] }
        let j = JSONDecoder(); j.dateDecodingStrategy = .iso8601; return d.split(separator: 10).compactMap { try? j.decode(Entry.self, from: Data($0)) }
    }

    /// Brings the log up to date and returns how many entries it added. Slow for a new tag, so not for the main thread.
    @discardableResult public static func sync(_ db: Database, app: String = "") throws -> Int {
        one.lock(); defer { one.unlock() }
        let rows = try db.run("""
            SELECT f.id,n.name,f.x,f.y,f.w,f.h,length(f.embedding),f.photo_id,r.path||'/'||p.rel_path,p.size,p.mtime,p.width,p.height,p.orientation
            FROM face f JOIN photo p ON p.id=f.photo_id JOIN library_root r ON r.id=p.root_id LEFT JOIN person n ON n.id=f.person_id WHERE f.manual=1 AND f.stale=0 AND f.ignored<>2 ORDER BY f.id
            """)
        let dir = folder(db); if rows.isEmpty, !FileManager.default.fileExists(atPath: dir.path) { return 0 }
        var last: [Int64: Entry] = [:]; for e in entries(db) { last[e.face] = e.event == "renamed" ? { var o = last[e.face] ?? e; o.name = e.name; return o }() : e }
        var n = 0, failed: Error?
        if !rows.isEmpty { try Runs(db: db, model: dir).checkOutside(dir.appendingPathComponent("log.jsonl")) }
        for r in rows { do {          // one photo that cannot be copied does not stop the others
            let id = r[0].i, name = r[1].isNull ? nil : r[1].s, b = CGRect(x: r[2].d, y: r[3].d, width: r[4].d, height: r[5].d), was = last[id].flatMap { $0.event == "removed" ? nil : $0 }
            var e = Entry(event: was == nil ? "tagged" : "moved", time: Date(), face: id, name: name, box: list(b)); e.app = app
            if let was, was.box == e.box { if was.name == name { continue }; e.event = "renamed"; try append(e, dir); n += 1; continue }
            let u = URL(fileURLWithPath: r[8].s); guard FileManager.default.fileExists(atPath: u.path) else { continue }        // drive away: next time
            e.source = u.path; e.stored = [Int(r[11].i), Int(r[12].i), Int(r[13].i)]; e.faceDataFromBox = r[6].i == 1024; e.model = Embedder.modelID; e.system = ProcessInfo.processInfo.operatingSystemVersionString
            e.fileTime = Date(timeIntervalSince1970: r[10].d)
            (e.sha256, e.bytes, e.photo) = try keep(u, dir)
            if e.bytes != r[9].i { e.note = "the photo changed since it was scanned" }
            e.facesInPhoto = try db.run("SELECT f.id,n.name,f.x,f.y,f.w,f.h,f.quality,f.manual,f.ignored FROM face f LEFT JOIN person n ON n.id=f.person_id WHERE f.photo_id=? AND f.stale=0 AND f.ignored<>2 ORDER BY f.x", [r[7]])
                .map { Face(id: $0[0].i, name: $0[1].isNull ? nil : $0[1].s, box: list(CGRect(x: $0[2].d, y: $0[3].d, width: $0[4].d, height: $0[5].d)), quality: $0[6].d, manual: $0[7].i == 1, ignored: $0[8].i == 1) }
            do {
                try autoreleasepool {
                    let img = try Detector.preview(u); e.previewWidth = img.width
                    func seen(_ f: [DetectedFace]) -> ([Face], String) { let s = f.map { Face(box: list($0.box), quality: Double($0.quality), inHandDrawnBox: Detector.sameFace($0.box, b)) }; return (s, s.contains { $0.inHandDrawnBox == true } ? "found" : "missed") }
                    (e.normalFaces, e.normalScan) = seen(try Detector.faces(in: img)); (e.thoroughFaces, e.thoroughScan) = seen(try Detector.thorough(u, img))
                }
            } catch { e.note = [e.note, "face finding failed: \(error)"].compactMap { $0 }.joined(separator: "; ") }
            try append(e, dir); n += 1
        } catch { failed = failed ?? error } }
        let here = Set(try db.run("SELECT id FROM face WHERE ignored<>2").map { $0[0].i })
        for (id, e) in last.sorted(by: { $0.key < $1.key }) where e.event != "removed" && !here.contains(id) { try append(Entry(event: "removed", time: Date(), face: id, name: e.name, box: e.box, app: app), dir); n += 1 }
        if let failed { throw failed }          // nothing was logged for that face, so it is tried again
        return n
    }

    /// How many photos are kept, and their size on disk.
    public static func size(_ db: Database) -> (photos: Int, bytes: Int64) {
        let u = (try? FileManager.default.contentsOfDirectory(at: folder(db).appendingPathComponent("photos"), includingPropertiesForKeys: [.fileSizeKey], options: .skipsHiddenFiles)) ?? []
        return (u.count, u.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) })
    }
    /// Deletes the copies. The log itself stays, so the same tags are not copied again.
    public static func deleteCopies(_ db: Database) throws { one.lock(); defer { one.unlock() }; let u = folder(db).appendingPathComponent("photos"); if FileManager.default.fileExists(atPath: u.path) { try FileManager.default.removeItem(at: u) } }

    /// Copies the photo once, under its checksum, however many faces are tagged in it.
    private static func keep(_ u: URL, _ dir: URL) throws -> (String, Int64, String) {
        let fm = FileManager.default, photos = dir.appendingPathComponent("photos"); try fm.createDirectory(at: photos, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for f in try fm.contentsOfDirectory(atPath: photos.path) where f.hasPrefix(".part-") { try? fm.removeItem(at: photos.appendingPathComponent(f)) }        // cut short by a crash; only one copy is made at a time
        let part = photos.appendingPathComponent(".part-\(UUID().uuidString)"); defer { try? fm.removeItem(at: part) }
        // Read-only, and written as a new file: never a link, and no locks or permissions come along.
        let from = open(u.path, O_RDONLY | O_CLOEXEC); guard from >= 0 else { throw DBError(description: "cannot read \(u.path)") }; let r = FileHandle(fileDescriptor: from, closeOnDealloc: true)
        let to0 = open(part.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600); guard to0 >= 0 else { throw DBError(description: "cannot write in \(photos.path)") }; let w = FileHandle(fileDescriptor: to0, closeOnDealloc: true)
        var sum = SHA256(), size: Int64 = 0
        while try autoreleasepool(invoking: { guard let d = try r.read(upToCount: 4 << 20), !d.isEmpty else { return false }; sum.update(data: d); size += Int64(d.count); try w.write(contentsOf: d); return true }) {}
        try w.synchronize(); let sha = sum.finalize().map { String(format: "%02x", $0) }.joined(), name = "\(sha.prefix(12))-\(u.lastPathComponent)", to = photos.appendingPathComponent(name)
        if !fm.fileExists(atPath: to.path) { try fm.moveItem(at: part, to: to) }
        return (sha, size, "photos/" + name)
    }
    private static func append(_ e: Entry, _ dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let j = JSONEncoder(); j.dateEncodingStrategy = .iso8601; j.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let u = dir.appendingPathComponent("log.jsonl"), fd = open(u.path, O_RDWR | O_CREAT | O_APPEND | O_CLOEXEC, 0o600); guard fd >= 0 else { throw DBError(description: "cannot open \(u.path)") }
        let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true), end = try h.seekToEnd(); var d = try j.encode(e) + Data([10])
        if end > 0 { try h.seek(toOffset: end - 1); if try h.read(upToCount: 1) != Data([10]) { d = Data([10]) + d } }          // after a line that was cut off
        try h.write(contentsOf: d); try h.synchronize()
    }
}
