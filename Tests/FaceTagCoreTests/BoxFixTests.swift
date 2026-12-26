import CoreGraphics
import Foundation
import Testing
@testable import FaceTagCore

/// A portrait photo as Lightroom leaves it: size stated upright, boxes on the photo as stored, turned a quarter, no names.
private func lightroom(turn: String? = "1.57080", size: (Int, Int) = (4000, 6000)) -> String {
    let r = turn.map { "<mwg-rs:Rotation>\($0)</mwg-rs:Rotation>" } ?? ""
    func li(_ x: String) -> String { "<rdf:li><rdf:Description>\(r)<mwg-rs:Type>Face</mwg-rs:Type><mwg-rs:Area><rdf:Description><stArea:h>0.2</stArea:h><stArea:w>0.1</stArea:w><stArea:x>\(x)</stArea:x><stArea:y>0.5</stArea:y></rdf:Description></mwg-rs:Area></rdf:Description></rdf:li>" }
    return "<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"><rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\"><rdf:Description rdf:about=\"\" xmlns:mwg-rs=\"http://www.metadataworkinggroup.com/schemas/regions/\" xmlns:stDim=\"http://ns.adobe.com/xap/1.0/sType/Dimensions#\" xmlns:stArea=\"http://ns.adobe.com/xmp/sType/Area#\"><mwg-rs:Regions><rdf:Description><mwg-rs:AppliedToDimensions><rdf:Description><stDim:w>\(size.0)</stDim:w><stDim:h>\(size.1)</stDim:h><stDim:unit>pixel</stDim:unit></rdf:Description></mwg-rs:AppliedToDimensions><mwg-rs:RegionList><rdf:Bag>\(li("0.3"))\(li("0.8"))</rdf:Bag></mwg-rs:RegionList></rdf:Description></mwg-rs:Regions></rdf:Description></rdf:RDF></x:xmpmeta>"
}

@Suite struct BoxFixTests {
    /// Ana is named on the face the first box of the file is on.
    private func rig(_ body: String = lightroom()) throws -> (Rig, SidecarWriter.Item) {
        let t = try Rig(files: ["a.nef"]); try t.db.run("UPDATE photo SET width=6000,height=4000,orientation=8")
        try Data(body.utf8).write(to: URL(fileURLWithPath: t.photos + "/a.xmp"))
        let b = NamedRegion(name: "", x: 0.3, y: 0.5, w: 0.1, h: 0.2).upright(orientation: 8)
        let id = try t.face("a.nef"); try t.db.run("UPDATE face SET x=?,y=?,w=?,h=? WHERE id=?", [.real(b.minX), .real(b.minY), .real(b.width), .real(b.height), .int(id)])
        try t.lib.name([id], "Ana")
        return (t, try t.writer().plan()[0])
    }
    private func chosen(_ fix: BoxFix, _ t: Rig, _ i: SidecarWriter.Item) throws -> (SidecarWriter.Item, String) {
        try t.lib.setBoxFix(fix, [i], root: try t.root)
        let n = try t.writer().plan()[0]; _ = try t.write()
        return (n, String(decoding: try t.read("a.xmp"), as: UTF8.self))
    }

    @Test func asksFirst() throws {
        let (t, i) = try rig()
        #expect(i.status == .conflict && i.note.contains("another shape")); #expect(i.boxes == .init(canKeep: true, chosen: nil))
        _ = try t.write(); #expect(try t.read("a.xmp") == Data(lightroom().utf8))
    }
    @Test func keepNamesTheBoxOnThatFaceTheSameWay() throws {
        let (t, i) = try rig(), (n, s) = try chosen(.keep, t, i), r = try XMPEditor.read(try t.read("a.xmp")).regions
        #expect(n.status == .update && n.boxes?.chosen == .keep)
        #expect(r.count == 2); #expect(Set(r.map(\.name)) == ["", "Ana"]); #expect(r.first { $0.name == "Ana" }.map { abs($0.x - 0.3) < 0.001 && abs($0.y - 0.5) < 0.001 } == true)
        #expect(s.components(separatedBy: "1.57080").count == 3); #expect(s.contains("<stDim:w>4000</stDim:w>") && s.contains("<stDim:h>6000</stDim:h>"))
        let again = try t.writer().plan()[0]; #expect(again.status == .unchanged && again.boxes == nil)
    }
    @Test func replaceLeavesOnlyOurs() throws {
        let (t, i) = try rig(), (n, s) = try chosen(.replace, t, i), r = try XMPEditor.read(try t.read("a.xmp")).regions
        #expect(n.status == .update); #expect(r.map(\.name) == ["Ana"]); #expect(!s.contains("Rotation"))
        #expect(s.contains("<stDim:w>6000</stDim:w>") && s.contains("<stDim:h>4000</stDim:h>"))
        #expect(try t.writer().plan()[0].status == .unchanged)
    }
    @Test func namesOnlyLeavesTheBoxes() throws {
        let (t, i) = try rig(), (n, _) = try chosen(.names, t, i), x = try XMPEditor.read(try t.read("a.xmp"))
        #expect(n.status == .update); #expect(x.subject == ["Ana"] && x.person == ["Ana"]); #expect(x.regions.map(\.name) == ["", ""])
        #expect(try t.writer().plan()[0].status == .unchanged)
    }
    @Test func boxesNotMarkedTheLightroomWayCannotBeKept() throws {
        for body in [lightroom(turn: nil), lightroom(size: (5000, 5000))] {
            let (t, i) = try rig(body)
            #expect(i.boxes?.canKeep == false)
            let (n, _) = try chosen(.keep, t, i); #expect(n.status == .conflict); #expect(try t.read("a.xmp") == Data(body.utf8))
        }
    }
    @Test func takingTheChoiceBack() throws {
        let (t, i) = try rig()
        try t.lib.setBoxFix(.replace, [i], root: try t.root); try t.lib.setBoxFix(nil, [i], root: try t.root)
        #expect(try t.writer().plan()[0].status == .conflict)
        try t.lib.setBoxFix(.names, [i], root: try t.root); try t.lib.discard([i], root: try t.root)
        #expect(try t.db.int("SELECT count(*) FROM box_fix") == 0)
    }
}
