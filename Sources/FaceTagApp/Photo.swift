import FaceTagCore
import SwiftUI

/// All photos as pictures, with the chosen one large beside them.
struct PhotosView: View {
    @Environment(Model.self) private var m
    @State private var all: [PhotoRow] = []
    @State private var rows: [PhotoRow] = []
    @State private var search = ""
    @State private var show = PhotoFilter.all
    @State private var who = ""              // only photos with this person; "" is everyone
    @State private var people: [(name: String, photos: Int)] = []
    @State private var picked = Set<Int64>()
    @State private var at: Int64?            // the photo shown large
    @AppStorage("thumbs") private var thumbs = 1.0          // the Size slider
    @State private var width: CGFloat = 360
    private var across: Int { max(1, Int((width - 20 + 8) / (112 * thumbs + 8))) }
    @State private var me = UUID()
    @FocusState private var keys: Bool
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) { ForEach(PhotoFilter.allCases, id: \.self) { f in let n = all.count { f.has($0) && has($0) }; if n > 0 || f == show || ![.held, .unread].contains(f) { chip(f, n) } }
                let lists = FaceList.allCases.filter { m.count($0) > 0 }
                if !lists.isEmpty { Divider().frame(height: 18).padding(.horizontal, 4); Text("Faces:").foregroundStyle(Theme.dim).fixedSize(); ForEach(lists, id: \.self) { l in
                    chip(l.rawValue, m.count(l), on: m.list == l) { m.list = l }.help(l == .likely ? "Unnamed faces that look like someone you have named. Confirm many at once" : "Faces you chose to ignore. Restore them here")
                } }
                Spacer() }.padding(.horizontal, 12).padding(.vertical, 8).background(Theme.panel)
            Divider()
            if let l = m.list { FaceListView(list: l, search: search).id(l) }
            else if rows.isEmpty { ContentUnavailableView(all.isEmpty ? "No photos" : "No photos here", systemImage: "photo.on.rectangle", description: Text(all.isEmpty ? "Scan a folder first." : search.isEmpty ? "Choose another filter above." : "Nothing matches “\(search)”.")).frame(maxWidth: .infinity, maxHeight: .infinity) }
            else {
                // Fixed shares: a split view kept the photo at its ideal width and ran past the edges of the window.
                GeometryReader { g in HStack(spacing: 0) {
                    grid.frame(width: min(max(262, g.size.width * 0.36), 620))
                    Divider()
                    Group {
                        if picked.count > 1 { several }
                        else if let p = rows.first(where: { $0.id == at }) { PhotoView(photo: p, inPage: true, across: across, step: move).id(p.id) }
                        else { Color.clear }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } }
            }
        }
        .navigationTitle("Photos").searchable(text: $search, prompt: "File name or person").onAppear { Tips.search("Type a file name or a person to show only those photos") }
        .toolbar { if !people.isEmpty { Picker("Person", selection: $who) { Text("Everyone").tag(""); Divider(); ForEach(people, id: \.name) { Text("\($0.name) (\($0.photos))").tag($0.name) } }.pickerStyle(.menu).help("Show only photos in which this person is named") } }
        .onAppear { load(); keys = true; m.walk(.photos, me) { x, y in move(x + y * across) } }.onDisappear { m.walk(.photos, me, nil) }.onChange(of: picked, initial: true) { m.chosen = Array(picked) }.onChange(of: m.version) { load() }.onChange(of: search) { filter() }.onChange(of: show) { filter() }.onChange(of: who) { m.list = nil; if !who.isEmpty, !all.contains(where: { show.has($0) && has($0) }) { show = .all }; filter() }
    }
    func chip(_ f: PhotoFilter, _ n: Int) -> some View {
        let warn = f == .held || (f == .unread && m.scanning == nil)
        return chip(f.rawValue, n, on: m.list == nil && f == show, warn: warn) { show = f; m.list = nil }
            .help([.open: "Photos with faces that still need a name", .named: "Photos with at least one named person", .none: "Photos that were read, but no face was found", .held: "Another photo now has this file name. Say whether the old names still fit", .unread: "Not read yet, or could not be read"][f] ?? "All photos in the listed folders")
    }
    func chip(_ name: String, _ n: Int, on: Bool, warn: Bool = false, _ pick: @escaping () -> Void) -> some View {
        Button(action: pick) { HStack(spacing: 5) { Text(name).fontWeight(on ? .semibold : .regular); Text("\(n)").monospacedDigit().foregroundStyle(on ? .black.opacity(0.6) : Theme.dim) }.lineLimit(1).fixedSize().padding(.horizontal, 10).padding(.vertical, 4).foregroundStyle(on ? .black : warn ? Theme.warn : Theme.text).background(on ? Theme.orange : Theme.raised, in: RoundedRectangle(cornerRadius: 4)).contentShape(Rectangle()) }
            .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
    var grid: some View {
        ScrollViewReader { to in
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 112 * thumbs), spacing: 8, alignment: .top)], spacing: 10) { ForEach(rows) { p in PhotoTile(photo: p, on: picked.contains(p.id)).id(p.id).onTapGesture { click(p.id) } } }.padding(10)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .focusable().focusEffectDisabled().focused($keys)
            .onMoveCommand { move([.left: -1, .right: 1, .up: -across, .down: across][$0] ?? 0) }
            .onChange(of: at) { if let at { to.scrollTo(at) } }
        }
    }
    /// Several photos chosen: what can be done to all of them.
    var several: some View {
        VStack(spacing: 14) {
            Text("\(picked.count) photos selected").font(.title2.bold())
            HStack { Text("Someone who is in all of them:"); NameField(button: "Add", tip: "Add this person to all selected photos, without a box") { n in m.act { try m.lib.tag(photos: Array(picked), name: n) } } }
            Button("Rescan for Faces") { m.rescan(photos: Array(picked)) }.disabled(m.busy != nil).help("Look again, more thoroughly, for faces in the selected photos. Names stay.")
            Text("Press 1 to 5 to give them all stars, 0 to clear. Click one photo to see it large.").foregroundStyle(Theme.dim)
        }.padding(20)
    }
    func click(_ id: Int64) {
        keys = true; let k = NSEvent.modifierFlags
        if k.contains(.command) { picked.formSymmetricDifference([id]); if picked.isEmpty { picked = [id] }; at = picked.contains(id) ? id : rows.first { picked.contains($0.id) }?.id }
        else if k.contains(.shift), let a = rows.firstIndex(where: { $0.id == at }), let b = rows.firstIndex(where: { $0.id == id }) { picked = Set(rows[min(a, b)...max(a, b)].map(\.id)) }
        else { picked = [id]; at = id }
    }
    func move(_ n: Int) {
        guard n != 0, let i = rows.firstIndex(where: { $0.id == at }) else { return }
        let j = min(max(i + n, 0), rows.count - 1); if abs(n) > 1, i + n < 0 || i + n >= rows.count { return }; at = rows[j].id; picked = [rows[j].id]; keys = true      // a photo with a face to name then moves the cursor to that face
        m.prepare([j + n.signum(), j + 2 * n.signum()].filter(rows.indices.contains).map { rows[$0].path })        // the next ones are ready when they are reached
    }
    func has(_ p: PhotoRow) -> Bool { who.isEmpty || p.names.contains(who) }
    func load() {
        m.attempt { all = try m.lib.photos() }
        var n: [String: Int] = [:]; for p in all { for x in Set(p.names) { n[x, default: 0] += 1 } }
        people = n.map { ($0.key, $0.value) }.sorted { $0.0.localizedStandardCompare($1.0) == .orderedAscending }
        if !who.isEmpty, n[who] == nil { who = "" }        // renamed, or no longer in any photo
        filter(stay: true)
    }
    /// `stay` keeps the open photo in the list although it no longer fits, for example after its last face was named.
    func filter(stay: Bool = false) {
        let q = search.trimmingCharacters(in: .whitespaces); var r = all.filter { p in show.has(p) && has(p) && (q.isEmpty || p.file.localizedStandardContains(q) || p.names.contains { $0.localizedStandardContains(q) }) }
        if stay, let at, !r.contains(where: { $0.id == at }), rows.contains(where: { $0.id == at }), let i = all.firstIndex(where: { $0.id == at }) { let before = Set(all[..<i].map(\.id)); r.insert(all[i], at: r.firstIndex { !before.contains($0.id) } ?? r.count) }
        rows = r; picked.formIntersection(r.map(\.id))
        if !r.contains(where: { $0.id == at }) { at = r.first?.id }; if picked.isEmpty, let at { picked = [at] }
    }
}

/// A small picture of a photo, with who is in it.
struct PhotoTile: View {
    @Environment(Model.self) private var m
    let photo: PhotoRow, on: Bool; var hint = "Click to see it large. Command- or Shift-click selects several."
    @State private var img: CGImage?
    @State private var gone = false
    @State private var stars = 0
    @State private var info: [String] = []      // read with the picture, so it is there when the pointer arrives
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Color.black.opacity(0.25).aspectRatio(1.25, contentMode: .fit)
                .overlay { if let img { Image(decorative: img, scale: 1).resizable().scaledToFit() } else if gone { Image(systemName: "photo").foregroundStyle(Theme.dim) } }
                .overlay(alignment: .bottomTrailing) { badge.font(.caption2.weight(.semibold)).padding(.horizontal, 5).padding(.vertical, 1).background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: Theme.radius)).padding(4) }
                .overlay(alignment: .bottomLeading) { if stars > 0 { StarsText(n: stars).font(.caption2).padding(.horizontal, 4).padding(.vertical, 1).background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: Theme.radius)).padding(4) } }
                .clipShape(RoundedRectangle(cornerRadius: Theme.radius)).overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(on ? Theme.orange : .clear, lineWidth: 3))
            Text(photo.names.isEmpty ? (photo.file as NSString).lastPathComponent : photo.names.joined(separator: ", ")).font(.caption).foregroundStyle(photo.names.isEmpty ? Theme.dim : Theme.text).lineLimit(1).truncationMode(photo.names.isEmpty ? .middle : .tail)
        }
        .contentShape(Rectangle()).accessibilityElement(children: .ignore).accessibilityLabel("\(photo.file), \(photo.names.joined(separator: ", "))").accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton).help(tip)       // last, or the pointer gets nothing
        .task { if let i = m.small(photo.path) { img = i; return }; try? await Task.sleep(for: .milliseconds(60)); if Task.isCancelled { return }; img = await m.tile(photo.path); gone = img == nil }
        .task(id: m.changes) { try? await Task.sleep(for: .milliseconds(90)); if Task.isCancelled { return }; let i = await m.info(photo.path, photo.id); if !Task.isCancelled { info = i.lines; stars = i.stars } }
    }
    var tip: String {
        let state = photo.held ? "Another photo now has this file name. Say whether the old names still fit." : photo.status == "error" ? "This photo could not be read" : photo.status != "done" ? "Not read yet" : photo.open > 0 ? "\(photo.open) \(photo.open == 1 ? "face" : "faces") to name" : photo.faces == 0 && photo.names.isEmpty ? "No faces found" : ""
        return ([photo.file, photo.names.joined(separator: ", "), state] + info + [hint, "Press 1 to 5 for stars, 0 to clear."]).filter { !$0.isEmpty }.joined(separator: "\n")
    }
    @ViewBuilder var badge: some View {
        if photo.held { Text("Replaced").foregroundStyle(Theme.warn) } else if photo.status == "error" { Text("Not readable").foregroundStyle(Theme.warn) } else if photo.status != "done" { Text("Not read yet").foregroundStyle(Theme.dim) }
        else if photo.open > 0 { Text("\(photo.open) to name").foregroundStyle(Theme.orange) } else if photo.faces > 0 || !photo.names.isEmpty { Image(systemName: "checkmark").foregroundStyle(Theme.good) }
    }
}

/// The whole photo with its boxes. Drag to add a missed face; drag a corner of the chosen box to resize it.
struct PhotoView: View {
    @Environment(Model.self) private var m
    @Environment(\.dismiss) private var dismiss
    let photo: PhotoRow; var inPage = false        // in the Photos page, or a window of its own
    var across = 1                                  // photos in a row, for the arrow keys
    var step: (Int) -> Void = { _ in }
    @State private var near = ""         // name being typed at the face
    @State private var focus = 1
    @State private var first = true
    @State private var img: CGImage?
    @State private var note = "Loading…"
    @State private var faces: [FaceRow] = []
    @State private var tags: [(Int64, String)] = []
    @State private var at: Int64?
    @State private var draft: CGRect?
    @State private var drag: CGRect?
    @State private var hints: [(Int64, String, Float)] = []
    @State private var held = false
    @State private var old = false       // the sidecar still has the names of the photo that was replaced
    @State private var working = false
    @State private var found = ""        // result of looking again
    @State private var info: [String] = []
    @State private var stars = 0
    @State private var typing = false    // a name is being typed: it must not end up on another face
    @State private var change: Renaming?     // waiting for: this face, or all of that person
    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
            HStack { if inPage { Button { step(-1) } label: { Image(systemName: "chevron.left") }.accessibilityLabel("Previous photo").help("Previous photo (left arrow key)"); Button { step(1) } label: { Image(systemName: "chevron.right") }.accessibilityLabel("Next photo").help("Next photo (right arrow key)") }; Text((photo.file as NSString).lastPathComponent).font(.headline).lineLimit(1).truncationMode(.middle).help(photo.path); StarsText(n: stars); Spacer(); Text(found).foregroundStyle(Theme.dim); Button(m.busy == "Looking for faces" ? "Looking…" : "Rescan for Faces") { found = ""; Task { found = await m.rescan(photo: photo.id) ?? "" } }.disabled(m.busy != nil).help("Look again, more thoroughly, for faces in this photo. Names stay."); if !inPage { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).help("Close this photo (Esc)") } }
                // Always two lines high, so the photo keeps its size from one to the next.
                Text(photo.path).font(.caption).foregroundStyle(Theme.dim).lineLimit(2, reservesSpace: true).truncationMode(.middle).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).help(photo.path)
            }.padding(12)
            if held {
                HStack { Label("A different photo now has this file name. Do the old names (green) still fit?\(old ? " Its .xmp file still has them: decide here, then write names again before you import it." : "")", systemImage: "exclamationmark.triangle").foregroundStyle(Theme.warn); Spacer(); Button("Remove Old Names") { m.act { try m.lib.clearNames(photo: photo.id) } }.help("Take the old names off this photo"); Button("Keep Names") { m.act { try m.lib.keepNames(photo: photo.id) } }.help("The names still fit the new photo") }.padding(12)
            }
            if let i = img { picture(i, true) } else if let i = m.small(photo.path) { picture(i, false) } else { Text(note).foregroundStyle(Theme.dim).frame(maxWidth: .infinity, maxHeight: .infinity) }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                if let d = draft, let img { HStack { Text("Who is in the new box?"); NameField(button: "Add", tip: "Name the new box", disabled: working) { n in guard m.valid(n) else { return false }; working = true; Task { if await m.addFace(photo, img, d, n) { draft = nil }; working = false }; return true }; Button("Cancel") { draft = nil }.help("Remove the new box") } }
                else if let f = faces.first(where: { $0.id == at }) {
                    HStack {
                        Thumb(face: f.id, size: 40).help("The chosen face"); Text(f.name ?? (f.ignored ? "Ignored face" : "Unknown face"))
                        NameField(button: f.name == nil ? "Name" : "Change", tip: f.name == nil ? "Name the chosen face" : "Give the chosen face another name", typing: $typing) { n in name(f, n) }
                        if let p = f.person { Button("Not \(f.name ?? "")") { m.act { try m.lib.reject([f.id], person: p) } }.help("This face is not \(f.name ?? "this person"). It becomes unnamed again.") } else { Button(f.ignored ? "Restore" : "Ignore") { if f.ignored { m.act { try m.lib.ignore([f.id], false) } } else { ignore(f) } }.help(f.ignored ? "Offer this face for naming again" : "Stop offering this face for naming. Find it again in Photos, Ignored.") }
                        Button("Delete Tag") { delete(f) }.help(DeleteChip.help)
                        Spacer(minLength: 0)
                    }
                } else { Text("Point at a face to name it. Drag on the photo to add a face that was missed. Press 1 to 5 for stars, 0 to clear.").foregroundStyle(Theme.dim) }
                HStack { Text("In the photo, face not visible:"); ForEach(tags, id: \.0) { t in Button { m.act { try m.lib.untag(photo: photo.id, person: t.0) } } label: { Label(t.1, systemImage: "xmark.circle") }.controlSize(.small).help("Remove \(t.1) from this photo") }; NameField(button: "Add", tip: "Add someone who is in the photo but whose face cannot be seen") { n in m.act { try m.lib.tag(photos: [photo.id], name: n) } }; Spacer() }
                KeywordRow(photo: photo.id, typing: $typing)
            }.padding(12).background(Theme.panel)
        }
        .frame(minWidth: inPage ? nil : 860, idealWidth: inPage ? nil : 1080, minHeight: inPage ? nil : 620, idealHeight: inPage ? nil : 780)
        .task { let r = await m.image(photo.path, 2048); if Task.isCancelled { return }; img = r; if r == nil { note = "This photo cannot be opened. Is the drive connected?" } }
        .task(id: m.changes) { let i = await m.info(photo.path, photo.id); if !Task.isCancelled { info = i.lines; stars = i.stars } }
        .onAppear(perform: load).onChange(of: m.version) { load() }.onChange(of: at) { near = ""; load(); focus += 1 }
        .asks($change)
        .alert("FaceTag", isPresented: Binding(get: { !inPage && m.error != nil }, set: { if !$0 { m.error = nil } })) { Button("OK") {} } message: { Text(m.error ?? "") }
    }
    func name(_ f: FaceRow, _ n: String) -> Bool { if Model.doubled { return false }; if let c = m.renaming(f, n) { change = c; return true }; let ok = m.act { try m.lib.name([f.id], n) }; if ok, !f.confirmed { near = ""; next(); if at == nil, inPage { step(1) } }; return ok }
    func delete(_ f: FaceRow) { if !Model.doubled, m.act({ try m.lib.delete([f.id]) }) { onward(f) } }
    func ignore(_ f: FaceRow) { if !Model.doubled, m.act({ try m.lib.ignore([f.id]) }) { onward(f) } }
    /// After a tag was deleted or ignored (naming does the same): the next unnamed face in this photo, and only if there is none, in the Photos page, the next photo.
    func onward(_ f: FaceRow) { if let n = ((try? m.lib.faces(photo: photo.id)) ?? []).open(after: f) { at = n } else { at = nil; if inPage { step(1) } } }
    /// On to the next face here that still needs a name, if there is one.
    func next() { at = ((try? m.lib.faces(photo: photo.id)) ?? []).first { !$0.confirmed && !$0.ignored }?.id }
    func load() { if first { first = false; next(); if let s = m.startFace { m.startFace = nil; at = s } }; m.attempt { faces = try m.lib.faces(photo: photo.id); if let a = at, !faces.contains(where: { $0.id == a }) { at = nil }; tags = try m.lib.photoTags(photo.id); held = try m.lib.photo(photo.id)?.held ?? false; old = held && m.outdated(photo.id)
        let here = Library.complete(faces)
        hints = try faces.first(where: { $0.id == at && !$0.confirmed }).map(\.id).map { try Clusterer().candidates(m.lib.db, face: $0) }?.filter { !here.contains($0.0) }.prefix(3).compactMap { c in m.people.first { $0.id == c.0 }.map { (c.0, $0.name, c.1) } } ?? [] } }

    /// `ready` is false while only the small picture is there: boxes drawn on that would be too rough.
    func picture(_ img: CGImage, _ ready: Bool) -> some View {
        GeometryReader { g in
            let k = min(g.size.width / CGFloat(img.width), g.size.height / CGFloat(img.height)), s = CGSize(width: CGFloat(img.width) * k, height: CGFloat(img.height) * k)
            func view(_ b: CGRect) -> CGRect { CGRect(x: b.minX * s.width, y: (1 - b.maxY) * s.height, width: b.width * s.width, height: b.height * s.height) }
            func norm(_ r: CGRect) -> CGRect { CGRect(x: r.minX / s.width, y: 1 - r.maxY / s.height, width: r.width / s.width, height: r.height / s.height) }
            func rect(_ a: CGPoint, _ b: CGPoint) -> CGRect { CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y)) }
            let c = faces.first { $0.id == at }.map { view($0.box) }, open = faces.contains { $0.id == at && !$0.confirmed && !$0.ignored }
            let spot = open ? c.map { NameAtFace.place($0, s) } : nil
            // Where the buttons of the chosen face are.
            let handle = c.map { CGRect(x: $0.maxX - 7, y: $0.maxY - 7, width: 14, height: 14) }, chips = spot?.rect
            let avoid = [handle, c.map { Placing.cross($0, in: s) }, chips].compactMap { $0 }, others = faces.filter { $0.id != at }.map { view($0.box) }
            let buttons = avoid + (c.map { open ? [IgnoreChip.place(face: $0, avoid: avoid, others: others, all: s)] : [] } ?? [])
            return ZStack(alignment: .topLeading) {
                Image(img, scale: 1, label: Text(photo.file)).resizable().frame(width: s.width, height: s.height)
                    .gesture(DragGesture(minimumDistance: 6).onChanged { drag = norm(rect($0.startLocation, $0.location)) }.onEnded { v in drag = nil; let b = norm(rect(v.startLocation, v.location)); if b.width > 0.005, b.height > 0.005 { at = nil; draft = b } })
                    .onTapGesture { at = nil; draft = nil }.help(([photo.file] + info + ["Drag a box around a face that was missed", "Press 1 to 5 for stars, 0 to clear."]).joined(separator: "\n"))
                if let c, draft == nil, drag == nil, let f = faces.first(where: { $0.id == at }) { CloseUp(img: img, face: f.box, shown: c, keep: others + [c] + buttons, all: s) }
                ForEach(faces) { f in
                    let r = view(f.box), on = f.id == at
                    Rectangle().strokeBorder(on ? Theme.orange : f.confirmed ? Theme.good : f.ignored ? Theme.dim : Theme.text, lineWidth: on ? 3 : 2).contentShape(Rectangle())
                        .overlay(alignment: .topLeading) { if let n = f.name ?? (on ? nil : f.ignored ? "Ignored" : m.guess(f, faces)) { Text(n).font(.caption).padding(.horizontal, 4).background(.black.opacity(0.65)).foregroundStyle(f.confirmed || f.ignored ? .white : Theme.orange).fixedSize().offset(y: -18) } }
                        .overlay(alignment: .bottomTrailing) { if on { Circle().fill(Theme.orange).frame(width: 14, height: 14).offset(x: 7, y: 7).gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("photo")).onChanged { drag = norm(rect(r.origin, $0.location)) }.onEnded { v in drag = nil; let b = norm(rect(r.origin, v.location)); Task { await m.resize(f.id, img, b) } }) } }
                        .frame(width: r.width, height: r.height).offset(x: r.minX, y: r.minY).onTapGesture { draft = nil; at = f.id }.contextMenu { Button("Delete Tag", role: .destructive) { delete(f) }.help(DeleteChip.help) }.help(f.tip(m.guess(f, faces), on ? "Drag the dot at the lower right to resize the box" : "Point here to choose this face"))
                }
                if let c, draft == nil, drag == nil, let f = faces.first(where: { $0.id == at }), !f.confirmed, !f.ignored {
                    IgnoreChip(face: c, avoid: avoid, others: others, all: s) { ignore(f) }
                }
                if let c, draft == nil, drag == nil, let f = faces.first(where: { $0.id == at }) { DeleteChip(face: c, all: s) { delete(f) } }
                if let spot, draft == nil, drag == nil, let f = faces.first(where: { $0.id == at }) { NameAtFace(hint: "Who is this?", text: $near, likely: hints.map(\.1), focus: focus, spot: spot, help: { "This is \($0)" }, use: { _ = name(f, $0) }, cancel: { near = "" }, arrows: inPage ? { x, y in step(x + y * across) } : nil) }
                if let d = drag ?? draft { let r = view(d); Rectangle().strokeBorder(Theme.orange, style: StrokeStyle(lineWidth: 2, dash: [5])).frame(width: r.width, height: r.height).offset(x: r.minX, y: r.minY).allowsHitTesting(false) }
            }
            .frame(width: s.width, height: s.height)
            .modifier(Pointing(under: { Placing.face(under: $0, boxes: faces.map { ($0.id, view($0.box)) }, buttons: buttons, was: $1) }, ready: { ready && draft == nil && drag == nil && !typing && near.isEmpty && !working && change == nil }) { at = $0 })
            .allowsHitTesting(ready).coordinateSpace(.named("photo")).frame(maxWidth: .infinity, maxHeight: .infinity)
        }.background(Theme.back)
    }
}

/// The photo's keywords other than the names shown on it, as its .xmp file has them. Click one to change or remove it.
struct KeywordRow: View {
    @Environment(Model.self) private var m
    let photo: Int64; @Binding var typing: Bool       // while typing here, pointing at a face must not take the cursor away
    @State private var words: [String] = []
    @State private var changing: String?
    @State private var text = ""
    @State private var new = ""
    @FocusState private var field: Bool
    var body: some View {
        HStack {
            Text("Keywords:").help("The other keywords in this photo's .xmp file. Names are changed on the face, or above.")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(words, id: \.self) { w in
                        Menu(w) { Button("Change…") { text = w; changing = w }.help("Type another word for \(w)"); Button("Remove") { set(w, "") }.help("Take \(w) off this photo") }.fixedSize().controlSize(.small).help("Change or remove the keyword \(w)")
                    }
                    if words.isEmpty { Text("none").foregroundStyle(Theme.dim) }
                }
            }.fixedSize(horizontal: false, vertical: true)
            if let w = changing {
                TextField("Keyword", text: $text).frame(width: 180).focused($field).onAppear { field = true }.onSubmit { change(w) }.onExitCommand { changing = nil }.help("Change \(w), then press Return. Esc leaves it as it is.")
                Button("Change") { change(w) }.disabled(text.trimmingCharacters(in: .whitespaces).isEmpty).help("Change \(w) to what is typed")
                Button("Cancel") { changing = nil }.help("Leave \(w) as it is")
            } else {
                TextField("Add a keyword", text: $new).frame(width: 180).focused($field).onSubmit(add).help("Type a keyword and press Return")
                Button("Add", action: add).disabled(new.trimmingCharacters(in: .whitespaces).isEmpty).help("Add this keyword to the photo")
            }
        }
        .onChange(of: field) { typing = field }
        .task(id: "\(photo) \(m.version)") { words = (try? m.lib.keywords(photo: photo)) ?? [] }
        .onChange(of: photo) { changing = nil; new = "" }
    }
    private func set(_ old: String?, _ word: String) { m.act { try m.lib.setKeyword(photo: photo, from: old, to: word.trimmingCharacters(in: .whitespaces)) } }
    private func add() { if !new.trimmingCharacters(in: .whitespaces).isEmpty { set(nil, new); new = "" } }
    private func change(_ w: String) { if !text.trimmingCharacters(in: .whitespaces).isEmpty { set(w, text); changing = nil } }
}

/// Chooses a face as soon as the pointer is on it. A photo that appears under a still pointer chooses nothing: a second click must not
/// reach somebody who was not pointed at.
struct Pointing: ViewModifier {
    let under: (CGPoint, Int64?) -> Int64?, ready: () -> Bool, choose: (Int64) -> Void
    @AppStorage("hover") private var hover = true
    @State private var start: CGPoint?
    @State private var moved = false
    @State private var over: Int64?          // chosen once on arrival, so a face chosen in another way stays chosen
    func body(content: Content) -> some View {
        content.onContinuousHover(coordinateSpace: .local) { h in
            guard case .active(let p) = h else { over = nil; return }
            let s = start ?? p; start = s
            if !moved { moved = hypot(p.x - s.x, p.y - s.y) > 3 }
            guard moved, hover else { return }
            let f = under(p, over); if f == nil { over = nil }
            guard let f, f != over else { return }
            if ready() { over = f; choose(f) }
        }
    }
}

/// A small face, enlarged, in the corner of the photo where it covers the least.
struct CloseUp: View {
    let img: CGImage, face: CGRect, shown: CGRect, keep: [CGRect], all: CGSize
    var body: some View {
        let d = min(170, all.width / 3, all.height / 3)
        let corners = [CGPoint(x: all.width - d - 8, y: all.height - d - 8), CGPoint(x: 8, y: all.height - d - 8), CGPoint(x: all.width - d - 8, y: 8), CGPoint(x: 8, y: 8)]
        let free = corners.min { covered($0, d) < covered($1, d) }!
        if shown.height < 110, let c = cut { Image(decorative: c, scale: 1).resizable().interpolation(.high).frame(width: d, height: d).clipShape(RoundedRectangle(cornerRadius: Theme.radius)).overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(.white, lineWidth: 2)).offset(x: free.x, y: free.y).allowsHitTesting(false) }
    }
    func covered(_ p: CGPoint, _ d: CGFloat) -> CGFloat { keep.reduce(0) { let c = $1.intersection(CGRect(x: p.x, y: p.y, width: d, height: d)); return $0 + (c.isNull ? 0 : c.width * c.height) } }
    /// A square around the face, about twice its size.
    var cut: CGImage? {
        let w = CGFloat(img.width), h = CGFloat(img.height), d = min(max(face.width * w, face.height * h) * 1.8, w, h)
        return img.cropping(to: CGRect(x: min(max(face.midX * w - d / 2, 0), w - d), y: min(max((1 - face.midY) * h - d / 2, 0), h - d), width: d, height: d).integral)
    }
}

/// A cross on the upper right corner of the chosen box.
struct DeleteChip: View {
    static let help = "Delete this tag: the box and its name. Command-Z puts it back."
    let face: CGRect, all: CGSize, use: () -> Void
    var body: some View {
        let r = Placing.cross(face, in: all)
        Button(action: use) { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.white).frame(width: 18, height: 18).background(.red, in: Circle()).contentShape(Circle()) }
            .buttonStyle(.plain).help(Self.help).accessibilityLabel("Delete this tag").position(x: r.midX, y: r.midY)
    }
}

/// Ignore, at the upper right of the chosen face and away from the names, so it is not clicked by mistake.
struct IgnoreChip: View {
    var count = 1
    let face: CGRect, avoid: [CGRect], others: [CGRect], all: CGSize, use: () -> Void
    static func place(_ count: Int = 1, face: CGRect, avoid: [CGRect], others: [CGRect], all: CGSize) -> CGRect { Placing.ignore(CGSize(width: count > 1 ? 82 : 58, height: NameChips.row - 3), face: face, avoid: avoid, others: others, in: all) }
    var body: some View {
        let r = Self.place(count, face: face, avoid: avoid, others: others, all: all)
        Button(action: use) { Text(count > 1 ? "Ignore \(count)" : "Ignore").font(.caption.weight(.medium)).lineLimit(1).frame(width: r.width, height: r.height).background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: Theme.radius)).foregroundStyle(.white).contentShape(Rectangle()) }
            .buttonStyle(.plain).help(count > 1 ? "Stop offering the \(count) faces in this group for naming. Find them again in Photos, Ignored." : "Stop offering this face for naming. Find it again in Photos, Ignored.").position(x: r.midX, y: r.midY)
    }
}

/// Likely names beside a face. A click uses one.
struct NameChips: View {
    static let row: CGFloat = 23
    let names: [String], help: (String) -> String, use: (String) -> Void
    var body: some View {
        VStack(spacing: 3) { ForEach(names, id: \.self) { x in Button { use(x) } label: { Text(x).font(.caption.weight(.medium)).lineLimit(1).padding(.horizontal, 7).frame(height: Self.row - 3).background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: Theme.radius)).foregroundStyle(Theme.orange).contentShape(Rectangle()) }.buttonStyle(.plain).help(help(x)) } }.frame(width: 140)
    }
}
