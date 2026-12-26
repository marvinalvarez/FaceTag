import Foundation
import Testing
@testable import FaceTagCore

/// A name keyword deleted in another program stays deleted.
@Suite struct DeletedTests {
    /// Takes a name out of the keywords as another program would: face boxes and people shown stay as they are.
    private func delete(_ t: Rig, _ f: String, _ name: String) throws {
        let (doc, d) = try XMPEditor.parse(try t.read(f))
        for (p, uri) in [("subject", XMPEditor.dc), ("hierarchicalSubject", XMPEditor.lr)] {
            guard let e = try XMPEditor.property(d, p, uri) else { continue }
            for li in XMPEditor.kids(try XMPEditor.bag(e)) where li.stringValue == name || li.stringValue == "People|" + name { li.detach() }
        }
        try doc.xmlData(options: [.nodePreserveAll]).write(to: URL(fileURLWithPath: t.photos + "/" + f))
    }
    private func all(_ t: Rig, _ f: String) throws -> [String] { let x = try XMPEditor.read(try t.read(f)); return x.subject + x.hierarchy + x.person + x.regions.map(\.name) }
    private func tagged(_ t: Rig, _ f: String) throws -> Int { Int(try t.db.int("SELECT count(*) FROM face WHERE confirmed=1 AND photo_id=?", [.int(try t.photo(f))])) + (try t.lib.photoTags(try t.photo(f)).count) }
    private func written() throws -> Rig { let t = try Rig(files: ["a.nef"]); try t.lib.name([try t.face("a.nef")], "Ana"); _ = try t.write(); return t }

    @Test func aDeletedKeywordStaysDeleted() throws {
        let t = try written()
        try delete(t, "a.xmp", "Ana")
        let p = try t.writer().plan(); #expect(p.map(\.status) == [.update]); #expect(p.first?.note == "Deleted in another app: Ana")
        #expect(try t.writer().plan().map(\.status) == [.update])          // the same when previewed again
        _ = try t.write(); #expect(try all(t, "a.xmp").isEmpty); #expect(try tagged(t, "a.nef") == 0)
        #expect(try t.writer().plan().isEmpty)
    }
    @Test func putBackElsewhereItStays() throws {
        let t = try written(), with = try t.read("a.xmp"); try delete(t, "a.xmp", "Ana"); _ = try Scanner(db: t.db).readSidecars(root: try t.root.id)
        try with.write(to: URL(fileURLWithPath: t.photos + "/a.xmp")); #expect(try t.writer().plan().map(\.status) == [.unchanged]); #expect(try tagged(t, "a.nef") == 1)
    }
    @Test func theSameAfterAScan() throws {
        let t = try written(); try delete(t, "a.xmp", "Ana"); _ = try Scanner(db: t.db).readSidecars(root: try t.root.id); #expect(try tagged(t, "a.nef") == 0)
        _ = try t.write(); #expect(try all(t, "a.xmp").isEmpty)
    }
    @Test func namedAgainInFaceTagItIsWritten() throws {
        let t = try written(); try delete(t, "a.xmp", "Ana"); _ = try t.write(); try t.lib.tag(photos: [try t.photo("a.nef")], name: "Ana"); _ = try t.write()
        #expect(try all(t, "a.xmp").contains("Ana")); #expect(try tagged(t, "a.nef") == 1)
    }
    @Test func aNameNotYetWrittenStays() throws {
        let t = try written(); try t.lib.name([try t.face("a.nef", 0.7)], "Ben"); try delete(t, "a.xmp", "Ana"); _ = try t.write()
        #expect(try all(t, "a.xmp").contains("Ben")); #expect(try !all(t, "a.xmp").contains("Ana")); #expect(try tagged(t, "a.nef") == 1)
    }
    @Test func theOtherPhotoOfAPairDoesNotHandItBack() throws {
        let t = try Rig(files: ["a.nef", "a.jpg"]); try t.lib.name([try t.face("a.nef")], "Ana"); _ = try t.write()
        try delete(t, "a.jpg.xmp", "Ana"); _ = try t.write(); _ = try t.write()
        #expect(try all(t, "a.jpg.xmp").isEmpty); #expect(try all(t, "a.xmp").contains("Ana"))
    }
}
