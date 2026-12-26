import Foundation
import Testing
@testable import FaceTagCore

/// Deleting a name altogether: off every photo and out of the list, and out of the .xmp files at the next write.
@Suite struct DeleteNameTests {
    private func id(_ t: Rig, _ name: String) throws -> Int64? { try t.lib.people().first { $0.name == name }?.id }
    private func words(_ t: Rig, _ f: String) throws -> [String] { let x = try XMPEditor.read(try t.read(f)); return (x.subject + x.person + x.regions.map(\.name)).sorted() }
    /// Test has a face on a.nef and is on b.nef without one; Ana is on a.nef too.
    private func start() throws -> Rig {
        let t = try Rig(files: ["a.nef", "b.nef"]); try t.lib.name([try t.face("a.nef")], "Test"); try t.lib.name([try t.face("a.nef", 0.7)], "Ana")
        try t.lib.tag(photos: [try t.photo("b.nef")], name: "Test"); _ = try t.write(); return t
    }

    @Test func itLeavesTheListAndTheFiles() throws {
        let t = try start(), p = try id(t, "Test")!
        try t.lib.deleteName(person: p)
        #expect(try id(t, "Test") == nil); #expect(try t.lib.faces(photo: try t.photo("a.nef")).filter { !$0.confirmed && $0.name == nil }.count == 1)
        _ = try t.write(); #expect(try words(t, "a.xmp") == ["Ana", "Ana", "Ana"]); #expect(try words(t, "b.xmp") == [])
        _ = try t.write(); #expect(try id(t, "Test") == nil)
    }
    @Test func undoBringsItBack() throws {
        let t = try start(), was = try words(t, "a.xmp"), p = try id(t, "Test")!
        try t.lib.deleteName(person: p); try t.lib.undo()
        #expect(try id(t, "Test") == p)
        _ = try t.write(); #expect(try words(t, "a.xmp") == was); #expect(try words(t, "b.xmp") == ["Test", "Test"])
    }
    /// The folder was removed from the list: the files are written once it is added again, and the name does not come back from them.
    @Test func inARemovedFolderItGoesWhenTheFolderIsBack() throws {
        let t = try start(), p = try id(t, "Test")!; try t.lib.remove(root: try t.root)
        try t.lib.deleteName(person: p)
        _ = try Scanner(db: t.db).list(t.photos); _ = try t.write()
        #expect(try words(t, "a.xmp") == ["Ana", "Ana", "Ana"]); #expect(try words(t, "b.xmp") == []); #expect(try id(t, "Test") == nil)
    }
}
