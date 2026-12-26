import Foundation
import Testing
@testable import FaceTagCore

/// Delete and Ignore on several people and groups at once.
@Suite struct BulkTests {
    private func vec(_ i: Int) -> [Float] { var v = [Float](repeating: 0, count: 512); v[i] = 1; return v }
    private func words(_ t: Rig, _ f: String) throws -> [String] { let x = try XMPEditor.read(try t.read(f)); return (x.subject + x.person + x.regions.map(\.name)).sorted() }
    /// Test and Ana are named; two unnamed faces make one group.
    private func start() throws -> (t: Rig, test: Int64, ana: Int64, group: Int64, loose: [Int64]) {
        let t = try Rig(files: ["a.nef", "b.nef"])
        let test = try t.lib.name([try t.face("a.nef", 0.1, v: vec(1))], "Test"), ana = try t.lib.name([try t.face("a.nef", 0.4, v: vec(2))], "Ana")
        let loose = [try t.face("a.nef", 0.7, v: vec(3)), try t.face("b.nef", 0.7, v: vec(3))]; try Clusterer().run(t.db); _ = try t.write()
        return (t, test, ana, try t.lib.groups()[0].id, loose)
    }
    private func state(_ t: Rig) throws -> [String] {
        try t.db.run("SELECT id,coalesce(person_id,0),confirmed,ignored FROM face ORDER BY id").map { $0.map { String($0.i) }.joined(separator: " ") } + t.lib.people().map(\.name).sorted()
    }

    @Test func deleteTakesNamesAndGroupFaces() throws {
        let s = try start(), was = try state(s.t)
        try s.t.lib.delete(people: [s.test, s.ana], groups: [s.group])
        #expect(try s.t.lib.people().isEmpty); #expect(try s.loose.allSatisfy { try s.t.db.int("SELECT ignored FROM face WHERE id=?", [.int($0)]) == 2 })
        #expect(try s.t.db.int("SELECT count(*) FROM face WHERE ignored=0 AND person_id IS NULL") == 2)          // the named faces stay, unnamed
        _ = try s.t.write(); #expect(try words(s.t, "a.xmp") == [])
        try s.t.lib.undo(); #expect(try state(s.t) == was)                                                        // one step
    }
    @Test func ignoreHidesEveryFace() throws {
        let s = try start(), was = try state(s.t), before = try words(s.t, "a.xmp")
        try s.t.lib.ignore(people: [s.test], groups: [s.group])
        #expect(try s.t.lib.people().map(\.name) == ["Ana"]); #expect(try s.t.lib.ignored().count == 3); #expect(try s.t.lib.groups().isEmpty)
        _ = try s.t.write(); #expect(try words(s.t, "a.xmp") == ["Ana", "Ana", "Ana"])
        try s.t.lib.undo(); #expect(try state(s.t) == was)
        _ = try s.t.write(); #expect(try words(s.t, "a.xmp") == before)
    }
    @Test func moreThanTheUndoLimitIsStillOneStep() throws {
        let t = try Rig(files: ["a.nef"]), p = try t.photo("a.nef")
        for i in 0..<60 { try t.lib.tag(photos: [p], name: "N\(i)") }
        try t.lib.delete(people: try t.lib.people().map(\.id), groups: []); #expect(try t.lib.people().isEmpty)
        try t.lib.undo(); #expect(try t.lib.people().count == 60)
    }
}
