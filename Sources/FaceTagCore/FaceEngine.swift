import Accelerate
import CoreImage
import CoreML
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

/// `crop` is what the model compares. A cat without a visible face has none.
public struct DetectedFace { public let box: CGRect; public let quality: Float; let crop: CVPixelBuffer?; public let thumb: Data; public var cat = false }

public enum Detector {
    private static let developing = NSLock()
    static let copySize = 2048, copies = 200
    /// Like ImageIO's own development, but with less memory, all of it given back at once instead of after a second.
    static func develop(_ url: URL, _ maxPixel: Int, _ size: (w: Int, h: Int), brighter: Float = 0) -> CGImage? {
        // In panoramas wider than 20,000 pixels it finds only a small picture. ImageIO reads those, and needs little memory for them.
        guard let f = CIRAWFilter(imageURL: url), max(f.nativeSize.width, f.nativeSize.height) >= 0.95 * CGFloat(max(size.w, size.h)), size.w > 0 else { return nil }
        f.scaleFactor = min(1, Float(maxPixel) / Float(max(f.nativeSize.width, f.nativeSize.height)))
        if brighter > 0 { f.exposure = brighter; f.boostAmount = 0.5 }
        let c = CIContext(options: [.cacheIntermediates: false, .memoryTarget: 16]); defer { c.clearCaches() }
        guard let o = f.outputImage else { return nil }
        return c.createCGImage(o, from: o.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!)
    }
    /// The copy's name changes with the file, so a changed photo never shows an old picture.
    static func small(_ url: URL, in folder: URL) -> URL? {
        var s = stat(); guard lstat(url.path, &s) == 0 else { return nil }
        let k = SHA256.hash(data: Data("\(url.path) \(s.st_size) \(s.st_mtimespec.tv_sec).\(s.st_mtimespec.tv_nsec)".utf8))
        return folder.appendingPathComponent(k.map { String(format: "%02x", $0) }.joined() + ".jpg")
    }
    /// Only the newest copies stay.
    private static func keep(_ i: CGImage, _ to: URL) {
        let fm = FileManager.default, dir = to.deletingLastPathComponent(), d = NSMutableData()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let w = CGImageDestinationCreateWithData(d, UTType.jpeg.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(w, i, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(w), (try? (d as Data).write(to: to, options: .atomic)) != nil else { return }
        let all = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []).filter { $0.pathExtension == "jpg" }
        if all.count > copies { for u in all.map({ ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast) }).sorted(by: { $0.1 < $1.1 }).prefix(all.count - copies) { try? fm.removeItem(at: u.0) } }
    }
    static let template: [(Double, Double)] = [(38.2946, 51.6963), (73.5318, 51.5014), (56.0252, 71.7366), (41.5493, 92.3655), (70.7299, 92.2041)]

    /// Pixel size and EXIF orientation of the stored (unrotated) image.
    public static func geometry(_ url: URL) -> (w: Int, h: Int, orientation: Int) {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return (0, 0, 1) }
        return (p[kCGImagePropertyPixelWidth] as? Int ?? 0, p[kCGImagePropertyPixelHeight] as? Int ?? 0, p[kCGImagePropertyOrientation] as? Int ?? 1)
    }

    /// Reads only. Uses the embedded picture when it is large enough, as in RAW files. Phone JPEGs often hold only a 512-pixel
    /// thumbnail, in which faces are missed, so then the photo itself is decoded.
    /// `cache` is a folder for small copies of photos that have to be developed.
    public static func preview(_ url: URL, maxPixel: Int = 2048, cache: URL? = nil) throws -> CGImage {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { throw DBError(description: "no readable preview") }
        func make(_ how: CFString, _ maxPixel: Int = maxPixel) -> CGImage? {
            CGImageSourceCreateThumbnailAtIndex(src, 0, [how: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: maxPixel] as CFDictionary)
        }
        let quick = make(kCGImageSourceCreateThumbnailFromImageIfAbsent), g = geometry(url)
        if let q = quick, 2 * max(q.width, q.height) >= min(maxPixel, max(g.w, g.h)) { return q }
        // A panorama DNG has no useful picture inside and is developed whole, which takes up to 1 GB. So one at a time, and the app keeps
        // a small copy. JPEG and HEIC need a few MB.
        if let t = CGImageSourceGetType(src).flatMap({ UTType($0 as String) }), t.conforms(to: .rawImage), g.w * g.h > 8_000_000 {
            developing.lock(); defer { developing.unlock() }
            let copy = maxPixel <= copySize ? cache.flatMap { small(url, in: $0) } : nil
            if let copy, let i = try? preview(copy, maxPixel: maxPixel) { return i }
            let size = copy == nil ? maxPixel : copySize
            guard let i = autoreleasepool(invoking: { develop(url, size, (g.w, g.h)) ?? make(kCGImageSourceCreateThumbnailFromImageAlways, size) }) ?? quick else { throw DBError(description: "no readable preview") }
            guard let copy, i !== quick else { return i }
            keep(i, copy); return (try? preview(copy, maxPixel: maxPixel)) ?? i
        }
        guard let img = make(kCGImageSourceCreateThumbnailFromImageAlways) ?? quick else { throw DBError(description: "no readable preview") }
        return img
    }

    /// The photo as 32 x 32 grey values. Enough to tell the same photo from a different one.
    public static func look(_ img: CGImage) -> Data {
        var px = [UInt8](repeating: 0, count: 1024)
        if let c = CGContext(data: &px, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 32, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) { c.interpolationQuality = .high; c.draw(img, in: CGRect(x: 0, y: 0, width: 32, height: 32)) }
        return Data(px)
    }
    static func sameLook(_ a: Data, _ b: Data) -> Bool { a.count == b.count && !a.isEmpty && zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) } <= 3 * a.count }

    /// Which detected face belongs to a hand-drawn box, if any. A neighbour that only touches the box does not count.
    public static func pick(_ found: [CGRect], drawn: CGRect) -> Int? {
        found.indices.filter { drawn.contains(CGPoint(x: found[$0].midX, y: found[$0].midY)) && overlap(found[$0], drawn) >= 0.2 }.max { overlap(found[$0], drawn) < overlap(found[$1], drawn) }
    }
    /// The face inside a hand-drawn box. Looks a little outside the box, which helps the detector.
    public static func face(in img: CGImage, drawn box: CGRect) -> DetectedFace? {
        let W = CGFloat(img.width), H = CGFloat(img.height), b = box.insetBy(dx: -box.width * 0.4, dy: -box.height * 0.4)
        let r = CGRect(x: b.minX * W, y: (1 - b.maxY) * H, width: b.width * W, height: b.height * H).integral.intersection(CGRect(x: 0, y: 0, width: W, height: H))
        guard !r.isNull, let cut = img.cropping(to: r) else { return nil }
        let d = CGRect(x: (box.minX * W - r.minX) / r.width, y: 1 - ((1 - box.minY) * H - r.minY) / r.height, width: box.width * W / r.width, height: box.height * H / r.height)
        // A person first, then a cat.
        for find in [{ try faces(in: cut) }, { try cats(in: cut, facesOnly: true) }] as [() throws -> [DetectedFace]] { if let f = try? find(), let i = pick(f.map(\.box), drawn: d) { return f[i] } }
        return nil
    }

    /// `closer` looks for faces first and for eyes, nose and mouth after that. By itself the search for those uses an older face finder,
    /// which misses faces that are small, dark or turned away.
    public static func faces(in img: CGImage, closer: Bool = false) throws -> [DetectedFace] {
        let marks = VNDetectFaceLandmarksRequest(), qual = VNDetectFaceCaptureQualityRequest()
        let handler = VNImageRequestHandler(cgImage: img)
        if closer { let find = VNDetectFaceRectanglesRequest(); try handler.perform([find]); guard let f = find.results, !f.isEmpty else { return [] }; marks.inputFaceObservations = f }
        try handler.perform([marks])
        let found = marks.results ?? []
        if found.isEmpty { return [] }
        qual.inputFaceObservations = found
        try handler.perform([qual])
        let quality = Dictionary((qual.results ?? []).map { ($0.uuid, $0.faceCaptureQuality ?? 0) }, uniquingKeysWith: { a, _ in a })
        let size = CGSize(width: img.width, height: img.height)
        return found.compactMap { o in
            guard let l = o.landmarks, let a = l.leftEye, let b = l.rightEye, let nose = l.noseCrest, let lips = l.outerLips else { return nil }
            func pts(_ r: VNFaceLandmarkRegion2D) -> [(Double, Double)] { r.pointsInImage(imageSize: size).map { (Double($0.x), size.height - Double($0.y)) } }
            func mean(_ p: [(Double, Double)]) -> (Double, Double) { (p.reduce(0) { $0 + $1.0 } / Double(p.count), p.reduce(0) { $0 + $1.1 } / Double(p.count)) }
            let eyes = [mean(pts(a)), mean(pts(b))].sorted { $0.0 < $1.0 }, mouth = pts(lips)
            guard let tip = pts(nose).max(by: { $0.1 < $1.1 }), let ml = mouth.min(by: { $0.0 < $1.0 }), let mr = mouth.max(by: { $0.0 < $1.0 }),
                  let crop = align(img, [eyes[0], eyes[1], tip, ml, mr]), let thumb = thumbnail(img, o.boundingBox) else { return nil }
            return DetectedFace(box: o.boundingBox, quality: quality[o.uuid] ?? 0, crop: crop, thumb: thumb)
        }
    }

    /// A second, slower look: the photo in overlapping parts at full size, which finds small and partly hidden faces.
    static func thorough(_ url: URL, _ img: CGImage) throws -> [DetectedFace] {
        var out = try everyone(faces(in: img), cats(in: img)); let big = (try? preview(url, maxPixel: 6000)) ?? img, W = CGFloat(big.width), H = CGFloat(big.height)
        for y in [0, 0.25, 0.5] { for x in [0, 0.25, 0.5] {
            let r = CGRect(x: x * W, y: y * H, width: W / 2, height: H / 2).integral.intersection(CGRect(x: 0, y: 0, width: W, height: H))
            guard let cut = big.cropping(to: r) else { continue }
            for f in try everyone(faces(in: cut, closer: true) + faces(in: cut), cats(in: cut, facesOnly: true)) {
                guard let b = place(f.box, part: r, width: W, height: H), !out.contains(where: { ($0.crop != nil || !$0.cat) && sameFace($0.box, b) }) else { continue }
                if f.cat { out.removeAll { $0.cat && $0.crop == nil && $0.box.contains(CGPoint(x: b.midX, y: b.midY)) } }        // this cat's face is visible after all
                out.append(DetectedFace(box: b, quality: f.quality, crop: f.crop, thumb: f.thumb, cat: f.cat))
            }
        } }
        if out.contains(where: { !$0.cat }) { return out }
        // Nobody yet. The raw file holds more in the dark than the picture inside it. Not for panoramas, which need too much memory.
        let g = geometry(url)
        if CGImageSourceCreateWithURL(url as CFURL, nil).flatMap(CGImageSourceGetType).flatMap({ UTType($0 as String) })?.conforms(to: .rawImage) == true, g.w > 0, g.w * g.h < 60_000_000 {
            developing.lock(); let light = autoreleasepool { develop(url, copySize, (g.w, g.h), brighter: 3.5) }; developing.unlock()
            if let light { out += try faces(in: light, closer: true); if !out.contains(where: { !$0.cat }) { out += try people(in: light) } }
        }
        if !out.contains(where: { !$0.cat }) { out += try people(in: img) }
        return out
    }
    /// The heads of people whose face cannot be seen, from behind or as an outline. They cannot be compared, so they are named by hand.
    static func people(in img: CGImage) throws -> [DetectedFace] {
        let find = VNDetectHumanRectanglesRequest(); find.upperBodyOnly = true; try VNImageRequestHandler(cgImage: img).perform([find])
        return (find.results ?? []).filter { $0.confidence >= 0.6 }.compactMap { o in
            let b = head(o.boundingBox, aspect: CGFloat(img.width) / CGFloat(img.height)); return crop(img, b).map { DetectedFace(box: b, quality: 0, crop: nil, thumb: $0) }
        }
    }
    /// The head in a box around head and chest: a square in the middle of its upper part. `aspect` is the photo's width divided by its height.
    static func head(_ b: CGRect, aspect: CGFloat) -> CGRect {
        let h = 0.45 * b.height, w = min(b.width, h / aspect)
        return CGRect(x: b.midX - w / 2, y: b.maxY - h, width: w, height: h).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }
    /// A box found in a part of the photo, as a box in the whole photo. Nil if the part cuts through the face: a neighbouring part has it whole.
    static func place(_ f: CGRect, part r: CGRect, width W: CGFloat, height H: CGFloat) -> CGRect? {
        let e: CGFloat = 0.005
        if (f.minX < e && r.minX > 0) || (f.maxX > 1 - e && r.maxX < W) || (f.maxY > 1 - e && r.minY > 0) || (f.minY < e && r.maxY < H) { return nil }
        return CGRect(x: (r.minX + f.minX * r.width) / W, y: 1 - (r.minY + (1 - f.minY) * r.height) / H, width: f.width * r.width / W, height: f.height * r.height / H)
    }
    static func sameFace(_ a: CGRect, _ b: CGRect) -> Bool { let i = a.intersection(b); return !i.isNull && i.width * i.height > 0.4 * min(a.width * a.height, b.width * b.height) }

    /// Small picture of a hand-drawn box.
    public static func crop(_ img: CGImage, _ box: CGRect) -> Data? { thumbnail(img, box) }

    private static func align(_ img: CGImage, _ s: [(Double, Double)]) -> CVPixelBuffer? {
        let d = template, n = Double(s.count)
        let mx = s.reduce(0) { $0 + $1.0 } / n, my = s.reduce(0) { $0 + $1.1 } / n
        let ux = d.reduce(0) { $0 + $1.0 } / n, uy = d.reduce(0) { $0 + $1.1 } / n
        var a = 0.0, b = 0.0, v = 0.0
        for (p, q) in zip(s, d) { let x = p.0 - mx, y = p.1 - my, u = q.0 - ux, w = q.1 - uy; a += x * u + y * w; b += x * w - y * u; v += x * x + y * y }
        guard v > 0 else { return nil }
        a /= v; b /= v
        var out: CVPixelBuffer?
        CVPixelBufferCreate(nil, 112, 112, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &out)
        guard let pb = out else { return nil }
        CVPixelBufferLockBaseAddress(pb, []); defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let c = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: 112, height: 112, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        c.interpolationQuality = .high
        c.translateBy(x: 0, y: 112); c.scaleBy(x: 1, y: -1)
        c.concatenate(CGAffineTransform(a: a, b: b, c: -b, d: a, tx: ux - a * mx + b * my, ty: uy - b * mx - a * my))
        c.translateBy(x: 0, y: CGFloat(img.height)); c.scaleBy(x: 1, y: -1)
        c.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        return pb
    }

    private static func thumbnail(_ img: CGImage, _ box: CGRect) -> Data? {
        let W = CGFloat(img.width), H = CGFloat(img.height), side = max(box.width * W, box.height * H) * 1.5
        let r = CGRect(x: box.midX * W - side / 2, y: (1 - box.midY) * H - side / 2, width: side, height: side).intersection(CGRect(x: 0, y: 0, width: W, height: H))
        guard let cut = img.cropping(to: r) else { return nil }
        let k = min(1, 200 / CGFloat(max(cut.width, cut.height))), w = max(1, Int(CGFloat(cut.width) * k)), h = max(1, Int(CGFloat(cut.height) * k))
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        c.interpolationQuality = .high; c.draw(cut, in: CGRect(x: 0, y: 0, width: w, height: h))
        let data = NSMutableData()
        guard let small = c.makeImage(), let dst = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dst, small, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(dst) ? data as Data : nil
    }
}

public final class Embedder {
    public static let modelID = "auraface-v1+mirror/vision5pt/2"   // change when the model or the alignment changes
    public static let catID = "nekonet-effv2b0+mirror/visionpose/1"
    static let catSide = 224
    /// Which model a face was compared with. People and cats are never compared with each other.
    public static func id(cat: Bool) -> String { cat ? catID : modelID }
    private struct Net { let model: MLModel, input: String, output: String, count: Int }
    private let people: Net
    private let catURL: URL; private var catNet: Net?          // read when the first cat is found: most photos have none

    public init(modelURL: URL) throws {
        catURL = modelURL.deletingLastPathComponent().appendingPathComponent("CatEmbedding.mlpackage"); people = try Self.load(modelURL, 512)
    }
    private static func load(_ u: URL, _ count: Int) throws -> Net {
        let cfg = MLModelConfiguration(); cfg.computeUnits = .all
        guard FileManager.default.fileExists(atPath: u.path) else { throw DBError(description: "face model not found at \(u.path)") }
        let compiled = try MLModel.compileModel(at: u); defer { try? FileManager.default.removeItem(at: compiled) }
        let m = try MLModel(contentsOf: compiled, configuration: cfg)
        return Net(model: m, input: m.modelDescription.inputDescriptionsByName.keys.first!, output: m.modelDescription.outputDescriptionsByName.keys.first!, count: count)
    }

    /// Unit-length vectors stored as Float16, 512 numbers each. A cat's 128 numbers are followed by zeros, which changes no comparison. Empty without a visible face.
    public func embed(_ faces: [DetectedFace]) throws -> [Data] {
        var out = [Data](repeating: Data(), count: faces.count)
        for cat in [false, true] {
            let i = faces.indices.filter { faces[$0].cat == cat && faces[$0].crop != nil }
            if i.isEmpty { continue }
            if cat, catNet == nil {
                guard FileManager.default.fileExists(atPath: catURL.path) else { continue }          // the cat model is optional
                catNet = try Self.load(catURL, 128)
            }
            for (k, v) in zip(i, try embed(i.map { faces[$0].crop! }, cat ? catNet! : people)) { out[k] = v }
        }
        return out
    }
    private func embed(_ crops: [CVPixelBuffer], _ net: Net) throws -> [Data] {
        if crops.isEmpty { return [] }
        // Each face and its mirror image; the average is more accurate than either.
        let batch = try MLArrayBatchProvider(array: crops.flatMap { [$0, Self.mirror($0)] }.map { try MLDictionaryFeatureProvider(dictionary: [net.input: MLFeatureValue(pixelBuffer: $0)]) })
        let r = try net.model.predictions(fromBatch: batch)
        func unit(_ v: [Float]) throws -> [Float] { let n = vDSP.sumOfSquares(v).squareRoot(); guard n.isFinite, n > 0 else { throw DBError(description: "bad embedding") }; return vDSP.divide(v, n) }
        func vector(_ i: Int) throws -> [Float] {
            guard let a = r.features(at: i).featureValue(for: net.output)?.multiArrayValue, a.count == net.count else { throw DBError(description: "no embedding") }
            return try unit((0..<a.count).map { a[$0].floatValue })
        }
        return try (0..<crops.count).map { i in try (unit(vDSP.add(try vector(2 * i), try vector(2 * i + 1))) + [Float](repeating: 0, count: 512 - net.count)).map { Float16($0) }.withUnsafeBytes { Data($0) } }
    }

    private static func mirror(_ a: CVPixelBuffer) -> CVPixelBuffer {
        let n = CVPixelBufferGetWidth(a); var o: CVPixelBuffer?
        CVPixelBufferCreate(nil, n, n, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &o)
        let b = o!; CVPixelBufferLockBaseAddress(a, .readOnly); CVPixelBufferLockBaseAddress(b, [])
        defer { CVPixelBufferUnlockBaseAddress(a, .readOnly); CVPixelBufferUnlockBaseAddress(b, []) }
        for y in 0..<n {
            let p = (CVPixelBufferGetBaseAddress(a)! + y * CVPixelBufferGetBytesPerRow(a)).assumingMemoryBound(to: UInt32.self), q = (CVPixelBufferGetBaseAddress(b)! + y * CVPixelBufferGetBytesPerRow(b)).assumingMemoryBound(to: UInt32.self)
            for x in 0..<n { q[x] = p[n - 1 - x] }
        }
        return b
    }
}
