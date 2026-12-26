import FaceTagCore
import SwiftUI

/// One photo of a folder, with the faces found on it.
struct FoundPhoto: Identifiable, Sendable {
    struct Box: Identifiable, Sendable { let id: Int64, rect: CGRect, name: String?, guess: String?, ignored: Bool }
    let photo: PhotoRow, boxes: [Box]
    var id: Int64 { photo.id }
}

/// The filters of a folder's page.
private enum Seen: String, CaseIterable {
    case all = "All", faces = "With faces", open = "To name", named = "Named", none = "No faces", unread = "Not read yet", broken = "Not readable"
    func has(_ p: FoundPhoto) -> Bool {
        switch self {
        case .all: true
        case .faces: !p.boxes.isEmpty
        case .open: p.photo.open > 0
        case .named: !p.photo.names.isEmpty
        case .none: p.photo.status == "done" && p.boxes.isEmpty
        case .unread: p.photo.status != "done" && p.photo.status != "error"
        case .broken: p.photo.status == "error"
        }
    }
    var tip: String {
        switch self {
        case .all: "Every photo in the folder"
        case .faces: "Photos where a face was found"
        case .open: "Photos with a face that still needs a name"
        case .named: "Photos with a name"
        case .none: "Read, and no face found"
        case .unread: "Still waiting to be read"
        case .broken: "Photos that could not be read"
        }
    }
}

/// Everything found in one folder: every photo, with the face boxes and names drawn on it. Opened by clicking the folder in the sidebar.
struct FolderView: View {
    @Environment(Model.self) private var m
    let root: RootRow
    @State private var all: [FoundPhoto] = []
    @State private var loaded = false
    @State private var show = Seen.all
    @State private var search = ""
    @AppStorage("thumbs") private var thumbs = 1.0          // the Size slider
    var body: some View {
        let q = search.trimmingCharacters(in: .whitespaces)
        let rows = all.filter { p in show.has(p) && (q.isEmpty || p.photo.file.localizedStandardContains(q) || p.photo.names.contains { $0.localizedStandardContains(q) }) }
        let boxes = all.reduce(0) { $0 + $1.boxes.count }, named = all.reduce(0) { $0 + $1.boxes.filter { $0.name != nil }.count }
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(root.name).font(.title2.bold()).lineLimit(1).help(root.path)
                    if loaded { Text("\(all.count) \(all.count == 1 ? "photo" : "photos"), \(boxes) \(boxes == 1 ? "face" : "faces") found, \(named) named").foregroundStyle(Theme.dim) }
                    Spacer()
                    TextField("File name or person", text: $search).textFieldStyle(.roundedBorder).frame(width: 220).help("Type a file name or a person to show only those photos")
                }
                HStack(spacing: 6) {
                    ForEach(Seen.allCases, id: \.self) { f in
                        let n = all.count { f.has($0) }
                        if n > 0 || f == .all || f == show { chip(f, n) }
                    }
                    Spacer()
                }
            }.padding(.horizontal, 12).padding(.vertical, 8).background(Theme.panel)
            Divider()
            if rows.isEmpty {
                ContentUnavailableView(!loaded ? "Reading…" : all.isEmpty ? "No photos" : "No photos here", systemImage: "photo.on.rectangle", description: Text(!loaded || all.isEmpty ? "" : "Choose another filter above, or clear the search.")).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 210 * thumbs), spacing: 12, alignment: .bottom)], spacing: 18) {
                        ForEach(rows) { FoundTile(found: $0) }
                    }.padding(14)
                }
            }
        }
        .navigationTitle(root.name)
        .task(id: m.version) { let r = await m.found(root: root.id); if !Task.isCancelled, let r { all = r; loaded = true } }
    }
    private func chip(_ f: Seen, _ n: Int) -> some View {
        Button { show = f } label: {
            HStack(spacing: 5) { Text(f.rawValue).fontWeight(f == show ? .semibold : .regular); Text("\(n)").monospacedDigit().foregroundStyle(f == show ? .black.opacity(0.6) : Theme.dim) }
                .lineLimit(1).fixedSize().padding(.horizontal, 10).padding(.vertical, 4).foregroundStyle(f == show ? .black : Theme.text).background(f == show ? Theme.orange : Theme.raised, in: RoundedRectangle(cornerRadius: 4)).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(f == show ? .isSelected : []).help(f.tip)
    }
}

/// A photo with its boxes drawn on it. A click opens it; a click on a box opens it with that face chosen.
private struct FoundTile: View {
    @Environment(Model.self) private var m
    let found: FoundPhoto
    @State private var img: CGImage?
    @State private var gone = false
    var body: some View {
        let p = found.photo, file = (p.file as NSString).lastPathComponent
        let state = p.status == "error" ? "Not readable" : p.status != "done" ? "Not read yet" : found.boxes.isEmpty ? "No faces" : "\(found.boxes.count) \(found.boxes.count == 1 ? "face" : "faces")"
        VStack(alignment: .leading, spacing: 3) {
            Color.black.opacity(0.25).aspectRatio(1.5, contentMode: .fit)
                .overlay {
                    if let img { Image(decorative: img, scale: 1).resizable().scaledToFit().overlay { boxes } }
                    else if gone { Image(systemName: "photo").foregroundStyle(Theme.dim) }
                }
                .clipShape(RoundedRectangle(cornerRadius: Theme.radius))
                .contentShape(Rectangle())
                .onTapGesture { open(nil) }
                .help([file, state, p.names.joined(separator: ", "), "Click to see it large"].filter { !$0.isEmpty }.joined(separator: "\n"))
            Text(p.names.isEmpty ? state : p.names.joined(separator: ", ")).font(.caption).foregroundStyle(p.names.isEmpty ? Theme.dim : Theme.text).lineLimit(1)
            Text(file).font(.caption2).foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.middle)
        }
        .accessibilityElement(children: .ignore).accessibilityLabel("\(file), \(p.names.isEmpty ? state : p.names.joined(separator: ", "))").accessibilityAddTraits(.isButton).accessibilityAction { open(nil) }
        .task { if let i = m.small(p.path) { img = i; return }; try? await Task.sleep(for: .milliseconds(60)); if Task.isCancelled { return }; let i = await m.tile(p.path); if !Task.isCancelled { img = i; gone = i == nil } }
    }
    private var boxes: some View {
        GeometryReader { g in
            ForEach(found.boxes) { b in
                let w = b.rect.width * g.size.width, h = b.rect.height * g.size.height
                let colour = b.name != nil ? Theme.good : b.ignored ? Theme.dim : .white.opacity(0.8)
                Rectangle().strokeBorder(colour, style: StrokeStyle(lineWidth: 1.5, dash: b.ignored ? [3, 3] : []))
                    .overlay(alignment: .topLeading) {
                        if let t = b.name ?? b.guess.map({ $0 + "?" }) {
                            Text(t).font(.system(size: 10, weight: .medium)).foregroundStyle(b.name != nil ? .white : Theme.orange).lineLimit(1).fixedSize().padding(.horizontal, 3).background(.black.opacity(0.7)).offset(y: -14)
                        }
                    }
                    .frame(width: w, height: h).contentShape(Rectangle())
                    .onTapGesture { open(b.id) }
                    .help(b.name ?? (b.ignored ? "Ignored face" : b.guess.map { "Looks like \($0)" } ?? "Not named yet"))
                    .position(x: b.rect.midX * g.size.width, y: (1 - b.rect.midY) * g.size.height)
            }
        }
    }
    private func open(_ face: Int64?) { m.startFace = face; m.photo = found.photo }
}

extension Model {
    /// Every photo of a folder with its boxes, read beside everything else: a large folder takes a moment.
    func found(root: Int64) async -> [FoundPhoto]? {
        let path = dbPath
        let r = await Task.detached { () -> Result<[FoundPhoto], Error> in
            Result {
                let lib = Library(db: try Database(path: path)), id: [SQLValue] = [.int(root)]
                let here = Set(try lib.db.run("SELECT id FROM photo WHERE root_id=? AND missing=0", id).map { $0[0].i })
                var boxes: [Int64: [FoundPhoto.Box]] = [:]
                for f in try lib.db.run("""
                    SELECT f.photo_id,f.id,f.x,f.y,f.w,f.h,f.confirmed,f.ignored,n.name,s.name FROM face f JOIN photo p ON p.id=f.photo_id
                    LEFT JOIN person n ON n.id=f.person_id LEFT JOIN person s ON s.id=f.suggested_id
                    WHERE p.root_id=? AND p.missing=0 AND f.stale=0 AND f.ignored<>2 ORDER BY f.x
                    """, id) {
                    let confirmed = f[6].i == 1, ignored = f[7].i != 0
                    boxes[f[0].i, default: []].append(.init(id: f[1].i, rect: CGRect(x: f[2].d, y: f[3].d, width: f[4].d, height: f[5].d),
                        name: confirmed && !f[8].isNull ? f[8].s : nil, guess: !confirmed && !ignored && !f[9].isNull ? f[9].s : nil, ignored: ignored))
                }
                return try lib.photos().filter { here.contains($0.id) }.map { FoundPhoto(photo: $0, boxes: boxes[$0.id] ?? []) }
            }
        }.value
        switch r { case .success(let p): return p; case .failure(let e): error = "\(e)"; return nil }
    }
}
