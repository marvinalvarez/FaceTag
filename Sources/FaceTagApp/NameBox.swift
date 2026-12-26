import AppKit
import FaceTagCore
import SwiftUI

/// A text box that shows the rest of a name you already have in grey. Tab or the right arrow accepts it. What was typed is never
/// changed otherwise, so Return always uses exactly what is in the box.
struct NameBox: View {
    let hint: String; @Binding var text: String
    let names: [String]; var focus = 0           // a new number other than 0 moves the cursor here
    var tip = "Type a name. Tab completes a name you already have."
    let submit: () -> Void; var cancel: (() -> Void)?; var arrows: ((Int, Int) -> Void)?       // arrow keys while the box is empty: right, down
    var fill: String?            // what Tab puts in if there is nothing to complete; then Tab never leaves the box
    var body: some View {
        let rest = Self.rest(text, names)
        NameInput(hint: hint, tip: tip, text: $text, rest: rest, names: names, focus: focus, submit: submit, cancel: cancel, arrows: arrows, fill: fill)
            .overlay(alignment: .leading) {
                if !rest.isEmpty, text.count < 18 { HStack(spacing: 0) { Text(text).opacity(0); Text(rest).foregroundStyle(.tertiary) }.font(.system(size: NSFont.systemFontSize)).lineLimit(1).fixedSize().padding(.leading, 7).frame(maxWidth: .infinity, alignment: .leading).clipped().allowsHitTesting(false).accessibilityHidden(true) }
            }
            .help(tip)
    }
    /// Whether a digit can mean stars: nothing is being typed. An empty name box counts as nothing. The search field needs its digits, unless a
    /// photo is `over` the page.
    static func free(_ w: NSWindow, over: Bool) -> Bool {
        guard let e = w.firstResponder as? NSTextView, e.isEditable else { return true }
        let box = e.delegate as AnyObject?
        return e.string.isEmpty && (box is NameInput.Field || (over && box is NSSearchField))
    }
    /// The rest of the first name that starts with what was typed, or nothing.
    static func rest(_ t: String, _ names: [String]) -> String {
        guard !t.isEmpty, let n = names.first(where: { $0.count > t.count && $0.lowercased().hasPrefix(t.lowercased()) }) else { return "" }
        return String(n.dropFirst(t.count))
    }
}

private struct NameInput: NSViewRepresentable {
    let hint, tip: String; @Binding var text: String; let rest: String; let names: [String]; let focus: Int
    let submit: () -> Void; let cancel: (() -> Void)?; let arrows: ((Int, Int) -> Void)?; let fill: String?

    final class Field: NSTextField {
        var wanted = false
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if wanted { grab() } }
        /// Never takes over while something is being typed in another box.
        func grab() {
            wanted = true
            DispatchQueue.main.async { [weak self] in
                guard let self, let w = self.window, self.wanted else { return }
                self.wanted = false; if self.currentEditor() != nil { return }
                if let e = w.firstResponder as? NSTextView, !e.string.isEmpty { return }
                w.makeFirstResponder(self)
            }
        }
    }
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var box: NameInput; var last = "", focus = 0       // last: what the field and `text` agreed on
        init(_ b: NameInput) { box = b }
        func controlTextDidChange(_ n: Notification) { if let f = n.object as? NSTextField { last = f.stringValue; box.text = last } }
        func control(_ c: NSControl, textView e: NSTextView, doCommandBy s: Selector) -> Bool {
            if let go = box.arrows, e.string.isEmpty, let d = [#selector(NSResponder.moveLeft(_:)): (-1, 0), #selector(NSResponder.moveRight(_:)): (1, 0), #selector(NSResponder.moveUp(_:)): (0, -1), #selector(NSResponder.moveDown(_:)): (0, 1)][s] { go(d.0, d.1); return true }
            switch s {
            case #selector(NSResponder.insertNewline(_:)): box.submit(); return true
            case #selector(NSResponder.cancelOperation(_:)): if let c = box.cancel { c(); return true }; return false
            case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.moveRight(_:)):
                let end = (e.string as NSString).length
                if s == #selector(NSResponder.insertTab(_:)), box.rest.isEmpty, let f = box.fill {
                    if !f.isEmpty, !box.names.contains(where: { $0.lowercased() == e.string.lowercased() }) { e.insertText(f, replacementRange: NSRange(location: 0, length: end)) }
                    return true
                }
                if box.rest.isEmpty || e.selectedRange() != NSRange(location: end, length: 0) { return false }
                e.insertText(box.rest, replacementRange: NSRange(location: end, length: 0)); return true
            default: return false
            }
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> Field {
        let f = Field(); f.bezelStyle = .roundedBezel; f.isBezeled = true; f.font = .systemFont(ofSize: NSFont.systemFontSize); f.lineBreakMode = .byTruncatingTail; f.usesSingleLineMode = true; f.cell?.isScrollable = true; f.isAutomaticTextCompletionEnabled = false
        f.delegate = context.coordinator; f.setContentHuggingPriority(.defaultLow, for: .horizontal); return f
    }
    func updateNSView(_ f: Field, context: Context) {
        let c = context.coordinator; c.box = self; f.placeholderString = hint; f.toolTip = tip
        if text != c.last { c.last = text; f.stringValue = text }          // changed by the app, not by typing
        if focus != c.focus { c.focus = focus; if focus != 0 { f.grab() } }
    }
    func sizeThatFits(_ p: ProposedViewSize, nsView: Field, context: Context) -> CGSize? { CGSize(width: p.width ?? 190, height: nsView.intrinsicContentSize.height) }
}

/// The stars of a photo, if it has any.
struct StarsText: View {
    let n: Int
    var body: some View { if n > 0 { Text(String(repeating: "★", count: n)).foregroundStyle(Theme.orange).fixedSize().accessibilityLabel("\(n) \(n == 1 ? "star" : "stars")").help("\(n) \(n == 1 ? "star" : "stars"). Press 1 to 5 to change, 0 to clear.") } }
}

extension Model {
    /// Names for completing, the most used first.
    var names: [String] { people.sorted { ($0.photos, $0.faces) > ($1.photos, $1.faces) }.map(\.name) }
    /// Names that contain what was typed.
    func matching(_ t: String) -> [String] { let q = t.trimmingCharacters(in: .whitespaces); return q.isEmpty ? [] : Array(names.filter { $0.localizedStandardContains(q) && $0.lowercased() != q.lowercased() }.prefix(3)) }
    /// The second click of a double click. After a name the next face comes at once, and that click must not name it too.
    static var doubled: Bool { guard let e = NSApp.currentEvent, e.type == .leftMouseUp || e.type == .leftMouseDown else { return false }; return e.clickCount > 1 }
}

extension FaceRow {
    /// What a face says when the pointer rests on it: who, in which photo, and what a click does.
    func tip(_ guess: String? = nil, _ click: String = "") -> String {
        let who = name ?? (ignored ? "Ignored face" : guess.map { "Unnamed face, maybe \($0.trimmingCharacters(in: ["?", " "]))" } ?? "Unnamed face")
        return [who, file, click].filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

/// Type a name; people you already have are offered first.
struct NameField: View {
    @Environment(Model.self) private var m
    let button: String, tip: String; var disabled = false; var typing: Binding<Bool>? = nil; let done: (String) -> Bool        // false keeps the text, so it can be corrected
    @State private var text = ""
    var matches: [PersonRow] { text.isEmpty ? [] : Array(m.people.filter { $0.name.localizedStandardContains(text) && $0.name.lowercased() != text.lowercased() }.prefix(4)) }
    var body: some View {
        HStack(spacing: 6) {
            NameBox(hint: "Name", text: $text, names: m.names, submit: go).frame(width: 190)
            ForEach(matches) { p in Button(p.name) { text = p.name; go() }.buttonStyle(.bordered).controlSize(.small).disabled(disabled).help("Use \(p.name)") }
            Button(button, action: go).fixedSize().buttonStyle(Prominent()).disabled(disabled || text.trimmingCharacters(in: .whitespaces).isEmpty).help(tip)
        }.onChange(of: text.isEmpty) { typing?.wrappedValue = !text.isEmpty }.onDisappear { typing?.wrappedValue = false }
    }
    func go() { let t = text.trimmingCharacters(in: .whitespaces); if !disabled, !t.isEmpty, done(t) { text = "" } }
}

/// At the head of the chosen face: a box to type a name, and likely names to click. The box is always nearest to the face, and does not move
/// while something is typed.
struct NameAtFace: View {
    @Environment(Model.self) private var m
    static let size = CGSize(width: 150, height: 28 + 3 * NameChips.row)
    /// Below the face if there is room, else above it, always inside the picture.
    static func place(_ c: CGRect, _ s: CGSize) -> (rect: CGRect, below: Bool) {
        let below = c.maxY + 6 + size.height <= s.height || c.minY - 6 - size.height < 0, x = min(max(c.midX - size.width / 2, 4), max(4, s.width - size.width - 4))
        return (CGRect(origin: CGPoint(x: x, y: below ? max(4, min(c.maxY + 6, s.height - size.height - 4)) : c.minY - 6 - size.height), size: size), below)
    }
    let hint: String; @Binding var text: String
    let likely: [String], focus: Int, spot: (rect: CGRect, below: Bool), help: (String) -> String, use: (String) -> Void
    var cancel: (() -> Void)?; var arrows: ((Int, Int) -> Void)?
    var body: some View {
        let names = text.isEmpty ? likely : m.matching(text)
        let box = NameBox(hint: hint, text: $text, names: m.names, focus: focus, submit: { let t = text.trimmingCharacters(in: .whitespaces); if !t.isEmpty { use(t) } }, cancel: cancel, arrows: arrows, fill: names.first ?? "").frame(width: Self.size.width).background(Theme.back, in: RoundedRectangle(cornerRadius: 6))
        VStack(spacing: 4) {
            if spot.below { box } else { Spacer(minLength: 0) }
            NameChips(names: names, help: help, use: use)
            if spot.below { Spacer(minLength: 0) } else { box }
        }.frame(width: spot.rect.width, height: spot.rect.height).position(x: spot.rect.midX, y: spot.rect.midY)
    }
}
