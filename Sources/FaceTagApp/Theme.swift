import AppKit
import SwiftUI

/// Capture One's look: neutral dark greys, so colours in photos are judged fairly, and orange only for what is chosen.
/// The values are the ones Capture One 16 keeps in its own colour list.
enum Theme {
    static func grey(_ v: Int) -> Color { Color(.sRGB, white: Double(v) / 255) }
    static let back = grey(0x2d), panel = grey(0x23), line = grey(0x19), raised = grey(0x41), text = grey(0xc3), dim = grey(0x91)
    static let orange = Color(.sRGB, red: 1, green: 0x8a / 255, blue: 0x16 / 255), orangeOff = Color(.sRGB, red: 0xaa / 255, green: 0x60 / 255, blue: 0x16 / 255)
    static let warn = Color(.sRGB, red: 0.93, green: 0.78, blue: 0.32), good = Color(.sRGB, red: 0.45, green: 0.78, blue: 0.47), radius: CGFloat = 3

    /// Before the first window. The accent is set for FaceTag only, so system controls match.
    static func start() {
        UserDefaults.standard.set(1, forKey: "AppleAccentColor")
        NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
    }
}

/// The main action of a page.
struct Prominent: ButtonStyle {
    @Environment(\.isEnabled) private var on
    func makeBody(configuration c: Configuration) -> some View {
        c.label.fontWeight(.medium).lineLimit(1).fixedSize().padding(.horizontal, 12).padding(.vertical, 4).foregroundStyle(on ? .black : Theme.dim)
            .background(on ? (c.isPressed ? Theme.orangeOff : Theme.orange) : Theme.raised, in: RoundedRectangle(cornerRadius: 4))
    }
}
