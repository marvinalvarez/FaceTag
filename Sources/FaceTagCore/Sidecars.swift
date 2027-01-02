import Foundation

/// Which .xmp file is whose, as LightCraft does it. Of the files with one name in a folder, a raw file comes first, otherwise the first by file name,
/// and only that one has NAME.xmp. Each of the others has its whole file name before .xmp: NAME.JPG.xmp beside NAME.NEF.
enum SidecarName {
    static let raws: Set<String> = ["dng", "cr2", "cr3", "nef", "nrw", "arw", "sr2", "srf", "raf", "orf", "rw2", "rwl", "raw", "pef", "srw", "iiq", "crw", "mrw", "x3f", "kdc", "mos", "erf", "3fr", "fff", "mef"]
    /// Everything that counts when files share a name, also the kinds FaceTag does not read.
    static let counted = raws.union(["jpg", "jpeg", "png", "tif", "tiff", "webp", "psd", "psb", "jxl", "gif", "bmp", "heic", "heif", "avif",
        "mov", "mp4", "m4v", "qt", "avi", "mts", "m2ts", "m2t", "tod", "mod", "3gp", "3g2", "mpg", "mpeg", "m2v", "vob", "nev", "mkv", "webm", "wmv", "asf", "flv", "divx"])

    private static func rank(_ f: String) -> (Int, String) { (raws.contains((f as NSString).pathExtension.lowercased()) ? 0 : 1, (f as NSString).lastPathComponent.lowercased()) }
    private static func there(_ p: String) -> Bool { var s = stat(); return lstat(p, &s) == 0 }

    /// The sidecar of `photo`, written like `photo`. `files` are those in its folder with its name; `exists` says whether there is a file of this name.
    static func of(_ photo: String, among files: [String], exists: (String) -> Bool) -> String {
        let shared = (photo as NSString).deletingPathExtension + ".xmp", full = photo + ".xmp"
        guard files.allSatisfy({ rank(photo) <= rank($0) }) else { return full }
        return !exists(shared) && exists(full) ? full : shared          // LightCraft reads either; the one that is there is kept
    }
    /// The same with the files already listed, looked up in `root`.
    static func of(_ photo: String, among files: [String], in root: String) -> String { of(photo, among: files) { there(root + "/" + $0) } }
    /// The same for a single photo, looked up on disk. `photo` is a full path, or relative to `root`.
    static func at(_ photo: String, in root: String = "") -> String {
        let base = root.isEmpty ? "" : root + "/", stem = (photo as NSString).deletingPathExtension
        let files = counted.flatMap { [stem + "." + $0, stem + "." + $0.uppercased()] }.filter { there(base + $0) }
        return of(photo, among: files) { there(base + $0) }
    }

    /// Lists each folder once, for many photos.
    struct Folders {
        let root: String
        private var dirs: [String: [String: [String]]] = [:]
        init(_ root: String) { self.root = root }
        /// The files with the same name as `rel`, whatever their kind.
        mutating func siblings(_ rel: String) -> [String] {
            let dir = (rel as NSString).deletingLastPathComponent
            if dirs[dir] == nil {
                var m: [String: [String]] = [:]
                for f in (try? FileManager.default.contentsOfDirectory(atPath: root + (dir.isEmpty ? "" : "/" + dir))) ?? [] where !f.hasPrefix(".") && counted.contains((f as NSString).pathExtension.lowercased()) {
                    m[(f as NSString).deletingPathExtension.lowercased(), default: []].append(dir.isEmpty ? f : dir + "/" + f)
                }
                dirs[dir] = m
            }
            return dirs[dir]![((rel as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased()] ?? []
        }
        mutating func sidecar(_ rel: String) -> String { let base = root + "/"; return of(rel, among: siblings(rel)) { there(base + $0) } }
    }
}

/// Does `body` for 0 to count - 1, several at once, and gives the results in order. On a NAS most of the time goes into waiting for each answer.
func together<T>(_ count: Int, _ body: (Int) throws -> T) throws -> [T] {
    var out = [Result<T, Error>?](repeating: nil, count: count)
    let lock = NSLock(); var next = 0
    DispatchQueue.concurrentPerform(iterations: min(16, count)) { _ in
        while true {
            lock.lock(); let i = next; next += 1; lock.unlock()
            if i >= count { return }
            let r = autoreleasepool { Result { try body(i) } }
            lock.lock(); out[i] = r; lock.unlock()
        }
    }
    return try out.map { try $0!.get() }
}

/// Metadata stored inside the photo itself. Once a photo has a sidecar, or the sidecar has face boxes, other apps stop reading those in the photo.
enum Embedded {
    /// The XMP packet inside a photo, if it has one.
    static func packet(_ photo: String) -> Data? {
        let jpeg = ["jpg", "jpeg"].contains((photo as NSString).pathExtension.lowercased())
        guard let d = tiff(photo) ?? (jpeg ? start(photo) : try? Data(contentsOf: URL(fileURLWithPath: photo), options: .mappedIfSafe)) else { return nil }
        var found: Data?
        if jpeg {
            let head = d.subdata(in: d.startIndex..<d.startIndex + min(d.count, 1 << 20))
            if let mark = head.range(of: Data("http://ns.adobe.com/xap/1.0/\0".utf8)), mark.lowerBound >= 4 {
                let at = mark.lowerBound, end = at - 2 + (Int(head[at - 2]) << 8 | Int(head[at - 1]))
                if end <= head.count, end > mark.upperBound { found = head.subdata(in: mark.upperBound..<end) }
            }
        } else if let a = d.range(of: Data("<x:xmpmeta".utf8)), let b = d.range(of: Data("</x:xmpmeta>".utf8), in: a.upperBound..<min(d.endIndex, a.upperBound + 4_000_000)) {
            found = d.subdata(in: a.lowerBound..<b.upperBound)
        }
        guard let p = found, p.range(of: Data("<!DOCTYPE".utf8)) == nil, p.range(of: Data("<!ENTITY".utf8)) == nil else { return nil }
        return p
    }

    private static func start(_ photo: String) -> Data? {
        guard let h = FileHandle(forReadingAtPath: photo) else { return nil }
        defer { try? h.close() }
        return try? h.read(upToCount: 1 << 20) ?? Data()
    }

    /// Where to look in a raw file that is a TIFF, as NEF and DNG are: its first directory says where the XMP is (entry 700), so the megabytes of
    /// picture need not be read. Without that entry, the first megabyte. Nil for other files: they are searched whole.
    private static func tiff(_ photo: String) -> Data? {
        guard let h = FileHandle(forReadingAtPath: photo) else { return nil }
        defer { try? h.close() }
        func read(_ at: Int, _ n: Int) -> [UInt8] { (try? h.seek(toOffset: UInt64(at))) == nil ? [] : [UInt8]((try? h.read(upToCount: n)) ?? Data()) }
        let head = read(0, 8); guard head.count == 8, head[0] == head[1], head[0] == 0x49 || head[0] == 0x4D else { return nil }
        let little = head[0] == 0x49
        func number(_ b: ArraySlice<UInt8>) -> Int { (little ? Array(b.reversed()) : Array(b)).reduce(0) { $0 << 8 | Int($1) } }
        guard number(head[2..<4]) == 42 else { return nil }
        let at = number(head[4..<8]), count = read(at, 2); guard count.count == 2 else { return nil }
        let entries = read(at + 2, number(count[...]) * 12)
        for i in stride(from: 0, to: entries.count - 11, by: 12) where number(entries[i..<i + 2]) == 700 {
            let n = number(entries[i + 4..<i + 8]); if n > 4, n <= 4_000_000 { return Data(read(number(entries[i + 8..<i + 12]), n)) }
        }
        return Data(read(0, 1 << 20))
    }

    /// What FaceTag starts from: the sidecar, with what only the photo holds. A new sidecar takes over the keywords, the people shown and the face
    /// boxes. An existing one takes over only the face boxes, and only when it has none. Nil if there is neither.
    static func seeded(_ photo: String, into old: Data?) -> Data? { graft(photo, into: old) ?? old }
    private static func graft(_ photo: String, into old: Data?) -> Data? {
        func all(_ e: XMLElement) -> [XMLElement] { [e] + (e.children ?? []).compactMap { $0 as? XMLElement }.flatMap(all) }
        func has(_ top: XMLElement, _ name: String, _ uri: String) -> Bool { all(top).contains { !$0.elements(forLocalName: name, uri: uri).isEmpty || $0.attribute(forLocalName: name, uri: uri) != nil } }
        // The sidecar first: one that has face boxes takes nothing from its photo, and searching a raw file for them takes long.
        guard let (to, descriptions) = try? XMPEditor.parse(old ?? Data(XMPEditor.empty.utf8)), let top = to.rootElement(), let d = descriptions.first,
              old == nil || !has(top, "Regions", XMPEditor.rs),
              let p = packet(photo), let from = try? XMLDocument(data: p, options: [.nodeLoadExternalEntitiesNever]), let root = from.rootElement() else { return nil }
        let wanted = [("subject", XMPEditor.dc), ("hierarchicalSubject", XMPEditor.lr), ("PersonInImage", XMPEditor.ext), ("Regions", XMPEditor.rs)]
        var found = false
        for from in all(root) where from.localName == "Description" {
            for (name, uri) in wanted where old == nil || name == "Regions" {
                for e in from.elements(forLocalName: name, uri: uri) where !has(top, name, uri) {
                    var up: XMLElement? = from
                    while let u = up {          // the namespaces declared around it come along
                        for n in u.namespaces ?? [] where !(e.namespaces ?? []).contains(where: { $0.name == n.name }) { e.addNamespace(XMLNode.namespace(withName: n.name ?? "", stringValue: n.stringValue ?? "") as! XMLNode) }
                        up = u.parent as? XMLElement
                    }
                    e.detach(); d.addChild(e); found = true
                }
            }
        }
        return found ? to.xmlData(options: [.nodePreserveAll]) : nil
    }
}
