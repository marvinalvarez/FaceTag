import CoreGraphics
import Foundation

/// FaceTag shows what the .xmp files say, plus the changes not written yet (table `unsaved`). It keeps nothing about what a file said before:
/// a name whose keyword is not in the file, and that is not waiting to be written, was deleted elsewhere. The database alone holds ignored and
/// deleted faces and face data.
/// `unsaved.added`: 1 a name to add, 0 one to take off, 2 what is left of one deleted elsewhere, to take out too, 3 a box that was moved
/// here, 4 a name the file has only as a face box: shown, and left as it is until the user changes it.
extension Scanner {
    /// Brings these photos, or all, up to date with their .xmp files. Reads the files only. Returns how many names it took from them.
    @discardableResult func readSidecars(root id: Int64, only: Set<Int64>? = nil, tick: (Int, Int) -> Void = { _, _ in }) throws -> Int {
        guard let root = try db.run("SELECT path FROM library_root WHERE id=?", [.int(id)]).first?.first?.s else { return 0 }
        let these = only.map { " AND id IN (\($0.map(String.init).joined(separator: ",")))" } ?? ""          // not the whole folder for one photo
        let rows = try db.run("SELECT id,rel_path,width,height,orientation,cleared FROM photo WHERE root_id=? AND missing=0 AND status='done' AND held=0\(these) ORDER BY id", [.int(id)])
        var folders = SidecarName.Folders(root), n = 0
        try db.transaction { try Library(db: db).keepPairs(near: only) }
        for start in stride(from: 0, to: rows.count, by: 64) {
            tick(start, rows.count)
            // The files of these photos are read several at once. What they say is then taken in one photo after another.
            let part = try rows[start..<min(start + 64, rows.count)].map { r in
                (r, folders.siblings(r[1].s), try db.int("SELECT count(*) FROM unsaved WHERE photo_id=? AND added=0", [r[0]]) + db.int("SELECT count(*) FROM keyword WHERE photo_id=?", [r[0]]) > 0)
            }
            let read = try together(part.count) { i -> (Bool, (subject: [String], hierarchy: [String], person: [String], regions: [NamedRegion]))? in
                let (r, siblings, off) = part[i]
                let side = Self.sidecar(root + "/" + SidecarName.of(r[1].s, among: siblings, in: root))
                // Without a sidecar only the names to take off matter: they are done, unless the photo itself carries them.
                if side == nil && !off { return nil }
                let d = side ?? Embedded.seeded(root + "/" + r[1].s, into: nil) ?? Data(XMPEditor.empty.utf8)
                return (try? XMPEditor.read(d)).map { (side != nil, $0) }        // Write Names reports files it cannot read
            }
            for (i, found) in read.enumerated() {
                guard let (filed, x) = found else { continue }
                let r = part[i].0
                let words = Set(x.subject + x.hierarchy.map { XMPEditor.nfc($0.components(separatedBy: "|").last ?? $0) }), shown = Set(x.person + x.hierarchy.compactMap(XMPEditor.leaf))
                let pets = Set(x.hierarchy.filter { $0.hasPrefix("Pets|") }.compactMap(XMPEditor.leaf)), boxed = Set(x.regions.map(\.name))
                try db.transaction {
                    let waiting = try db.run("SELECT name,added FROM unsaved WHERE photo_id=?", [r[0]])
                    func having(_ kinds: Int64...) -> Set<String> { Set(waiting.filter { kinds.contains($0[1].i) }.map { XMPEditor.nfc($0[0].s) }) }
                    let adding = having(1, 3), removing = having(0), boxOnly = having(4), moved = having(3)
                    // Deleted elsewhere. The face stays, unnamed. A box or person left behind for the name is still to be taken out (2).
                    var left: [String] = [], dropped: Set<String> = []
                    for p in try !filed ? [] : db.run("SELECT id,name FROM person WHERE id IN (SELECT person_id FROM face WHERE photo_id=? AND confirmed=1 AND stale=0 UNION SELECT person_id FROM photo_person WHERE photo_id=?)", [r[0], r[0]]) {
                        let name = XMPEditor.nfc(p[1].s); if words.contains(name) || adding.contains(name) || boxOnly.contains(name) && boxed.contains(name) { continue }
                        dropped.insert(name)
                        try db.run("UPDATE face SET person_id=NULL,confirmed=0,suggested_id=NULL WHERE photo_id=? AND person_id=? AND confirmed=1", [r[0], p[0]])
                        try db.run("DELETE FROM photo_person WHERE photo_id=? AND person_id=?", [r[0], p[0]])
                        if shown.contains(name) || boxed.contains(name) { left.append(p[1].s) }
                    }
                    // A name the file has as a keyword and as a person, unless it is waiting to be taken off. Remove All Tags: none.
                    func there(_ name: String) -> Bool { words.contains(name) && !removing.contains(name) }
                    // A face box counts also without a keyword, unless its name is on the way out.
                    let going = removing.union(having(2)).union(dropped)
                    if filed, r[5].i == 0 || removing.isEmpty { n += try take(shown.filter(there).sorted(), x.regions.filter { !$0.name.isEmpty && !going.contains($0.name) }, pets: pets, adding: adding, moved: moved, photo: r[0].i, file: root + "/" + r[1].s, size: (r[2].i, r[3].i), orientation: Int(r[4].i)) }
                    let boxNames = try db.run("SELECT name FROM person WHERE id IN (SELECT person_id FROM face WHERE photo_id=? AND confirmed=1 AND stale=0)", [r[0]]).map { $0[0].s }
                        .filter { let name = XMPEditor.nfc($0); return filed && boxed.contains(name) && !words.contains(name) && !adding.contains(name) && !going.contains(name) }
                    // Only what still has to be written stays in the list.
                    try db.run("DELETE FROM unsaved WHERE photo_id=?", [r[0]])
                    for w in waiting {
                        let name = XMPEditor.nfc(w[0].s)
                        let gone = !shown.contains(name) && !boxed.contains(name)
                        let done: Bool
                        switch w[1].i {
                        case 1: done = try filed && words.contains(name) && (boxed.contains(name) || db.int("SELECT count(*) FROM face WHERE photo_id=? AND confirmed=1 AND person_id=(SELECT id FROM person WHERE name=?)", [r[0], w[0]]) == 0)
                        case 0: done = gone && !words.contains(name)
                        case 2: done = gone || words.contains(name)          // put back elsewhere: it stays
                        case 3: done = false                                 // until written
                        default: done = words.contains(name) || !boxed.contains(name)
                        }
                        if !done { try db.run("INSERT INTO unsaved VALUES(?,?,?)", [r[0], w[0], w[1]]) }
                    }
                    for name in left { try db.run("INSERT OR IGNORE INTO unsaved VALUES(?,?,2)", [r[0], .text(name)]) }
                    for name in boxNames { try db.run("INSERT OR IGNORE INTO unsaved VALUES(?,?,4)", [r[0], .text(name)]) }
                    // Keyword changes the file already shows are done.
                    let all = Set(x.subject + x.hierarchy.flatMap { $0.components(separatedBy: "|") })
                    for k in try db.run("SELECT word,now FROM keyword WHERE photo_id=?", [r[0]]) {
                        let word = k[0].s, now = k[1].s
                        if word == now ? filed && all.contains(word) : !all.contains(word) && (now.isEmpty || all.contains(now)) { try db.run("DELETE FROM keyword WHERE photo_id=? AND word=?", [r[0], k[0]]) }
                    }
                }
            }
        }
        return n
    }

    /// Names typed as keywords in a Capture One session that FaceTag does not have yet: put on the photo, to be written like a name given here.
    /// Only where the session saved the photo after its .xmp file was saved, and never a name that was renamed, merged, deleted or taken off here.
    /// A new name is made only for one filed under People. Each name is taken from a session once: one removed here afterwards stays removed. Reads the session's settings only. Returns how many names it took.
    @discardableResult func readSessions(root id: Int64, only: Set<Int64>? = nil) throws -> Int {
        guard let root = try db.run("SELECT path FROM library_root WHERE id=?", [.int(id)]).first?.first?.s else { return 0 }
        let these = only.map { " AND id IN (\($0.map(String.init).joined(separator: ",")))" } ?? ""
        let rows = try db.run("SELECT id,rel_path FROM photo WHERE root_id=? AND missing=0 AND status='done' AND held=0 AND cleared=0\(these) ORDER BY id", [.int(id)])
        var sessions: [String: Bool] = [:], found: [(photo: SQLValue, words: [String], newer: Bool)] = []
        for r in rows {          // the drive is read outside the transaction, so that the catalog is free meanwhile
            let path = root + "/" + r[1].s, folder = (path as NSString).deletingLastPathComponent
            if sessions[folder] == nil { sessions[folder] = CaptureOne.session(in: folder) }
            guard sessions[folder] == true, let info = (try? CaptureOne.info(path)) ?? nil, let list = info.value(SessionInfo.keywords) else { continue }
            found.append((r[0], SessionInfo.list(list), !CaptureOne.older(than: root + "/" + SidecarName.at(r[1].s, in: root), path)))
        }
        if found.isEmpty { return 0 }
        let lib = Library(db: db); var n = 0
        try db.transaction {
            // The names a session has had for a photo. Also noted where the .xmp file is newer, so that an old setting saved again brings nothing back.
            try db.run("CREATE TABLE IF NOT EXISTS session_name(photo_id INTEGER NOT NULL REFERENCES photo(id) ON DELETE CASCADE, name TEXT NOT NULL, PRIMARY KEY(photo_id, name))")
            var known: [String: (id: Int64, name: String)] = [:]
            for p in try db.run("SELECT id,name FROM person") { known[XMPEditor.nfc(p[1].s).lowercased()] = (p[0].i, p[1].s) }
            let gone = Set(try db.run("SELECT name FROM gone").map { XMPEditor.nfc($0[0].s).lowercased() })
            for (photo, words, newer) in found {
                for word in words {
                    let parts = word.components(separatedBy: "|"), leaf = parts.last ?? word, key = leaf.lowercased()
                    var person = known[key]
                    if person == nil {
                        guard parts.count > 1, parts[0] == "People", !gone.contains(key), (try? Library.clean(name: leaf)) == leaf else { continue }
                        person = (try lib.person(named: leaf), leaf); known[key] = person
                    }
                    guard let p = person else { continue }
                    if try db.int("SELECT count(*) FROM session_name WHERE photo_id=? AND name=?", [photo, .text(key)]) > 0 { continue }
                    try db.run("INSERT INTO session_name VALUES(?,?)", [photo, .text(key)])
                    if !newer { continue }
                    if try db.int("SELECT count(*) FROM unsaved WHERE photo_id=? AND name=? AND added IN (0,2)", [photo, .text(p.name)]) > 0 { continue }
                    if try db.int("SELECT count(*) FROM face WHERE photo_id=? AND person_id=? AND confirmed=1 AND stale=0", [photo, .int(p.id)]) > 0 { continue }
                    if try db.int("SELECT count(*) FROM photo_person WHERE photo_id=? AND person_id=?", [photo, .int(p.id)]) > 0 { continue }
                    try db.run("INSERT INTO photo_person(photo_id,person_id) VALUES(?,?)", [photo, .int(p.id)]); n += 1
                }
            }
        }
        return n
    }

    private static func sidecar(_ p: String) -> Data? {
        let fd = open(p, O_RDONLY | O_NOFOLLOW | O_NONBLOCK); if fd < 0 { return nil }
        let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true); var s = stat(); guard fstat(fd, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_size < 20_000_000 else { return nil }
        return try? h.readToEnd()
    }

    private func take(_ people: [String], _ regions: [NamedRegion], pets: Set<String>, adding: Set<String>, moved: Set<String>, photo: Int64, file: String, size: (Int64, Int64), orientation: Int) throws -> Int {
        let lib = Library(db: db); var n = 0, img: CGImage?
        struct Here { let id: Int64, box: CGRect, name: String?, confirmed: Bool, ignored: Bool }
        func faces() throws -> [Here] {
            try db.run("SELECT id,x,y,w,h,(SELECT name FROM person WHERE id=person_id),confirmed,ignored FROM face WHERE photo_id=? AND stale=0", [.int(photo)])
                .map { Here(id: $0[0].i, box: CGRect(x: $0[1].d, y: $0[2].d, width: $0[3].d, height: $0[4].d), name: $0[5].isNull ? nil : XMPEditor.nfc($0[5].s), confirmed: $0[6].i == 1, ignored: $0[7].i != 0) }
        }
        for r in regions {
            guard (try? Library.clean(name: r.name)) == r.name else { continue }
            if moved.contains(r.name), try faces().contains(where: { $0.confirmed && $0.name == r.name }) { continue }     // moved here and not written yet: the file still has the old box
            let box = r.upright(orientation: orientation).intersection(CGRect(x: 0, y: 0, width: 1, height: 1)); if box.isNull || box.width < 0.002 || box.height < 0.002 { continue }
            let near = try faces().map { ($0, overlap($0.box, box)) }.filter { $0.1 >= 0.3 }.max { $0.1 < $1.1 }
            if let (f, much) = near {
                if f.ignored || f.confirmed && (f.name == r.name || f.name.map(adding.contains) == true) { continue }        // a name given here and not written yet is newer
                let p = try lib.person(named: r.name)
                try db.run("UPDATE face SET person_id=?,confirmed=1,suggested_id=NULL WHERE id=?", [.int(p), .int(f.id)]); try db.run("DELETE FROM face_rejection WHERE face_id=? AND person_id=?", [.int(f.id), .int(p)])
                if much < 0.5 { try db.run("UPDATE face SET x=?,y=?,w=?,h=?,manual=1 WHERE id=?", [.real(box.minX), .real(box.minY), .real(box.width), .real(box.height), .int(f.id)]) }    // or the file would get a second box
            } else {
                if img == nil { img = try? Detector.preview(URL(fileURLWithPath: file), maxPixel: 1600) }
                let p = try lib.person(named: r.name), id = try db.nextID("face")
                try db.run("INSERT INTO face(id,photo_id,x,y,w,h,quality,model,embedding,thumb,person_id,confirmed,manual) VALUES(?,?,?,?,?,?,0,?,?,?,?,1,1)",
                           [.int(id), .int(photo), .real(box.minX), .real(box.minY), .real(box.width), .real(box.height), .text(Embedder.id(cat: pets.contains(r.name))), .blob(Data()), .blob(img.flatMap { Detector.crop($0, box) } ?? Data()), .int(p)])
            }
            n += 1
        }
        // Names without a box: the person is in the photo, the face is not known.
        let boxed = Set(regions.map(\.name)); var there = Set(try faces().filter(\.confirmed).compactMap(\.name)).union(try lib.photoTags(photo).map { XMPEditor.nfc($0.1) })
        for name in people where !boxed.contains(name) && !there.contains(name) {
            guard (try? Library.clean(name: name)) == name else { continue }
            if try pets.contains(name) && lib.find(name) == nil { continue }                       // without a face nothing says it is an animal, and it would be written as a person
            try db.run("INSERT OR IGNORE INTO photo_person(photo_id,person_id) VALUES(?,?)", [.int(photo), .int(try lib.person(named: name))]); there.insert(name); n += 1
        }
        return n
    }
}

extension NamedRegion {
    /// Back to a Vision box: origin bottom left, on the upright image.
    func upright(orientation: Int) -> CGRect {
        let p: (Double, Double)
        switch orientation {
        case 2: p = (1 - x, y); case 3: p = (1 - x, 1 - y); case 4: p = (x, 1 - y)
        case 5: p = (y, x); case 6: p = (1 - y, x); case 7: p = (1 - y, 1 - x); case 8: p = (y, 1 - x)
        default: p = (x, y)
        }
        let a = orientation >= 5 ? h : w, b = orientation >= 5 ? w : h
        return CGRect(x: p.0 - a / 2, y: 1 - p.1 - b / 2, width: a, height: b)
    }
}
