import Foundation

/// One line of a sidecar in plain words, for the preview.
public struct SidecarLine: Equatable, Sendable, Identifiable {
    public var id: String { label }
    public let label: String, value: String        // empty value: taken out
    public let was: String?                         // what it said before, if that is different; "" if it was not there
}

extension XMPEditor {
    /// What a sidecar says, in reading order. `other` are properties FaceTag does not deal with.
    static func describe(_ data: Data) throws -> (lines: [(label: String, value: String)], other: [String]) {
        let (_, d) = try parse(data), x = try read(data); var out: [(label: String, value: String)] = []
        func add(_ l: String, _ v: String) { if !v.isEmpty { out.append((l, v)) } }
        func show(_ f: SessionField) -> String { guard let p = try? parts(d, f.uri, holder(f)) else { return "" }; return (p[slot(f, p)] ?? "").replacingOccurrences(of: sep, with: ", ") }
        let tree = x.hierarchy.filter { $0.hasPrefix("People|") }.map { String($0.dropFirst(7)) }
        func uniq(_ a: [String]) -> [String] { a.reduce(into: []) { if !$1.isEmpty, !$0.contains($1) { $0.append($1) } } }
        let people = uniq(x.person + tree), named = x.regions.map(\.name).filter { !$0.isEmpty }
        let pets = uniq(x.hierarchy.filter { $0.hasPrefix("Pets|") }.map { String($0.dropFirst(5)) })
        add("People", people.joined(separator: ", ")); add("Pets", pets.joined(separator: ", "))
        add("Face boxes", x.regions.isEmpty ? "" : "\(x.regions.count)" + (named.isEmpty ? "" : " (\(uniq(named).joined(separator: ", ")))"))
        let stars = show(.rating), n = Int(stars) ?? 0; add("Stars", (1...5).contains(n) ? String(repeating: "★", count: n) : stars == "0" ? "None" : stars)
        add("Color tag", show(.label))
        // A keyword inside others is shown with its whole path, once.
        let paths = x.hierarchy.filter { leaf($0) == nil && $0 != "People" && $0 != "Pets" }, leaves = Set(paths.map { nfc($0.components(separatedBy: "|").last ?? $0) })
        add("Keywords", uniq(paths.map { $0.replacingOccurrences(of: "|", with: " > ") } + x.subject.filter { !people.contains($0) && !pets.contains($0) && !leaves.contains($0) }).joined(separator: ", "))
        for f in SessionField.all { add(f.name.prefix(1).uppercased() + f.name.dropFirst(), show(f)) }
        let known = Set(SessionField.all.map { $0.uri + holder($0) } + [SessionField.rating, .label, .urgency].map { $0.uri + $0.tag } + [dc + "subject", lr + "hierarchicalSubject", ext + "PersonInImage", rs + "Regions", rdf + "about"])
        let nodes: [XMLNode] = d.flatMap { e in kids(e) as [XMLNode] + (e.attributes ?? []) }
        return (out, uniq(nodes.filter { !known.contains(($0.uri ?? "") + ($0.localName ?? "")) }.map { $0.localName ?? "" }))
    }

    /// The sidecar after a change, compared with before.
    public static func compare(_ old: Data?, _ new: Data) throws -> (lines: [SidecarLine], other: [String]) {
        let a = try old.map(describe)?.lines ?? [], b = try describe(new)
        var out = b.lines.map { l in let w = a.first { $0.label == l.label }?.value ?? ""; return SidecarLine(label: l.label, value: l.value, was: w == l.value ? nil : w) }
        for l in a where !b.lines.contains(where: { $0.label == l.label }) { out.append(SidecarLine(label: l.label, value: "", was: l.value)) }
        return (out, b.other)
    }
}
