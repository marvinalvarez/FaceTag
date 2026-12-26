import FaceTagCore
import SwiftUI

struct WriteView: View {
    @Environment(Model.self) private var m
    @State private var root: Int64?
    @State private var items: [SidecarWriter.Item]?
    @State private var turn = 0          // a preview that finishes after something changed is thrown away
    @State private var working = false
    @State private var checked = ""      // how far the preview is
    @State private var control: RunControl?
    @State private var session = false  // a Capture One session was used on this folder
    @State private var ask = false
    @State private var show = Show.write
    @State private var at: String?       // row last pointed at
    @State private var me = UUID()
    @State private var go: String?       // the list scrolls here
    @State private var shown: PhotoRow?  // the photo being edited: it stays while the list is worked out again
    @State private var place = 0         // where its row was, for when it leaves the list
    @State private var fresh = 0         // lists completed, so that what is shown about a file is read again
    @State private var askUndo = false
    var body: some View {
        let r = m.roots.first { $0.id == root }
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Writes confirmed names and stars\(session ? ", and what your Capture One session knows about the photos," : "") to .xmp files next to your photos. Photos themselves are never changed.\(session ? " Capture One saves its changes about once a minute, so wait a minute after your last change there." : "")").foregroundStyle(Theme.dim)
                Picker("Folder", selection: $root) { ForEach(m.roots) { Text($0.name).tag(Optional($0.id)) } }.frame(maxWidth: 420).help("The folder whose names are written")
                if let r {
                    HStack(alignment: .firstTextBaseline) { PathText(r.path); Button("Show in Finder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: r.path) }.buttonStyle(.link).font(.caption).help("Open this folder in Finder"); ClearButton(root: r).buttonStyle(.link).font(.caption) }
                    HStack { Button("Refresh Preview") { preview(r) }.disabled(working || m.writing != nil).help("Work out the changes again. Nothing is written."); if working { ProgressView().controlSize(.small); Text(checked).font(.caption).foregroundStyle(Theme.dim).monospacedDigit() }; if m.scanning != nil { Text("A scan is still running. You can write what is named so far, and write again later.").font(.caption).foregroundStyle(Theme.dim) } }
                }
            }.padding(20)
            Divider()
            if let items, let r {
                let rows = items.filter { show.has($0.status) }, n = items.filter { Show.write.has($0.status) }.count, c = items.filter { Show.alone.has($0.status) }.count, made = items.filter { $0.status == .create }.count
                HSplitView {
                    VStack(spacing: 0) {
                        Picker("Show", selection: $show) { Text("To write (\(n))").tag(Show.write); Text("Left alone (\(c))").tag(Show.alone); Text("Done (\(items.count - n - c))").tag(Show.same) }.pickerStyle(.segmented).labelsHidden().help("Files that will be written, files FaceTag leaves alone, and files that are already right").padding(10)
                        if let i = items.first(where: { $0.id == at }), i.boxes != nil {
                            BoxChoices(item: i, others: items.filter { $0.id != i.id && $0.boxes != nil }, busy: working || m.writing != nil) { how, list in m.act { try m.lib.setBoxFix(how, list, root: r) } }
                        }
                        if rows.isEmpty && working { ContentUnavailableView("Working out the changes…", systemImage: "eye") }
                        else if rows.isEmpty { ContentUnavailableView(show == .write ? "Nothing to write" : "None", systemImage: "checkmark.circle", description: Text(show == .write ? "Every confirmed name is already in its .xmp file, or nobody is named yet." : "")).frame(maxHeight: .infinity) }
                        else { ScrollViewReader { to in ScrollView { LazyVStack(spacing: 0) { ForEach(rows) { row($0) } } }.onChange(of: go) { if let go { to.scrollTo(go) } } } }
                    }.frame(minWidth: 350, idealWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
                    if let shown {
                        VSplitView {
                            PhotoView(photo: shown, inPage: true, step: walk).id(shown.id).frame(maxWidth: .infinity, minHeight: 380, idealHeight: 620, maxHeight: .infinity)
                            if let i = items.first(where: { $0.id == at }) { SidecarPreview(item: i, root: r).id("\(i.id) \(fresh)").frame(maxWidth: .infinity, minHeight: 90, idealHeight: 190, maxHeight: .infinity) }
                            else { Text("Nothing to write for this photo.").foregroundStyle(Theme.dim).frame(maxWidth: .infinity, minHeight: 90, idealHeight: 90) }
                        }.frame(minWidth: 480, idealWidth: 640, maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                Divider()
                HStack { Text("\(made) new, \(n - made) updated, \(c) left alone"); Spacer(); Button("Undo All…") { askUndo = true }.disabled(n == 0 || working || m.writing != nil).help("Forget what was going to be written to all these files"); Button("Write \(n) XMP Files…") { ask = true }.buttonStyle(Prominent()).disabled(n == 0 || working || m.writing != nil).help("Write the names to the .xmp files listed above. FaceTag asks first. This cannot be undone.") }.padding(12).background(Theme.panel)
                .confirmationDialog("Undo all \(n) changes?", isPresented: $askUndo) { Button("Undo All", role: .destructive) { undo(items.filter { Show.write.has($0.status) }, r) } } message: { Text("Names, keywords and stars go back to what the files say. No file changes. Command-Z brings them back.") }
                .confirmationDialog("Write \(n) XMP files in “\(r.name)”?", isPresented: $ask) { Button("Write \(n) XMP Files") { m.write(items, r); self.items = nil } } message: { Text("This cannot be undone.\n\nIf these photos are in LightCraft, save their metadata there first. After writing, load the metadata in LightCraft before editing them.") }
            } else { ContentUnavailableView(m.roots.isEmpty ? "No folder" : m.writing != nil ? "\(m.writing!)…" : working ? "Working out the changes…" : "No preview yet", systemImage: "eye", description: Text("Nothing is written until you say so.")).frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .navigationTitle("Review XMPs").onDisappear { m.walk(.write, me, nil); m.previewed = nil }.onAppear { m.walk(.write, me) { walk($0 + $1) }; if root == nil { root = m.roots.first?.id } else { again() } }.onChange(of: root) { drop(); at = nil; shown = nil; again() }
        .onChange(of: at) { follow() }.onChange(of: show) { at = items?.first { show.has($0.status) }?.id ?? at }.onChange(of: shown?.id) { m.previewed = shown?.id }
        .onChange(of: m.changes) { if !m.roots.contains(where: { $0.id == root }) { root = m.roots.first?.id }; again() }
    }
    func walk(_ n: Int) {
        guard let r = items?.filter({ show.has($0.status) }).map(\.id), !r.isEmpty, !ask else { return }
        let now = r.firstIndex { $0 == at } ?? place - (n > 0 ? 1 : 0)
        at = r[min(max(now + n, 0), r.count - 1)]; go = at
    }
    /// The editor shows the photo of the chosen row, and keeps it if the row goes.
    func follow() {
        guard let items, let root else { return }
        if at == nil || shown == nil && !items.contains(where: { $0.id == at }) { at = items.first { show.has($0.status) }?.id }
        guard let i = items.first(where: { $0.id == at }), let file = i.photos.first else { return }
        place = items.filter { show.has($0.status) }.firstIndex { $0.id == i.id } ?? place
        if let p = try? m.lib.photo(root: root, file: file) { shown = p }
    }
    func undo(_ list: [SidecarWriter.Item], _ r: RootRow) {
        guard !list.isEmpty, m.act({ try m.lib.discard(list, root: r) }) else { return }
        let gone = Set(list.map(\.id)); items?.removeAll { gone.contains($0.id) }          // at once: working the list out again takes a while
    }
    func row(_ i: SidecarWriter.Item) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(i.sidecar).lineLimit(1).truncationMode(.middle)
                Text([i.names.isEmpty ? "Nobody named" : i.names.joined(separator: ", "), i.note].filter { !$0.isEmpty }.joined(separator: ". ")).font(.caption).foregroundStyle(Theme.dim).lineLimit(2)
            }
            Spacer()
            if Show.write.has(i.status), let r = m.roots.first(where: { $0.id == root }) { Button("Undo") { undo([i], r) }.controlSize(.small).disabled(m.writing != nil).help("Forget what was going to be written to this file. Command-Z brings it back.") }
            Text(["create": "New", "update": "Update", "unchanged": "Correct", "conflict": "Conflict", "skipped": "Skipped"][i.status.rawValue] ?? "").font(.caption).foregroundStyle(i.status == .create ? Theme.good : i.status == .update ? Theme.text : Show.alone.has(i.status) ? Theme.warn : Theme.dim)
        }
        .padding(.horizontal, 14).padding(.vertical, 6).background(at == i.id ? Theme.orange.opacity(0.15) : .clear).contentShape(Rectangle())
        .onTapGesture { at = i.id }.help(([root.flatMap { id in m.roots.first { $0.id == id }?.path }.map { $0 + "/" + i.sidecar } ?? i.sidecar, i.note].filter { !$0.isEmpty }).joined(separator: "\n"))
    }
    enum Show { case write, alone, same
        func has(_ s: SidecarWriter.Status) -> Bool { switch self { case .write: s == .create || s == .update; case .alone: s == .conflict || s == .skipped || s == .failed; case .same: s == .unchanged } } }
    func drop() { control?.cancel(); items = nil; ask = false; turn += 1; working = false; checked = "" }
    /// Works out the list again, by itself, whenever the names or the folder change. What is on screen stays until the new list is there.
    func again() { if m.writing != nil { drop() } else if let r = m.roots.first(where: { $0.id == root }) { preview(r) } }
    /// The list fills while the files are being checked. Writing waits for all of them.
    func preview(_ r: RootRow) {
        control?.cancel(); turn += 1; session = SidecarWriter(db: m.lib.db, root: r).hasSession(); working = true; let mine = turn, c = RunControl(), first = items == nil; control = c
        Task {
            let i = await m.plan(r, c) { found, n, all in if mine == turn, working, root == r.id { checked = "\(n) of \(all) photos"; if first { items = found; if at == nil { follow() } } } }
            guard mine == turn, root == r.id else { return }
            items = i; fresh += 1; working = false; checked = ""; follow()
        }
    }
}

/// Asked where the face boxes in a file were stated for a picture of another shape, and there is a box to add.
struct BoxChoices: View {
    let item: SidecarWriter.Item, others: [SidecarWriter.Item], busy: Bool, choose: (BoxFix?, [SidecarWriter.Item]) -> Void
    @State private var all = false
    var body: some View {
        if let q = item.boxes {
            VStack(alignment: .leading, spacing: 8) {
                Text((item.sidecar as NSString).lastPathComponent).font(.headline)
                Text("The face boxes in this file were made for a picture of another shape. How should FaceTag add the name?").fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 6) {
                    if q.canKeep { pick("Keep Them, Add Mine", .keep, q, "The boxes in the file stay, and yours is written the same way. A box without a name on the same face gets the name.") }
                    pick("Replace Them", .replace, q, "The face boxes in the file are removed and yours are written instead")
                    pick("Names Only", .names, q, "Write the names without a face box. The boxes in the file stay as they are.")
                    if q.chosen != nil { Button("Leave the File") { send(nil) }.help("Do not decide yet: the file is not written") }
                }.disabled(busy)
                if !others.isEmpty { Toggle("Same for all \(others.count + 1) files like this", isOn: $all).help("The button you click applies to every file asking this. Keep applies only where the boxes can stay.") }
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Theme.panel)
        }
    }
    func pick(_ title: String, _ how: BoxFix, _ q: SidecarWriter.BoxQuestion, _ help: String) -> some View {
        Button { send(how) } label: { if q.chosen == how { Label(title, systemImage: "checkmark") } else { Text(title) } }.help(help)
    }
    func send(_ how: BoxFix?) { choose(how, [item] + (all ? others.filter { how != .keep || $0.boxes?.canKeep == true } : [])) }
}

/// One sidecar: the photo with its names, what changes, and the exact text of the file.
struct SidecarPreview: View {
    @Environment(Model.self) private var m
    let item: SidecarWriter.Item, root: RootRow
    @State private var lines: [(text: String, new: Bool)] = []
    @State private var facts: [SidecarLine] = []
    @State private var other: [String] = []
    @AppStorage("rawSidecar") private var raw = false
    @State private var problem = ""
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text((item.sidecar as NSString).lastPathComponent).font(.headline).textSelection(.enabled)
                if !item.added.isEmpty { Label("Adds \(item.added.joined(separator: ", "))", systemImage: "plus.circle").foregroundStyle(Theme.good) }
                if !item.removed.isEmpty { Label("Removes \(item.removed.joined(separator: ", "))", systemImage: "minus.circle").foregroundStyle(.red) }
                if !item.rated.isEmpty { Label("Sets \(item.rated)", systemImage: "star.circle").foregroundStyle(Theme.good) }
                if !item.session.isEmpty { Label("Takes from Capture One: \(item.session.joined(separator: ", "))", systemImage: "arrow.down.circle").foregroundStyle(Theme.good) }
                else if !item.note.isEmpty, item.rated.isEmpty { Text(item.note).foregroundStyle(Theme.dim) }
                if !problem.isEmpty { Text(problem).foregroundStyle(Theme.warn) }
                if !facts.isEmpty {
                    Text(item.status == .create ? "New file" : item.status == .update ? "File after the update; changes are green" : "File now").font(.caption.weight(.semibold)).foregroundStyle(Theme.dim)
                    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 7) {
                        ForEach(facts) { f in GridRow {
                            Text(f.label).foregroundStyle(Theme.dim).gridColumnAlignment(.trailing)
                            VStack(alignment: .leading, spacing: 1) {
                                if !f.value.isEmpty { Text(f.value).foregroundStyle(item.status == .update && f.was != nil ? Theme.good : Theme.text) }
                                if let w = f.was, !w.isEmpty { Text(w).strikethrough().foregroundStyle(Theme.dim) }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        } }
                    }.textSelection(.enabled).padding(12).background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.radius))
                    if !other.isEmpty { Text("Also in the file, left as it is: \(other.joined(separator: ", "))").font(.caption).foregroundStyle(Theme.dim) }
                }
                if !lines.isEmpty, !facts.isEmpty { Button(raw ? "Hide raw file" : "Show raw file") { raw.toggle() }.buttonStyle(.link).font(.caption).help("The exact text of the .xmp file") }
                if raw || facts.isEmpty, !lines.isEmpty {
                    VStack(alignment: .leading, spacing: 1) { ForEach(Array(lines.enumerated()), id: \.offset) { Text($0.element.text.isEmpty ? " " : $0.element.text).foregroundStyle($0.element.new ? Theme.good : Theme.text) } }.font(.caption.monospaced()).textSelection(.enabled).padding(10).frame(maxWidth: .infinity, alignment: .leading).background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.radius))
                }
            }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
        }
        .task {
            try? await Task.sleep(for: .milliseconds(80)); if Task.isCancelled { return }          // passing over rows quickly loads nothing
            switch await m.contents(item, root) {
            case .success(let c):
                if let n = c.new, let r = try? XMPEditor.compare(c.old.map { Data($0.utf8) }, Data(n.utf8)) { facts = r.lines; other = r.other }
                let was = Set((c.old ?? "").components(separatedBy: .newlines)); lines = (c.new ?? "").components(separatedBy: .newlines).prefix(600).map { ($0, item.status == .update && !was.contains($0)) }
            case .failure(let e): problem = "\(e)"
            }
        }
    }
}

struct ReportsView: View {
    @Environment(Model.self) private var m
    @State private var all: [SavedReport] = []
    @State private var me = UUID()
    @State private var at: Int64?
    @State private var kept: (photos: Int, bytes: Int64) = (0, 0)
    @State private var ask = false
    var body: some View {
        HSplitView {
            ScrollViewReader { to in List(all, selection: $at) { s in VStack(alignment: .leading) { Text(s.report.title).fontWeight(.medium); Text("\(s.report.started.formatted(date: .abbreviated, time: .shortened)), \(s.report.status)").font(.caption).foregroundStyle(Theme.dim) }.tag(s.id).help("\(s.report.title), \(s.report.folder)\nClick to read this report") }.onChange(of: at) { if let at { to.scrollTo(at) } } }.frame(minWidth: 220, idealWidth: 260, maxWidth: 340)
            if let s = all.first(where: { $0.id == at }) { ReportBody(saved: s).frame(minWidth: 460, maxWidth: .infinity, maxHeight: .infinity) } else { ContentUnavailableView("No report selected", systemImage: "doc.text").frame(maxWidth: .infinity, maxHeight: .infinity) }
        }.navigationTitle("Reports").onAppear { load(); m.walk(.reports, me) { x, y in if let i = all.firstIndex(where: { $0.id == at }) { at = all[min(max(i + x + y, 0), all.count - 1)].id } } }.onDisappear { m.walk(.reports, me, nil) }.onChange(of: m.version) { load() }.onChange(of: m.logged) { load() }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack { Text("Faces tagged by hand: \(kept.photos) \(kept.photos == 1 ? "photo" : "photos") kept, \(kept.bytes.formatted(.byteCount(style: .file)))").foregroundStyle(Theme.dim); Spacer(); Button("Show Log") { m.showManualLog() }.help("Open the log of faces you drew or resized by hand"); Button("Delete Copies…") { ask = true }.disabled(kept.photos == 0).help("Delete the kept copies to free space. Your own photos and the log stay.") }.padding(12).background(Theme.panel)
        }
        .confirmationDialog("Delete the kept copies of \(kept.photos) \(kept.photos == 1 ? "photo" : "photos")?", isPresented: $ask) { Button("Delete Copies", role: .destructive) { m.deleteManualCopies() } } message: { Text("This frees \(kept.bytes.formatted(.byteCount(style: .file))). Your own photos, the names and the log are not changed.") }
    }
    func load() { m.attempt { all = try m.reports() }; kept = ManualLog.size(m.lib.db); if at == nil { at = all.first?.id } }
}

struct ReportSheet: View {
    @Environment(\.dismiss) private var dismiss
    let saved: SavedReport
    var body: some View { VStack(spacing: 0) { ReportBody(saved: saved); Divider(); HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).help("Close this report") }.padding(12) }.frame(width: 640, height: 620) }
}

struct ReportBody: View {
    @Environment(Model.self) private var m
    @Environment(\.dismiss) private var dismiss
    let saved: SavedReport
    var body: some View {
        let r = saved.report
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .firstTextBaseline) { Text(r.title).font(.title2.bold()); Text(r.status).foregroundStyle(r.status == "completed" ? Theme.good : Theme.warn) }
                    Text("\(r.folder)\n\(r.started.formatted(date: .abbreviated, time: .standard)), \(Int(r.seconds.rounded())) seconds").foregroundStyle(Theme.dim).textSelection(.enabled)
                    if r.kind == "scan" { facts([("Photos", r.eligible), ("Scanned now", r.scanned), ("Already done", r.skippedUnchanged), ("Failed", r.failed), ("Faces found now", r.facesFound), ("Unnamed groups", r.unnamedGroups)]) }
                    else { facts([("Created", r.created), ("Updated", r.updated), ("Already correct", r.unchanged), ("Skipped", r.skipped), ("Conflicts", r.conflicts), ("Failed", r.writeFailed)]) }
                    if !r.next.isEmpty { part("Next steps") { ForEach(r.next, id: \.self) { Text("• " + $0) } } }
                    if !r.perPerson.isEmpty { part("Photos per person") { ForEach(r.perPerson.sorted { $0.value > $1.value }, id: \.key) { p in HStack { Text(p.key); Spacer(); Text("\(p.value)").monospacedDigit() }.frame(maxWidth: 320) } } }
                    part("Safety check") { Text(r.audit) }
                    if !r.lines.isEmpty { DisclosureGroup { LazyVStack(alignment: .leading, spacing: 4) { ForEach(r.lines.prefix(500), id: \.self) { l in Text("\(l.status): \(l.file)\(l.note.isEmpty ? "" : " (\(l.note))")").font(.callout).textSelection(.enabled) } }.padding(.top, 6) } label: { Text("Details (\(r.lines.count))").help("Show each file and what happened to it") } }
                    DisclosureGroup { Text(r.text(id: saved.id)).font(.callout.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) } label: { Text("Full report").help("Show the whole report as text") }
                }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack {
                Button("Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(r.text(id: saved.id), forType: .string) }.help("Copy the full report as text")
                Menu("Export") { Button("Text…") { m.export(saved, "txt") }.help("Save as a text file"); Button("CSV…") { m.export(saved, "csv") }.help("Save as a table for a spreadsheet"); Button("JSON…") { m.export(saved, "json") }.help("Save as data for other programs") }.frame(width: 100).help("Save this report as a file")
                Spacer()
            }.padding(12)
        }
    }
    func facts(_ f: [(String, Int)]) -> some View { LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), alignment: .leading)], alignment: .leading, spacing: 12) { ForEach(f, id: \.0) { x in VStack(alignment: .leading) { Text("\(x.1)").font(.title2.weight(.semibold)).monospacedDigit(); Text(x.0).font(.caption).foregroundStyle(Theme.dim) } } } }
    func part<V: View>(_ t: String, @ViewBuilder _ v: () -> V) -> some View { VStack(alignment: .leading, spacing: 4) { Text(t).font(.headline); v() } }
}

extension Model { func reports() throws -> [SavedReport] { try Runs(db: lib.db, model: URL(fileURLWithPath: "/")).history().map { SavedReport(id: $0.id, root: $0.root, report: $0.report) } } }
