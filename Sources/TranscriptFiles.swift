// A file in an answer, shown where it stands: «![title](/path)» around a local file of any kind, as a picture is. Each
// kind by the system's own means, and only what is on screen is alive, because a chat holds hundreds of answers:
//   film       its frame; a click on Play puts AVKit's player there, and the player goes soon after the row does
//   PDF        a page at the column's width, drawn by PDFKit off the main thread, turned in place
//   web page   a WKWebView with no way to the network (WebPageGuard), at a set height; the last few stay alive
//   text       the text itself on the code background, scrolled inside when it is long
//   document   Quick Look's own picture of the first page (docx, xlsx, pptx, fonts, 3D): its top, at the column's width.
//              A live QLPreviewView for each would be a process for each; the whole document is one click away
// A sound is in TranscriptAudio.swift; what has no picture (an archive, a folder) and what is gone is a chip.
// What scrolls inside (a page, a text) takes the wheel only after a click in it, so the chat does not stop under the
// pointer on the way past.
import AppKit
import AVKit
import PDFKit
import QuickLookThumbnailing
import WebKit

private enum Text {
    static let play = "Play"
    static let gone = "not found"
    static let previous = "Previous Page"
    static let next = "Next Page"
    static func page(_ n: Int, _ of: Int) -> String { "\(n) of \(of)" }
}

final class FileAttachment: TranscriptAttachment {
    let path: String
    let title: String
    private(set) var shown: ShownFile
    @MainActor private(set) var stamp: FileStamp?
    @MainActor let gallery: [String]
    @MainActor let index: Int
    @MainActor let context: TranscriptContext
    let font: NSFont
    let scale: CGFloat
    /// A text file's text; empty for the rest.
    private(set) var text = ""
    /// Quick Look has no picture of the document: the row is a line with its icon and name.
    private(set) var bare = false
    private var textHeight: (width: CGFloat, height: CGFloat)?

    @MainActor init(path: String, title: String, shown: ShownFile, stamp: FileStamp?, gallery: [String], index: Int,
                    style: MarkdownStyle, context: TranscriptContext) {
        self.path = path
        self.title = title.isEmpty ? (path as NSString).lastPathComponent : title
        self.shown = shown
        self.stamp = stamp
        self.gallery = gallery
        self.index = index
        self.context = context
        font = style.font(size: style.codeSize, mono: true)
        scale = style.size / 15
        super.init(data: nil, ofType: nil)
        if shown.kind == .text { text = ShownFile.text(path) }
        diagFollow(kind: "\(shown.kind)", context: context, files: 1)
    }

    required init?(coder: NSCoder) { fatalError("FileAttachment is never archived") }

    var pad: CGFloat { round(12 * scale) }

    override func size(forWidth width: CGFloat) -> CGSize {
        switch shown.kind {
        case .video:
            // Never so small that the player's controls do not fit.
            let natural = max(shown.size.width, 320 * scale)
            var w = min(natural, width), h = w * shown.size.height / shown.size.width
            let most = 570 * scale
            if h > most { h = most; w = max(h * shown.size.width / shown.size.height, min(width, 240 * scale)) }
            // A strip much wider than high had no height for the player, or none at all, which ended the app.
            return CGSize(width: floor(w), height: floor(max(h, 72 * scale)))
        case .pdf:
            return CGSize(width: width, height: floor(width * min(shown.size.height / shown.size.width, 1.5)))
        case .text:
            if let t = textHeight, t.width == width { return CGSize(width: width, height: t.height) }
            // As tall as the text up to a limit; only as many lines as can matter are measured.
            let lines = text.split(separator: "\n", maxSplits: 40, omittingEmptySubsequences: false).prefix(40).joined(separator: "\n")
            let room = CGSize(width: ShownFile.isTable(path) ? .greatestFiniteMagnitude : width - 2 * pad, height: .greatestFiniteMagnitude)
            let h = ((lines.isEmpty ? " " : lines) as NSString).boundingRect(with: room, options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                                             attributes: [.font: font]).height
            let height = min(ceil(h) + 2 * pad, 340 * scale)
            textHeight = (width, height)
            return CGSize(width: width, height: height)
        case .html: return CGSize(width: width, height: floor(min(width * 0.7, 520 * scale)))
        default:
            if bare { return CGSize(width: min(width, 440 * scale), height: ceil(44 * scale)) }
            return CGSize(width: width, height: floor(width * 9 / 16))
        }
    }

    @MainActor override func makeView() -> NSView {
        switch shown.kind {
        case .video: FilmView(self)
        case .pdf: PDFPageView(self)
        case .text: TextFileView(self)
        case .html: WebPageView(self)
        default: DocumentView(self)
        }
    }

    /// The version on disk now; true when it is another one, or when a film's size, guessed while it was slow to say it,
    /// is known since (ShownFile.of). The frame follows it. Gone: what was shown stays, faded.
    @MainActor func refresh() -> Bool {
        let now = FileStamp.of(path)
        guard now != stamp else {
            guard now != nil, shown.kind == .video, let s = ShownFile.of(path, now), s.kind == .video, s.size != shown.size else { return false }
            let width = loadedView?.bounds.width ?? 0, before = size(forWidth: width)
            shown = s
            if width > 0, size(forWidth: width) != before { context.view?.relayout(self) }
            return true
        }
        stamp = now
        guard now != nil else { return true }
        let width = loadedView?.bounds.width ?? 0, before = size(forWidth: width)
        if let s = ShownFile.of(path, now), s.kind == shown.kind { shown = s }
        bare = false
        if shown.kind == .text { text = ShownFile.text(path); textHeight = nil }
        if width > 0, size(forWidth: width) != before { context.view?.relayout(self) }
        return true
    }

    @MainActor func noPicture() {
        guard !bare else { return }
        bare = true
        context.view?.relayout(self)
    }

    @MainActor func preview() { if stamp != nil { context.preview(gallery, index: index) } }
    @MainActor var menu: NSMenu { FileMenu.make(path: path, preview: { [weak self] in self?.preview() }, save: true) }
}

// MARK: - Pictures of files

/// Pages and frames made off the main thread, the last few dozen kept.
@MainActor
enum FilePictures {
    private static let cache: NSCache<NSString, ImageLoader.CGImageBox> = {
        let c = NSCache<NSString, ImageLoader.CGImageBox>()
        c.totalCostLimit = 120 * 1024 * 1024
        return c
    }()
    private(set) static var inFlight = 0

    /// `page`: a PDF's page; nil asks Quick Look. Nil when there is no picture.
    static func image(_ path: String, _ stamp: FileStamp, page: Int?, size: CGSize, scale: CGFloat) async -> CGImage? {
        let key = "\(stamp)|\(page ?? -1)|\(Int(size.width * scale))x\(Int(size.height * scale))|\(path)" as NSString
        if let hit = cache.object(forKey: key) { return hit.image }
        inFlight += 1
        defer { inFlight -= 1 }
        let url = URL(fileURLWithPath: path)
        let box: ImageLoader.CGImageBox?
        if let page {
            box = await Task.detached(priority: .userInitiated) { draw(url, page: page, size: size, scale: scale).map { .init($0) } }.value
        } else {
            let r = QLThumbnailGenerator.Request(fileAt: url, size: size, scale: scale, representationTypes: .thumbnail)
            box = await withCheckedContinuation { c in
                QLThumbnailGenerator.shared.generateBestRepresentation(for: r) { rep, _ in c.resume(returning: rep.map { .init($0.cgImage) }) }
            }
        }
        // Changed while it was made: of neither version, and the watch asks again.
        guard let box, FileStamp.of(path) == stamp else { return box?.image }
        cache.setObject(box, forKey: key, cost: box.cost)
        return box.image
    }

    /// A document of its own for each drawing: PDFKit's are not shared between threads.
    nonisolated private static func draw(_ url: URL, page: Int, size: CGSize, scale: CGFloat) -> CGImage? {
        guard let d = PDFDocument(url: url), let p = d.page(at: page) else { return nil }
        let w = Int(size.width * scale), h = Int(size.height * scale)
        guard w > 0, h > 0, let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) else { return nil }
        c.setFillColor(CGColor(gray: 1, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let s = ShownFile.pageSize(p)
        let f = min(CGFloat(w) / s.width, CGFloat(h) / s.height)
        c.translateBy(x: (CGFloat(w) - s.width * f) / 2, y: (CGFloat(h) - s.height * f) / 2)
        c.scaleBy(x: f, y: f)
        withExtendedLifetime(d) { p.draw(with: .cropBox, to: c) }   // a page does not hold its document
        return c.makeImage()
    }
}

// MARK: - The tile

/// What every kind shares: the frame, the picture in it, the file's menu, the drag out, a click into Quick Look, the
/// watch on the file.
@MainActor
class FileTileView: NSView, NSDraggingSource {
    weak var attachment: FileAttachment?
    var image: CGImage? { didSet { needsDisplay = true } }
    private var loading: Task<Void, Never>?
    private var asked = ""
    private var letGo: Task<Void, Never>?
    private var downAt: NSPoint?

    init(_ a: FileAttachment) {
        attachment = a
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(a.title)
    }

    required init?(coder: NSCoder) { fatalError("FileTileView is never archived") }

    override var isFlipped: Bool { true }
    var gone: Bool { attachment?.stamp == nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        attachment?.diag(window == nil ? "row.detach" : "row.attach")
        guard window != nil, let a = attachment else {
            FileWatch.shared.unwatch(self)
            left()
            // The picture is let go after a while out of sight; the last few dozen are kept by FilePictures.
            letGo?.cancel()
            letGo = Task { [weak self] in
                try? await Task.sleep(for: .seconds(20))
                guard let self, !Task.isCancelled, self.window == nil else { return }
                self.image = nil
                self.asked = ""
            }
            return
        }
        letGo?.cancel()
        FileWatch.shared.watch([a.path], by: self) { [weak self] _ in self?.check() }
        check()
        came()
    }

    private func check() {
        guard let a = attachment, a.refresh() else { return }
        alphaValue = gone ? 0.4 : 1
        setAccessibilityLabel(gone ? a.title + ", " + Text.gone : a.title)
        if !gone { asked = ""; fileChanged() }
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = min(12 * (attachment?.scale ?? 1), bounds.height / 2)
        askPicture()
    }

    /// Moved to a sharper display: asked again at its scale.
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        askPicture()
    }

    /// For the kinds: on screen, off it, another version on disk.
    func came() {}
    func left() {}
    func fileChanged() {}
    /// What picture to ask for: a PDF's page (nil: Quick Look's) and its size. Nil: none.
    func wanted() -> (page: Int?, size: CGSize)? { nil }
    func pictureCame(_ image: CGImage?) { if let image { self.image = image } }

    func askPicture() {
        guard let window, let a = attachment, let stamp = a.stamp, bounds.width > 1, let w = wanted() else { return }
        // In steps, so that a window being resized does not ask at every point of width.
        let width = (w.size.width / 64).rounded(.up) * 64, scale = window.backingScaleFactor
        let size = CGSize(width: width, height: (w.size.height * width / w.size.width).rounded())
        let key = "\(stamp)|\(w.page ?? -1)|\(size)|\(scale)"
        guard key != asked else { return }
        asked = key
        loading?.cancel()
        loading = Task { [weak self] in
            let image = await FilePictures.image(a.path, stamp, page: w.page, size: size, scale: scale)
            guard let self, !Task.isCancelled, self.asked == key else { return }
            self.pictureCame(image)
        }
    }

    /// The whole picture, as wide as the tile; a page taller than it shows its top.
    override func draw(_ dirtyRect: NSRect) {
        guard let c = NSGraphicsContext.current?.cgContext else { return }
        c.setFillColor(NSColor.quaternarySystemFill.cgColor)
        c.fill(bounds)
        guard let image else { return }
        let iw = CGFloat(image.width), ih = CGFloat(image.height)
        var f = bounds.width / iw
        let tall = ih * f > bounds.height + 1
        if tall && iw > ih { f = bounds.height / ih }   // a slide or a sign a little taller than the tile: whole
        let r = CGRect(x: (bounds.width - iw * f) / 2, y: tall && iw <= ih ? 0 : (bounds.height - ih * f) / 2, width: iw * f, height: ih * f)
        c.saveGState()
        c.translateBy(x: 0, y: r.maxY)
        c.scaleBy(x: 1, y: -1)
        c.interpolationQuality = .high
        c.draw(image, in: CGRect(x: r.minX, y: 0, width: r.width, height: r.height))
        c.restoreGState()
    }

    /// A hairline, so that a white page has an edge on a white chat.
    func drawEdge() {
        NSColor.separatorColor.setStroke()
        let radius = (layer?.cornerRadius ?? 0) - 0.5
        let p = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: max(0, radius), yRadius: max(0, radius))
        p.lineWidth = 1
        p.stroke()
    }

    /// Whether the wheel scrolls what is inside now: only a page or a text the person clicked into.
    var takesWheel: Bool { false }

    /// Otherwise the wheel lands on the tile, which passes it to the chat: what is inside never sees it (AVKit's player
    /// would wind the film under the pointer, a page would scroll in place of the chat).
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return NSApp.currentEvent?.type == .scrollWheel && !takesWheel ? self : hit
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { QuickLook.shared.isOpen }
    override func mouseDown(with event: NSEvent) { downAt = event.locationInWindow }

    override func mouseUp(with event: NSEvent) {
        guard downAt != nil, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        downAt = nil
        clicked()
    }

    func clicked() { attachment?.preview() }

    override func mouseDragged(with event: NSEvent) {
        guard let start = downAt, let a = attachment, !gone,
              hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) > 3 else { return }
        downAt = nil
        let p = convert(event.locationInWindow, from: nil)
        let picture = image.map { NSImage(cgImage: $0, size: NSSize(width: 160, height: 160 * $0.height / max($0.width, 1))) }
            ?? NSWorkspace.shared.icon(forFile: a.path)
        let s = picture.size
        FileDrag.begin(a.path, from: self, event: event, frame: NSRect(x: p.x - s.width / 2, y: p.y - s.height / 2, width: s.width, height: s.height), image: picture)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        FileDrag.operation(context)
    }

    override func menu(for event: NSEvent) -> NSMenu? { attachment?.menu }
    override func accessibilityPerformPress() -> Bool { clicked(); return true }
}

// MARK: - A document

@MainActor
final class DocumentView: FileTileView {
    override init(_ a: FileAttachment) {
        super.init(a)
        setAccessibilityRole(.button)   // nothing in it but the file itself
    }
    required init?(coder: NSCoder) { fatalError("DocumentView is never archived") }

    override func wanted() -> (page: Int?, size: CGSize)? {
        guard attachment?.bare == false else { return nil }
        return (nil, CGSize(width: bounds.width, height: bounds.width * 1.5))
    }

    override func pictureCame(_ image: CGImage?) {
        super.pictureCame(image)
        if image == nil, self.image == nil { attachment?.noPicture(); needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let a = attachment, a.bare else { super.draw(dirtyRect); drawEdge(); return }
        NSColor.quaternarySystemFill.setFill()
        bounds.fill()
        let side = round(32 * a.scale), x = round(6 * a.scale), font = NSFont.systemFont(ofSize: round(13 * a.scale))
        FileTile.draw(path: a.path, thumbnail: nil, in: CGRect(x: x, y: (bounds.height - side) / 2, width: side, height: side))
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingMiddle
        let h = ceil(font.ascender - font.descender + font.leading), tx = x + side + round(8 * a.scale)
        ((a.path as NSString).lastPathComponent as NSString).draw(
            with: CGRect(x: tx, y: (bounds.height - h) / 2, width: bounds.width - tx - x * 2, height: h),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: [.font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: para])
    }
}

// MARK: - A PDF

@MainActor
final class PDFPageView: FileTileView {
    private(set) var page = 0
    private(set) var pages = 1
    private let bar = NSVisualEffectView()
    private let back = NSButton(), forth = NSButton(), label = NSTextField(labelWithString: "")

    override init(_ a: FileAttachment) {
        super.init(a)
        bar.material = .popover
        bar.blendingMode = .withinWindow
        bar.wantsLayer = true
        bar.layer?.cornerCurve = .continuous
        for (b, name, word, action) in [(back, "chevron.left", Text.previous, #selector(goBack)), (forth, "chevron.right", Text.next, #selector(goForth))] {
            b.isBordered = false
            b.imagePosition = .imageOnly
            b.image = NSImage(systemSymbolName: name, accessibilityDescription: word)
            b.symbolConfiguration = .init(pointSize: 12 * a.scale, weight: .medium)
            b.target = self
            b.action = action
            b.setAccessibilityLabel(word)
            bar.addSubview(b)
        }
        label.font = .monospacedDigitSystemFont(ofSize: 12 * a.scale, weight: .regular)
        label.alignment = .center
        bar.addSubview(label)
        addSubview(bar)
        count()
    }

    required init?(coder: NSCoder) { fatalError("PDFPageView is never archived") }

    private func count() {
        pages = attachment.flatMap { PDFDocument(url: URL(fileURLWithPath: $0.path))?.pageCount } ?? 1
        page = min(page, max(0, pages - 1))
        show()
    }

    private func show() {
        bar.isHidden = pages < 2
        label.stringValue = Text.page(page + 1, pages)
        back.isEnabled = page > 0
        forth.isEnabled = page < pages - 1
        needsLayout = true
    }

    override func fileChanged() { count() }
    override func wanted() -> (page: Int?, size: CGSize)? { (page, bounds.size) }
    override func draw(_ dirtyRect: NSRect) { super.draw(dirtyRect); drawEdge() }

    override func layout() {
        super.layout()
        let s = attachment?.scale ?? 1, h = round(28 * s), side = round(30 * s)
        let text = ceil((Text.page(pages, pages) as NSString).size(withAttributes: [.font: label.font!]).width) + 8 * s
        let w = text + side * 2
        bar.frame = NSRect(x: ((bounds.width - w) / 2).rounded(), y: bounds.height - h - round(12 * s), width: w, height: h)
        bar.layer?.cornerRadius = h / 2
        back.frame = NSRect(x: 0, y: 0, width: side, height: h)
        forth.frame = NSRect(x: w - side, y: 0, width: side, height: h)
        let lh = label.intrinsicContentSize.height
        label.frame = NSRect(x: side, y: (h - lh) / 2, width: text, height: lh)
    }

    @objc func goBack() { turn(-1) }
    @objc func goForth() { turn(1) }
    private func turn(_ by: Int) {
        let n = page + by
        guard n >= 0, n < pages else { return }
        page = n
        show()
    }
}

// MARK: - A text

@MainActor
final class TextFileView: FileTileView {
    private let scroll = NSScrollView()
    private var active = false
    override var takesWheel: Bool { active }
    private let body: NSTextView

    override init(_ a: FileAttachment) {
        body = FileTextView(usingTextLayoutManager: true)
        super.init(a)
        body.isEditable = false
        body.isSelectable = true
        body.drawsBackground = false
        body.font = a.font
        body.textColor = .labelColor
        body.textContainerInset = NSSize(width: a.pad, height: a.pad)
        body.textContainer?.lineFragmentPadding = 0
        body.isVerticallyResizable = true
        body.autoresizingMask = [.width]
        body.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        if ShownFile.isTable(a.path) {
            body.isHorizontallyResizable = true
            body.textContainer?.widthTracksTextView = false
            body.textContainer?.size = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
            scroll.hasHorizontalScroller = true
        }
        body.string = a.text
        (body as? FileTextView)?.tile = self
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = body
        addSubview(scroll)
    }

    required init?(coder: NSCoder) { fatalError("TextFileView is never archived") }

    override func layout() {
        super.layout()
        guard scroll.frame != bounds else { return }
        scroll.frame = bounds
        if !body.isHorizontallyResizable { body.setFrameSize(NSSize(width: bounds.width, height: body.frame.height)) }
    }

    override func fileChanged() { body.string = attachment?.text ?? "" }

    private final class FileTextView: NSTextView {
        weak var tile: TextFileView?
        override func menu(for event: NSEvent) -> NSMenu? { tile?.attachment?.menu }
        override func mouseDown(with event: NSEvent) {
            tile?.active = true
            super.mouseDown(with: event)
        }
        override func resignFirstResponder() -> Bool {
            tile?.active = false
            return super.resignFirstResponder()
        }
    }
}

// MARK: - A film

@MainActor
final class FilmView: FileTileView, @preconcurrency AVPlayerViewDelegate {
    private(set) var playerView: PlayerView?
    private let play = NSButton()
    private var place = CMTime.zero
    private var watch: NSKeyValueObservation?
    private var leaving: Task<Void, Never>?

    override init(_ a: FileAttachment) {
        super.init(a)
        play.isBordered = false
        play.imagePosition = .imageOnly
        play.imageScaling = .scaleNone
        play.image = NSImage(systemSymbolName: "play.circle.fill", accessibilityDescription: Text.play)?
            .withSymbolConfiguration(.init(pointSize: 54 * a.scale, weight: .regular).applying(.init(paletteColors: [.white, .black.withAlphaComponent(0.45)])))
        play.target = self
        play.action = #selector(start)
        play.setAccessibilityLabel(Text.play)
        addSubview(play)
    }

    required init?(coder: NSCoder) { fatalError("FilmView is never archived") }

    override func wanted() -> (page: Int?, size: CGSize)? {
        guard let s = attachment?.shown.size else { return nil }
        let f = min(bounds.width / s.width, bounds.height / s.height)
        return (nil, CGSize(width: s.width * f, height: s.height * f))
    }

    /// The frame whole in the middle: a tall film is narrower than the least width of the controls.
    override func draw(_ dirtyRect: NSRect) {
        guard let c = NSGraphicsContext.current?.cgContext else { return }
        c.setFillColor(image == nil ? NSColor.quaternarySystemFill.cgColor : .black)
        c.fill(bounds)
        guard let image else { return }
        drawFinderPicture(NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height)), in: bounds)
    }

    override func layout() {
        super.layout()
        let side = 64 * (attachment?.scale ?? 1)
        play.frame = NSRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
        playerView?.frame = bounds
    }

    override func clicked() { start() }

    @objc func start() {
        guard let a = attachment, !gone, playerView == nil else { return }
        let v = PlayerView(frame: bounds)
        v.controlsStyle = .inline
        v.showsFullScreenToggleButton = true
        v.videoGravity = .resizeAspect
        v.tile = self
        v.delegate = self
        let p = AVPlayer(playerItem: AVPlayerItem(asset: AVURLAsset(url: URL(fileURLWithPath: a.path),
                                                                    options: [AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue])))
        if TestBuild.on { p.volume = 0 }
        if place != .zero { p.seek(to: place, toleranceBefore: .zero, toleranceAfter: .zero) }
        v.player = p
        watch = p.observe(\.timeControlStatus) { [weak self] p, _ in
            guard p.timeControlStatus == .playing else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { if let self { MediaTurn.take(self) { $0.playerView?.player?.pause() } } } }
        }
        play.isHidden = true
        addSubview(v)
        playerView = v
        p.play()
    }

    override func came() { leaving?.cancel() }

    /// Watched over the whole screen, a film goes on whatever becomes of its row: an answer writing on took the row out and
    /// stopped it.
    private var full = false
    func playerViewWillEnterFullScreen(_ playerView: AVPlayerView) { full = true }
    func playerViewDidExitFullScreen(_ playerView: AVPlayerView) {
        full = false
        if window == nil { left() }
    }

    /// Scrolled away: it stops, and its player goes unless the row is back in a moment (the text view takes a row out
    /// and puts it back whenever its paragraph is laid out again). The place is kept.
    override func left() {
        guard playerView != nil else { return }
        leaving?.cancel()
        leaving = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard let self, !Task.isCancelled, self.window == nil, !self.full else { return }
            self.stop()
        }
    }

    override func fileChanged() { place = .zero; stop(); place = .zero }

    private func stop() {
        guard let v = playerView else { return }
        let now = v.player?.currentTime() ?? .zero
        let end = v.player?.currentItem?.duration ?? .zero
        place = now.isNumeric && end.isNumeric && now < end ? now : .zero
        v.player?.pause()
        v.player = nil
        watch = nil
        v.removeFromSuperview()
        playerView = nil
        play.isHidden = false
    }

    final class PlayerView: AVPlayerView {
        weak var tile: FilmView?
        override func menu(for event: NSEvent) -> NSMenu? { tile?.attachment?.menu }
    }
}

// MARK: - A web page

/// A page from an answer must not phone out: no script, font or counter from a stranger's server. WebKit's content rules
/// let only files and data through; the page's store goes through a proxy that does not exist, which stops what the
/// rules do not see (measured 2026-12-16: the empty connection WebKit opens ahead of a click on a link; a connection to this Mac
/// itself goes past any proxy, and that one carries nothing); peer connections and WebTransport, which heed neither, are
/// taken out of the page. Nothing of it is kept after.
@MainActor
enum WebPageGuard {
    private static var rules: WKContentRuleList?
    private static let source = """
    [{"trigger":{"url-filter":".*"},"action":{"type":"block"}},
     {"trigger":{"url-filter":"^file:"},"action":{"type":"ignore-previous-rules"}},
     {"trigger":{"url-filter":"^data:"},"action":{"type":"ignore-previous-rules"}},
     {"trigger":{"url-filter":"^blob:"},"action":{"type":"ignore-previous-rules"}},
     {"trigger":{"url-filter":"^about:"},"action":{"type":"ignore-previous-rules"}}]
    """

    static func configuration() async -> WKWebViewConfiguration? {
        if rules == nil {
            rules = try? await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "ambo.page", encodedContentRuleList: source)
        }
        guard let rules else { return nil }
        let c = WKWebViewConfiguration()
        let store = WKWebsiteDataStore.nonPersistent()
        store.proxyConfigurations = [ProxyConfiguration(httpCONNECTProxy: .hostPort(host: "127.0.0.1", port: 9))]
        c.websiteDataStore = store
        c.userContentController.add(rules)
        c.userContentController.addUserScript(WKUserScript(
            source: "for (const k of ['RTCPeerConnection','webkitRTCPeerConnection','WebTransport']) { try { Object.defineProperty(window, k, {value: undefined}) } catch (e) {} }",
            injectionTime: .atDocumentStart, forMainFrameOnly: false))
        c.mediaTypesRequiringUserActionForPlayback = .all
        c.preferences.javaScriptCanOpenWindowsAutomatically = false
        return c
    }
}

@MainActor
final class WebPageView: FileTileView, WKNavigationDelegate, WKUIDelegate {
    private(set) var web: PageWebView?
    private var making: Task<Void, Never>?
    /// When the person last clicked in the page: only then may a link open the browser (a script can click too).
    private var clickedAt = Date.distantPast
    /// Pages alive, the last used at the end. Those off screen beyond the limit are let go, with the state in them.
    private static var alive: [WebPageView] = []
    static let spare = 3
    override var takesWheel: Bool { web?.active == true }
    private let edge = EdgeView()

    override init(_ a: FileAttachment) {
        super.init(a)
        addSubview(edge)
    }

    required init?(coder: NSCoder) { fatalError("WebPageView is never archived") }

    /// The tile's hairline over the page, letting every click through.
    private final class EdgeView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func draw(_ dirtyRect: NSRect) { (superview as? FileTileView)?.drawEdge() }
    }

    override func came() {
        if let i = Self.alive.firstIndex(of: self) { Self.alive.append(Self.alive.remove(at: i)) }
        guard web == nil, making == nil, !gone else { return }
        making = Task { [weak self] in
            let c = await WebPageGuard.configuration()
            guard let self else { return }
            self.making = nil
            guard let c, self.web == nil, self.window != nil, let a = self.attachment else { return }
            let v = PageWebView(frame: self.bounds, configuration: c)
            v.tile = self
            v.navigationDelegate = self
            v.uiDelegate = self
            v.allowsMagnification = true
            v.allowsLinkPreview = false
            v.setAccessibilityLabel(a.title)
            self.web = v
            Self.alive.append(self)
            self.addSubview(v, positioned: .below, relativeTo: self.edge)
            self.load()
        }
    }

    override func left() {
        web?.active = false
        // After the pass that took it out: a row laid out again is back by then.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                if let self, self.window == nil { self.web?.pauseAllMediaPlayback() }   // its sound went on in the next chat
                // Those of a chat left are never shown again: a chat opened anew makes its own.
                for v in Self.alive where v.window == nil && v.attachment == nil { v.drop() }
                var off = Self.alive.filter { $0.window == nil }
                while off.count > Self.spare { off.removeFirst().drop() }
            }
        }
    }

    private func drop() {
        Self.alive.removeAll { $0 === self }
        web?.stopLoading()
        web?.removeFromSuperview()
        web = nil
    }

    private func load() {
        guard let a = attachment, let web else { return }
        let url = URL(fileURLWithPath: a.path)
        web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }

    override func fileChanged() { if web != nil { load() } else if window != nil { came() } }

    override func layout() {
        super.layout()
        web?.frame = bounds
        edge.frame = bounds
        edge.needsDisplay = true
    }

    func touched() { clickedAt = Date() }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        if url.isFileURL || url.scheme == "about" || url.scheme == "data" || url.scheme == "blob" {
            return action.shouldPerformDownload ? .cancel : .allow
        }
        open(url, action)
        return .cancel
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url { open(url, action) }
        return nil
    }

    private func open(_ url: URL, _ action: WKNavigationAction) {
        guard action.navigationType == .linkActivated, ["http", "https", "mailto"].contains(url.scheme ?? ""),
              Date().timeIntervalSince(clickedAt) < 1 else { return }
        clickedAt = .distantPast
        NSWorkspace.shared.open(url)
    }

    func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin, initiatedBy frame: WKFrameInfo,
                 type: WKMediaCaptureType) async -> WKPermissionDecision { .deny }

    /// Twice at most: a page that brings its process down every time was loaded again for ever.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        crashes += 1
        if crashes <= 2 { load() }
    }
    private var crashes = 0

    final class PageWebView: WKWebView {
        weak var tile: WebPageView?
        var active = false
        override func mouseDown(with event: NSEvent) { active = true; super.mouseDown(with: event) }
        override func mouseUp(with event: NSEvent) { tile?.touched(); super.mouseUp(with: event) }
        override func mouseExited(with event: NSEvent) { super.mouseExited(with: event); active = false }
        override func menu(for event: NSEvent) -> NSMenu? { tile?.attachment?.menu }
        override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
            // WebKit's own menu (Reload, Back) in place of which the file's stands, as on every other file.
            guard let own = tile?.attachment?.menu else { return }
            menu.removeAllItems()
            for item in own.items { own.removeItem(item); menu.addItem(item) }
        }
    }
}
