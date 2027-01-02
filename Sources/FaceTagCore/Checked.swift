import Foundation

/// What the last check of a folder found, and what had been decided about each photo then, so that the next check looks only at
/// what was changed since. It says nothing about the files: what another program did to them is found by a check of everything,
/// and a write of a file that changed after it was looked at is refused as always.
public struct Checked: Codable, Sendable {
    public internal(set) var items: [SidecarWriter.Item] = []
    /// Per name of photos (a RAW and its JPEG are looked at together): what was decided about them.
    var marks: [String: UInt64] = [:]
    /// True once everything has been looked at.
    public internal(set) var complete = false
    public init() {}

    static func key(_ file: String) -> String { (file as NSString).deletingPathExtension.lowercased() }

    /// The photos of these files are looked at again by the next check: they were written, or what was to be written was thrown away.
    public mutating func forget(_ sidecars: Set<String>) {
        for i in items where sidecars.contains(i.sidecar) { for p in i.photos { marks[Self.key(p)] = nil } }
    }
}

extension SidecarWriter {
    /// What is decided about each photo of the folder now, as one number per name of photos. Read from the database only.
    func marks() throws -> [String: UInt64] {
        let id: [SQLValue] = [.int(root.id)], here = "IN (SELECT id FROM photo WHERE root_id=? AND missing=0)"
        var said: [Int64: String] = [:]
        func line(_ row: ArraySlice<SQLValue>) -> String {
            row.map { v -> String in
                switch v {
                case .int(let i): return "i\(i)"
                case .real(let d): return "r\(d.bitPattern)"
                case .text(let t): return "t" + t
                case .blob(let b): return "b\(b.count)"
                case .null: return "n"
                }
            }.joined(separator: "\u{3}") + "\u{4}"
        }
        func add(_ sql: String) throws {
            for r in try db.run(sql, id) { said[r[0].i, default: ""] += line(r.dropFirst()) }
        }
        try add("SELECT f.photo_id,n.name,f.x,f.y,f.w,f.h,f.confirmed,f.ignored FROM face f LEFT JOIN person n ON n.id=f.person_id WHERE (f.confirmed=1 OR f.ignored=2) AND f.photo_id \(here) ORDER BY f.id")
        try add("SELECT f.photo_id,j.person_id FROM face_rejection j JOIN face f ON f.id=j.face_id WHERE f.photo_id \(here) ORDER BY j.face_id,j.person_id")
        try add("SELECT t.photo_id,n.name FROM photo_person t JOIN person n ON n.id=t.person_id WHERE t.photo_id \(here) ORDER BY n.name")
        try add("SELECT photo_id,name,added FROM unsaved WHERE photo_id \(here) ORDER BY name,added")
        try add("SELECT photo_id,word,now FROM keyword WHERE photo_id \(here) ORDER BY word")
        try add("SELECT photo_id,how FROM box_fix WHERE photo_id \(here)")
        var out: [String: UInt64] = [:]
        for r in try db.run("SELECT id,rel_path,size,mtime,mark,status,held,width,height,orientation,cleared,stars,stars_c1,stars_file FROM photo WHERE root_id=? AND missing=0 ORDER BY rel_path", id) {
            // Upside-down photos are looked at once more after the update that marks their older face boxes.
            let photo = line(r.dropFirst()) + (said[r[0].i] ?? "") + (r[9].i == 3 ? "turned" : "")
            let key = Checked.key(r[1].s)
            var h = out[key] ?? 0xcbf29ce484222325          // FNV-1a: the same in every run, unlike Swift's own hashing
            for b in photo.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
            out[key] = h
        }
        return out
    }
}
