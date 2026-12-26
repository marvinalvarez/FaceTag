import AppKit
import FaceTagCore
import SwiftUI

enum Page: Hashable { case people, photos, write, reports, folder(Int64) }
/// Lists of faces in the Photos page, beside its filters for photos.
enum FaceList: String, CaseIterable { case likely = "Suggestions", ignored = "Ignored" }
enum Opened: Hashable { case person(Int64), group(Int64) }

struct SavedReport: Identifiable { let id: Int64, root: Int64?, report: RunReport }

/// State shared by the window. The database calls here are small; long jobs run on their own connection.
@MainActor @Observable final class Model {
    var page: Page? = .people
    var path: [Opened] = []
    var roots: [RootRow] = []
    var people: [PersonRow] = []
    var groups: [GroupRow] = []
    var reviewCount = 0      // faces that look like someone already named
    var ignoredCount = 0
    var list: FaceList?      // chosen in the Photos page instead of a filter
    func count(_ l: FaceList) -> Int { l == .likely ? reviewCount : ignoredCount }
    var busy: String?        // a scan or something like it. Names can be written meanwhile
    var writing: String?     // sidecars are being written or put back
    var written = (done: 0, total: 0)
    var progress = ScanProgress()
    var paused = false
    var startedAt = Date()
    var scanning: String?    // folder being scanned
    var hover = false        // pointer is over the running job, or over the folder being scanned
    var removing: RootRow? { didSet { if let r = removing { cut = (try? lib.interrupted([r])) ?? 0 } } }
    var clearing: RootRow? { didSet { if let r = clearing { attempt { toClear = try lib.named(root: r.id) } } } }
    var toClear = (names: 0, photos: 0, ignored: 0, deleted: 0, held: 0)
    var cut = 0              // interrupted writes and undos in the folders about to be removed
    /// What removing folders does to files. Finishing interrupted work is the only thing that can change one.
    var promise: String { cut == 0 ? "No photos or .xmp files are changed or deleted." : "An earlier write or undo was interrupted. FaceTag finishes it first, which can change up to \(cut) .xmp files. Photos are not changed." }
    var askResume = false    // at launch, when folders are left from last time
    var left = 0             // photos still to be scanned from last time
    private var queue: [String] = []
    var shown: SavedReport?
    var error: String?
    var photo: PhotoRow?
    var startFace: Int64?          // the face to choose when that photo opens
    var finished: [Notice] = []     // what finished in the background, the newest first
    var moved: [Int64: Int] = [:]        // per folder: photos that are no longer where they were scanned
    var later: [Int64: Int] = [:]        // per folder: "Remind Me Later" was pressed at this number; forgotten when FaceTag closes
    var version = 0  // bumped after every change so open pages reload
    var changes = 0  // bumped when names or folders change, but not when only suggestions were refreshed
    var peekText = ""        // name being typed in the preview
    private var peekInside = false
    var peekHold = false     // a new box is being drawn or named in the preview, or the photo is being read again
    var big = false          // the preview fills the window
    var peek: Peek?          // large preview of the face under the pointer
    let lib: Library
    let dbPath: String
    private let model: URL
    private var control: RunControl?
    private var writeControl: RunControl?
    private let thumbs = NSCache<NSNumber, NSImage>()
    private let copies = env("FACETAG_CACHE") ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("FaceTag/Previews")
    private static func env(_ k: String) -> URL? { ProcessInfo.processInfo.environment[k].map { URL(fileURLWithPath: $0) } }
    private let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
    private var away: Task<Void, Never>?
    /// Drops the pictures kept for speed. The ones on screen stay.
    func forget() { thumbs.removeAllObjects(); photos.removeAllObjects(); tiles.removeAllObjects(); malloc_zone_pressure_relief(nil, 0) }
    /// Another app has been in front for half a minute, probably Capture One: leave the memory to it.
    func inBack(_ app: Bool) { away?.cancel(); away = app ? Task { try? await Task.sleep(for: .seconds(30)); if !Task.isCancelled { forget() } } : nil }

    init() {
        let env = ProcessInfo.processInfo.environment
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/FaceTag")
        dbPath = env["FACETAG_DB"] ?? dir.appendingPathComponent("facetag.sqlite").path
        model = env["FACETAG_MODEL"].map { URL(fileURLWithPath: $0) } ?? Bundle.main.url(forResource: "FaceEmbedding", withExtension: "mlpackage") ?? dir.appendingPathComponent("FaceEmbedding.mlpackage")
        do { lib = Library(db: try Database(path: dbPath)); try Runs(db: lib.db, model: model).recover() }
        catch { NSAlert(error: NSError(domain: "FaceTag", code: 1, userInfo: [NSLocalizedDescriptionKey: "FaceTag cannot open its database.\n\(error)"])).runModal(); exit(1) }
        // Limits in bytes: this Mac's memory is shared with Capture One. What falls out is read again when it is needed.
        thumbs.totalCostLimit = 48 << 20; photos.totalCostLimit = 96 << 20; tiles.totalCostLimit = 64 << 20
        pressure.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.forget() } }; pressure.resume()
        reload()
        attempt { left = try lib.unfinished().reduce(0) { $0 + $1.photos } }
        attempt { cut = try lib.interrupted(roots) }
        askResume = !roots.isEmpty && env["FACETAG_OPEN"] == nil
        logManual(); look(); listen()
        // With FACETAG_SHOT=/path/prefix the app saves pictures of its own windows after a few seconds, then quits.
        if let shot = env["FACETAG_SHOT"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                for (i, w) in NSApp.windows.enumerated() { if let v = w.contentView?.superview ?? w.contentView, w.isVisible, v.bounds.width > 100, let r = v.bitmapImageRepForCachingDisplay(in: v.bounds), (try? Runs(db: self.lib.db, model: self.model).checkOutside(URL(fileURLWithPath: shot))) != nil { v.cacheDisplay(in: v.bounds, to: r); try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(shot)-\(i).png")) } }
                NSApp.terminate(nil)
            }
        }
        // For checking screens without clicking: FACETAG_OPEN=group:12, person:3, photo:7, peek:7 (a face), singles, report:2, review or review:7 (a face there), photos, write, reports or log (scans the first folder)
        if let o = env["FACETAG_OPEN"]?.split(separator: ":"), let k = o.first {
            let n = o.count > 1 ? Int64(o[1]) ?? 0 : 0
            if k == "review" { list = .likely; if n > 0 { hover(n, group: nil, CGRect(x: 520, y: 200, width: 100, height: 100)) } } else if k == "ignored" { list = .ignored }
            page = ["review": .photos, "ignored": .photos, "photos": .photos, "write": .write, "reports": .reports][k] ?? .people
            if k == "folder" { page = .folder(n) }
            if k == "group" { path = [.group(n)] } else if k == "person" { path = [.person(n)] } else if k == "photo" { photo = try? lib.photo(n) } else if k == "log", let r = roots.first { scan(r.path); hover = true } else if k == "peek" { hover(n, group: groups.first { $0.cover == n }?.id, CGRect(x: 250, y: 300, width: 120, height: 120)) } else if k == "report" { shown = try? reports().first { $0.id == n } }
        }
    }

    func reload() {
        attempt { roots = try lib.roots(); people = try lib.people(); groups = try lib.groups(); reviewCount = try lib.suggestions().reduce(0) { $0 + $1.1.count }; ignoredCount = try lib.ignored().count }
        if let l = list, count(l) == 0 { list = nil }        // the last one is done: back to the photos
        version += 1
    }
    /// Notices photos that were moved or deleted outside FaceTag, and goes on with the others.
    func look() {
        guard busy == nil else { return }
        let p = dbPath, all = roots
        Task { let r = await Task.detached { () -> [Int64: (gone: Int, changed: Bool)] in guard let l = (try? Database(path: p)).map(Library.init) else { return [:] }; return all.reduce(into: [:]) { o, r in o[r.id] = try? l.look(r) } }.value; found(r) }
    }
    private func found(_ r: [Int64: (gone: Int, changed: Bool)]) {
        for (k, v) in r where moved[k] != v.gone { moved[k] = v.gone }
        if r.values.contains(where: \.changed) { reload() }
    }
    /// Moved photos to warn about in this folder.
    func warn(_ r: RootRow) -> Int { let n = moved[r.id] ?? 0; return n > later[r.id] ?? 0 ? n : 0 }
    var movedNow: Int { roots.reduce(0) { $0 + warn($1) } }
    func remindLater(_ rs: [RootRow]) { for r in rs { later[r.id] = moved[r.id] } }
    func acknowledge(_ rs: [RootRow]) { attempt { for r in rs { try lib.acknowledge(root: r.id); moved[r.id] = 0; later[r.id] = nil } }; look() }
    func attempt(_ f: () throws -> Void) { do { try f() } catch { self.error = "\(error)" } }
    /// Runs a change, then refreshes. Returns false if it failed.
    /// A name that would be in one photo twice is a question, not an error: it is right in a collage.
    @discardableResult func act(_ f: () throws -> Void) -> Bool {
        do {
            do { try f() } catch let c as Library.Clash {
                guard let t = ask(c) else { reload(); return false }
                lib.twice = t; defer { lib.twice = .ask }; try f()
            }
            done(); return true
        } catch { self.error = "\(error)"; reload(); return false }
    }
    private func ask(_ c: Library.Clash) -> Library.Twice? {
        closePeek(); let a = NSAlert(), who = c.name.isEmpty ? "This person" : c.name, n = c.photos.count, rest = c.total - c.faces
        a.messageText = "\(who) would be in \(n == 1 ? "this photo" : "\(n) photos") more than once"
        a.informativeText = "That is right for a collage, a mirror or a picture in a picture. Otherwise one of the faces is someone else.\n\n\(c.photos.prefix(3).map(\.path).joined(separator: "\n"))\(n > 3 ? "\nand \(n - 3) more" : "")"
        if let i = try? Detector.preview(URL(fileURLWithPath: c.photos[0].path), maxPixel: 1000, cache: copies) {
            let k = min(420 / CGFloat(i.width), 300 / CGFloat(i.height)), v = NSImageView(frame: NSRect(x: 0, y: 0, width: CGFloat(i.width) * k, height: CGFloat(i.height) * k)); v.image = NSImage(cgImage: i, size: v.frame.size); a.accessoryView = v
        }
        if rest > 0 { a.addButton(withTitle: "Skip \(c.faces == 1 ? "This Face" : "\(c.faces) Faces"), Name \(rest)").toolTip = "Leave the faces in \(n == 1 ? "this photo" : "these photos") without this name, and name the others" }
        a.addButton(withTitle: c.total > 1 ? "Name All \(c.total)" : "Yes, More Than Once").toolTip = "Use the name for these faces too"
        a.addButton(withTitle: "Cancel").toolTip = "Change nothing"
        let r = a.runModal(); if rest > 0 { return r == .alertFirstButtonReturn ? .skip : r == .alertSecondButtonReturn ? .allow : nil }
        return r == .alertFirstButtonReturn ? .allow : nil
    }
    private func done() { thumbs.removeAllObjects(); changes += 1; reload(); suggest(); logManual() }

    nonisolated static let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    nonisolated static let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
    private var logging = false
    private var logAgain = false
    private var logFailed = false        // say it once, not after every name
    var logged = 0                       // bumped when the manual tag log changed
    /// Records faces drawn by hand, with a copy of the photo, in the background. Naming never waits for it. See ManualLog.
    private func logManual() {
        if logging { logAgain = true; return }
        logging = true; let p = dbPath, v = Self.version
        Task {
            let e = await Task.detached(priority: .utility) { () -> String? in do { try ManualLog.sync(try Database(path: p), app: v); return nil } catch { return "\(error)" } }.value
            logging = false; logged += 1; if let e, !logFailed { error = "Your names are saved, but a face drawn by hand could not be added to the manual tag log. FaceTag tries again after your next change.\n\(e)" }
            logFailed = e != nil; if logAgain { logAgain = false; logManual() }
        }
    }
    func showManualLog() { let u = ManualLog.folder(lib.db); if FileManager.default.fileExists(atPath: u.path) { NSWorkspace.shared.open(u) } else { error = "No face has been drawn or resized by hand yet." } }
    func deleteManualCopies() { attempt { try ManualLog.deleteCopies(lib.db) }; logged += 1 }

    func valid(_ name: String) -> Bool { do { _ = try Library.clean(name: name); return true } catch { self.error = "\(error)"; return false } }

    private var suggesting = false
    private var suggestAgain = false
    /// Looks for more photos of the people named so far, without blocking the window.
    private func suggest() {
        if suggesting { suggestAgain = true; return }
        suggesting = true; let p = dbPath
        Task {
            let e = await Task.detached { () -> String? in do { try Clusterer().refreshSuggestions(try Database(path: p)); return nil } catch { return "\(error)" } }.value
            suggesting = false; if let e { error = e }; reload(); if suggestAgain { suggestAgain = false; suggest() }
        }
    }

    func thumb(_ id: Int64) -> NSImage? {
        if let i = thumbs.object(forKey: NSNumber(value: id)) { return i }
        guard let d = lib.thumb(id), !d.isEmpty, let i = NSImage(data: d) else { return nil }
        thumbs.setObject(i, forKey: NSNumber(value: id), cost: i.representations.reduce(0) { $0 + 4 * $1.pixelsWide * $1.pixelsHigh }); return i
    }

    // MARK: preview on hover

    private var peekID: Int64?                       // the face under the pointer
    private var peekTask: Task<Void, Never>?
    private var closeTask: Task<Void, Never>?
    private var rested: NSPoint?                     // pointer position that must not open a preview: after naming, cards move under a still pointer
    private let photos = NSCache<NSString, CGImage>()
    /// A photo being read. Everyone who wants it waits for the same reading; if nobody does any more, it is not started.
    private final class Reading { let op: BlockOperation, out = Tile(); var waiting = 0; init(_ o: BlockOperation) { op = o } }
    private var reading: [String: Reading] = [:]
    private var ahead: [Task<Void, Never>] = []
    private let photoQueue: OperationQueue = { let q = OperationQueue(); q.maxConcurrentOperationCount = 3; q.qualityOfService = .userInitiated; return q }()
    private let notices = OperationQueue()         // tells those who wait; must not take a place in the other queue
    /// A few at a time, since each needs up to 70 MB while it is read. `soon` lets photos that are on screen go first.
    func image(_ path: String, _ size: Int = 1600, soon: Bool = false) async -> CGImage? {
        let key = "\(size) \(path)"; if let i = photos.object(forKey: key as NSString) { return i }
        let r: Reading
        if let x = reading[key] { r = x } else {
            let c = copies, op = BlockOperation(); r = Reading(op); reading[key] = r; let out = r.out
            op.addExecutionBlock { [weak op] in if op?.isCancelled == false { autoreleasepool { out.img = try? Detector.preview(URL(fileURLWithPath: path), maxPixel: size, cache: c) } } }
            op.queuePriority = soon ? .low : .veryHigh; photoQueue.addOperation(op)
        }
        if !soon { r.op.queuePriority = .veryHigh }
        r.waiting += 1
        await withTaskCancellationHandler { await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in let done = BlockOperation { c.resume() }; done.addDependency(r.op); notices.addOperation(done) } } onCancel: { Task { @MainActor in self.leave(key, r) } }
        if reading[key] === r { reading[key] = nil }
        if let i = r.out.img { photos.setObject(i, forKey: key as NSString, cost: i.bytesPerRow * i.height) }; return r.out.img
    }
    private func leave(_ key: String, _ r: Reading) { r.waiting -= 1; if r.waiting <= 0, !r.op.isExecuting, !r.op.isFinished { r.op.cancel(); if reading[key] === r { reading[key] = nil } } }
    /// Reads the photos that probably come next, instead of the ones expected before.
    func prepare(_ paths: [String]) { ahead.forEach { $0.cancel() }; ahead = paths.map { p in Task { _ = await image(p, 2048, soon: true) } } }
    /// Date, camera, exposure, place and the names in the .xmp file. Read again each time, since the .xmp file can change; it takes a few milliseconds.
    func info(_ path: String, _ id: Int64) async -> PhotoInfo { let s = (try? lib.stars(photo: id)) ?? nil; return await Task.detached { PhotoInfo(URL(fileURLWithPath: path), stars: s) }.value }

    // MARK: stars

    @ObservationIgnored var chosen: [Int64] = []         // selected in the Photos page
    @ObservationIgnored var previewed: Int64?            // the photo in Write Names
    @ObservationIgnored var pointed: Int64?              // a photo under the pointer, where there is nothing to select
    /// What the arrow keys do on each page: so many steps right and down. A page only takes back its own.
    enum Walk { case people, faces, photos, write, reports }
    @ObservationIgnored private var walks: [Walk: (owner: UUID, go: (Int, Int) -> Void)] = [:]
    func walk(_ w: Walk, _ owner: UUID, _ go: ((Int, Int) -> Void)?) { if let go { walks[w] = (owner, go) } else if walks[w]?.owner == owner { walks[w] = nil } }
    private var walking: ((Int, Int) -> Void)? {
        if photo != nil || shown != nil || peekHold || !peekText.isEmpty { return nil }
        switch page { case .people: return walks[path.isEmpty ? .people : .faces]?.go; case .photos: return walks[list == nil ? .photos : .faces]?.go; case .write: return walks[.write]?.go; case .reports: return walks[.reports]?.go; default: return nil }
    }
    @ObservationIgnored private var keyMonitor: Any?
    /// The photos that get stars from the keyboard: the one that is open, else the one in the preview, else what is chosen on the page.
    private var rated: [Int64] {
        if shown != nil { return [] }; if let photo { return [photo.id] }; if let peek { return [peek.face.photo] }
        if let f = peekID, let p = try? lib.face(f)?.photo { return [p] }        // a face under the pointer whose preview is not open yet, or was closed
        switch page { case .photos: return list == nil ? chosen : []; case .write: return previewed.map { [$0] } ?? []; case .people: return path.isEmpty ? pointed.map { [$0] } ?? [] : []; default: return [] }
    }
    /// 1 to 5 give stars and 0 takes them away, unless something is being typed.
    private func listen() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            nonisolated(unsafe) let e = e        // these always come on the main thread
            return MainActor.assumeIsolated {
                // The arrow keys go through what the page shows wherever the cursor is, for example still in the sidebar, unless something is being typed.
                if let self, let walk = self.walking, let d = [123: (-1, 0), 124: (1, 0), 125: (0, 1), 126: (0, -1)][e.keyCode],
                   e.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]), let w = e.window, NSApp.modalWindow == nil, w.attachedSheet == nil, !w.isSheet, NameBox.free(w, over: true) { walk(d.0, d.1); return nil }
                // Space selects or deselects the group or person the arrow keys are on: no steps right or down.
                if let self, e.keyCode == 49, self.page == .people, self.path.isEmpty, !self.big, let walk = self.walking,
                   e.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]), let w = e.window, NSApp.modalWindow == nil, w.attachedSheet == nil, !w.isSheet, NameBox.free(w, over: true) { if !e.isARepeat { walk(0, 0) }; return nil }
                // Escape closes the maximized preview, unless a name is being typed or a new box is open.
                if let self, e.keyCode == 53, self.big, self.peekText.isEmpty, !self.peekHold, let w = e.window, NSApp.modalWindow == nil, w.attachedSheet == nil, !w.isSheet { self.closePeek(); return nil }
                // Return opens the photo the arrow keys stopped at in People.
                if let self, e.keyCode == 36, self.page == .people, self.path.isEmpty, self.photo == nil, self.shown == nil, self.peek == nil, let p = self.pointed, let w = e.window, NSApp.modalWindow == nil, w.attachedSheet == nil, !w.isSheet, NameBox.free(w, over: true) { self.attempt { self.photo = try self.lib.photo(p) }; return nil }
                guard let self, let n = e.charactersIgnoringModifiers.flatMap(Int.init), (0...5).contains(n), e.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]), let w = e.window, NSApp.modalWindow == nil, w.attachedSheet == nil, !w.isSheet || self.photo != nil,
                      NameBox.free(w, over: self.photo != nil || self.peek != nil) else { return e }
                let ids = self.rated; if ids.isEmpty { return e }
                if !e.isARepeat { self.attempt { try self.lib.rate(ids, n) }; self.version += 1; self.changes += 1 }
                return nil
            }
        }
    }
    private let tiles = NSCache<NSString, CGImage>()
    private let tileQueue: OperationQueue = { let q = OperationQueue(); q.maxConcurrentOperationCount = 4; q.qualityOfService = .userInitiated; return q }()
    func small(_ path: String) -> CGImage? { tiles.object(forKey: path as NSString) }
    /// A small picture for the Photos page. A few at a time; ones scrolled past before their turn are not read.
    func tile(_ path: String) async -> CGImage? {
        let q = tileQueue, c = copies, op = BlockOperation(), out = Tile()
        op.addExecutionBlock { [weak op] in if op?.isCancelled == false { autoreleasepool { out.img = try? Detector.preview(URL(fileURLWithPath: path), maxPixel: 480, cache: c) } } }
        await withTaskCancellationHandler { await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in op.completionBlock = { c.resume() }; q.addOperation(op) } } onCancel: { op.cancel() }
        if let i = out.img { tiles.setObject(i, forKey: path as NSString, cost: i.bytesPerRow * i.height) }; return out.img
    }
    private final class Tile: @unchecked Sendable { var img: CGImage? }
    /// Who an unnamed face probably is, unless that person is already named in the photo as often as possible.
    func guess(_ f: FaceRow, _ all: [FaceRow]) -> String? { f.suggestion.flatMap { p in Library.complete(all).contains(p) ? nil : people.first { $0.id == p }.map { $0.name + "?" } } }
    /// In use: the pointer is in the preview, or a name is being typed there.
    private var peekBusy: Bool { peekInside || peekHold || !peekText.isEmpty || big }
    /// The Hover switch.
    static var hovering: Bool { UserDefaults.standard.object(forKey: "hover") as? Bool ?? true }
    func hover(_ face: Int64, group: Int64?, _ anchor: CGRect) {
        if big || !Self.hovering { return }
        if peekID == face || NSEvent.mouseLocation == rested { return }
        rested = nil; led = false; peekTask?.cancel(); peekID = face; if peek?.face.id == face { closeTask?.cancel(); return }
        peekTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, !peekBusy, let f = try? lib.face(face), let path = try? lib.photo(f.photo)?.path else { return }
            let img = await image(path)
            if !Task.isCancelled, peekID == face, !peekBusy { closeTask?.cancel(); peek = Peek(face: f, group: group, anchor: anchor, img: img) }
        }
    }
    func unhover(_ face: Int64) { if !big, peekID == face { peekTask?.cancel(); peekID = nil; closeSoon() } }
    func inside(_ on: Bool) { peekInside = on; if on { closeTask?.cancel(); if led { led = false; peekID = nil } } else { closeSoon() } }
    /// Leaves time to move from the face into the preview.
    private func closeSoon() {
        closeTask?.cancel()
        closeTask = Task { try? await Task.sleep(for: .milliseconds(450)); if !Task.isCancelled, !peekBusy, rested == nil || NSEvent.mouseLocation != rested, peekID != peek?.face.id { peek = nil } }
    }
    /// What can be named on the page that is shown, in its order.
    @ObservationIgnored var cards: [Card] = []
    @ObservationIgnored private var spots: [Int64: CGRect] = [:]     // where the faces are on the page
    @ObservationIgnored private var led = false                       // the preview went on by itself; the pointer is somewhere else
    var follow: Card?                                                 // the page scrolls here
    func placed(_ face: Int64, _ r: CGRect?) { spots[face] = r; if led, let r, peek?.face.id == face, peek?.anchor != r { peek?.anchor = r } }
    /// The others, starting after this one and going round.
    func after(_ p: Peek) -> [Card] {
        guard let i = cards.firstIndex(where: { $0.group == p.group && (p.group != nil || $0.face == p.face.id) }) else { return [] }
        return Array(cards[(i + 1)...] + cards[..<i])
    }
    private func still(_ all: [Card]) -> Card? {
        for c in all {
            if let g = c.group { if let r = groups.first(where: { $0.id == g }) { return Card(face: r.cover, group: g) } }
            else if let f = try? lib.face(c.face), !f.confirmed, !f.ignored { return c }
        }
        return nil
    }
    func ready(_ later: [Card]) { if let c = still(later), let f = try? lib.face(c.face), let p = try? lib.photo(f.photo)?.path { Task { _ = await image(p, soon: true) } } }
    /// After a name in the preview: the preview of the next group or face that has none. False if there is none.
    func next(_ later: [Card], from old: CGRect) -> Bool {
        guard let c = still(later) else { return false }; return show(c, from: old)
    }
    /// The preview of this card, without the pointer: after a name, or with the arrow keys.
    @discardableResult func show(_ c: Card, from old: CGRect? = nil) -> Bool {
        guard let f = try? lib.face(c.face), let path = try? lib.photo(f.photo)?.path else { return false }
        peekTask?.cancel(); closeTask?.cancel(); peekText = ""; peekHold = false; peekInside = false; rested = NSEvent.mouseLocation; peekID = c.face; led = true; follow = c
        peekTask = Task {
            let img = await image(path); if Task.isCancelled || peekID != c.face { return }
            closeTask?.cancel(); peek = Peek(face: f, group: c.group, anchor: spots[c.face] ?? old ?? peek?.anchor ?? CGRect(x: 320, y: 300, width: 120, height: 120), img: img)
        }
        return true
    }
    func closePeek() { peekTask?.cancel(); closeTask?.cancel(); peek = nil; big = false; peekText = ""; peekInside = false; peekHold = false; rested = NSEvent.mouseLocation }
    func rest() { rested = NSEvent.mouseLocation }

    // MARK: jobs

    private func job(_ title: String, _ work: @escaping @Sendable (Runs, RunControl) -> (Int64, RunReport)) {
        guard busy == nil else { return }
        busy = title; progress = ScanProgress(); paused = false; startedAt = Date(); let c = RunControl(); control = c
        let p = dbPath, m = model
        Task {
            let r = await Task.detached { () -> Result<(Int64, RunReport), Error> in Result { let db = try Database(path: p); return work(Runs(db: db, model: m), c) } }.value
            photos.removeAllObjects(); tiles.removeAllObjects(); busy = nil; control = nil; scanning = nil; hover = false; thumbs.removeAllObjects(); changes += 1
            var removed = 0
            if case .success(let (_, rep)) = r, rep.kind == "scan", rep.status.hasPrefix("completed"), !rep.next.contains(where: { $0.hasPrefix("Part of the folder could not be read") }) {
                attempt { if let root = try lib.roots().first(where: { $0.path == FaceTagCore.Scanner.clean(rep.folder) }) { removed = try FaceTagCore.Scanner(db: lib.db).forgetMissing(root: root.id).count } }
            }
            reload()
            if !queue.isEmpty, case .success(let (_, rep)) = r, rep.kind == "scan", rep.status.hasPrefix("completed") { tell(r, removed: removed); return scan(queue.removeFirst()) }
            queue = []
            tell(r, removed: removed)
        }
    }
    private func tell(_ r: Result<(Int64, RunReport), Error>, removed: Int = 0) {
        switch r { case .success(let (id, rep)): tell(id, rep, removed: removed); case .failure(let e): error = "\(e)" }
    }
    func addFolder() {
        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.prompt = "Scan"; p.message = "Choose a folder of photos. FaceTag only reads it."
        if p.runModal() == .OK, let u = p.url { scan(u.path) }
    }
    func scan(_ folder: String) {
        guard busy == nil else { return }
        scanning = Scanner.clean(folder)
        job("Starting") { r, c in r.scan(folder, readers: 4, control: c) { t, p in DispatchQueue.main.async { MainActor.assumeIsolated { self.advance(t, p) } } } }
    }
    /// Reads photos again, more thoroughly, for faces that were missed. Named, ignored and hand-drawn faces stay.
    func rescan(_ root: RootRow) { guard busy == nil else { return }; if act({ try lib.lookAgain(root: root.id) }) { scan(root.path) } }
    func rescan(photos ids: [Int64]) { guard busy == nil else { return }; var f: [String] = []; if act({ f = try lib.lookAgain(photos: ids) }), !f.isEmpty { queue = Array(f.dropFirst()); scan(f[0]) } }
    /// One photo, without a report. Returns what to tell the user, or nil if it failed.
    func rescan(photo: Int64) async -> String? {
        guard busy == nil else { return nil }
        busy = "Looking for faces"; progress = ScanProgress(); paused = false; let p = dbPath, m = model
        let r = await Task.detached { Result { try Runs(db: try Database(path: p), model: m).again(photo: photo) } }.value
        busy = nil; thumbs.removeAllObjects(); changes += 1; reload()
        switch r { case .success(let n): return n > 0 ? "\(n) more \(n == 1 ? "face" : "faces") found." : "No other faces found. Drag a box around a face to add it."; case .failure(let e): error = "\(e)"; return nil }
    }
    /// Shows how far a scan is, and every few seconds the photos, faces and groups found so far.
    private func advance(_ title: String, _ p: ScanProgress) {
        guard busy != nil else { return }
        let new = busy != title || p.grouped != progress.grouped || Date().timeIntervalSince(shownAt) > 3
        busy = title; progress = p
        if new { shownAt = Date(); if peek == nil { rest() }; reload() }        // cards may move under a pointer that is still: that must not open a preview
    }
    private var shownAt = Date.distantPast
    /// Has a lane of its own, beside a scan.
    private func sidecars(_ title: String, _ total: Int, _ work: @escaping @Sendable (Runs, RunControl) -> (Int64, RunReport)) {
        guard writing == nil else { return }
        writing = title; written = (0, total); let c = RunControl(), p = dbPath, m = model; writeControl = c
        Task {
            let r = await Task.detached { () -> Result<(Int64, RunReport), Error> in Result { work(Runs(db: try Database(path: p), model: m), c) } }.value
            writing = nil; writeControl = nil; changes += 1; reload()
            tell(r)
        }
    }
    func write(_ items: [SidecarWriter.Item], _ root: RootRow) { sidecars("Writing names", items.count) { r, c in r.write(items, root: root, control: c) { d, _ in DispatchQueue.main.async { MainActor.assumeIsolated { self.written.done = d } } } } }
    func cancelWrite() { writeControl?.cancel() }
    func regroup() { let p = dbPath; guard busy == nil else { return }; busy = "Grouping faces"
        Task { let e = await Task.detached { () -> String? in do { try Clusterer().run(try Database(path: p)); return nil } catch { return "\(error)" } }.value; busy = nil; if let e { error = e }; reload() } }
    func pause() { paused.toggle(); control?.pause(paused) }
    func cancel() { control?.cancel() }

    func plan(_ root: RootRow, _ control: RunControl, soFar: @escaping @MainActor ([SidecarWriter.Item], Int, Int) -> Void) async -> [SidecarWriter.Item]? {
        let p = dbPath
        let still = busy == nil
        let (seen, r) = await Task.detached { () -> ((gone: Int, changed: Bool)?, Result<[SidecarWriter.Item], Error>) in
            let seen = still ? try? Library(db: try Database(path: p)).look(root) : nil
            return (seen, Result { try SidecarWriter(db: try Database(path: p), root: root).plan(control: control, soFar: { i, n, all in Task { @MainActor in soFar(i, n, all) } }) })
        }.value
        if let seen { found([root.id: seen]) }
        switch r { case .success(let i): return i; case .failure(let e): error = "\(e)"; return nil }
    }
    /// Keeps the folders from last time and finishes any scan that was cut short.
    func resume() { attempt { queue = try lib.unfinished().map(\.path) }; if !queue.isEmpty { scan(queue.removeFirst()) } }
    func startBlank() { act { try lib.remove(roots, finish: cut > 0) } }
    /// Forgets everything decided about a folder's faces and groups the faces again, so they can be named afresh.
    func clear(_ root: RootRow) { if act({ try lib.clear(root: root.id) }) { path = []; regroup() } }
    func remove(_ root: RootRow) { if act({ try lib.remove(root: root, finish: cut > 0) }) { path = [] } }
    /// True if the sidecar of a replaced photo still names the people from the old one.
    func outdated(_ photo: Int64) -> Bool { roots.contains { ((try? SidecarWriter(db: lib.db, root: $0).outdated(photo: photo)) ?? []).isEmpty == false } }
    func contents(_ i: SidecarWriter.Item, _ root: RootRow) async -> Result<(old: String?, new: String?), Error> {
        let p = dbPath
        return await Task.detached { Result { let c = try SidecarWriter(db: try Database(path: p), root: root).contents(i); return (c.old.map { String(decoding: $0, as: UTF8.self) }, c.new.map { String(decoding: $0, as: UTF8.self) }) } }.value
    }
    func moved(_ root: RootRow) {
        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.prompt = "Use This Folder"; p.message = "Choose where “\(root.name)” is now. FaceTag checks that every photo is there."
        if p.runModal() == .OK, let u = p.url { act { _ = try Scanner(db: lib.db).relocate(from: root.path, to: u.path) } }
    }
    func export(_ s: SavedReport, _ type: String) {
        let p = NSSavePanel(); p.nameFieldStringValue = "FaceTag report \(s.id).\(type)"
        guard p.runModal() == .OK, let u = p.url else { return }
        attempt {
            let j = JSONEncoder(); j.outputFormatting = [.prettyPrinted, .sortedKeys]; j.dateEncodingStrategy = .iso8601
            let t = type == "csv" ? s.report.csv() : type == "json" ? String(decoding: try j.encode(s.report), as: UTF8.self) : s.report.text(id: s.id)
            try Runs(db: lib.db, model: model).export(t, to: u)
        }
    }
    /// Matching data for a box: from the face inside it if there is one, otherwise only a small picture.
    private func measure(_ img: CGImage, _ box: CGRect) async -> (Data, Data, Double, Bool) {
        let m = model
        return await Task.detached {
            if let f = Detector.face(in: img, drawn: box), let e = try? Embedder(modelURL: m).embed([f]).first { return (e, f.thumb, Double(f.quality), f.cat) }
            return (Data(), Detector.crop(img, box) ?? Data(), 0, Detector.isCat(in: img, drawn: box))
        }.value
    }
    func addFace(_ photo: PhotoRow, _ img: CGImage, _ box: CGRect, _ name: String) async -> Bool {
        let d = await measure(img, box); return act { try lib.addFace(photo: photo.id, box: box, name: name, embedding: d.0, thumb: d.1, quality: d.2, cat: d.3) }
    }
    func resize(_ face: Int64, _ img: CGImage, _ box: CGRect) async { let d = await measure(img, box); act { try lib.resize(face: face, to: box, embedding: d.0, thumb: d.1, quality: d.2, cat: d.3) } }
}
