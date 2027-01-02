import FaceTagCore
import SwiftUI

struct PeopleView: View {
    @Environment(Model.self) private var m
    @State private var search = ""
    @State private var chosen = Set<Int64>()          // groups
    @State private var names = Set<Int64>()           // people
    @State private var asking: Removal?
    private enum Removal { case delete, ignore }
    @State private var bySize = true
    @AppStorage("showSingles") private var singles = true
    @AppStorage("hover") private var hover = true
    @AppStorage("showNobody") private var nobody = true
    @State private var left: [PhotoRow] = []       // photos without a face or a name
    @State private var renaming: PersonRow?
    @State private var deleting: PersonRow?
    @AppStorage("thumbs") private var thumbs = 1.0          // the Size slider
    @State private var width: CGFloat = 800
    private var across: Int { max(1, Int((width - 40 + 14) / (132 * thumbs + 14))) }          // cards in a row, for the arrow keys
    @State private var cursor: Stop?         // where the arrow keys are
    @State private var me = UUID()
    /// Something the arrow keys stop at: a group or a person with a preview, or a photo without anyone.
    struct Stop: Equatable { let key: String; var card: Card?, photo: Int64? }
    private var grid: [GridItem] { [GridItem(.adaptive(minimum: 132 * thumbs), spacing: 14, alignment: .top)] }
    var body: some View {
        let q = search.trimmingCharacters(in: .whitespaces)
        let named = m.people.filter { $0.photos > 0 && (q.isEmpty || $0.name.localizedStandardContains(q)) }.sorted { bySize ? $0.photos > $1.photos : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let big = m.groups.filter { $0.faces > 1 && (q.isEmpty || $0.suggestedName?.localizedStandardContains(q) == true) }, small = m.groups.filter { $0.faces == 1 && (q.isEmpty || $0.suggestedName?.localizedStandardContains(q) == true) }, rest = q.isEmpty ? left : []
        let cards = (big + (singles ? small : [])).map { Card(face: $0.cover, group: $0.id) }
        let stops = [big.map { Stop(key: $0.key, card: Card(face: $0.cover, group: $0.id)) }, singles ? small.map { Stop(key: $0.key, card: Card(face: $0.cover, group: $0.id)) } : [],
                     named.map { p in Stop(key: p.key, card: p.cover.map { Card(face: $0, group: nil) }) }, nobody ? rest.map { Stop(key: $0.key, photo: $0.id) } : []]
        ScrollViewReader { to in ScrollView {
            LazyVGrid(columns: grid, alignment: .leading, spacing: 18) {
                Section { ForEach(big, id: \.key) { g in card(g) } } header: { header("Who is this?", big.isEmpty ? (m.roots.isEmpty ? "Scan a folder to find faces." : m.scanning != nil ? "Groups appear here while the scan runs." : !small.isEmpty ? "No groups, only the single faces below." : rest.isEmpty ? "Every face has a name or was ignored." : "Every face that was found has a name or was ignored. The photos below have none yet.") : "\(big.count) \(big.count == 1 ? "group" : "groups"). \(hover ? "Point at one to name it, or open it to check the faces first." : "Open one to check the faces and name them.")") }
                if !small.isEmpty { Section { if singles { ForEach(small, id: \.key) { g in card(g) } } } header: { HStack { header("Single faces", "\(small.count) unnamed \(small.count == 1 ? "face that matches" : "faces that match") no other unnamed face"); Button(singles ? "Hide" : "Show") { singles.toggle() }.help(singles ? "Hide the single faces" : "Show the single faces, so you can name or ignore them") } } }
                Section { ForEach(named, id: \.key) { p in card(p, p.photos == 1 ? "1 photo" : "\(p.photos) photos") } } header: { header("People", named.isEmpty ? (m.scanning != nil ? "Nobody in this folder yet." : "Nobody named yet.") : "\(named.count) named") }
                if !rest.isEmpty { Section { if nobody { ForEach(rest, id: \.key) { p in Button { m.closePeek(); m.photo = p } label: { PhotoTile(photo: p, on: cursor?.photo == p.id, hint: "Click to open it, then drag a box around a face or add who is there") }.buttonStyle(.plain).onHover { if $0 { m.pointed = p.id; cursor = Stop(key: p.key, photo: p.id) } else if m.pointed == p.id { m.pointed = nil } } } } } header: { HStack { header("Photos without anyone", "\(rest.count) \(rest.count == 1 ? "photo" : "photos") with no face and no name\(m.scanning != nil ? " so far" : ""). Click one to add who is there."); Button(nobody ? "Hide" : "Show") { nobody.toggle() }.help(nobody ? "Hide the photos without anyone" : "Show the photos without a face or a name") } } }
            }.padding(20)
        }.onChange(of: m.follow) { if let g = m.follow?.group { to.scrollTo("group \(g)") } }.onChange(of: cursor) { if let cursor { to.scrollTo(cursor.key) } }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 } }
        .onChange(of: stops, initial: true) { m.walk(.people, me) { go(stops, $0, $1) } }.onDisappear { m.walk(.people, me, nil) }
        .onChange(of: cards, initial: true) { if m.path.isEmpty { m.cards = cards } }.onChange(of: m.path) { if m.path.isEmpty { m.cards = cards } }
        .navigationTitle("People").searchable(text: $search, prompt: "Name").onAppear { Tips.search("Type a name to show only those people") }
        .toolbar { Picker("Sort", selection: $bySize) { Text("Most photos").tag(true); Text("Name").tag(false) }.pickerStyle(.menu).help("Order of the people you have named"); Button("Group Again", systemImage: "arrow.triangle.2.circlepath") { m.regroup() }.disabled(m.busy != nil).help("Group unnamed faces again and refresh suggestions") }
        .safeAreaInset(edge: .bottom) {
            if !chosen.isEmpty || !names.isEmpty { HStack {
                Text(selected); Button("Clear") { clear() }.help("Deselect everything"); Spacer()
                Button("Ignore") { m.closePeek(); if names.isEmpty { remove(.ignore) } else { asking = .ignore } }.help("Stop offering these faces. Names selected here are removed. Find the faces again in Photos, Ignored.")
                Button("Delete", role: .destructive) { m.closePeek(); asking = .delete }.help("Selected names are removed and their faces become unnamed. Faces of selected groups are deleted.")
                if names.isEmpty {
                    Button("Merge") { if m.act({ try m.lib.merge(groups: ordered()) }) { clear() } }.disabled(chosen.count < 2).help("Join the selected groups into one. They stay unnamed.")
                    NameField(button: "Name All", tip: "Give every face in the selected groups this name") { n in let ok = m.act { try m.lib.name(try chosen.flatMap { try m.lib.faces(group: $0).map(\.id) }, n) }; if ok { clear() }; return ok }
                }
            }.padding(12).background(Theme.panel) }
        }
        .renames($renaming).deletes($deleting)
        .confirmationDialog("\(asking == .ignore ? "Ignore" : "Delete") \(selected)?", isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }), presenting: asking) { r in
            Button(r == .ignore ? "Ignore" : "Delete", role: .destructive) { remove(r) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("Files change when you next write their folder. Command-Z undoes.") }
        .onAppear(perform: load)
        .onChange(of: m.version) { load(); chosen.formIntersection(m.groups.map(\.id)); names.formIntersection(m.people.filter { $0.photos > 0 }.map(\.id)) }
    }
    func go(_ s: [[Stop]], _ x: Int, _ y: Int) {
        let all = s.flatMap { $0 }; if all.isEmpty { return }
        // From the preview that is open, also if the pointer opened it.
        let now = m.peek.flatMap { p in all.firstIndex { $0.card?.face == p.face.id && $0.card?.group == p.group } } ?? cursor.flatMap { c in all.firstIndex { $0.key == c.key } }
        if x == 0, y == 0 { if let now { toggle(all[now]) }; return }          // Space
        let j = now.map { Placing.step(s.map(\.count), across: across, from: $0, right: x, down: y) } ?? 0; if j == now, m.peek != nil || all[j].photo != nil { return }
        cursor = all[j]; m.pointed = all[j].photo
        if let c = all[j].card, Model.hovering || m.big { if !m.show(c) { m.closePeek() } } else { m.closePeek() }
    }
    private func toggle(_ s: Stop) {
        if let g = s.card?.group { chosen.formSymmetricDifference([g]) } else if let p = m.people.first(where: { $0.key == s.key }) { names.formSymmetricDifference([p.id]) }
    }
    /// The orange frame on what Space would select: what the preview shows, else where the arrow keys are.
    private func mark(_ key: String, _ face: Int64?, _ group: Int64?) -> some View {
        let on = m.peek.map { $0.face.id == face && $0.group == group } ?? (cursor?.key == key)
        return RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.orange, lineWidth: 3).opacity(on ? 1 : 0).allowsHitTesting(false)
    }
    func load() { m.attempt { left = try m.lib.photos().filter(\.nobody) } }
    func ordered() -> [Int64] { m.groups.map(\.id).filter(chosen.contains) }
    private var selected: String {
        [(chosen.count, "group", "groups"), (names.count, "person", "people")].filter { $0.0 > 0 }.map { "\($0.0) \($0.0 == 1 ? $0.1 : $0.2)" }.joined(separator: ", ")
    }
    func clear() { chosen = []; names = [] }
    private func remove(_ r: Removal) {
        if m.act({ r == .ignore ? try m.lib.ignore(people: Array(names), groups: ordered()) : try m.lib.delete(people: Array(names), groups: ordered()) }) { clear() }
    }
    private func tick(_ on: Bool, _ what: String, _ toggle: @escaping () -> Void) -> some View {
        Button(action: toggle) { Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.title3).foregroundStyle(.white, on ? Theme.orange : .black.opacity(0.35)).shadow(color: .black.opacity(0.7), radius: 2) }
            .buttonStyle(.plain).padding(6).accessibilityLabel("Select \(what)").help(on ? "Deselect this \(what)" : "Select this \(what), to do several at once")
    }
    func header(_ t: String, _ s: String) -> some View { HStack(alignment: .firstTextBaseline) { Text(t).font(.title2.bold()); Text(s).foregroundStyle(Theme.dim); Spacer() }.padding(.top, 6) }
    func card(_ p: PersonRow, _ note: String) -> some View {
        let hint = "\(p.name), \(note)\nClick to see all faces. Double-click to see the photo large. Right-click to rename."
        return VStack(spacing: 4) {
            Thumb(face: p.cover, size: 120 * thumbs).help(hint)
                .contentShape(Rectangle()).onTapGesture(count: 2) { if let c = p.cover, m.show(Card(face: c, group: nil)) { m.big = true } }.onTapGesture { m.path.append(.person(p.id)) }
                .accessibilityLabel(p.name).accessibilityAddTraits(.isButton)
                .overlay(mark(p.key, p.cover, nil))
                .overlay(alignment: .topTrailing) { tick(names.contains(p.id), "person") { names.formSymmetricDifference([p.id]) } }
            VStack(spacing: 4) { Text(p.name).fontWeight(.medium).lineLimit(1); Text(note).font(.caption).foregroundStyle(Theme.dim) }
                .contentShape(Rectangle()).onTapGesture(count: 2) { if let c = p.cover, m.show(Card(face: c, group: nil)) { m.big = true } }.onTapGesture { m.path.append(.person(p.id)) }
                .accessibilityElement(children: .ignore).accessibilityLabel("\(p.name), \(note)").accessibilityAddTraits(.isButton).help(hint)       // last, or the pointer gets nothing
        }.peeks(p.cover, m)
            .contextMenu { Button("Rename…") { m.closePeek(); renaming = p }.help("Change the name of this person on all faces"); Button("Delete Name…") { m.closePeek(); deleting = p }.help("Take this name off every photo and out of the list"); Button("Show Faces") { m.path.append(.person(p.id)) }.help("See all faces of this person") }
    }
    func card(_ g: GroupRow) -> some View {
        let who = "\(g.suggestedName.map { "Maybe \($0)" } ?? "Unnamed"), \(g.faces == 1 ? "1 face" : "\(g.faces) faces")"
        return VStack(spacing: 4) {
            Thumb(face: g.cover, size: 120 * thumbs).help("\(who)\nClick to check the faces and name them. Double-click to see the photo large.")
                .contentShape(Rectangle()).onTapGesture(count: 2) { if m.show(Card(face: g.cover, group: g.id)) { m.big = true } }.onTapGesture { m.path.append(.group(g.id)) }
                .accessibilityLabel(who).accessibilityAddTraits(.isButton)
                .overlay(mark(g.key, g.cover, g.id))
                .overlay(alignment: .topTrailing) { tick(chosen.contains(g.id), "group") { chosen.formSymmetricDifference([g.id]) } }
                .peeks(g.cover, group: g.id, m)
            if let n = g.suggestedName { Text("\(n)?").fontWeight(.medium).foregroundStyle(Theme.orange).lineLimit(1).help("This may be \(n). Open the group to check.") }
            Text(g.photos == 1 ? "1 photo" : "\(g.photos) photos").font(.caption).foregroundStyle(Theme.dim).help(who)
        }
        .contextMenu { Button(g.faces == 1 ? "Ignore Face" : "Ignore \(g.faces) Faces") { m.act { try m.lib.ignore(try m.lib.faces(group: g.id).map(\.id)) } }.help("Stop offering this for naming. Find it again in Photos, Ignored.") }
    }
}

/// People and groups are numbered separately but share one grid, so each needs a key of its own there.
private extension PersonRow { var key: String { "person \(id)" } }
private extension PhotoRow { var key: String { "photo \(id)" } }
private extension GroupRow { var key: String { "group \(id)" } }

/// All faces of one group or person. Groups start fully selected; people start with nothing selected.
struct FacesView: View {
    @Environment(Model.self) private var m
    @Environment(\.dismiss) private var dismiss
    let opened: Opened
    @State private var faces: [FaceRow] = []
    @State private var picked = Selection()
    @State private var loaded = false
    @State private var later: [Int64] = []        // the groups after this one
    @State private var rename = false
    @State private var deleting: PersonRow?
    @State private var newName = ""
    var person: PersonRow? { if case .person(let id) = opened { return m.people.first { $0.id == id } }; return nil }
    var group: GroupRow? { if case .group(let id) = opened { return m.groups.first { $0.id == id } }; return nil }
    var body: some View {
        VStack(spacing: 0) {
            FaceGrid(faces: faces, picked: $picked, flag: person == nil)
            Divider()
            HStack {
                Text("\(picked.ids.count) of \(faces.count) selected").monospacedDigit()
                Button("All") { picked = Selection(Set(faces.map(\.id))) }.help("Select every face shown here"); Button("None") { picked = Selection() }.help("Select nothing")
                Spacer()
                if let p = person {
                    Button("Not \(p.name)") { m.act { try m.lib.reject(ids, person: p.id) } }.disabled(picked.ids.isEmpty).help("The selected faces are not \(p.name). They become unnamed again.")
                    Button("Split Off") { splitOff(p) }.disabled(picked.ids.isEmpty || picked.ids.count == faces.count).help("Take the name \(p.name) off the selected faces and put them in a group of their own")
                    NameField(button: "Move to Name", tip: "Give the selected faces this name instead", disabled: picked.ids.isEmpty) { n in m.act { try m.lib.name(ids, n) } }
                } else {
                    Button("Ignore") { m.act { try m.lib.ignore(ids) } }.disabled(picked.ids.isEmpty).help("Hide faces you do not want to name")
                    Button("Split Off") { m.act { try m.lib.split(ids) } }.disabled(picked.ids.isEmpty || picked.ids.count == faces.count).help("Move the selected faces to a new group")
                    if let n = group?.suggestedName { Button("Yes, \(n)") { m.act { try m.lib.name(ids, n) } }.buttonStyle(Prominent()).disabled(picked.ids.isEmpty).help("Name the selected faces \(n)") }
                    NameField(button: "Name \(picked.ids.count) Faces", tip: "Give the selected faces this name", disabled: picked.ids.isEmpty) { n in m.act { try m.lib.name(ids, n) } }
                }
            }.padding(12).background(Theme.panel)
        }
        .navigationTitle(person?.name ?? "Unnamed group")
        .toolbar { if let p = person { Button("Rename") { newName = p.name; rename = true }.help("Change the name of this person on all faces"); Button("Delete Name") { deleting = p }.help("Take this name off every photo and out of the list") } }
        .deletes($deleting)
        .alert("Rename", isPresented: $rename) { TextField("Name", text: $newName); Button("Rename") { if let p = person { let n = newName; if m.act({ try m.lib.rename(person: p.id, to: n) }), !m.people.contains(where: { $0.id == p.id }) { dismiss() } } }; Button("Cancel", role: .cancel) {} } message: { Text("Using a name you already have joins the two people.") }
        .onAppear(perform: load).onChange(of: m.version) { load() }
        .onChange(of: faces.map(\.id), initial: true) { m.cards = person == nil ? faces.map { Card(face: $0.id, group: nil) } : [] }
    }
    var ids: [Int64] { faces.map(\.id).filter(picked.ids.contains) }
    /// Takes the name off, as Not does, then keeps the faces together as a group that regrouping leaves alone.
    private func splitOff(_ p: PersonRow) {
        let chosen = ids
        if m.act({ try m.lib.reject(chosen, person: p.id) }) { m.act { try m.lib.split(chosen) } }
    }
    func load() {
        let was = faces.first
        m.attempt { switch opened { case .person(let i): faces = try m.lib.faces(person: i); case .group(let i): faces = try m.lib.faces(group: i) } }
        if !loaded { picked = Selection(person == nil ? Set(faces.filter { faces.count == 1 || strong($0.fit) }.map(\.id)) : []); loaded = true } else { picked.refresh(faces.map(\.id)) }
        if case .group(let g) = opened, let i = m.groups.firstIndex(where: { $0.id == g }) { let one = m.groups[i].faces == 1; later = (m.groups[(i + 1)...] + m.groups[..<i]).filter { ($0.faces == 1) == one }.map(\.id) }
        guard faces.isEmpty else { return }
        // The user named or ignored the last ones: on to the next group. If a scan regrouped them, back to the page.
        if let was, let f = try? m.lib.face(was.id), f.confirmed || f.ignored, let n = later.first(where: { x in m.groups.contains { $0.id == x } }) { m.path = [.group(n)] } else { dismiss() }
    }
}

/// A similarity as a percentage. It says how alike two faces are, not how likely a name is right.
func percent(_ v: Double) -> String { "\(Int((max(0, v) * 100).rounded()))%" }

/// 60% or more as shown: such a face starts out selected.
func strong(_ v: Double) -> Bool { (v * 100).rounded() >= 60 }

struct FaceGrid: View {
    @Environment(Model.self) private var m
    let faces: [FaceRow]; @Binding var picked: Selection; var flag = false, score = false
    @AppStorage("thumbs") private var thumbs = 1.0          // the Size slider
    @AppStorage("wholePhotos") private var whole = false          // Headshots or Full Photo
    @State private var width: CGFloat = 700
    private var cellWidth: CGFloat { (whole ? 230 : 104) * thumbs }
    private var across: Int { max(1, Int((width - 32 + 10) / (cellWidth + 10))) }
    @State private var last: Int64?          // where the arrow keys are
    @State private var me = UUID()
    @State private var before = Selection()         // what was selected before the first click of a double click
    var body: some View {
        let twice = Set(Dictionary(grouping: faces, by: \.photo).values.filter { g in g.count > (Set(g.map(\.person)).count == 1 && g[0].confirmed ? Library.limit(g[0].name ?? "") : 1) }.flatMap { $0.map(\.id) })
        ScrollViewReader { to in ScrollView { LazyVGrid(columns: [GridItem(.adaptive(minimum: cellWidth), spacing: 10)], spacing: 10) { ForEach(faces) { f in cell(f, twice.contains(f.id)) } }.padding(16) }.onChange(of: m.follow) { if let c = m.follow, c.group == nil { to.scrollTo(c.face) } }.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 } }
            .onChange(of: faces.map(\.id), initial: true) { _, ids in m.walk(.faces, me) { go(ids, $0, $1) } }.onDisappear { m.walk(.faces, me, nil) }
            .toolbar { ToolbarItem { Picker("Show", selection: $whole) { Text("Headshots").tag(false); Text("Full Photo").tag(true) }.pickerStyle(.segmented).help("Show each face close up, or the whole photo it is in with the face marked") } }
    }
    func go(_ ids: [Int64], _ x: Int, _ y: Int) {
        if ids.isEmpty { return }; let now = (m.peek?.face.id).flatMap(ids.firstIndex) ?? last.flatMap(ids.firstIndex)
        let j = now.map { Placing.step([ids.count], across: across, from: $0, right: x, down: y) } ?? 0; if j == now, m.peek != nil { return }
        last = ids[j]; if !m.show(Card(face: ids[j], group: nil)) { m.closePeek() }
    }
    func cell(_ f: FaceRow, _ twice: Bool) -> some View {
        let on = picked.ids.contains(f.id), weak = flag && f.fit < 0.45, note = score ? percent(f.score) : twice ? "Same photo" : flag && faces.count > 1 ? percent(f.fit) : "", calm = score || !(twice || weak)
        return Button {
            if Model.doubled {
                picked = before
                if m.show(Card(face: f.id, group: nil)) { m.big = true }
            } else {
                before = picked
                picked.click(f.id, shift: NSEvent.modifierFlags.contains(.shift), order: faces.map(\.id))
            }
        } label: {
            Group { if whole { WholeFace(face: f) } else { Thumb(face: f.id, size: 100 * thumbs) } }.opacity(on ? 1 : whole ? 0.7 : 0.45)
                .overlay { RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(on ? Theme.orange : .clear, lineWidth: 3) }
                .overlay(alignment: .bottomLeading) { if !note.isEmpty { Text(note).font(.caption2).padding(.horizontal, 5).padding(.vertical, 2).background(calm ? Theme.panel.opacity(0.85) : Theme.warn, in: RoundedRectangle(cornerRadius: Theme.radius)).foregroundStyle(calm ? Theme.text : .black).padding(5) } }
        }
        .buttonStyle(.plain).peeks(f.id, m).accessibilityLabel(on ? "Selected face" : "Face not selected").help(f.tip(nil, "Click to \(on ? "deselect" : "select"). Shift-click selects a range. Double-click to see the photo large.") + (score ? "\nHow alike this face is to the named ones, not the chance it is right. 60% or more is a strong match." : note == "Same photo" ? "\nSame photo: another face here is in the same photo, so they are probably not one person, unless it is a collage." : flag && !note.isEmpty ? "\nHow alike this face is to the rest of the group, not the chance it is right. 60% or more is a strong match and starts out selected." + (weak ? " This one fits less well." : "") : ""))
        .contextMenu { Button("Show Whole Photo") { m.attempt { m.photo = try m.lib.photo(f.photo) } }.help("Open the photo this face is in"); if !f.confirmed { Button(f.ignored ? "Restore Face" : "Ignore Face") { m.act { try m.lib.ignore([f.id], !f.ignored) } }.help(f.ignored ? "Offer this face for naming again" : "Stop offering this face for naming") }; Button("Delete Tag", role: .destructive) { m.act { try m.lib.delete([f.id]) } }.help(DeleteChip.help); if f.confirmed { Button("Do Not Use for Matching") { m.act { try m.lib.useAsExample([f.id], false) } }.help("Do not compare new faces with this one, for example because it is blurred"); Button("Use for Matching") { m.act { try m.lib.useAsExample([f.id], true) } }.help("Compare new faces with this one") } }
    }
}

/// The whole photo a face is in, with the face marked. The close-up stands in when the photo cannot be read.
private struct WholeFace: View {
    @Environment(Model.self) private var m
    let face: FaceRow
    @State private var img: CGImage?
    @State private var gone = false
    var body: some View {
        Color.black.opacity(0.25).aspectRatio(1.5, contentMode: .fit)
            .overlay {
                if let img { Image(decorative: img, scale: 1).resizable().scaledToFit().overlay { mark } }
                else if gone { Thumb(face: face.id, size: 96) }
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.radius))
            .contentShape(Rectangle())
            .task(id: face.photo) {
                guard let path = (try? m.lib.photo(face.photo))?.path else { gone = true; return }
                if let i = m.small(path) { img = i; return }
                try? await Task.sleep(for: .milliseconds(60)); if Task.isCancelled { return }          // scrolled past: not read
                let i = await m.tile(path); if !Task.isCancelled { img = i; gone = i == nil }
            }
    }
    private var mark: some View {
        GeometryReader { g in
            Rectangle().strokeBorder(Theme.good, lineWidth: 2)
                .frame(width: face.box.width * g.size.width, height: face.box.height * g.size.height)
                .position(x: face.box.midX * g.size.width, y: (1 - face.box.midY) * g.size.height)
        }
    }
}

/// Faces to decide about, in the Photos page: those that look like someone already named, or the ignored ones. Nothing here is a tag
/// until it is confirmed.
struct FaceListView: View {
    @Environment(Model.self) private var m
    let list: FaceList, search: String
    @State private var sets: [(PersonRow, [FaceRow])] = []
    @State private var ignored: [FaceRow] = []
    @State private var later: [Int64] = []       // the people after this one
    @State private var at: Int64?            // the person asked about
    @State private var picked = Selection()
    var body: some View {
        let cur = list == .likely ? sets.first { $0.0.id == at } : nil, faces = shown
        HStack(spacing: 0) {
            if list == .likely, !sets.isEmpty {
                List(selection: $at) { ForEach(sets, id: \.0.id) { s in HStack { Thumb(face: s.0.cover, size: 36); Text("\(s.0.name)?") }.badge(s.1.count).tag(s.0.id).help("\(s.1.count == 1 ? "1 face" : "\(s.1.count) faces") that may be \(s.0.name)") } }.scrollContentBackground(.hidden).frame(width: 220)
                Divider()
            }
            VStack(spacing: 0) {
                if faces.isEmpty { ContentUnavailableView("No faces here", systemImage: "person.crop.square", description: Text(search.isEmpty ? "Choose another filter above." : "Nothing matches “\(search)”.")).frame(maxWidth: .infinity, maxHeight: .infinity) }
                else {
                    HStack { if let p = cur?.0 { Thumb(face: p.cover, size: 64).help("\(p.name), to compare with the faces below"); VStack(alignment: .leading) { Text("Are these \(p.name)?").font(.title3.bold()); Text("Strong matches (60% or more) are selected: click to change. The percentage shows how alike the faces are, not the chance it is right.").foregroundStyle(Theme.dim) } } else { VStack(alignment: .leading) { Text("Ignored faces").font(.title3.bold()); Text("Not offered for naming. Restore the ones you want to name.").foregroundStyle(Theme.dim) } }; Spacer() }.padding(12)
                    FaceGrid(faces: faces, picked: $picked, score: list == .likely); Divider()
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("\(picked.ids.count) of \(faces.count) selected").monospacedDigit().fixedSize(); Button("All") { picked = Selection(Set(faces.map(\.id))) }.help("Select every face shown here").fixedSize(); Button("None") { picked = Selection() }.help("Select nothing").fixedSize(); Spacer(minLength: 8)
                            if let p = cur?.0 { ViewThatFits(in: .horizontal) { answer(p, "Not \(p.name)", "Yes, \(p.name)"); answer(p, "No", "Yes") }.layoutPriority(1) }
                            else { Button("Restore") { m.act { try m.lib.ignore(ids, false) } }.disabled(picked.ids.isEmpty).help("Offer the selected faces for naming again") }
                        }
                        // A row of its own, always: moving the box when the names beside it change would lose what is typed.
                        if cur != nil { NameField(button: "Someone Else", tip: "Give the selected faces this name instead", disabled: picked.ids.isEmpty) { n in m.act { try m.lib.name(ids, n) } } }
                    }.padding(12).background(Theme.panel)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear(perform: load).onChange(of: m.version) { load() }.onChange(of: search) { load() }.onChange(of: at) { picked = Selection(list == .likely ? Set(shown.filter { strong($0.score) }.map(\.id)) : []); let ids = sets.map(\.0.id); if let i = ids.firstIndex(where: { $0 == at }) { later = Array(ids[(i + 1)...]) } }
        .onChange(of: sets.flatMap { $0.1.map(\.id) }, initial: true) { m.cards = list == .likely ? sets.flatMap { $0.1.map { Card(face: $0.id, group: nil) } } : [] }
        .onChange(of: m.follow) { if let f = m.follow?.face, let s = sets.first(where: { $0.1.contains { $0.id == f } }) { at = s.0.id } }        // a preview went on to the next person
    }
    func load() {
        let q = search.trimmingCharacters(in: .whitespaces); func fits(_ s: String) -> Bool { q.isEmpty || s.localizedStandardContains(q) }
        m.attempt {
            if list == .likely { sets = try m.lib.suggestions().compactMap { p, f in let k = fits(p.name) ? f : f.filter { fits($0.file) }; return k.isEmpty ? nil : (p, k) } } else { ignored = try m.lib.ignored().filter { fits($0.file) } }
        }
        if !sets.contains(where: { $0.0.id == at }) { at = later.first { p in sets.contains { $0.0.id == p } } ?? sets.first?.0.id }        // on to the next person
        let ids = sets.map(\.0.id); if let i = ids.firstIndex(where: { $0 == at }) { later = Array(ids[(i + 1)...]) }
        picked.refresh(shown.map(\.id))
    }
    func answer(_ p: PersonRow, _ no: String, _ yes: String) -> some View {
        HStack {
            Button(no) { m.act { try m.lib.reject(ids, person: p.id) } }.disabled(picked.ids.isEmpty).help("The selected faces are not \(p.name). FaceTag will not suggest it for them again.")
            Button(yes) { m.act { try m.lib.name(ids, p.name) } }.disabled(picked.ids.isEmpty).buttonStyle(Prominent()).keyboardShortcut(.return, modifiers: .command).help("Name the selected faces \(p.name) (Command-Return)")
        }.fixedSize()
    }
    var shown: [FaceRow] { list == .ignored ? ignored : sets.first { $0.0.id == at }?.1 ?? [] }
    var ids: [Int64] { shown.map(\.id).filter(picked.ids.contains) }
}
