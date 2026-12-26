// Draws the app icon: swift icon.swift out.png
import AppKit

let size = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
let g = NSGraphicsContext(bitmapImageRep: rep)!
NSGraphicsContext.current = g; g.imageInterpolation = .high

// The badge fills the tile. Everything stays inside it, or macOS 26 puts the icon on a grey plate.
let t = NSAffineTransform(); t.translateX(by: 100, yBy: 100); t.concat()
let orange = NSColor(red: 1.0, green: 0.55, blue: 0.1, alpha: 1), dark = NSColor(white: 0.14, alpha: 1)
let badge = NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: 824, height: 824), xRadius: 185, yRadius: 185)
NSGradient(starting: NSColor(white: 0.10, alpha: 1), ending: NSColor(white: 0.23, alpha: 1))!.draw(in: badge, angle: 90)

orange.setFill()
NSBezierPath(ovalIn: NSRect(x: 254, y: 227, width: 316, height: 370)).fill()
dark.setFill(); dark.setStroke()
for x in [322, 446] { NSBezierPath(ovalIn: NSRect(x: x, y: 428, width: 56, height: 56)).fill() }
let smile = NSBezierPath()
smile.appendArc(withCenter: NSPoint(x: 412, y: 405), radius: 78, startAngle: 205, endAngle: 335)
smile.lineWidth = 36; smile.lineCapStyle = .round; smile.stroke()

orange.setStroke()
let f = NSRect(x: 132, y: 132, width: 560, height: 560), arm: CGFloat = 150, r: CGFloat = 75
for (x, y, dx, dy) in [(f.minX, f.minY, 1, 1), (f.maxX, f.minY, -1, 1), (f.minX, f.maxY, 1, -1), (f.maxX, f.maxY, -1, -1)] as [(CGFloat, CGFloat, CGFloat, CGFloat)] {
    let p = NSBezierPath()
    p.move(to: NSPoint(x: x + dx * arm, y: y))
    p.line(to: NSPoint(x: x + dx * r, y: y))
    p.curve(to: NSPoint(x: x, y: y + dy * r), controlPoint1: NSPoint(x: x + dx * r * 0.45, y: y), controlPoint2: NSPoint(x: x, y: y + dy * r * 0.45))
    p.line(to: NSPoint(x: x, y: y + dy * arm))
    p.lineWidth = 66; p.lineCapStyle = .round; p.lineJoinStyle = .round; p.stroke()
}

try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
