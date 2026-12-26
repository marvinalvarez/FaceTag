import Foundation
import Testing
@testable import FaceTagCore

/// A Capture One session and a sidecar say different things: the one saved last counts.
@Suite struct NewerTests {
    private func cos(_ t: Rig, stars: Int, keywords: String? = nil, saved: Double) throws {
        let dir = t.photos + "/CaptureOne/Settings1", f = dir + "/a.nef.cos"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let k = keywords.map { "<E K=\"Content_Keywords\" V=\"\($0)||0\" />" } ?? ""
        try Data("<?xml version=\"1.0\"?><IMG><VAR><AL><E K=\"Basic_Rating\" V=\"\(stars)\" />\(k)</AL><DL></DL></VAR></IMG>".utf8).write(to: URL(fileURLWithPath: f))
        try date(f, saved)
    }
    private func date(_ f: String, _ s: Double) throws { try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: s)], ofItemAtPath: f) }
    private func saved(_ f: String) throws -> Double { (try FileManager.default.attributesOfItem(atPath: f)[.modificationDate] as! Date).timeIntervalSince1970 }
    private func sidecar(_ t: Rig, rating: Int?, keyword: String? = nil, saved: Double) throws {
        let r = rating.map { " xmp:Rating=\"\($0)\"" } ?? "", k = keyword.map { "<dc:subject><rdf:Bag><rdf:li>\($0)</rdf:li></rdf:Bag></dc:subject>" } ?? ""
        try Data("<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"><rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\"><rdf:Description rdf:about=\"\" xmlns:xmp=\"http://ns.adobe.com/xap/1.0/\" xmlns:dc=\"http://purl.org/dc/elements/1.1/\"\(r)>\(k)</rdf:Description></rdf:RDF></x:xmpmeta>".utf8)
            .write(to: URL(fileURLWithPath: t.photos + "/a.xmp"))
        try date(t.photos + "/a.xmp", saved)
    }
    private func rating(_ t: Rig) throws -> String { Stars.inFile(try t.read("a.xmp")) }
    private func keywords(_ t: Rig) throws -> [String] { try XMPEditor.read(try t.read("a.xmp")).subject }
    private func named() throws -> Rig { let t = try Rig(files: ["a.nef"]); try t.lib.name([try t.face("a.nef")], "Ana"); return t }

    /// Ana is written, then Capture One saves a session that holds the keywords the file has, so the session is the newer of the two.
    private func writtenThenSaved(_ keywords: String) throws -> (Rig, Int64) {
        let t = try named(); _ = try t.write(); try date(t.photos + "/a.xmp", 1_000_000); try cos(t, stars: 0, keywords: keywords, saved: 2_000_000)
        return (t, try t.lib.people().first { $0.name == "Ana" }!.id)
    }
    /// The old name is the only keyword, or comes before others: it was added back either way, and written or refused.
    @Test(arguments: ["People|Ana", "People|Ana||0,Sea"]) func aRenamedNameDoesNotComeBackFromTheSession(_ keywords: String) throws {
        let (t, ana) = try writtenThenSaved(keywords); try t.lib.rename(person: ana, to: "Anna")
        #expect(try t.writer().plan().map(\.status) == [.update]); _ = try t.write()
        let want = keywords.contains("Sea") ? ["Anna", "Sea"] : ["Anna"]
        #expect(try self.keywords(t) == want); #expect(try XMPEditor.read(try t.read("a.xmp")).hierarchy == ["People|Anna"] + want.dropFirst())
        _ = try t.write(); #expect(try self.keywords(t) == want)
    }
    /// Renamed and written long ago, then Capture One saved the photo again with the old name still in it.
    @Test func anOldNameInTheSessionIsNotTakenOver() throws {
        let t = try Rig(files: ["a.nef"]); let f = try t.face("a.nef"); try t.lib.name([f], "Old"); _ = try t.write()
        try t.lib.rename(person: try t.lib.people()[0].id, to: "Ana"); _ = try t.write(); try date(t.photos + "/a.xmp", 1_000_000)
        try cos(t, stars: 0, keywords: "People|Old||0,Sea", saved: 2_000_000); _ = try t.write()
        #expect(try keywords(t) == ["Ana", "Sea"]); #expect(try XMPEditor.read(try t.read("a.xmp")).person == ["Ana"])
    }
    @Test func aDeletedNameDoesNotComeBackFromTheSession() throws {
        let (t, _) = try writtenThenSaved("People|Ana"); try t.lib.delete([try t.lib.faces(photo: try t.photo("a.nef"))[0].id]); _ = try t.write()
        #expect(try keywords(t) == []); _ = try t.write(); #expect(try keywords(t) == [])
        #expect(try XMPEditor.read(try t.read("a.xmp")).hierarchy == [])
    }
    @Test func aNewerSidecarKeepsItsStarsAndKeywords() throws {
        let t = try named(); try cos(t, stars: 3, keywords: "Beach", saved: 1_000_000); try sidecar(t, rating: 5, keyword: "Sea", saved: 2_000_000)
        #expect(Stars.now(t.photos + "/a.nef", nil) == 5); _ = try t.write()
        #expect(try rating(t) == "5"); #expect(try keywords(t) == ["Sea", "Ana"])
    }
    @Test func aNewerSessionWins() throws {
        let t = try named(); try sidecar(t, rating: 5, keyword: "Sea", saved: 1_000_000); try cos(t, stars: 3, keywords: "Beach", saved: 2_000_000)
        #expect(Stars.now(t.photos + "/a.nef", nil) == 3); _ = try t.write()
        #expect(try rating(t) == "3"); #expect(try keywords(t) == ["Sea", "Ana", "Beach"])
    }
    @Test func theSessionStillFillsWhatANewerSidecarLacks() throws {
        let t = try named(); try cos(t, stars: 3, keywords: "Beach", saved: 1_000_000); try sidecar(t, rating: nil, saved: 2_000_000); _ = try t.write()
        #expect(try rating(t) == "3"); #expect(try keywords(t) == ["Ana", "Beach"])
    }
    @Test func noStarsInANewerSidecarStaysNoStars() throws {
        let t = try named(); try cos(t, stars: 3, saved: 1_000_000); try sidecar(t, rating: 0, saved: 2_000_000); _ = try t.write()
        #expect(try rating(t) == "0")
    }
    @Test func aRemovedKeywordDoesNotComeBackFromTheSession() throws {
        let t = try Rig(files: ["a.nef"]); try cos(t, stars: 0, keywords: "Beach", saved: 1_000_000); try sidecar(t, rating: nil, keyword: "Beach", saved: 2_000_000)
        try t.lib.setKeyword(photo: try t.photo("a.nef"), from: "Beach", to: ""); _ = try t.write(); #expect(try keywords(t) == [])
        _ = try t.write(); #expect(try keywords(t) == [])
    }
    @Test func aNewerSidecarWithOnlyNamesStaysSo() throws {
        let t = try named(); try cos(t, stars: 0, keywords: "Beach", saved: 1_000_000); try sidecar(t, rating: nil, keyword: "Ana", saved: 2_000_000); _ = try t.write()
        #expect(try keywords(t) == ["Ana"])
    }
    @Test func starsGivenInFaceTagAreNewest() throws {
        let t = try named(); try cos(t, stars: 3, saved: 1_000_000); try sidecar(t, rating: 5, saved: 2_000_000); try t.lib.rate([try t.photo("a.nef")], 1); _ = try t.write()
        #expect(try rating(t) == "1")
    }
    @Test func aSaveAfterThePreviewAsksForANewOne() throws {
        let t = try named(); try cos(t, stars: 3, saved: 1_000_000); try sidecar(t, rating: 5, saved: 2_000_000)
        let w = try t.writer(), p = try w.plan(); try date(t.photos + "/CaptureOne/Settings1/a.nef.cos", 3_000_000)          // same stars, saved again
        #expect(w.write(p[0], run: 1).0 == .conflict); #expect(try rating(t) == "5")
        _ = try t.write(); #expect(try rating(t) == "3")
    }
}
