import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import FaceTagCore

/// A throwaway photo folder and database.
final class Rig {
    let base: URL, photos: String, db: Database, lib: Library
    init(files: [String] = ["a.nef", "sub/b.nef", "c.nef"]) throws {
        base = URL(fileURLWithPath: Scanner.clean(NSTemporaryDirectory())).appendingPathComponent("ft-" + UUID().uuidString)
        photos = base.path + "/photos"
        for f in files { let u = URL(fileURLWithPath: photos + "/" + f); try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true); try Data("photo \(f)".utf8).write(to: u) }
        db = try Database(path: base.path + "/state/t.sqlite"); lib = Library(db: db)
        _ = try Scanner(db: db).list(photos)
        try db.run("UPDATE photo SET status='done',width=6000,height=4000")
    }
    deinit { try? FileManager.default.removeItem(at: base) }
    var root: RootRow { get throws { try lib.roots()[0] } }
    func photo(_ f: String) throws -> Int64 { try db.int("SELECT id FROM photo WHERE rel_path=?", [.text(f)]) }
    func face(_ f: String, _ x: Double = 0.4, v: [Float]? = nil) throws -> Int64 {
        let e = v.map { $0.map { Float16($0) }.withUnsafeBytes { Data($0) } } ?? Data()
        try db.run("INSERT INTO face(photo_id,x,y,w,h,quality,model,embedding) VALUES(?,?,0.5,0.1,0.2,0.9,?,?)", [.int(try photo(f)), .real(x), .text(Embedder.modelID), .blob(e)]); return db.lastID
    }
    func writer() throws -> SidecarWriter { SidecarWriter(db: db, root: try root) }
    func write() throws -> (Int64, RunReport) { Runs(db: db, model: base).write(try writer().plan(), root: try root) }
    func read(_ f: String) throws -> Data { try Data(contentsOf: URL(fileURLWithPath: photos + "/" + f)) }
    /// Every path below the photo folder with its content hash, or "dir"/"link".
    func inventory() throws -> [String: String] {
        var o: [String: String] = [:]
        for p in try FileManager.default.subpathsOfDirectory(atPath: photos) {
            let f = photos + "/" + p, t = try FileManager.default.attributesOfItem(atPath: f)[.type] as? FileAttributeType
            o[p] = t == .typeRegular ? SidecarWriter.hash(try Data(contentsOf: URL(fileURLWithPath: f))) + SidecarWriter.fingerprint(f) : t == .typeDirectory ? "dir" : "link"
        }
        return o
    }
}

let rich = """
<?xpacket begin="\u{FEFF}" id="W5M0MpCehiHzreSzNTczkc9d"?>
<x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="Adobe XMP Core 7.0">
 <!-- keep this comment -->
 <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
  <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" xmlns:q="http://example.invalid/unknown/" xmp:Rating="4" crs:Exposure2012="+0.50" q:Secret="a &amp; b">
   <q:Deep rdf:parseType="Resource"><q:One>1</q:One></q:Deep>
  </rdf:Description>
  <rdf:Description rdf:about="" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:mwg-rs="http://www.metadataworkinggroup.com/schemas/regions/" xmlns:stDim="http://ns.adobe.com/xap/1.0/sType/Dimensions#" xmlns:stArea="http://ns.adobe.com/xmp/sType/Area#">
   <dc:subject><rdf:Bag><rdf:li>holiday</rdf:li><rdf:li>Bob</rdf:li></rdf:Bag></dc:subject>
   <dc:rights><rdf:Alt><rdf:li xml:lang="x-default">(c) Me</rdf:li></rdf:Alt></dc:rights>
   <mwg-rs:Regions rdf:parseType="Resource"><mwg-rs:AppliedToDimensions stDim:w="6000" stDim:h="4000" stDim:unit="pixel"/>
    <mwg-rs:RegionList><rdf:Bag><rdf:li><rdf:Description mwg-rs:Name="Carol" mwg-rs:Type="Face" mwg-rs:Rotation="0.1"><mwg-rs:Area stArea:x="0.8" stArea:y="0.2" stArea:w="0.1" stArea:h="0.1" stArea:unit="normalized"/></rdf:Description></rdf:li></rdf:Bag></mwg-rs:RegionList></mwg-rs:Regions>
  </rdf:Description>
 </rdf:RDF>
</x:xmpmeta>
<?xpacket end="w"?>
"""
func tags(_ n: [String], _ r: [NamedRegion] = []) -> PeopleTags { PeopleTags(names: n, regions: r, width: 6000, height: 4000) }

@Suite struct XMPTests {
    @Test func newSidecarHasAllFourFields() throws {
        let r = NamedRegion(name: "Zoë 王", x: 0.3, y: 0.4, w: 0.1, h: 0.15), m = try XMPEditor.merge(nil, managed: Managed(), tags: tags(["Zoë 王", "O'Brien & Sons <x>"], [r]))
        let x = try XMPEditor.read(m.data!)
        #expect(Set(x.subject) == ["Zoë 王", "O'Brien & Sons <x>"]); #expect(x.hierarchy.contains("People|Zoë 王")); #expect(x.person.count == 2); #expect(x.regions.count == 1 && x.regions[0].same(r))
    }
    @Test func keepsEverythingElse() throws {
        let r = NamedRegion(name: "Ana", x: 0.3, y: 0.4, w: 0.1, h: 0.15), old = Data(rich.utf8), m = try XMPEditor.merge(old, managed: Managed(), tags: tags(["Ana", "Bob"], [r])), s = String(decoding: m.data!, as: UTF8.self)
        for k in ["keep this comment", "a &amp; b", "crs:Exposure2012=\"+0.50\"", "<q:One>1</q:One>", "mwg-rs:Rotation=\"0.1\"", "(c) Me"] { #expect(s.contains(k), "\(k)") }
        #expect(m.managed.subject == ["Ana"])                  // Bob was there already, so he is not ours
        #expect(try XMPEditor.read(m.data!).regions.map(\.name) == ["Carol", "Ana"])
        let again = try XMPEditor.merge(m.data, managed: m.managed, tags: tags(["Ana", "Bob"], [r])); #expect(again.data == nil && again.managed == m.managed)
        let gone = try XMPEditor.merge(m.data, managed: m.managed, tags: tags([])), x = try XMPEditor.read(gone.data!)
        #expect(x.subject == ["holiday", "Bob"] && x.person.isEmpty && x.hierarchy.isEmpty && x.regions.map(\.name) == ["Carol"])
    }
    @Test func renameReplacesOnlyOurs() throws {
        let a = try XMPEditor.merge(Data(rich.utf8), managed: Managed(), tags: tags(["Ana"], [NamedRegion(name: "Ana", x: 0.3, y: 0.4, w: 0.1, h: 0.1)]))
        let b = try XMPEditor.merge(a.data, managed: a.managed, tags: tags(["Anna"], [NamedRegion(name: "Anna", x: 0.3, y: 0.4, w: 0.1, h: 0.1)])), x = try XMPEditor.read(b.data!)
        #expect(x.subject == ["holiday", "Bob", "Anna"] && x.hierarchy == ["People|Anna"] && x.regions.map(\.name) == ["Carol", "Anna"]); #expect(b.removed == ["Ana"])
    }
    @Test func refusesDisagreementAndDamage() {
        let clash = NamedRegion(name: "Dave", x: 0.8, y: 0.2, w: 0.1, h: 0.1)
        #expect(throws: XMPConflict.self) { try XMPEditor.merge(Data(rich.utf8), managed: Managed(), tags: tags(["Dave"], [clash])) }
        for bad in ["", "<a><b></a>", "<!DOCTYPE x [<!ENTITY e SYSTEM 'file:///etc/passwd'>]><x>&e;</x>", rich.replacingOccurrences(of: "<rdf:Bag><rdf:li>holiday</rdf:li><rdf:li>Bob</rdf:li></rdf:Bag>", with: "holiday")] {
            #expect(throws: XMPConflict.self) { try XMPEditor.merge(Data(bad.utf8), managed: Managed(), tags: tags(["Ana"])) }
        }
    }
    /// A bright patch is placed in the stored image; it must be found again through ImageIO's rotated preview.
    @Test(arguments: 1...8) func orientation(_ o: Int) throws {
        let W = 600, H = 400, c = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.setFillColor(gray: 1, alpha: 1); c.fill(CGRect(x: 90, y: H - 60 - 40, width: 60, height: 40))      // stored centre (120,80) from top left
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("o\(o)-\(UUID()).jpg"), d = CGImageDestinationCreateWithURL(u as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(d, c.makeImage()!, [kCGImagePropertyOrientation: o] as CFDictionary); #expect(CGImageDestinationFinalize(d)); defer { try? FileManager.default.removeItem(at: u) }
        let img = try Detector.preview(u, maxPixel: 600), w = img.width, h = img.height
        var px = [UInt8](repeating: 0, count: w * h); CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        let on = px.indices.filter { px[$0] > 128 }, xs = on.map { $0 % w }, ys = on.map { $0 / w }
        let box = CGRect(x: Double(xs.min()!) / Double(w), y: 1 - Double(ys.max()! + 1) / Double(h), width: Double(xs.max()! - xs.min()! + 1) / Double(w), height: Double(ys.max()! - ys.min()! + 1) / Double(h))
        let g = Detector.geometry(u), r = NamedRegion(name: "n", upright: box, orientation: g.orientation)
        #expect(g.w == 600 && g.h == 400 && g.orientation == o)
        #expect(abs(r.x - 0.2) < 0.01 && abs(r.y - 0.2) < 0.01 && abs(r.w - 0.1) < 0.01 && abs(r.h - 0.1) < 0.01, "\(r)")
    }
}

@Suite struct WriterTests {
    @Test func createsAndUpdates() throws {
        let t = try Rig(); try Data(rich.utf8).write(to: URL(fileURLWithPath: t.photos + "/c.xmp")); let before = try t.inventory()
        try t.lib.name([try t.face("a.nef"), try t.face("c.nef")], "Ana"); try t.lib.tag(photos: [try t.photo("sub/b.nef")], name: "Ben")
        #expect(try t.inventory() == before)                                   // naming writes nothing
        let plan = try t.writer().plan(); #expect(plan.map(\.status) == [.create, .update, .create]); #expect(try t.inventory() == before)
        let (_, r) = try t.write(); #expect(r.created == 2 && r.updated == 1 && r.status == "completed" && r.nonXMPWrites == 0)
        let after = try t.inventory(); #expect(Set(after.keys) == Set(before.keys).union(["a.xmp", "sub/b.xmp"]))
        for (k, v) in before where !k.hasSuffix(".xmp") { #expect(after[k] == v, "\(k)") }
        #expect(try XMPEditor.read(t.read("sub/b.xmp")).regions.isEmpty)       // tagged without a face: no invented box
        let (_, again) = try t.write(); #expect(again.unchanged == 3 && again.pathsWritten == 0); #expect(try t.inventory() == after)
    }
    @Test func correctionRemovesOldName() throws {
        let t = try Rig(); let f = try t.face("a.nef"); try t.lib.name([f], "Ana"); _ = try t.write(); try t.lib.name([f], "Eva"); _ = try t.write()
        #expect(try XMPEditor.read(t.read("a.xmp")).subject == ["Eva"])
        try t.lib.reject([f], person: try t.lib.person(named: "Eva")); _ = try t.write(); #expect(try XMPEditor.read(t.read("a.xmp")).subject.isEmpty)
    }
    @Test func outsideEditDuringWriteWins() throws {
        for existing in [true, false] {
            let t = try Rig(), side = URL(fileURLWithPath: t.photos + "/a.xmp"); if existing { try Data(rich.utf8).write(to: side) }
            try t.lib.name([try t.face("a.nef")], "Ana"); let w = try t.writer(), p = try w.plan()
            w.hook = { if $0 == "staged" { try Data("other".utf8).write(to: side) } }
            #expect(w.write(p[0], run: 1).0 == .conflict); #expect(try t.read("a.xmp") == Data("other".utf8)); #expect(try Set(t.inventory().keys) == ["a.nef", "a.xmp", "c.nef", "sub", "sub/b.nef"])
        }
    }
    struct Crash: Error {}
    @Test(arguments: ["staged", "renamed"]) func crashRecovery(_ at: String) throws {
        let t = try Rig(); try Data(rich.utf8).write(to: URL(fileURLWithPath: t.photos + "/a.xmp")); try t.lib.name([try t.face("a.nef")], "Ana")
        let w = try t.writer(), p = try w.plan(); w.hook = { if $0 == at { throw Crash() } }; _ = w.write(p[0], run: 1)
        #expect(try t.db.int("SELECT count(*) FROM xmp_txn WHERE state='writing'") == 1)
        #expect(try t.writer().recover() == 1); #expect(try !t.inventory().keys.contains { $0.contains(".facetag-") })
        if at == "staged" { #expect(try t.read("a.xmp") == Data(rich.utf8)); #expect(try t.writer().plan()[0].status == .update) } else { #expect(try t.writer().plan()[0].status == .unchanged) }
    }
    @Test func drivesWithoutExclusiveRename() throws {
        let t = try Rig(); try t.lib.name([try t.face("a.nef"), try t.face("c.nef")], "Ana"); let w = try t.writer(); w.noExclusiveRename = true; let p = try w.plan()
        #expect(w.write(p[0], run: 1).0 == .create); #expect(try XMPEditor.read(t.read("a.xmp")).subject == ["Ana"])
        w.hook = { if $0 == "direct" { try Data("other".utf8).write(to: URL(fileURLWithPath: t.photos + "/c.xmp")) } }
        #expect(w.write(p[1], run: 1).0 == .conflict); #expect(try t.read("c.xmp") == Data("other".utf8)); #expect(try Set(t.inventory().keys) == ["a.nef", "a.xmp", "c.nef", "c.xmp", "sub", "sub/b.nef"])
    }
    @Test func refusesUnsafePaths() throws {
        let t = try Rig(), w = try t.writer(), out = t.base.path + "/outside"
        try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true); try FileManager.default.createSymbolicLink(atPath: t.photos + "/link", withDestinationPath: out)
        try Data().write(to: URL(fileURLWithPath: out + "/x")); try FileManager.default.createSymbolicLink(atPath: t.photos + "/a.xmp", withDestinationPath: out + "/x")
        for p in ["a.nef", "a.jpg", "a.xmp.tmp", "../a.xmp", "sub/../../a.xmp", "link/a.xmp", "a.xmp", "/etc/a.xmp", "none/a.xmp", ""] { #expect(throws: XMPConflict.self, "\(p)") { try w.guarded(p) } }
        #expect(try w.guarded("sub/b.xmp").hasSuffix("/photos/sub/b.xmp"))
    }
    @Test func offlineAndReadOnly() throws {
        let t = try Rig(); try t.lib.name([try t.face("a.nef")], "Ana"); let w = try t.writer(), p = try w.plan()
        chmod(t.photos, 0o555); #expect(w.write(p[0], run: 1).0 == .conflict); chmod(t.photos, 0o755)
        try FileManager.default.moveItem(atPath: t.photos, toPath: t.photos + "-x"); #expect(w.write(p[0], run: 1).0 == .failed); try FileManager.default.moveItem(atPath: t.photos + "-x", toPath: t.photos)
        #expect(try Set(t.inventory().keys) == ["a.nef", "c.nef", "sub", "sub/b.nef"])
    }
    @Test func exportOnlyOutsidePhotoFolders() throws {
        let t = try Rig(), r = Runs(db: t.db, model: t.base)
        #expect(throws: DBError.self) { try r.export("x", to: URL(fileURLWithPath: t.photos + "/sub/r.txt")) }; try r.export("x", to: t.base.appendingPathComponent("r.txt"))
    }
}

@Suite struct PeopleTests {
    func vec(_ seed: Int, _ noise: Float = 0) -> [Float] {
        var g = SystemRandomNumberGenerator(); var v: [Float] = (0..<512).map { (i: Int) -> Float in
            let base = Float(sin(Double((i + 1) * (seed * 7919 + 13))))
            return noise > 0 ? base + Float.random(in: -noise...noise, using: &g) : base
        }
        let n = v.reduce(0) { $0 + $1 * $1 }.squareRoot(); v = v.map { $0 / n }; return v
    }
    @Test func groupsNamesAndRemembers() throws {
        let t = try Rig(files: (0..<30).map { "p\($0).nef" }); var a: [Int64] = [], b: [Int64] = []
        for i in 0..<20 { a.append(try t.face("p\(i).nef", 0.1, v: vec(1, 0.5))) }; for i in 0..<10 { b.append(try t.face("p\(i).nef", 0.6, v: vec(2, 0.5))) }
        try Clusterer().run(t.db); let g = try t.lib.groups(); #expect(g.map(\.faces) == [20, 10] && g.map(\.photos) == [20, 10])
        let all = try t.lib.faces(group: g[0].id).map(\.id); #expect(Set(all) == Set(a))
        try t.lib.name(Array(a.dropLast()), "Ana"); #expect(try t.lib.people().map(\.photos) == [19])
        let ids = try t.lib.groups().map(\.id); try Clusterer().refreshSuggestions(t.db); #expect(try t.lib.suggestions().count == 1 && t.lib.groups().map(\.id) == ids)
        try Clusterer().run(t.db); let s = try t.lib.suggestions(); #expect(s.count == 1 && s[0].1.map(\.id) == [a.last!])      // known person suggested, not confirmed
        try t.lib.reject([a.last!], person: s[0].0.id); try Clusterer().run(t.db); #expect(try t.lib.suggestions().isEmpty)       // and a "no" is remembered
        try t.lib.undo(); try Clusterer().run(t.db); #expect(try t.lib.suggestions().count == 1)
        try t.lib.undo(); #expect(try t.lib.db.int("SELECT count(*) FROM face WHERE confirmed=1") == 0)
    }
    @Test func splitAndMergeSurviveRegrouping() throws {
        let t = try Rig(files: (0..<12).map { "p\($0).nef" }); var a: [Int64] = []; for i in 0..<12 { a.append(try t.face("p\(i).nef", v: vec(1, 0.5))) }
        try Clusterer().run(t.db); try t.lib.split(Array(a[0..<4])); try Clusterer().run(t.db)
        let g = try t.lib.groups(); #expect(g.map(\.faces).sorted() == [4, 8]); try t.lib.merge(groups: g.map(\.id)); try Clusterer().run(t.db); #expect(try t.lib.groups().map(\.faces) == [12])
    }
    @Test func twoFacesInOnePhotoNeverJoin() {
        let v = vec(1); let r = Clusterer().group([.init(id: 1, photo: 1, unclear: false, fixed: nil), .init(id: 2, photo: 1, unclear: false, fixed: nil)], v + v); #expect(r.group[0] != r.group[1])
    }
    @Test func namesAndPeople() throws {
        let t = try Rig(); for bad in ["", "  ", "Tan, Ah Kow", "a|b", "a;b"] { #expect(throws: DBError.self) { try t.lib.person(named: bad) } }
        let p = try t.lib.person(named: " Zoe\u{308}  Tan "); #expect(try t.lib.person(named: "ZOË TAN") == p)
        let f = try t.face("a.nef"); try t.lib.name([f], "Ana"); try t.lib.rename(person: try t.lib.person(named: "Ana"), to: "Zoë Tan"); #expect(try t.lib.people().map(\.name) == ["Zoë Tan"])
        try t.lib.undo(); #expect(try t.lib.people().map(\.name) == ["Ana", "Zoë Tan"] && t.lib.people()[0].faces == 1)
        let m = try t.lib.addFace(photo: try t.photo("c.nef"), box: CGRect(x: 0.9, y: 0.9, width: 0.3, height: 0.3), name: "Ana"); #expect(abs(try t.lib.faces(photo: try t.photo("c.nef"))[0].box.maxX - 1) < 1e-9)
        try t.lib.undo(); #expect(try t.db.int("SELECT count(*) FROM face WHERE id=?", [.int(m)]) == 0)
    }
    @Test func refusesOwnDataFolder() throws { let t = try Rig(); #expect(throws: DBError.self) { try Scanner(db: t.db).list(t.base.path) } }
}
