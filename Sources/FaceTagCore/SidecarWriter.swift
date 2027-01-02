import CryptoKit
import Foundation

/// The only code in FaceTag that writes inside a photo folder. It writes .xmp files and nothing else.
public final class SidecarWriter {
    let db: Database, root: RootRow, store: URL
    public static let stagingPrefix = ".facetag-"
    /// Test hook: called at named points so tests can simulate a crash or an outside edit.
    public var hook: (String) throws -> Void = { _ in }
    var noExclusiveRename = false        // tests: behave like a drive without RENAME_EXCL and RENAME_SWAP
    struct Stopped: Error {}             // tests: thrown by the hook to stop as if the Mac lost power

    public init(db: Database, root: RootRow) {
        self.db = db; self.root = root
        store = URL(fileURLWithPath: db.path).deletingLastPathComponent().appendingPathComponent("Backups")
    }

    public enum Status: String, Codable, Sendable { case create, update, unchanged, conflict, skipped, failed }
    public struct Item: Identifiable, Codable, Sendable { public var id: String { sidecar }
        public let sidecar: String, photos: [String], names: [String]; public var status: Status, added: [String] = [], removed: [String] = [], note = "", hash: String? = nil
        /// What this change takes over from Capture One, in words, and what it was worked out from.
        public var session: [String] = []; var info: SessionInfo?, people: Set<String> = []
        /// Stars given in FaceTag that this change writes, in words, and what was given.
        public var rated = ""; var stars: Stars?
        /// Where what this change writes comes from: "facetag", "captureone", "photo" (what only the photo itself held).
        public var sources: [String] = []
        let tags: PeopleTags, managed: Managed, root: Int64, seen: [Seen]
        /// The photos with the same name that were scanned, this one among them.
        var group: [String] = []
        /// The sidecar was saved after the Capture One session last saved this photo.
        var sidecarNewer = false
        var words: [String] = [], paths: [String] = [], edits: [String: String] = [:]           // keywords, see Keywords.swift
        /// Set when the face boxes in the file were stated for a picture of another shape, and there is a box to add.
        public var boxes: BoxQuestion? }
    public struct BoxQuestion: Equatable, Codable, Sendable {
        public let canKeep: Bool        // the boxes in the file can stay, with the new one written their way
        public let chosen: BoxFix?
    }
    /// A photo as it was when it was scanned.
    struct Seen: Codable, Sendable { let file: String, size: Int64, time: Double, mark: String? }

    static func hash(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }

    /// The path, if it is safe to write. Refuses anything that is not .xmp, leaves the folder, or passes through a link.
    func guarded(_ rel: String) throws -> String {
        let parts = rel.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard (rel as NSString).pathExtension.lowercased() == "xmp", !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { throw XMPConflict(description: "refused: not a sidecar path") }
        guard Scanner.clean(root.path) == root.path, Scanner.isFolder(root.path) else { throw XMPConflict(description: "photo folder is offline or has moved") }
        var p = root.path, st = stat()
        for (i, c) in parts.enumerated() {
            p += "/" + c
            if lstat(p, &st) != 0 { if errno == ENOENT, i == parts.count - 1 { break }; throw XMPConflict(description: "cannot reach \(c)") }
            let type = st.st_mode & S_IFMT
            guard type == (i == parts.count - 1 ? S_IFREG : S_IFDIR) else { throw XMPConflict(description: "refused: \(c) is a link or not a normal file") }
        }
        return p
    }
    private func readFile(_ p: String) throws -> Data? {
        let fd = open(p, O_RDONLY | O_NOFOLLOW)
        if fd < 0 { if errno == ENOENT { return nil }; throw XMPConflict(description: "cannot read sidecar: \(String(cString: strerror(errno)))") }
        let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        return try h.readToEnd() ?? Data()
    }

    /// The names belong to the photos that were scanned. Refuses if one was replaced or removed, or a photo with the same name was added.
    /// `group`: the scanned photos with this name, of which `it` holds those the names come from.
    private func check(_ it: [Seen], group: [String], files: [String]? = nil) throws {
        let keeps = it.contains { $0.mark != nil } && Scanner.keepsNumbers(root.path)
        for p in it {
            var s = stat(); guard lstat(root.path + "/" + p.file, &s) == 0 else { throw XMPConflict(description: "\(p.file) is no longer there; scan the folder again") }
            guard s.st_size == p.size, abs(Double(s.st_mtimespec.tv_sec) + Double(s.st_mtimespec.tv_nsec) / 1e9 - p.time) <= Scanner.slack, !keeps || p.mark == nil || Scanner.mark(s, true) == p.mark else { throw XMPConflict(description: "\(p.file) changed after it was scanned; scan the folder again") }
        }
        guard let one = it.first else { return }
        let stem = (one.file as NSString).deletingPathExtension, known = Set(group.map { $0.lowercased() })
        func beside() -> [String] {
            let all = Scanner.types.flatMap { e in [stem + "." + e, stem + "." + e.uppercased()] }
            return all.filter { var s = stat(); return lstat(root.path + "/" + $0, &s) == 0 }
        }
        let there = files.map { $0.filter { Scanner.types.contains(($0 as NSString).pathExtension.lowercased()) } } ?? beside()
        if let new = there.first(where: { !known.contains($0.lowercased()) }) { throw XMPConflict(description: "\(new) was added after the scan and has the same name; scan the folder again") }
    }

    /// Names may only go beside photos FaceTag has looked at since they last changed. Until then nobody knows whether the names still fit.
    private func ready(_ it: [Seen]) throws {
        for p in it {
            let r = try db.run("SELECT status,held,size,mtime,mark FROM photo WHERE root_id=? AND rel_path=? AND missing=0", [.int(root.id), .text(p.file)]).first
            guard let r, r[2].i == p.size, r[3].d == p.time, (r[4].isNull ? nil : r[4].s) == p.mark else { throw XMPConflict(description: "\(p.file) was scanned again after the preview; preview again") }
            guard r[0].s != "error" else { throw XMPConflict(description: "FaceTag could not read \(p.file), so it cannot tell whether the names fit") }
            guard r[0].s == "done" else { throw XMPConflict(description: "\(p.file) is new or changed and has not been read yet; scan the folder again") }
            guard r[1].i == 0 else { throw XMPConflict(description: "a different photo now has this name; open Photos, Replaced, and say whether the names still fit") }
        }
    }
    /// Whether the sidecar on disk names any of these people.
    private func still(_ side: String, _ names: some Sequence<String>) -> Bool {
        guard let p = try? guarded(side), let d = try? readFile(p), let x = try? XMPEditor.read(d) else { return false }
        return !Set((x.subject + x.person).map(XMPEditor.nfc)).isDisjoint(with: names.map(XMPEditor.nfc))
    }
    static let warning = "its .xmp file still has the old names, so do not import it yet"
    /// Sidecars that still name people from a photo that was replaced. They stay as they are until the user decides and writes again.
    public func outdated(photo: Int64? = nil) throws -> [String] {
        var names: [String: Set<String>] = [:]
        for r in try db.run("SELECT p.rel_path,n.name FROM photo p JOIN (SELECT photo_id q,person_id w FROM face WHERE confirmed=1 UNION SELECT photo_id,person_id FROM photo_person) ON q=p.id JOIN person n ON n.id=w WHERE p.root_id=? AND p.held=1 AND p.missing=0 AND (? IS NULL OR p.id=?)", [.int(root.id), .opt(photo), .opt(photo)]) { names[SidecarName.at(r[0].s, in: root.path), default: []].insert(r[1].s) }
        return names.filter { still($0.key, $0.value) }.keys.sorted()
    }

    /// Whether a Capture One session has been used on any folder with photos here.
    public func hasSession() -> Bool {
        let dirs = Set(((try? db.run("SELECT rel_path FROM photo WHERE root_id=? AND missing=0", [.int(root.id)])) ?? []).map { ($0[0].s as NSString).deletingLastPathComponent })
        return dirs.contains { CaptureOne.session(in: root.path + ($0.isEmpty ? "" : "/" + $0)) }
    }

    // MARK: preview

    /// Works out every change without writing anything.
    public func plan(control: RunControl = RunControl(), progress: (Int, Int) -> Void = { _, _ in }, soFar: (_ items: [Item], _ checked: Int, _ total: Int) -> Void = { _, _, _ in }, reading: (Int, Int) -> Void = { _, _ in }) throws -> [Item] {
        var nothing = Checked()
        return try plan(&nothing, control: control, progress: progress, soFar: soFar, reading: reading)
    }

    /// As above, but after a first time it looks only at the photos something was decided about since `known` was made, and at
    /// those whose file could not be dealt with then. Returns every change, the ones found before among them.
    public func plan(_ known: inout Checked, control: RunControl = RunControl(), progress: (Int, Int) -> Void = { _, _ in }, soFar: (_ items: [Item], _ checked: Int, _ total: Int) -> Void = { _, _, _ in }, reading: (Int, Int) -> Void = { _, _ in }) throws -> [Item] {
        var changed: Set<String>? = nil          // names of the photos to look at; nil: all
        var only: Set<Int64>? = nil
        if known.complete {
            let now = try marks()
            var keys = Set(now.keys.filter { known.marks[$0] != now[$0] })
            for i in known.items where [.conflict, .skipped, .failed].contains(i.status) { keys.formUnion(i.photos.map(Checked.key).filter { now[$0] != nil }) }
            changed = keys
            only = Set(try db.run("SELECT id,rel_path FROM photo WHERE root_id=? AND missing=0", [.int(root.id)]).filter { keys.contains(Checked.key($0[1].s)) }.map { $0[0].i })
        }
        if only?.isEmpty != true { try Scanner(db: db).readSidecars(root: root.id, only: only, tick: reading) }          // FaceTag shows what the .xmp files say now, with the changes not written yet
        let current = try marks()          // as of what is read below: a change made while the files are looked at is found next time
        var tags: [Int64: Set<String>] = [:], boxes: [Int64: [(String, CGRect)]] = [:], detected: [Int64: [(String, CGRect)]] = [:]
        for r in try db.run("SELECT f.photo_id,n.name,f.x,f.y,f.w,f.h,f.manual FROM face f JOIN photo p ON p.id=f.photo_id JOIN person n ON n.id=f.person_id WHERE p.root_id=? AND f.confirmed=1 AND f.ignored=0 ORDER BY f.id", [.int(root.id)]) {
            tags[r[0].i, default: []].insert(r[1].s); boxes[r[0].i, default: []].append((r[1].s, CGRect(x: r[2].d, y: r[3].d, width: r[4].d, height: r[5].d)))
            if r[6].i == 0 { detected[r[0].i, default: []].append((r[1].s, CGRect(x: r[2].d, y: r[3].d, width: r[4].d, height: r[5].d))) }
        }
        for r in try db.run("SELECT t.photo_id,n.name FROM photo_person t JOIN photo p ON p.id=t.photo_id JOIN person n ON n.id=t.person_id WHERE p.root_id=?", [.int(root.id)]) { tags[r[0].i, default: []].insert(r[1].s) }
        var adds: [Int64: Set<String>] = [:], removes: [Int64: Set<String>] = [:], deleted: [Int64: Set<String>] = [:], moved: [Int64: Set<String>] = [:], asIs: [Int64: Set<String>] = [:]
        for r in try db.run("SELECT u.photo_id,u.name,u.added FROM unsaved u JOIN photo p ON p.id=u.photo_id WHERE p.root_id=?", [.int(root.id)]) {
            let photo = r[0].i, name = r[1].s
            switch r[2].i {
            case 1: adds[photo, default: []].insert(name)
            case 3: adds[photo, default: []].insert(name); moved[photo, default: []].insert(XMPEditor.nfc(name))
            case 4: asIs[photo, default: []].insert(name)
            default: removes[photo, default: []].insert(name); if r[2].i == 2 { deleted[photo, default: []].insert(XMPEditor.nfc(name)) }
            }
        }
        var edits: [Int64: [String: String]] = [:]
        for r in try db.run("SELECT k.photo_id,k.word,k.now FROM keyword k JOIN photo p ON p.id=k.photo_id WHERE p.root_id=?", [.int(root.id)]) { edits[r[0].i, default: [:]][r[1].s] = r[2].s }
        let people = Set(try db.run("SELECT name FROM person UNION SELECT name FROM gone").map { XMPEditor.nfc($0[0].s) })
        // A name is a pet if more of its faces are a cat's than a person's, in any folder.
        let pets = Set(try db.run("SELECT n.name FROM face f JOIN person n ON n.id=f.person_id WHERE f.confirmed=1 AND f.ignored=0 GROUP BY n.id HAVING sum(f.model=?)>sum(f.model<>? AND length(f.embedding)>0)", [.text(Embedder.catID), .text(Embedder.catID)]).map { $0[0].s })
        // Every photo has its own sidecar, see SidecarName. Photos with one name are looked at together: a RAW and its JPEG get the same names.
        struct Photo { let id: Int64, rel: String, width: Int, height: Int, orientation: Int
            /// Width to height, the right way up.
            var shape: Double { let (w, h) = orientation >= 5 ? (height, width) : (width, height); return h > 0 ? Double(w) / Double(h) : 0 } }
        var given: [Int64: Stars] = [:]; for r in try db.run("SELECT id,stars,stars_c1,stars_file FROM photo WHERE root_id=? AND stars IS NOT NULL", [.int(root.id)]) { given[r[0].i] = Library.stars(r[1...]) }
        var all: [Photo] = [], share: [String: [Photo]] = [:], seen: [Int64: Seen] = [:], folders = SidecarName.Folders(root.path)
        let cleared = Set(try db.run("SELECT id FROM photo WHERE root_id=? AND cleared=1", [.int(root.id)]).map { $0[0].i })
        // Photos where the user decided about names: these keep to their own.
        let decided = cleared.union(try db.run("SELECT f.photo_id FROM face f JOIN photo p ON p.id=f.photo_id WHERE p.root_id=? AND (f.confirmed=1 OR f.ignored=2 OR f.id IN (SELECT face_id FROM face_rejection)) UNION SELECT t.photo_id FROM photo_person t JOIN photo p ON p.id=t.photo_id WHERE p.root_id=?", [.int(root.id), .int(root.id)]).map { $0[0].i })
        for r in try db.run("SELECT id,rel_path,width,height,orientation,size,mtime,mark FROM photo WHERE root_id=? AND missing=0 ORDER BY rel_path", [.int(root.id)]) {
            let p = Photo(id: r[0].i, rel: r[1].s, width: Int(r[2].i), height: Int(r[3].i), orientation: Int(r[4].i))
            all.append(p); share[(p.rel as NSString).deletingPathExtension.lowercased(), default: []].append(p)
            seen[p.id] = Seen(file: p.rel, size: r[5].i, time: r[6].d, mark: r[7].isNull ? nil : r[7].s)
        }
        var fixes: [Int64: BoxFix] = [:]
        for r in try db.run("SELECT b.photo_id,b.how FROM box_fix b JOIN photo p ON p.id=b.photo_id WHERE p.root_id=?", [.int(root.id)]) { fixes[r[0].i] = BoxFix(rawValue: r[1].s) }
        // Nil if there is nothing to say about this photo. Several run at once, so it changes nothing outside itself.
        func look(_ p: Photo, _ siblings: [String]) throws -> Item? {
            let group = share[(p.rel as NSString).deletingPathExtension.lowercased()] ?? [p]
            let side = SidecarName.of(p.rel, among: siblings, in: root.path)
            // A photo nobody was named on takes the names of the others with its name: all if it has no .xmp file yet, else those not written yet.
            let own = tags[p.id] ?? [], donors = decided.contains(p.id) || !own.isEmpty ? [] : group.filter { $0.id != p.id && tags[$0.id] != nil }
            let fresh = !FileManager.default.fileExists(atPath: root.path + "/" + side)
            var add = own.subtracting(asIs[p.id] ?? [])
            for d in donors { add.formUnion(fresh ? (tags[d.id] ?? []).subtracting(asIs[d.id] ?? []) : (tags[d.id] ?? []).intersection(adds[d.id] ?? [])) }
            let remove = Set((removes[p.id] ?? []).subtracting(own).map(XMPEditor.nfc))
            let names = add.sorted()
            // A photo without names gets a sidecar too, if the user entered something in Capture One.
            var info: SessionInfo?, unclear: XMPConflict?; do { info = try CaptureOne.info([root.path + "/" + p.rel]) } catch let e as XMPConflict { unclear = e }
            let stars = given[p.id], rating = stars == nil ? "" : Stars.inFile((try? guarded(side)).flatMap { try? readFile($0) })
            let rate = stars.map { $0.counts(info, file: rating) && ($0.mine > 0 || !Stars.plain(rating).isEmpty) } ?? false, worth = rate || info?.worth(people) == true
            let edit = edits[p.id] ?? [:]
            if names.isEmpty && remove.isEmpty && edit.isEmpty && !worth && unclear == nil { return nil }
            // Face boxes too. For a name without one here, that of the other photo of the same name, if both have the same shape: a cropped copy gets the names only.
            var shown = boxes[p.id] ?? []
            for o in group where o.id != p.id && abs(o.shape - p.shape) <= 0.02 * p.shape { let have = Set(shown.map(\.0)); shown += (boxes[o.id] ?? []).filter { !have.contains($0.0) } }
            var regions: [NamedRegion] = []
            for b in shown where add.contains(b.0) { let r = NamedRegion(name: XMPEditor.nfc(b.0), upright: b.1, orientation: p.orientation); if !regions.contains(where: { $0.same(r) }) { regions.append(r) } }
            let files = group.map(\.rel), sources = ([p] + donors).compactMap { seen[$0.id] }
            var said = PeopleTags(names: names, regions: regions, width: p.width, height: p.height, pets: pets.intersection(names), orientation: p.orientation); said.fix = fixes[p.id]
            if p.orientation == 3 { said.found = group.flatMap { detected[$0.id] ?? [] }.filter { add.contains($0.0) }.map { NamedRegion(name: XMPEditor.nfc($0.0), upright: $0.1, orientation: p.orientation) } }
            var it = Item(sidecar: side, photos: [p.rel], names: names, status: .unchanged, tags: said, managed: Managed(), root: root.id, seen: sources, group: files)
            do {
                if let unclear { throw unclear }
                do { try ready(it.seen) } catch let e as XMPConflict { throw XMPConflict(description: e.description + (still(side, names + remove) ? ". Until then \(Self.warning)" : "")) }
                try check(it.seen, group: files, files: siblings)
                let old = try readFile(try guarded(side)); it.hash = old.map(Self.hash)
                let start = Embedded.seeded(root.path + "/" + p.rel, into: old)
                // What is to be taken out. A box whose face has another name now gets that name.
                var was = Managed(), leaving = remove           // names on their way out, which a session must not put back
                var words: [String] = edit.values.filter { !$0.isEmpty }.sorted(), paths: [String] = []
                if let start, !remove.isEmpty || !regions.isEmpty || !edit.isEmpty {
                    let x = try XMPEditor.read(start)
                    // A face named here, not written yet, that the file calls something else: the name given here is a correction, and the file follows.
                    let given = Set(group.flatMap { adds[$0.id] ?? [] }.map(XMPEditor.nfc))
                    let wrong = x.regions.filter { r in regions.contains { $0.name != r.name && given.contains($0.name) && overlap($0.rect, r.rect) >= 0.5 } }
                    let out = remove.union(Set(wrong.map(\.name).filter { !$0.isEmpty }).subtracting(own.map(XMPEditor.nfc)))          // unless that person is elsewhere in the photo
                    leaving = out
                    was.subject = x.subject.filter(out.contains); was.person = x.person.filter(out.contains); was.hierarchy = x.hierarchy.filter { XMPEditor.leaf($0).map(out.contains) == true }
                    was.regions = x.regions.filter { r in out.contains(r.name) || wrong.contains { $0.same(r) } || (moved[p.id]?.contains(r.name) ?? false) && !regions.contains { $0.same(r) } }
                    // Keywords changed or taken off; in a hierarchy, the word is replaced at whatever level it has.
                    for (word, now) in edit where word != now {
                        if x.subject.contains(word) { was.subject.append(word) }
                        for h in x.hierarchy where XMPEditor.leaf(h) == nil && h.components(separatedBy: "|").contains(word) {
                            was.hierarchy.append(h); let parts = h.components(separatedBy: "|")
                            if !(now.isEmpty && parts.last == word) { paths.append(parts.compactMap { $0 != word ? $0 : now.isEmpty ? nil : now }.joined(separator: "|")) }
                        }
                    }
                    // A list may go only if taking names out is what empties it.
                    // The keyword list stays, even emptied, when the user changed keywords: it says that the .xmp has its own.
                    was.made = [("subject", was.subject.isEmpty || edit.contains { $0.key != $0.value }), ("hierarchicalSubject", was.hierarchy.isEmpty), ("PersonInImage", was.person.isEmpty), ("Regions", was.regions.isEmpty)].filter { !$0.1 }.map(\.0)
                }
                // Boxes made for another shape, and one to add: the user says what to do with those there.
                var question: BoxQuestion?
                if let start, !regions.isEmpty {
                    let there = try XMPEditor.read(start).regions, left = there.filter { r in !was.regions.contains { $0.same(r) } }
                    let new = regions.filter { r in !left.contains { $0.same(r) || $0.name == r.name && overlap($0.rect, r.rect) >= 0.5 } }
                    if !new.isEmpty, let shape = try XMPEditor.otherShape(start, width: p.width, height: p.height, orientation: p.orientation) {
                        question = BoxQuestion(canKeep: shape.mark != nil, chosen: fixes[p.id])
                        if fixes[p.id] == .replace { was.regions = there }
                        if fixes[p.id] == .names { was.regions.removeAll { $0.name.isEmpty } }          // those without a name stay, face named or not
                        // A box without a name on the same face gets the name, instead of a second box.
                        if fixes[p.id] == .keep, shape.mark != nil { was.regions += there.filter { r in r.name.isEmpty && new.contains { overlap($0.rect, r.rect) >= 0.5 } } }
                    }
                }
                it = Item(sidecar: side, photos: it.photos, names: names, status: .unchanged, hash: it.hash, tags: it.tags, managed: was, root: root.id, seen: it.seen, group: files)
                it.boxes = question
                it.info = info; it.people = people.union(leaving).union(edit.filter { $0.key != $0.value }.keys); it.stars = stars; it.words = words; it.paths = paths; it.edits = edit
                let at = try guarded(side); it.sidecarNewer = old != nil && CaptureOne.older(than: at, root.path + "/" + p.rel)
                let m = try XMPEditor.merge(start, managed: was, tags: it.tags, session: Self.session(it, old), people: it.people, words: it.words, paths: it.paths); it.session = m.session
                if rate, let s = stars, let f = m.session.first, f.hasPrefix("\(s.mine) star") { it.rated = f; it.session.removeFirst() }       // stars always come first
                if m.data != nil {
                    let ours = m.session.isEmpty || (try? XMPEditor.merge(start, managed: was, tags: it.tags, session: nil, people: it.people, words: it.words, paths: it.paths).data) != nil
                    it.sources = (ours || !it.rated.isEmpty ? ["facetag"] : []) + (it.session.isEmpty ? [] : ["captureone"]) + (start != old ? ["photo"] : [])
                }
                it.status = m.data == nil ? .unchanged : old == nil ? .create : .update; it.added = m.added; it.removed = m.removed
                if !m.session.isEmpty { it.note = [it.rated, it.session.isEmpty ? "" : "From Capture One: " + it.session.joined(separator: ", ")].filter { !$0.isEmpty }.joined(separator: ". ") }
                else if it.status == .update && m.added.isEmpty && m.removed.isEmpty { it.note = "face boxes only" }
                if let q = question?.chosen, it.status == .update || it.status == .create {
                    let said = q == .keep ? "Keeps the boxes in the file" : q == .replace ? "Replaces the boxes in the file" : "Names only, no face box"
                    it.note = [it.note, said].filter { !$0.isEmpty }.joined(separator: ". ")
                }
                let elsewhere = m.removed.filter((deleted[p.id] ?? []).contains); if !elsewhere.isEmpty { it.note = [it.note, "Deleted in another app: " + elsewhere.joined(separator: ", ")].filter { !$0.isEmpty }.joined(separator: ". ") }
            } catch { it.status = .conflict; it.note = "\(error)" }
            return names.isEmpty && it.status == .unchanged ? nil : it        // nobody named and nothing to change
        }
        var out: [Item] = []; var n = 0, stopped = false
        let wanted = changed.map { keys in all.filter { keys.contains(Checked.key($0.rel)) } } ?? all
        for start in stride(from: 0, to: wanted.count, by: 50) {
            if !control.proceed() { stopped = true; break }
            let part = wanted[start..<min(start + 50, wanted.count)].map { ($0, folders.siblings($0.rel)) }          // the folder listings are kept here, so one at a time
            out += try together(part.count) { try look(part[$0].0, part[$0].1) }.compactMap { $0 }
            n += part.count
            if n < wanted.count { progress(n, wanted.count); soFar(out, n, wanted.count) }          // the last ones come with the answer
        }
        if let changed {
            out += known.items.filter { i in i.photos.first.map { let k = Checked.key($0); return !changed.contains(k) && current[k] != nil } ?? false }
            out.sort { ($0.photos.first ?? "") < ($1.photos.first ?? "") }
        }
        if stopped { return out }          // not everything was looked at: the next check starts from the same place
        if let changed {
            var marks = known.marks.filter { current[$0.key] != nil }
            for k in changed { marks[k] = current[k] }
            known.marks = marks
        } else { known.marks = current; known.complete = true }
        known.items = out
        return out
    }

    /// What the session may put into the sidecar: of the two, the one saved last counts.
    private static func session(_ it: Item, _ old: Data?) -> SessionInfo? {
        let rating = Stars.inFile(old), given = it.stars.map { $0.over(it.info, file: rating) } ?? it.info
        guard it.sidecarNewer, let s = given, let old else { return given }
        var y = s.yielding(keywords: XMPEditor.hasKeywords(old))          // with names only too: what was taken out stays out
        if let mine = it.stars, mine.counts(it.info, file: rating) { y.set[SessionInfo.stars] = s.set[SessionInfo.stars]; y.read[SessionInfo.stars] = s.read[SessionInfo.stars] }    // given in FaceTag: newer still
        return y
    }

    /// The sidecar now, and exactly what `write` would leave there. Writes nothing.
    public func contents(_ it: Item) throws -> (old: Data?, new: Data?) {
        let old = try readFile(try guarded(it.sidecar))
        guard it.root == root.id, old.map(Self.hash) == it.hash else { throw XMPConflict(description: "changed after the preview; preview again") }
        return (old, it.status == .create || it.status == .update ? try XMPEditor.merge(Embedded.seeded(root.path + "/" + it.photos[0], into: old), managed: it.managed, tags: it.tags, session: Self.session(it, old), people: it.people, words: it.words, paths: it.paths).data : old)
    }

    // MARK: writing

    /// Writes one previewed change. Returns the final status and a note.
    public func write(_ it: Item, run: Int64) -> (Status, String) {
        do {
            guard it.root == root.id else { return (.conflict, "this preview was made for another folder; preview again") }
            let path = try guarded(it.sidecar)
            do { try ready(it.seen); try check(it.seen, group: it.group) } catch let e as XMPConflict { return (.conflict, e.description) }
            guard SidecarName.at(it.photos[0], in: root.path) == it.sidecar else { return (.conflict, "a file with the same name was added or removed; preview again") }
            let old = try readFile(path)
            guard old.map(Self.hash) == it.hash else { return (.conflict, "changed after the preview; preview again") }
            do { guard try CaptureOne.info(it.photos.map { root.path + "/" + $0 }) == it.info else { return (.conflict, "the metadata in Capture One changed after the preview; preview again") } } catch let e as XMPConflict { return (.conflict, e.description) }
            guard it.info == nil || (old != nil && CaptureOne.older(than: path, root.path + "/" + it.photos[0])) == it.sidecarNewer else { return (.conflict, "Capture One saved this photo again after the preview; preview again") }
            let rated = try db.run("SELECT stars,stars_c1,stars_file FROM photo WHERE root_id=? AND rel_path=?", [.int(root.id), .text(it.photos[0])]).first.flatMap { Library.stars($0[...]) }
            guard rated == it.stars else { return (.conflict, "the stars were changed after the preview; preview again") }
            let m = try XMPEditor.merge(Embedded.seeded(root.path + "/" + it.photos[0], into: old), managed: it.managed, tags: it.tags, session: Self.session(it, old), people: it.people, words: it.words, paths: it.paths)
            guard let new = m.data else { return (.unchanged, "") }
            let photos = it.photos.map { root.path + "/" + $0 }, before = photos.map(Self.fingerprint)

            let dir = store.appendingPathComponent("run-\(run)"); try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let key = UUID().uuidString, copy = dir.appendingPathComponent(key + ".new.xmp"), backup = old == nil ? nil : dir.appendingPathComponent(key + ".old.xmp")
            try new.write(to: copy, options: .atomic)
            if let b = backup { try old!.write(to: b, options: .atomic); guard try Data(contentsOf: b) == old! else { throw XMPConflict(description: "backup could not be verified") } }

            let folder = (it.sidecar as NSString).deletingLastPathComponent, stage = (folder.isEmpty ? "" : folder + "/") + Self.stagingPrefix + key + ".xmp"
            try db.run("INSERT INTO xmp_txn(run_id,root_id,rel_path,staging,state,hash_before,hash_after,backup,copy,managed_before,managed_after,time) VALUES(?,?,?,?,'writing',?,?,?,?,'','',?)",
                       [.int(run), .int(root.id), .text(it.sidecar), .text(stage), it.hash.map { .text($0) } ?? .null, .text(Self.hash(new)), backup.map { .text($0.path) } ?? .null, .text(copy.path), .real(Date().timeIntervalSince1970)])
            let txn = db.lastID
            do { try replace(path, stage: try guarded(stage), old: it.hash, with: new, txn: txn) } catch let e as XMPConflict {
                try forget(txn); return (.conflict, e.description)
            }
            guard try readFile(path).map(Self.hash) == Self.hash(new) else { return (.failed, "the file read back differs from what was written") }
            try forget(txn)          // written and read back: nothing is kept about it
            let photo = "(SELECT id FROM photo WHERE root_id=? AND rel_path=?)", at: [SQLValue] = [.int(root.id), .text(it.photos[0])]
            try db.run("DELETE FROM unsaved WHERE added=3 AND photo_id=\(photo)", at)
            for (word, now) in it.edits { try db.run("DELETE FROM keyword WHERE word=? AND now=? AND photo_id=\(photo)", [.text(word), .text(now)] + at) }
            // The file says what is still to be written; a name given while this ran stays on the list.
            try Scanner(db: db).readSidecars(root: root.id, only: Set(try db.run("SELECT id FROM photo WHERE root_id=? AND rel_path=?", [.int(root.id), .text(it.photos[0])]).map { $0[0].i }))
            // Only the stars that were written: others given while this ran are still to be written.
            try db.run("UPDATE photo SET stars=NULL,stars_c1=NULL,stars_file=NULL WHERE root_id=? AND rel_path=? AND stars IS ?", [.int(root.id), .text(it.photos[0]), it.stars.map { .int(Int64($0.mine)) } ?? .null])
            guard photos.map(Self.fingerprint) == before else { return (.failed, "SAFETY: a photo changed on disk during the write") }
            return (it.hash == nil ? .create : .update, "")
        } catch { return (.failed, "\(error)") }
    }
    /// Removes the note of a write, and the copies of the file it made to be safe while it ran.
    private func forget(_ txn: Int64) throws {
        let files = try db.run("SELECT backup,copy FROM xmp_txn WHERE id=?", [.int(txn)]).first ?? []
        try db.run("DELETE FROM xmp_txn WHERE id=?", [.int(txn)])
        for f in files where !f.isNull && f.s.hasPrefix(store.path + "/") { unlink(f.s); rmdir((f.s as NSString).deletingLastPathComponent) }
    }
    /// Size, time and permissions of a photo.
    static func fingerprint(_ p: String) -> String { var s = stat(); return lstat(p, &s) == 0 ? "\(s.st_size) \(s.st_mtimespec.tv_sec).\(s.st_mtimespec.tv_nsec) \(s.st_mode) \(s.st_ino)" : "missing" }

    /// Which file this is, not just what it is called: volume, file number and creation time.
    private static func identity(_ s: stat) -> String { "\(s.st_dev):\(s.st_ino):\(s.st_birthtimespec.tv_sec).\(s.st_birthtimespec.tv_nsec)" }
    static func identity(_ p: String) -> String? { var s = stat(); return lstat(p, &s) == 0 ? identity(s) : nil }
    private func swap(_ a: String, _ b: String) -> Int32 { noExclusiveRename ? ENOTSUP : renamex_np(a, b, UInt32(RENAME_SWAP)) == 0 ? 0 : errno }
    /// Renames without ever replacing a file.
    private func move(_ a: String, _ b: String) -> Int32 {
        let e = noExclusiveRename ? ENOTSUP : renamex_np(a, b, UInt32(RENAME_EXCL)) == 0 ? 0 : errno
        guard e == ENOTSUP || e == EINVAL else { return e }
        return access(b, F_OK) == 0 ? EEXIST : rename(a, b) == 0 ? 0 : errno
    }
    private func text(_ e: Int32) -> String { String(cString: strerror(e)) }

    /// Staging file, flush, check again, exchange. The old sidecar stays complete until then.
    private func replace(_ path: String, stage: String, old: String?, with data: Data, txn: Int64) throws {
        // On drives without extended attributes macOS adds a hidden "._name.xmp" beside a new file. Remove it, but only if this write
        // caused it: it was not there before, and it holds nothing except the origin marks macOS adds by itself.
        let twin = ((path as NSString).deletingLastPathComponent as NSString).appendingPathComponent("._" + (path as NSString).lastPathComponent), had = access(twin, F_OK) == 0
        defer {
            if !had, let h = FileHandle(forReadingAtPath: twin) {
                let magic = (try? h.read(upToCount: 4)) ?? Data(); try? h.close()
                if magic == Data([0, 5, 0x16, 7]), Set(Self.attributes(path)).isSubset(of: ["com.apple.provenance", "com.apple.quarantine"]) { unlink(twin) }
            }
        }
        var mode: mode_t = 0o644, st = stat(); if lstat(path, &st) == 0 { mode = st.st_mode & 0o777 }
        /// Creates a file that must not exist yet. Returns the error number. `note` hears which file it is, before and after its content is written.
        func create(_ p: String, note: (String) throws -> Void = { _ in }) throws -> Int32 {
            let fd = open(p, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode); if fd < 0 { return errno }
            defer { close(fd) }
            func tell() throws { var s = stat(); if fstat(fd, &s) == 0 { try note(Self.identity(s)) } }
            try tell()
            var ok = data.withUnsafeBytes { b -> Bool in var n = 0; while n < b.count { let k = Darwin.write(fd, b.baseAddress! + n, b.count - n); if k <= 0 { return false }; n += k }; return true }
            try tell(); ok = fsync(fd) == 0 && ok
            if !ok { unlink(p); return EIO }
            return 0
        }
        let made = try create(stage); guard made == 0 else { throw XMPConflict(description: "cannot write here: \(text(made))") }
        try hook("staged")
        do { guard try readFile(stage).map(Self.hash) == Self.hash(data), try readFile(path).map(Self.hash) == old else { throw XMPConflict(description: "another program changed the sidecar") } } catch { unlink(stage); throw error }
        try db.run("UPDATE xmp_txn SET exchanged=1 WHERE id=?", [.int(txn)])       // from here on the staging name may hold another program's file
        try hook("checked")
        var e: Int32 = 0
        if let old {
            e = swap(stage, path)
            if e == 0 {
                // The staging name now holds what was there a moment ago. If that is not the file that was checked, put it back.
                try hook("swapped")
                if try readFile(stage).map(Self.hash) != old {
                    e = swap(stage, path); if e == 0, try readFile(stage).map(Self.hash) == Self.hash(data) { unlink(stage) }
                    throw XMPConflict(description: "another program changed the sidecar")
                }
                unlink(stage)
            } else if e == ENOTSUP || e == EINVAL { e = rename(stage, path) == 0 ? 0 : errno }
        } else {
            e = noExclusiveRename ? ENOTSUP : renamex_np(stage, path, UInt32(RENAME_EXCL)) == 0 ? 0 : errno
            if e == ENOTSUP || e == EINVAL {
                // exFAT and some servers lack that rename. Create the file directly, still refusing to replace one.
                // The journal records which file was created, so recover() can tell it from somebody else's.
                unlink(stage); try hook("direct")
                e = try create(path) { id in try self.db.run("UPDATE xmp_txn SET target=? WHERE id=?", [.text(id), .int(txn)]); try self.hook("opened") }
            }
        }
        if e != 0 {
            unlink(stage)
            throw XMPConflict(description: e == EEXIST ? "another program created the sidecar" : "cannot replace sidecar: \(text(e))")
        }
        try hook("renamed")
    }
    static func attributes(_ p: String) -> [String] {
        let n = listxattr(p, nil, 0, XATTR_NOFOLLOW); if n <= 0 { return [] }
        var b = [CChar](repeating: 0, count: n); let k = listxattr(p, &b, n, XATTR_NOFOLLOW); if k <= 0 { return ["?"] }
        return b[..<k].split(separator: 0).map { String(decoding: $0.map(UInt8.init(bitPattern:)), as: UTF8.self) }
    }

    // MARK: recovery

    /// Settles writes that were interrupted by a crash or a lost connection. Returns how many were settled.
    @discardableResult public func recover() throws -> Int {
        var n = 0
        for r in try db.run("SELECT id,rel_path,staging,hash_after,state,hash_before,copy,backup,target,exchanged,undo_stage FROM xmp_txn WHERE root_id=? AND state IN('writing','undoing')", [.int(root.id)]) {
            let undoing = r[4].s == "undoing"          // an undo left over from an earlier version
            guard let path = try? guarded(r[1].s), let stage = try? guarded(undoing ? r[10].s : r[2].s) else { continue }        // offline: try again later
            let full = try? Data(contentsOf: URL(fileURLWithPath: r[6].s)), before = r[7].isNull ? nil : try? Data(contentsOf: URL(fileURLWithPath: r[7].s))
            try clear(stage, path, ours: [full, before].compactMap { $0 }, after: undoing ? (r[5].isNull ? "" : r[5].s) : r[3].s, exchanged: r[9].i)
            let there = try readFile(path)
            // A new sidecar cut short: remove it only if the journal shows that FaceTag created this very file.
            if !undoing, r[5].isNull, let t = there, let full, t.count < full.count, full.prefix(t.count) == t, !r[8].isNull, Self.identity(path) == r[8].s { unlink(path) }
            try forget(r[0].i); n += 1
        }
        return n
    }
    /// Removes a staging file. Before the exchange it can only be FaceTag's own, however little was written. After it, it may hold what another
    /// program had just saved, even an empty file: only a complete packet FaceTag has saved is removed, the rest is put back or kept in Backups.
    private func clear(_ stage: String, _ path: String, ours: [Data], after: String, exchanged: Int64) throws {
        guard (stage as NSString).lastPathComponent.hasPrefix(Self.stagingPrefix), let d = try readFile(stage) else { return }
        if exchanged == 0 || ours.contains(d) { unlink(stage); return }
        if exchanged == 1 {
            let now = try readFile(path).map(Self.hash)
            if now == nil { if move(stage, path) == 0 { return } }
            else if now == after {
                let e = swap(stage, path)
                if e == 0 { if try readFile(stage).map(Self.hash) == after { unlink(stage); return } }
                else if e == ENOTSUP || e == EINVAL, rename(stage, path) == 0 { return }
            }
        }
        guard let d = try readFile(stage) else { return }
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
        try d.write(to: store.appendingPathComponent("kept-" + (stage as NSString).lastPathComponent.dropFirst(Self.stagingPrefix.count)), options: .atomic); unlink(stage)
    }
}
