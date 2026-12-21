// «Rewind»: the main window's last minute as pictures, for the agents that are asked to explain a glitch the user saw
// (a debugging tool only under the hood, with no load on the interface or the work: gaps and unloaded areas
// can be analysed afterwards). Like a bug-report
// client, it keeps the last minute of frames.
//
// Off by default, and off costs nothing: no timer, no observer, no buffer; the one trace is a Bool read in the main
// window's display pass (AppWindow.displayIfNeeded). `ambo-cli rewind on` turns it on and it stays on across launches
// (the date it was turned on is kept in the data folder's `rewind-since`, not in the defaults, which every test copy
// shares: one copy's check must not leave another copy recording), until `rewind off`.
//
// While on: a frame is taken only when the main window drew something (its display pass ran: AppWindow, below), so an
// idle window costs nothing, and at most `perSecond` a second, one shot scheduled after a change rather than a timer. The
// frame is the window's views drawn into a bitmap at one pixel per point (a quarter of a Retina window's pixels) on
// the main thread, then compressed to JPEG on a utility queue; the ring keeps the last `keepSeconds` and at most
// `maxBytes` (the older frames go first). A frame holds the main thread for tens of milliseconds (measured),
// so none is drawn while the user scrolls, types or drags: the window is taken `quietAfterInput` after they stop.
//
// Saved sets are Diag's (Diag.swift): `<diag>/rewind/<day>T<time>-<why>/` with the frames as 0001.jpg … and index.json
// (each frame's time, its size, the operation the app last marked and how long it took to draw), removed with the log's
// seven-day rule. A set is written by `ambo-cli rewind save DIR` (the command copies it to DIR with its caller's rights),
// by `ambo-cli diag mark TEXT`, and by Diag itself when it logs a stall, so the minute before a freeze is there. Nothing
// leaves the Mac.
import AppKit
import ImageIO
import Synchronization
import UniformTypeIdentifiers

@MainActor final class Rewind {
    static let shared = Rewind()
    /// Holds the time rewind was turned on, as ISO 8601; no file: off.
    nonisolated static var file: URL { Store.root.appendingPathComponent("rewind-since") }
    nonisolated static var savedSince: Date? {
        (try? String(contentsOf: file, encoding: .utf8)).flatMap { try? Date($0.trimmingCharacters(in: .whitespacesAndNewlines), strategy: .iso8601) }
    }
    /// The ring's length.
    nonisolated static let keepSeconds = 60.0
    /// At most this many frames a second: a glitch of a quarter second is seen, an animation is not filmed.
    nonisolated static let perSecond = 4.0
    /// The ring's memory bound: 60 s × 4 frames of a 1600 × 1000-point window at about 60 KB each is ~14 MB.
    nonisolated static let maxBytes = 32 << 20
    /// Pixels per point of a frame: the window's text stays readable, at a quarter of a Retina window's pixels.
    nonisolated static let scale: CGFloat = 1
    /// JPEG quality: text edges stay clean at this size.
    nonisolated static let quality = 0.6
    /// While the user scrolls, types or drags, no frame is drawn (a frame holds the main thread for tens of milliseconds:
    /// a dropped frame would be felt, measured); the window is taken this long after the last input instead.
    nonisolated static let quietAfterInput = 0.3
    /// A stall dumps the ring at most this often: a burst of stalls is one minute of pictures, not ten copies of it.
    nonisolated static let dumpEvery = 30.0

    /// Read in every display pass of every window: the whole cost of rewind while it is off.
    private(set) static var armed = false
    private(set) var since: Date?
    private var scheduled = false
    private var last = Date.distantPast
    /// A frame still being compressed: the next waits for it, so at most one bitmap is in flight.
    private var encoding = false
    private var owed = false
    /// His last scroll, key or drag, seen by a local event monitor that exists only while rewind is on.
    private var lastInput = Date.distantPast
    private(set) var inputMonitor: Any?

    struct Shot: Sendable {
        let date: Date
        let jpeg: Data
        let crumb: String
        let drawMs: Double
    }

    private struct Ring {
        var shots: [Shot] = []
        var bytes = 0
        var lastDump = Date.distantPast
    }

    private nonisolated static let ring = Mutex(Ring())
    private nonisolated static let queue = DispatchQueue(label: "ambo.rewind", qos: .utility)

    /// At launch: on if it was left on.
    func restore() {
        if let d = Self.savedSince { start(since: d) }
    }

    func set(_ on: Bool) {
        if on {
            guard since == nil else { return }
            let now = Date()
            try? Data(now.formatted(.iso8601).utf8).write(to: Self.file, options: .atomic)
            start(since: now)
            // The window as it is now, so a set saved before anything changes is not empty.
            changed()
        } else {
            try? FileManager.default.removeItem(at: Self.file)
            since = nil
            Self.armed = false
            if let m = inputMonitor { NSEvent.removeMonitor(m) }
            inputMonitor = nil
            Diag.onStall.withLock { $0 = nil }
            Self.ring.withLock { $0 = Ring() }
        }
    }

    private func start(since d: Date) {
        since = d
        Self.armed = true
        let input: NSEvent.EventTypeMask = [.scrollWheel, .keyDown, .leftMouseDown, .leftMouseDragged, .rightMouseDown,
                                            .otherMouseDragged, .magnify, .swipe, .smartMagnify]
        inputMonitor = NSEvent.addLocalMonitorForEvents(matching: input) { e in
            MainActor.assumeIsolated { Rewind.shared.lastInput = Date() }
            return e
        }
        // From the watchdog's thread, right after it logs a stall (Diag.swift).
        Diag.onStall.withLock { $0 = { ms in Rewind.dump(why: "stall", note: "\(ms) ms") } }
    }

    /// The main window drew: a frame is due, at once or when the pace allows.
    /// Drawing a frame (cacheDisplay) marks views for display, so the window's next display pass is the frame's own
    /// echo, not a change: skipped, or the idle window fed itself 3 frames a second (22 % CPU at idle).
    private var echo = false

    func changed() {
        if echo { echo = false; return }
        guard since != nil, !scheduled else { return }
        scheduled = true
        let wait = max(0, last.addingTimeInterval(1 / Self.perSecond).timeIntervalSinceNow,
                       lastInput.addingTimeInterval(Self.quietAfterInput).timeIntervalSinceNow)
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [self] in
            MainActor.assumeIsolated {
                scheduled = false
                capture()
            }
        }
    }

    private func capture() {
        guard since != nil else { return }
        // Busy compressing the last one: taken when that is done. The user is at the controls again: taken once they stop.
        if encoding { owed = true; return }
        if Date().timeIntervalSince(lastInput) < Self.quietAfterInput { changed(); return }
        guard let w = (NSApp.delegate as? AppDelegate)?.main?.window, w.isVisible,
              let v = w.contentView else { return }
        let t0 = DispatchTime.now().uptimeNanoseconds
        guard let image = Self.draw(v) else { return }
        let drawMs = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
        echo = w.viewsNeedDisplay
        last = Date()
        encoding = true
        let date = last, crumb = Diag.crumb
        let box = ImageBox(image: image)
        Self.queue.async {
            let jpeg = Self.jpeg(box.image)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    Rewind.shared.encoding = false
                    if Rewind.shared.owed { Rewind.shared.owed = false; Rewind.shared.changed() }
                    guard Rewind.shared.since != nil, let jpeg else { return }
                    Self.keep(Shot(date: date, jpeg: jpeg, crumb: crumb, drawMs: drawMs))
                }
            }
        }
    }

    private struct ImageBox: @unchecked Sendable { let image: CGImage }

    /// The view drawn at `scale` pixels per point by its own draw methods (cacheDisplay, as `ambo-cli shot`), opaque on
    /// the window's background as on screen. The layer tree's render(in:) was measured beside it (1400 × 880
    /// points under load: 32 ms against 36) and left out: it draws only layers with contents of their own, so the
    /// sidebar, the buttons and the composer came out blank.
    static func draw(_ v: NSView) -> CGImage? {
        let size = v.bounds.size
        let pw = Int((size.width * scale).rounded()), ph = Int((size.height * scale).rounded())
        guard pw > 0, ph > 0,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pw, pixelsHigh: ph, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        (v.window?.backgroundColor ?? .windowBackgroundColor).setFill()
        NSRect(origin: .zero, size: size).fill()
        NSGraphicsContext.restoreGraphicsState()
        v.cacheDisplay(in: v.bounds, to: rep)
        return rep.cgImage
    }

    nonisolated static func jpeg(_ image: CGImage) -> Data? {
        let out = NSMutableData()
        guard let d = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(d, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(d) ? out as Data : nil
    }

    /// Into the ring; what is older than the ring's length or beyond its bytes goes, oldest first.
    nonisolated static func keep(_ s: Shot) {
        ring.withLock { r in
            r.shots.append(s)
            r.bytes += s.jpeg.count
            let cutoff = s.date.addingTimeInterval(-keepSeconds)
            while let first = r.shots.first, first.date < cutoff || r.bytes > maxBytes {
                r.bytes -= first.jpeg.count
                r.shots.removeFirst()
            }
        }
    }

    /// What the ring holds now (`status`, checks).
    nonisolated static var held: (count: Int, bytes: Int, oldest: Date?, newest: Date?, drawMs: [Double]) {
        ring.withLock { r in (r.shots.count, r.bytes, r.shots.first?.date, r.shots.last?.date, r.shots.map(\.drawMs)) }
    }

    /// The times of the frames held (checks).
    nonisolated static var debugDates: [Date] { ring.withLock { $0.shots.map(\.date) } }

    var status: String {
        guard let since else { return "off" }
        let h = Self.held
        let mb = String(format: "%.1f", Double(h.bytes) / 1_048_576)
        let span = h.oldest.flatMap { o in h.newest.map { Int($0.timeIntervalSince(o).rounded()) } } ?? 0
        let ms = h.drawMs.isEmpty ? "" : String(format: ", %.1f ms a frame to draw", h.drawMs.reduce(0, +) / Double(h.drawMs.count))
        return "on since \(since.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false).timeSeparator(.colon).dateSeparator(.dash))): \(h.count) frames over \(span) s, \(mb) MB held (at most \(Self.maxBytes >> 20) MB, \(Int(Self.keepSeconds)) s)\(ms)"
    }

    // MARK: saved sets

    /// Writes the ring as a set under Diag's folder: the folder, or nil when the ring is empty or rewind is off. From
    /// any thread; the files are written on the caller's thread (the watchdog's dump goes through `queue`).
    @discardableResult
    nonisolated static func save(why: String, note: String = "", force: Bool = true) -> URL? {
        let now = Date()
        let shots: [Shot]? = ring.withLock { r in
            guard !r.shots.isEmpty, force || now.timeIntervalSince(r.lastDump) >= dumpEvery else { return nil }
            // Only a stall's own dumps pace each other: an agent's save or mark is always written.
            if !force { r.lastDump = now }
            return r.shots
        }
        guard let shots, let dir = Diag.dir else { return nil }
        var stamp = now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true).timeSeparator(.omitted).dateSeparator(.dash))
        stamp = stamp.replacingOccurrences(of: ".", with: "")
        let set = dir.appendingPathComponent("rewind", isDirectory: true).appendingPathComponent("\(stamp)-\(why)", isDirectory: true)
        do { try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true) } catch { return nil }
        var index: [[String: Any]] = []
        let iso = Date.ISO8601FormatStyle(timeZoneSeparator: .colon, includingFractionalSeconds: true, timeZone: .current)
        for (i, s) in shots.enumerated() {
            let name = String(format: "%04d.jpg", i + 1)
            try? s.jpeg.write(to: set.appendingPathComponent(name))
            index.append(["file": name, "ts": s.date.formatted(iso), "beforeMs": Int((now.timeIntervalSince(s.date) * 1000).rounded()),
                          "bytes": s.jpeg.count, "crumb": s.crumb, "drawMs": (s.drawMs * 10).rounded() / 10])
        }
        let head: [String: Any] = ["why": why, "note": note, "ts": now.formatted(iso), "frames": index]
        if let d = try? JSONSerialization.data(withJSONObject: head, options: [.prettyPrinted, .sortedKeys]) {
            try? d.write(to: set.appendingPathComponent("index.json"))
        }
        Diag.log("rewind.saved", ["why": why, "frames": shots.count, "dir": set.lastPathComponent])
        return set
    }

    /// A stall's or a mark's set, written off the caller's thread; at most one every `dumpEvery` seconds.
    nonisolated static func dump(why: String, note: String) {
        queue.async { save(why: why, note: note, force: false) }
    }
}
