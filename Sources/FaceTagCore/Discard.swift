import Foundation

extension Library {
    /// Throws away what would be written to these files: the names, keywords and stars of their photos become what the files say now.
    /// No file is touched. One step to undo.
    public func discard(_ items: [SidecarWriter.Item], root: RootRow) throws {
        var photos: [(id: Int64, file: String, orientation: Int)] = [], ids = Set<Int64>()
        for file in items.flatMap({ $0.group.isEmpty ? $0.photos : $0.group }) {
            for r in try db.run("SELECT id,orientation FROM photo WHERE root_id=? AND rel_path=? AND missing=0 AND status='done' AND held=0", [.int(root.id), .text(file)]) where ids.insert(r[0].i).inserted {
                photos.append((r[0].i, file, Int(r[1].i)))
            }
        }
        guard !photos.isEmpty else { return }
        let these = "(" + photos.map { String($0.id) }.joined(separator: ",") + ")"
        let faces = try db.run("SELECT person_id,confirmed,ignored,x,y,w,h,suggested_id,id FROM face WHERE photo_id IN \(these)")
        let tags = try db.run("SELECT photo_id,person_id FROM photo_person WHERE photo_id IN \(these)")
        let waiting = try db.run("SELECT photo_id,name,added FROM unsaved WHERE photo_id IN \(these)")
        let words = try db.run("SELECT photo_id,word,now FROM keyword WHERE photo_id IN \(these)")
        let marks = try db.run("SELECT stars,stars_c1,stars_file,cleared,id FROM photo WHERE id IN \(these)")
        let fixes = try db.run("SELECT photo_id,how FROM box_fix WHERE photo_id IN \(these)")
        var folders = SidecarName.Folders(root.path)
        try db.transaction {
            for p in photos {
                let photo = root.path + "/" + p.file, old = FileManager.default.contents(atPath: root.path + "/" + folders.sidecar(p.file))
                let regions = try Embedded.seeded(photo, into: old).map { try XMPEditor.read($0).regions } ?? []
                for r in regions where !r.name.isEmpty {
                    let box = r.upright(orientation: p.orientation)
                    // A box moved here goes back to where the file has it, and one deleted here that the file still has comes back.
                    let same = "photo_id=? AND confirmed=1 AND person_id=(SELECT id FROM person WHERE name=?)", who: [SQLValue] = [.int(p.id), .text(r.name)]
                    if try db.int("SELECT count(*) FROM face WHERE \(same)", who) == 1 { try db.run("UPDATE face SET x=?,y=?,w=?,h=? WHERE \(same)", [.real(box.minX), .real(box.minY), .real(box.width), .real(box.height)] + who) }
                    for f in try db.run("SELECT id,x,y,w,h FROM face WHERE photo_id=? AND ignored<>0", [.int(p.id)]) where overlap(CGRect(x: f[1].d, y: f[2].d, width: f[3].d, height: f[4].d), box) >= 0.5 {
                        try db.run("UPDATE face SET ignored=0 WHERE id=?", [f[0]])
                    }
                }
                try db.run("UPDATE face SET person_id=NULL,confirmed=0,suggested_id=NULL,cluster_id=coalesce(cluster_id,(SELECT coalesce(max(cluster_id),0)+1 FROM face)) WHERE photo_id=? AND confirmed=1", [.int(p.id)])
                for q in ["DELETE FROM photo_person", "DELETE FROM keyword", "DELETE FROM unsaved", "DELETE FROM box_fix"] { try db.run("\(q) WHERE photo_id=?", [.int(p.id)]) }
                try db.run("UPDATE photo SET stars=NULL,stars_c1=NULL,stars_file=NULL,cleared=0 WHERE id=?", [.int(p.id)])
            }
        }
        try Scanner(db: db).readSidecars(root: root.id, only: ids)          // the names come back as the files have them
        try db.transaction { try db.run("DELETE FROM unsaved WHERE photo_id IN \(these)"); try log("correct", photos.count) }
        push("Undo changes to \(items.count) files") { [db] in
            let had = Set(faces.map { $0[8].i })
            for f in try db.run("SELECT id FROM face WHERE photo_id IN \(these)") where !had.contains(f[0].i) { try db.run("DELETE FROM face WHERE id=?", [f[0]]) }
            for f in faces { try db.run("UPDATE face SET person_id=?,confirmed=?,ignored=?,x=?,y=?,w=?,h=?,suggested_id=? WHERE id=?", f) }
            for q in ["DELETE FROM photo_person", "DELETE FROM keyword"] { try db.run("\(q) WHERE photo_id IN \(these)") }
            for t in tags { try db.run("INSERT OR IGNORE INTO photo_person VALUES(?,?)", t) }
            for w in words { try db.run("INSERT OR IGNORE INTO keyword VALUES(?,?,?)", w) }
            for f in fixes { try db.run("INSERT OR REPLACE INTO box_fix VALUES(?,?)", f) }
            for m in marks { try db.run("UPDATE photo SET stars=?,stars_c1=?,stars_file=?,cleared=? WHERE id=?", m) }
            try db.run("DELETE FROM unsaved WHERE photo_id IN \(these)")        // last: putting the names back noted them again
            for w in waiting { try db.run("INSERT OR IGNORE INTO unsaved VALUES(?,?,?)", w) }
        }
    }
}
