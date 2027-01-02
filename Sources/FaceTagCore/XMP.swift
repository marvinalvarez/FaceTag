import CoreGraphics
import Foundation

public struct XMPConflict: Error, CustomStringConvertible { public let description: String }

/// A named face box as MWG stores it: centre and size, 0...1, origin top left, on the image BEFORE its EXIF rotation.
public struct NamedRegion: Codable, Hashable, Sendable {
    public var name: String, x: Double, y: Double, w: Double, h: Double
    public init(name: String, x: Double, y: Double, w: Double, h: Double) { self.name = name; self.x = x; self.y = y; self.w = w; self.h = h }

    /// From a Vision box (origin bottom left, upright image).
    public init(name: String, upright b: CGRect, orientation: Int) {
        let u = Double(b.midX), v = Double(1 - b.midY), p: (Double, Double)
        switch orientation {
        case 2: p = (1 - u, v); case 3: p = (1 - u, 1 - v); case 4: p = (u, 1 - v)
        case 5: p = (v, u); case 6: p = (v, 1 - u); case 7: p = (1 - v, 1 - u); case 8: p = (1 - v, u)
        default: p = (u, v)
        }
        let turned = orientation >= 5
        func r(_ v: Double) -> Double { (v * 1e5).rounded() / 1e5 }
        self.init(name: name, x: r(p.0), y: r(p.1), w: r(Double(turned ? b.height : b.width)), h: r(Double(turned ? b.width : b.height)))
    }
    var rect: CGRect { CGRect(x: x - w / 2, y: y - h / 2, width: w, height: h) }
    func same(_ o: NamedRegion) -> Bool { name == o.name && abs(x - o.x) < 0.002 && abs(y - o.y) < 0.002 && abs(w - o.w) < 0.002 && abs(h - o.h) < 0.002 }
}

/// How to add a name to a file whose face boxes were stated for a picture of another shape than the photo. The user chooses.
/// keep: the boxes there stay, and the new one is written the way they are. replace: they go. names: no box is written.
public enum BoxFix: String, Codable, Sendable, CaseIterable { case keep, replace, names }

/// What a sidecar should say about people.
public struct PeopleTags: Equatable, Codable, Sendable {
    public var names: [String], regions: [NamedRegion], width: Int, height: Int
    public var pets: Set<String> = []        // which of the names are animals: under Pets instead of People, and not a person shown
    var orientation = 1                      // of the photo, as EXIF counts
    public var fix: BoxFix?
    /// Those of the boxes that are on a face FaceTag found itself, not one drawn by hand or taken from a file. Set for upside-down photos.
    public var found: [NamedRegion]?
    public init(names: [String], regions: [NamedRegion], width: Int, height: Int, pets: Set<String> = [], orientation: Int = 1) { self.pets = pets; self.orientation = orientation; self.names = names; self.regions = regions; self.width = width; self.height = height }
}

/// The entries FaceTag itself put in a sidecar. Only these are ever removed.
public struct Managed: Codable, Equatable, Sendable {
    public var subject: [String] = [], hierarchy: [String] = [], person: [String] = [], regions: [NamedRegion] = []
    public var made: [String]?          // properties FaceTag created; only these may be removed when empty
    public init() {}
    public var isEmpty: Bool { subject.isEmpty && hierarchy.isEmpty && person.isEmpty && regions.isEmpty }
    func union(_ o: Managed) -> Managed {
        func add(_ a: [String], _ b: [String]) -> [String] { a + b.filter { !a.contains($0) } }
        var m = self; m.subject = add(subject, o.subject); m.hierarchy = add(hierarchy, o.hierarchy); m.person = add(person, o.person)
        m.regions += o.regions.filter { r in !regions.contains { $0.same(r) } }; let all = add(made ?? [], o.made ?? []); m.made = all.isEmpty ? nil : all.sorted(); return m
    }
    func common(_ o: Managed) -> Managed {
        var m = self; m.subject = subject.filter(o.subject.contains); m.hierarchy = hierarchy.filter(o.hierarchy.contains); m.person = person.filter(o.person.contains)
        m.regions = regions.filter { r in o.regions.contains { $0.same(r) } }; let both = (made ?? []).filter((o.made ?? []).contains); m.made = both.isEmpty ? nil : both; return m
    }
}

/// Edits only the people entries of an XMP document and leaves every other node as it was.
public enum XMPEditor {
    static let rdf = "http://www.w3.org/1999/02/22-rdf-syntax-ns#", dc = "http://purl.org/dc/elements/1.1/", lr = "http://ns.adobe.com/lightroom/1.0/"
    static let ext = "http://iptc.org/std/Iptc4xmpExt/2008-02-29/", rs = "http://www.metadataworkinggroup.com/schemas/regions/"
    static let dim = "http://ns.adobe.com/xap/1.0/sType/Dimensions#", area = "http://ns.adobe.com/xmp/sType/Area#"
    static let xmp = "http://ns.adobe.com/xap/1.0/"
    static let empty = "<?xpacket begin=\"\u{FEFF}\" id=\"W5M0MpCehiHzreSzNTczkc9d\"?>\n<x:xmpmeta xmlns:x=\"adobe:ns:meta/\" x:xmptk=\"FaceTag\">\n <rdf:RDF xmlns:rdf=\"\(rdf)\">\n  <rdf:Description rdf:about=\"\"/>\n </rdf:RDF>\n</x:xmpmeta>\n<?xpacket end=\"w\"?>\n"

    /// The name in a keyword path FaceTag writes, People|Ana or Pets|Luna. Nil for any other keyword.
    static func leaf(_ path: String) -> String? { ["People|", "Pets|"].first(where: path.hasPrefix).map { String(path.dropFirst($0.count)) } }

    static func nfc(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping }

    static func parse(_ data: Data) throws -> (XMLDocument, [XMLElement]) {
        guard data.count < 20_000_000 else { throw XMPConflict(description: "sidecar is unusually large") }
        guard data.range(of: Data("<!DOCTYPE".utf8)) == nil, data.range(of: Data("<!ENTITY".utf8)) == nil else { throw XMPConflict(description: "sidecar has a DTD") }
        let doc: XMLDocument
        do { doc = try XMLDocument(data: data, options: [.nodePreserveAll, .nodeLoadExternalEntitiesNever]) } catch { throw XMPConflict(description: "sidecar is not valid XML") }
        guard let root = doc.rootElement() else { throw XMPConflict(description: "sidecar is empty") }
        let r = root.localName == "RDF" && root.uri == rdf ? root : root.elements(forLocalName: "RDF", uri: rdf).first
        let d = r?.elements(forLocalName: "Description", uri: rdf) ?? []
        guard !d.isEmpty else { throw XMPConflict(description: "sidecar has no RDF description") }
        guard Set(d.map { $0.attribute(forLocalName: "about", uri: rdf)?.stringValue ?? "" }).count == 1 else { throw XMPConflict(description: "sidecar describes more than one item") }
        return (doc, d)
    }

    static func property(_ d: [XMLElement], _ name: String, _ uri: String) throws -> XMLElement? {
        let f = d.flatMap { $0.elements(forLocalName: name, uri: uri) }
        if f.count > 1 || d.contains(where: { $0.attribute(forLocalName: name, uri: uri) != nil }) { throw XMPConflict(description: "\(name) is stored in an unexpected way") }
        return f.first
    }
    static func kids(_ e: XMLElement) -> [XMLElement] { (e.children ?? []).compactMap { $0 as? XMLElement } }

    static func bag(_ e: XMLElement) throws -> XMLElement {
        let k = kids(e)
        guard k.count == 1, k[0].uri == rdf, ["Bag", "Seq"].contains(k[0].localName ?? ""), kids(k[0]).allSatisfy({ $0.localName == "li" && $0.uri == rdf }) else { throw XMPConflict(description: "\(e.localName ?? "") is not a normal list") }
        return k[0]
    }

    /// Makes an element, declaring its namespace where it is used if needed.
    static func make(_ parent: XMLElement, _ prefix: String, _ uri: String, _ name: String, _ text: String? = nil) -> XMLElement {
        var p = parent.resolvePrefix(forNamespaceURI: uri) ?? ""
        let e: XMLElement
        if p.isEmpty {
            p = prefix; var n = 1
            while parent.resolveNamespace(forName: p + ":x") != nil { p = prefix + String(n); n += 1 }
            e = XMLElement(name: p + ":" + name, uri: uri)
            e.addNamespace(XMLNode.namespace(withName: p, stringValue: uri) as! XMLNode)
        } else { e = XMLElement(name: p + ":" + name, uri: uri) }
        if let text { e.stringValue = text }
        parent.addChild(e); return e
    }
    static func attr(_ e: XMLElement, _ value: String) {
        let p = e.resolvePrefix(forNamespaceURI: rdf) ?? "rdf"
        e.addAttribute(XMLNode.attribute(withName: p + ":parseType", uri: rdf, stringValue: value) as! XMLNode)
    }

    /// Value of a field of a structure, however RDF wrote it.
    static func field(_ e: XMLElement, _ name: String, _ uri: String) -> String? {
        if let a = e.attribute(forLocalName: name, uri: uri)?.stringValue { return a }
        if let c = e.elements(forLocalName: name, uri: uri).first { return c.stringValue }
        for d in e.elements(forLocalName: "Description", uri: rdf) { if let v = field(d, name, uri) { return v } }
        return nil
    }
    static func child(_ e: XMLElement, _ name: String, _ uri: String) -> XMLElement? {
        e.elements(forLocalName: name, uri: uri).first ?? e.elements(forLocalName: "Description", uri: rdf).lazy.compactMap { child($0, name, uri) }.first
    }
    static func region(_ li: XMLElement) -> NamedRegion? {
        guard let a = child(li, "Area", rs), let x = field(a, "x", area).flatMap(Double.init), let y = field(a, "y", area).flatMap(Double.init),
              let w = field(a, "w", area).flatMap(Double.init), let h = field(a, "h", area).flatMap(Double.init) else { return nil }
        return NamedRegion(name: nfc(field(li, "Name", rs) ?? ""), x: x, y: y, w: w, h: h)
    }

    /// Whether the file has a keyword list, even an empty one.
    static func hasKeywords(_ data: Data) -> Bool { (try? parse(data)).flatMap { try? property($0.1, "subject", dc) } != nil }

    /// Reads the people entries. Used for checking and tests.
    public static func read(_ data: Data) throws -> (subject: [String], hierarchy: [String], person: [String], regions: [NamedRegion]) {
        let (_, d) = try parse(data)
        func list(_ n: String, _ u: String) throws -> [String] { try property(d, n, u).map { kids(try bag($0)).map { nfc($0.stringValue ?? "") } } ?? [] }
        let r = try property(d, "Regions", rs).flatMap { child($0, "RegionList", rs) }.map { kids(try bag($0)).compactMap(region) } ?? []
        return (try list("subject", dc), try list("hierarchicalSubject", lr), try list("PersonInImage", ext), r)
    }

    /// The size the face boxes are stated for, if it is another shape than the photo as stored. `mark` is how Lightroom writes boxes on a
    /// portrait photo: the size stated upright, the boxes on the photo as stored, each turned a quarter. A new box written the same way fits in.
    static func otherShape(_ d: [XMLElement], width: Int, height: Int, orientation: Int) throws -> (dims: XMLElement, mark: String?)? {
        guard width > 0, height > 0, let b = try property(d, "Regions", rs), let dims = child(b, "AppliedToDimensions", rs),
              let w = field(dims, "w", dim).flatMap(Double.init), let h = field(dims, "h", dim).flatMap(Double.init), w > 0, h > 0,
              abs(w / h - Double(width) / Double(height)) > 0.02 * w / h else { return nil }
        let items = try child(b, "RegionList", rs).map { kids(try bag($0)) } ?? [], turns = Set(items.map { field($0, "Rotation", rs) ?? "" })
        let turned = (orientation == 6 || orientation == 8) && abs(w / h - Double(height) / Double(width)) <= 0.02 * w / h
        let quarter = turns.count == 1 && turns.first.flatMap(Double.init).map { abs(abs($0) - .pi / 2) < 0.01 } == true
        return (dims, turned && quarter ? turns.first : nil)
    }
    static func otherShape(_ data: Data, width: Int, height: Int, orientation: Int) throws -> (dims: XMLElement, mark: String?)? {
        try otherShape(try parse(data).1, width: width, height: height, orientation: orientation)
    }

    /// Changes a field of a structure where `field` found it.
    private static func set(_ e: XMLElement, _ name: String, _ uri: String, _ value: String) {
        if let a = e.attribute(forLocalName: name, uri: uri) { a.stringValue = value; return }
        if let c = e.elements(forLocalName: name, uri: uri).first { c.stringValue = value; return }
        for d in e.elements(forLocalName: "Description", uri: rdf) { set(d, name, uri, value) }
    }

    /// Returns nil data when nothing needs to change. `session` is what Capture One knows about the photo; `people` are names that only FaceTag decides about.
    public static func merge(_ old: Data?, managed was: Managed, tags: PeopleTags) throws -> (data: Data?, managed: Managed, added: [String], removed: [String], session: [String]) { try merge(old, managed: was, tags: tags, session: nil, people: []) }
    static func merge(_ old: Data?, managed was: Managed, tags: PeopleTags, session: SessionInfo?, people: Set<String>, words: [String] = [], paths extra: [String] = []) throws -> (data: Data?, managed: Managed, added: [String], removed: [String], session: [String]) {
        let start = old ?? Data(empty.utf8)
        let (doc, d) = try parse(start)
        var now = Managed(), added: [String] = [], removed: [String] = [], changed = false, made = Set(was.made ?? [])
        let names = Array(Set(tags.names.map(nfc))).sorted(), pets = Set(tags.pets.map(nfc)), persons = names.filter { !pets.contains($0) }, paths = names.map { (pets.contains($0) ? "Pets|" : "People|") + $0 }

        func list(_ name: String, _ prefix: String, _ uri: String, _ want: [String], _ mine: [String]) throws -> [String] {
            var own: [String] = []
            var prop = try property(d, name, uri)
            if let p = prop {
                let b = try bag(p)
                for li in kids(b) { let t = nfc(li.stringValue ?? ""); if mine.contains(t), !want.contains(t) { li.detach(); changed = true; removed.append(t) } }
                if kids(b).isEmpty, want.isEmpty, made.remove(name) != nil { p.detach(); prop = nil }
            }
            for w in want {
                if let p = prop, kids(try bag(p)).contains(where: { nfc($0.stringValue ?? "") == w }) { if mine.contains(w) { own.append(w) }; continue }
                let p = prop ?? make(d[0], prefix, uri, name)
                if prop == nil { _ = make(p, "rdf", rdf, "Bag"); prop = p; made.insert(name) }
                _ = make(try bag(p), "rdf", rdf, "li", w); own.append(w); added.append(w); changed = true
            }
            return own
        }
        now.subject = try list("subject", "dc", dc, names + words.filter { !names.contains($0) }, was.subject)
        now.hierarchy = try list("hierarchicalSubject", "lr", lr, paths + extra, was.hierarchy)
        now.person = try list("PersonInImage", "Iptc4xmpExt", ext, persons, was.person)

        var box = try property(d, "Regions", rs), items: XMLElement? = nil
        let other = try otherShape(d, width: tags.width, height: tags.height, orientation: tags.orientation)          // as the file came
        var redrawn = false
        if let b = box, let l = child(b, "RegionList", rs) { items = try bag(l) }
        var gone: [(region: NamedRegion, li: XMLElement)] = []
        for li in items.map(kids) ?? [] {
            if let r = region(li), was.regions.contains(where: { $0.same(r) }), !tags.regions.contains(where: { $0.same(r) }) { li.detach(); changed = true; gone.append((r, li)) }
        }
        for r in tags.regions {
            let there = (items.map(kids) ?? []).compactMap(region)
            if there.contains(where: { $0.same(r) }) { if was.regions.contains(where: { $0.same(r) }) { now.regions.append(r) }; continue }
            if let o = there.first(where: { overlap($0.rect, r.rect) >= 0.5 && !$0.name.isEmpty }) {
                if o.name == r.name { continue }        // another app already named this face the same
                throw XMPConflict(description: "the sidecar already calls this face \(o.name), not \(r.name)")
            }
            guard tags.width > 0, tags.height > 0 else { continue }
            var mark: String?
            if let other, !redrawn {
                switch tags.fix {
                case .names: continue
                case .replace: set(other.dims, "w", dim, String(tags.width)); set(other.dims, "h", dim, String(tags.height)); redrawn = true
                case .keep where other.mark != nil: mark = other.mark
                default: throw XMPConflict(description: "existing face boxes were made for an image of another shape")
                }
            }
            if box == nil {
                let b = make(d[0], "mwg-rs", rs, "Regions"); attr(b, "Resource"); box = b; made.insert("Regions")
                let s = make(b, "mwg-rs", rs, "AppliedToDimensions"); attr(s, "Resource")
                _ = make(s, "stDim", dim, "w", String(tags.width)); _ = make(s, "stDim", dim, "h", String(tags.height)); _ = make(s, "stDim", dim, "unit", "pixel")
            }
            if items == nil {
                let holder = box!.elements(forLocalName: "Description", uri: rdf).first ?? box!
                if holder === box!, box!.attribute(forLocalName: "parseType", uri: rdf) == nil { throw XMPConflict(description: "face boxes are stored in an unexpected way") }
                let l = child(box!, "RegionList", rs) ?? make(holder, "mwg-rs", rs, "RegionList")
                items = kids(l).first ?? make(l, "rdf", rdf, "Bag")
            }
            let li = make(items!, "rdf", rdf, "li"); attr(li, "Resource")
            _ = make(li, "mwg-rs", rs, "Name", r.name); _ = make(li, "mwg-rs", rs, "Type", pets.contains(r.name) ? "Pet" : "Face")
            // An upside-down photo has the same shape as an upright one, so LightCraft cannot tell that the box is meant for the file as stored.
            if let t = mark ?? (tags.orientation == 3 ? "3.14159" : nil) { _ = make(li, "mwg-rs", rs, "Rotation", t) }
            let a = make(li, "mwg-rs", rs, "Area"); attr(a, "Resource")
            for (k, v) in [("x", r.x), ("y", r.y), ("w", r.w), ("h", r.h)] { _ = make(a, "stArea", area, k, String(format: "%.5f", locale: Locale(identifier: "en_US_POSIX"), v)) }
            _ = make(a, "stArea", area, "unit", "normalized")
            if let i = gone.firstIndex(where: { $0.region.name == r.name || overlap($0.region.rect, r.rect) >= 0.5 }) { carry(gone.remove(at: i).li, to: li) }
            now.regions.append(r); changed = true
        }
        // Boxes of an upside-down photo written before FaceTag said how they are meant (0.14.2 and older) get the mark now. A face FaceTag
        // found itself must be where one of them says, read as on the photo as stored: a box that only came from a file proves nothing.
        var marked: [NamedRegion] = []
        if tags.orientation == 3, other == nil, let i = items {
            func unmarked(on faces: [NamedRegion]) -> [(li: XMLElement, region: NamedRegion)] {
                kids(i).compactMap { li in
                    guard field(li, "Rotation", rs) == nil, let o = region(li), faces.contains(where: { $0.name == o.name && overlap($0.rect, o.rect) >= 0.5 }) else { return nil }
                    return (li, o)
                }
            }
            if !unmarked(on: tags.found ?? []).isEmpty {
                for u in unmarked(on: tags.regions) {
                    _ = make(u.li.elements(forLocalName: "Description", uri: rdf).first ?? u.li, "mwg-rs", rs, "Rotation", "3.14159")
                    marked.append(u.region); changed = true
                }
            }
        }
        if let i = items, kids(i).isEmpty, made.remove("Regions") != nil { box?.detach() }
        now.made = now.isEmpty || made.isEmpty ? nil : made.sorted()
        let taken = try session.map { try take(d, $0, people: people.union(names)) } ?? Taken()
        guard changed || !taken.notes.isEmpty else { return (nil, now, [], [], []) }

        var out = doc.xmlData(options: [.nodePreserveAll])
        // Foundation adds an XML declaration; keep the file's own style.
        if start.range(of: Data("<?xml ".utf8)) == nil, out.starts(with: Data("<?xml ".utf8)), let e = out.range(of: Data("?>".utf8)) { out = Data(out[e.upperBound...].drop { $0 == 10 }) }
        try verify(start, out, managed: was, now: now, names: names + words.filter { !names.contains($0) }, persons: persons, paths: paths + extra, taken: taken, redrawn: redrawn ? (tags.width, tags.height) : nil, marked: marked)
        func uniq(_ a: [String]) -> [String] { Array(Set(a.map { leaf($0) ?? $0 })).sorted() }
        return (out, now, uniq(added), uniq(removed).filter { !names.contains($0) }, taken.notes)
    }

    /// What another program noted about a face box, besides name, type, place and turn, goes on to the box that replaces it.
    private static func carry(_ old: XMLElement, to new: XMLElement) {
        let from = old.elements(forLocalName: "Description", uri: rdf).first ?? old
        for k in kids(from) where !["Name", "Type", "Area", "Rotation"].contains(k.localName ?? "") { k.detach(); new.addChild(k) }
        for a in from.attributes ?? [] where !(a.name ?? "").hasPrefix("rdf:") && !["Name", "Type", "Rotation"].contains(a.localName ?? "") { a.detach(); new.addAttribute(a) }
    }

    /// Parses the result again and compares it with the original. Throws if anything outside FaceTag's own entries differs.
    static func verify(_ a: Data, _ b: Data, managed was: Managed, now: Managed, names: [String], persons: [String]? = nil, paths: [String]? = nil, taken: Taken = Taken(), redrawn: (Int, Int)? = nil, marked: [NamedRegion] = []) throws {
        let bad = XMPConflict(description: "safety check failed: unrelated metadata would have changed")
        // What came from Capture One: exactly the wanted value, and every other part of the same property as before. Everything else: untouched.
        let but = Set(taken.parts.keys)
        guard try facts(a, but) == facts(b, but) else { throw bad }
        for t in taken.parts.values { guard try parts(try parse(b).1, t.uri, t.name) == t.want else { throw bad } }
        let p = try shells(a, size: redrawn == nil), q = try shells(b, size: redrawn == nil)
        // The stated size changes only when the user had the boxes replaced, and then to that of the photo.
        if let redrawn { guard let r = try property(try parse(b).1, "Regions", rs), let s = child(r, "AppliedToDimensions", rs), field(s, "w", dim) == String(redrawn.0), field(s, "h", dim) == String(redrawn.1) else { throw bad } }
        for (k, v) in p where q[k] != v && !(q[k] == nil && was.made?.contains(k) == true) { throw bad }
        let x = try read(a), y = try read(b)
        func check(_ o: [String], _ n: [String], _ mine: [String], _ want: [String]) throws { guard o.filter({ !mine.contains($0) || want.contains($0) }) == n.filter({ o.contains($0) }), want.allSatisfy(n.contains), n.allSatisfy({ o.contains($0) || want.contains($0) }) else { throw bad } }
        try check(x.subject, y.subject, was.subject, names + taken.words); try check(x.person, y.person, was.person, persons ?? names)
        try check(x.hierarchy, y.hierarchy, was.hierarchy, (paths ?? names.map { "People|" + $0 }) + taken.paths)
        guard try foreignRegions(a, was.regions) == foreignRegions(b, now.regions + was.regions, marked: marked) else { throw bad }
    }
    private static let ours: Set<String> = [dc + "subject", lr + "hierarchicalSubject", ext + "PersonInImage", rs + "Regions"]
    /// `unturned`: leaves out the mark of an upside-down box.
    static func canon(_ e: XMLElement, unturned: Bool = false) -> String {
        let at = (e.attributes ?? []).map { "\($0.uri ?? "")\($0.localName ?? "")=\($0.stringValue ?? "")" }.sorted().joined(separator: ";")
        let k = kids(e).filter { !(unturned && $0.localName == "Rotation" && $0.uri == rs && $0.stringValue == "3.14159") }
        return "<\(e.uri ?? "")\(e.localName ?? "") \(at)>" + (k.isEmpty ? (e.stringValue ?? "") : k.map { canon($0, unturned: unturned) }.joined()) + "</>"
    }
    static func facts(_ data: Data, _ but: Set<String> = []) throws -> [String] {
        let (doc, d) = try parse(data); var out = d.flatMap { e in kids(e).filter { !ours.contains(($0.uri ?? "") + ($0.localName ?? "")) && !but.contains(($0.uri ?? "") + ($0.localName ?? "")) }.map { canon($0) } }
        for e in d { out += (e.attributes ?? []).filter { !but.contains(($0.uri ?? "") + ($0.localName ?? "")) }.map { "@\($0.uri ?? "")\($0.localName ?? "")=\($0.stringValue ?? "")" }.sorted() }
        out += (doc.rootElement()?.attributes ?? []).map { "@\($0.localName ?? "")=\($0.stringValue ?? "")" }
        return out
    }
    /// Everything around the entries in FaceTag's four properties: attributes, list type, and whatever else other programs keep in there.
    private static func shells(_ data: Data, size: Bool = true) throws -> [String: String] {
        let (_, d) = try parse(data); var o: [String: String] = [:]
        func at(_ e: XMLElement) -> String { (e.attributes ?? []).map { "\($0.uri ?? "")\($0.localName ?? "")=\($0.stringValue ?? "")" }.sorted().joined(separator: ";") }
        for (n, u) in [("subject", dc), ("hierarchicalSubject", lr), ("PersonInImage", ext)] { if let p = try property(d, n, u) { let b = try bag(p); o[n] = at(p) + "|" + (b.localName ?? "") + at(b) } }
        func around(_ e: XMLElement) -> String {
            at(e) + kids(e).map { k in
                if k.localName == "Description", k.uri == rdf { return "{" + around(k) + "}" }
                guard k.localName == "RegionList", k.uri == rs else { return !size && k.localName == "AppliedToDimensions" && k.uri == rs ? "" : canon(k) }
                let list = at(k) + kids(k).map { ($0.localName == "Bag" ? "" : $0.localName ?? "") + at($0) }.joined(); return list.isEmpty ? "" : "[" + list + "]"
            }.joined()
        }
        if let r = try property(d, "Regions", rs) { o["Regions"] = around(r) }
        return o
    }
    private static func foreignRegions(_ data: Data, _ mine: [NamedRegion], marked: [NamedRegion] = []) throws -> [String] {
        let (_, d) = try parse(data)
        guard let l = try property(d, "Regions", rs).flatMap({ child($0, "RegionList", rs) }) else { return [] }
        return kids(try bag(l)).filter { li in guard let r = region(li) else { return true }; return !mine.contains { $0.same(r) } }.map { li in canon(li, unturned: region(li).map { r in marked.contains { $0.same(r) } } ?? false) }
    }
}
