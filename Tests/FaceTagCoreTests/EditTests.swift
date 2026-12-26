import CoreGraphics
import Foundation
import Testing
@testable import FaceTagCore

private let head = "<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"><rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\"><rdf:Description rdf:about=\"\" xmlns:dc=\"http://purl.org/dc/elements/1.1/\" xmlns:lr=\"http://ns.adobe.com/lightroom/1.0/\" xmlns:mwg-rs=\"http://www.metadataworkinggroup.com/schemas/regions/\" xmlns:stDim=\"http://ns.adobe.com/xap/1.0/sType/Dimensions#\" xmlns:stArea=\"http://ns.adobe.com/xmp/sType/Area#\">"
private let tail = "</rdf:Description></rdf:RDF></x:xmpmeta>"
private func bag(_ n: String, _ items: [String]) -> String { "<\(n)><rdf:Bag>\(items.map { "<rdf:li>\($0)</rdf:li>" }.joined())</rdf:Bag></\(n)>" }
/// A box as another program writes it, on the face `t.face(_, 0.1)`.
private func region(_ name: String?, _ more: String = "") -> String {
    "<mwg-rs:Regions rdf:parseType=\"Resource\"><mwg-rs:AppliedToDimensions stDim:w=\"6000\" stDim:h=\"4000\" stDim:unit=\"pixel\"/><mwg-rs:RegionList><rdf:Bag><rdf:li rdf:parseType=\"Resource\">\(name.map { "<mwg-rs:Name>\($0)</mwg-rs:Name>" } ?? "")<mwg-rs:Type>Face</mwg-rs:Type>\(more)<mwg-rs:Area stArea:x=\"0.15\" stArea:y=\"0.4\" stArea:w=\"0.1\" stArea:h=\"0.2\" stArea:unit=\"normalized\"/></rdf:li></rdf:Bag></mwg-rs:RegionList></mwg-rs:Regions>"
}
private func rig(_ body: String, files: [String] = ["a.nef"]) throws -> Rig {
    let t = try Rig(files: files); try t.db.run("UPDATE photo SET width=6000,height=4000")
    try Data((head + body + tail).utf8).write(to: URL(fileURLWithPath: t.photos + "/a.xmp")); return t
}
private func x(_ t: Rig, _ f: String = "a.xmp") throws -> (subject: [String], hierarchy: [String], person: [String], regions: [NamedRegion]) { try XMPEditor.read(try t.read(f)) }
private func text(_ t: Rig) throws -> String { String(decoding: try t.read("a.xmp"), as: UTF8.self) }
private func sync(_ t: Rig) throws { _ = try Scanner(db: t.db).readSidecars(root: try t.root.id) }

@Suite struct KeywordTests {
    private func start() throws -> (Rig, Int64) {
        let t = try rig(bag("dc:subject", ["holiday", "Lake", "Ana"]) + bag("lr:hierarchicalSubject", ["Place|Lake"])); return (t, try t.photo("a.nef"))
    }
    @Test func allAreShownAndNothingIsWrittenByLooking() throws {
        let (t, p) = try start(), was = try t.read("a.xmp"); try sync(t)
        #expect(try t.lib.keywords(photo: p) == ["holiday", "Lake", "Ana", "Place"]); #expect(try t.writer().plan().isEmpty); #expect(try t.read("a.xmp") == was)
    }
    @Test func changeRemoveAndAdd() throws {
        let (t, p) = try start(); try t.lib.setKeyword(photo: p, from: "Lake", to: "Pond"); try t.lib.setKeyword(photo: p, from: "holiday", to: ""); try t.lib.setKeyword(photo: p, from: nil, to: "2026")
        #expect(try t.lib.keywords(photo: p) == ["Pond", "Ana", "Place", "2026"])
        #expect(try t.write().1.updated == 1); let a = try x(t)
        #expect(a.subject == ["Ana", "Pond", "2026"] || a.subject.sorted() == ["2026", "Ana", "Pond"]); #expect(a.hierarchy == ["Place|Pond"] && a.person.isEmpty)
        #expect(try t.writer().plan().isEmpty); #expect(try t.db.int("SELECT count(*) FROM keyword") == 0); #expect(try t.lib.keywords(photo: p).sorted() == ["2026", "Ana", "Place", "Pond"])
    }
    @Test func changingAgainAndTakingBack() throws {
        let (t, p) = try start(); try t.lib.setKeyword(photo: p, from: "Lake", to: "Pond"); try t.lib.setKeyword(photo: p, from: "Pond", to: "Sea"); try t.lib.setKeyword(photo: p, from: nil, to: "new"); try t.lib.setKeyword(photo: p, from: "new", to: "")
        #expect(try t.lib.keywords(photo: p) == ["holiday", "Sea", "Ana", "Place"]); try t.lib.setKeyword(photo: p, from: "Sea", to: "Lake"); #expect(try t.writer().plan().isEmpty)
        try t.lib.setKeyword(photo: p, from: "holiday", to: ""); try t.lib.undo(); #expect(try t.writer().plan().isEmpty && t.lib.keywords(photo: p).contains("holiday"))
    }
    @Test func aKeywordThatIsAPersonIsShownAsThePerson() throws {
        let (t, p) = try start(); try t.lib.tag(photos: [p], name: "Ana"); #expect(try !t.lib.keywords(photo: p).contains("Ana"))
    }
    @Test func bothFilesOfAPhotoChange() throws {
        let t = try rig(bag("dc:subject", ["holiday"]), files: ["a.nef", "a.jpg"]); try Data((head + bag("dc:subject", ["holiday", "jpg only"]) + tail).utf8).write(to: URL(fileURLWithPath: t.photos + "/a.jpg.xmp"))
        try t.lib.setKeyword(photo: try t.photo("a.nef"), from: "holiday", to: "Trip"); _ = try t.write()
        #expect(try x(t).subject == ["Trip"]); #expect(try x(t, "a.jpg.xmp").subject.sorted() == ["Trip", "jpg only"])
    }
}

@Suite struct ExistingBoxTests {
    private func start(_ more: String = "", keyword: Bool = true, name: String? = "Ben") throws -> (Rig, Int64) {
        let t = try rig((keyword ? bag("dc:subject", ["Ben"]) : "") + region(name, more)), a = try t.face("a.nef", 0.1); try sync(t); return (t, a)
    }
    private func shown(_ t: Rig) throws -> [String] { try t.lib.faces(photo: try t.photo("a.nef")).map { $0.name ?? "-" } }
    private func move(_ t: Rig, _ a: Int64) throws { try t.lib.resize(face: a, to: CGRect(x: 0.3, y: 0.3, width: 0.1, height: 0.2)) }
    @Test(arguments: [true, false]) func renamed(_ keyword: Bool) throws {
        let (t, a) = try start(keyword: keyword); #expect(try shown(t) == ["Ben"]); try t.lib.name([a], "Eva"); #expect(try t.write().1.updated == 1)
        let r = try x(t); #expect(r.regions.map(\.name) == ["Eva"] && r.subject == ["Eva"]); #expect(try t.writer().plan().allSatisfy { $0.status == .unchanged })
    }
    @Test(arguments: [true, false]) func removed(_ keyword: Bool) throws {
        let (t, a) = try start(keyword: keyword); try t.lib.delete([a]); #expect(try t.write().1.updated == 1)
        let r = try x(t); #expect(r.regions.isEmpty && r.subject.isEmpty && r.person.isEmpty); #expect(try t.writer().plan().isEmpty)
    }
    @Test(arguments: [true, false]) func movedOrResized(_ keyword: Bool) throws {
        let (t, a) = try start(keyword: keyword); try move(t, a); #expect(try t.write().1.updated == 1)
        let r = try x(t); #expect(r.regions.map(\.name) == ["Ben"] && abs(r.regions[0].rect.midX - 0.35) < 0.001); #expect(r.subject == ["Ben"]); #expect(try t.writer().plan().allSatisfy { $0.status == .unchanged })
    }
    @Test func aLittleSmaller() throws {
        let (t, a) = try start(); try t.lib.resize(face: a, to: CGRect(x: 0.11, y: 0.31, width: 0.08, height: 0.18)); #expect(try t.write().1.updated == 1)
        let r = try x(t); #expect(r.regions.count == 1 && abs(r.regions[0].w - 0.08) < 0.001)
    }
    /// A box without a keyword is shown, and the file stays as it is until something is changed.
    @Test func withoutAKeywordItIsLeftAsItIs() throws {
        let (t, _) = try start(keyword: false), was = try t.read("a.xmp"); #expect(try shown(t) == ["Ben"]); try sync(t); #expect(try shown(t) == ["Ben"]); #expect(try t.writer().plan().isEmpty); #expect(try t.read("a.xmp") == was)
    }
    @Test(arguments: ["rename", "move", "remove"]) func whatAnotherProgramNoted(_ what: String) throws {
        let (t, a) = try start("<mwg-rs:Description>DETAIL</mwg-rs:Description>")
        if what == "rename" { try t.lib.name([a], "Eva") } else if what == "move" { try move(t, a) } else { try t.lib.delete([a]) }
        #expect(try t.write().1.updated == 1); #expect(try x(t).regions.count == (what == "remove" ? 0 : 1)); #expect(try text(t).contains("DETAIL") == (what != "remove"))          // goes on to the new box
    }
    @Test func aBoxWithNoNameIsNamed() throws {
        let t = try rig(region(nil)), a = try t.face("a.nef", 0.1); try t.lib.name([a], "Eva"); #expect(try t.write().1.updated == 1)
        #expect(try x(t).regions.map(\.name) == ["Eva"])          // one box, not two
    }
}
