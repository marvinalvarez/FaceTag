import Testing
@testable import FaceTagCore

/// The quick counts must say what loading everything says.
struct CountTests {
    private func same(_ t: Rig) throws {
        #expect(try t.lib.likelyCount() == t.lib.suggestions().reduce(0) { $0 + $1.1.count })
        #expect(try t.lib.ignoredCount() == t.lib.ignored().count)
        #expect(try t.lib.peopleNames() == t.lib.people().filter { $0.photos > 0 }.map(\.name))
    }
    @Test func countsAndNamesMatchTheFullLists() throws {
        let t = try Rig(), a = try t.face("a.nef"), b = try t.face("sub/b.nef"), c = try t.face("c.nef")
        try same(t)
        try t.lib.name([a], "zed"); try Clusterer().refreshSuggestions(t.db); try same(t)
        try t.lib.ignore([b]); try same(t)
        try t.lib.tag(photos: [try t.photo("c.nef")], name: "Ana"); try same(t)
        try t.lib.delete(people: try t.lib.people().map(\.id), groups: []); try same(t)
        _ = c
    }
    @Test func oneGroupIsTheSameAsInTheWholeList() throws {
        let t = try Rig(), a = try t.face("a.nef"), b = try t.face("sub/b.nef"), c = try t.face("c.nef")
        try t.db.run("UPDATE face SET cluster_id=? WHERE id IN (?,?)", [.int(a), .int(a), .int(b)])
        try t.db.run("UPDATE face SET cluster_id=? WHERE id=?", [.int(c), .int(c)])
        let all = try t.lib.groups()
        #expect(all.count == 2)
        for g in all {
            let one = try t.lib.groups(only: g.id)
            #expect(one.map(\.id) == [g.id] && one.map(\.faces) == [g.faces] && one.map(\.photos) == [g.photos])
        }
        #expect(try t.lib.groups(only: -1).isEmpty)
    }
    @Test func groupsHaveTheBestCoverTheMajorityNameAndTheSinglesAreCounted() throws {
        let files = ["a.nef", "sub/b.nef", "c.nef", "d.nef", "e.nef"], t = try Rig(files: files), f = try files.map { try t.face($0) }
        try t.lib.name([f[4]], "Ana")
        let ana = try t.lib.people()[0].id
        try t.db.run("UPDATE face SET cluster_id=?,quality=0.1 WHERE id IN (?,?,?)", [.int(f[0]), .int(f[0]), .int(f[1]), .int(f[2])])
        try t.db.run("UPDATE face SET quality=0.9,suggested_id=? WHERE id=?", [.int(ana), .int(f[1])])
        try t.db.run("UPDATE face SET cluster_id=?,suggested_id=? WHERE id=?", [.int(f[3]), .int(ana), .int(f[3])])
        var all = try t.lib.groups()
        #expect(all.map(\.faces) == [3, 1] && all.map(\.photos) == [3, 1])
        #expect(all[0].cover == f[1] && all[0].suggestion == nil && all[1].suggestedName == "Ana")   // one of three is no majority
        #expect(try t.lib.singleCount() == 1 && t.lib.groups(minFaces: 2).map(\.id) == [f[0]])
        try t.db.run("UPDATE face SET suggested_id=? WHERE id=?", [.int(ana), .int(f[2])])
        all = try t.lib.groups(only: f[0])
        #expect(all.map(\.suggestedName) == ["Ana"] && all.map(\.cover) == [f[1]])
    }
}
