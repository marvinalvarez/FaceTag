import FaceTagCore
import SwiftUI

/// A named face got another name: one mistake, or a new name for that person?
struct Renaming { let face: Int64, from: PersonRow, to: String, joins: Bool }

extension Model {
    /// Nil if there is nothing to ask: the face has no name yet, keeps its name, or is the only one of that person.
    func renaming(_ f: FaceRow, _ name: String) -> Renaming? {
        guard let p = (try? lib.others(face: f.id, naming: name)) ?? nil, let n = try? Library.clean(name: name) else { return nil }
        let known = people.first { $0.name.lowercased() == n.lowercased() }
        return Renaming(face: f.id, from: p, to: known?.name ?? n, joins: known != nil)
    }
}

private struct AskRenaming: ViewModifier {
    @Environment(Model.self) private var m
    @Binding var change: Renaming?
    let done: () -> Void
    func body(content: Content) -> some View {
        content.confirmationDialog("Change “\(change?.from.name ?? "")” to “\(change?.to ?? "")”", isPresented: Binding(get: { change != nil }, set: { if !$0 { change = nil } }), presenting: change) { c in
            Button("Only This Face") { if m.act({ try m.lib.name([c.face], c.to) }) { done() } }.keyboardShortcut(.defaultAction)
            Button("All \(c.from.faces) Faces of \(c.from.name)") { if m.act({ try m.lib.rename(person: c.from.id, to: c.to) }) { done() } }
        } message: { c in Text((c.joins ? "You already have \(c.to), so changing all faces makes them one person. " : "") + "All faces includes folders you removed from the list. If names were already written to .xmp files, write them again afterwards.") }
    }
}

private struct RenamePerson: ViewModifier {
    @Environment(Model.self) private var m
    @Binding var person: PersonRow?
    @State private var name = ""
    func body(content: Content) -> some View {
        content.onChange(of: person?.id) { if let person { name = person.name } }
            .alert("Rename \(person?.name ?? "")", isPresented: Binding(get: { person != nil }, set: { if !$0 { person = nil } }), presenting: person) { p in
                TextField("Name", text: $name); Button("Rename") { m.act { try m.lib.rename(person: p.id, to: name) } }; Button("Cancel", role: .cancel) {}
            } message: { p in Text("Changes all \(p.faces) faces of \(p.name), including those in folders you removed from the list. Using a name you already have joins the two people.") }
    }
}

private struct AskDeleting: ViewModifier {
    @Environment(Model.self) private var m
    @Binding var person: PersonRow?
    func body(content: Content) -> some View {
        content.confirmationDialog("Delete “\(person?.name ?? "")”?", isPresented: Binding(get: { person != nil }, set: { if !$0 { person = nil } }), presenting: person) { p in
            Button("Delete Name", role: .destructive) { m.act { try m.lib.deleteName(person: p.id) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("Files change when you next write their folder. Command-Z undoes.") }
    }
}

extension View {
    func deletes(_ person: Binding<PersonRow?>) -> some View { modifier(AskDeleting(person: person)) }
    func asks(_ change: Binding<Renaming?>, done: @escaping () -> Void = {}) -> some View { modifier(AskRenaming(change: change, done: done)) }
    func renames(_ person: Binding<PersonRow?>) -> some View { modifier(RenamePerson(person: person)) }
}
