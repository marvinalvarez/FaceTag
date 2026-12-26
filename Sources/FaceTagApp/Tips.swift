import AppKit

/// Tooltips for what macOS draws itself and SwiftUI's `.help` does not reach: the buttons and boxes of questions, and the search box.
@MainActor enum Tips {
    static func start() {
        NotificationCenter.default.addObserver(forName: NSWindow.willBeginSheetNotification, object: nil, queue: .main) { n in
            let w = n.object as? NSWindow
            DispatchQueue.main.async { MainActor.assumeIsolated { if let s = w?.attachedSheet?.contentView { question(s) } } }
        }
    }
    private static func question(_ v: NSView) {
        if let b = v as? NSButton, String(describing: type(of: b)).contains("Alert"), b.toolTip == nil { b.toolTip = tip(b.title) }
        if let f = v as? NSTextField, f.isEditable, f.toolTip == nil { f.toolTip = "Type the new name" }
        v.subviews.forEach(question)
    }
    private static func tip(_ title: String) -> String {
        if title.hasPrefix("All "), title.contains(" Faces of ") { return "Change the name on every face of this person" }
        if title.hasPrefix("Write ") { return "Write the .xmp files now. This cannot be undone." }
        return ["OK": "Close this message", "Cancel": "Close without changing anything",
                "Continue": "Go on with the folders from last time", "Continue Scan": "Go on scanning the folders from last time",
                "Start Blank": "Take the earlier folders off the list. Your photos are not touched.",
                "Remove Folder": "Take this folder off the list. Your photos are not touched.",
                "Remove All Tags": "Forget every name and every ignored or deleted face in this folder",
                "Ignore": "Stop offering these faces for naming", "Delete": "Delete what is selected, as described above",
                "Delete Name": "Take this name off every photo and out of the list",
                "Delete Copies": "Delete the kept copies. Your own photos and the log stay.",
                "Undo All": "Forget what was going to be written to all these files",
                "Rename": "Use the new name for all faces of this person", "Only This Face": "Change the name on this face alone"][title] ?? title
    }
    /// The search box in the toolbar, once the page has put it there.
    static func search(_ tip: String) {
        func find(_ v: NSView) { if let f = v as? NSSearchField { f.toolTip = tip }; v.subviews.forEach(find) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            for w in NSApp.windows {
                for case let i as NSSearchToolbarItem in w.toolbar?.items ?? [] { i.toolTip = tip; i.searchField.toolTip = tip }          // also while it is only a button
                if let v = w.contentView?.superview { find(v) }
            }
        }
    }
}
