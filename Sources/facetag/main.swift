import FaceTagCore
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
let support = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/FaceTag")
let env = ProcessInfo.processInfo.environment
let dbPath = env["FACETAG_DB"] ?? support.appendingPathComponent("facetag.sqlite").path
let model = URL(fileURLWithPath: env["FACETAG_MODEL"] ?? support.appendingPathComponent("FaceEmbedding.mlpackage").path)
let a = Array(CommandLine.arguments.dropFirst())
func usage() -> Never { print("facetag scan FOLDER [readers] | again FOLDER | moved OLD NEW | remove FOLDER | status | groups | name GROUP NAME | suggest | plan FOLDER | write FOLDER\nplan only shows changes; write creates or updates .xmp files in FOLDER"); exit(2) }
do {
    guard let cmd = a.first else { usage() }
    let db = try Database(path: dbPath); let settled = try Runs(db: db, model: model).recover()
    if settled > 0 { print("finished \(settled) interrupted writes or undos first; this can change .xmp files") }
    switch (cmd, a.count) {
    case ("scan", 2...3):
        let (id, r) = Runs(db: db, model: model).scan(a[1], readers: a.count > 2 ? min(16, max(1, Int(a[2]) ?? 8)) : 8) { print("\($0) \($1.done)/\($1.total) faces \($1.faces)") }
        print(r.text(id: id)); if r.status == "failed" { exit(1) }
    case ("again", 2):
        guard let r = try Library(db: db).roots().first(where: { $0.path == Scanner.clean(a[1]) }) else { throw DBError(description: "scan this folder first") }
        try Library(db: db).lookAgain(root: r.id); let (id, rep) = Runs(db: db, model: model).scan(r.path, readers: 4); print(rep.text(id: id)); if rep.status == "failed" { exit(1) }
    case ("moved", 3): print("moved: \(try Scanner(db: db).relocate(from: a[1], to: a[2])) photos checked")
    case ("remove", 2):
        guard let r = try Library(db: db).roots().first(where: { $0.path == Scanner.clean(a[1]) }) else { throw DBError(description: "not in the list") }
        try Library(db: db).remove(root: r); print("removed from the list; \(settled > 0 ? "apart from the interrupted work above, " : "")no files were changed")
    case ("groups", 1): for g in try Library(db: db).groups(minFaces: 2) { print("\(g.id)\t\(g.faces) faces\t\(g.photos) photos\t\(g.suggestedName ?? "")") }
    case ("name", 3):
        let l = Library(db: db), f = try l.faces(group: Int64(a[1]) ?? 0).map(\.id); _ = try l.name(f, a[2]); print("named \(f.count) faces")
    case ("suggest", 1): try Clusterer().refreshSuggestions(db); print("suggested \(try db.int("SELECT count(*) FROM face WHERE suggested_id IS NOT NULL AND confirmed=0")) faces")
    case ("plan", 2), ("write", 2):
        guard let r = try Library(db: db).roots().first(where: { $0.path == Scanner.clean(a[1]) }) else { throw DBError(description: "scan this folder first") }
        let items = try SidecarWriter(db: db, root: r).plan()
        if cmd == "plan" { for i in items { print("\(i.status.rawValue)\t\(i.sidecar)\t+\(i.added.joined(separator: ", "))\t-\(i.removed.joined(separator: ", "))\t\(i.note)") } }
        else { let (id, rep) = Runs(db: db, model: model).write(items, root: r); print(rep.text(id: id)) }
    case ("status", 1):
        for (n, q) in [("folders", "SELECT count(*) FROM library_root WHERE removed=0"), ("done", "SELECT count(*) FROM photo WHERE status='done'"), ("pending", "SELECT count(*) FROM photo WHERE status='pending'"), ("errors", "SELECT count(*) FROM photo WHERE status='error'"), ("missing", "SELECT sum(missing) FROM photo"), ("faces", "SELECT count(*) FROM face"), ("shared-xmp", "SELECT count(*) FROM (SELECT 1 FROM photo WHERE missing=0 GROUP BY root_id,stem HAVING count(*)>1)")] { print(n, try db.int(q)) }
    default: usage()
    }
} catch { print("error: \(error)"); exit(1) }
