import CoreGraphics

public enum Placing {
    /// The face under the pointer: the smallest box, if several overlap. On a button of the chosen face it stays `was`, so that
    /// reaching for a button that covers somebody else does not choose that person.
    public static func face(under p: CGPoint, boxes: [(id: Int64, box: CGRect)], buttons: [CGRect], was: Int64?) -> Int64? {
        if buttons.contains(where: { $0.insetBy(dx: -4, dy: -4).contains(p) }) { return was }
        return boxes.filter { $0.box.contains(p) }.min { $0.box.width * $0.box.height < $1.box.width * $1.box.height }?.id
    }
    /// The cross that deletes a box: on its upper right corner, inside the picture.
    public static func cross(_ c: CGRect, in all: CGSize) -> CGRect { CGRect(x: min(max(c.maxX, 10), all.width - 10) - 9, y: min(max(c.minY, 10), all.height - 10) - 9, width: 18, height: 18) }
    /// Where the Ignore button of a face goes, in a picture with its origin at the top left: beside the upper right corner, else above it,
    /// else inside the corner. It never touches what is in `avoid` (the likely names, the resize handle, the cross that deletes the box), and leaves other faces free if it can.
    public static func ignore(_ size: CGSize, face c: CGRect, avoid: [CGRect], others: [CGRect], in all: CGSize) -> CGRect {
        let gap: CGFloat = 6, side = gap + 4, w = size.width, h = size.height, page = CGRect(origin: .zero, size: all)          // `side` clears the resize handle of a small face
        let right = avoid.map(\.maxX).reduce(c.maxX, max), left = avoid.map(\.minX).reduce(c.minX, min)
        let spots = [CGPoint(x: c.maxX + side, y: c.minY), CGPoint(x: c.maxX - w, y: c.minY - gap - h), CGPoint(x: c.maxX + side, y: c.minY - gap - h), CGPoint(x: c.maxX + side + 2, y: c.minY), CGPoint(x: c.maxX - w, y: c.minY - side - 2 - h), CGPoint(x: c.maxX - w - gap, y: c.minY + gap),        // the two before the last: clear of the cross on the corner
                     CGPoint(x: right + side, y: c.minY), CGPoint(x: left - side - w, y: c.minY)].map { CGRect(origin: $0, size: size) }        // the last two: small faces in a corner
        let free = spots.filter { r in page.contains(r) && !avoid.contains { $0.insetBy(dx: -2, dy: -2).intersects(r) } }
        if let r = free.first(where: { r in !others.contains { $0.intersects(r) } }) ?? free.first { return r }
        return CGRect(x: min(max(c.maxX - w - gap, 0), max(0, all.width - w)), y: min(max(c.minY + gap, 0), max(0, all.height - h)), width: w, height: h)
    }
    /// Where an arrow key leads in a page of sections, each with rows of `across`. Counts through all sections; stays put at the edges.
    /// Down from the last row of a section goes to the first row of the next one, in the same column if there is something.
    public static func step(_ sections: [Int], across: Int, from i: Int, right: Int, down: Int) -> Int {
        let n = max(1, across), all = sections.reduce(0, +); guard all > 0 else { return 0 }
        if down == 0 { return min(max(i + right, 0), all - 1) }
        var start = 0, s = 0; while s < sections.count - 1, i >= start + sections[s] { start += sections[s]; s += 1 }
        let at = i - start, row = at / n, column = at % n, last = max(0, sections[s] - 1) / n
        if down > 0 {
            if row < last { return start + min(at + n, sections[s] - 1) }
            var next = start + sections[s]; for c in sections[(s + 1)...] { if c > 0 { return next + min(column, c - 1) }; next += c }
            return i
        }
        if row > 0 { return i - n }
        for c in sections[..<s].reversed() { start -= c; if c > 0 { return start + min((c - 1) / n * n + column, c - 1) } }
        return i
    }
}
