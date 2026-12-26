import CoreGraphics
import CoreVideo
import Foundation
import Vision

/// Finds cat faces with Apple Vision: it gives the eyes and the nose, and FaceTag cuts a square around them for the cat model.
extension Detector {
    static let clear: Float = 0.5            // least certain of both eyes and nose; below this it is often the back of a head
    static let clearAlone: Float = 0.6       // same, where the animal finder did not also see a cat

    /// The square around a cat's face in pixels from the top left, `size` being the face's scale. Upright, like the pictures the model learned from.
    static func square(_ eyes: [CGPoint], _ nose: CGPoint) -> CGRect {
        let m = CGPoint(x: (eyes[0].x + eyes[1].x) / 2, y: (eyes[0].y + eyes[1].y) / 2)
        let size = max(hypot(eyes[0].x - eyes[1].x, eyes[0].y - eyes[1].y), 1.3 * hypot(m.x - nose.x, m.y - nose.y)), side = 2.8 * size
        return CGRect(x: (m.x + nose.x) / 2 - side / 2, y: (m.y + nose.y) / 2 - 0.15 * size - side / 2, width: side, height: side)
    }

    /// Cat faces that can be compared and, unless `facesOnly`, a box around every other cat, to be named by hand.
    public static func cats(in img: CGImage, facesOnly: Bool = false) throws -> [DetectedFace] {
        let W = CGFloat(img.width), H = CGFloat(img.height), all = CGRect(x: 0, y: 0, width: W, height: H)
        var cats: [CGRect] = [], dogs: [CGRect] = []
        /// Apple's finders on a picture that shows `part` of the photo, in pixels. The part may be larger than the photo.
        func look(_ picture: CGImage, _ part: CGRect) throws -> [VNAnimalBodyPoseObservation] {
            let find = VNRecognizeAnimalsRequest(), pose = VNDetectAnimalBodyPoseRequest(); try VNImageRequestHandler(cgImage: picture).perform([find, pose])
            for o in find.results ?? [] {
                let b = o.boundingBox, r = CGRect(x: part.minX + b.minX * part.width, y: part.minY + (1 - b.maxY) * part.height, width: b.width * part.width, height: b.height * part.height).intersection(all)
                if o.labels.first?.identifier == VNAnimalIdentifier.dog.rawValue { dogs.append(r) } else if o.labels.first?.identifier == VNAnimalIdentifier.cat.rawValue, !r.isNull, !cats.contains(where: { sameFace($0, r) }) { cats.append(r) }
            }
            return pose.results ?? []
        }
        var seen: [(box: CGRect, sure: Float)] = []
        func add(_ found: [VNAnimalBodyPoseObservation], _ part: CGRect) {
            for o in found {
                guard let p = try? o.recognizedPoints(.head), let l = p[.leftEye], let r = p[.rightEye], let n = p[.nose] else { continue }
                func at(_ q: VNRecognizedPoint) -> CGPoint { CGPoint(x: part.minX + q.x * part.width, y: part.minY + (1 - q.y) * part.height) }
                let b = square([at(l), at(r)], at(n)), mid = CGPoint(x: b.midX, y: b.midY), sure = min(l.confidence, r.confidence, n.confidence), cat = cats.contains { $0.contains(mid) }
                guard b.width >= 24, sure >= (cat ? clear : clearAlone), cat || !dogs.contains(where: { $0.contains(mid) }) else { continue }
                if !seen.contains(where: { overlap($0.box, b) >= 0.3 || $0.box.contains(mid) && $0.box.width < 2 * b.width }) { seen.append((b, sure)) }
            }
        }
        func faceless(_ c: CGRect) -> Bool { !seen.contains { c.contains(CGPoint(x: $0.box.midX, y: $0.box.midY)) } }
        add(try look(img, all), all)
        // A cat that fills the photo is often missed. With a margin around the photo it is found.
        for k in [0.6, 0.35] as [CGFloat] where seen.isEmpty && (cats.isEmpty || cats.contains(where: faceless)) {
            guard let small = framed(img, k) else { continue }
            let part = all.insetBy(dx: W * (1 - 1 / k) / 2, dy: H * (1 - 1 / k) / 2); add(try look(small, part), part)
        }
        // A closer look at each cat finds faces that are small in the photo.
        for c in cats where faceless(c) {
            let part = c.insetBy(dx: -c.width * 0.15, dy: -c.height * 0.15).intersection(all).integral.intersection(all)
            guard let near = img.cropping(to: part) else { continue }
            let r = VNDetectAnimalBodyPoseRequest(); try VNImageRequestHandler(cgImage: near).perform([r]); add(r.results ?? [], part)
        }
        func upright(_ b: CGRect) -> CGRect { let c = b.intersection(all); return CGRect(x: c.minX / W, y: 1 - c.maxY / H, width: c.width / W, height: c.height / H) }
        var out = seen.compactMap { s in cut(img, s.box).flatMap { p in crop(img, upright(s.box)).map { DetectedFace(box: upright(s.box), quality: s.sure, crop: p, thumb: $0, cat: true) } } }
        if !facesOnly { for c in cats where faceless(c) {
            if let t = crop(img, upright(c)) { out.append(DetectedFace(box: upright(c), quality: 0, crop: nil, thumb: t, cat: true)) }
        } }
        return out
    }

    /// Whether a hand-drawn box is around a cat, for one whose face cannot be seen.
    public static func isCat(in img: CGImage, drawn box: CGRect) -> Bool { ((try? cats(in: img)) ?? []).contains { sameFace($0.box, box) } }

    /// People and cats. Where both finders claim the same spot it stays a person, as in the normal FaceTag.
    static func everyone(_ people: [DetectedFace], _ cats: [DetectedFace]) -> [DetectedFace] { people + cats.filter { c in !people.contains { overlap($0.box, c.box) >= 0.5 } } }

    /// The photo at part of its size in the middle of a grey picture as large as before.
    private static func framed(_ img: CGImage, _ k: CGFloat) -> CGImage? {
        let w = min(img.width, 1024), h = max(1, img.height * w / img.width), W = CGFloat(w), H = CGFloat(h)
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        c.setFillColor(CGColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: W, height: H)); c.interpolationQuality = .high
        c.draw(img, in: CGRect(x: W * (1 - k) / 2, y: H * (1 - k) / 2, width: W * k, height: H * k)); return c.makeImage()
    }

    /// The square as the cat model wants it. Parts outside the photo stay black.
    private static func cut(_ img: CGImage, _ b: CGRect) -> CVPixelBuffer? {
        let n = Embedder.catSide; var out: CVPixelBuffer?
        CVPixelBufferCreate(nil, n, n, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &out)
        guard let pb = out else { return nil }
        CVPixelBufferLockBaseAddress(pb, []); defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let c = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: n, height: n, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        c.clear(CGRect(x: 0, y: 0, width: n, height: n)); c.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: n, height: n))
        c.interpolationQuality = .high; let k = CGFloat(n) / b.width
        c.scaleBy(x: k, y: k); c.translateBy(x: -b.minX, y: -(CGFloat(img.height) - b.maxY))
        c.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height)); return pb
    }
}
