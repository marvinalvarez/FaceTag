import Foundation

/// Stars the user gave in FaceTag, kept until they are written, like names. The last change counts: `session` and `file` are what Capture One's
/// session and the .xmp file said at that moment ("" = none, nil = not known). If one of them says something else now, it was changed later.
public struct Stars: Equatable, Codable, Sendable {
    let mine: Int; var session: String?, file: String?

    /// No stars is written in several ways.
    static func plain(_ s: String?) -> String { s == nil || s == "0" ? "" : s! }
    static func inFile(_ d: Data?) -> String { d.flatMap { try? XMPEditor.parts(try XMPEditor.parse($0).1, XMPEditor.xmp, "Rating")[""] } ?? "" }
    static func read(_ sidecar: String) -> Data? { var s = stat(); return lstat(sidecar, &s) == 0 && s.st_mode & S_IFMT == S_IFREG && s.st_size < 20_000_000 ? try? Data(contentsOf: URL(fileURLWithPath: sidecar)) : nil }
    static func sidecar(_ photo: String) -> String { SidecarName.at(photo) }

    private func sameSession(_ i: SessionInfo?) -> Bool { session == nil || session == Self.plain(i?.value(SessionInfo.stars)) }
    /// `file`: the rating in the .xmp file now.
    func counts(_ i: SessionInfo?, file now: String) -> Bool { sameSession(i) && (file == nil || Self.plain(now) == file || Self.plain(now) == Self.plain(String(mine))) }
    /// What goes into the sidecar: the session's metadata, with these stars in place of its own.
    func over(_ i: SessionInfo?, file now: String) -> SessionInfo? {
        guard sameSession(i) else { return i }                                     // changed in Capture One since
        var o = i ?? SessionInfo(); o.set[SessionInfo.stars] = nil; o.read[SessionInfo.stars] = nil
        if counts(i, file: now) { o.set[SessionInfo.stars] = String(mine); o.read[SessionInfo.stars] = now }
        return i == nil && o == SessionInfo() ? nil : o
    }
    /// The stars a photo has now. `photo`: what is in the photo itself, from the camera.
    static func now(_ path: String, _ mine: Stars?, photo: Int = 0) -> Int {
        let i = (try? CaptureOne.info(path)) ?? nil, f = inFile(read(sidecar(path))), k = SessionInfo.stars, there = !plain(f).isEmpty
        if let mine, mine.counts(i, file: f) { return mine.mine }
        let newer = there && CaptureOne.older(than: sidecar(path), path)          // the .xmp file was saved after the session
        let all = [mine?.sameSession(i) == true || newer ? nil : i?.set[k], there ? f : nil, i?.read[k]].compactMap { $0 }
        return all.first.map { min(max(Int($0) ?? 0, 0), 5) } ?? photo
    }
}

extension Library {
    static func stars(_ r: ArraySlice<SQLValue>) -> Stars? { let a = Array(r); return a[0].isNull ? nil : Stars(mine: Int(a[0].i), session: a[1].isNull ? nil : a[1].s, file: a[2].isNull ? nil : a[2].s) }
    /// What was given in FaceTag; the photo may have other stars by now, see `Stars.now`.
    public func stars(photo: Int64) throws -> Stars? { try db.run("SELECT stars,stars_c1,stars_file FROM photo WHERE id=?", [.int(photo)]).first.flatMap { Self.stars($0[...]) } }
    /// 1 to 5 stars, 0 takes them away. Reaches the .xmp files at the next write. The same photo in another folder of the list gets them too.
    public func rate(_ photos: [Int64], _ n: Int) throws {
        guard (0...5).contains(n) else { throw DBError(description: "Stars go from 0 to 5.") }
        var was: [[SQLValue]] = []
        try db.transaction {
            for p in Set(try photos.compactMap { try photo($0)?.path }) {
                let c1 = Stars.plain(((try? CaptureOne.info(p)) ?? nil)?.value(SessionInfo.stars)), file = Stars.plain(Stars.inFile(Stars.read(Stars.sidecar(p))))
                for r in try db.run("SELECT p.stars,p.stars_c1,p.stars_file,p.id FROM photo p JOIN library_root r ON r.id=p.root_id WHERE r.path||'/'||p.rel_path=?", [.text(p)]) {
                    was.append(r); try db.run("UPDATE photo SET stars=?,stars_c1=?,stars_file=? WHERE id=?", [.int(Int64(n)), .text(c1), .text(file), r[3]])
                }
            }
            try log("stars", photos.count)
        }
        push(n == 0 ? "Clear Stars" : "\(n) Star\(n == 1 ? "" : "s")") { [db] in for r in was { try db.run("UPDATE photo SET stars=?,stars_c1=?,stars_file=? WHERE id=?", r) } }
    }
}
