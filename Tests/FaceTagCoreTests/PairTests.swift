import Foundation
import Testing
@testable import FaceTagCore

/// Which photo has which sidecar, and what a sidecar takes over from inside the photo.
@Suite struct PairTests {
    private func put(_ t: Rig, _ f: String, _ d: Data) throws { try d.write(to: URL(fileURLWithPath: t.photos + "/" + f)) }
    private func there(_ t: Rig, _ f: String) -> Bool { FileManager.default.fileExists(atPath: t.photos + "/" + f) }
    private func xmp(_ t: Rig, _ f: String) throws -> (subject: [String], hierarchy: [String], person: [String], regions: [NamedRegion]) { try XMPEditor.read(try t.read(f)) }
    private func pair() throws -> Rig { try Rig(files: ["a.nef", "a.jpg"]) }

    @Test func rawAndJpegEachGetTheNames() throws {
        for named in ["a.nef", "a.jpg"] {
            let t = try pair(); try t.lib.name([try t.face(named)], "Ana")
            let p = try t.writer().plan(); #expect(p.map(\.sidecar) == ["a.jpg.xmp", "a.xmp"]); #expect(p.map(\.photos) == [["a.jpg"], ["a.nef"]]); #expect(p.map(\.status) == [.create, .create])
            let (_, r) = try t.write(); #expect(r.created == 2 && r.status == "completed")
            for f in ["a.xmp", "a.jpg.xmp"] { #expect(try xmp(t, f).subject == ["Ana"], "\(named) \(f)"); #expect(try xmp(t, f).regions.count == 1) }
            #expect(try t.writer().plan().allSatisfy { $0.status == .unchanged })
        }
    }
    private func names(_ t: Rig) throws -> [[String]] { try ["a.xmp", "a.jpg.xmp"].map { try xmp(t, $0).subject.sorted() } }
    @Test func namesGivenOnEitherReachBoth() throws {
        let t = try pair(); try t.lib.name([try t.face("a.nef", 0.1)], "Ana"); try t.lib.name([try t.face("a.jpg", 0.6)], "Ben"); _ = try t.write()
        #expect(try names(t) == [["Ana", "Ben"], ["Ana", "Ben"]])
        try t.lib.tag(photos: [try t.photo("a.jpg")], name: "Cy"); _ = try t.write()          // also once both are written
        #expect(try names(t) == [["Ana", "Ben", "Cy"], ["Ana", "Ben", "Cy"]]); #expect(try t.writer().plan().allSatisfy { $0.status == .unchanged })
    }
    @Test func aNameTakenOffOneLeavesBoth() throws {
        for from in ["a.nef", "a.jpg"] {
            let t = try pair(); try t.lib.name([try t.face("a.nef")], "Ana"); _ = try t.write()
            try t.lib.remove(person: try t.lib.person(named: "Ana"), photo: try t.photo(from)); _ = try t.write()
            #expect(try names(t) == [[], []], "\(from)"); for f in ["a.xmp", "a.jpg.xmp"] { #expect(try xmp(t, f).regions.isEmpty && xmp(t, f).person.isEmpty) }
            #expect(try t.writer().plan().isEmpty)
        }
    }
    @Test func theSameFaceInTheOtherFileIsNamed() throws {
        let t = try pair(), a = try t.face("a.nef"), b = try t.face("a.jpg"); try t.lib.name([a], "Ana")
        #expect(try t.lib.face(b)?.name == "Ana"); #expect(try t.lib.photoTags(try t.photo("a.jpg")).isEmpty)
        try t.lib.name([b], "Eva"); #expect(try t.lib.face(a)?.name == "Eva"); try t.lib.undo(); #expect(try t.lib.face(a)?.name == "Ana" && t.lib.face(b)?.name == "Ana")
        try t.lib.undo(); #expect(try t.lib.face(a)?.name == nil && t.lib.face(b)?.name == nil)
    }
    @Test func aCroppedCopyGetsTheNamesWithoutBoxes() throws {
        let t = try pair(); try t.db.run("UPDATE photo SET width=4000 WHERE rel_path='a.jpg'"); try t.lib.name([try t.face("a.nef")], "Ana"); _ = try t.write()
        #expect(try xmp(t, "a.jpg.xmp").subject == ["Ana"]); #expect(try xmp(t, "a.jpg.xmp").regions.isEmpty); #expect(try xmp(t, "a.xmp").regions.count == 1)
    }
    @Test func eachReadsItsOwnSidecar() throws {
        let t = try pair(); try t.lib.name([try t.face("a.nef", 0.1)], "Ana"); _ = try t.write()
        let named = try XMPEditor.merge(nil, managed: Managed(), tags: PeopleTags(names: ["Ben"], regions: [], width: 0, height: 0)).data!
        try put(t, "a.jpg.xmp", named); _ = try Scanner(db: t.db).readSidecars(root: try t.root.id)
        #expect(try t.lib.photoTags(try t.photo("a.jpg")).map(\.1) == ["Ben"]); #expect(try t.lib.photoTags(try t.photo("a.nef")).isEmpty)
    }
    @Test func aRawThatIsNotScannedOwnsThePlainName() throws {
        let t = try Rig(files: ["a.jpg"]); try t.lib.name([try t.face("a.jpg")], "Ana")
        let w = try t.writer(), before = try w.plan(); #expect(before.map(\.sidecar) == ["a.xmp"])
        try put(t, "a.arw", Data("raw".utf8))
        #expect(w.write(before[0], run: 1).0 == .conflict); #expect(!there(t, "a.xmp"))
        #expect(try w.plan().map(\.sidecar) == ["a.jpg.xmp"])
    }
    @Test func namingFollowsLightCraft() {
        func of(_ p: String, _ files: [String], _ there: Set<String> = []) -> String { SidecarName.of(p, among: files) { there.contains($0) } }
        #expect(of("d/A.JPG", ["d/A.JPG"]) == "d/A.xmp")
        #expect(of("d/A.JPG", ["d/A.JPG", "d/a.nef"]) == "d/A.JPG.xmp"); #expect(of("d/a.nef", ["d/A.JPG", "d/a.nef"]) == "d/a.xmp")
        #expect(of("a.jpg", ["a.jpg", "a.mov"]) == "a.xmp"); #expect(of("a.png", ["a.png", "a.mov"]) == "a.png.xmp")
        #expect(of("a.jpg", ["a.jpg"], ["a.jpg.xmp"]) == "a.jpg.xmp"); #expect(of("a.jpg", ["a.jpg"], ["a.jpg.xmp", "a.xmp"]) == "a.xmp")
    }

    // MARK: what is inside the photo

    private let spaces = "xmlns:dc=\"http://purl.org/dc/elements/1.1/\" xmlns:mwg-rs=\"http://www.metadataworkinggroup.com/schemas/regions/\" xmlns:stArea=\"http://ns.adobe.com/xmp/sType/Area#\""
    private var inside: String {
        "<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"><rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\" \(spaces)><rdf:Description rdf:about=\"\">"
        + "<dc:subject><rdf:Bag><rdf:li>Holiday</rdf:li></rdf:Bag></dc:subject>"
        + "<mwg-rs:Regions rdf:parseType=\"Resource\"><mwg-rs:RegionList><rdf:Bag><rdf:li rdf:parseType=\"Resource\"><mwg-rs:Name>Carol</mwg-rs:Name><mwg-rs:Type>Face</mwg-rs:Type>"
        + "<mwg-rs:Area rdf:parseType=\"Resource\"><stArea:x>0.8</stArea:x><stArea:y>0.2</stArea:y><stArea:w>0.1</stArea:w><stArea:h>0.1</stArea:h></mwg-rs:Area></rdf:li></rdf:Bag></mwg-rs:RegionList></mwg-rs:Regions>"
        + "</rdf:Description></rdf:RDF></x:xmpmeta>"
    }
    private func jpeg() -> Data {
        let segment = Data("http://ns.adobe.com/xap/1.0/\0".utf8) + Data(inside.utf8), n = segment.count + 2
        return Data([0xFF, 0xD8, 0xFF, 0xE1, UInt8(n >> 8), UInt8(n & 255)]) + segment + Data([0xFF, 0xD9])
    }
    @Test(arguments: ["a.jpg", "a.tif"]) func aNewSidecarTakesOverWhatThePhotoHolds(_ file: String) throws {
        let t = try Rig(files: [file]); try put(t, file, file.hasSuffix("jpg") ? jpeg() : Data("II*\0junk".utf8) + Data(inside.utf8) + Data("junk".utf8))
        _ = try Scanner(db: t.db).list(t.photos); try t.db.run("UPDATE photo SET status='done',width=6000,height=4000")
        try t.lib.name([try t.face(file)], "Ana")
        let w = try t.writer(), p = try w.plan(); #expect(p.map(\.status) == [.create])
        let shown = try w.contents(p[0]); #expect(shown.old == nil)
        _ = try t.write(); let x = try xmp(t, "a.xmp")
        #expect(x.subject == ["Holiday", "Ana"]); #expect(x.regions.map(\.name) == ["Carol", "Ana"]); #expect(try t.read("a.xmp").count == shown.new!.count)
        #expect(try t.writer().plan().allSatisfy { $0.status == .unchanged })
    }
    @Test func anExistingSidecarTakesOverOnlyMissingBoxes() throws {
        let t = try Rig(files: ["a.jpg"]); try put(t, "a.jpg", jpeg()); _ = try Scanner(db: t.db).list(t.photos); try t.db.run("UPDATE photo SET status='done',width=6000,height=4000")
        try put(t, "a.xmp", try XMPEditor.merge(nil, managed: Managed(), tags: PeopleTags(names: ["Dee"], regions: [], width: 0, height: 0)).data!)
        try t.lib.name([try t.face("a.jpg")], "Ana"); _ = try t.write(); let x = try xmp(t, "a.xmp")
        #expect(x.subject == ["Dee", "Ana"]); #expect(x.regions.map(\.name) == ["Carol", "Ana"])
    }
    @Test func anUpsideDownPhotoSaysHowItsBoxesAreMeant() throws {
        for (o, marked) in [(1, false), (3, true), (6, false), (8, false)] {
            let t = try Rig(); try t.db.run("UPDATE photo SET orientation=?", [.int(Int64(o))]); try t.lib.name([try t.face("a.nef")], "Ana"); _ = try t.write()
            #expect(String(decoding: try t.read("a.xmp"), as: UTF8.self).contains("<mwg-rs:Rotation>3.14159</mwg-rs:Rotation>") == marked, "\(o)")
        }
    }
}
