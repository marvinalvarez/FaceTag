import Accelerate
import Foundation

/// Groups faces nobody has named yet and suggests people already known. Never confirms anything by itself.
public struct Clusterer {
    public var join: Float = 0.42            // similarity needed inside a group
    public var joinUnclear: Float = 0.52     // same, for small or poor faces
    public var suggest: Float = 0.46, margin: Float = 0.06
    static let dim = 512
    var model = Embedder.modelID
    public init() {}
    /// Cats have their own model, so their own limits: on 35 faces of 4 cats these gave 29 right, 0 wrong and 6 silent.
    static var cats: Clusterer { var c = Clusterer(); c.model = Embedder.catID; c.join = 0.45; c.joinUnclear = 0.55; c.suggest = 0.45; c.margin = 0.08; return c }

    public struct Item { public var id: Int64, photo: Int64, unclear: Bool, fixed: Int64?
        public init(id: Int64, photo: Int64, unclear: Bool, fixed: Int64?) { self.id = id; self.photo = photo; self.unclear = unclear; self.fixed = fixed } }

    /// Returns a group number and a fit (similarity to the rest of the group) for each item.
    /// `v` holds one unit vector per item. Items sharing a `fixed` number stay together, and different fixed groups never merge.
    public func group(_ items: [Item], _ v: [Float]) -> (group: [Int], fit: [Float]) {
        let n = items.count, d = Self.dim
        if n == 0 { return ([], []) }
        var parent = Array(0..<n), size = [Float](repeating: 1, count: n), sum = v
        var photos = items.map { Set([$0.photo]) }, fixed = items.map { $0.fixed }
        func find(_ x: Int) -> Int { var r = x; while parent[r] != r { r = parent[r] }; var y = x; while parent[y] != r { let t = parent[y]; parent[y] = r; y = t }; return r }
        func union(_ a: Int, _ b: Int) {
            let (p, q) = photos[a].count >= photos[b].count ? (a, b) : (b, a)
            parent[q] = p; size[p] += size[q]; photos[p].formUnion(photos[q]); photos[q] = []; fixed[p] = fixed[p] ?? fixed[q]
            sum.withUnsafeMutableBufferPointer { s in vDSP_vadd(s.baseAddress! + p * d, 1, s.baseAddress! + q * d, 1, s.baseAddress! + p * d, 1, vDSP_Length(d)) }
        }
        var first: [Int64: Int] = [:]
        for i in 0..<n { if let f = items[i].fixed { if let j = first[f] { union(find(j), find(i)) } else { first[f] = i } } }

        // Exact nearest neighbours, a block of rows at a time. Each block holds its rows against every face, one block per processor,
        // so a large library takes fewer rows at a time: about 50 MB a block.
        let block = max(16, min(1024, (12 << 20) / max(n, 1))), keep = 40, blocks = (n + block - 1) / block
        var edges: [(Float, Int32, Int32)] = []; let lock = NSLock()
        var turned = [Float](repeating: 0, count: n * d); vDSP_mtrans(v, 1, &turned, 1, vDSP_Length(d), vDSP_Length(n))
        v.withUnsafeBufferPointer { vp in turned.withUnsafeBufferPointer { tp in
            Spread.run(blocks) { b in
                let lo = b * block, rows = min(block, n - lo)
                var sim = [Float](repeating: 0, count: rows * n)
                vDSP_mmul(vp.baseAddress! + lo * d, 1, tp.baseAddress!, 1, &sim, 1, vDSP_Length(rows), vDSP_Length(n), vDSP_Length(d))
                var out: [(Float, Int32, Int32)] = []
                for r in 0..<rows {
                    let i = lo + r; var near: [(Float, Int32, Int32)] = []
                    for j in 0..<n where sim[r * n + j] >= join && j != i && items[i].photo != items[j].photo {
                        let s = sim[r * n + j]
                        if (items[i].unclear || items[j].unclear) && s < joinUnclear { continue }
                        near.append((s, Int32(min(i, j)), Int32(max(i, j))))
                    }
                    if near.count > keep { near.sort { $0.0 > $1.0 }; near.removeLast(near.count - keep) }
                    out += near
                }
                lock.lock(); edges += out; lock.unlock()
            }
        } }
        edges.sort { ($0.0, $1.1, $1.2) > ($1.0, $0.1, $0.2) }
        for _ in 0..<3 {
            var merged = false
            for e in edges {
                let a = find(Int(e.1)), b = find(Int(e.2))
                if a == b || (fixed[a] != nil && fixed[b] != nil) { continue }
                var s: Float = 0
                sum.withUnsafeBufferPointer { vDSP_dotpr($0.baseAddress! + a * d, 1, $0.baseAddress! + b * d, 1, &s, vDSP_Length(d)) }
                if s / (size[a] * size[b]) < join { continue }
                let (small, big) = photos[a].count < photos[b].count ? (photos[a], photos[b]) : (photos[b], photos[a])
                if !small.isDisjoint(with: big) { continue }        // one person appears once per photo
                union(a, b); merged = true
            }
            if !merged { break }
        }
        var fit = [Float](repeating: 1, count: n); let g = (0..<n).map(find)
        for i in 0..<n where size[g[i]] > 1 {
            var s: Float = 0
            v.withUnsafeBufferPointer { a in sum.withUnsafeBufferPointer { vDSP_dotpr(a.baseAddress! + i * d, 1, $0.baseAddress! + g[i] * d, 1, &s, vDSP_Length(d)) } }
            fit[i] = (s - 1) / (size[g[i]] - 1)
        }
        return (g, fit)
    }

    static func floats(_ d: Data) -> [Float] { d.withUnsafeBytes { $0.bindMemory(to: Float16.self).map(Float.init) } }

    /// The best examples of each named person.
    func exemplars(_ db: Database) throws -> [(person: Int64, v: [Float], n: Int)] {
        var out: [(Int64, [Float], Int)] = []
        for r in try db.run("""
            SELECT person_id,embedding FROM (SELECT person_id,embedding,row_number() OVER (PARTITION BY person_id ORDER BY quality DESC) k FROM face
            WHERE confirmed=1 AND exemplar=1 AND ignored=0 AND model=? AND length(embedding)=1024) WHERE k<=60 ORDER BY person_id
            """, [.text(model)]) {
            let p = r[0].i; if out.last?.0 != p { out.append((p, [], 0)) }
            out[out.count - 1].1 += Self.floats(r[1].b); out[out.count - 1].2 += 1
        }
        return out.map { (person: $0.0, v: $0.1, n: $0.2) }
    }

    /// Average of the three closest examples, per person, best first.
    func rank(_ f: [Float], _ ex: [(person: Int64, v: [Float], n: Int)]) -> [(Int64, Float)] {
        ex.map { e in
            var s = [Float](repeating: 0, count: e.n)
            vDSP_mmul(e.v, 1, f, 1, &s, 1, vDSP_Length(e.n), 1, vDSP_Length(Self.dim))
            let top = s.sorted(by: >).prefix(3); return (e.person, top.reduce(0, +) / Float(top.count))
        }.sorted { $0.1 > $1.1 }
    }

    public func candidates(_ db: Database, face: Int64) throws -> [(Int64, Float)] {
        guard let row = try db.run("SELECT embedding,model FROM face WHERE id=?", [.int(face)]).first, row[0].b.count == 1024 else { return [] }
        if row[1].s == Embedder.catID, model != Embedder.catID { return try Self.cats.candidates(db, face: face) }
        let e = row[0].b
        let no = Set(try db.run("SELECT person_id FROM face_rejection WHERE face_id=?", [.int(face)]).map { $0[0].i })
        return rank(Self.floats(e), try exemplars(db)).filter { !no.contains($0.0) }
    }

    static let enough = 20          // examples each of "Max" and "Milo" before one of them is suggested alone
    /// "Max or Milo" and the two names it stands for, if they are people too: [either: [Max, Milo]].
    static func either(_ people: [(id: Int64, name: String)]) -> [Int64: [Int64]] {
        let by = Dictionary(people.map { ($0.name.lowercased(), $0.id) }, uniquingKeysWith: { a, _ in a }); var out: [Int64: [Int64]] = [:]
        for p in people { let w = p.name.lowercased().components(separatedBy: " or ").map { $0.trimmingCharacters(in: .whitespaces) }, ids = w.count > 1 ? w.compactMap { by[$0] } : []; if !ids.isEmpty { out[p.id] = ids } }
        return out
    }
    /// Who to suggest, from the ranked people. "Max", "Milo" and "Max or Milo" are no rivals: together they are compared with everybody else. Which of
    /// the two it is, is only said if both have enough examples and one is clearly closer; otherwise it is "Max or Milo".
    func pick(_ r: [(Int64, Float)], either: [Int64: [Int64]], count: [Int64: Int]) -> (Int64, Float)? {
        guard let a = r.first, a.1 >= suggest else { return nil }
        guard let (both, ones) = either.first(where: { k, v in (k == a.0 || v.contains(a.0)) && r.contains { $0.0 == k } }) else { return r.count < 2 || a.1 - r[1].1 >= margin ? a : nil }
        if let other = r.first(where: { $0.0 != both && !ones.contains($0.0) }), a.1 - other.1 < margin { return nil }
        let s = r.filter { ones.contains($0.0) }
        if s.count > 1, s.count == ones.count, ones.allSatisfy({ count[$0, default: 0] >= Self.enough }), s[0].1 >= suggest, s[0].1 - s[1].1 >= margin { return s[0] }
        return (both, a.1)
    }

    private func hints(_ db: Database, _ ids: [Int64], _ v: [Float]) throws -> [(Int64, Float)?] {
        var no: [Int64: Set<Int64>] = [:]
        for r in try db.run("SELECT face_id,person_id FROM face_rejection") { no[r[0].i, default: []].insert(r[1].i) }
        let ex = try exemplars(db), either = Self.either(try db.run("SELECT id,name FROM person").map { ($0[0].i, $0[1].s) }), count = Dictionary(uniqueKeysWithValues: ex.map { ($0.person, $0.n) })
        var hint = [(Int64, Float)?](repeating: nil, count: ids.count)
        if !ex.isEmpty {
            hint.withUnsafeMutableBufferPointer { h in
                nonisolated(unsafe) let h = h
                Spread.run(ids.count) { i in
                    let r = rank(Array(v[i * Self.dim..<(i + 1) * Self.dim]), ex).filter { !(no[ids[i]]?.contains($0.0) ?? false) }
                    h[i] = pick(r, either: either, count: count)
                }
            }
        }
        return hint
    }

    /// Refreshes only the suggestions, for example after naming someone. Groups stay as they are.
    public func refreshSuggestions(_ db: Database) throws { try refresh(db); try Self.cats.refresh(db) }
    private func refresh(_ db: Database) throws {
        let rows = try db.run("SELECT id,embedding,suggested_id,score FROM face WHERE confirmed=0 AND ignored=0 AND model=? AND length(embedding)=1024", [.text(model)])
        var v = [Float](); v.reserveCapacity(rows.count * Self.dim); for r in rows { v += Self.floats(r[1].b) }
        let h = try hints(db, rows.map { $0[0].i }, v)
        try db.transaction { for (i, r) in rows.enumerated() where !Self.same(h[i], r[2], r[3]) { try db.run("UPDATE face SET suggested_id=(SELECT id FROM person WHERE id=?),score=? WHERE id=? AND confirmed=0", [.opt(h[i]?.0), h[i].map { .real(Double($0.1)) } ?? .null, r[0]]) } }
    }

    /// Whether a face's row already says this, so it need not be written again. Most rows do, each time.
    private static func same(_ hint: (Int64, Float)?, _ person: SQLValue, _ score: SQLValue) -> Bool {
        guard let hint else { return person.isNull && score.isNull }
        return !person.isNull && person.i == hint.0 && !score.isNull && score.d == Double(hint.1)
    }

    var beforeSaving: () throws -> Void = {}         // tests: something the user does while faces are being compared
    /// Regroups every unnamed face and refreshes suggestions. Decisions made by the user are not touched, not even ones made while this runs.
    /// A group keeps its number while most of it stays together, so a page that shows a group during a scan keeps showing the same people.
    public func run(_ db: Database) throws { try regroup(db); try Self.cats.regroup(db) }
    private func regroup(_ db: Database) throws {
        let rows = try db.run("""
            SELECT f.id,f.photo_id,f.embedding,f.quality,f.w*(CASE WHEN p.orientation>=5 THEN p.height ELSE p.width END),f.locked,f.cluster_id,f.fit,f.suggested_id,f.score
            FROM face f JOIN photo p ON p.id=f.photo_id WHERE f.confirmed=0 AND f.ignored=0 AND f.model=? AND length(f.embedding)=1024 AND \(Library.listed) ORDER BY f.id
            """, [.text(model)])
        var v = [Float](); v.reserveCapacity(rows.count * Self.dim)
        let items = rows.map { r -> Item in
            v += Self.floats(r[2].b)
            return Item(id: r[0].i, photo: r[1].i, unclear: r[3].d < 0.2 || (r[4].d > 0 && r[4].d < 80), fixed: r[5].i == 1 && !r[6].isNull ? r[6].i : nil)
        }
        let (g, fit) = group(items, v)
        let hint = try hints(db, items.map(\.id), v)
        try beforeSaving()
        try db.transaction {
            var number: [Int: Int64] = [:], used = Set(try db.run("SELECT DISTINCT cluster_id FROM face WHERE locked=1 AND cluster_id IS NOT NULL").map { $0[0].i })
            for (i, it) in items.enumerated() { if let f = it.fixed { number[g[i]] = f } }
            var shared: [[Int64]: Int] = [:]             // [new group, old number]: faces in both
            for (i, r) in rows.enumerated() where !r[6].isNull { shared[[Int64(g[i]), r[6].i], default: 0] += 1 }
            for (k, _) in shared.sorted(by: { ($1.value, $0.key[1], $0.key[0]) < ($0.value, $1.key[1], $1.key[0]) }) where number[Int(k[0])] == nil && used.insert(k[1]).inserted { number[Int(k[0])] = k[1] }
            var next = try db.int("SELECT coalesce(max(cluster_id),0)+1 FROM face")
            for (i, it) in items.enumerated() {
                let c = number[g[i]] ?? { number[g[i]] = next; next += 1; return next - 1 }()
                if !rows[i][6].isNull, rows[i][6].i == c, !rows[i][7].isNull, rows[i][7].d == Double(fit[i]), Self.same(hint[i], rows[i][8], rows[i][9]) { continue }
                try db.run("UPDATE face SET cluster_id=?,fit=?,suggested_id=(SELECT id FROM person WHERE id=? AND NOT EXISTS(SELECT 1 FROM face_rejection WHERE face_id=face.id AND person_id=person.id)),score=? WHERE id=? AND confirmed=0 AND ignored=0 AND locked=? AND cluster_id IS ?",
                           [.int(c), .real(Double(fit[i])), .opt(hint[i]?.0), hint[i].map { .real(Double($0.1)) } ?? .null, .int(it.id), rows[i][5], rows[i][6]])
            }
        }
    }
}

/// Comparing faces takes every processor, which the workers reading photos on the same computer need. While photos wait,
/// it is done on one thread. Asked again before each batch, so that a long run speeds up once the reading is over.
public enum Spread {
    nonisolated(unsafe) public static var photosWaiting: () -> Bool = { false }
    static func run(_ count: Int, _ body: (Int) -> Void) {
        let cores = ProcessInfo.processInfo.activeProcessorCount
        var next = 0
        while next < count {
            if photosWaiting() {
                body(next); next += 1
            } else {
                let from = next, batch = min(2 * cores, count - from)
                DispatchQueue.concurrentPerform(iterations: batch) { body(from + $0) }
                next += batch
            }
        }
    }
}
