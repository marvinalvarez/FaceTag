import Foundation
import Testing
@testable import FaceTagCore

/// Checking only what changed since the last check, as Review XMPs on the website does.
@Suite struct CheckedTests {
    private func rig() throws -> Rig { try Rig(files: ["a.nef", "b.nef"]) }
    private func statuses(_ items: [SidecarWriter.Item]) -> [String: SidecarWriter.Status] { Dictionary(uniqueKeysWithValues: items.map { ($0.sidecar, $0.status) }) }
    private let empty = Data(XMPEditor.empty.utf8)

    @Test func onlyWhatChangedIsLookedAt() throws {
        let t = try rig(); try t.lib.name([try t.face("a.nef")], "Ana")
        var known = Checked()
        #expect(statuses(try t.writer().plan(&known)) == ["a.xmp": .create]); #expect(known.complete)
        try empty.write(to: URL(fileURLWithPath: t.photos + "/a.xmp"))          // by another program: not seen until everything is checked
        try t.lib.name([try t.face("b.nef")], "Bo")
        #expect(statuses(try t.writer().plan(&known)) == ["a.xmp": .create, "b.xmp": .create])
        #expect(statuses(try t.writer().plan()) == ["a.xmp": .update, "b.xmp": .create])
        known.forget(["a.xmp"])
        #expect(statuses(try t.writer().plan(&known)) == ["a.xmp": .update, "b.xmp": .create])
    }

    @Test func writtenFilesAreLookedAtAgain() throws {
        let t = try rig(); try t.lib.name([try t.face("a.nef")], "Ana")
        var known = Checked()
        let items = try t.writer().plan(&known)
        #expect(Runs(db: t.db, model: t.base).write(items, root: try t.root).1.status == "completed")
        known.forget(Set(items.map(\.sidecar)))
        #expect(statuses(try t.writer().plan(&known)) == ["a.xmp": .unchanged])
    }

    @Test func aPhotoThatIsGoneLeavesTheList() throws {
        let t = try rig(); try t.lib.name([try t.face("a.nef")], "Ana"); try t.lib.name([try t.face("b.nef")], "Bo")
        var known = Checked(); _ = try t.writer().plan(&known)
        try t.db.run("UPDATE photo SET missing=1 WHERE rel_path='a.nef'")
        #expect(statuses(try t.writer().plan(&known)) == ["b.xmp": .create])
    }

    @Test func whatWasKeptCanBeWritten() throws {
        let t = try rig(); try t.lib.name([try t.face("a.nef")], "Ana")
        var known = Checked(); let made = try t.writer().plan(&known)
        var back = try JSONDecoder().decode(Checked.self, from: try JSONEncoder().encode(known))
        let again = try t.writer().plan(&back)
        #expect(statuses(again) == statuses(made))
        #expect(try t.writer().contents(again[0]).new == t.writer().contents(made[0]).new)
        #expect(Runs(db: t.db, model: t.base).write(again, root: try t.root).1.status == "completed")
    }
}
