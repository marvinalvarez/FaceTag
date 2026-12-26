import Foundation
import Testing
@testable import FaceTagCore

/// Undo on the Review XMPs page: FaceTag forgets what it was going to change in a file.
@Suite struct DiscardTests {
    private func names(_ t: Rig) throws -> [String] { try t.lib.faces(photo: try t.photo("a.nef")).filter(\.confirmed).compactMap(\.name).sorted() }
    private func pending(_ t: Rig) throws -> [SidecarWriter.Item] { try t.writer().plan().filter { $0.status == .update || $0.status == .create } }
    private func discard(_ t: Rig) throws { try t.lib.discard(try pending(t), root: try t.root) }
    /// Ana and Cy are in the file.
    private func written() throws -> Rig {
        let t = try Rig(files: ["a.nef"]); try t.lib.name([try t.face("a.nef")], "Ana"); try t.lib.name([try t.face("a.nef", 0.7)], "Cy"); _ = try t.write(); return t
    }
    private func id(_ t: Rig, _ name: String) throws -> FaceRow { try t.lib.faces(photo: try t.photo("a.nef")).first { $0.name == name }! }

    @Test func renamedAndAddedNamesGo() throws {
        let t = try written(); try t.lib.name([try id(t, "Ana").id], "Bo"); try t.lib.name([try t.face("a.nef", 0.1)], "Di")
        try discard(t); #expect(try names(t) == ["Ana", "Cy"]); #expect(try pending(t).isEmpty)
    }
    @Test func aRemovedNameComesBack() throws {
        let t = try written(), was = try id(t, "Cy"); try t.lib.remove(person: was.person!, photo: try t.photo("a.nef")); #expect(try names(t) == ["Ana"])
        try discard(t); #expect(try names(t) == ["Ana", "Cy"]); #expect(try pending(t).isEmpty)
    }
    @Test func aMovedBoxGoesBack() throws {
        let t = try written(), was = try id(t, "Ana"); _ = try t.lib.addFace(photo: try t.photo("a.nef"), box: CGRect(x: 0.05, y: 0.1, width: 0.1, height: 0.2), name: "Eve")
        try discard(t); #expect(try names(t) == ["Ana", "Cy"]); #expect(try id(t, "Ana").box == was.box); #expect(try pending(t).isEmpty)
    }
    @Test func withoutAFileNoNamesStay() throws {
        let t = try Rig(files: ["a.nef"]); try t.lib.name([try t.face("a.nef")], "Ana"); try discard(t)
        #expect(try names(t) == []); #expect(try pending(t).isEmpty); #expect(!FileManager.default.fileExists(atPath: t.photos + "/a.xmp"))
    }
    @Test func undoBringsTheChangesBack() throws {
        let t = try written(); try t.lib.name([try id(t, "Ana").id], "Bo"); try t.lib.remove(person: try id(t, "Cy").person!, photo: try t.photo("a.nef"))
        let was = try pending(t).map { ($0.added + ["|"] + $0.removed).joined() }
        try discard(t); try t.lib.undo()
        #expect(try names(t) == ["Bo"]); #expect(try pending(t).map { ($0.added + ["|"] + $0.removed).joined() } == was)
    }
}
