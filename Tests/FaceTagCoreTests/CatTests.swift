import CoreGraphics
import CoreVideo
import Foundation
import Testing
@testable import FaceTagCore

@Suite struct CatTests {
    func vec(_ i: Int) -> [Float] { var v = [Float](repeating: 0, count: 512); v[i] = 1; return v }
    func blob(_ v: [Float]) -> Data { v.map { Float16($0) }.withUnsafeBytes { Data($0) } }
    func cat(_ t: Rig, _ f: String, _ x: Double, _ v: [Float]) throws -> Int64 { let i = try t.face(f, x, v: v); try t.db.run("UPDATE face SET model=? WHERE id=?", [.text(Embedder.catID), .int(i)]); return i }
    func found(_ x: Double, cat: Bool, crop: Bool = true) -> DetectedFace { var b: CVPixelBuffer?; CVPixelBufferCreate(nil, 8, 8, kCVPixelFormatType_32BGRA, nil, &b); return DetectedFace(box: CGRect(x: x, y: 0.5, width: 0.1, height: 0.2), quality: 0.9, crop: crop ? b : nil, thumb: Data([1]), cat: cat) }

    /// The same numbers on purpose: only the kind keeps them apart.
    @Test func catsAndPeopleNeverMix() throws {
        let t = try Rig(files: (0..<8).map { "p\($0).nef" }); var p: [Int64] = [], c: [Int64] = []
        for i in 0..<4 { p.append(try t.face("p\(i).nef", 0.1, v: vec(1))) }; for i in 4..<8 { c.append(try cat(t, "p\(i).nef", 0.6, vec(1))) }
        try Clusterer().run(t.db); var groups: [Set<Int64>] = []; for g in try t.lib.groups() { groups.append(Set(try t.lib.faces(group: g.id).map(\.id))) }; #expect(Set(groups) == [Set(p), Set(c)])
        try t.lib.name([p[0]], "Ana"); try Clusterer().run(t.db); #expect(try t.lib.suggestions().flatMap { $0.1.map(\.id) }.sorted() == Array(p[1...]))
        try t.lib.name([c[0]], "Luna"); try Clusterer().refreshSuggestions(t.db)
        let s = try t.lib.suggestions(); #expect(s.map(\.0.name) == ["Ana", "Luna"]); #expect(Set(s[1].1.map(\.id)) == Set(c[1...]))
        #expect(try Clusterer().candidates(t.db, face: c[1]).count == 1 && Clusterer().candidates(t.db, face: p[1]).count == 1)
    }
    /// Each kind has its own limit: 0.455 is enough for a cat and not for a person.
    @Test func ownLimits() throws {
        var near = vec(1); near[1] = 0.455; near[2] = (1 - 0.455 * 0.455 as Float).squareRoot()
        for (isCat, want) in [(true, 1), (false, 0)] {
            let t = try Rig(); let a = isCat ? try cat(t, "a.nef", 0.4, vec(1)) : try t.face("a.nef", v: vec(1)); _ = isCat ? try cat(t, "c.nef", 0.4, near) : try t.face("c.nef", v: near)
            try t.lib.name([a], "X"); try Clusterer().refreshSuggestions(t.db); #expect(try t.lib.suggestions().flatMap(\.1).count == want)
        }
    }
    /// Max, Milo and "Max or Milo" do not silence each other. One of the two alone is only suggested with enough examples of both.
    @Test func lookAlikesAreNoRivals() {
        let c = Clusterer.cats, e = Clusterer.either([(1, "Max"), (2, "Milo"), (3, "Max or Milo"), (4, "Luna"), (5, "Ann or Bo")]), few = [1: 3, 2: 12, 3: 60, 4: 60] as [Int64: Int], many = [1: 20, 2: 20, 3: 60, 4: 60] as [Int64: Int]; #expect(e == [3: [1, 2]])
        #expect(c.pick([(3, 0.6), (2, 0.58), (1, 0.4), (4, 0.1)], either: e, count: few)?.0 == 3); #expect(c.pick([(2, 0.7), (3, 0.5), (1, 0.4), (4, 0.1)], either: e, count: few)?.0 == 3)
        #expect(c.pick([(2, 0.7), (3, 0.68), (1, 0.4), (4, 0.1)], either: e, count: many)?.0 == 2); #expect(c.pick([(2, 0.7), (1, 0.66), (3, 0.6), (4, 0.1)], either: e, count: many)?.0 == 3)
        #expect(c.pick([(2, 0.6), (4, 0.55), (3, 0.5)], either: e, count: many) == nil); #expect(c.pick([(3, 0.4), (4, 0.1)], either: e, count: many) == nil); #expect(c.pick([(4, 0.6), (2, 0.55)], either: e, count: many) == nil); #expect(c.pick([(4, 0.7), (2, 0.55)], either: e, count: many)?.0 == 4)
        #expect(c.pick([(2, 0.6), (1, 0.3)], either: e, count: few)?.0 == 2)                        // the user said it is not "Max or Milo"
    }
    /// A cat seen from behind has a box and no face data. It can be named and written, teaches nothing and gets no suggestion.
    @Test func catWithoutFace() throws {
        let t = try Rig(files: ["a.nef", "b.nef"]), p = try t.photo("a.nef"); try Scanner(db: t.db).replaceFaces(photo: p, [found(0.4, cat: true, crop: false)], [Data()], look: Data())
        let k = try cat(t, "b.nef", 0.4, vec(1)); try t.lib.name([k], "Luna"); try Clusterer().run(t.db); let f = try t.lib.faces(photo: p)
        #expect(f.count == 1 && f[0].suggestion == nil); #expect(try Clusterer().candidates(t.db, face: f[0].id).isEmpty && t.lib.photos().filter(PhotoFilter.open.has).count == 1)
        try t.lib.name([f[0].id], "Luna"); #expect(try t.writer().plan().map(\.names) == [["Luna"], ["Luna"]]); #expect(try Clusterer.cats.exemplars(t.db).map(\.n) == [1])
    }
    @Test func rescanKeepsCatNames() throws {
        let t = try Rig(files: ["a.nef"]), p = try t.photo("a.nef"), s = Scanner(db: t.db); try s.replaceFaces(photo: p, [found(0.4, cat: true), found(0.7, cat: true, crop: false)], [blob(vec(1)), Data()], look: Data())
        let ids = try t.lib.faces(photo: p).map(\.id); try t.lib.name([ids[0]], "Luna"); try t.lib.name([ids[1]], "Max")
        try s.replaceFaces(photo: p, [found(0.41, cat: true), found(0.7, cat: true, crop: false)], [blob(vec(1)), Data()], look: Data()); #expect(try t.lib.faces(photo: p).map(\.name) == ["Luna", "Max"] && t.lib.faces(photo: p).map(\.id) == ids)
        // A person found at the same place is another face and does not take over the cat's name.
        try s.replaceFaces(photo: p, [found(0.4, cat: false)], [blob(vec(1))], look: Data()); let all = try t.lib.faces(photo: p); #expect(all.count == 3 && all.filter(\.confirmed).count == 2)
        #expect(try t.db.int("SELECT count(*) FROM face WHERE model=? AND person_id IS NOT NULL", [.text(Embedder.catID)]) == 2)
    }
    @Test func handDrawnCatKeepsItsKind() throws {
        let t = try Rig(), b = CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2); let f = try t.lib.addFace(photo: try t.photo("a.nef"), box: b, name: "Luna", embedding: blob(vec(1)), quality: 0.9, cat: true)
        #expect(try Clusterer.cats.exemplars(t.db).count == 1 && Clusterer().exemplars(t.db).isEmpty); try t.lib.resize(face: f, to: b); #expect(try Clusterer.cats.exemplars(t.db).isEmpty); try t.lib.undo(); #expect(try Clusterer.cats.exemplars(t.db).count == 1)
    }
    @Test func squareAroundTheFace() {
        let q = Detector.square([CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 100)], CGPoint(x: 150, y: 150)); #expect(q == CGRect(x: 10, y: -30, width: 280, height: 280))
        #expect(Detector.square([CGPoint(x: 100, y: 100), CGPoint(x: 110, y: 100)], CGPoint(x: 105, y: 200)).width == 364)        // seen from the side the eyes are close together
        let p = found(0.4, cat: false), c = found(0.42, cat: true), d = found(0.8, cat: true); #expect(Detector.everyone([p], [c, d]).map(\.cat) == [false, true])
    }
    @Test func catsGoUnderPets() throws {
        let t = try Rig(files: ["a.nef", "b.nef"]), k = try cat(t, "a.nef", 0.6, vec(1)), p = try t.face("a.nef", 0.1, v: vec(2)); try t.lib.name([k], "Luna"); try t.lib.name([p], "Ana"); try t.lib.tag(photos: [try t.photo("b.nef")], name: "Luna")
        #expect(try t.write().1.status == "completed"); let x = try XMPEditor.read(t.read("a.xmp")), s = String(decoding: try t.read("a.xmp"), as: UTF8.self)
        #expect(x.subject == ["Ana", "Luna"] && x.hierarchy == ["People|Ana", "Pets|Luna"] && x.person == ["Ana"] && x.regions.count == 2); #expect(s.components(separatedBy: ">Pet<").count == 2 && s.components(separatedBy: ">Face<").count == 2)
        #expect(try XMPEditor.read(t.read("b.xmp")).hierarchy == ["Pets|Luna"]); #expect(try t.writer().plan().allSatisfy { $0.status == .unchanged })
        let l = try XMPEditor.compare(nil, t.read("a.xmp")).lines; #expect(l.first { $0.label == "Pets" }?.value == "Luna" && l.first { $0.label == "People" }?.value == "Ana" && !l.contains { $0.label == "Keywords" })
        try t.lib.rename(person: try t.lib.person(named: "Luna"), to: "Lulu"); _ = try t.write(); #expect(try XMPEditor.read(t.read("a.xmp")).hierarchy == ["People|Ana", "Pets|Lulu"])
        try t.lib.ignore([k, p]); _ = try t.write(); let y = try XMPEditor.read(t.read("a.xmp")); #expect(y.subject.isEmpty && y.hierarchy.isEmpty && y.person.isEmpty && y.regions.isEmpty)
    }
    /// "Max or Milo" stands for two cats, so both may be in one photo, but not three. A single name stays at one.
    @Test func eitherNameTwiceInAPhoto() throws {
        #expect(["Max", "Max or Milo", "max OR milo", "A or B or C", "Victor", "Or Cohen", "Ana Or", "Gregor Orlov"].map(Library.limit) == [1, 2, 2, 3, 1, 1, 1, 1])
        let t = try Rig(files: ["a.nef", "b.nef"]), n = "Max or Milo", c = try [0.1, 0.4, 0.7].map { try cat(t, "a.nef", $0, vec(1)) }, k = try cat(t, "b.nef", 0.1, vec(1)), p = try t.photo("a.nef")
        #expect(throws: Library.Clash.self) { try t.lib.name(Array(c[0...1]), "Max") }; #expect(throws: Library.Clash.self) { try t.lib.name(c, n) }; #expect(try t.lib.faces(photo: p).allSatisfy { !$0.confirmed })
        try t.lib.name([c[0]], n); try Clusterer().refreshSuggestions(t.db); #expect(try Library.complete(t.lib.faces(photo: p)).isEmpty && t.lib.faces(photo: p)[1].suggestion != nil)
        try t.lib.name([c[1]], n); let who = try t.lib.person(named: n); #expect(try Library.complete(t.lib.faces(photo: p)) == [who]); #expect(throws: Library.Clash.self) { try t.lib.name([c[2]], n) }
        #expect(throws: Library.Clash.self) { try t.lib.addFace(photo: p, box: CGRect(x: 0.1, y: 0.1, width: 0.1, height: 0.1), name: n) }
        try t.lib.addFace(photo: try t.photo("b.nef"), box: CGRect(x: 0.5, y: 0.1, width: 0.1, height: 0.1), name: n); try t.lib.name([k], n)
        // Neither renaming nor joining may leave one cat in a photo twice.
        try t.lib.name([c[2]], "Max"); let solo = try t.lib.person(named: "Max"); #expect(throws: Library.Clash.self) { try t.lib.rename(person: who, to: "Milo") }; #expect(throws: Library.Clash.self) { try t.lib.rename(person: who, to: "Max") }; #expect(throws: Library.Clash.self) { try t.lib.rename(person: solo, to: n) }
        try t.lib.ignore([c[1]]); try t.lib.rename(person: solo, to: n); #expect(try t.lib.faces(photo: p).filter { $0.person == who }.count == 2)
        #expect(try t.write().1.status == "completed"); let x = try XMPEditor.read(t.read("a.xmp")); #expect(x.subject == [n] && x.hierarchy == ["Pets|" + n] && x.regions.map(\.name) == [n, n]); #expect(try t.writer().plan().allSatisfy { $0.status == .unchanged })
    }
    /// A collage: the user is asked, and can name everyone, or everyone but the faces in that photo. Asked once per photo and name.
    @Test func collageIsAQuestion() throws {
        func rig() throws -> (Rig, [Int64]) { let t = try Rig(), a = try [0.1, 0.4, 0.7].map { try t.face("a.nef", $0, v: vec(1)) }, b = try t.face("c.nef", 0.1, v: vec(1)); try t.lib.name([a[0]], "Ana"); return (t, a + [b]) }
        var (t, f) = try rig(); func named(_ t: Rig) throws -> Set<Int64> { Set(try t.lib.faces(person: t.lib.person(named: "Ana")).map(\.id)) }
        do { try t.lib.name([f[1], f[3]], "Ana"); Issue.record("not asked") } catch let c as Library.Clash { #expect(c.faces == 1 && c.total == 2 && c.photos.map(\.file) == ["a.nef"] && c.photos[0].path == t.photos + "/a.nef") }
        #expect(try named(t) == [f[0]]); t.lib.twice = .skip; try t.lib.name([f[1], f[3]], "Ana"); #expect(try named(t) == [f[0], f[3]])
        #expect(throws: Library.Clash.self) { try t.lib.name([f[1]], "Ana") }        // nothing would be left to name
        (t, f) = try rig(); t.lib.twice = .allow; try t.lib.name([f[1], f[3]], "Ana"); t.lib.twice = .ask; #expect(try named(t) == [f[0], f[1], f[3]]); #expect(try Library.complete(t.lib.faces(photo: t.photo("a.nef"))).isEmpty)
        try t.lib.name([f[2]], "Ana"); #expect(try named(t).count == 4); try t.lib.rename(person: t.lib.person(named: "Ana"), to: "Eva")
        try t.lib.addFace(photo: t.photo("a.nef"), box: CGRect(x: 0.1, y: 0.1, width: 0.1, height: 0.1), name: "Eva"); #expect(throws: Library.Clash.self) { try t.lib.addFace(photo: t.photo("c.nef"), box: CGRect(x: 0.5, y: 0.1, width: 0.1, height: 0.1), name: "Eva") }
        #expect(try t.write().1.status == "completed"); let x = try XMPEditor.read(t.read("a.xmp")); #expect(x.person == ["Eva"] && x.regions.count == 4)
        (t, f) = try rig(); try t.lib.name([f[1]], "Bo"); let ana = try t.lib.person(named: "Ana"), bo = try t.lib.person(named: "Bo"); #expect(throws: Library.Clash.self) { try t.lib.merge(person: bo, into: ana) }
        t.lib.twice = .allow; try t.lib.merge(person: bo, into: ana); #expect(try named(t) == [f[0], f[1]]); try t.lib.undo(); #expect(try named(t) == [f[0]])
    }
    /// Undo brings back exactly the file from before the pet's name, and removes a file FaceTag made.
    /// Written as a person before FaceTag knew that this is a cat: moves over, and keywords the user made stay.
    @Test func movesFromPeopleToPets() throws {
        let old = Data(rich.utf8), a = try XMPEditor.merge(old, managed: Managed(), tags: tags(["Luna"])); var n = tags(["Luna"]); n.pets = ["Luna"]
        let b = try XMPEditor.merge(a.data, managed: a.managed, tags: n), x = try XMPEditor.read(b.data!); #expect(x.subject == ["holiday", "Bob", "Luna"] && x.hierarchy == ["Pets|Luna"] && x.person.isEmpty && b.removed.isEmpty)
        #expect(b.managed.subject == ["Luna"] && b.managed.hierarchy == ["Pets|Luna"] && b.managed.person.isEmpty)
        let c = try XMPEditor.merge(b.data, managed: b.managed, tags: tags([])), z = try XMPEditor.read(c.data!); #expect(z.subject == ["holiday", "Bob"] && z.hierarchy.isEmpty)
    }
}
