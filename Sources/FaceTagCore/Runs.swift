import Foundation

/// Everything shown at the end of a run. Saved in the database, never in a photo folder.
public struct RunReport: Codable, Sendable {
    public struct Line: Codable, Sendable, Hashable { public var file: String, status: String, note: String }
    public var kind = "", folder = "", status = "running", started = Date(), ended: Date?
    // scan
    public var filesFound = 0, eligible = 0, new = 0, changed = 0, missing = 0, scanned = 0, skippedUnchanged = 0, failed = 0, facesFound = 0
    // library, for this folder
    public var facesConfirmed = 0, facesSuggested = 0, facesUnknown = 0, facesIgnored = 0, namedPeople = 0, unnamedGroups = 0, singleFaces = 0, photosWithTags = 0
    public var perPerson: [String: Int] = [:]
    public var actions: [String: Int] = [:]          // manual work since the previous report
    // metadata
    public var created = 0, updated = 0, unchanged = 0, skipped = 0, conflicts = 0, writeFailed = 0
    public var pathsWritten = 0, nonXMPWrites = 0, audit = "", lines: [Line] = [], next: [String] = []

    public var seconds: Double { (ended ?? Date()).timeIntervalSince(started) }
    public var title: String { ["scan": "Scan", "write": "Write names", "rollback": "Undo write"][kind] ?? kind }

    public func text(id: Int64) -> String {
        let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .medium
        var o = ["FaceTag report \(id): \(title)", "Status: \(status)", "Folder: \(folder)", "Started: \(f.string(from: started))", "Ended: \(ended.map(f.string) ?? "not finished")", String(format: "Duration: %.1f s", seconds), ""]
        if kind == "scan" {
            o += ["SCAN", "Files found: \(filesFound) (\(filesFound - eligible) not supported photos)", "Photos: \(eligible) (new \(new), changed \(changed), missing \(missing))", "Scanned now: \(scanned)", "Skipped, already done: \(skippedUnchanged)", "Failed: \(failed)", "Faces found now: \(facesFound)"]
            if scanned > 0 { o.append(String(format: "Speed: %.1f photos per second", Double(scanned) / max(seconds, 0.1))) }
            o += ["", "METADATA", "No names were written in this run.", ""]
        } else {
            o += ["METADATA", "Sidecars created: \(created)", "Updated: \(updated)", "Already correct: \(unchanged)", "Skipped: \(skipped)", "Conflicts: \(conflicts)", "Failed: \(writeFailed)", ""]
        }
        o += ["FACES IN THIS FOLDER", "Confirmed: \(facesConfirmed)", "Suggested, not confirmed: \(facesSuggested)", "Unknown: \(facesUnknown)", "Ignored: \(facesIgnored)", "Named people: \(namedPeople)", "Unnamed groups: \(unnamedGroups), plus \(singleFaces) single faces", "Photos with confirmed names: \(photosWithTags)", ""]
        if !perPerson.isEmpty { o += ["PHOTOS PER PERSON (confirmed)"] + perPerson.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map { "\($0.key): \($0.value)" } + [""] }
        if !actions.isEmpty { o += ["YOUR CHANGES SINCE THE LAST REPORT"] + actions.sorted { $0.key < $1.key }.map { "\(Self.words[$0.key] ?? $0.key): \($0.value)" } + [""] }
        o += ["SAFETY CHECK", audit, ""]
        if !lines.isEmpty { o += ["DETAILS"] + lines.map { "\($0.status): \($0.file)\($0.note.isEmpty ? "" : " (\($0.note))")" } + [""] }
        if !next.isEmpty { o += ["NEXT STEPS"] + next.map { "- " + $0 } }
        return o.joined(separator: "\n") + "\n"
    }
    static let words = ["keyword": "Keywords changed", "confirm": "Faces confirmed", "correct": "Faces corrected", "split": "Faces split off", "merge": "Faces merged", "ignore": "Faces ignored or restored", "delete": "Face boxes deleted", "addface": "Missed faces added", "tagphoto": "Photos tagged without a face", "rename": "People renamed", "undo": "Undo used", "exemplar": "Example faces changed"]

    public func csv() -> String {
        func q(_ s: String) -> String { let t = "=+-@".contains(s.first ?? " ") ? "'" + s : s; return "\"" + t.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        return "section,item,value,note\n" + (perPerson.sorted { $0.key < $1.key }.map { "person,\(q($0.key)),\($0.value)," } + lines.map { "file,\(q($0.file)),\($0.status),\(q($0.note))" }).joined(separator: "\n") + "\n"
    }
}

/// Runs jobs and keeps their reports.
public final class Runs {
    let db: Database, model: URL
    public init(db: Database, model: URL) { self.db = db; self.model = model }

    func begin(_ r: RunReport, _ root: Int64?) throws -> Int64 {
        try db.run("INSERT INTO run(kind,root_id,started,status,report) VALUES(?,?,?,?,?)", [.text(r.kind), .opt(root), .real(r.started.timeIntervalSince1970), .text(r.status), .text(try json(r))]); return db.lastID
    }
    private func json(_ r: RunReport) throws -> String { String(decoding: try JSONEncoder().encode(r), as: UTF8.self) }
    func save(_ r: RunReport, _ id: Int64) throws { try db.run("UPDATE run SET ended=?,status=?,report=? WHERE id=?", [r.ended.map { .real($0.timeIntervalSince1970) } ?? .null, .text(r.status), .text(try json(r)), .int(id)]) }

    public func history() throws -> [(id: Int64, root: Int64?, report: RunReport)] {
        try db.run("SELECT id,root_id,report FROM run ORDER BY id DESC").compactMap { r in (try? JSONDecoder().decode(RunReport.self, from: Data(r[2].s.utf8))).map { (r[0].i, r[1].isNull ? nil : r[1].i, $0) } }
    }

    /// Only one scan and one write at a time with the same database. They can run side by side: a scan never changes a file, and a write only
    /// uses what the user confirmed. Work that needs both to stand still takes both. The system frees a lock if the program dies.
    final class Lock {
        enum Work: String { case scan = ".lock", write = ".write.lock" }
        private let fd: Int32
        init?(_ db: Database, _ w: Work = .scan) {
            fd = open(db.path + w.rawValue, O_RDWR | O_CREAT | O_CLOEXEC, 0o600); if fd < 0 { return nil }
            if flock(fd, LOCK_EX | LOCK_NB) != 0 { close(fd); return nil }
        }
        deinit { close(fd) }
    }
    private func lock(_ w: Lock.Work = .scan) throws -> Lock {
        guard let l = Lock(db, w) else { throw DBError(description: w == .scan ? "FaceTag is already scanning. Wait until it has finished." : "FaceTag is already writing names. Wait until it has finished.") }
        if w == .write { try db.run("PRAGMA busy_timeout=30000") }        // a scan may be saving its results
        return l
    }

    /// Every file in the folder except sidecars: size, time, permissions and file number.
    static func inventory(_ folder: String) -> [String: String] {
        var o: [String: String] = [:]; guard let e = FileManager.default.enumerator(atPath: folder) else { return o }
        for case let p as String in e where (p as NSString).pathExtension.lowercased() != "xmp" && (p as NSString).lastPathComponent != ".DS_Store" {
            var s = stat(); if lstat(folder + "/" + p, &s) == 0 { o[p] = s.st_mode & S_IFMT == S_IFDIR ? "folder \(s.st_mode)" : SidecarWriter.fingerprint(folder + "/" + p) }
        }
        return o
    }
    /// Compares the folder with an earlier inventory and says so in the report.
    private func audit(_ r: inout RunReport, _ folder: String, _ before: [String: String], _ start: String) {
        guard Scanner.isFolder(folder) else { r.audit = start + " The folder went offline, so its other files could not be checked."; return }
        let after = Self.inventory(folder), diff = Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }.sorted()
        r.nonXMPWrites = diff.count
        r.audit = start + (diff.isEmpty ? " All \(after.count) other files and folders were compared before and after (name, size, time, permissions): no change. Their contents were not checksummed."
            : " \(diff.count) other files changed, appeared or disappeared while this ran. FaceTag only writes sidecars, but check them.")
        r.lines += diff.prefix(20).map { .init(file: $0, status: "changed", note: before[$0] == nil ? "appeared during the run" : after[$0] == nil ? "disappeared during the run" : "changed during the run") }
    }

    /// At start-up: settle half-finished writes and mark runs that never ended. Does nothing while another FaceTag is working.
    /// Returns how many writes and undos were settled; that can change sidecars.
    @discardableResult public func recover() throws -> Int {
        guard let l = Lock(db), let w = Lock(db, .write) else { return 0 }; defer { withExtendedLifetime((l, w)) {} }
        var settled = 0; for root in try Library(db: db).roots(all: true) { settled += try SidecarWriter(db: db, root: root).recover() }
        if settled > 0 { try recount() }
        for h in try history() where h.report.ended == nil {
            var r = h.report; r.status = "interrupted"; r.ended = r.started; r.next = ["Run it again. Finished work is kept."]
            if r.kind == "write" { try count(&r, h.id) }
            if let root = h.root { try library(&r, root) }
            r.audit = "The run stopped before its safety check. \(r.audit)"; try save(r, h.id)
        }
        return settled
    }
    /// Brings the write reports up to date after something was settled.
    func recount() throws { for h in try history() where h.report.kind == "write" && h.report.ended != nil { var r = h.report; try count(&r, h.id); try save(r, h.id) } }

    private func library(_ r: inout RunReport, _ root: Int64) throws {
        let a: [SQLValue] = [.int(root)], from = "FROM face f JOIN photo p ON p.id=f.photo_id WHERE p.root_id=? AND p.missing=0"
        func n(_ s: String) throws -> Int { Int(try db.int(s, a)) }
        r.facesConfirmed = try n("SELECT count(*) \(from) AND confirmed=1")
        r.facesIgnored = try n("SELECT count(*) \(from) AND ignored=1")
        r.facesSuggested = try n("SELECT count(*) \(from) AND confirmed=0 AND ignored=0 AND suggested_id IS NOT NULL")
        r.facesUnknown = try n("SELECT count(*) \(from) AND confirmed=0 AND ignored=0 AND suggested_id IS NULL")
        r.unnamedGroups = try n("SELECT count(*) FROM (SELECT 1 \(from) AND confirmed=0 AND ignored=0 GROUP BY cluster_id HAVING count(*)>1)")
        r.singleFaces = try n("SELECT count(*) FROM (SELECT 1 \(from) AND confirmed=0 AND ignored=0 GROUP BY cluster_id HAVING count(*)=1)")
        r.perPerson = [:]
        for x in try db.run("SELECT n.name,count(*) FROM (SELECT f.photo_id q,f.person_id w \(from) AND f.confirmed=1 UNION SELECT t.photo_id,t.person_id FROM photo_person t JOIN photo p ON p.id=t.photo_id WHERE p.root_id=? AND p.missing=0) JOIN person n ON n.id=w GROUP BY n.id", a + a) { r.perPerson[x[0].s] = Int(x[1].i) }
        r.namedPeople = r.perPerson.count
        r.photosWithTags = Int(try db.int("SELECT count(*) FROM (SELECT f.photo_id \(from) AND f.confirmed=1 UNION SELECT t.photo_id FROM photo_person t JOIN photo p ON p.id=t.photo_id WHERE p.root_id=? AND p.missing=0)", a + a))
        let last = try db.run("SELECT coalesce(max(ended),0) FROM run WHERE started<?", [.real(r.started.timeIntervalSince1970)]).first?[0].d ?? 0
        r.actions = [:]
        for x in try db.run("SELECT kind,sum(faces) FROM action WHERE time>? GROUP BY kind", [.real(last)]) { r.actions[x[0].s] = Int(x[1].i) }
    }

    public func scan(_ folder: String, readers: Int, control: RunControl = RunControl(), progress: @escaping (String, ScanProgress) -> Void = { _, _ in }) -> (Int64, RunReport) {
        var r = RunReport(); r.kind = "scan"; r.folder = folder; var id: Int64 = 0, root: Int64?
        do {
            let busy = try lock(); defer { withExtendedLifetime(busy) {} }
            id = try begin(r, nil)
            let s = Scanner(db: db); var start = ScanProgress(); start.note("Looking for photos in \(folder)"); progress("Looking for photos", start)
            let (rid, l) = try s.list(folder); root = rid
            try db.run("UPDATE run SET root_id=? WHERE id=?", [.int(rid), .int(id)])
            r.filesFound = l.files; r.eligible = l.seen; r.new = l.added; r.changed = l.changed; r.missing = l.missing
            start.note("Found \(l.seen) photos: \(l.added) new, \(l.changed) changed, \(l.missing) missing")
            if l.recognised > 0 { start.note("\(l.recognised) of the new photos were tagged before in another folder. Their names came along."); r.next.append("\(l.recognised) photos were tagged before in another folder. Their names came along, so you do not have to name them again.") }
            var fromFiles = try s.readSidecars(root: rid); let fromSession = try s.readSessions(root: rid); var settled = try s.catchUp(root: rid)
            if fromSession > 0 { start.note("\(fromSession) names were taken from a Capture One session") }
            if fromFiles > 0 { start.note("\(fromFiles) names were read from .xmp files") }
            var last = Date(), grouped = Date.distantPast, pause = 0.0, times = 0
            func read(_ title: String, closer: Bool, _ log: [String], _ tell: @escaping (ScanProgress) -> Void) throws -> ScanProgress {
                var known = 0
                return try s.process(root: rid, model: model, readers: readers, closer: closer, control: control, log: log) { q in
                    // Group what was found so far, so it can be seen and named during the scan. Takes at most about a tenth of the time.
                    var p = q
                    if p.faces > known, p.done + p.errors < p.total, Date().timeIntervalSince(grouped) > max(1.5, pause) {
                        let t = Date(); if (try? Clusterer().run(self.db)) != nil { times += 1; known = p.faces }
                        grouped = Date(); pause = grouped.timeIntervalSince(t) * 10
                    }
                    p.grouped = times
                    progress(title, p); tell(p)
                    if Date().timeIntervalSince(last) > 5 { last = Date(); try? self.save(r, id) }
                }
            }
            var p = try read("Finding faces", closer: false, start.log) { r.scanned = $0.done; r.failed = $0.errors; r.facesFound = $0.faces }
            r.scanned = p.done; r.failed = p.errors; r.facesFound = p.faces; r.skippedUnchanged = r.eligible - p.total
            fromFiles += p.named; settled += try s.catchUp(root: rid)
            if !control.cancelled { p.note("Grouping faces and looking for people you have named"); progress("Grouping faces", p); try Clusterer().run(db); times += 1 }
            if !p.offline, !p.cancelled, !control.cancelled {
                // Then the photos where nobody was found. This is slow, so it comes last, when the others can already be named.
                p.note("Searching the photos without a face more thoroughly"); let (found, failed) = (r.facesFound, r.failed)
                let c = try read("Looking closer where no face was found", closer: true, p.log) { r.facesFound = found + $0.faces; r.failed = failed + $0.errors }
                r.facesFound = found + c.faces; r.failed = failed + c.errors
                if c.total > 0 { r.next.append("\(c.done) photos without a face were searched more thoroughly: \(c.faces) faces found.") }
                fromFiles += c.named; settled += try s.catchUp(root: rid)
                if c.faces > 0, !control.cancelled { progress("Grouping faces", c); try Clusterer().run(db) }
                p.errors += c.errors; p.offline = c.offline; p.cancelled = c.cancelled
            }
            if fromFiles > 0 { r.next.append("\(fromFiles) names were taken over from .xmp files.") }
            if settled > 0 { r.next.append("\(settled) faces were named, ignored or deleted before in another folder. That was used here too.") }
            r.status = p.offline ? "partial: the folder went offline" : p.cancelled || control.cancelled ? "cancelled" : !l.complete || p.errors > 0 ? "completed with problems" : "completed"
            if p.offline || p.cancelled { r.next.append("Scan again to continue. Finished photos are not repeated.") }
            if l.gone > 0 { r.next.append("\(l.gone) photos are no longer where they were. If you moved them inside this folder, their names came along.") }
            if !l.complete { r.next.append("Part of the folder could not be read, so nothing was marked as missing.") }
            r.lines = try db.run("SELECT rel_path,error FROM photo WHERE root_id=? AND status='error' AND missing=0", [.int(rid)]).map { .init(file: $0[0].s, status: "failed", note: $0[1].s) }
        } catch { r.status = "failed"; r.lines.append(.init(file: folder, status: "failed", note: "\(error)")); r.next.append("Check that the folder is connected, then scan again.") }
        if let root, let n = try? db.int("SELECT count(*) FROM photo WHERE root_id=? AND held=1 AND missing=0", [.int(root)]), n > 0 { r.next.append("\(n) photos were replaced by a different one since you named them. Check them in Photos, Replaced. Their names are not written until then.")
            if let row = try? Library(db: db).roots(all: true).first(where: { $0.id == root }), let old = try? SidecarWriter(db: db, root: row).outdated(), !old.isEmpty {
                r.next.append("\(old.count) of them still have an .xmp file with the old names. Do not import those yet: decide in Photos, Replaced, then write names again.")
                r.lines += old.map { .init(file: $0, status: "old names", note: "the photo was replaced; \(SidecarWriter.warning)") }
            }
        }
        r.audit = "Scanning opens photos for reading only. FaceTag has one component that can write in a photo folder, and scanning does not use it. Photo checksums were not calculated in this run."
        if let root { try? library(&r, root); if r.unnamedGroups > 0 { r.next.append("Name the \(r.unnamedGroups) unnamed groups in People.") }; if r.facesSuggested > 0 { r.next.append("Check \(r.facesSuggested) suggested matches in Photos, Suggestions.") } }
        r.ended = Date(); try? save(r, id); return (id, r)
    }

    /// Looks again, more thoroughly, for faces in one photo. Everything decided stays. Returns how many faces it added.
    public func again(photo: Int64) throws -> Int {
        let busy = try lock(); defer { withExtendedLifetime(busy) {} }; let id: [SQLValue] = [.int(photo)]
        guard let r = try db.run("SELECT p.root_id,r.path,p.rel_path,p.size,p.mtime,p.mark,p.status FROM photo p JOIN library_root r ON r.id=p.root_id WHERE p.id=?", id).first else { throw DBError(description: "This photo is not in the list any more.") }
        var s = stat(); guard lstat(r[1].s + "/" + r[2].s, &s) == 0 else { throw DBError(description: "This photo cannot be opened. Is the drive connected?") }
        let t = Double(s.st_mtimespec.tv_sec) + Double(s.st_mtimespec.tv_nsec) / 1e9, mark = Scanner.mark(s, Scanner.keepsNumbers(r[1].s))
        guard r[6].s == "done", s.st_size == r[3].i, abs(t - r[4].d) <= Scanner.slack, mark == nil || r[5].isNull || mark == r[5].s else { throw DBError(description: "This photo changed since it was scanned. Use Scan Again on its folder.") }
        let before = try db.int("SELECT count(*) FROM face WHERE photo_id=?", id); _ = try Library(db: db).lookAgain(photos: [photo])
        let p = try Scanner(db: db).process(root: r[0].i, model: model, readers: 1, only: photo) { _ in }
        guard p.done == 1 else { throw DBError(description: "This photo could not be read. Is the drive connected?") }
        try Clusterer().run(db); return Int(try db.int("SELECT count(*) FROM face WHERE photo_id=?", id) - before)
    }

    private func count(_ r: inout RunReport, _ id: Int64) throws {
        r.pathsWritten = r.created + r.updated
    }

    public func write(_ items: [SidecarWriter.Item], root: RootRow, control: RunControl = RunControl(), progress: (Int, Int) -> Void = { _, _ in }) -> (Int64, RunReport) {
        var r = RunReport(); r.kind = "write"; r.folder = root.path; var id: Int64 = 0
        do {
            let busy = try lock(.write); defer { withExtendedLifetime(busy) {} }
            id = try begin(r, root.id); let w = SidecarWriter(db: db, root: root), before = Self.inventory(root.path); try w.recover(); var stopped = false, bad = 0
            for (n, it) in items.enumerated() {
                if !control.proceed() { stopped = true; break }
                var s = it.status, note = it.note
                if s == .create || s == .update { (s, note) = w.write(it, run: id) }
                switch s { case .create: r.created += 1; case .update: r.updated += 1; case .unchanged: r.unchanged += 1; case .skipped: r.skipped += 1; case .conflict: r.conflicts += 1; case .failed: r.writeFailed += 1 }
                if s == .conflict || s == .skipped || s == .failed || !note.isEmpty { r.lines.append(.init(file: it.sidecar, status: s.rawValue, note: note)) }
                bad = s == .failed || (s == .conflict && !Scanner.isFolder(root.path)) ? bad + 1 : 0
                if bad >= 5 { stopped = true; r.next.append("Stopped after 5 failures in a row. Check the connection, then preview and write again."); break }
                if n % 5 == 0 { progress(n, items.count) }
            }
            r.status = control.cancelled ? "cancelled" : stopped ? "partial" : r.writeFailed + r.conflicts > 0 ? "completed with problems" : "completed"
            try w.recover(); try count(&r, id)
            audit(&r, root.path, before, "\(r.pathsWritten) sidecars written and read back correctly.")
        } catch { r.status = "failed"; r.lines.append(.init(file: root.path, status: "failed", note: "\(error)")) }
        if r.created + r.updated > 0 { r.next.append("Move the photos together with their .xmp files, then load their metadata in LightCraft before editing them.") }
        if r.conflicts + r.skipped > 0 { r.next.append("See the details for sidecars that were left alone.") }
        try? library(&r, root.id); r.ended = Date(); try? save(r, id); return (id, r)
    }

    /// Throws if a file here would be inside a photo folder, however the path is spelled.
    public func checkOutside(_ url: URL) throws {
        let parent = Scanner.clean(url.deletingLastPathComponent().path), roots = try Library(db: db).roots(all: true)
        func id(_ p: String) -> String? { var s = stat(); return stat(p, &s) == 0 ? "\(s.st_dev):\(s.st_ino)" : nil }
        let bad = Set(roots.compactMap { id($0.path) }); var p = parent
        while true {
            if let i = id(p), bad.contains(i) { throw DBError(description: "Choose a place outside your photo folders.") }
            if p == "/" || p.isEmpty { break }; p = (p as NSString).deletingLastPathComponent
        }
        for r in roots where (parent + "/").lowercased().hasPrefix(r.path.lowercased() + "/") { throw DBError(description: "Choose a place outside your photo folders.") }
    }
    /// Saves a report. Never writes through a link or into an existing file: a new file takes the place of an older report.
    public func export(_ text: String, to url: URL) throws {
        try checkOutside(url); let folder = Scanner.clean(url.deletingLastPathComponent().path), path = folder + "/" + url.lastPathComponent
        var s = stat()
        if lstat(path, &s) == 0 {
            guard s.st_mode & S_IFMT == S_IFREG, s.st_nlink == 1 else { throw DBError(description: "That name is a link to another file. Choose another name.") }
            guard ["txt", "csv", "json"].contains(url.pathExtension.lowercased()) else { throw DBError(description: "That file is not a report. Choose another name.") }
        }
        let new = folder + "/.facetag-report-" + UUID().uuidString
        do { try Data(text.utf8).write(to: URL(fileURLWithPath: new), options: .withoutOverwriting); guard rename(new, path) == 0 else { throw DBError(description: String(cString: strerror(errno))) } } catch { unlink(new); throw error }
    }
}
