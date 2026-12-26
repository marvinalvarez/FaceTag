import ImageIO
import UniformTypeIdentifiers
import CoreGraphics
import CoreVideo
import Foundation
import Testing
@testable import FaceTagCore

/// Regressions for the independent safety review of 23 Dec 2026.
private let ns = "xmlns:dc=\"http://purl.org/dc/elements/1.1/\" xmlns:mwg-rs=\"http://www.metadataworkinggroup.com/schemas/regions/\" xmlns:stDim=\"http://ns.adobe.com/xap/1.0/sType/Dimensions#\" xmlns:p=\"http://example.invalid/p/\""
private func packet(_ body: String) -> Data { Data("<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"><rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\"><rdf:Description rdf:about=\"\" \(ns)>\(body)</rdf:Description></rdf:RDF></x:xmpmeta>".utf8) }
private func str(_ d: Data?) -> String { String(decoding: d ?? Data(), as: UTF8.self) }
extension Rig {
    func put(_ f: String, _ d: Data) throws { try d.write(to: URL(fileURLWithPath: photos + "/" + f)) }
    func states() throws -> [String] { try db.run("SELECT state FROM xmp_txn ORDER BY id").map { $0[0].s } }
    var stages: [String] { get throws { try inventory().keys.filter { $0.contains(".facetag-") } } }
}

@Suite struct RecoveryTests {
    @Test(arguments: ["staged", "direct"]) func leavesOtherProgramsFilesAlone(_ at: String) throws {
        for (name, content) in [("empty", Data()), ("prefix", nil), ("other", Data("<x/>".utf8))] as [(String, Data?)] {
            let t = try Rig(); try t.lib.name([try t.face("a.nef")], "Ana"); let w = try t.writer(); w.noExclusiveRename = true; w.hook = { if $0 == at { throw SidecarWriter.Stopped() } }
            _ = w.write(try w.plan()[0], run: 1); let full = try Data(contentsOf: URL(fileURLWithPath: try t.db.run("SELECT copy FROM xmp_txn")[0][0].s)), c = content ?? full.prefix(100)
            try t.put("a.xmp", c); #expect(try t.writer().recover() == 1); #expect(try t.read("a.xmp") == c, "\(name)"); #expect(try t.stages.isEmpty); #expect(try t.states().isEmpty)
        }
    }
    @Test func removesItsOwnHalfWrittenFile() throws {
        for half in [false, true] {
            let t = try Rig(); try t.lib.name([try t.face("a.nef")], "Ana"); let w = try t.writer(); w.noExclusiveRename = true; w.hook = { if $0 == "opened" { throw SidecarWriter.Stopped() } }
            _ = w.write(try w.plan()[0], run: 1); #expect(try t.read("a.xmp").isEmpty)
            if half { let full = try Data(contentsOf: URL(fileURLWithPath: try t.db.run("SELECT copy FROM xmp_txn")[0][0].s)), h = try FileHandle(forWritingTo: URL(fileURLWithPath: t.photos + "/a.xmp")); try h.write(contentsOf: full.prefix(200)); try h.close() }
            #expect(try t.writer().recover() == 1); #expect(try !t.inventory().keys.contains("a.xmp")); #expect(try t.writer().plan()[0].status == .create)
        }
    }
    @Test func crashDuringExchange() throws {
        for outside in [false, true] {
            let t = try Rig(); try t.put("a.xmp", Data(rich.utf8)); try t.lib.name([try t.face("a.nef")], "Ana"); let w = try t.writer(), p = try w.plan()
            w.hook = { if outside, $0 == "checked" { try t.put("a.xmp", Data("edit".utf8)) }; if $0 == "swapped" { throw SidecarWriter.Stopped() } }
            _ = w.write(p[0], run: 1); #expect(try t.stages.count == 1); #expect(try t.writer().recover() == 1); #expect(try t.stages.isEmpty)
            if outside { #expect(try t.read("a.xmp") == Data("edit".utf8)) } else { #expect(try XMPEditor.read(t.read("a.xmp")).subject.contains("Ana")) }
            #expect(try t.states().isEmpty)
        }
    }
    /// Another program saves an empty or cut-off file at the last moment, and the Mac stops right after the exchange.
    @Test func emptyOutsideEditSurvivesACrash() throws {
        for part in [0, 120] {
            let t = try Rig(); try t.put("a.xmp", Data(rich.utf8)); try t.lib.name([try t.face("a.nef")], "Ana"); let w = try t.writer(), p = try w.plan(), edit = Data(rich.utf8.prefix(part))
            w.hook = { if $0 == "checked" { try t.put("a.xmp", edit) }; if $0 == "swapped" || $0 == "moved" { throw SidecarWriter.Stopped() } }
            _ = w.write(p[0], run: 1)
            #expect(try t.stages.count == 1, "\(part)"); #expect(try t.writer().recover() == 1, "\(part)"); #expect(try t.read("a.xmp") == edit, "\(part)"); #expect(try t.stages.isEmpty, "\(part)")
        }
    }
    @Test func ownCutOffStagingFileIsRemoved() throws {
        for existing in [false, true] { for part in [0, 90] {
            let t = try Rig(); if existing { try t.put("a.xmp", Data(rich.utf8)) }; try t.lib.name([try t.face("a.nef")], "Ana"); let before = try t.inventory(), w = try t.writer(); w.hook = { if $0 == "staged" { throw SidecarWriter.Stopped() } }
            _ = w.write(try w.plan()[0], run: 1); let s = try t.stages[0]; try t.put(s, Data(try t.read(s).prefix(part))); #expect(try t.writer().recover() == 1); #expect(try t.inventory() == before)
            // Left by an older version, nobody can tell whose it is: it is kept in Backups and never becomes the sidecar.
            let again = try t.writer(); again.hook = w.hook; _ = again.write(try again.plan()[0], run: 2); let s2 = try t.stages[0]
            try t.db.run("UPDATE xmp_txn SET exchanged=2"); try t.put(s2, Data("<x".utf8)); #expect(try t.writer().recover() == 1); #expect(try t.inventory() == before); #expect(try FileManager.default.contentsOfDirectory(atPath: t.base.path + "/state/Backups").contains { $0.hasPrefix("kept-") })
        } }
    }
    @Test func outsideEditInTheLastMomentWins() throws {
        let edit = Data("edit".utf8)
        for existing in [false, true] {
            let t = try Rig(); if existing { try t.put("a.xmp", Data(rich.utf8)) }; try t.lib.name([try t.face("a.nef")], "Ana"); let w = try t.writer(), p = try w.plan()
            w.hook = { if $0 == "checked" { try t.put("a.xmp", edit) } }
            #expect(w.write(p[0], run: 1).0 == .conflict); #expect(try t.read("a.xmp") == edit); #expect(try t.stages.isEmpty); #expect(try t.states().isEmpty)
        }
    }
    /// Nothing is kept about a write that is done: no journal, no copies.
    @Test func keepsNoHistory() throws {
        let t = try Rig(); try t.put("a.xmp", Data(rich.utf8)); try t.lib.name([try t.face("a.nef")], "Ana"); #expect(try t.write().1.updated == 1)
        #expect(try t.states().isEmpty && t.db.int("SELECT count(*) FROM unsaved WHERE added<>4") == 0 && t.db.int("SELECT count(*) FROM sidecar") == 0)
        #expect(try (try? FileManager.default.subpathsOfDirectory(atPath: t.base.path + "/state/Backups")) ?? [] == [])
    }
    @Test func onlyOneFaceTagAtATime() throws {
        let t = try Rig(); try t.lib.name([try t.face("a.nef")], "Ana"); let w = try t.writer(); w.hook = { if $0 == "staged" { throw SidecarWriter.Stopped() } }; _ = w.write(try w.plan()[0], run: 1)
        var other: Runs.Lock? = Runs.Lock(t.db, .write); #expect(other != nil); try Runs(db: t.db, model: t.base).recover(); #expect(try t.stages.count == 1)      // a live writer's file is not touched
        #expect(try t.write().1.status == "failed"); other = nil; try Runs(db: t.db, model: t.base).recover(); #expect(try t.stages.isEmpty)
    }
    @Test func reportNoticesOtherChanges() throws {
        let t = try Rig(); try t.lib.name([try t.face("a.nef")], "Ana"); let clean = try t.write().1; #expect(clean.nonXMPWrites == 0 && clean.audit.contains("no change"))
        try t.lib.name([try t.face("c.nef")], "Ben"); let plan = try t.writer().plan(); var n = 0
        let r = Runs(db: t.db, model: t.base).write(plan, root: try t.root) { _, _ in n += 1; if n == 1 { try? t.put("sub/b.nef", Data("x".utf8)) } }.1; #expect(r.nonXMPWrites == 1 && r.lines.contains { $0.file == "sub/b.nef" })
    }
}

@Suite struct ForeignMetadataTests {
    let box = NamedRegion(name: "Ana", x: 0.3, y: 0.4, w: 0.1, h: 0.15), eva = NamedRegion(name: "Eva", x: 0.3, y: 0.4, w: 0.1, h: 0.15)
    @Test func keepsForeignRegionData() throws {
        for list in ["<mwg-rs:RegionList p:k=\"LISTATTR\"><rdf:Bag/></mwg-rs:RegionList>", ""] {
            let old = packet("<mwg-rs:Regions rdf:parseType=\"Resource\"><mwg-rs:AppliedToDimensions stDim:w=\"6000\" stDim:h=\"4000\"/><p:note>KEEP</p:note>\(list)</mwg-rs:Regions>")
            let a = try XMPEditor.merge(old, managed: Managed(), tags: tags(["Ana"], [box])), b = try XMPEditor.merge(a.data, managed: a.managed, tags: tags([])), c = try XMPEditor.merge(a.data, managed: a.managed, tags: tags(["Eva"], [eva]))
            for d in [a.data, b.data, c.data] { #expect(str(d).contains("KEEP") && str(d).contains("stDim:w=\"6000\"") && str(d).contains("LISTATTR") == !list.isEmpty) }
            #expect(try XMPEditor.read(b.data!).regions.isEmpty && XMPEditor.read(c.data!).regions.map(\.name) == ["Eva"])
        }
    }
    @Test func keepsForeignListAttributesAndType() throws {
        let old = packet("<dc:subject p:q=\"QUAL\"><rdf:Seq/></dc:subject>"), a = try XMPEditor.merge(old, managed: Managed(), tags: tags(["Ana"]))
        for n in [["Eva"], []] { let b = try XMPEditor.merge(a.data, managed: a.managed, tags: tags(n)); #expect(str(b.data).contains("QUAL") && str(b.data).contains("rdf:Seq")); #expect(try XMPEditor.read(b.data!).subject == n) }
    }
    @Test func removesWhatItMadeItself() throws {
        let a = try XMPEditor.merge(nil, managed: Managed(), tags: tags(["Ana"], [box])), b = try XMPEditor.merge(a.data, managed: a.managed, tags: tags([]))
        for k in ["dc:subject", "hierarchicalSubject", "PersonInImage", "Regions"] { #expect(!str(b.data).contains(k), "\(k)") }; #expect(b.managed.isEmpty)
    }
    @Test func checkCatchesLostForeignData() throws {
        let a = packet("<mwg-rs:Regions rdf:parseType=\"Resource\"><p:note>KEEP</p:note></mwg-rs:Regions>"), b = packet("<mwg-rs:Regions rdf:parseType=\"Resource\"/>")
        #expect(throws: XMPConflict.self) { try XMPEditor.verify(a, b, managed: Managed(), now: Managed(), names: []) }; #expect(throws: XMPConflict.self) { try XMPEditor.verify(a, packet(""), managed: Managed(), now: Managed(), names: []) }
    }
    @Test func renamedInFaceTagLeavesWhatOthersAdded() throws {
        let t = try Rig(), f = try t.face("a.nef"); try t.lib.name([f], "Ana"); _ = try t.write()
        try t.put("a.xmp", packet("<dc:subject><rdf:Bag><rdf:li>Ana</rdf:li><rdf:li>beach</rdf:li></rdf:Bag></dc:subject>")); try t.lib.name([f], "Eva")
        #expect(try t.write().1.updated == 1); #expect(try XMPEditor.read(t.read("a.xmp")).subject == ["beach", "Eva"])
    }
    @Test func onlyWhatHasToChangeChanges() throws {
        let t = try Rig(), a = try t.photo("a.nef")
        try t.put("a.xmp", packet("<dc:subject><rdf:Bag><rdf:li>Ana</rdf:li><rdf:li>beach</rdf:li></rdf:Bag></dc:subject><lr:hierarchicalSubject xmlns:lr=\"http://ns.adobe.com/lightroom/1.0/\"><rdf:Bag/></lr:hierarchicalSubject>"))
        try t.lib.tag(photos: [a], name: "Ana"); try t.lib.remove(person: try t.lib.person(named: "Ana"), photo: a)
        #expect(try t.write().1.updated == 1); #expect(try XMPEditor.read(t.read("a.xmp")).subject == ["beach"]); #expect(str(try t.read("a.xmp")).contains("hierarchicalSubject"))          // their empty list stays
    }
    @Test func deletedSidecarIsWrittenAgain() throws {
        let t = try Rig(), f = try t.face("a.nef"); try t.lib.name([f], "Ana"); _ = try t.write(); try FileManager.default.removeItem(atPath: t.photos + "/a.xmp"); #expect(try t.writer().plan()[0].status == .create)
    }
}

@Suite struct PreviewTests {
    @Test func previewBelongsToItsFolder() throws {
        let t = try Rig(); try t.lib.name([try t.face("a.nef")], "Ana"); try t.db.run("UPDATE photo SET mark=NULL"); let plan = try t.writer().plan(), other = t.base.path + "/other"
        try FileManager.default.createDirectory(atPath: other, withIntermediateDirectories: true); try FileManager.default.copyItem(atPath: t.photos + "/a.nef", toPath: other + "/a.nef");      // even with an identical photo there
        _ = try Scanner(db: t.db).list(other); try t.db.run("UPDATE photo SET status='done',mark=NULL")          // and nothing else to tell them apart
        let r = Runs(db: t.db, model: t.base).write(plan, root: try t.lib.roots().first { $0.path == other }!).1; #expect(r.conflicts == 1 && r.created == 0); #expect(try FileManager.default.contentsOfDirectory(atPath: other) == ["a.nef"])
    }
    @Test func photosAreCheckedAgain() throws {
        for (k, change) in [("replaced", { try $0.put("a.nef", Data("a different photo".utf8)) }), ("removed", { try FileManager.default.removeItem(atPath: $0.photos + "/a.nef") }), ("joined", { try $0.put("a.JPG", Data("j".utf8)) })] as [(String, (Rig) throws -> Void)] {
            for late in [false, true] {
                let t = try Rig(); try t.lib.name([try t.face("a.nef")], "Ana"); let w = try t.writer()
                if late { let p = try w.plan(); try change(t); #expect(w.write(p[0], run: 1).0 == .conflict, "\(k)") } else { try change(t); #expect(try w.plan().map(\.status) == [.conflict], "\(k)") }
                #expect(try !t.inventory().keys.contains("a.xmp"))
            }
        }
    }
    @Test func exportNeverWritesThroughLinks() throws {
        let t = try Rig(), r = Runs(db: t.db, model: t.base), fm = FileManager.default, photo = try t.read("a.nef"), out = t.base.path + "/out"; try fm.createDirectory(atPath: out, withIntermediateDirectories: true)
        #expect(link(t.photos + "/a.nef", out + "/hard.txt") == 0); try fm.createSymbolicLink(atPath: out + "/soft.txt", withDestinationPath: t.photos + "/a.nef"); try fm.createSymbolicLink(atPath: out + "/dir", withDestinationPath: t.photos); try Data("p".utf8).write(to: URL(fileURLWithPath: out + "/x.nef"))
        for p in [out + "/hard.txt", out + "/soft.txt", out + "/dir/r.txt", out + "/x.nef", t.photos.uppercased() + "/r.txt"] { #expect(throws: DBError.self, "\(p)") { try r.export("REPORT", to: URL(fileURLWithPath: p)) } }
        #expect(try t.read("a.nef") == photo); #expect(try !t.inventory().keys.contains { $0.hasSuffix("r.txt") })
        for n in ["one", "two"] { try r.export(n, to: URL(fileURLWithPath: out + "/r.txt")) }; #expect(try String(contentsOfFile: out + "/r.txt", encoding: .utf8) == "two"); #expect(try fm.contentsOfDirectory(atPath: out).count == 5)
    }
}

@Suite struct NamingTests {
    @Test func undoAfterJoiningNeverGivesAnotherName() throws {
        let t = try Rig(), a = try t.face("a.nef"), b = try t.face("c.nef"), z = try t.face("sub/b.nef"); try t.lib.name([z], "Zoë"); try t.lib.name([a], "Ana"); let ana = try t.lib.person(named: "Ana")
        try t.lib.name([a], "Zoë"); try t.lib.rename(person: ana, to: "zoë"); try t.lib.name([b], "Ben"); #expect(try t.lib.person(named: "Ben") != ana)
        func now(_ f: Int64) throws -> String { try t.db.run("SELECT coalesce(n.name,'-') FROM face f LEFT JOIN person n ON n.id=f.person_id WHERE f.id=?", [.int(f)])[0][0].s }
        try t.lib.undo(); #expect(try now(b) == "-" && t.lib.people().map(\.name) == ["Zoë"]); try t.lib.undo(); #expect(try t.lib.people().map(\.name) == ["Ana", "Zoë"]); try t.lib.undo(); #expect(try now(a) == "Ana")
        try t.lib.undo(); try t.lib.undo(); #expect(try t.lib.undoTitle == nil && now(a) == "-" && now(z) == "-" && t.lib.people().isEmpty)
    }
    @Test func failedUndoStays() throws {
        let t = try Rig(), a = try t.face("a.nef"); try t.lib.name([a], "Zoë"); try t.lib.name([a], "Ana"); let ana = try t.lib.person(named: "Ana"); try t.lib.rename(person: ana, to: "Zoë")
        try t.db.run("INSERT INTO person(id,name) VALUES(99,'Ana')"); let title = t.lib.undoTitle; #expect(throws: DBError.self) { try t.lib.undo() }; #expect(t.lib.undoTitle == title)
        try t.db.run("DELETE FROM person WHERE id=99"); try t.lib.undo(); #expect(try t.lib.people().first { $0.id == ana }?.faces == 1)
    }
    @Test func numbersAreNeverReused() throws {
        let t = try Rig(), box = CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2), p = try t.photo("a.nef"); let f = try t.lib.addFace(photo: p, box: box, name: "Ana"), ana = try t.lib.person(named: "Ana")
        try t.lib.undo(); #expect(try t.lib.people().isEmpty); #expect(try t.lib.addFace(photo: p, box: box, name: "Ben") > f); #expect(try t.lib.person(named: "Ben") > ana)
    }
    @Test func joiningKeepsNo() throws {
        let t = try Rig(), a = try t.face("a.nef"), c = try t.face("c.nef"); try t.lib.name([a], "Ana"); let ana = try t.lib.person(named: "Ana"), zoe = try t.lib.person(named: "Zoë"); try t.lib.reject([c], person: ana)
        try t.lib.merge(person: ana, into: zoe); #expect(try t.db.run("SELECT person_id FROM face_rejection WHERE face_id=?", [.int(c)]).map { $0[0].i } == [zoe]); try t.lib.undo(); #expect(try t.db.run("SELECT person_id FROM face_rejection WHERE face_id=?", [.int(c)]).map { $0[0].i } == [ana])
    }
    @Test func nobodyIsInOnePhotoTwice() throws {
        let t = try Rig(), a = try t.face("a.nef", 0.1), b = try t.face("a.nef", 0.6), c = try t.face("c.nef"); #expect(throws: Library.Clash.self) { try t.lib.name([a, b], "Ana") }; #expect(try t.lib.people().isEmpty)
        try t.lib.name([a, c], "Ana"); #expect(throws: Library.Clash.self) { try t.lib.name([b], "Ana") }; #expect(throws: Library.Clash.self) { try t.lib.addFace(photo: try t.photo("a.nef"), box: CGRect(x: 0.8, y: 0.1, width: 0.1, height: 0.1), name: "ana") }
        try t.lib.name([b], "Ben"); #expect(throws: Library.Clash.self) { try t.lib.rename(person: try t.lib.person(named: "Ben"), to: "Ana") }; #expect(try t.lib.people().map(\.name) == ["Ana", "Ben"])
        let u = try Rig(), x = try u.face("a.nef", 0.1), y = try u.face("a.nef", 0.6); try u.db.run("UPDATE face SET cluster_id=id"); #expect(throws: Library.Clash.self) { try u.lib.merge(groups: [x, y]) }
    }
    @Test func selectionSurvivesRefresh() {
        var s = Selection([1, 2, 3]); s.click(2, shift: false, order: [1, 2, 3]); s.refresh([1, 2, 3, 4]); #expect(s.ids == [1, 3])       // the unticked face stays unticked, a new one is not ticked
        s = Selection(); s.click(9, shift: false, order: Array(1...9)); s.refresh([1, 2, 3]); s.click(2, shift: true, order: [1, 2, 3]); #expect(s.ids == [2])       // the first click's face is gone
        s = Selection(); s.click(1, shift: false, order: [1, 2, 3, 4]); s.click(3, shift: true, order: [4, 3, 2, 1]); #expect(s.ids == [1, 2, 3]); s.click(2, shift: true, order: [1, 2, 3]); #expect(s.ids == [1])
    }
}

@Suite struct ReplacedPhotoTests {
    func found(_ x: Double) -> DetectedFace { var b: CVPixelBuffer?; CVPixelBufferCreate(nil, 8, 8, kCVPixelFormatType_32BGRA, nil, &b); return DetectedFace(box: CGRect(x: x, y: 0.5, width: 0.1, height: 0.2), quality: 0.9, crop: b!, thumb: Data([1])) }
    func vec(_ i: Int) -> Data { var v = [Float16](repeating: 0, count: 512); v[i] = 1; return v.withUnsafeBytes { Data($0) } }
    let one = Data(repeating: 100, count: 1024), two = Data(repeating: 160, count: 1024)
    func rig() throws -> (Rig, Int64, Int64) { let t = try Rig(files: ["a.nef"]), p = try t.photo("a.nef"); try Scanner(db: t.db).replaceFaces(photo: p, [found(0.4)], [vec(1)], look: one); let f = try t.lib.faces(photo: p)[0].id; try t.lib.name([f], "Ana"); return (t, p, f) }
    /// The listing saw that the file changed, and it is read again.
    func changed(_ t: Rig, _ p: Int64, _ f: [DetectedFace], _ v: [Data], look: Data) throws { try t.db.run("UPDATE photo SET status='pending' WHERE id=?", [.int(p)]); try Scanner(db: t.db).replaceFaces(photo: p, f, v, look: look); try t.db.run("UPDATE photo SET status='done' WHERE id=?", [.int(p)]) }
    /// The same file read again by a better version: other face data and look, but nothing is held and nothing decided is lost.
    @Test func sameFileReadAgainKeepsEverything() throws {
        let (t, p, f) = try rig(), no = try t.face("a.nef", 0.1); try t.lib.ignore([no]); try t.db.run("UPDATE photo SET model=''"); #expect(try Scanner(db: t.db).list(t.photos).1.changed == 0)
        try Scanner(db: t.db).replaceFaces(photo: p, [found(0.1), found(0.4), found(0.7)], [vec(5), vec(2), vec(3)], look: two)
        #expect(try t.lib.photo(p)?.held == false); #expect(try t.lib.faces(photo: p).map(\.id).prefix(2) == [no, f] && t.lib.faces(photo: p).count == 3 && t.lib.ignored().map(\.id) == [no]); #expect(try t.writer().plan().map(\.status) == [.create])
        let u = try Rig(files: ["a.nef"]), q = try u.photo("a.nef"), g = try u.face("a.nef"); try u.lib.ignore([g]); try Scanner(db: u.db).replaceFaces(photo: q, [found(0.4)], [vec(2)], look: two); #expect(try u.lib.ignored().map(\.id) == [g])
    }
    @Test func samePhotoKeepsNames() throws {
        let (t, p, f) = try rig(); try changed(t, p, [found(0.41), found(0.7)], [vec(1), vec(2)], look: Data(repeating: 101, count: 1024))
        #expect(try t.lib.photo(p)?.held == false); #expect(try t.lib.faces(photo: p).map(\.name) == ["Ana", nil] && t.lib.faces(photo: p)[0].id == f); #expect(try t.writer().plan().map(\.status) == [.create])
    }
    @Test func otherPhotoHoldsNames() throws {
        for (look, v) in [(two, 1), (one, 2)] {        // looks different, or looks alike but has another face in that place
            let (t, p, f) = try rig(); try t.lib.tag(photos: [p], name: "Ben"); try changed(t, p, [found(0.4)], [vec(v)], look: look); let all = try t.lib.faces(photo: p)
            #expect(try t.lib.photo(p)?.held == true && all.count == 2); let plan = try t.writer().plan(); #expect(plan.map(\.status) == [.conflict]); #expect(try t.lib.photos().filter(PhotoFilter.held.has).count == 1)
            try changed(t, p, [found(0.4)], [vec(v)], look: look); #expect(try t.lib.photo(p)?.held == true)        // scanning again does not release them
            try t.lib.clearNames(photo: p); #expect(try t.lib.faces(photo: p).map(\.confirmed) == [false] && t.lib.photoTags(p).isEmpty && t.writer().plan().isEmpty)
            try t.lib.undo(); #expect(try t.lib.photo(p)?.held == true && t.lib.faces(photo: p).count == 2 && t.lib.photoTags(p).count == 1)
            try t.lib.keepNames(photo: p); #expect(try t.lib.faces(photo: p).map(\.id) == [f] && t.writer().plan().map(\.names) == [["Ana", "Ben"]] && t.writer().plan().map(\.status) == [.create])
        }
    }
    /// The file changed, but nobody has looked at the new photo yet, or it could not be read.
    @Test func unreadPhotoGetsNoNames() throws {
        for state in ["pending", "error"] { for late in [false, true] {
            let (t, p, _) = try rig(), w = try t.writer(), plan = try w.plan(); #expect(plan.map(\.status) == [.create]); try t.put("a.nef", Data("a different photo".utf8)); #expect(try Scanner(db: t.db).list(t.photos).1.changed == 1); try t.db.run("UPDATE photo SET status=?", [.text(state)])
            if late { #expect(w.write(plan[0], run: 1).0 == .conflict) } else { let n = try w.plan(); #expect(n.map(\.status) == [.conflict] && n[0].note.contains(state == "error" ? "could not read" : "not been read")) }; #expect(try !t.inventory().keys.contains("a.xmp"))
            // Read at last: held until the user has decided.
            try changed(t, p, [found(0.4)], [vec(2)], look: two); try t.db.run("UPDATE photo SET status='done'"); #expect(try w.plan()[0].note.contains("Replaced")); #expect(w.write(plan[0], run: 1).0 == .conflict)
        } }
    }
    /// Only the database says that something is wrong with the photo: the file itself fits.
    @Test func writeAsksTheDatabaseAgain() throws { for change in ["status='pending'", "status='error'", "held=1"] { let (t, _, _) = try rig(), w = try t.writer(), plan = try w.plan(); try t.db.run("UPDATE photo SET \(change)"); #expect(w.write(plan[0], run: 1).0 == .conflict, "\(change)"); #expect(try !t.inventory().keys.contains("a.xmp")) } }
    /// A burst that was renumbered: same size, same second, other photo.
    @Test func sameSizeAndTimeIsNoticed() throws {
        let t = try Rig(files: ["a.nef", "b.nef"]), fm = FileManager.default, day = Date(timeIntervalSince1970: 1_700_000_000), (a, b) = (t.photos + "/a.nef", t.photos + "/b.nef")
        for f in [a, b] { try fm.setAttributes([.modificationDate: day], ofItemAtPath: f) }; _ = try Scanner(db: t.db).list(t.photos); try t.db.run("UPDATE photo SET status='done'"); #expect(try Scanner(db: t.db).list(t.photos).1.changed == 0)
        try t.lib.name([try t.face("a.nef")], "Ana"); let w = try t.writer(), plan = try w.plan(); #expect(plan.map(\.status) == [.create])
        try fm.moveItem(atPath: a, toPath: a + "x"); try fm.moveItem(atPath: b, toPath: a); try fm.moveItem(atPath: a + "x", toPath: b)
        #expect(w.write(plan[0], run: 1).0 == .conflict); #expect(try w.plan().map(\.status) == [.conflict]); #expect(try Scanner(db: t.db).list(t.photos).1.changed == 2); #expect(try w.plan().map(\.status) == [.conflict])
        // Databases from before this check start without file numbers and are not read again because of that.
        try t.db.run("UPDATE photo SET status='done',mark=NULL"); #expect(try Scanner(db: t.db).list(t.photos).1.changed == 0); #expect(try t.db.int("SELECT count(*) FROM photo WHERE mark IS NULL") == 0)
    }
    /// The old sidecar stays beside a replaced photo until the user decides, and FaceTag says so.
    @Test func oldSidecarBesideAReplacedPhoto() throws {
        for keep in [false, true] {
            let (t, p, _) = try rig(), w = try t.writer(); _ = try t.write(); let was = try t.read("a.xmp"); #expect(try w.outdated().isEmpty)
            try changed(t, p, [found(0.4)], [vec(2)], look: two); #expect(try w.outdated() == ["a.xmp"] && w.outdated(photo: p) == ["a.xmp"] && w.outdated(photo: p + 1).isEmpty)
            let r = try t.write().1; #expect(r.conflicts == 1 && r.lines[0].note.contains("do not import")); #expect(try t.read("a.xmp") == was)
            let scan = Runs(db: t.db, model: t.base).scan(t.photos, readers: 1).1; #expect(scan.next.contains { $0.contains("Do not import") } && scan.lines.contains { $0.file == "a.xmp" && $0.status == "old names" })
            if keep { try t.lib.keepNames(photo: p) } else { try t.lib.clearNames(photo: p) }; #expect(try w.outdated().isEmpty); _ = try t.write()
            #expect(try XMPEditor.read(t.read("a.xmp")).subject == (keep ? ["Ana"] : [])); #expect(try w.plan().allSatisfy { $0.status == .unchanged })
        }
    }
    @Test func tagOnlyPhotoIsHeldToo() throws { let t = try Rig(files: ["a.nef"]), p = try t.photo("a.nef"), s = Scanner(db: t.db); try s.replaceFaces(photo: p, [], [], look: one); try t.lib.tag(photos: [p], name: "Ana"); try changed(t, p, [], [], look: two); #expect(try t.writer().plan().map(\.status) == [.conflict]) }
    @Test func boxesUseTheirOwnFace() throws {
        let d = CGRect(x: 0.3, y: 0.3, width: 0.3, height: 0.3); #expect(Detector.pick([CGRect(x: 0.62, y: 0.3, width: 0.3, height: 0.3)], drawn: d) == nil); #expect(Detector.pick([CGRect(x: 0.62, y: 0.3, width: 0.3, height: 0.3), CGRect(x: 0.35, y: 0.33, width: 0.2, height: 0.2)], drawn: d) == 1)
        let (t, p, f) = try rig(); try t.lib.resize(face: f, to: CGRect(x: 0.7, y: 0.1, width: 0.1, height: 0.1)); #expect(try t.db.int("SELECT length(embedding) FROM face WHERE id=?", [.int(f)]) == 0); #expect(try Clusterer().exemplars(t.db).isEmpty)
        try t.lib.undo(); #expect(try t.db.run("SELECT embedding FROM face WHERE photo_id=?", [.int(p)])[0][0].b == vec(1))
    }
}

@Suite struct RemoveFolderTests {
    private func unit(_ i: Int) -> [Float] { var v = [Float](repeating: 0, count: 512); v[i] = 1; return v }
    @Test func keepsWhatWasLearnedAndTouchesNoFile() throws {
        let t = try Rig(files: ["a.nef", "sub/b.nef", "c.nef", "d.nef", "e.nef"])
        let a = try t.face("a.nef", v: unit(0)), other = try t.face("a.nef", 0.1, v: unit(1)); _ = try t.face("sub/b.nef", v: unit(2)); let no = try t.face("d.nef", v: unit(3))
        try t.lib.name([a], "Ana"); try t.lib.ignore([no]); try t.lib.tag(photos: [try t.photo("e.nef")], name: "Ben"); let (id, w) = try t.write(); #expect(w.created == 2)
        let files = try t.inventory(), old = try t.root; try t.lib.remove(root: old)
        #expect(try t.inventory() == files); #expect(try t.lib.roots().isEmpty && t.lib.roots(all: true).count == 1); #expect(t.lib.undoTitle == nil)
        #expect(try t.lib.photos().isEmpty && t.lib.ignored().isEmpty && t.lib.groups().isEmpty)
        #expect(try t.db.run("SELECT rel_path FROM photo ORDER BY rel_path").map { $0[0].s } == ["a.nef", "d.nef", "e.nef"]); #expect(try t.db.int("SELECT count(*) FROM face WHERE id=?", [.int(other)]) == 0)
        #expect(try Clusterer().exemplars(t.db).count == 1); #expect(try t.lib.people().map(\.photos) == [0, 0]); #expect(try t.lib.faces(person: try t.lib.person(named: "Ana")).isEmpty && t.lib.people()[0].cover == a); #expect(try t.lib.unfinished().isEmpty)
        #expect(throws: DBError.self) { try Runs(db: t.db, model: t.base).checkOutside(URL(fileURLWithPath: t.photos + "/r.txt")) }
        // Added again: same folder, nothing decided is lost and names are not held back.
        #expect(try Scanner(db: t.db).list(t.photos).0 == old.id); #expect(try t.root.photos == 5); #expect(try t.lib.ignored().count == 1); #expect(try t.lib.people().map(\.photos) == [1, 1]); #expect(try t.lib.unfinished().map(\.photos) == [5])
        #expect(try t.db.int("SELECT count(*) FROM photo WHERE missing=0 AND (status<>'done' OR model<>?)", [.text(Scanner.version)]) == 5)
        let same = ReplacedPhotoTests().found(0.4), v = unit(0).map { Float16($0) }.withUnsafeBytes { Data($0) }
        try Scanner(db: t.db).replaceFaces(photo: try t.photo("a.nef"), [same], [v], look: Data(repeating: 9, count: 256))
        #expect(try t.db.int("SELECT count(*) FROM photo WHERE held=1") == 0); #expect(try t.lib.faces(photo: try t.photo("a.nef")).map(\.name) == ["Ana"])
        #expect(try t.writer().plan().allSatisfy { $0.status == .unchanged })
    }
    @Test func peopleShowOnlyListedFolders() throws {
        let t = try Rig(), other = t.base.path + "/other"; try FileManager.default.createDirectory(atPath: other, withIntermediateDirectories: true); try Data("n".utf8).write(to: URL(fileURLWithPath: other + "/n.nef"))
        let old = try t.face("a.nef"); _ = try Scanner(db: t.db).list(other); let new = try t.face("n.nef"); try t.db.run("UPDATE face SET quality=0.1 WHERE id=?", [.int(new)]); try t.lib.name([old, new], "Ana")
        let ana = try t.lib.person(named: "Ana"); #expect(try t.lib.people()[0].cover == old && t.lib.faces(person: ana).count == 2)
        try t.lib.remove(root: try t.lib.roots().first { $0.path == t.photos }!); let p = try t.lib.people()[0]; #expect(p.cover == new && p.photos == 1); #expect(try t.lib.faces(person: ana).map(\.id) == [new])
    }
    @Test func parentCanBeAddedAfterwards() throws {
        let t = try Rig(files: ["in/a.nef", "b.nef"]); try t.lib.remove(root: try t.root)
        #expect(try Scanner(db: t.db).list(t.photos + "/in").1.seen == 1); #expect(try t.lib.roots().count == 1); #expect(throws: DBError.self) { try Scanner(db: t.db).list(t.photos) }
    }
    @Test func keepsEveryDecision() throws {
        let t = try Rig(files: ["a.nef", "b.nef", "c.nef", "d.nef", "e.nef"]), names = ["a", "b", "c", "d", "e"].map { $0 + ".nef" }
        let f = try names.enumerated().map { try t.face($0.element, v: unit($0.offset)) }; try t.db.run("UPDATE face SET cluster_id=1"); try t.lib.name([f[0]], "Ana"); let ana = try t.lib.person(named: "Ana")
        try t.lib.split([f[1]]); try t.db.run("UPDATE face SET locked=0 WHERE id IN (\(f[3]),\(f[4]))"); try t.lib.reject([f[3]], person: ana); try t.db.run("UPDATE face SET suggested_id=? WHERE confirmed=0", [.int(ana)])
        let other = t.base.path + "/other"; try FileManager.default.createDirectory(atPath: other, withIntermediateDirectories: true); try Data("n".utf8).write(to: URL(fileURLWithPath: other + "/n.nef")); _ = try Scanner(db: t.db).list(other); try t.db.run("UPDATE photo SET status='done'"); let new = try t.face("n.nef", v: unit(1))
        let number = try t.db.int("SELECT cluster_id FROM face WHERE id=?", [.int(f[1])])
        try t.lib.remove(root: try t.lib.roots().first { $0.path == t.photos }!)
        #expect(try t.db.run("SELECT id FROM face ORDER BY id").map { $0[0].i } == [f[0], f[1], f[2], f[3], new])            // only the undecided one is gone
        // Hidden while the folder is removed: not listed, not suggested, and never grouped or named with what is shown.
        try Clusterer().run(t.db); try Clusterer().refreshSuggestions(t.db); let g = try t.lib.groups(); #expect(g.map(\.cover) == [new] && g[0].faces == 1); #expect(g[0].id != number)
        #expect(try t.lib.faces(group: number).isEmpty); #expect(try t.lib.suggestions().isEmpty)
        try t.lib.name(try t.lib.faces(group: g[0].id).map(\.id), "Zoë"); #expect(try t.db.int("SELECT count(*) FROM face WHERE confirmed=1") == 2)
        // Back again, with the photos read again: same faces, still split, still "not Ana".
        _ = try Scanner(db: t.db).list(t.photos); let s = Scanner(db: t.db)
        for (i, n) in names.enumerated() { try s.replaceFaces(photo: try t.photo(n), [ReplacedPhotoTests().found(0.4)], [ReplacedPhotoTests().vec(i)], look: Data(repeating: 9, count: 1024)) }
        try Clusterer().run(t.db); #expect(try t.db.int("SELECT count(*) FROM face f JOIN photo p ON p.id=f.photo_id WHERE p.root_id=1") == 5)
        #expect(try t.db.run("SELECT face_id,person_id FROM face_rejection").map { [$0[0].i, $0[1].i] } == [[f[3], ana]]); #expect(try t.db.int("SELECT cluster_id FROM face WHERE id=?", [.int(f[1])]) == number); #expect(try t.db.int("SELECT locked FROM face WHERE id=?", [.int(f[2])]) == 1)
    }
    @Test func restoredFaceIsShown() throws {
        let t = try Rig(), f = try t.face("a.nef"); try t.db.run("UPDATE face SET cluster_id=1"); try t.lib.ignore([f]); try t.lib.remove(root: try t.root); _ = try Scanner(db: t.db).list(t.photos)
        try t.lib.ignore([f], false); #expect(try t.lib.groups().map(\.cover) == [f])
    }
    @Test func startBlankIsAllOrNothing() throws {
        let t = try Rig(), other = t.base.path + "/z", away = t.base.path + "/away"; try FileManager.default.createDirectory(atPath: other, withIntermediateDirectories: true); try Data("n".utf8).write(to: URL(fileURLWithPath: other + "/n.nef"))
        _ = try Scanner(db: t.db).list(other); try t.db.run("UPDATE photo SET status='done'"); let a = try t.face("a.nef"); try t.lib.name([a, try t.face("n.nef")], "Ana"); let loose = try t.face("c.nef"), all = try t.lib.roots(), r = try #require(all.first { $0.path == other })
        let w = SidecarWriter(db: t.db, root: r); w.hook = { if $0 == "staged" { throw SidecarWriter.Stopped() } }; _ = w.write(try w.plan()[0], run: 1); try FileManager.default.moveItem(atPath: other, toPath: away)
        let title = t.lib.undoTitle; #expect(try t.lib.interrupted(all) == 1)
        for finish in [false, true] { #expect(throws: DBError.self) { try t.lib.remove(all, finish: finish) }; #expect(try t.lib.roots().count == 2 && t.lib.face(loose) != nil && t.lib.undoTitle == title && title != nil) }
        try FileManager.default.moveItem(atPath: away, toPath: other); try t.lib.remove(all, finish: true); #expect(try t.lib.roots().isEmpty)
    }
    @Test func waitsForAnInterruptedWrite() throws {
        let t = try Rig(); try t.lib.name([try t.face("a.nef")], "Ana"); let w = try t.writer(); w.hook = { if $0 == "staged" { throw SidecarWriter.Stopped() } }; _ = w.write(try w.plan()[0], run: 1)
        #expect(try t.states() == ["writing"]); let r = try t.root, away = t.base.path + "/away"
        try FileManager.default.moveItem(atPath: t.photos, toPath: away); #expect(throws: DBError.self) { try t.lib.remove(root: r, finish: true) }; #expect(try t.lib.roots().count == 1)
        try FileManager.default.moveItem(atPath: away, toPath: t.photos); let files = try t.inventory(); #expect(throws: DBError.self) { try t.lib.remove(root: r) }; #expect(try t.inventory() == files && t.lib.roots().count == 1)      // never changes a file without saying so
        try t.lib.remove(root: r, finish: true); #expect(try t.stages.isEmpty); #expect(try t.states() != ["writing"])
    }
    /// Names can be written while a scan runs, but two writes never run at once, and a folder is only removed when nothing works on it.
    @Test func writesDuringAScan() throws {
        let t = try Rig(); try t.lib.name([try t.face("a.nef")], "Ana"); let scan = Runs.Lock(t.db); #expect(scan != nil); let (_, r) = try t.write(); #expect(r.status == "completed" && r.created == 1)
        try t.lib.tag(photos: [try t.photo("sub/b.nef")], name: "Ben")
        var write = Runs.Lock(t.db, .write); #expect(write != nil); #expect(try t.write().1.status == "failed"); write = nil; #expect(try t.write().1.created == 1); withExtendedLifetime(scan) {}
    }
    @Test func notRemovedDuringAWrite() throws { let t = try Rig(), l = Runs.Lock(t.db, .write); #expect(l != nil); #expect(throws: DBError.self) { try t.lib.remove(root: try t.root) }; #expect(try Runs(db: t.db, model: t.base).recover() == 0); withExtendedLifetime(l) {} }
    @Test func notWhileWorking() throws { let t = try Rig(), l = Runs.Lock(t.db); #expect(l != nil); #expect(throws: DBError.self) { try t.lib.remove(root: try t.root) }; withExtendedLifetime(l) {} }
}

/// Faces are grouped and shown while a scan is still running.
@Suite struct LiveTests {
    private func near(_ i: Int, _ n: Int) -> [Float] { var v = [Float](repeating: 0, count: 512); v[i] = 0.9; v[100 + n] = Float(0.19).squareRoot(); return v }
    private func rig() throws -> (Rig, [Int64]) { let n = (0..<8).map { "p\($0).nef" }, t = try Rig(files: n); return (t, try n.enumerated().map { try t.face($0.element, v: near($0.offset < 4 ? 0 : 1, $0.offset)) }) }
    @Test func groupsKeepTheirNumbers() throws {
        let (t, f) = try rig(); try t.db.run("UPDATE face SET ignored=1 WHERE id NOT IN (\(f[5]),\(f[6]))"); try Clusterer().run(t.db); let one = try t.lib.groups(); #expect(one.map(\.faces) == [2])
        // Earlier photos and a larger group arrive later: the first group is still the same people under the same number.
        try t.db.run("UPDATE face SET ignored=0"); try Clusterer().run(t.db); #expect(try t.lib.groups().map(\.faces) == [4, 4]); #expect(try t.lib.faces(group: one[0].id).map(\.id).sorted() == Array(f[4...7]))
        let ids = try t.lib.groups().map(\.id); try Clusterer().run(t.db); #expect(try t.lib.groups().map(\.id) == ids); #expect(Set(ids).count == 2)
    }
    @Test func decisionsMadeMeanwhileWin() throws {
        let (t, f) = try rig(), ana = try t.lib.person(named: "Ana"); try Clusterer().run(t.db); var c = Clusterer(); var split: Int64 = 0
        try t.lib.name([f[0]], "Ana"); let was = try t.db.int("SELECT cluster_id FROM face WHERE id=?", [.int(f[7])])
        c.beforeSaving = { try t.lib.name([f[4]], "Ben"); try t.lib.ignore([f[5]]); try t.lib.reject([f[1]], person: ana); try t.lib.split([f[6]]); split = try t.db.int("SELECT cluster_id FROM face WHERE id=?", [.int(f[6])]) }
        try c.run(t.db); func col(_ n: String, _ i: Int) throws -> SQLValue { try t.db.run("SELECT \(n) FROM face WHERE id=?", [.int(f[i])])[0][0] }
        #expect(try col("confirmed", 4).i == 1 && col("suggested_id", 4).isNull && col("ignored", 5).i == 1); #expect(try col("suggested_id", 1).isNull && col("suggested_id", 2).i == ana)
        #expect(split != was); #expect(try col("cluster_id", 6).i == split && col("cluster_id", 7).i == was)
    }
    @Test func facesThatAreGoneAreNotNamed() throws {
        let (t, f) = try rig(); try t.db.run("DELETE FROM face WHERE id=?", [.int(f[0])]); #expect(throws: DBError.self) { try t.lib.name([f[0], f[1]], "Ana") }; #expect(try t.lib.people().isEmpty && t.lib.face(f[1])?.confirmed == false && t.lib.undoTitle == nil)
    }
}

@Suite struct PhotoFilterTests {
    @Test func filtersSayWhatTheyMean() throws {
        let t = try Rig(files: ["a.nef", "b.nef", "c.nef", "d.nef", "e.nef", "f.nef"]); func got(_ f: PhotoFilter) throws -> [String] { try t.lib.photos().filter(f.has).map { String($0.file.prefix(1)) } }
        try t.lib.name([try t.face("a.nef")], "Zoë"); _ = try t.face("a.nef", 0.1); try t.lib.ignore([try t.face("b.nef")]); try t.lib.tag(photos: [try t.photo("a.nef"), try t.photo("c.nef")], name: "Ben"); try t.db.run("UPDATE photo SET status='pending' WHERE rel_path='d.nef'"); try t.db.run("UPDATE photo SET status='error' WHERE rel_path='e.nef'")
        #expect(try got(.all).count == 6 && got(.open) == ["a"] && got(.named) == ["a", "c"] && got(.held).isEmpty); #expect(try got(.none) == ["c", "f"]); #expect(try got(.unread) == ["d", "e"])      // unread photos are not "no faces"
        let a = try t.lib.photos()[0]; #expect(a.names == ["Ben", "Zoë"] && a.faces == 2 && a.open == 1)
    }
}

@Suite struct ContentsTests {
    @Test func previewIsExactlyWhatIsWritten() throws {
        let t = try Rig(); try t.put("c.xmp", Data(rich.utf8)); try t.lib.name([try t.face("a.nef"), try t.face("c.nef")], "Ana")
        let before = try t.inventory(), plan = try t.writer().plan(), shown = try plan.map { try t.writer().contents($0) }; #expect(try t.inventory() == before)
        #expect(shown[0].old == nil && shown[1].old == Data(rich.utf8)); _ = try t.write()
        for (i, s) in zip(plan, shown) { #expect(try t.read(i.sidecar) == s.new) }
        try t.put("a.xmp", Data("edit".utf8)); #expect(throws: XMPConflict.self) { try t.writer().contents(plan[0]) }
    }
}

@Suite struct LookAgainTests {
    let h = ReplacedPhotoTests()
    /// Phone photos hold a 512-pixel thumbnail. Faces must be looked for in the photo itself.
    @Test func smallThumbnailIsNotUsed() throws {
        let c = CGContext(data: nil, width: 3000, height: 2000, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.setFillColor(gray: 0.6, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: 1500, height: 2000))
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("t-\(UUID()).jpg"), d = CGImageDestinationCreateWithURL(u as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!; defer { try? FileManager.default.removeItem(at: u) }
        CGImageDestinationAddImage(d, c.makeImage()!, [kCGImageDestinationEmbedThumbnail: true] as CFDictionary); #expect(CGImageDestinationFinalize(d))
        let src = try #require(CGImageSourceCreateWithURL(u as CFURL, nil)), small = try #require(CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageIfAbsent: true, kCGImageSourceThumbnailMaxPixelSize: 2048] as CFDictionary)); try #require(small.width < 1000)          // the file does hold a thumbnail
        #expect(try Detector.preview(u).width == 2048); #expect(try Detector.preview(u, maxPixel: 1600).width == 1600)
    }
    @Test func placesPartsInTheWholePhoto() throws {
        let r = CGRect(x: 100, y: 50, width: 200, height: 100)         // from the top left, in a photo of 400 x 200
        let b = try #require(Detector.place(CGRect(x: 0.25, y: 0.5, width: 0.5, height: 0.25), part: r, width: 400, height: 200))
        #expect(abs(b.minX - 0.375) < 1e-9 && abs(b.minY - 0.5) < 1e-9 && abs(b.width - 0.25) < 1e-9 && abs(b.height - 0.125) < 1e-9)
        for cut in [CGRect(x: 0, y: 0.4, width: 0.2, height: 0.2), CGRect(x: 0.8, y: 0.4, width: 0.2, height: 0.2), CGRect(x: 0.4, y: 0, width: 0.2, height: 0.2), CGRect(x: 0.4, y: 0.8, width: 0.2, height: 0.2)] { #expect(Detector.place(cut, part: r, width: 400, height: 200) == nil) }
        #expect(Detector.place(CGRect(x: 0, y: 0.8, width: 0.2, height: 0.2), part: CGRect(x: 0, y: 0, width: 200, height: 100), width: 400, height: 200) != nil)      // the photo's own edge
    }
    /// The same file read from a better picture: names, ignored and hand-drawn faces stay, and nothing is held.
    @Test func keepsEverythingDecided() throws {
        let (t, p, f) = try h.rig(), s = Scanner(db: t.db); try s.replaceFaces(photo: p, [h.found(0.4), h.found(0.1)], [h.vec(1), h.vec(2)], look: h.one)
        let ig = try t.lib.faces(photo: p).first { $0.name == nil }!.id; try t.lib.ignore([ig]); let hand = try t.lib.addFace(photo: p, box: CGRect(x: 0.6, y: 0.5, width: 0.1, height: 0.2), name: "Ben")
        try s.replaceFaces(photo: p, [h.found(0.4), h.found(0.1), h.found(0.6), h.found(0.8)], [h.vec(5), h.vec(6), h.vec(7), h.vec(8)], look: h.one)
        let all = try t.lib.faces(photo: p); #expect(all.count == 4 && Set(all.map(\.id)).isSuperset(of: [f, ig, hand])); #expect(all.map(\.name) == [nil, "Ana", "Ben", nil]); #expect(all.map(\.ignored) == [true, false, false, false])
        #expect(try t.lib.photo(p)?.held == false && t.writer().plan().map(\.names) == [["Ana", "Ben"]])
    }
    @Test func marksOnlyPhotosAlreadyRead() throws {
        let t = try Rig(); try t.db.run("UPDATE photo SET model=?", [.text(Scanner.version)]); try t.db.run("UPDATE photo SET status='pending' WHERE rel_path='c.nef'"); let a = try t.photo("a.nef"), c = try t.photo("c.nef")
        #expect(try t.lib.lookAgain(photos: [a, c]) == [t.photos]); #expect(try t.db.run("SELECT rel_path FROM photo WHERE model='more'").map { $0[0].s } == ["a.nef"]); #expect(try t.lib.unfinished()[0].photos == 2)
        try t.lib.lookAgain(root: 1); #expect(try t.db.int("SELECT count(*) FROM photo WHERE model='more'") == 2)
    }
    /// One photo that changed since the scan is left to a normal scan, which holds back its names.
    @Test func changedPhotoIsRefused() throws {
        let (t, p, _) = try h.rig(); try t.put("a.nef", Data("a different photo".utf8)); #expect(throws: DBError.self) { try Runs(db: t.db, model: t.base).again(photo: p) }; #expect(try t.db.int("SELECT count(*) FROM photo WHERE model='more'") == 0)
    }
    /// From a version that kept a record of its writes: written names are not waiting, and names taken off since are still to be removed.
    @Test func upgradeCarriesOverWhatIsNotWritten() throws {
        let t = try Rig(), a = try t.photo("a.nef"); try t.lib.tag(photos: [a], name: "Ana"); try t.lib.tag(photos: [a], name: "Ben")          // as if before the upgrade
        for n in try t.db.run("SELECT name FROM sqlite_master WHERE type='trigger' AND name LIKE 'unsaved_%'") { try t.db.run("DROP TRIGGER \(n[0].s)") }
        try t.db.run("DROP TABLE unsaved"); try t.db.run("DROP TABLE keyword"); try t.db.run("PRAGMA user_version=10")
        try t.db.run("INSERT INTO sidecar(root_id,rel_path,managed,hash) VALUES(?,?,?,?)", [.int(try t.root.id), .text("a.xmp"), .text("{\"subject\":[\"Ana\",\"Old\"]}"), .text("h")])
        let db = try Database(path: t.db.path)
        #expect(try db.run("SELECT name||added FROM unsaved ORDER BY 1").map { $0[0].s } == ["Ben1", "Old0"])
    }
    @Test func upgradeReadsPhonePhotosAgain() throws {
        let t = try Rig(files: ["a.JPG", "b.nef", "c.heic", "d.DNG"]); try t.db.run("UPDATE photo SET model='x'"); for c in ["stars", "stars_c1", "stars_file"] { try t.db.run("ALTER TABLE photo DROP COLUMN \(c)") }; try t.db.run("ALTER TABLE photo DROP COLUMN closer"); try t.db.run("ALTER TABLE photo DROP COLUMN names"); try t.db.run("ALTER TABLE photo DROP COLUMN cleared"); for n in try t.db.run("SELECT name FROM sqlite_master WHERE type='trigger' AND name LIKE 'unsaved_%'") { try t.db.run("DROP TRIGGER \(n[0].s)") }; try t.db.run("DROP TABLE unsaved"); try t.db.run("DROP TABLE keyword"); try t.db.run("PRAGMA user_version=5"); _ = try Database(path: t.db.path)
        #expect(try t.db.run("SELECT rel_path FROM photo WHERE model='' ORDER BY 1").map { $0[0].s } == ["a.JPG", "c.heic"]); #expect(try t.db.int("SELECT count(*) FROM photo WHERE status='done'") == 4)
    }
}

@Suite struct ManualLogTests {
    @Test func logsDrawnFacesWithACopy() throws {
        let t = try Rig(), box = CGRect(x: 0.2, y: 0.3, width: 0.1, height: 0.2), p = try t.photo("a.nef"); try t.lib.name([try t.face("c.nef")], "Cy")
        #expect(try ManualLog.sync(t.db) == 0); #expect(!FileManager.default.fileExists(atPath: ManualLog.folder(t.db).path))       // only hand-made tags count
        let before = try t.inventory(), f = try t.lib.addFace(photo: p, box: box, name: "Ana"); _ = try t.lib.addFace(photo: p, box: box.offsetBy(dx: 0.4, dy: 0), name: "Ben")
        #expect(try ManualLog.sync(t.db, app: "9") == 2); #expect(try ManualLog.sync(t.db) == 0); #expect(try t.inventory() == before)
        let e = ManualLog.entries(t.db); #expect(e.map(\.event) == ["tagged", "tagged"] && e.map(\.name) == ["Ana", "Ben"]); #expect(e[0].box == [0.2, 0.3, 0.1, 0.2] && e[0].facesInPhoto?.count == 2 && e[0].app == "9")
        let dir = ManualLog.folder(t.db), copies = try FileManager.default.contentsOfDirectory(atPath: dir.path + "/photos"); #expect(copies.count == 1 && e[0].photo == e[1].photo)
        #expect(try Data(contentsOf: dir.appendingPathComponent(e[0].photo!)) == t.read("a.nef")); #expect(try e[0].sha256 == SidecarWriter.hash(t.read("a.nef")))
        #expect(e[0].note?.contains("face finding failed") == true)         // not a real picture: still logged
        try t.lib.resize(face: f, to: box.offsetBy(dx: 0, dy: 0.1)); #expect(try ManualLog.sync(t.db) == 1); try t.lib.name([f], "Eva"); #expect(try ManualLog.sync(t.db) == 1)
        try t.lib.undo(); #expect(try ManualLog.sync(t.db) == 1); try t.lib.undo(); #expect(try ManualLog.sync(t.db) == 1); try t.lib.undo(); #expect(try ManualLog.sync(t.db) == 1); #expect(try ManualLog.sync(t.db) == 0)
        #expect(ManualLog.entries(t.db).dropFirst(2).map(\.event) == ["moved", "renamed", "renamed", "moved", "removed"])
    }
    @Test func waitsForTheDriveAndSurvivesACutOffLine() throws {
        let t = try Rig(), away = t.base.path + "/away"; try t.lib.addFace(photo: try t.photo("a.nef"), box: CGRect(x: 0.2, y: 0.3, width: 0.1, height: 0.2), name: "Ana")
        try FileManager.default.moveItem(atPath: t.photos, toPath: away); #expect(try ManualLog.sync(t.db) == 0); try FileManager.default.moveItem(atPath: away, toPath: t.photos)
        let dir = ManualLog.folder(t.db); try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true); try Data("{\"event\":\"tag".utf8).write(to: dir.appendingPathComponent("log.jsonl"))
        #expect(try ManualLog.sync(t.db) == 1); #expect(ManualLog.entries(t.db).map(\.name) == ["Ana"])
    }
    /// A photo that cannot be copied: the name stays, the other faces are logged, and it is tried again.
    @Test func failedCopyBlocksNothing() throws {
        let t = try Rig(), b = CGRect(x: 0.2, y: 0.3, width: 0.1, height: 0.2), a = t.photos + "/a.nef"; let f = try t.lib.addFace(photo: try t.photo("a.nef"), box: b, name: "Ana"); try t.lib.addFace(photo: try t.photo("c.nef"), box: b, name: "Cy")
        chmod(a, 0); #expect(throws: DBError.self) { try ManualLog.sync(t.db) }; #expect(ManualLog.entries(t.db).map(\.name) == ["Cy"]); #expect(try t.lib.face(f)?.name == "Ana" && t.writer().plan().count == 2)
        chmod(a, 0o644); #expect(try ManualLog.sync(t.db) == 1); #expect(ManualLog.entries(t.db).map(\.name) == ["Cy", "Ana"])
    }
    @Test func copiesAreSeparateFilesAndCanBeDeleted() throws {
        let t = try Rig(); try t.lib.addFace(photo: try t.photo("a.nef"), box: CGRect(x: 0.2, y: 0.3, width: 0.1, height: 0.2), name: "Ana"); try ManualLog.sync(t.db)
        let c = ManualLog.folder(t.db).path + "/" + (try #require(ManualLog.entries(t.db)[0].photo)); var s = stat(), o = stat(); #expect(lstat(c, &s) == 0 && lstat(t.photos + "/a.nef", &o) == 0); #expect(s.st_mode & S_IFMT == S_IFREG && s.st_nlink == 1 && s.st_ino != o.st_ino)
        let had = try t.inventory(); #expect(ManualLog.size(t.db).photos == 1 && ManualLog.size(t.db).bytes == s.st_size); try ManualLog.deleteCopies(t.db); #expect(ManualLog.size(t.db).photos == 0)
        #expect(try ManualLog.sync(t.db) == 0); #expect(ManualLog.entries(t.db).count == 1); #expect(try t.inventory() == had)          // not copied again
    }
    @Test func cutOffCopyIsRemoved() throws {
        let t = try Rig(), d = ManualLog.folder(t.db).appendingPathComponent("photos"); try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true); try Data("half".utf8).write(to: d.appendingPathComponent(".part-x"))
        try t.lib.addFace(photo: try t.photo("a.nef"), box: CGRect(x: 0.2, y: 0.3, width: 0.1, height: 0.2), name: "Ana"); try ManualLog.sync(t.db); let left = try FileManager.default.contentsOfDirectory(atPath: d.path); #expect(left.count == 1 && left[0].hasSuffix("a.nef"))
    }
    @Test func neverInsideAPhotoFolder() throws {
        let t = try Rig(); try t.lib.addFace(photo: try t.photo("a.nef"), box: CGRect(x: 0.2, y: 0.3, width: 0.1, height: 0.2), name: "Ana"); try t.db.run("INSERT INTO library_root(path) VALUES(?)", [.text(t.base.path + "/state")])
        #expect(throws: DBError.self) { try ManualLog.sync(t.db) }; #expect(!FileManager.default.fileExists(atPath: ManualLog.folder(t.db).path))
    }
}

@Suite struct RenamePersonTests {
    @Test func asksOnlyWhenOthersWouldStayBehind() throws {
        let t = try Rig(), a = try t.face("a.nef"), b = try t.face("sub/b.nef"), c = try t.face("c.nef"); #expect(try t.lib.others(face: a, naming: "Ana") == nil)       // not named yet
        try t.lib.name([a, b], "Ana"); try t.lib.name([c], "Ben"); let ana = try t.lib.person(named: "Ana")
        #expect(try t.lib.others(face: a, naming: "Zoë")?.id == ana && t.lib.others(face: a, naming: "Ben")?.faces == 2); #expect(try t.lib.others(face: a, naming: " ana ") == nil); #expect(try t.lib.others(face: c, naming: "Ana") == nil)
        // One face was split off first, then the rest joins it: everyone ends up as one person, and it can be undone.
        try t.lib.name([a], "Ana Tan"); try t.lib.rename(person: ana, to: "Ana Tan"); #expect(try t.lib.people().map(\.name) == ["Ana Tan", "Ben"] && t.lib.people()[0].faces == 2)
        try t.lib.undo(); #expect(try t.lib.face(a)?.name == "Ana Tan" && t.lib.face(b)?.name == "Ana")
    }
    /// Both in one photo: they cannot be one person, so nothing changes.
    @Test func refusedJoinChangesNothing() throws {
        let t = try Rig(), a = try t.face("a.nef"), b = try t.face("a.nef", 0.7), c = try t.face("c.nef"); try t.lib.name([a, c], "Ana"); try t.lib.name([b], "Ben"); let was = try t.db.run("SELECT id,person_id,confirmed FROM face").map { $0.map(\.i) }, title = t.lib.undoTitle
        #expect(throws: Library.Clash.self) { try t.lib.rename(person: try t.lib.person(named: "Ana"), to: "Ben") }
        #expect(try t.db.run("SELECT id,person_id,confirmed FROM face").map { $0.map(\.i) } == was && t.lib.people().map(\.name) == ["Ana", "Ben"] && t.lib.undoTitle == title)
    }
}

@Suite struct PlacingTests {
    @Test func pointerChoosesTheFaceUnderIt() {
        let boxes: [(id: Int64, box: CGRect)] = [(1, CGRect(x: 0, y: 0, width: 200, height: 200)), (2, CGRect(x: 50, y: 50, width: 40, height: 40)), (3, CGRect(x: 300, y: 0, width: 50, height: 50))]
        func at(_ x: CGFloat, _ y: CGFloat, _ was: Int64? = nil, _ b: [CGRect] = []) -> Int64? { Placing.face(under: CGPoint(x: x, y: y), boxes: boxes, buttons: b, was: was) }
        #expect(at(10, 10) == 1 && at(60, 60) == 2 && at(310, 10) == 3 && at(250, 100) == nil)
        #expect(at(310, 10, 1, [CGRect(x: 290, y: 5, width: 58, height: 20)]) == 1)        // a button of face 1 that lies over face 3
    }
    /// Ignore stays in the picture and never touches the likely names, wherever the face is.
    /// A small box near the right edge: Ignore goes above it, not over the person beside it.
    @Test func ignoreStaysBesideItsOwnBox() {
        let all = CGSize(width: 766, height: 575), c = CGRect(x: 684, y: 142, width: 74, height: 74), her = CGRect(x: 442, y: 161, width: 161, height: 161)
        let r = Placing.ignore(CGSize(width: 58, height: 20), face: c, avoid: [CGRect(x: 622, y: 222, width: 140, height: 69), CGRect(x: 751, y: 209, width: 14, height: 14), Placing.cross(c, in: all)], others: [her], in: all)
        #expect(!r.intersects(her) && r.minX >= c.minX && r.maxY < c.minY)
    }
    @Test func ignoreStaysAwayFromNames() {
        let all = CGSize(width: 640, height: 480), b = CGSize(width: 58, height: 20), far = CGRect(x: 100, y: 100, width: 80, height: 80)
        #expect(Placing.ignore(b, face: far, avoid: [CGRect(x: 70, y: 186, width: 140, height: 69)], others: [], in: all) == CGRect(x: 190, y: 100, width: 58, height: 20))        // upper right
        let busy = Placing.ignore(b, face: far, avoid: [], others: [CGRect(x: 185, y: 90, width: 60, height: 60)], in: all); #expect(busy.maxX == far.maxX && busy.maxY < far.minY)      // above, if somebody is beside
        for w in [12, 20, 60, 150, 300] as [CGFloat] { for x in stride(from: 0, through: 640 - w, by: 20) { for y in stride(from: 0, through: 480 - w, by: 20) {
            let c = CGRect(x: x, y: y, width: w, height: w), tall: CGFloat = 69, below = c.maxY + 6 + tall <= all.height, names = CGRect(x: min(max(c.midX, 74), 566) - 70, y: below ? c.maxY + 6 : max(4, c.minY - 6 - tall), width: 140, height: tall), handle = CGRect(x: c.maxX - 7, y: c.maxY - 7, width: 14, height: 14)
            let r = Placing.ignore(b, face: c, avoid: [names, handle], others: [], in: all); #expect(CGRect(origin: .zero, size: all).contains(r) && !r.intersects(names) && !r.intersects(handle), "\(c)")
            let cross = Placing.cross(c, in: all), q = Placing.ignore(b, face: c, avoid: [names, handle, cross], others: [], in: all); #expect(CGRect(origin: .zero, size: all).contains(q) && !q.intersects(names) && !q.intersects(handle) && !q.intersects(cross), "with cross \(c)")
        } } }
    }
}

/// Names written from one folder, then the folder around it is added instead and people are renamed.
@Suite struct OwnFilesTests {
    /// Ana and Ben are written from "in", then that folder is swapped for its parent. Returns the new faces of a.nef.
    private func swapped() throws -> (Rig, [Int64]) {
        let t = try Rig(files: ["in/a.nef"]); try t.lib.remove(root: try t.root); try use(t, t.photos + "/in")
        let f = [try t.face("a.nef"), try t.face("a.nef", 0.7)]; try t.lib.name([f[0]], "Ana"); try t.lib.name([f[1]], "Ben"); #expect(try t.write().1.created == 1)
        try t.lib.remove(root: try t.root); try use(t, t.photos); return (t, [try t.face("in/a.nef"), try t.face("in/a.nef", 0.7)])
    }
    private func use(_ t: Rig, _ p: String) throws { _ = try Scanner(db: t.db).list(p); try t.db.run("UPDATE photo SET status='done',width=6000,height=4000") }
    private func names(_ t: Rig, _ f: String = "in/a.xmp") throws -> [[String]] { let x = try XMPEditor.read(t.read(f)); return [x.subject, x.person, x.hierarchy.map { String($0.dropFirst(7)) }, x.regions.map(\.name)].map { $0.sorted() } }
    private func all(_ n: String...) -> [[String]] { Array(repeating: n, count: 4) }

    @Test func renameAfterAddingTheParent() throws {
        let (t, f) = try swapped(); try t.lib.name([f[0]], "Ana"); try t.lib.name([f[1]], "Ben"); #expect(try t.writer().plan().map(\.status) == [.unchanged])
        try t.lib.rename(person: try t.lib.person(named: "Ana"), to: "Ana Lee"); try t.lib.rename(person: try t.lib.person(named: "Ben"), to: "Ben Lee")
        let p = try t.writer().plan(); #expect(p.map(\.status) == [.update] && Set(p[0].removed) == ["Ana", "Ben"])
        let (id, r) = try t.write(); #expect(r.updated == 1 && r.conflicts == 0); #expect(try names(t) == all("Ana Lee", "Ben Lee")); #expect(try t.writer().plan().map(\.status) == [.unchanged])
    }
    /// Someone not named yet in the new folder stays in the file, and can still be renamed after another write.
    @Test func othersStayUntilNamed() throws {
        let (t, f) = try swapped(); #expect(try t.writer().plan().allSatisfy { $0.status == .unchanged })
        try t.lib.name([f[0]], "Ana Lee"); #expect(try t.write().1.updated == 1); #expect(try names(t) == all("Ana Lee", "Ben"))
        try t.lib.name([f[1]], "Ben Lee"); #expect(try t.write().1.updated == 1); #expect(try names(t) == all("Ana Lee", "Ben Lee"))
    }
    @Test func filesMovedByHand() throws {
        let (t, _) = try swapped(); try FileManager.default.moveItem(atPath: t.photos + "/in", toPath: t.photos + "/new"); try use(t, t.photos)
        let face = try t.face("new/a.nef"); _ = try t.writer().plan(); try t.lib.name([face], "Ana Lee"); #expect(try t.write().1.updated == 1); #expect(try names(t, "new/a.xmp") == all("Ana Lee", "Ben"))
    }
    /// One changed byte and it is no longer FaceTag's own work.
}

@Suite struct CloserTests {
    /// Only photos that were read and have nobody at all are searched thoroughly, once each, and again if the file changes.
    @Test func searchesPhotosWithoutAFaceOnce() throws {
        let t = try Rig(files: ["a.nef", "b.nef", "c.nef", "d.nef", "e.nef", "f.nef"]), s = Scanner(db: t.db); try t.db.run("UPDATE photo SET model=?", [.text(Scanner.version)])
        _ = try t.face("a.nef"); try t.lib.delete([try t.face("b.nef")]); try t.lib.tag(photos: [try t.photo("c.nef")], name: "Ana"); try t.db.run("UPDATE photo SET status='pending' WHERE rel_path='d.nef'")
        func names(_ c: Bool) throws -> [String] { try s.todo(root: 1, closer: c).map { $0.1 + ($0.more ? "+" : "") } }
        #expect(try names(true) == ["e.nef+", "f.nef+"]); #expect(try names(false) == ["d.nef"])
        try t.db.run("UPDATE photo SET closer=1 WHERE rel_path='e.nef'"); #expect(try names(true) == ["f.nef+"])
        try Data("another photo".utf8).write(to: URL(fileURLWithPath: t.photos + "/e.nef")); _ = try s.list(t.photos); #expect(try t.db.int("SELECT closer FROM photo WHERE rel_path='e.nef'") == 0)
    }
}

@Suite struct HeadTests {
    /// The upper middle of the box around head and chest, as wide as it is high in the photo, and never outside the photo.
    @Test func headIsTheUpperMiddle() {
        func near(_ a: CGRect, _ x: Double, _ y: Double, _ w: Double, _ h: Double) -> Bool { zip([a.minX, a.minY, a.width, a.height], [x, y, w, h]).allSatisfy { abs(Double($0) - $1) < 1e-6 } }
        #expect(near(Detector.head(CGRect(x: 0.4, y: 0.2, width: 0.4, height: 0.6), aspect: 1.5), 0.51, 0.53, 0.18, 0.27))
        #expect(near(Detector.head(CGRect(x: 0.4, y: 0.2, width: 0.1, height: 0.6), aspect: 1.5), 0.4, 0.53, 0.1, 0.27))
        #expect(near(Detector.head(CGRect(x: 0.5, y: 0.6, width: 0.6, height: 0.6), aspect: 1), 0.665, 0.93, 0.27, 0.07))
    }
}

@Suite struct TaggedBeforeTests {
    private let r = ReplacedPhotoTests()
    /// a.nef has Ana, an ignored, a deleted and a hand-drawn face, a face that is not Ben, and Cid without a face. The folder is then renamed.
    private func renamed(remove: Bool = true) throws -> (Rig, String) {
        let t = try Rig(files: ["in/a.nef", "in/b.nef"]), p = try t.photo("in/a.nef"); try Scanner(db: t.db).replaceFaces(photo: p, [0.05, 0.2, 0.35, 0.5].map(r.found), (1...4).map(r.vec), look: r.one)
        let f = try t.lib.faces(photo: p).map(\.id); try t.lib.name([f[0]], "Ana"); try t.lib.ignore([f[1]]); try t.lib.delete([f[2]]); try t.lib.tag(photos: [p], name: "Cid")
        try t.lib.name([try t.face("in/b.nef")], "Ben"); let ben = try t.lib.people().first { $0.name == "Ben" }!.id; try t.db.run("INSERT INTO face_rejection VALUES(?,?)", [.int(f[3]), .int(ben)])
        _ = try t.lib.addFace(photo: p, box: CGRect(x: 0.8, y: 0.5, width: 0.1, height: 0.2), name: "Dan")
        if remove { try t.lib.remove(root: try t.root) }; try FileManager.default.moveItem(atPath: t.photos, toPath: t.base.path + "/trip"); return (t, t.base.path + "/trip")
    }
    private func state(_ t: Rig, _ p: Int64) throws -> [String] {
        try t.db.run("SELECT printf('%.2f',f.x)||' '||coalesce(n.name,'-')||' '||f.confirmed||f.ignored||f.manual||' '||(SELECT count(*) FROM face_rejection WHERE face_id=f.id) FROM face f LEFT JOIN person n ON n.id=f.person_id WHERE f.photo_id=? ORDER BY f.x", [.int(p)]).map { $0[0].s }
    }
    @Test(arguments: [true, false]) func namesComeAlong(remove: Bool) throws {
        let (t, to) = try renamed(remove: remove), s = Scanner(db: t.db), old = try t.photo("in/a.nef"), was = try state(t, old); #expect(was.count == 5)
        let (id, l) = try s.list(to); #expect(l.added == 2 && l.recognised == 1)
        let p = try t.db.int("SELECT id FROM photo WHERE root_id=? AND rel_path='in/a.nef'", [.int(id)]); #expect(try state(t, p) == was && state(t, old) == was)
        try s.replaceFaces(photo: p, [0.05, 0.2, 0.35, 0.5].map(r.found), (1...4).map(r.vec), look: r.one); try t.db.run("UPDATE photo SET status='done' WHERE id=?", [.int(p)])
        #expect(try state(t, p) == was); #expect(try t.lib.photo(p)?.held == false); #expect(try t.db.int("SELECT count(*) FROM photo_person WHERE photo_id=?", [.int(p)]) == 1)
        #expect(try s.list(to).1.recognised == 0); #expect(try state(t, p) == was)
    }
    /// Tagged in two folders: the newest decision counts, and the older folder fills in what is missing.
    @Test func olderFolderFillsTheGaps() throws {
        let (t, to) = try renamed(), s = Scanner(db: t.db), id = try s.list(to).0, p = try t.db.int("SELECT id FROM photo WHERE root_id=? AND rel_path='in/a.nef'", [.int(id)]); try t.db.run("UPDATE photo SET status='done'")
        let f = try t.lib.faces(photo: p); try t.db.run("DELETE FROM face WHERE id=?", [.int(f.first { $0.name == "Dan" }!.id)]); try t.lib.name([f.first { $0.name == "Ana" }!.id], "Eva")
        try t.lib.remove(root: try t.root); try FileManager.default.moveItem(atPath: to, toPath: to + "2"); let two = try s.list(to + "2").0, q = try t.db.int("SELECT id FROM photo WHERE root_id=? AND rel_path='in/a.nef'", [.int(two)])
        #expect(try t.lib.faces(photo: q).compactMap(\.name) == ["Eva", "Dan"]); #expect(try state(t, q).count == 5)
    }
    /// The photo is known in both folders and was tagged further in the other one. Only faces without a decision here change.
    @Test func knownPhotosCatchUp() throws {
        let t = try Rig(files: ["in/a.nef"]), s = Scanner(db: t.db), to = t.base.path + "/copy"; try FileManager.default.copyItem(atPath: t.photos, toPath: to)
        let old = try t.photo("in/a.nef"), boxes = [0.05, 0.2, 0.35, 0.5, 0.65].map(r.found), id = try s.list(to).0, p = try t.db.int("SELECT id FROM photo WHERE root_id=?", [.int(id)])
        for q in [old, p] { try s.replaceFaces(photo: q, boxes, (1...5).map(r.vec), look: r.one) }; try t.db.run("UPDATE photo SET status='done'")
        let f = try t.lib.faces(photo: old).map(\.id), g = try t.lib.faces(photo: p).map(\.id); #expect(try s.catchUp(root: id) == 0)
        try t.lib.name([g[0]], "Eva"); try t.lib.name([g[4]], "Dan")                               // decided here
        try t.lib.name([f[0]], "Ana"); try t.lib.name([f[1]], "Ben"); try t.lib.ignore([f[2]]); try t.lib.name([f[3]], "Dan")
        _ = try t.lib.addFace(photo: old, box: CGRect(x: 0.85, y: 0.5, width: 0.1, height: 0.2), name: "Fay")
        let was = try state(t, old); #expect(try s.catchUp(root: id) == 3); #expect(try state(t, old) == was)
        let now = try t.lib.faces(photo: p); #expect(now.map { $0.name ?? "-" } == ["Eva", "Ben", "-", "-", "Dan", "Fay"])   // Dan is there already, so f[3] stays open
        #expect(try t.lib.ignored().contains { $0.id == g[2] }); #expect(try s.catchUp(root: id) == 0)
        let ben = try t.lib.people().first { $0.name == "Ben" }!.id; try t.lib.reject([g[1]], person: ben); #expect(try s.catchUp(root: id) == 0)
        #expect(try t.lib.faces(photo: p)[1].name == nil)                                            // what the user takes back here stays off
    }
    @Test func anotherPictureDoesNotCatchUp() throws {
        let t = try Rig(files: ["in/a.nef"]), s = Scanner(db: t.db), to = t.base.path + "/copy"; try FileManager.default.copyItem(atPath: t.photos, toPath: to)
        let old = try t.photo("in/a.nef"), id = try s.list(to).0, p = try t.db.int("SELECT id FROM photo WHERE root_id=?", [.int(id)])
        try s.replaceFaces(photo: old, [r.found(0.05)], [r.vec(1)], look: r.one); try s.replaceFaces(photo: p, [r.found(0.05)], [r.vec(1)], look: r.two); try t.db.run("UPDATE photo SET status='done'")
        try t.lib.name([try t.lib.faces(photo: old)[0].id], "Ana"); #expect(try s.catchUp(root: id) == 0)
    }
    /// A normal scan does it by itself, also when no photo has to be read.
    @Test func scanCatchesUp() throws {
        let t = try Rig(files: ["in/a.nef"]), s = Scanner(db: t.db), to = t.base.path + "/copy"; try FileManager.default.copyItem(atPath: t.photos, toPath: to)
        let old = try t.photo("in/a.nef"), id = try s.list(to).0, p = try t.db.int("SELECT id FROM photo WHERE root_id=?", [.int(id)])
        for q in [old, p] { try s.replaceFaces(photo: q, [r.found(0.05)], [r.vec(1)], look: r.one) }; try t.db.run("UPDATE photo SET status='done',closer=1,model=?", [.text(Scanner.version)])
        try t.lib.name([try t.lib.faces(photo: old)[0].id], "Ana"); let q = Runs(db: t.db, model: t.base).scan(to, readers: 1).1
        #expect(q.next.contains { $0.hasPrefix("1 faces were named") }); #expect(try t.lib.faces(photo: p)[0].name == "Ana")
    }
    /// Same name, but another size or time: another photo.
    @Test func otherPhotosAreNew() throws {
        let (t, to) = try renamed(), a = to + "/in/a.nef"; try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -5000)], ofItemAtPath: a); #expect(try Scanner(db: t.db).list(to).1.recognised == 0)
        let (u, two) = try renamed(), b = URL(fileURLWithPath: two + "/in/a.nef"), d = try FileManager.default.attributesOfItem(atPath: b.path)[.modificationDate]!
        try (try Data(contentsOf: b) + Data([1])).write(to: b); try FileManager.default.setAttributes([.modificationDate: d], ofItemAtPath: b.path); #expect(try Scanner(db: u.db).list(two).1.recognised == 0)
    }
    /// If the picture is another one after all, the names wait for the user.
    @Test func anotherPictureIsHeld() throws {
        let (t, to) = try renamed(), s = Scanner(db: t.db), id = try s.list(to).0, p = try t.db.int("SELECT id FROM photo WHERE root_id=? AND rel_path='in/a.nef'", [.int(id)])
        try s.replaceFaces(photo: p, [r.found(0.05)], [r.vec(9)], look: r.two); #expect(try t.lib.photo(p)?.held == true)
    }
}

@Suite struct DeleteFaceTests {
    @Test func goesOnToTheNextUnnamedFace() throws {
        let t = try Rig(), p = try t.photo("a.nef"), a = try t.face("a.nef", 0.1), b = try t.face("a.nef", 0.3), c = try t.face("a.nef", 0.5), d = try t.face("a.nef", 0.7); try t.lib.name([c], "Ana")
        func row(_ i: Int64) throws -> FaceRow { try t.lib.face(i)! }
        let was = try row(b); try t.lib.delete([b]); #expect(try t.lib.faces(photo: p).open(after: was) == d)        // to the right, past the named one
        let last = try row(d); try t.lib.ignore([d]); #expect(try t.lib.faces(photo: p).open(after: last) == a)        // then from the left
        let only = try row(a); try t.lib.ignore([a]); #expect(try t.lib.faces(photo: p).open(after: only) == nil)      // then the next photo
    }
    @Test func boxIsGoneAndStaysGone() throws {
        let t = try Rig(), p = try t.photo("a.nef"), a = try t.face("a.nef"), b = try t.face("a.nef", 0.7); try t.lib.name([b], "Ana"); try t.lib.delete([a])
        func open() throws -> PhotoRow { try t.lib.photos().first { $0.id == p }! }
        #expect(try t.lib.faces(photo: p).map(\.id) == [b] && t.lib.ignored().isEmpty && t.lib.groups().isEmpty); #expect(try open().faces == 1 && open().open == 0)
        let found = [ReplacedPhotoTests().found(0.4), ReplacedPhotoTests().found(0.7)]
        try Scanner(db: t.db).replaceFaces(photo: p, found, [Data(), Data()], look: Data(repeating: 9, count: 256)); #expect(try t.lib.faces(photo: p).map(\.id) == [b])
        try t.lib.undo(); #expect(try t.lib.faces(photo: p).map(\.id) == [a, b])
    }
    @Test func nameLeavesTheSidecarToo() throws {
        let t = try Rig(), a = try t.face("a.nef"), b = try t.face("a.nef", 0.7); try t.lib.name([a], "Ana"); try t.lib.name([b], "Ben"); _ = try t.write(); try t.lib.delete([a]); #expect(try t.write().1.updated == 1)
        let x = try XMPEditor.read(t.read("a.xmp")); #expect(x.subject == ["Ben"] && x.person == ["Ben"] && x.regions.map(\.name) == ["Ben"])
        try t.lib.undo(); #expect(try t.lib.faces(photo: try t.photo("a.nef")).map(\.name) == ["Ana", "Ben"]); #expect(try t.write().1.updated == 1)
        try t.lib.delete([a, b]); #expect(try t.write().1.updated == 1); #expect(try XMPEditor.read(t.read("a.xmp")).subject.isEmpty)
    }
    @Test func canBeDrawnAgain() throws {
        let t = try Rig(), p = try t.photo("a.nef"), a = try t.face("a.nef"); try t.lib.delete([a])
        let n = try t.lib.addFace(photo: p, box: CGRect(x: 0.4, y: 0.5, width: 0.1, height: 0.2), name: "Ana"); #expect(try t.lib.faces(photo: p).map(\.id) == [n]); #expect(try t.write().1.created == 1)
    }
}

@Suite struct PhotoInfoTests {
    @Test func readsWhatTheCameraWrote() {
        let p: [CFString: Any] = [kCGImagePropertyPixelWidth: 6048, kCGImagePropertyPixelHeight: 4032, kCGImagePropertyOrientation: 8,
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "NIKON CORPORATION", kCGImagePropertyTIFFModel: "NIKON Z 6_2 "],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:12:17 21:04:05", kCGImagePropertyExifExposureTime: 0.008, kCGImagePropertyExifFNumber: 2.8, kCGImagePropertyExifISOSpeedRatings: [3200], kCGImagePropertyExifFocalLength: 35, kCGImagePropertyExifLensModel: "NIKKOR Z 35mm", kCGImagePropertyExifExposureBiasValue: -0.7, kCGImagePropertyExifFlash: 16] as [CFString: Any],
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 33.5, kCGImagePropertyGPSLatitudeRef: "S", kCGImagePropertyGPSLongitude: 70.25, kCGImagePropertyGPSLongitudeRef: "W"] as [CFString: Any]]
        #expect(PhotoInfo(properties: p).lines == ["Thu 17 Dec 2026, 21:04:05", "NIKON Z 6_2, NIKKOR Z 35mm", "1/125 s, f/2.8, ISO 3200, 35 mm, -0.7 EV", "4032 × 6048", "Location -33.50000, -70.25000"])
        #expect(PhotoInfo(properties: [:]).lines.isEmpty); #expect(PhotoInfo.date("0000:00:00 00:00:00").isEmpty)
        #expect(PhotoInfo(properties: [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "samsung", kCGImagePropertyTIFFModel: "SM-S938B"]]).camera == "samsung SM-S938B")
    }
    /// The .xmp file beside the photo is read too, and nothing in the folder changes.
    @Test func readsTheSidecarAndChangesNothing() throws {
        let t = try Rig(), u = URL(fileURLWithPath: t.photos + "/a.nef"); #expect(PhotoInfo(u).sidecar == "No .xmp file yet")
        try t.put("a.xmp", packet("<dc:subject><rdf:Bag><rdf:li>Ana</rdf:li><rdf:li>Beach</rdf:li></rdf:Bag></dc:subject>")); let before = try t.inventory()
        #expect(PhotoInfo(u).sidecar == "Keywords in the .xmp file: Ana, Beach"); try t.put("a.xmp", Data("x".utf8)); #expect(PhotoInfo(u).sidecar == "The .xmp file cannot be read")
        try t.put("a.xmp", packet("")); #expect(PhotoInfo(u).sidecar == "The .xmp file has no keywords"); #expect(try t.inventory().keys.sorted() == before.keys.sorted())
    }
}

/// What a Capture One session keeps beside the photos goes into the sidecar: loading a sidecar replaces everything with what the sidecar says.
@Suite struct CaptureOneTests {
    func esc(_ s: String) -> String { s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: "\"", with: "&quot;") }
    func cos(_ t: Rig, _ photo: String, _ set: [String: String] = [:], read: [String: String] = [:], folder: String = "Settings1690", raw: String? = nil) throws {
        let d = t.photos + "/CaptureOne/" + folder; try FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
        func part(_ n: String, _ v: [String: String]) -> String { "<\(n)>" + v.map { "<E K=\"\($0.key)\" V=\"\(esc($0.value))\" />" }.joined() + "</\(n)>" }
        try Data((raw ?? "<?xml version=\"1.0\"?><IMG><E K=\"UUID\" V=\"x\" /><VAR Engine=\"1300\">\(part("DL", read.merging(["Exposure": "1"]) { a, _ in a }))\(part("AL", set.merging(["Contrast": "9"]) { a, _ in a }))</VAR><VAR><DL/><AL><E K=\"Basic_Rating\" V=\"1\" /></AL></VAR></IMG>").utf8).write(to: URL(fileURLWithPath: d + "/" + photo + ".cos"))
    }
    let stars = "Basic_Rating", tag = "Color_Tag_Index", words = "Content_Keywords"
    let ana = PeopleTags(names: ["Ana"], regions: [], width: 0, height: 0)
    func value(_ d: Data, _ uri: String, _ name: String) throws -> [String: String] { try XMPEditor.parts(try XMPEditor.parse(d).1, uri, name) }
    func stars(_ t: Rig, _ f: String) throws -> String? { try value(t.read(f), XMPEditor.xmp, "Rating")[""] }
    func doc(_ inside: String, _ attributes: String = "") -> Data { Data("<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"><rdf:RDF xmlns:rdf=\"\(XMPEditor.rdf)\"><rdf:Description rdf:about=\"\" xmlns:xmp=\"\(XMPEditor.xmp)\" xmlns:dc=\"\(XMPEditor.dc)\" xmlns:ph=\"\(SessionField.ps)\" xmlns:c=\"\(SessionField.core)\" \(attributes)>\(inside)</rdf:Description></rdf:RDF></x:xmpmeta>".utf8) }
    func merge(_ old: Data?, _ s: SessionInfo) throws -> (data: Data?, managed: Managed, added: [String], removed: [String], session: [String]) { try XMPEditor.merge(old, managed: Managed(), tags: ana, session: s, people: ["Ana", "Bo"]) }

    @Test func starsGoInWithTheNames() throws {
        let t = try Rig(files: ["a.nef", "b.nef", "c.nef", "d.nef", "e.nef", "f.nef", "g.nef"]); for f in ["a", "b", "c"] { try t.lib.name([try t.face(f + ".nef")], "Ana") }
        try cos(t, "a.nef", [stars: "4"], read: [stars: "0"]); try cos(t, "b.nef", [stars: "0"], read: [stars: "3"]); try cos(t, "c.nef", read: [stars: "2"]); try cos(t, "d.nef", [stars: "5"]); try cos(t, "e.nef", [stars: "0", "Status_Title": ""], read: [stars: "3", "Contact_Creator": "camera"])
        try cos(t, "f.nef", read: [tag: "2"]); try cos(t, "g.nef", [words: "People|Ana||0"])
        let was = try t.inventory(); #expect(try t.write().1.created == 5)
        #expect(try stars(t, "a.xmp") == "4" && stars(t, "b.xmp") == nil && stars(t, "c.xmp") == "2")
        #expect(try stars(t, "d.xmp") == "5" && XMPEditor.read(t.read("d.xmp")).subject.isEmpty)         // nobody named, but the user rated it
        #expect(!FileManager.default.fileExists(atPath: t.photos + "/e.xmp"))                            // nothing entered that is still there
        #expect(try value(t.read("f.xmp"), XMPEditor.xmp, "Label")[""] == "Orange"); #expect(!FileManager.default.fileExists(atPath: t.photos + "/g.xmp"))        // synced before; only a name
        let now = try t.inventory(); #expect(was.allSatisfy { now[$0.key] == $0.value }); let again = try t.write().1; #expect(again.updated == 0 && again.conflicts == 0)
    }
    /// Given with the keyboard: a photo without a name or session gets a sidecar too, other metadata stays, and undo works for both steps.
    @Test func starsGivenInFaceTag() throws {
        let t = try Rig(), a = try t.photo("a.nef"), c = try t.photo("c.nef"); func now(_ p: Int64, _ f: String) throws -> Int { Stars.now(t.photos + "/" + f, try t.lib.stars(photo: p)) }
        try t.put("c.xmp", doc("<ph:City>Bled</ph:City>", "xmp:Rating=\"2\"")); let was = try t.inventory(), old = try t.read("c.xmp")
        #expect(try now(c, "c.nef") == 2 && now(a, "a.nef") == 0); try t.lib.rate([a, c], 4); #expect(try now(a, "a.nef") == 4 && now(c, "c.nef") == 4); #expect(try t.inventory() == was)
        let p = try t.writer().plan(); #expect(p.map(\.status) == [.create, .update] && p.map(\.rated) == ["4 stars", "4 stars instead of 2"] && p.allSatisfy { $0.session.isEmpty })
        try t.lib.undo(); #expect(try t.writer().plan().isEmpty && now(c, "c.nef") == 2); #expect(try t.read("c.xmp") == old); try t.lib.rate([a, c], 4)
        _ = try t.write(); #expect(try stars(t, "a.xmp") == "4" && stars(t, "c.xmp") == "4" && value(t.read("c.xmp"), SessionField.ps, "City")[""] == "Bled"); #expect(try t.write().1.pathsWritten == 0)
        try t.lib.rate([a, c], 0); _ = try t.write(); #expect(try stars(t, "c.xmp") == "0" && stars(t, "a.xmp") == "0"); #expect(throws: DBError.self) { try t.lib.rate([a], 6) }
    }
    /// The last change counts, in whichever program it was made.
    @Test func lastStarsCount() throws {
        let t = try Rig(files: ["a.nef"]), a = try t.photo("a.nef"); func now() throws -> Int { Stars.now(t.photos + "/a.nef", try t.lib.stars(photo: a)) }
        try cos(t, "a.nef", [stars: "2", "Status_Title": "Bled"]); #expect(try now() == 2); try t.lib.rate([a], 5); #expect(try now() == 5)
        let p = try t.writer().plan(); #expect(p[0].rated == "5 stars" && p[0].session == ["title"]); _ = try t.write(); #expect(try stars(t, "a.xmp") == "5"); #expect(try t.write().1.pathsWritten == 0)
        // Changed in the file by a catalog: neither FaceTag's stars nor the session's old ones come back.
        try t.put("a.xmp", Data(String(decoding: try t.read("a.xmp"), as: UTF8.self).replacingOccurrences(of: ">5<", with: ">1<").utf8)); #expect(try stars(t, "a.xmp") == "1" && now() == 1); #expect(try t.write().1.pathsWritten == 0)
        // Changed in the session: that is newer than both.
        try cos(t, "a.nef", [stars: "3", "Status_Title": "Bled"]); #expect(try now() == 3); _ = try t.write(); #expect(try stars(t, "a.xmp") == "3")
        // Written, and then set back elsewhere to what the file said before FaceTag: that is a change too.
        try t.lib.rate([a], 4); _ = try t.write(); #expect(try stars(t, "a.xmp") == "4"); try t.put("a.xmp", Data(String(decoding: try t.read("a.xmp"), as: UTF8.self).replacingOccurrences(of: ">4<", with: ">3<").utf8))
        #expect(try stars(t, "a.xmp") == "3" && now() == 3); #expect(try t.write().1.pathsWritten == 0)
        // Changed between the preview and the write.
        try t.lib.rate([a], 4); let w = try t.writer(), q = try w.plan(); try t.lib.rate([a], 1); #expect(w.write(q[0], run: 9).0 == .conflict); #expect(try stars(t, "a.xmp") == "3")
    }
    /// Stars not written yet are not lost when a folder is taken off the list or the photo gets another name.
    @Test func starsAreKept() throws {
        let t = try Rig(files: ["a.nef", "sub/other.nef"]), a = try t.photo("a.nef"); try t.db.run("UPDATE photo SET look=x'00'"); try t.lib.rate([a], 3); try t.lib.remove(root: try t.root)
        _ = try Scanner(db: t.db).list(t.photos); #expect(try t.lib.stars(photo: try t.photo("a.nef"))?.mine == 3)
        try FileManager.default.moveItem(atPath: t.photos + "/a.nef", toPath: t.photos + "/new.nef"); try t.db.run("UPDATE photo SET status='done'"); _ = try Scanner(db: t.db).list(t.photos); let n = try t.photo("new.nef"); #expect(try t.lib.stars(photo: n)?.mine == 3)
        try t.lib.clearNames(photo: n); #expect(try t.lib.stars(photo: n) == nil); try t.lib.undo(); #expect(try t.lib.stars(photo: n)?.mine == 3)
    }
    @Test func namesOnlyFileGetsThemLater() throws {
        let t = try Rig(); try t.lib.name([try t.face("a.nef")], "Ana"); _ = try t.write(); try cos(t, "a.nef", [stars: "4", tag: "4"])
        let p = try t.writer().plan(); #expect(p.count == 1 && p[0].status == .update && p[0].note == "From Capture One: 4 stars, green color tag" && p[0].added.isEmpty)
        let (_, r) = try t.write(); #expect(try r.updated == 1 && stars(t, "a.xmp") == "4"); #expect(try XMPEditor.read(t.read("a.xmp")).subject == ["Ana"])
    }
    /// Every field, with text that needs escaping, lands where Capture One itself puts it, and a second look finds nothing to do.
    @Test func everyFieldArrives() throws {
        var set = [stars: "5", tag: "7", words: "Flat Word||1,Place|Lake & Hill||0,People|Bo||2"], want: [String: [String]] = [:]
        for f in SessionField.all {
            switch f.kind { case .bag: set[f.key] = " two||1,one||0"; want[f.key] = ["one", "two"]
            case .seq: set[f.key] = "Zoë A & B,Creator"; want[f.key] = ["Zoë A & B", "Creator"]
            default: set[f.key] = f.key == "Getty_Personality" ? "P, Q||0" : "\(f.key) <é> & \"x\", y"; want[f.key] = [f.key == "Getty_Personality" ? "P, Q" : set[f.key]!] }
        }
        let t = try Rig(); try t.lib.name([try t.face("a.nef")], "Ana"); try cos(t, "a.nef", set); #expect(try CaptureOne.info(t.photos + "/a.nef")?.set.count == set.count); #expect(try t.write().1.created == 1)
        let d = try t.read("a.xmp")
        for f in SessionField.all { let p = try value(d, f.uri, XMPEditor.holder(f)); #expect(p[XMPEditor.slot(f, p)]?.components(separatedBy: XMPEditor.sep) == want[f.key], "\(f.key)") }
        #expect(try value(d, XMPEditor.xmp, "Label")[""] == "Purple" && value(d, SessionField.ps, "Urgency")[""] == "5" && value(d, XMPEditor.xmp, "Rating")[""] == "5")
        let x = try XMPEditor.read(d); #expect(x.subject == ["Ana", "Lake & Hill", "Flat Word", "Bo"] && x.hierarchy == ["People|Ana", "Place|Lake & Hill", "Flat Word", "People|Bo"] && x.person == ["Ana"])
        #expect(try t.write().1.updated == 1); #expect(try t.write().1.updated == 0)          // Bo, a People keyword, counts as a person from then on
        #expect(SessionField.all.count == 33 && Set(SessionField.all.map(\.key)).count == 33)
    }
    /// The user's own entry wins over an old one; what Capture One only read from a file fills gaps and no more.
    @Test func newestEntryWins() throws {
        for old in [doc("<xmp:Rating>2</xmp:Rating><ph:City>Old</ph:City><dc:title><rdf:Alt><rdf:li xml:lang=\"x-default\">Old</rdf:li><rdf:li xml:lang=\"sl\">Staro</rdf:li></rdf:Alt></dc:title>"), doc("", "xmp:Rating=\"2\" ph:City=\"Old\" dc:title=\"Old\"")] {
            let v = [stars: "4", "Image_City": "New", "Status_Title": "New"], m = try merge(old, SessionInfo(set: v)), d = m.data!
            #expect(m.session == ["4 stars instead of 2", "new title", "new city"]); #expect(try value(d, XMPEditor.xmp, "Rating") == ["": "4"] && value(d, SessionField.ps, "City") == ["": "New"])
            let title = try value(d, XMPEditor.dc, "title"); #expect(title == ["x-default": "New", "sl": "Staro"] || title == ["": "New"])
            #expect(try merge(old, SessionInfo(read: v)).session.isEmpty); #expect(try merge(old, SessionInfo(read: ["Image_State": "S"])).session == ["state"])
        }
        #expect(try merge(doc("<xmp:Rating>0</xmp:Rating>"), SessionInfo(read: [stars: "4"])).session.isEmpty)
    }
    /// Cleared in Capture One: taken out only where the sidecar has exactly what was cleared.
    @Test func clearedFieldsGo() throws {
        let old = doc("<xmp:Rating>3</xmp:Rating><xmp:Label>Red</xmp:Label><ph:Urgency>1</ph:Urgency><ph:City>Old</ph:City><c:CreatorContactInfo rdf:parseType=\"Resource\"><c:CiAdrCity>K</c:CiAdrCity><c:CiTelWork>1</c:CiTelWork></c:CreatorContactInfo>")
        let none = [stars: "0", tag: "0", "Image_City": "", "Contact_City": ""], m = try merge(old, SessionInfo(set: none, read: [stars: "3", tag: "1", "Image_City": "Old", "Contact_City": "K"]))
        #expect(m.session == ["0 stars instead of 3", "no color tag", "clears creator's city", "clears city"]); let d = m.data!
        #expect(try value(d, XMPEditor.xmp, "Rating")[""] == "0" && value(d, XMPEditor.xmp, "Label")[""] == "None" && value(d, SessionField.ps, "City").isEmpty && value(d, SessionField.core, "CreatorContactInfo") == ["CiTelWork": "1"])
        #expect(try merge(old, SessionInfo(set: none, read: [stars: "5", tag: "2", "Image_City": "Else"])).session.isEmpty); #expect(try merge(old, SessionInfo(set: none)).session.isEmpty)
    }
    /// A name taken away or changed in FaceTag does not come back through Capture One's keywords; other keywords and the user's own names stay.
    @Test func keywordsDoNotBringNamesBack() throws {
        let t = try Rig(); let f = try t.face("a.nef"); try t.lib.name([f], "Ana"); _ = try t.write(); try t.lib.name([f], "Bo"); try cos(t, "a.nef", [words: "People|Ana||0,People|Cy||1,Lake||2"])
        #expect(try t.write().1.updated == 1); let x = try XMPEditor.read(t.read("a.xmp")); #expect(Set(x.subject) == ["Bo", "Cy", "Lake"] && Set(x.hierarchy) == ["People|Bo", "People|Cy", "Lake"] && x.person == ["Bo"])
        try t.lib.name([f], "Di"); #expect(try t.write().1.updated == 1); #expect(try Set(XMPEditor.read(t.read("a.xmp")).subject) == ["Di", "Cy", "Lake"])        // only FaceTag's own name goes
    }
    @Test func doubtMeansNoWrite() throws {
        let t = try Rig(); try t.lib.name([try t.face("a.nef")], "Ana")
        for raw in ["not xml", "<IMG><VAR><AL><E K=\"Basic_Rating\" V=\"9\" /></AL></VAR></IMG>", "<IMG><VAR><AL><E K=\"Color_Tag_Index\" V=\"8\" /></AL></VAR></IMG>", "<OTHER/>"] { try cos(t, "a.nef", raw: raw); #expect(try t.writer().plan()[0].status == .conflict) }
        try cos(t, "a.nef", [stars: "3"]); let w = try t.writer(), p = try w.plan(); try cos(t, "a.nef", [stars: "3", "Status_Title": "new"])
        #expect(w.write(p[0], run: 1).0 == .conflict && !FileManager.default.fileExists(atPath: t.photos + "/a.xmp"))        // edited again after the preview
        #expect(throws: XMPConflict.self) { try merge(doc("<ph:City><rdf:Bag><rdf:li>A</rdf:li></rdf:Bag></ph:City>"), SessionInfo(set: ["Image_City": "B"])) }
        let two = try Rig(files: ["a.nef", "a.jpg"]), both = ["a.nef", "a.jpg"].map { two.photos + "/" + $0 }; try cos(two, "a.nef", [stars: "4"]); try cos(two, "a.jpg", [stars: "2"]); #expect(throws: XMPConflict.self) { try CaptureOne.info(both) }
        try cos(two, "a.jpg", [stars: "0", "Status_Title": "T", words: "Lake||0"]); #expect(try CaptureOne.info(both)?.set[stars] == "4"); #expect(try CaptureOne.info(both)?.set["Status_Title"] == "T")
    }
    /// The check after the merge notices anything beyond what was meant to change.
    @Test func checkCatchesStrayChanges() throws {
        let a = doc("<ph:City>Old</ph:City><ph:State>S</ph:State>"), k = SessionField.ps + "City"; var t = XMPEditor.Taken(); t.parts[k] = (SessionField.ps, "City", ["": "New"])
        func run(_ b: Data) throws { try XMPEditor.verify(a, b, managed: Managed(), now: Managed(), names: [], taken: t) }
        try run(doc("<ph:City>New</ph:City><ph:State>S</ph:State>")); #expect(throws: XMPConflict.self) { try run(doc("<ph:City>New</ph:City><ph:State>X</ph:State>")) }; #expect(throws: XMPConflict.self) { try run(doc("<ph:City>Odd</ph:City><ph:State>S</ph:State>")) }
    }
    /// No session in the folder: names only, whatever lies in a folder around it or beside it.
    @Test func withoutASessionOnlyNames() throws {
        let t = try Rig(files: ["a.nef", "b.nef"]); try t.lib.name([try t.face("a.nef")], "Ana"); #expect(try !t.writer().hasSession())
        let old = FileManager.default; for d in ["CaptureOne/Cache", "CaptureOne/Settings1690", "other/CaptureOne/Settings1690"] { try old.createDirectory(atPath: t.photos + "/" + d, withIntermediateDirectories: true) }
        try Data("<IMG><VAR><AL><E K=\"Basic_Rating\" V=\"5\" /></AL></VAR></IMG>".utf8).write(to: URL(fileURLWithPath: t.photos + "/other/CaptureOne/Settings1690/a.nef.cos"))
        #expect(try !t.writer().hasSession()); let p = try t.writer().plan(); #expect(p.count == 1 && p[0].note.isEmpty && p[0].session.isEmpty)
        _ = try t.write(); let d = try XMPEditor.parse(t.read("a.xmp")).1; #expect(Set(d.flatMap(XMPEditor.kids).map { $0.localName ?? "" }) == ["subject", "hierarchicalSubject", "PersonInImage", "Regions"])
        try cos(t, "b.nef", [stars: "4"]); #expect(try t.writer().hasSession()); #expect(try t.writer().plan().first { $0.sidecar == "b.xmp" }?.session == ["4 stars"])
    }
    /// A big photo without a picture inside is developed once. Its copy is beside no photo, follows the file, and JPEGs get none.
    @Test func bigPhotosAreDevelopedOnce() throws {
        let fm = FileManager.default, dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString), cache = dir.appendingPathComponent("cache"), photos = dir.appendingPathComponent("photos"); defer { try? fm.removeItem(at: dir) }
        try fm.createDirectory(at: photos, withIntermediateDirectories: true)
        func jpeg() throws -> URL {
            let c = CGContext(data: nil, width: 4000, height: 2500, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!, u = photos.appendingPathComponent("b.jpg")
            let d = CGImageDestinationCreateWithURL(u as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!; CGImageDestinationAddImage(d, c.makeImage()!, nil); #expect(CGImageDestinationFinalize(d)); return u }
        /// Like a panorama from Capture One: a 160-pixel picture first, then the photo itself, developed but in linear light.
        func dng(_ level: UInt16) throws -> URL {
            let W = 3600, H = 2400; var o = Data("II".utf8), late: [(Int, Data)] = []
            func n16(_ v: Int) -> Data { withUnsafeBytes(of: UInt16(v).littleEndian) { Data($0) } }; func n32(_ v: Int) -> Data { withUnsafeBytes(of: UInt32(v).littleEndian) { Data($0) } }
            func ifd(_ e: [(tag: Int, type: Int, count: Int, value: Data)]) { o += n16(e.count); for x in e { o += n16(x.tag) + n16(x.type) + n32(x.count); if x.value.count > 4 { late.append((o.count, x.value)); o += n32(0) } else { o += x.value + Data(count: 4 - x.value.count) } }; o += n32(0) }
            func s(_ t: Int, _ v: Int...) -> (tag: Int, type: Int, count: Int, value: Data) { (t, 3, v.count, v.reduce(Data()) { $0 + n16($1) }) }; func l(_ t: Int, _ v: Int) -> (tag: Int, type: Int, count: Int, value: Data) { (t, 4, 1, n32(v)) }
            func r(_ t: Int, _ signed: Bool, _ v: [Int]) -> (tag: Int, type: Int, count: Int, value: Data) { (t, signed ? 10 : 5, v.count, v.reduce(Data()) { $0 + withUnsafeBytes(of: Int32($1).littleEndian) { Data($0) } + n32(10000) }) }
            let sub = 1000, small = 3000, big = small + 160 * 120 * 3; o += n16(42) + n32(8)
            ifd([l(254, 1), l(256, 160), l(257, 120), s(258, 8, 8, 8), s(259, 1), s(262, 2), (271, 2, 5, Data("Test\0".utf8)), (272, 2, 5, Data("Pano\0".utf8)), l(273, small), s(274, 1), s(277, 3), l(278, 120), l(279, 160 * 120 * 3), s(284, 1), l(330, sub),
                 (50706, 1, 4, Data([1, 4, 0, 0])), (50708, 2, 5, Data("Test\0".utf8)), r(50721, true, [4124, 3576, 1805, 2126, 7152, 722, 193, 1192, 9505].map { $0 }), r(50728, false, [10000, 10000, 10000]), s(50778, 21)])
            var at = o.count; for (p, d) in late { o.replaceSubrange(p..<p + 4, with: n32(at)); o += d; at += d.count }; late = []; #expect(at <= sub); o += Data(count: sub - o.count)
            ifd([l(254, 0), l(256, W), l(257, H), s(258, 16, 16, 16), s(259, 1), s(262, 34892), l(273, big), s(277, 3), l(278, H), l(279, W * H * 6), s(284, 1)])
            at = o.count; for (p, d) in late { o.replaceSubrange(p..<p + 4, with: n32(at)); o += d; at += d.count }; o += Data(count: small - o.count) + Data(count: 160 * 120 * 3)
            o += [UInt16](repeating: level, count: W * H * 3).withUnsafeBytes { Data($0) }
            let u = photos.appendingPathComponent("a.dng"); try o.write(to: u); return u }
        func copies() -> [URL] { (try? fm.contentsOfDirectory(at: cache, includingPropertiesForKeys: nil)) ?? [] }
        let t = try dng(1000), j = try jpeg()
        #expect(try Detector.preview(t, maxPixel: 400, cache: cache).width == 400); try #require(copies().count == 1); let first = copies()[0]
        #expect(try Detector.preview(first, maxPixel: 9999).width == 2048)
        #expect(try Detector.preview(t, maxPixel: 2100, cache: cache).width == 2100); #expect(copies().count == 1)        // too large for the copy
        // The second time the copy is used and not written again.
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 0)], ofItemAtPath: first.path); _ = try Detector.preview(t, maxPixel: 400, cache: cache)
        #expect(try fm.attributesOfItem(atPath: first.path)[.modificationDate] as? Date == Date(timeIntervalSince1970: 0))
        _ = try dng(60000); #expect(Detector.look(try Detector.preview(t, maxPixel: 400, cache: cache))[0] > 150); #expect(copies().count == 2)
        _ = try Detector.preview(j, maxPixel: 400, cache: cache); #expect(copies().count == 2)
        #expect(try fm.contentsOfDirectory(atPath: photos.path).sorted() == ["a.dng", "b.jpg"])
        for n in 0..<Detector.copies { try Data().write(to: cache.appendingPathComponent("old\(n).jpg")) }; _ = try dng(20000); _ = try Detector.preview(t, maxPixel: 400, cache: cache); #expect(copies().count == Detector.copies)
    }
    /// Acknowledged photos stay quiet and left out; only other ones that move warn again. One that is put back is there again.
    @Test func movedPhotosAcknowledged() throws {
        let t = try Rig(files: ["a.nef", "b.nef", "c.nef"]), fm = FileManager.default; func move(_ a: String, _ b: String) throws { try fm.moveItem(atPath: t.photos + "/" + a, toPath: t.photos + "/" + b) }
        try move("a.nef", "a.away"); #expect(try t.lib.look(t.root) == (1, true)); try t.lib.acknowledge(root: t.root.id)
        #expect(try t.lib.look(t.root) == (0, false)); #expect(try t.lib.roots()[0].photos == 2)
        try move("b.nef", "b.away"); #expect(try t.lib.look(t.root) == (1, true)); #expect(try t.lib.roots()[0].photos == 1)
        try move("a.away", "a.nef"); #expect(try t.lib.look(t.root) == (1, true)); #expect(try t.lib.roots()[0].photos == 2)
        try move("a.nef", "a.away"); #expect(try t.lib.look(t.root) == (2, true))       // moved once more: that is news
    }
    /// The preview in plain words: what is there, what is new, what it said before, and what is left alone.
    @Test func previewIsReadable() throws {
        let old = doc("<xmp:Rating>2</xmp:Rating><xmp:CreatorTool>N</xmp:CreatorTool><ph:City>Bled</ph:City>")
        let m = try merge(old, SessionInfo(set: [stars: "4", tag: "4", words: "Place|Lake||0,Flat||1", "Image_City": "", "Contact_Creator": "A,B"], read: ["Image_City": "Bled"])), r = try XMPEditor.compare(old, m.data!)
        #expect(r.lines == [.init(label: "People", value: "Ana", was: ""), .init(label: "Stars", value: "★★★★", was: "★★"), .init(label: "Color tag", value: "Green", was: ""), .init(label: "Keywords", value: "Place > Lake, Flat", was: ""), .init(label: "Creator", value: "A, B", was: ""), .init(label: "City", value: "", was: "Bled")])
        #expect(r.other == ["CreatorTool"]); #expect(try XMPEditor.compare(m.data!, m.data!).lines.allSatisfy { $0.was == nil }); #expect(try XMPEditor.compare(nil, m.data!).lines.count == 5)
    }
    @Test func newestSettingsCount() throws {
        let t = try Rig(); try cos(t, "a.nef", [stars: "1"], folder: "Settings1500"); try cos(t, "a.nef", [stars: "5"]); let d = t.photos + "/CaptureOne/", f = t.photos + "/a.nef"
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -900)], ofItemAtPath: d + "Settings1500/a.nef.cos"); #expect(try CaptureOne.info(f)?.value(stars) == "5")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -1800)], ofItemAtPath: d + "Settings1690/a.nef.cos"); #expect(try CaptureOne.info(f)?.value(stars) == "1")
    }
}

/// Photos moved or deleted outside FaceTag are left out, and the work goes on with the others.
@Suite struct MovedPhotosTests {
    @Test func goesOnWithTheRest() throws {
        let t = try Rig(files: ["a.nef", "b.nef", "c.nef"]), fm = FileManager.default; for f in ["a", "b"] { try t.lib.name([try t.face(f + ".nef")], "Ana") }
        func look() throws -> (gone: Int, changed: Bool) { try t.lib.look(try t.root) }
        #expect(try look() == (0, false)); try fm.createDirectory(atPath: t.photos + "/sub", withIntermediateDirectories: true); try fm.moveItem(atPath: t.photos + "/a.nef", toPath: t.photos + "/sub/a.nef")
        #expect(try look() == (1, true) && look() == (1, false)); #expect(try t.lib.roots()[0].photos == 2)
        let p = try t.writer().plan(); #expect(p.map(\.sidecar) == ["b.xmp"] && p[0].status == .create)             // no conflict for the one that moved
        #expect(try t.write().1.created == 1 && !fm.fileExists(atPath: t.photos + "/a.xmp"))
        try fm.moveItem(atPath: t.photos + "/sub/a.nef", toPath: t.photos + "/a.nef"); #expect(try look() == (0, true)); #expect(try t.writer().plan().map(\.sidecar) == ["a.xmp", "b.xmp"])       // back, with its name
    }
    @Test func unreachableIsNotMoved() throws {
        let t = try Rig(files: ["a.nef", "b.nef"]), fm = FileManager.default, r = try t.root, away = t.photos + "-away"
        try fm.moveItem(atPath: t.photos, toPath: away); #expect(try t.lib.look(r) == (0, false))
        try fm.createDirectory(atPath: t.photos, withIntermediateDirectories: true); #expect(try t.lib.look(r) == (0, false)); #expect(try t.db.int("SELECT count(*) FROM photo WHERE missing=0") == 2)        // an empty mount point
        try fm.removeItem(atPath: t.photos); try fm.moveItem(atPath: away, toPath: t.photos)
    }
    /// Another picture under the old name is for the next scan to judge. The scan settles what moved, and says so once.
    @Test func scanSettlesIt() throws {
        let t = try Rig(files: ["a.nef", "b.nef"]), fm = FileManager.default, f = t.photos + "/a.nef"; try fm.moveItem(atPath: f, toPath: t.photos + "/z.nef"); #expect(try t.lib.look(t.root) == (1, true))
        try Data("another picture".utf8).write(to: URL(fileURLWithPath: f)); #expect(try t.lib.look(t.root) == (1, false)); try fm.removeItem(atPath: f)
        let l = try Scanner(db: t.db).list(t.photos).1; #expect(l.gone == 1 && l.added == 1); #expect(try t.lib.look(t.root) == (0, false)); #expect(try Scanner(db: t.db).list(t.photos).1.gone == 0)
        try fm.moveItem(atPath: t.photos + "/z.nef", toPath: f); #expect(try Scanner(db: t.db).list(t.photos).1.added == 0 && t.db.int("SELECT missing FROM photo WHERE rel_path='a.nef'") == 0)
    }
}

/// The .xmp files say who is in a photo; the database only fills in what they cannot say.
@Suite struct FromSidecarTests {
    private let r = ReplacedPhotoTests()
    private func box(_ n: String, _ x: Double, _ o: Int = 1, w: Double = 0.1) -> NamedRegion { NamedRegion(name: n, upright: CGRect(x: x, y: 0.5, width: w, height: 0.2), orientation: o) }
    private func put(_ t: Rig, _ f: String, _ names: [String], _ b: [NamedRegion] = [], pets: Set<String> = []) throws {
        var g = tags(names, b); g.pets = pets; try (try XMPEditor.merge(nil, managed: Managed(), tags: g).data ?? Data(XMPEditor.empty.utf8)).write(to: URL(fileURLWithPath: t.photos + "/" + f))
    }
    private func names(_ t: Rig, _ p: Int64) throws -> [String] { try t.lib.faces(photo: p).map { $0.name ?? "-" } }
    private func take(_ t: Rig) throws -> Int { try Scanner(db: t.db).readSidecars(root: try t.root.id) }

    @Test func namesComeFromTheFile() throws {
        let t = try Rig(), p = try t.photo("a.nef"), a = try t.face("a.nef", 0.1), b = try t.face("a.nef", 0.4), before = { try t.inventory() }
        try put(t, "a.xmp", ["Ana", "Ben", "Cid"], [box("Ana", 0.11), box("Ben", 0.8)]); let was = try before()
        #expect(try take(t) == 3); #expect(try names(t, p) == ["Ana", "-", "Ben"]); #expect(try t.lib.photoTags(p).map(\.1) == ["Cid"])
        #expect(try t.lib.face(a)?.confirmed == true && t.lib.face(b)?.confirmed == false); #expect(try before() == was)
        #expect(try take(t) == 0); #expect(try t.write().1.pathsWritten == 0)                      // the file is right already
    }
    @Test(arguments: 1...8) func boxesTurnBack(o: Int) {
        let b = CGRect(x: 0.1, y: 0.6, width: 0.2, height: 0.3), u = NamedRegion(name: "A", upright: b, orientation: o).upright(orientation: o)
        #expect(abs(u.minX - b.minX) < 1e-4 && abs(u.minY - b.minY) < 1e-4 && abs(u.width - b.width) < 1e-4 && abs(u.height - b.height) < 1e-4)
    }
    /// Changed elsewhere: the file counts. Changed in FaceTag and not written yet: that stays, however often it is scanned.
    @Test func fileWinsWhenItChanged() throws {
        let t = try Rig(), p = try t.photo("a.nef"), a = try t.face("a.nef", 0.1); try t.lib.name([a], "Ana"); _ = try t.write(); try put(t, "a.xmp", ["Ben"], [box("Ben", 0.1)])
        #expect(try take(t) == 1); #expect(try names(t, p) == ["Ben"]); try put(t, "a.xmp", ["Ben", "Dan"], [box("Ben", 0.1)]); #expect(try take(t) == 1); #expect(try t.lib.photoTags(p).map(\.1) == ["Dan"])
        try t.lib.name([a], "Cid"); #expect(try take(t) == 0); #expect(try names(t, p) == ["Cid"])          // given here and not written yet
    }
    /// A face named here that the file calls something else: the file follows.
    @Test func aCorrectionMadeHereIsFollowed() throws {
        let t = try Rig(), a = try t.face("a.nef", 0.1); try t.lib.name([a], "Ana"); try put(t, "a.xmp", ["Ben", "beach"], [box("Ben", 0.1)])
        #expect(try t.writer().plan().map(\.status) == [.update]); #expect(try t.write().1.updated == 1)
        let x = try XMPEditor.read(t.read("a.xmp")); #expect(x.subject == ["beach", "Ana"] && x.regions.map(\.name) == ["Ana"] && x.person.sorted() == ["Ana", "beach"])
    }
    /// The one the box named is elsewhere in the photo: the box moves there, the name stays.
    @Test func aBoxOnTheWrongFaceMoves() throws {
        let t = try Rig(), a = try t.face("a.nef", 0.1), b = try t.face("a.nef", 0.6); try t.lib.name([a], "Ana"); try t.lib.name([b], "Ben"); try put(t, "a.xmp", ["Ben"], [box("Ben", 0.1)])
        #expect(try t.write().1.updated == 1); let x = try XMPEditor.read(t.read("a.xmp")); #expect(x.subject.sorted() == ["Ana", "Ben"] && x.regions.map(\.name).sorted() == ["Ana", "Ben"])
    }
    @Test func ownOldNamesStayAway() throws {
        let t = try Rig(), p = try t.photo("a.nef"), a = try t.face("a.nef", 0.1); try t.lib.name([a], "Jonh"); _ = try t.write()
        try t.lib.rename(person: try t.lib.people()[0].id, to: "John"); let u = URL(fileURLWithPath: t.photos + "/a.xmp")
        try Data(String(decoding: try Data(contentsOf: u), as: UTF8.self).replacingOccurrences(of: "</x:xmpmeta>", with: "<!-- x --></x:xmpmeta>").utf8).write(to: u)
        #expect(try take(t) == 0); #expect(try names(t, p) == ["John"]); #expect(try t.lib.people().map(\.name) == ["John"] && t.lib.photoTags(p).isEmpty)
    }
    /// A scan reads a file that is being written this very moment, and the user has already changed the name again.
    @Test func scanKnowsAFileBeingWritten() throws {
        let t = try Rig(), p = try t.photo("a.nef"), a = try t.face("a.nef", 0.1); try t.lib.name([a], "Ana"); let w = try t.writer(); w.hook = { if $0 == "renamed" { try t.lib.name([a], "Eva"); #expect(try self.take(t) == 0) } }
        #expect(w.write(try w.plan()[0], run: 1).0 == .create); #expect(try names(t, p) == ["Eva"]); #expect(try take(t) == 0); #expect(try names(t, p) == ["Eva"])
    }
    /// The button in Write Names: box and name go, one undo brings both back, and the file follows at the next write.
    @Test func personIsTakenOffAPhoto() throws {
        let t = try Rig(), p = try t.photo("a.nef"), a = try t.face("a.nef", 0.1), b = try t.face("a.nef", 0.5), c = try t.face("c.nef"); try t.lib.name([a, c], "Ana"); try t.lib.name([b], "Ben"); try t.lib.tag(photos: [p], name: "Ana"); _ = try t.write()
        let ana = try #require(try t.lib.face(a)?.person); try t.lib.remove(person: ana, photo: p)
        #expect(try names(t, p) == ["Ben"] && t.lib.photoTags(p).isEmpty); #expect(try t.lib.face(c)?.name == "Ana"); #expect(try t.writer().plan().first { $0.sidecar == "a.xmp" }?.removed == ["Ana"])
        try t.lib.undo(); #expect(try names(t, p) == ["Ana", "Ben"] && t.lib.photoTags(p).map(\.1) == ["Ana"])
        try t.lib.remove(person: ana, photo: p); _ = try t.write(); #expect(try XMPEditor.read(t.read("a.xmp")).person == ["Ben"]); #expect(try take(t) == 0); #expect(try names(t, p) == ["Ben"])
    }
    /// Remove All Tags: every name in one folder, back with one undo, and out of the files at the next write.
    @Test func allNamesAreTakenOff() throws {
        let t = try Rig(), p = try t.photo("a.nef"), a = try t.face("a.nef", 0.1), b = try t.face("a.nef", 0.5), c = try t.face("c.nef"), d = try t.face("sub/b.nef"), x = try t.face("sub/b.nef", 0.1); try t.lib.name([a, c], "Ana"); try t.lib.name([b], "Ben"); try t.lib.tag(photos: [p], name: "Cy"); try t.lib.ignore([x]); try t.lib.rate([p], 4); _ = try t.write()
        try t.lib.name([d], "Eva"); try t.db.run("UPDATE photo SET held=1 WHERE rel_path='sub/b.nef'"); let files = try t.inventory(), root = try t.root.id
        #expect(try t.lib.named(root: root) == (4, 2, 0, 0, 1)); try t.lib.clear(root: root)
        #expect(try names(t, p) == ["-", "-"] && t.lib.photoTags(p).isEmpty && t.lib.face(c)?.name == nil); #expect(try t.lib.face(d)?.name == "Eva" && t.lib.face(x)?.ignored == true); #expect(Stars.now(t.photos + "/a.nef", try t.lib.stars(photo: p)) == 4); #expect(try t.inventory() == files)
        #expect(try Set(t.lib.groups().map(\.cover)).isSuperset(of: [a, b, c])); #expect(try t.writer().plan().first { $0.sidecar == "a.xmp" }?.removed.sorted() == ["Ana", "Ben", "Cy"])
        #expect(try take(t) == 0); #expect(try names(t, p) == ["-", "-"])
        try t.db.run("DELETE FROM face WHERE id=?", [.int(a)]); let again = try t.face("a.nef", 0.1); try t.lib.undo()        // read again before the undo
        #expect(try names(t, p) == ["Ana", "Ben"] && t.lib.photoTags(p).map(\.1) == ["Cy"] && t.lib.face(c)?.name == "Ana"); #expect(try t.lib.face(again) == nil); #expect(try t.db.int("SELECT sum(cleared) FROM photo") == 0)
        try t.lib.clear(root: root); _ = try t.write(); for f in ["a.xmp", "c.xmp"] { let x = try? XMPEditor.read(t.read(f)); #expect((x?.person ?? []).isEmpty && (x?.regions ?? []).isEmpty) }; #expect(try take(t) == 0 && t.lib.named(root: root).names == 0)
    }
    /// A clean slate: ignored, deleted, rejected and split faces are ordinary unnamed faces again, and one undo brings every decision back.
    @Test func ignoredAndDeletedFacesComeBack() throws {
        let t = try Rig(), p = try t.photo("a.nef"), f = try [0.0, 0.15, 0.3, 0.45, 0.6].map { try t.face("a.nef", $0) }, c = try t.face("c.nef"), root = try t.root.id
        try t.lib.name([f[0]], "Ana"); try t.lib.ignore([f[1]]); try t.lib.delete([f[2]]); try t.lib.reject([f[3]], person: try #require(try t.lib.face(f[0])?.person)); try t.lib.useAsExample([f[0]], false); try t.lib.merge(groups: [try t.db.int("SELECT cluster_id FROM face WHERE id=?", [.int(f[3])])])
        let drawn = try t.lib.addFace(photo: p, box: CGRect(x: 0.8, y: 0.1, width: 0.1, height: 0.1), name: "Dan"), kept = try t.lib.addFace(photo: p, box: CGRect(x: 0.8, y: 0.7, width: 0.1, height: 0.1), name: "Eva"); try t.lib.delete([drawn])
        func all() throws -> [String] { try t.db.run("SELECT id||'/'||coalesce(person_id,'')||confirmed||ignored||locked||manual||exemplar||'/'||coalesce(cluster_id,'') FROM face ORDER BY id").map { $0[0].s } + t.db.run("SELECT face_id||'-'||person_id FROM face_rejection ORDER BY 1").map { $0[0].s } }
        let was = try all(); #expect(try t.lib.named(root: root) == (2, 1, 1, 2, 0)); try t.lib.clear(root: root)
        #expect(try t.lib.faces(photo: p).map(\.id).sorted() == f + [kept]); #expect(try names(t, p) == Array(repeating: "-", count: 6)); #expect(try t.lib.ignored().isEmpty && t.lib.face(drawn) == nil && t.lib.face(c) != nil)
        #expect(try t.db.int("SELECT count(*) FROM face WHERE confirmed=1 OR ignored<>0 OR locked=1 OR exemplar=0") == 0 && t.db.int("SELECT count(*) FROM face_rejection") == 0); #expect(try t.lib.named(root: root) == (0, 0, 0, 0, 0))
        try t.lib.undo(); #expect(try all() == was)
    }
    /// The same photos were named in an older folder, and FaceTag's own files still have the names. Neither brings them back, also after the folder is removed, added again or copied.
    @Test func namesTakenOffStayOff() throws {
        let t = try Rig(files: ["in/a.nef"]), s = Scanner(db: t.db), to = t.base.path + "/copy"; try FileManager.default.copyItem(atPath: t.photos, toPath: to)
        let old = try t.photo("in/a.nef"), id = try s.list(to).0, p = try t.db.int("SELECT id FROM photo WHERE root_id=?", [.int(id)])
        for q in [old, p] { try s.replaceFaces(photo: q, [r.found(0.05), r.found(0.5)], [r.vec(1), r.vec(2)], look: r.one) }; try t.db.run("UPDATE photo SET status='done',width=6000,height=4000")
        for q in [old, p] { try t.lib.name([try t.lib.faces(photo: q)[0].id], "Ana") }
        let there = try #require(try t.lib.roots().first { $0.id == id }), w = SidecarWriter(db: t.db, root: there); #expect(w.write(try w.plan()[0], run: 1).0 == .create)
        try t.lib.clear(root: id); func off(_ q: Int64) throws -> Bool { try names(t, q) == ["-", "-"] }
        #expect(try s.catchUp(root: id) == 0 && s.readSidecars(root: id) == 0); #expect(try off(p)); #expect(try names(t, old) == ["Ana", "-"])
        try t.lib.remove(root: there); _ = try s.list(to); try s.replaceFaces(photo: p, [r.found(0.05), r.found(0.5)], [r.vec(1), r.vec(2)], look: r.one); #expect(try s.catchUp(root: id) == 0 && s.readSidecars(root: id) == 0); #expect(try off(p))
        try FileManager.default.copyItem(atPath: to, toPath: to + "2"); let two = try s.list(to + "2").0, q = try t.db.int("SELECT id FROM photo WHERE root_id=?", [.int(two)])
        try s.replaceFaces(photo: q, [r.found(0.05), r.found(0.5)], [r.vec(1), r.vec(2)], look: r.one); try t.db.run("UPDATE photo SET status='done',width=6000,height=4000"); #expect(try s.catchUp(root: two) == 0 && s.readSidecars(root: two) == 0); #expect(try off(q))
        // The copy was never written as this folder. Its file still loses the names, also after another program saved it, but not what others put in.
        let copy = try #require(try t.lib.roots().first { $0.id == two }), side = to + "2/in/a.xmp"; #expect(try SidecarWriter(db: t.db, root: copy).plan().map(\.removed) == [["Ana"]])
        try Data(String(decoding: try Data(contentsOf: URL(fileURLWithPath: side)), as: UTF8.self).replacing("<rdf:li>Ana</rdf:li>", with: "<rdf:li>Ana</rdf:li><rdf:li>beach</rdf:li>", maxReplacements: 1).utf8).write(to: URL(fileURLWithPath: side))
        let cw = SidecarWriter(db: t.db, root: copy), item = try #require(try cw.plan().first); #expect(item.status == .update); #expect(cw.write(item, run: 2).0 == .update); let left = try XMPEditor.read(Data(contentsOf: URL(fileURLWithPath: side)))
        #expect(left.subject.contains("beach") && !left.subject.contains("Ana") && !left.person.contains("Ana") && left.regions.isEmpty && !left.hierarchy.contains("People|Ana")); #expect(try cw.plan().isEmpty)
        try t.lib.name([try t.lib.faces(photo: p)[1].id], "Eva"); #expect(try s.catchUp(root: id) == 0); #expect(try names(t, p) == ["-", "Eva"])        // named afresh
    }
    /// Sections of 5, none, 2 and 7, in rows of 3.
    @Test func arrowKeysCrossSections() {
        let s = [5, 0, 2, 7]; func go(_ i: Int, _ x: Int, _ y: Int) -> Int { Placing.step(s, across: 3, from: i, right: x, down: y) }
        #expect(go(4, 1, 0) == 5 && go(5, -1, 0) == 4 && go(0, -1, 0) == 0 && go(13, 1, 0) == 13)
        #expect(go(0, 0, 1) == 3 && go(2, 0, 1) == 4 && go(4, 0, 1) == 6 && go(3, 0, 1) == 5 && go(6, 0, 1) == 8 && go(13, 0, 1) == 13)        // a short last row, and past the empty section
        #expect(go(8, 0, -1) == 6 && go(9, 0, -1) == 6 && go(6, 0, -1) == 4 && go(5, 0, -1) == 3 && go(3, 0, -1) == 0 && go(1, 0, -1) == 1)
        #expect(Placing.step([], across: 3, from: 0, right: 1, down: 0) == 0)
    }
    @Test func photosWithoutAnyone() throws {
        let t = try Rig(files: ["a.nef", "b.nef", "c.nef", "d.nef", "e.nef", "f.nef"]); func left() throws -> [String] { try t.lib.photos().filter(\.nobody).map(\.file) }
        let a = try t.face("a.nef"); try t.lib.ignore([try t.face("b.nef")]); try t.lib.tag(photos: [try t.photo("c.nef")], name: "Ana"); try t.db.run("UPDATE photo SET status='pending' WHERE rel_path='d.nef'"); try t.db.run("UPDATE photo SET held=1 WHERE rel_path='f.nef'")
        #expect(try left() == ["e.nef"]); try t.lib.delete([a]); #expect(try left() == ["a.nef", "e.nef"])
    }
    @Test func ignoredFacesAndMissingFilesStay() throws {
        let t = try Rig(), p = try t.photo("a.nef"), a = try t.face("a.nef", 0.1), b = try t.face("a.nef", 0.5); try t.lib.name([a], "Ana"); try t.lib.ignore([b]); _ = try t.write()
        #expect(try take(t) == 0); try FileManager.default.removeItem(atPath: t.photos + "/a.xmp"); #expect(try take(t) == 0)
        try put(t, "a.xmp", []); #expect(try take(t) == 0); #expect(try names(t, p) == ["-", "-"]); #expect(try t.lib.ignored().map(\.id) == [b])          // a name gone from the file was deleted there
    }
    /// A photo and its .xmp file renamed and moved: a new database would know the names too.
    @Test func namesTravelWithTheFile() throws {
        let t = try Rig(files: ["a.nef"]), a = try t.face("a.nef", 0.1); try t.lib.name([a], "Ana"); _ = try t.write(); let o = try Rig(files: ["x.nef"])
        try FileManager.default.createDirectory(atPath: o.photos + "/n", withIntermediateDirectories: true); for e in ["nef", "xmp"] { try FileManager.default.moveItem(atPath: t.photos + "/a." + e, toPath: o.photos + "/n/new." + e) }
        let s = Scanner(db: o.db), id = try s.list(o.photos).0; try o.db.run("UPDATE photo SET status='done',width=6000,height=4000"); #expect(try s.readSidecars(root: id) == 1); #expect(try names(o, try o.photo("n/new.nef")) == ["Ana"])
    }
    /// Renamed without an .xmp file: found by size and time, but only if no other photo could be meant and the old one is gone.
    @Test func renamedPhotoIsRecognised() throws {
        let t = try Rig(files: ["a.nef", "sub/other.nef"]), p = try t.photo("a.nef"), s = Scanner(db: t.db); try s.replaceFaces(photo: p, [r.found(0.1)], [r.vec(1)], look: r.one); try t.lib.name([try t.lib.faces(photo: p)[0].id], "Ana")
        try FileManager.default.copyItem(atPath: t.photos + "/a.nef", toPath: t.photos + "/copy.nef"); #expect(try s.list(t.photos).1.recognised == 0)
        try FileManager.default.removeItem(atPath: t.photos + "/copy.nef"); try FileManager.default.moveItem(atPath: t.photos + "/a.nef", toPath: t.photos + "/sub/b.nef")
        #expect(try s.list(t.photos).1.recognised == 1); #expect(try names(t, try t.photo("sub/b.nef")) == ["Ana"])
    }
    @Test func refusesNamesThatCannotBe() throws {
        let t = try Rig(), p = try t.photo("a.nef"); try put(t, "a.xmp", ["Smith, Jo", "Rex"], pets: ["Rex"]); #expect(try take(t) == 0); #expect(try t.lib.photoTags(p).isEmpty && t.lib.people().isEmpty)
        let q = try t.photo("c.nef"); try t.db.run("UPDATE photo SET held=1 WHERE id=?", [.int(q)]); try put(t, "c.xmp", ["Ana"]); #expect(try take(t) == 0)
    }
}
