import Foundation
import ImageIO

/// What the camera and other programs wrote in a photo, and what its .xmp file says. Only reads.
public struct PhotoInfo: Equatable, Sendable {
    public var taken = "", camera = "", exposure = "", size = "", place = "", title = "", rating = "", keywords = "", sidecar = ""
    /// The stars it has now: given in FaceTag, in Capture One, in the .xmp file or in the camera, whichever counts.
    public private(set) var stars = 0
    /// One fact per line, for a tooltip.
    public var lines: [String] { [taken, camera, exposure, size, place, title, rating, keywords, sidecar].filter { !$0.isEmpty } }
    /// The most asked for, on one line.
    public var short: String { [taken, camera, exposure].filter { !$0.isEmpty }.joined(separator: "  ·  ") }

    public init(_ url: URL, stars mine: Stars? = nil) {
        let kept = [kCGImageSourceShouldCache: false] as CFDictionary
        if let src = CGImageSourceCreateWithURL(url as CFURL, kept), let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] { read(p) }
        var s = stat(); if lstat(url.path, &s) == 0 { size = [size, Int64(s.st_size).formatted(.byteCount(style: .file))].filter { !$0.isEmpty }.joined(separator: ", ") }
        sidecar = Self.sidecar(url)
        stars = Stars.now(url.path, mine, photo: rating.count); rating = String(repeating: "★", count: stars)
    }
    init(properties p: [CFString: Any]) { read(p) }

    private mutating func read(_ p: [CFString: Any]) {
        func part(_ k: CFString) -> [CFString: Any] { p[k] as? [CFString: Any] ?? [:] }
        func text(_ v: Any?) -> String { (v as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters)) }
        func number(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }
        func short(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(0...1)).grouping(.never).locale(Locale(identifier: "en_US_POSIX"))) }
        let exif = part(kCGImagePropertyExifDictionary), tiff = part(kCGImagePropertyTIFFDictionary), aux = part(kCGImagePropertyExifAuxDictionary), gps = part(kCGImagePropertyGPSDictionary), iptc = part(kCGImagePropertyIPTCDictionary)

        // As the camera's clock said, so without a time zone.
        taken = Self.date(text(exif[kCGImagePropertyExifDateTimeOriginal]))
        let make = text(tiff[kCGImagePropertyTIFFMake]), model = text(tiff[kCGImagePropertyTIFFModel]), lens = [text(exif[kCGImagePropertyExifLensModel]), text(aux[kCGImagePropertyExifAuxLensModel])].first { !$0.isEmpty } ?? ""
        let known = make.split(separator: " ").first.map { model.lowercased().contains($0.lowercased()) } ?? true
        camera = [known ? model : "\(make) \(model)", lens].filter { !$0.isEmpty }.joined(separator: ", ")
        var e: [String] = []
        if let t = number(exif[kCGImagePropertyExifExposureTime]), t > 0 { e.append(t < 0.3 ? "1/\(Int((1 / t).rounded())) s" : "\(short(t)) s") }
        if let f = number(exif[kCGImagePropertyExifFNumber]), f > 0 { e.append("f/\(short(f))") }
        if let i = number((exif[kCGImagePropertyExifISOSpeedRatings] as? [Any])?.first), i > 0 { e.append("ISO \(Int(i))") }
        if let m = number(exif[kCGImagePropertyExifFocalLength]), m > 0 { e.append("\(short(m)) mm") }
        if let b = number(exif[kCGImagePropertyExifExposureBiasValue]), abs(b) >= 0.05 { e.append("\(b > 0 ? "+" : "")\(short(b)) EV") }
        if let f = number(exif[kCGImagePropertyExifFlash]), Int(f) & 1 == 1 { e.append("flash") }
        exposure = e.joined(separator: ", ")
        if let w = number(p[kCGImagePropertyPixelWidth]), let h = number(p[kCGImagePropertyPixelHeight]), w > 0, h > 0 { let turned = (number(p[kCGImagePropertyOrientation]) ?? 1) >= 5; size = "\(Int(turned ? h : w)) × \(Int(turned ? w : h))" }
        if let a = number(gps[kCGImagePropertyGPSLatitude]), let o = number(gps[kCGImagePropertyGPSLongitude]), a != 0 || o != 0 {
            let s = text(gps[kCGImagePropertyGPSLatitudeRef]) == "S", w = text(gps[kCGImagePropertyGPSLongitudeRef]) == "W"
            place = "Location " + String(format: "%.5f, %.5f", locale: Locale(identifier: "en_US_POSIX"), s ? -abs(a) : a, w ? -abs(o) : o)
        }
        title = [text(iptc[kCGImagePropertyIPTCObjectName]), text(iptc[kCGImagePropertyIPTCCaptionAbstract])].filter { !$0.isEmpty }.joined(separator: ": "); if title.count > 160 { title = title.prefix(159) + "…" }
        if let r = number(iptc[kCGImagePropertyIPTCStarRating]), r >= 1, r <= 5 { rating = String(repeating: "★", count: Int(r)) }
        if let k = iptc[kCGImagePropertyIPTCKeywords] as? [String], !k.isEmpty { keywords = "Keywords: " + Self.some(k) }
    }
    /// "2026:12:17 21:04:05" as a date people read. Something else is not shown.
    static func date(_ s: String) -> String {
        let i = DateFormatter(); i.locale = Locale(identifier: "en_US_POSIX"); i.timeZone = TimeZone(identifier: "UTC"); i.dateFormat = "yyyy:MM:dd HH:mm:ss"
        guard let d = i.date(from: s) else { return "" }
        i.dateFormat = "EEE d MMM yyyy, HH:mm:ss"; return i.string(from: d)
    }
    private static func some(_ k: [String]) -> String { k.prefix(12).joined(separator: ", ") + (k.count > 12 ? " and \(k.count - 12) more" : "") }
    private static func sidecar(_ url: URL) -> String {
        let f = URL(fileURLWithPath: SidecarName.at(url.path)); var s = stat()
        guard lstat(f.path, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_size < 20_000_000 else { return "No .xmp file yet" }
        guard let d = try? Data(contentsOf: f), let x = try? XMPEditor.read(d) else { return "The .xmp file cannot be read" }
        return x.subject.isEmpty ? "The .xmp file has no keywords" : "Keywords in the .xmp file: " + some(x.subject)
    }
}
