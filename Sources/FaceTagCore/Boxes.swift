import Foundation

extension Library {
    /// How to add the names to files whose face boxes were stated for another shape. Nil takes the choice back. No file is touched.
    public func setBoxFix(_ fix: BoxFix?, _ items: [SidecarWriter.Item], root: RootRow) throws {
        try db.transaction {
            for file in items.compactMap(\.photos.first) {
                try db.run("DELETE FROM box_fix WHERE photo_id IN (SELECT id FROM photo WHERE root_id=? AND rel_path=?)", [.int(root.id), .text(file)])
                if let fix { try db.run("INSERT INTO box_fix SELECT id,? FROM photo WHERE root_id=? AND rel_path=? AND missing=0", [.text(fix.rawValue), .int(root.id), .text(file)]) }
            }
        }
    }
}
