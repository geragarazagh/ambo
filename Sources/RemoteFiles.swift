// The files a chat shows, for the phone (pictures, video and any file the model shows appear on the
// Mac and not on the phone; everything on the Mac is on the iPhone). A message names its files on the wire
// (RemoteFile: the user's attachments, the files of the answer's Markdown) with their size and version; the phone asks for
// one (`fetch`) and the Mac sends it in binary chunks, read one at a time off the main thread.
//
// Only what the chat itself shows is served: the phone is a remote client, and a path it names that the chat does
// not show is refused, whatever it is. What an answer shows is what the Mac draws (ShownFile): a file the Mac only names
// in a chip (a private key, an archive, a folder) stays on the Mac. A picture's preview is fetched by itself, anything
// else only on a tap. The work's tool steps name paths too, but only as text: they are not served.
import AppKit
import ImageIO
import Network
import QuickLookThumbnailing
import UniformTypeIdentifiers

enum RemoteFiles {
    enum Text {
        static let notInChat = "That file is not in this chat."
        static let gone = "The file is not on the Mac any more."
        static let unreadable = "The file can’t be read on the Mac."
        static let tooBig = "The file is larger than 200 MB."
    }

    /// The largest file sent; a test copy may lower it (AMBO_REMOTE_MAX_FILE, bytes) so the harness can try the refusal.
    static let maxFile: Int = {
        if TestBuild.on, let s = ProcessInfo.processInfo.environment["AMBO_REMOTE_MAX_FILE"], let n = Int(s) { return n }
        return RemoteWire.maxFile
    }()

    /// The absolute paths a message shows, in order: its attachments, then the files its Markdown shows (each once), with
    /// the link as written.
    @MainActor static func references(_ m: Message) -> [(path: String, src: String?)] {
        var out: [(String, String?)] = m.attachments.map { ($0, nil) }
        if m.role == .assistant, m.kind == nil, m.text.contains("![") {
            for (path, src) in found(m).pictures where isShown(path) && !out.contains(where: { $0.0 == path }) {
                out.append((path, src))
            }
        }
        return out
    }

    /// Whether the Mac shows the file's content in an answer. A picture that is gone stays on the list: the phone says so.
    @MainActor static func isShown(_ path: String) -> Bool {
        if isPicture(path) { return true }
        guard let f = ShownFile.of(path, FileStamp.of(path)) else { return false }
        return f.kind != .other
    }

    /// The local files of a Markdown text's image syntax, as the Mac's renderer finds them (Foundation's parser, a run's imageURL; an
    /// absolute path or «~/…», percent escapes undone: MarkdownRenderer.localPath).
    static func pictures(in text: String) -> [(path: String, src: String)] {
        guard let parsed = try? AttributedString(markdown: text, options: .init(failurePolicy: .returnPartiallyParsedIfPossible))
        else { return [] }
        var out: [(String, String)] = []
        for run in parsed.runs {
            guard let url = run.imageURL, let path = localPath(url), !out.contains(where: { $0.0 == path }) else { continue }
            out.append((path, url.isFileURL ? url.absoluteString : url.relativeString))
        }
        return out
    }

    static func localPath(_ url: URL) -> String? {
        if url.isFileURL { return url.path }
        guard url.scheme == nil else { return nil }
        let raw = url.relativeString.removingPercentEncoding ?? url.relativeString
        if raw.hasPrefix("/") { return raw }
        if raw.hasPrefix("~/") { return (raw as NSString).expandingTildeInPath }
        return nil
    }

    /// What the wire says of a message's files now: size and version read from disk, a picture's proportions from its
    /// header (kept per version, so a long chat's frame does not read every header each time).
    @MainActor static func media(_ m: Message) -> [RemoteFile]? {
        let refs = references(m)
        guard !refs.isEmpty else { return nil }
        return refs.map { r in
            let stamp = FileStamp.of(r.path)
            var f = RemoteFile(path: r.path, name: (r.path as NSString).lastPathComponent, size: stamp.map { Int($0.size) },
                               stamp: stamp?.description, src: r.src)
            if let stamp, isPicture(r.path), let s = pointSize(r.path, stamp) {
                f.width = s.width.rounded()
                f.height = s.height.rounded()
            } else if r.src != nil, let shown = ShownFile.of(r.path, stamp) {
                if shown.kind == .audio { f.kind = "audio" }
                if shown.kind == .video {
                    f.kind = "video"
                    f.width = shown.size.width.rounded()
                    f.height = shown.size.height.rounded()
                }
            }
            return f
        }
    }

    @MainActor private static var sizes: [String: CGSize] = [:]

    @MainActor private static func pointSize(_ path: String, _ stamp: FileStamp) -> CGSize? {
        let key = "\(stamp)|\(path)"
        if let s = sizes[key] { return s }
        #if STUB_TRANSCRIPT
        guard let s = pixelSize(path) else { return nil }
        #else
        guard let s = ImageInfo.pointSize(ofImageAt: path) else { return nil }   // the transcript's own measure
        #endif
        if sizes.count > 2000 { sizes = [:] }
        sizes[key] = s
        return s
    }

    #if STUB_TRANSCRIPT
    /// The stand-in transcript's build has no ImageInfo: the pixel size, turned as the picture is shown.
    private static func pixelSize(_ path: String) -> CGSize? {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? CGFloat, let h = p[kCGImagePropertyPixelHeight] as? CGFloat else { return nil }
        return (p[kCGImagePropertyOrientation] as? Int ?? 1) >= 5 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }
    #endif

    static func isPicture(_ path: String) -> Bool {
        guard let t = UTType(filenameExtension: (path as NSString).pathExtension) else { return false }
        return t.conforms(to: .image)
    }

    /// What a message's Markdown names, parsed once for each state of its text: every picture the phone asked for, and every frame of a
    /// chat, parsed the whole chat again on the main thread.
    @MainActor private static var parsed: [UUID: (length: Int, pictures: [(path: String, src: String)], links: [String])] = [:]
    @MainActor private static func found(_ m: Message) -> (pictures: [(path: String, src: String)], links: [String]) {
        let n = m.text.utf8.count
        if let p = parsed[m.id], p.length == n { return (p.pictures, p.links) }
        if parsed.count > 5000 { parsed = [:] }
        let made = (n, pictures(in: m.text), links(in: m.text))
        parsed[m.id] = made
        return (made.1, made.2)
    }

    /// Every path the chat references: what `fetch` may serve for it.
    @MainActor static func allowed(_ c: Chat) -> Set<String> {
        var out = Set<String>()
        for m in c.messages where m.kind == nil {
            for r in references(m) { out.insert(r.path) }
            if m.role == .assistant, m.text.contains("](") { for p in found(m).links where isShown(p) { out.insert(p) } }
        }
        return out
    }

    /// The local files a Markdown text links to (`[name](/path)`, «~/…», file://, with or without a line): opened on the phone by a tap, under
    /// the same rule as the files shown (a key or an archive is not served).
    static func links(in text: String) -> [String] {
        guard let parsed = try? AttributedString(markdown: text, options: .init(failurePolicy: .returnPartiallyParsedIfPossible)) else { return [] }
        return parsed.runs.compactMap { $0.link.flatMap(localPath).map(TranscriptPaths.file) }
    }

    // MARK: sending

    /// What goes out for one request: a preview made in memory, or the file read in chunks.
    enum Body: @unchecked Sendable {
        case data(Data, name: String)
        case file(FileHandle, size: Int, name: String)
        case failed(String)
    }

    /// Off the main thread. A preview: the picture's longest side at most `px` (the original when it is already that
    /// small and light), JPEG, PNG for one with transparency.
    nonisolated static func body(path: String, px: Int?) -> Body {
        let name = (path as NSString).lastPathComponent
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue else { return .failed(Text.gone) }
        // A regular file only (a link to one is followed): opening a named pipe or a device for reading waits for a
        // writer that may never come, and held the shared transfer queue with it.
        var st = stat()
        guard stat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return .failed(Text.unreadable) }
        let size = Int(st.st_size)   // of the file itself: FileManager gives a link's own length, and the phone got that many bytes
        if let px, px > 0, isPicture(path) {
            if let d = preview(path: path, px: px, size: size) { return .data(d.0, name: d.1) }
        } else if let px, px > 0 {
            // A film's frame. No frame: an error, never the whole film in place of its preview.
            guard let d = frame(path: path, px: px) else { return .failed(Text.unreadable) }
            return .data(d, name: ((name as NSString).deletingPathExtension) + ".jpg")
        }
        guard size <= maxFile else { return .failed(Text.tooBig) }
        guard let h = FileHandle(forReadingAtPath: path) else { return .failed(Text.unreadable) }
        return .file(h, size: size, name: name)
    }

    nonisolated private static func preview(path: String, px: Int, size: Int) -> (Data, String)? {
        let url = URL(fileURLWithPath: path)
        // Drawn here: iOS shows no SVG file.
        if UTType(filenameExtension: url.pathExtension)?.conforms(to: .svg) == true {
            guard let image = NSImage(contentsOf: url), image.size.width > 0, image.size.height > 0 else { return nil }
            let f = CGFloat(px) / max(image.size.width, image.size.height)
            let w = Int((image.size.width * f).rounded(.up)), h = Int((image.size.height * f).rounded(.up))
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                             isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            image.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
            NSGraphicsContext.restoreGraphicsState()
            return rep.representation(using: .png, properties: [:]).map { ($0, (url.lastPathComponent as NSString).deletingPathExtension + ".png") }
        }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return nil }
        let w = props[kCGImagePropertyPixelWidth] as? Int ?? 0, h = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        let type = CGImageSourceGetType(src) as String? ?? ""
        let plain = [UTType.jpeg.identifier, UTType.png.identifier].contains(type)
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        if max(w, h) <= px, size <= 2 * 1024 * 1024, plain, orientation == 1, let d = try? Data(contentsOf: url) {
            return (d, url.lastPathComponent)
        }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceThumbnailMaxPixelSize: px]
        guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let alpha = ![.none, .noneSkipFirst, .noneSkipLast].contains(img.alphaInfo)
        let out = NSMutableData()
        let kind = alpha ? UTType.png : UTType.jpeg
        guard let dest = CGImageDestinationCreateWithData(out, kind.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, img, alpha ? nil : [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        let stem = (url.lastPathComponent as NSString).deletingPathExtension
        return (out as Data, stem + (alpha ? ".png" : ".jpg"))
    }

    private final class Made: @unchecked Sendable { var image: CGImage? }   // safe: read after the semaphore

    /// The frame Finder shows for the film, as JPEG. Waited for on the transfer queue.
    nonisolated private static func frame(path: String, px: Int) -> Data? {
        let made = Made(), done = DispatchSemaphore(value: 0)
        let r = QLThumbnailGenerator.Request(fileAt: URL(fileURLWithPath: path), size: CGSize(width: px, height: px), scale: 1, representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: r) { rep, _ in made.image = rep?.cgImage; done.signal() }
        guard done.wait(timeout: .now() + 10) == .success, let image = made.image else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }

    /// The body's bytes as binary frames, one chunk read after the previous one left; `done` on the main thread with
    /// false when the connection failed under it or the file came out shorter than it was.
    nonisolated static func stream(_ body: Body, on c: NWConnection, queue: DispatchQueue,
                                   done: @escaping @Sendable (Bool) -> Void) {
        Pump(body: body, connection: c, queue: queue, done: done).start()
    }

    /// One transfer's state, touched only on `queue`.
    private final class Pump: @unchecked Sendable {
        let body: Body
        let connection: NWConnection
        let queue: DispatchQueue
        let done: @Sendable (Bool) -> Void
        var at = 0
        let total: Int
        let ctx = NWConnection.ContentContext(identifier: "file", metadata: [NWProtocolWebSocket.Metadata(opcode: .binary)])

        init(body: Body, connection: NWConnection, queue: DispatchQueue, done: @escaping @Sendable (Bool) -> Void) {
            self.body = body
            self.connection = connection
            self.queue = queue
            self.done = done
            switch body {
            case .data(let d, _): total = d.count
            case .file(_, let size, _): total = size
            case .failed: total = -1
            }
        }

        func start() { queue.async { self.next() } }

        private func finish(_ ok: Bool) {
            if case .file(let h, _, _) = body { try? h.close() }
            let done = self.done
            DispatchQueue.main.async { done(ok) }
        }

        private func next() {
            guard total >= 0 else { finish(false); return }
            guard at < total else { finish(true); return }
            let piece: Data
            switch body {
            case .data(let d, _): piece = d.subdata(in: at..<min(total, at + RemoteWire.fileChunk))
            case .file(let h, _, _): piece = (try? h.read(upToCount: min(total - at, RemoteWire.fileChunk))) ?? Data()
            case .failed: piece = Data()
            }
            guard !piece.isEmpty else { finish(false); return }
            at += piece.count
            connection.send(content: piece, contentContext: ctx, isComplete: true, completion: .contentProcessed { e in
                if e != nil { self.finish(false) } else { self.queue.async { self.next() } }
            })
        }
    }
}
