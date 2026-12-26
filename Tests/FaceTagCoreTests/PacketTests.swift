import Foundation
import Testing
@testable import FaceTagCore

/// The XMP inside a raw file is found where the file says it is, without reading the picture.
@Suite struct PacketTests {
    private let xmp = Array("<x:xmpmeta xmlns:x=\"adobe:ns:meta/\">here</x:xmpmeta>".utf8)
    private func packet(_ bytes: [UInt8]) throws -> String? {
        let f = NSTemporaryDirectory() + "ft-" + UUID().uuidString + ".nef"; try Data(bytes).write(to: URL(fileURLWithPath: f))
        defer { try? FileManager.default.removeItem(atPath: f) }
        return Embedded.packet(f).map { String(decoding: $0, as: UTF8.self) }
    }
    /// A TIFF with one entry, 700, whose packet lies behind 2 MB of picture.
    @Test(arguments: [true, false]) func farBehindThePicture(_ little: Bool) throws {
        func n(_ v: Int, _ size: Int) -> [UInt8] { let b = (0..<size).map { UInt8(truncatingIfNeeded: v >> ($0 * 8)) }; return little ? b : b.reversed() }
        let at = 2_000_000
        var file: [UInt8] = Array((little ? "II" : "MM").utf8) + n(42, 2) + n(8, 4) + n(1, 2) + n(700, 2) + n(1, 2) + n(xmp.count, 4) + n(at, 4) + n(0, 4)
        file += [UInt8](repeating: 0, count: at - file.count) + xmp
        #expect(try packet(file) == String(decoding: xmp, as: UTF8.self))
    }
    @Test func otherFilesAreSearchedWhole() throws { #expect(try packet([UInt8](repeating: 0, count: 2_000_000) + xmp) == String(decoding: xmp, as: UTF8.self)) }
}
