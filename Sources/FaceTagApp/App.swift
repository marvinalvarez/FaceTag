import FaceTagCore
import SwiftUI

@main struct FaceTagApp: App {
    @State private var m: Model
    init() { Theme.start(); Tips.start(); _m = State(initialValue: Model()) }
    var body: some Scene {
        Window("FaceTag", id: "main") { ContentView().environment(m).frame(minWidth: 900, minHeight: 560).foregroundStyle(Theme.text).tint(Theme.orange).preferredColorScheme(.dark) }
            .defaultSize(width: 1180, height: 760)
            .commands {
                CommandGroup(replacing: .undoRedo) { Button(m.version >= 0 ? m.lib.undoTitle.map { "Undo \($0)" } ?? "Undo" : "") { if m.lib.undoTitle != nil { m.act { try m.lib.undo() } } }.keyboardShortcut("z").help("Undo the last change") }        // never disabled: the menu is only brought up to date when it opens, and until then the key would do nothing
                CommandGroup(replacing: .newItem) { Button("Scan Folder…") { m.addFolder() }.keyboardShortcut("o").disabled(m.busy != nil).help("Choose a folder and find the faces in its photos"); Button("Show Manual Tag Log") { m.showManualLog() }.help("Open the log of faces you drew or resized by hand") }
                CommandMenu("Go") {
                    Button("People") { m.page = .people }.keyboardShortcut("1").help("Unnamed groups and the people you have named"); Button("Photos") { m.page = .photos }.keyboardShortcut("2").help("All photos, suggestions and ignored faces")
                    Button("Review XMPs") { m.page = .write }.keyboardShortcut("3").help("Write the names to .xmp files beside your photos"); Button("Reports") { m.page = .reports }.keyboardShortcut("4").help("What was scanned and written, and undo for writes")
                }
            }
    }
}

struct ContentView: View {
    @Environment(Model.self) private var m
    @State private var side: CGFloat = 220        // right edge of the sidebar
    @AppStorage("hover") private var hover = true
    @AppStorage("thumbs") private var thumbs = 1.0          // the Size slider
    var body: some View {
        @Bindable var m = m
        NavigationSplitView {
            List(selection: $m.page) {
                Label("People", systemImage: "person.2").badge(m.groups.filter { $0.faces > 1 }.count).tag(Page.people).help("Unnamed groups and the people you have named. The number is how many groups need a name.")
                Label("Photos", systemImage: "photo.on.rectangle").badge(m.reviewCount).tag(Page.photos).help("All photos, suggestions and ignored faces. The number is how many suggestions wait for you.")
                Label("Review XMPs", systemImage: "square.and.pencil").tag(Page.write).help("Write the names to .xmp files beside your photos")
                Label("Reports", systemImage: "doc.text").tag(Page.reports).help("What was scanned and written, and undo for writes")
                Section("Folders") {
                    ForEach(m.roots) { r in
                        VStack(alignment: .leading, spacing: 4) { HStack {
                            VStack(alignment: .leading, spacing: 2) { Text(r.name).lineLimit(1); PathText(r.path); Text(r.done == r.photos ? "\(r.photos) photos" : "\(r.done) of \(r.photos) photos done").font(.caption).foregroundStyle(Theme.dim); if m.warn(r) > 0 { Text("\(m.warn(r)) moved or deleted").font(.caption).foregroundStyle(Theme.warn) } }
                            Spacer(minLength: 0)
                            Menu { actions(r) } label: { Image(systemName: "ellipsis.circle").foregroundStyle(Theme.dim) }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().tint(Theme.dim).accessibilityLabel("Actions for \(r.name)").help("Scan again, find missed faces, show in Finder remove all tags or remove this folder")
                        }
                        ProgressView(value: Double(min(r.done, r.photos)), total: Double(max(r.photos, 1))).controlSize(.small).accessibilityLabel("\(r.done) of \(r.photos) photos done")
                        if m.warn(r) > 0 { HStack(spacing: 10) { MovedButtons(roots: [r]) }.buttonStyle(.link).font(.caption).lineLimit(1) } }
                        .contentShape(Rectangle())
                        .tag(Page.folder(r.id))
                        .help(m.scanning == r.path ? "" : "\(r.path)\n\(r.done) of \(r.photos) photos done\nClick to see every photo with what was found. Right-click for actions.")
                        .contextMenu { actions(r) }
                        .onHover { m.hover = $0 && m.scanning == r.path }
                    }
                    Button { m.addFolder() } label: { Label("Scan Folder…", systemImage: "plus") }.buttonStyle(.plain).disabled(m.busy != nil).help("Choose a folder and find the faces in its photos. Subfolders are included. Photos are only read.")
                }
            }
            .scrollContentBackground(.hidden).background(Theme.back).navigationSplitViewColumnWidth(min: 200, ideal: 220)
            .safeAreaInset(edge: .bottom, spacing: 0) { VStack(alignment: .leading, spacing: 0) {
                if m.writing != nil { WriteJobView().padding(10) }
                if m.busy != nil { JobView().padding(10).contentShape(Rectangle()).onHover { m.hover = $0 }.onTapGesture { if let r = m.roots.first(where: { $0.path == m.scanning }) { m.page = .folder(r.id) } } }
                HStack(spacing: 8) { Text("Size"); Slider(value: $thumbs, in: 0.8...2).accessibilityLabel("Thumbnail size").help("How large the thumbnails are") }.controlSize(.small).padding(.horizontal, 14).padding(.top, 8).help("How large the thumbnails are")
                Toggle("Hover", isOn: $hover).toggleStyle(.switch).controlSize(.small).padding(.horizontal, 14).padding(.top, 8)
                    .help("Off: resting the pointer on a face or photo shows no large preview and chooses no face. Tooltips stay.")
                    .onChange(of: hover) { if !hover { m.closePeek() } }
                Text("FaceTag \(Model.version)").font(.caption).foregroundStyle(Theme.dim).textSelection(.enabled).padding(.horizontal, 14).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
                    .help("The version you are using (build \(Model.build))")
            }.background(Theme.back) }
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxX } action: { side = $0 }
        } detail: {
            VStack(spacing: 0) { if m.movedNow > 0 { MovedView() }; Group { switch m.page ?? .people {
            case .people: NavigationStack(path: $m.path) { PeopleView().navigationDestination(for: Opened.self) { FacesView(opened: $0).id($0) } }
            case .photos: PhotosView()
            case .write: WriteView()
            case .reports: ReportsView()
            case .folder(let id): if let r = m.roots.first(where: { $0.id == id }) { FolderView(root: r).id(id) } else { ContentUnavailableView("That folder is not in the list", systemImage: "folder") }
            } }.frame(maxWidth: .infinity, maxHeight: .infinity) }.scrollContentBackground(.hidden).background(Theme.back).toolbarBackground(Theme.back, for: .windowToolbar)
        }
        .overlay(alignment: .bottomLeading) { if m.hover, m.busy != nil, !m.progress.log.isEmpty { LogView(lines: m.progress.log).padding(.leading, side + 8).padding(.bottom, 10) } }
        .alert("Continue with \(m.roots.map(\.name).formatted(.list(type: .and)))?", isPresented: $m.askResume) {
            Button(m.left > 0 ? "Continue Scan" : "Continue", role: .cancel) { m.resume() }.keyboardShortcut(.defaultAction)
            Button("Start Blank") { m.startBlank() }
        } message: { Text("\(m.left > 0 ? "\(m.left) photos are still to be scanned. " : "")Starting blank removes earlier folders from the list. \(m.promise) FaceTag still recognises the people you named. Faces you have decided nothing about are dropped until you scan again.") }
        .overlay { if let p = m.peek, m.photo == nil, m.shown == nil { PeekView(peek: p).id(p.id) } }
        .overlay(alignment: .topTrailing) { NoticeStack() }
        .confirmationDialog("Remove “\(m.removing?.name ?? "")” from FaceTag?", isPresented: Binding(get: { m.removing != nil }, set: { if !$0 { m.removing = nil } }), presenting: m.removing) { r in
            Button("Remove Folder", role: .destructive) { m.remove(r) }
        } message: { _ in Text("\(m.promise) FaceTag keeps everything you decided, so it still recognises the people you named, and drops the other faces. To undo a write in this folder later, scan it again first.") }
        .confirmationDialog("Remove all tags from “\(m.clearing?.name ?? "")”?", isPresented: Binding(get: { m.clearing != nil }, set: { if !$0 { m.clearing = nil } }), presenting: m.clearing) { r in
            Button("Remove All Tags", role: .destructive) { m.clear(r) }
        } message: { _ in
            let c = m.toClear, held = c.held == 0 ? "" : "\n\n\(c.held) replaced \(c.held == 1 ? "photo keeps its" : "photos keep their") old names until you decide in Photos, Replaced."
            Text("This folder starts again as if you had tagged nothing: \(c.names) \(c.names == 1 ? "name" : "names") on \(c.photos) \(c.photos == 1 ? "photo" : "photos"), \(c.ignored) ignored and \(c.deleted) deleted \(c.deleted == 1 ? "face" : "faces"). All faces become unnamed faces again. Stars and other folders do not change.\n\nNames already in .xmp files stay there until you write them again in Review XMPs. Command-Z brings everything back until you close FaceTag.\(held)")
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in m.inBack(false); m.look() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in m.inBack(true) }
        .onChange(of: m.busy) { m.look() }
        .onChange(of: m.page) { m.closePeek() }
        .sheet(item: $m.photo) { PhotoView(photo: $0) }
        .sheet(item: $m.shown) { s in ReportSheet(saved: s) }
        .alert("FaceTag", isPresented: Binding(get: { m.error != nil }, set: { if !$0 { m.error = nil } })) { Button("OK") {} } message: { Text(m.error ?? "") }
    }
    @ViewBuilder func actions(_ r: RootRow) -> some View {
        Button("Scan Again") { m.scan(r.path) }.disabled(m.busy != nil).help("Look for new and changed photos in this folder, and take names typed in a Capture One session. Names stay.")
        Button("Rescan for Missed Faces") { m.rescan(r) }.disabled(m.busy != nil).help("Look at every photo again, more slowly and thoroughly. Names stay.")
        Button("Folder Was Moved…") { m.moved(r) }.disabled(m.busy != nil || m.writing != nil).help("Say where this folder is now, so its names stay connected")
        Button("Show in Finder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: r.path) }.help("Open this folder in Finder")
        Divider()
        ClearButton(root: r)
        Button("Remove Folder…", role: .destructive) { m.removing = r }.disabled(m.busy != nil || m.writing != nil).help("Take this folder off the list. Your photos are not touched.")
    }
}

/// Forgets every name and every ignored or deleted face in a folder, after a question.
struct ClearButton: View {
    @Environment(Model.self) private var m
    let root: RootRow
    var body: some View { Button("Remove All Tags…", role: .destructive) { m.clearing = root }.disabled(m.busy != nil || m.writing != nil).help("Start this folder again with a clean slate: no names, no ignored and no deleted faces. Stars stay.") }
}

/// A whole path, never shortened. It may break after each folder. No fixedSize: measured at no width it is so tall that it pushes the page out of the window.
struct PathText: View {
    let path: String
    init(_ p: String) { path = p }
    var body: some View { Text(path.replacingOccurrences(of: "/", with: "/\u{200B}")).font(.caption).foregroundStyle(Theme.text.opacity(0.8)).lineLimit(nil).layoutPriority(1).accessibilityLabel(path) }
}

/// The two answers to the warning about moved photos.
struct MovedButtons: View {
    @Environment(Model.self) private var m
    let roots: [RootRow]
    var body: some View {
        Button("Remind Me Later") { m.remindLater(roots) }.help("Hide this warning until FaceTag is opened again, or until more photos move")
        Button("Acknowledge") { m.acknowledge(roots) }.help("Remove this warning for good. FaceTag only warns again if other photos move.")
    }
}

/// Says that photos were moved or deleted outside FaceTag. It goes on with the others.
struct MovedView: View {
    @Environment(Model.self) private var m
    var body: some View {
        let n = m.movedNow, left = m.roots.reduce(0) { $0 + $1.photos }
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warn)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(n) \(n == 1 ? "photo has" : "photos have") been moved or deleted since the scan").fontWeight(.medium)
                Text("FaceTag leaves \(n == 1 ? "it" : "them") out and continues with the \(left) still here. Names already in .xmp files are not changed. If you scan them at their new place, their names come along.").font(.caption).foregroundStyle(Theme.dim).lineLimit(3)
            }
            Spacer(minLength: 0)
            MovedButtons(roots: m.roots.filter { m.warn($0) > 0 }).fixedSize()
        }
        .padding(.horizontal, 16).padding(.vertical, 10).background(Theme.panel).overlay(alignment: .bottom) { Divider() }
    }
}

/// `group` is set when the pointer is on a whole group: naming its face then names the group.
struct Peek: Identifiable { var id: Int64 { face.id }; let face: FaceRow, group: Int64?; var anchor: CGRect; let img: CGImage? }
/// Something unnamed that can be named from a preview, in the order of the page: a whole group, or one face.
struct Card: Equatable { let face: Int64, group: Int64? }

private final class Place { var frame = CGRect.zero }
private struct Peeks: ViewModifier {
    let face: Int64?, group: Int64?, m: Model
    @State private var place = Place()
    func body(content: Content) -> some View {
        content.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { [place] in place.frame = $0; if let face { m.placed(face, $0) } }
            .onContinuousHover { h in if let face { if case .active = h { m.hover(face, group: group, place.frame) } else { m.unhover(face) } } }
            .onDisappear { if let face { m.unhover(face); m.placed(face, nil) } }
    }
}
extension View {
    /// Shows the whole photo, large, while the pointer rests on this face. People can be named there.
    func peeks(_ face: Int64?, group: Int64? = nil, _ m: Model) -> some View { modifier(Peeks(face: face, group: group, m: m)) }
}

/// The photo beside the face, with every face in it. Point at one to choose it, then type or pick a name.
struct PeekView: View {
    @Environment(Model.self) private var m
    @State private var later: [Card] = []       // what comes after this one is done
    @State private var menu = false      // a menu is open: the preview stays
    let peek: Peek
    @State private var faces: [FaceRow] = []
    @State private var at: Int64
    @State private var hints: [String] = []
    @State private var focus = 0
    @State private var draft: CGRect?        // a new box, waiting for a name
    @State private var drag: CGRect?
    @State private var working = false
    @State private var found = ""
    @State private var info: PhotoInfo?
    @State private var change: Renaming?     // waiting for: this face, or all of that person
    @State private var group: [Int64] = []       // faces of the group when the preview was opened: a scan may add more, which a name must not reach unseen
    @State private var sharp: CGImage?       // the sharper picture while maximized
    @State private var zoom: CGFloat = 1
    @State private var pan = CGSize.zero
    @State private var pinch: (z: CGFloat, o: CGSize)?
    @State private var area = CGSize.zero      // room for the zoomed photo
    @State private var fit = CGSize.zero       // and its size at 1x
    @State private var scroll: Any?
    init(peek: Peek) { self.peek = peek; _at = State(initialValue: peek.face.id) }
    var now: FaceRow? { faces.first { $0.id == at } }
    var open: Bool { now.map { !$0.confirmed && !$0.ignored } == true }
    var body: some View {
        GeometryReader { g in
            if m.big {
                let img = sharp ?? peek.img, full = img.map { CGSize(width: $0.width, height: $0.height) } ?? CGSize(width: 1, height: 1)
                let room = CGSize(width: max(200, g.size.width - 32), height: max(160, g.size.height - 170))
                let k = img == nil ? 260 : min(room.width / full.width, room.height / full.height), s = CGSize(width: full.width * k, height: full.height * k)
                VStack(spacing: 8) {
                    HStack { Button { m.closePeek() } label: { Label("Back", systemImage: "chevron.left") }.help("Back to the page you came from (Esc)"); Spacer() }.background(Theme.back).zIndex(1)
                    Group { if let i = img { zoomed(i, s, room) } else { Thumb(face: at, size: min(s.width, 260)) } }.frame(width: room.width, height: room.height)
                    VStack(spacing: 8) { naming; infoRow; fileRow }.background(Theme.back).zIndex(1)          // over the zoomed photo, also for clicks
                }.padding(16).frame(width: g.size.width, height: g.size.height).background(Theme.back.ignoresSafeArea())
                .contentShape(Rectangle()).onHover { m.inside($0) }.onExitCommand { m.closePeek() }
            } else {
                let a = peek.anchor.offsetBy(dx: -g.frame(in: .global).minX, dy: -g.frame(in: .global).minY), right = g.size.width - a.maxX, left = a.minX
                let room = CGSize(width: max(200, min(640, max(right, left) - 34)), height: max(160, min(560, g.size.height - 172)))
                let full = peek.img.map { CGSize(width: $0.width, height: $0.height) } ?? CGSize(width: 1, height: 1), k = min(room.width / full.width, room.height / full.height, peek.img == nil ? 260 : 9)
                let s = CGSize(width: full.width * k, height: full.height * k), w = max(s.width, min(540, g.size.width - 40)), box = CGSize(width: w + 20, height: s.height + 130)
                VStack(alignment: .leading, spacing: 8) {
                    Group { if let i = peek.img { picture(i, s) } else { Thumb(face: at, size: s.width) } }.frame(width: w)
                    naming
                    infoRow
                    fileRow
                }
                .frame(width: w).padding(10).background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.radius)).overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.raised)).shadow(radius: 12, y: 4)
                .contentShape(Rectangle()).onHover { m.inside($0) }.onExitCommand { m.closePeek() }
                .position(x: min(max(right >= left ? a.maxX + 4 + box.width / 2 : a.minX - 4 - box.width / 2, box.width / 2 + 4), max(box.width / 2 + 4, g.size.width - box.width / 2 - 4)), y: min(max(a.midY, box.height / 2 + 8), max(box.height / 2 + 8, g.size.height - box.height / 2 - 8)))
            }
        }
        .onAppear { later = m.after(peek); m.ready(later); if let g = peek.group { group = ((try? m.lib.faces(group: g)) ?? []).map(\.id) }; load(); if now?.name == nil { focus = 1 }; startScroll() }
        .onDisappear { m.peekText = ""; m.peekHold = false; if let s = scroll { NSEvent.removeMonitor(s); scroll = nil } }
        .task(id: m.changes) { if let p = (try? m.lib.photo(peek.face.photo))?.path { let i = await m.info(p, peek.face.photo); if !Task.isCancelled { info = i } } }
        .task(id: "\(peek.face.photo) \(m.big)") {
            guard m.big, let p = (try? m.lib.photo(peek.face.photo))?.path else { sharp = nil; return }
            let i = await m.image(p, 6000)
            if !Task.isCancelled { sharp = i }
        }
        .onChange(of: draft != nil || drag != nil || working || change != nil || menu) { _, on in m.peekHold = on }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in menu = true }.onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in menu = false }
        .asks($change) { m.rest(); m.peekText = ""; load() }
        .onChange(of: m.version) { load() }.onChange(of: m.big) { _, on in if !on { zoom = 1; pan = .zero; pinch = nil } }
        .onChange(of: at) { draft = nil; m.peekText = ""; load(); focus += 1; zoom = 1; pan = .zero; pinch = nil }
    }
    var infoRow: some View {
        // Always there, so nothing moves when it has been read.
        HStack(spacing: 8) { StarsText(n: info?.stars ?? 0); Text(info.map { $0.short.isEmpty ? "No camera details in this photo" : $0.short } ?? " ").font(.caption).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.tail).help(info?.lines.joined(separator: "\n") ?? "") }.font(.caption).frame(maxWidth: .infinity, alignment: .leading)
    }
    var fileRow: some View {
        HStack {
            Text(peek.img == nil ? "Photo not available. Is the drive connected?" : (peek.face.file as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle)
            Spacer()
            if peek.img != nil {
                Text(found.isEmpty ? "Face missed? Drag a box around it." : found).lineLimit(1)
                Button(working && draft == nil ? "Looking…" : "Rescan for Faces") { rescan() }.buttonStyle(.link).disabled(m.busy != nil || working).help("Look again, more thoroughly, for faces in this photo. Names stay.")
            }
            Button("Open Photo") { let p = peek.face.photo; m.closePeek(); m.attempt { m.photo = try m.lib.photo(p) } }.buttonStyle(.link).help("Also lets you resize boxes and add people whose face is not visible")
        }.font(.caption).foregroundStyle(Theme.dim)
    }
    var naming: some View {
        @Bindable var m = m
        let t = m.peekText.trimmingCharacters(in: .whitespaces), atFace = open && peek.img != nil && draft == nil, like = atFace ? [] : t.isEmpty ? (draft == nil ? hints : []) : m.matching(t)
        let n = whole.count
        return HStack(spacing: 6) {
            if draft == nil, let name = now?.name { Text(name).fontWeight(.semibold).lineLimit(1) }
            if atFace { Text(n > 1 ? "The name goes to all \(n) faces in this group." : "Type a name at the face, then Return.").foregroundStyle(Theme.dim).lineLimit(1) }
            else { NameBox(hint: draft != nil ? "Who is in the new box?" : now?.name != nil ? "Change name" : n > 1 ? "Name all \(n) in this group" : "Add name", text: $m.peekText, names: m.names, focus: focus, tip: "Type a name and press Return. Tab completes a name you already have.", submit: { save(m.peekText) }, cancel: { if draft != nil { draft = nil; m.peekText = "" } else { m.closePeek() } }).frame(width: 180) }
            ForEach(like.prefix(3), id: \.self) { x in Button { save(x) } label: { Text(x).lineLimit(1) }.controlSize(.small).help(draft != nil ? "Name the new box \(x)" : n > 1 ? "Name all \(n) in this group \(x)" : now?.name != nil ? "Change the name to \(x)" : "This is \(x)") }
            Spacer(minLength: 0)
            if draft != nil { Button("Cancel") { draft = nil; m.peekText = "" }.controlSize(.small).disabled(working).help("Remove the new box") }
            else if let f = now, !f.confirmed { Button(f.ignored ? "Restore Face" : n > 1 ? "Ignore \(n) Faces" : "Ignore Face") { ignore(!f.ignored) }.controlSize(.small).fixedSize().help(f.ignored ? "Offer this face for naming again" : "Stop offering this face for naming. Find it again in Photos, Ignored.") }
            if draft == nil, now != nil { Button("Delete Tag") { delete(at) }.controlSize(.small).fixedSize().disabled(working).help(DeleteChip.help) }
            Button { m.big.toggle() } label: { Image(systemName: m.big ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right").foregroundStyle(Theme.dim) }.buttonStyle(.plain).accessibilityLabel(m.big ? "Minimize preview" : "Maximize preview").help(m.big ? "Back to the small preview (double-click the photo)" : "Fill the window with this photo (double-click the photo)")
            Button { m.closePeek() } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.dim) }.buttonStyle(.plain).accessibilityLabel("Close preview").help("Close this preview (Esc)")
        }
    }
    /// What a name applies to: the whole group if it was opened from one and its face is still chosen, otherwise one face.
    var whole: [Int64] { if at == peek.face.id, now?.confirmed == false, let g = peek.group, let f = try? m.lib.faces(group: g).map(\.id), f.contains(at) { return f.filter(group.contains) }; return [at] }
    func save(_ name: String) {
        let t = name.trimmingCharacters(in: .whitespaces); if t.isEmpty || working || Model.doubled { return }
        if let d = draft { return add(d, t) }
        if let f = now, let c = m.renaming(f, t) { change = c; return }
        let ids = whole; m.rest()
        guard m.act({ try m.lib.name(ids, t) }) else { return }
        advance()
    }
    /// A face the detector missed: the name goes to the box that was drawn.
    func add(_ box: CGRect, _ name: String) {
        guard let i = peek.img, m.valid(name) else { return }
        working = true; m.rest()
        Task { defer { working = false }; if let p = try? m.lib.photo(peek.face.photo), await m.addFace(p, i, box, name) { draft = nil; m.peekText = "" } }
    }
    func rescan() { draft = nil; found = ""; working = true; Task { found = await m.rescan(photo: peek.face.photo) ?? ""; working = false } }
    func ignore(_ on: Bool) { if Model.doubled { return }; let ids = whole, f = now; m.rest(); if m.act({ try m.lib.ignore(ids, on) }), on { advance(f) } }
    func delete(_ id: Int64) { if Model.doubled { return }; let f = faces.first { $0.id == id }; m.rest(); if m.act({ try m.lib.delete([id]) }) { advance(f) } }
    /// On to the next face in the photo that still needs a name. With none left, on to the next group or face of the page.
    func advance(_ f: FaceRow? = nil) {
        m.peekText = ""; load(); let all = (try? m.lib.faces(photo: peek.face.photo)) ?? []
        if let n = f.map({ all.open(after: $0) }) ?? all.first(where: { !$0.confirmed && !$0.ignored })?.id { at = n } else if !m.next(later, from: peek.anchor) { m.closePeek() }
    }
    func load() {
        m.attempt {
            faces = try m.lib.faces(photo: peek.face.photo)
            if now == nil, let f = faces.first(where: { !$0.confirmed && !$0.ignored }) ?? faces.first { at = f.id }        // looking again numbers undecided faces anew
            let here = Library.complete(faces)
            hints = now?.confirmed == false ? try Clusterer().candidates(m.lib.db, face: at).filter { !here.contains($0.0) }.prefix(3).compactMap { c in m.people.first { $0.id == c.0 }?.name } : []
        }
    }
    func clamp(_ p: CGSize, _ s: CGSize, _ room: CGSize, _ z: CGFloat) -> CGSize {
        let mx = max(0, (s.width * z - room.width) / 2), my = max(0, (s.height * z - room.height) / 2)
        return CGSize(width: min(max(p.width, -mx), mx), height: min(max(p.height, -my), my))
    }
    func zoomed(_ i: CGImage, _ s: CGSize, _ room: CGSize) -> some View {
        let z = zoom, full = CGSize(width: s.width * z, height: s.height * z), off = clamp(pan, s, room, z)
        return ZStack { picture(i, full).offset(x: off.width, y: off.height) }
            .frame(width: room.width, height: room.height).clipped().contentShape(Rectangle())
            .onChange(of: room, initial: true) { area = room }.onChange(of: s, initial: true) { fit = s }
            .simultaneousGesture(MagnifyGesture()
                .onChanged { v in
                    let start = pinch ?? (z: zoom, o: pan)
                    if pinch == nil { pinch = start }
                    let nz = min(max(start.z * v.magnification, 1), 8), p = v.startLocation, c = CGPoint(x: room.width / 2, y: room.height / 2), r = nz / start.z
                    zoom = nz
                    pan = clamp(CGSize(width: r * start.o.width + (1 - r) * (p.x - c.x), height: r * start.o.height + (1 - r) * (p.y - c.y)), s, room, nz)
                }
                .onEnded { _ in pinch = nil })
    }
    func startScroll() {
        scroll = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { e in
            nonisolated(unsafe) let e = e
            return MainActor.assumeIsolated {
                guard m.big, zoom > 1 else { return e }
                pan = clamp(CGSize(width: pan.width + e.scrollingDeltaX, height: pan.height + e.scrollingDeltaY), fit, area, zoom)
                return nil
            }
        }
    }
    func picture(_ i: CGImage, _ s: CGSize) -> some View {
        func view(_ b: CGRect) -> CGRect { CGRect(x: b.minX * s.width, y: (1 - b.maxY) * s.height, width: b.width * s.width, height: b.height * s.height) }
        func norm(_ a: CGPoint, _ b: CGPoint) -> CGRect { CGRect(x: min(a.x, b.x) / s.width, y: 1 - max(a.y, b.y) / s.height, width: abs(a.x - b.x) / s.width, height: abs(a.y - b.y) / s.height).intersection(CGRect(x: 0, y: 0, width: 1, height: 1)) }
        let boxes = faces.map { view($0.box) }
        // Likely names go right under the chosen face, or above it if there is no room.
        let c = now.map { view($0.box) } ?? .zero
        let spot = open && draft == nil ? NameAtFace.place(c, s) : nil, names = spot.map { [$0.rect] } ?? []
        let avoid = now == nil ? [] : [Placing.cross(c, in: s)] + names, others = faces.filter { $0.id != at }.map { view($0.box) }
        let buttons = avoid + (now.map { !$0.confirmed && !$0.ignored } == true ? [IgnoreChip.place(whole.count, face: c, avoid: avoid, others: others, all: s)] : [])
        return ZStack(alignment: .topLeading) {
            Image(i, scale: 1, label: Text(peek.face.file)).resizable().interpolation(.high).frame(width: s.width, height: s.height)
                .onTapGesture(count: 2) { m.big.toggle() }
                .gesture(DragGesture(minimumDistance: 6).onChanged { if !working, !Model.doubled { drag = norm($0.startLocation, $0.location) } }.onEnded { v in drag = nil; let b = norm(v.startLocation, v.location); if !working, !Model.doubled, !b.isNull, b.width > 0.005, b.height > 0.005 { m.peekText = ""; found = ""; draft = b; focus += 1 } }).help(([peek.face.file] + (info?.lines ?? []) + ["Drag a box around a face that was missed", "Press 1 to 5 for stars, 0 to clear."]).joined(separator: "\n"))
            if draft == nil, drag == nil, let f = now { CloseUp(img: i, face: f.box, shown: c, keep: boxes + names, all: s) }
            ForEach(faces) { f in
                let r = view(f.box), on = f.id == at && draft == nil
                RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(on ? Theme.orange : f.confirmed ? Theme.good : f.ignored ? Theme.dim : Theme.text, lineWidth: on ? 3 : 1.5).contentShape(Rectangle())
                    .overlay(alignment: .bottom) { if let n = f.name ?? (f.ignored ? "Ignored" : on ? nil : m.guess(f, faces)) { Text(n).font(.caption2).padding(.horizontal, 4).background(.black.opacity(0.65)).foregroundStyle(f.confirmed || f.ignored ? .white : Theme.orange).fixedSize().offset(y: 15) } }
                    .frame(width: r.width, height: r.height).offset(x: r.minX, y: r.minY).onTapGesture { if !Model.doubled { draft = nil; at = f.id } }.contextMenu { if !working { Button("Delete Tag", role: .destructive) { delete(f.id) }.help(DeleteChip.help) } }.accessibilityLabel(f.name ?? "Unnamed face").help(f.tip(m.guess(f, faces), on ? "" : "Point here to choose this face")).accessibilityAddTraits(.isButton)
            }
            if let f = now, !f.confirmed, !f.ignored, m.peekText.isEmpty, draft == nil, drag == nil, !working {
                IgnoreChip(count: whole.count, face: c, avoid: avoid, others: others, all: s) { ignore(true) }
            }
            if now != nil, draft == nil, drag == nil, !working { DeleteChip(face: c, all: s) { delete(at) } }
            if let spot, drag == nil, !working {
                @Bindable var m = m
                NameAtFace(hint: whole.count > 1 ? "Name all \(whole.count)" : "Who is this?", text: $m.peekText, likely: hints, focus: focus, spot: spot, help: { whole.count > 1 ? "Name all \(whole.count) in this group \($0)" : "This is \($0)" }, use: save, cancel: { m.closePeek() })
            }
            if let b = drag ?? draft { let r = view(b); Rectangle().strokeBorder(Theme.orange, style: StrokeStyle(lineWidth: 2, dash: [5])).frame(width: r.width, height: r.height).offset(x: r.minX, y: r.minY).allowsHitTesting(false) }
        }.frame(width: s.width, height: s.height)
        .modifier(Pointing(under: { Placing.face(under: $0, boxes: faces.map { ($0.id, view($0.box)) }, buttons: buttons, was: $1) }, ready: { draft == nil && drag == nil && !working && change == nil && !menu && m.peekText.isEmpty && !Model.doubled }) { at = $0 })
        .clipShape(RoundedRectangle(cornerRadius: Theme.radius))
    }
}

/// The latest lines of a running scan. Lets clicks through, so it is never in the way.
struct LogView: View {
    let lines: [String]
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Scan log").font(.caption.weight(.semibold)).foregroundStyle(Theme.dim)
            ForEach(Array(lines.suffix(12).enumerated()), id: \.offset) { Text($0.element).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle) }
        }
        .padding(12).frame(width: 400, alignment: .leading)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.radius)).overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.raised)).shadow(radius: 8, y: 3)
        .allowsHitTesting(false)
    }
}

struct WriteJobView: View {
    @Environment(Model.self) private var m
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(m.writing ?? "").font(.callout.weight(.medium))
            if m.written.total > 0 { ProgressView(value: Double(min(m.written.done, m.written.total)), total: Double(m.written.total)); Button("Cancel") { m.cancelWrite() }.controlSize(.small).help("Stop. Names already written stay, and can be undone in Reports.") } else { ProgressView().progressViewStyle(.linear) }
        }
    }
}

struct JobView: View {
    @Environment(Model.self) private var m
    var body: some View {
        let p = m.progress, left = p.total - p.done - p.errors
        VStack(alignment: .leading, spacing: 6) {
            Text(m.paused ? "Paused" : m.busy ?? "").font(.callout.weight(.medium))
            if p.total > 0 { ProgressView(value: Double(p.done + p.errors), total: Double(p.total)) } else { ProgressView().progressViewStyle(.linear) }
            if p.total > 0 { Text("\(p.done + p.errors) of \(p.total)\(p.faces > 0 ? ", \(p.faces) faces" : "")\(p.errors > 0 ? ", \(p.errors) failed" : "")").font(.caption).foregroundStyle(Theme.dim) }
            HStack { Button(m.paused ? "Resume" : "Pause") { m.pause() }.disabled(p.total == 0 || left <= 0).help(m.paused ? "Go on where it stopped" : "Stop for now and go on later"); Button("Cancel") { m.cancel() }.help("Stop. What is already done is kept.") }.controlSize(.small)
        }
    }
}

struct Thumb: View {
    @Environment(Model.self) private var m
    let face: Int64?; var size: CGFloat = 96
    var body: some View {
        Group { if let f = face, let i = m.thumb(f) { Image(nsImage: i).resizable().scaledToFill() } else { Image(systemName: "person.fill").font(.system(size: size * 0.4)).foregroundStyle(Theme.dim).frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.raised) } }
            .frame(width: size, height: size).clipShape(RoundedRectangle(cornerRadius: Theme.radius))
    }
}
