import FaceTagCore
import SwiftUI

/// Something that finished in the background. Shown at the top right, the newest first, as on a phone.
struct Notice: Identifiable {
    let id = UUID()
    let title: String, detail: String
    let warn: Bool          // something to look at: it stays until it is clicked or closed
    let report: SavedReport
}

struct NoticeStack: View {
    @Environment(Model.self) private var m
    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            ForEach(m.finished) { n in
                HStack(alignment: .top, spacing: 8) {
                    Button { m.open(n) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(n.title).font(.callout.weight(.semibold))
                            Text(n.detail).font(.caption).foregroundStyle(Theme.dim).lineLimit(4).fixedSize(horizontal: false, vertical: true)
                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).help("Read the report")
                    Button { m.dismiss(n) } label: { Image(systemName: "xmark").font(.caption.weight(.bold)).foregroundStyle(Theme.dim).contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityLabel("Close").help("Close this notification. The report stays in Reports.")
                }
                .padding(.horizontal, 14).padding(.vertical, 10).frame(width: 320)
                .background(Theme.raised, in: RoundedRectangle(cornerRadius: 12))
                .overlay(alignment: .leading) { Capsule().fill(n.warn ? Theme.warn : Theme.good).frame(width: 4).padding(.vertical, 10).padding(.leading, 4) }
                .shadow(color: .black.opacity(0.5), radius: 10, y: 4)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .padding(12).animation(.easeOut(duration: 0.2), value: m.finished.map(\.id))
    }
}

extension Model {
    /// Tells that a scan or a write has finished, without stopping what the user is doing.
    func tell(_ id: Int64, _ r: RunReport, removed: Int = 0) {
        let name = (r.folder as NSString).lastPathComponent, done = r.status.hasPrefix("completed")
        var parts: [String] = []
        if r.kind == "scan" {
            parts = ["\(r.new) new, \(r.changed) changed, \(r.facesFound) \(r.facesFound == 1 ? "face" : "faces") found"]
            if removed > 0 { parts.append("\(removed) missing \(removed == 1 ? "photo" : "photos") removed") }
            if r.failed > 0 { parts.append("\(r.failed) failed") }
        } else {
            parts = ["\(r.created) new, \(r.updated) updated"]
            if r.skipped + r.conflicts > 0 { parts.append("\(r.skipped + r.conflicts) left alone") }
            if r.writeFailed > 0 { parts.append("\(r.writeFailed) failed") }
        }
        let what = r.kind == "scan" ? "Scan" : r.kind == "write" ? "Writing names" : r.title
        let n = Notice(title: "\(what) \(done ? "finished" : r.status): \(name)", detail: parts.joined(separator: ". "), warn: r.status != "completed" || r.failed > 0 || r.writeFailed > 0 || r.conflicts > 0,
                       report: SavedReport(id: id, root: roots.first { $0.path == r.folder }?.id, report: r))
        finished.insert(n, at: 0); if finished.count > 5 { finished.removeLast(finished.count - 5) }
        if !n.warn { Task { try? await Task.sleep(for: .seconds(10)); dismiss(n) } }
    }
    func dismiss(_ n: Notice) { finished.removeAll { $0.id == n.id } }
    func open(_ n: Notice) { dismiss(n); shown = n.report }
}
