import Foundation

/// Every keyword of a photo, as its .xmp file has it (or the photo itself, if it has no .xmp file), with the changes not written yet (table
/// `keyword`: the word the file has is to read `now`, "" to take it off; a new one has both the same). The names FaceTag shows on the photo
/// are left out: those are changed on the face or the name.
extension Library {
    public func keywords(photo: Int64) throws -> [String] {
        let names = Set(try (faces(photo: photo).filter(\.confirmed).compactMap(\.name) + photoTags(photo).map(\.1)
            + db.run("SELECT name FROM unsaved WHERE photo_id=? AND added IN (0,2)", [.int(photo)]).map { $0[0].s }).map(XMPEditor.nfc))
        var words = try fileWords(photo)
        for r in try db.run("SELECT word,now FROM keyword WHERE photo_id=? ORDER BY rowid", [.int(photo)]) {
            let was = r[0].s, now = r[1].s
            if let i = words.firstIndex(of: was) { if now.isEmpty || now != was && words.contains(now) { words.remove(at: i) } else { words[i] = now } }
            else if !now.isEmpty && !words.contains(now) { words.append(now) }
        }
        return words.filter { !names.contains($0) }
    }

    private func fileWords(_ photo: Int64) throws -> [String] {
        guard let r = try db.run("SELECT r.path,p.rel_path FROM photo p JOIN library_root r ON r.id=p.root_id WHERE p.id=?", [.int(photo)]).first else { return [] }
        let root = r[0].s, side = root + "/" + SidecarName.at(r[1].s, in: root)
        guard let d = FileManager.default.contents(atPath: side) ?? Embedded.seeded(root + "/" + r[1].s, into: nil), let x = try? XMPEditor.read(d) else { return [] }
        var out: [String] = []
        for w in x.subject + x.hierarchy.filter({ XMPEditor.leaf($0) == nil }).flatMap({ $0.components(separatedBy: "|") }) where !w.isEmpty && !out.contains(w) { out.append(w) }
        return out
    }

    /// Changes a keyword, takes it off (`to` empty) or adds one (`from` nil), also on the other files of the same photo. Written at the next write.
    public func setKeyword(photo: Int64, from old: String?, to new: String) throws {
        let new = XMPEditor.nfc(new)
        guard new.count <= 200, !new.contains("|"), new.rangeOfCharacter(from: .controlCharacters) == nil else { throw DBError(description: "A keyword cannot contain | or line breaks.") }
        if old == new || old == nil && new.isEmpty { return }
        let ids = [photo] + (try db.run("SELECT q.id FROM photo p JOIN photo q ON q.root_id=p.root_id AND q.stem=p.stem AND q.id<>p.id AND q.missing=0 AND q.held=0 WHERE p.id=?", [.int(photo)]).map { $0[0].i })
        let before = try ids.flatMap { try db.run("SELECT photo_id,word,now FROM keyword WHERE photo_id=?", [.int($0)]) }
        try db.transaction {
            for id in ids {
                let file = try fileWords(id)
                func put(_ word: String, _ now: String) throws { try db.run("INSERT OR REPLACE INTO keyword VALUES(?,?,?)", [.int(id), .text(word), .text(now)]) }
                func drop(_ word: String) throws { try db.run("DELETE FROM keyword WHERE photo_id=? AND word=?", [.int(id), .text(word)]) }
                if let old {
                    // What is shown may be the result of an earlier change: the word in the file is what counts.
                    if let w = try db.run("SELECT word FROM keyword WHERE photo_id=? AND now=?", [.int(id), .text(old)]).first?[0].s ?? (file.contains(old) ? old : nil) {
                        if !file.contains(w) { try drop(w) } else { if new == w { try drop(w) } else { try put(w, new) }; continue }          // one added here and not written
                    }
                }
                if new.isEmpty { continue }
                if try db.int("SELECT count(*) FROM keyword WHERE photo_id=? AND word=? AND now=''", [.int(id), .text(new)]) > 0 { try drop(new) }          // taken off and not written yet
                else if !file.contains(new) { try put(new, new) }
            }
            try log("keyword", 1)
        }
        push("Keyword") { [db] in
            for id in ids { try db.run("DELETE FROM keyword WHERE photo_id=?", [.int(id)]) }
            for r in before { try db.run("INSERT INTO keyword VALUES(?,?,?)", r) }
        }
    }
}
