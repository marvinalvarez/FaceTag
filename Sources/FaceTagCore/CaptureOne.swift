import Foundation

/// What a Capture One session knows about a photo, from CaptureOne/Settings…/NAME.cos beside it. FaceTag never writes there.
/// Loading a sidecar in Capture One replaces its metadata with what the sidecar says, so FaceTag puts it all in. Catalogs keep theirs elsewhere.
struct SessionInfo: Equatable, Codable, Sendable {
    /// By Capture One's own key. `set` is what the user entered ("" = cleared); `read` is what Capture One found in the photo or in an older sidecar.
    var set: [String: String] = [:], read: [String: String] = [:]
    /// Worth a sidecar even if nobody is named: the user entered something, now or before Capture One's last sync. Creator and copyright alone come
    /// from the camera, and names of people are FaceTag's business.
    func worth(_ people: Set<String>) -> Bool {
        Set(self.set.keys).union(read.keys).contains { k in
            guard let v = value(k), !SessionInfo.blank(k, v) else { return false }
            if k == SessionInfo.keywords { return SessionInfo.list(v).contains { !people.contains(XMPEditor.nfc($0.components(separatedBy: "|").last ?? $0)) } }
            return self.set[k] != nil || !["Contact_Creator", "Status_CopyrightNotice"].contains(k)
        }
    }
    func value(_ k: String) -> String? { self.set[k] ?? read[k] }
    /// For a sidecar that is newer than the session: it keeps what it says, and the session only fills what the sidecar lacks.
    /// Keywords are one value too: a sidecar that has some keeps its own.
    func yielding(keywords kept: Bool) -> SessionInfo {
        var o = self; o.read.merge(self.set) { _, mine in mine }; o.set = [:]
        if kept { o.read[SessionInfo.keywords] = nil }
        return o
    }

    static let stars = "Basic_Rating", tag = "Color_Tag_Index", keywords = "Content_Keywords"
    static func blank(_ k: String, _ v: String) -> Bool { v.isEmpty || (v == "0" && (k == stars || k == tag)) }
    /// Lists are kept as "second||1,first||0": the number is the place in the list.
    static func list(_ v: String) -> [String] {
        var out: [(Int, String)] = [], rest = Substring(v)
        while let r = rest.range(of: "\\|\\|[0-9]+(,|$)", options: .regularExpression) {
            out.append((Int(rest[r].filter(\.isNumber)) ?? out.count, XMPEditor.nfc(String(rest[..<r.lowerBound])))); rest = rest[r.upperBound...]
        }
        if out.isEmpty { return v.split(separator: ",").map { XMPEditor.nfc(String($0)) }.filter { !$0.isEmpty } }
        return out.sorted { $0.0 < $1.0 }.map(\.1).filter { !$0.isEmpty }
    }
}

enum CaptureOne {
    static let known = Set(SessionField.all.map(\.key) + [SessionInfo.stars, SessionInfo.tag, SessionInfo.keywords])

    /// Whether a session keeps settings in this very folder. Without one, FaceTag writes names and nothing else.
    static func session(in folder: String) -> Bool {
        let home = folder + "/CaptureOne", fm = FileManager.default
        return ((try? fm.contentsOfDirectory(atPath: home)) ?? []).contains { $0.hasPrefix("Settings") && ((try? fm.contentsOfDirectory(atPath: home + "/" + $0)) ?? []).contains { $0.hasSuffix(".cos") } }
    }

    /// The settings file of a photo and when it was last saved. nil if no session has seen the photo.
    private static func settings(_ photo: String) -> (file: URL, saved: Date)? {
        let u = URL(fileURLWithPath: photo), fm = FileManager.default, home = u.deletingLastPathComponent().appendingPathComponent("CaptureOne")
        let all = ((try? fm.contentsOfDirectory(atPath: home.path)) ?? []).filter { $0.hasPrefix("Settings") }.map { home.appendingPathComponent($0).appendingPathComponent(u.lastPathComponent + ".cos") }
        // More than one after an update of Capture One: the newest counts.
        func time(_ f: URL) -> Date? { (try? fm.attributesOfItem(atPath: f.path))?[.modificationDate] as? Date }
        return all.compactMap({ f in time(f).map { (f, $0) } }).max(by: { $0.1 < $1.1 })
    }
    /// Whether the sidecar was saved after the session last saved this photo: then what the sidecar says is the newer of the two.
    static func older(than sidecar: String, _ photo: String) -> Bool {
        guard let s = settings(photo), let d = (try? FileManager.default.attributesOfItem(atPath: sidecar))?[.modificationDate] as? Date else { return false }
        return d >= s.saved
    }

    /// nil if no session has seen the photo. Throws if the file is there but cannot be understood.
    static func info(_ photo: String) throws -> SessionInfo? {
        let u = URL(fileURLWithPath: photo)
        guard let f = settings(photo)?.file else { return nil }
        let bad = XMPConflict(description: "Capture One's settings of \(u.lastPathComponent) cannot be read, and loading the names could erase what is in them")
        // The first variant is the one Capture One writes to sidecars.
        guard let d = try? Data(contentsOf: f), d.count < 50_000_000, d.range(of: Data("<!DOCTYPE".utf8)) == nil, let root = (try? XMLDocument(data: d, options: [.nodeLoadExternalEntitiesNever]))?.rootElement(), root.name == "IMG", let v = root.elements(forName: "VAR").first else { throw bad }
        func part(_ name: String) throws -> [String: String] {
            var o: [String: String] = [:]
            for e in v.elements(forName: name).first?.elements(forName: "E") ?? [] {
                guard let k = e.attribute(forName: "K")?.stringValue, known.contains(k), let s = e.attribute(forName: "V")?.stringValue else { continue }
                if k == SessionInfo.stars { guard let n = Int(s), (0...5).contains(n) else { throw bad } }
                if k == SessionInfo.tag { guard let n = Int(s), (0...7).contains(n) else { throw bad } }
                o[k] = XMPEditor.nfc(s)
            }
            return o
        }
        return SessionInfo(set: try part("AL"), read: try part("DL"))
    }

    /// For photos that share a sidecar, such as a NEF and its JPEG. What one of them has counts for all; if they disagree about something the user entered, nothing is guessed.
    static func info(_ photos: [String]) throws -> SessionInfo? {
        let all = try photos.compactMap { try info($0) }
        guard all.count > 1 else { return all.first }
        var out = SessionInfo()
        for k in Set(all.flatMap { Array($0.set.keys) + Array($0.read.keys) }) {
            let has = all.compactMap { i in i.value(k).map { (value: $0, set: i.set[k] != nil) } }, full = has.filter { !SessionInfo.blank(k, $0.value) }, mine = full.contains(where: \.set)
            if k == SessionInfo.keywords { let words = full.reduce(into: [String]()) { o, f in for w in SessionInfo.list(f.value) where !o.contains(w) { o.append(w) } }
                if !words.isEmpty { let v = words.enumerated().map { "\($1)||\($0)" }.joined(separator: ","); if mine { out.set[k] = v } else { out.read[k] = v } }; continue }
            if Set(full.map(\.value)).count > 1, mine || k == SessionInfo.stars { throw XMPConflict(description: "these photos share a sidecar but have different \(k == SessionInfo.stars ? "stars" : k == SessionInfo.tag ? "color tags" : "metadata") in Capture One") }
            if let f = full.first { if mine { out.set[k] = f.value } else { out.read[k] = f.value } }
            else if let c = has.first(where: \.set), has.allSatisfy(\.set) { out.set[k] = c.value; out.read[k] = all.compactMap { $0.read[k] }.first }
        }
        return out
    }
}

/// Where a field of Capture One goes in XMP. Taken from what Capture One 16.9 itself writes with Sync Metadata.
struct SessionField: Sendable {
    enum Kind: Sendable { case text, alt, seq, bag, contact }
    let key: String, name: String, kind: Kind, prefix: String, uri: String, tag: String
    init(_ key: String, _ name: String, _ kind: Kind, _ prefix: String, _ uri: String, _ tag: String) { self.key = key; self.name = name; self.kind = kind; self.prefix = prefix; self.uri = uri; self.tag = tag }

    static let ps = "http://ns.adobe.com/photoshop/1.0/", core = "http://iptc.org/std/Iptc4xmpCore/1.0/xmlns/", rights = "http://ns.adobe.com/xap/1.0/rights/", getty = "http://xmp.gettyimages.com/gift/1.0/"
    static let rating = SessionField(SessionInfo.stars, "stars", .text, "xmp", XMPEditor.xmp, "Rating")
    static let label = SessionField(SessionInfo.tag, "color tag", .text, "xmp", XMPEditor.xmp, "Label"), urgency = SessionField(SessionInfo.tag, "color tag", .text, "photoshop", ps, "Urgency")
    /// Color tag 0 to 7 as Capture One writes it.
    static let colors: [(label: String, urgency: String)] = [("None", "0"), ("Red", "1"), ("Orange", "6"), ("Yellow", "7"), ("Green", "2"), ("Blue", "3"), ("Pink", "4"), ("Purple", "5")]
    static let all: [SessionField] = {
        let dc = XMPEditor.dc
        func p(_ k: String, _ n: String, _ t: String) -> SessionField { SessionField(k, n, .text, "photoshop", ps, t) }
        func i(_ k: String, _ n: String, _ t: String, _ kind: Kind = .text) -> SessionField { SessionField(k, n, kind, "Iptc4xmpCore", core, t) }
        func g(_ k: String, _ n: String, _ t: String) -> SessionField { SessionField(k, n, .text, "GettyImagesGIFT", getty, t) }
        return [
            SessionField("Status_Title", "title", .alt, "dc", dc, "title"), SessionField("Content_Description", "description", .alt, "dc", dc, "description"),
            SessionField("Contact_Creator", "creator", .seq, "dc", dc, "creator"), SessionField("Status_CopyrightNotice", "copyright", .alt, "dc", dc, "rights"), SessionField("Status_UsageTerms", "usage terms", .alt, "xmpRights", rights, "UsageTerms"),
            p("Content_Headline", "headline", "Headline"), p("Content_DescriptionWriter", "description writer", "CaptionWriter"), p("Content_Category", "category", "Category"),
            SessionField("Content_SupplementalCategories", "supplemental categories", .bag, "photoshop", ps, "SupplementalCategories"), i("Content_Subjectcode", "subject codes", "SubjectCode", .bag),
            p("Contact_CreatorsTitle", "creator's job title", "AuthorsPosition"),
            i("Contact_Address", "address", "CiAdrExtadr", .contact), i("Contact_City", "creator's city", "CiAdrCity", .contact), i("Contact_State_Province", "creator's state", "CiAdrRegion", .contact), i("Contact_Postalcode", "postal code", "CiAdrPcode", .contact),
            i("Contact_Country", "creator's country", "CiAdrCtry", .contact), i("Contact_Phones", "phone", "CiTelWork", .contact), i("Contact_Emails", "email", "CiEmailWork", .contact), i("Contact_Websites", "website", "CiUrlWork", .contact),
            i("Image_IntellectualGenre", "genre", "IntellectualGenre"), i("Image_Scene", "scenes", "Scene", .bag), i("Image_Location", "location", "Location"), p("Image_City", "city", "City"), p("Image_State", "state", "State"), p("Image_Country", "country", "Country"), i("Image_ISOCountryCode", "country code", "CountryCode"),
            p("Status_JobIdentifier", "job identifier", "TransmissionReference"), p("Status_Instructions", "instructions", "Instructions"), p("Status_Provider", "provider", "Credit"), p("Status_Source", "source", "Source"),
            g("Getty_Personality", "Getty personalities", "Personality"), g("Getty_OriginalFilename", "Getty file name", "OriginalFilename"), g("Getty_ParentMEID", "Getty parent MEID", "ParentMEID"),
        ]
    }()
    /// The value as it should stand in the sidecar: one string, or the entries of a list.
    func values(_ v: String) -> [String] {
        switch kind {
        case .bag: return SessionInfo.list(v)
        case .seq: return v.split(separator: ",").map { XMPEditor.nfc(String($0)) }.filter { !$0.isEmpty }
        default: let s = key == "Getty_Personality" ? SessionInfo.list(v + (v.contains("||") || v.isEmpty ? "" : "||0")).joined(separator: ", ") : XMPEditor.nfc(v); return s.isEmpty ? [] : [s]
        }
    }
}

/// One property of a sidecar, whatever way it is written. Reads its parts, changes one of them, and leaves the rest.
extension XMPEditor {
    static let sep = "\u{1F}", xml = "http://www.w3.org/XML/1998/namespace"
    /// "" for plain text, the language for alternatives, "list" for lists, the field name for structures. Empty if the property is not there.
    static func parts(_ d: [XMLElement], _ uri: String, _ name: String) throws -> [String: String] {
        let els = d.flatMap { $0.elements(forLocalName: name, uri: uri) }, ats = d.compactMap { $0.attribute(forLocalName: name, uri: uri) }
        guard els.count + ats.count < 2 else { throw XMPConflict(description: "\(name) is in the sidecar more than once") }
        if let a = ats.first { return ["": nfc(a.stringValue ?? "")] }
        guard let e = els.first else { return [:] }
        let odd = XMPConflict(description: "\(name) is stored in an unexpected way"), k = kids(e)
        func fields(_ e: XMLElement) throws -> [String: String] {
            var o: [String: String] = [:]
            for a in e.attributes ?? [] where a.uri != rdf && a.uri != xml { o[a.localName ?? ""] = nfc(a.stringValue ?? "") }
            for c in kids(e) { guard let n = c.localName, o[n] == nil else { throw odd }; o[n] = kids(c).isEmpty ? nfc(c.stringValue ?? "") : canon(c) }
            return o
        }
        if k.isEmpty { let f = try fields(e); return f.isEmpty ? ["": nfc(e.stringValue ?? "")] : f }
        if k.count == 1, k[0].uri == rdf {
            switch k[0].localName {
            case "Alt": var o: [String: String] = [:]; for li in kids(k[0]) { let l = li.attribute(forName: "xml:lang")?.stringValue ?? ""; guard o[l] == nil else { throw odd }; o[l] = nfc(li.stringValue ?? "") }; return o
            case "Bag", "Seq": return ["list": kids(k[0]).map { nfc($0.stringValue ?? "") }.joined(separator: sep)]
            case "Description": return try fields(k[0])
            default: throw odd
            }
        }
        guard e.attribute(forLocalName: "parseType", uri: rdf)?.stringValue == "Resource" else { throw odd }
        return try fields(e)
    }
    static func slot(_ f: SessionField, _ p: [String: String]) -> String {
        switch f.kind { case .text: ""; case .seq, .bag: "list"; case .contact: f.tag; case .alt: p["x-default"] == nil && p.count == 1 ? p.keys.first! : "x-default" }
    }
    static func holder(_ f: SessionField) -> String { f.kind == .contact ? "CreatorContactInfo" : f.tag }
    /// Puts the value in, or takes it out if there is none.
    static func put(_ d: [XMLElement], _ f: SessionField, _ v: [String]) throws {
        let name = holder(f), odd = XMPConflict(description: "\(name) is stored in an unexpected way"), was = try parts(d, f.uri, name), key = slot(f, was)
        for e in d { if let a = e.attribute(forLocalName: name, uri: f.uri) { guard f.kind == .text || f.kind == .alt else { throw odd }; if v.isEmpty { a.detach() } else { a.stringValue = v[0] }; return } }
        let old = d.lazy.flatMap { $0.elements(forLocalName: name, uri: f.uri) }.first
        if v.isEmpty {
            guard let e = old, was[key] != nil else { return }
            if was.count == 1 { e.detach(); return }
            let box = kids(e).first.flatMap { kids(e).count == 1 && $0.uri == rdf ? $0 : nil } ?? e
            if f.kind == .alt { kids(box).first { ($0.attribute(forName: "xml:lang")?.stringValue ?? "") == key }?.detach() }
            else if f.kind == .contact { box.elements(forLocalName: f.tag, uri: f.uri).first?.detach(); if let a = box.attribute(forLocalName: f.tag, uri: f.uri) { a.detach() } }
            else { throw odd }
            return
        }
        func entry(_ box: XMLElement, _ s: String, lang: Bool = false) -> XMLElement { let li = make(box, "rdf", rdf, "li", s); if lang { li.addAttribute(XMLNode.attribute(withName: "xml:lang", uri: xml, stringValue: "x-default") as! XMLNode) }; return li }
        let e = old ?? make(d[0], f.prefix, f.uri, name)
        switch f.kind {
        case .text: guard kids(e).isEmpty else { throw odd }; e.stringValue = v[0]
        case .alt:
            if old != nil, kids(e).isEmpty { e.stringValue = v[0]; return }
            let box = kids(e).first ?? make(e, "rdf", rdf, "Alt"); guard box.localName == "Alt" else { throw odd }
            if let li = kids(box).first(where: { ($0.attribute(forName: "xml:lang")?.stringValue ?? "") == key }) { li.stringValue = v[0] }
            else { let li = entry(box, v[0], lang: true); if box.childCount > 1 { li.detach(); box.insertChild(li, at: 0) } }
        case .seq, .bag:
            let box = kids(e).first ?? make(e, "rdf", rdf, f.kind == .seq ? "Seq" : "Bag"); guard ["Seq", "Bag"].contains(box.localName ?? "") else { throw odd }
            for k in kids(box) { k.detach() }; for s in v { _ = entry(box, s) }
        case .contact:
            if old == nil { attr(e, "Resource") }
            let box = kids(e).first.flatMap { $0.localName == "Description" && $0.uri == rdf ? $0 : nil } ?? e
            if let a = box.attribute(forLocalName: f.tag, uri: f.uri) { a.stringValue = v[0] } else if let c = box.elements(forLocalName: f.tag, uri: f.uri).first { c.stringValue = v[0] } else {
                guard box !== e || e.attribute(forLocalName: "parseType", uri: rdf) != nil else { throw odd }
                _ = make(box, f.prefix, f.uri, f.tag, v[0])
            }
        }
    }

    /// Everything a merge took from Capture One, for the preview and for the check afterwards.
    struct Taken { var notes: [String] = [], parts: [String: (uri: String, name: String, want: [String: String])] = [:], words: [String] = [], paths: [String] = [] }

    /// Brings the sidecar up to date with the session. What the user entered in Capture One replaces what the sidecar says; what Capture One only
    /// read from a file fills gaps; what the user cleared is taken out if the sidecar still has exactly that. `people`: names that are FaceTag's business.
    static func take(_ d: [XMLElement], _ s: SessionInfo, people: Set<String>) throws -> Taken {
        var t = Taken()
        func one(_ f: SessionField, _ new: [String], was read: [String]?, set: Bool) throws -> (old: String, new: String)? {
            let name = holder(f), p: [String: String]
            do { p = try parts(d, f.uri, name) } catch { if set { throw error }; return nil }        // only gaps to fill, and this is none
            let key = slot(f, p), have = p[key].flatMap { $0.isEmpty ? nil : $0 }, want = new.joined(separator: sep)
            if want == have ?? "" || (!set && (have != nil || (f.kind != .contact && p.values.contains { !$0.isEmpty }))) { return nil }
            if new.isEmpty { guard set, have == read?.joined(separator: sep) else { return nil } }
            do { try put(d, f, new) } catch { if set { throw error }; return nil }
            var w = t.parts[f.uri + name]?.want ?? p; w[key] = new.isEmpty ? nil : want
            t.parts[f.uri + name] = (f.uri, name, w); return (have ?? "", want)
        }
        let k = SessionInfo.stars
        if let v = s.value(k), let n = Int(v) {
            // No stars is written as 0, but only over stars that Capture One knew of.
            let old = try parts(d, xmp, "Rating")[""] ?? ""
            if n > 0 || (s.set[k] != nil && !["", "0"].contains(old) && old == s.read[k]), let c = try one(.rating, [String(n)], was: nil, set: s.set[k] != nil) { t.notes.append("\(n) star\(n == 1 ? "" : "s")" + (c.old.isEmpty ? "" : " instead of \(c.old)")) }
        }
        if let v = s.value(SessionInfo.tag), let n = Int(v) {
            let c = SessionField.colors[n], set = s.set[SessionInfo.tag] != nil, old = try parts(d, xmp, "Label")[""] ?? "", knew = s.read[SessionInfo.tag].flatMap(Int.init).map { SessionField.colors[$0].label }
            if n > 0 || (set && !old.isEmpty && old == knew), set || old.isEmpty {
                let a = try one(.label, [c.label], was: nil, set: set), b = try one(.urgency, [c.urgency], was: nil, set: set)
                if a != nil || b != nil { t.notes.append(n == 0 ? "no color tag" : "\(c.label.lowercased()) color tag") }
            }
        }
        for f in SessionField.all {
            guard let v = s.value(f.key) else { continue }
            if let c = try one(f, f.values(v), was: s.read[f.key].map(f.values), set: s.set[f.key] != nil) { t.notes.append(c.new.isEmpty ? "clears \(f.name)" : c.old.isEmpty ? f.name : "new \(f.name)") }
        }
        // Keywords are only added. Names of people that FaceTag wrote or knows are left out, or a name taken away in FaceTag would come back.
        for path in SessionInfo.list(s.value(SessionInfo.keywords) ?? "") {
            let leaf = nfc(path.components(separatedBy: "|").last ?? path)
            if leaf.isEmpty || people.contains(leaf) { continue }
            for (name, prefix, uri, w) in [("subject", "dc", dc, leaf), ("hierarchicalSubject", "lr", lr, path)] {
                let p = try property(d, name, uri), b = try p.map(bag) ?? make(make(d[0], prefix, uri, name), "rdf", rdf, "Bag")
                if kids(b).contains(where: { nfc($0.stringValue ?? "") == w }) { continue }
                _ = make(b, "rdf", rdf, "li", w); if name == "subject" { t.words.append(w) } else { t.paths.append(w) }
            }
        }
        let new = Set(t.words + t.paths.map { nfc($0.components(separatedBy: "|").last ?? $0) }).sorted()
        if !new.isEmpty { t.notes.append("keyword\(new.count == 1 ? "" : "s") \(new.joined(separator: ", "))") }
        return t
    }
}
