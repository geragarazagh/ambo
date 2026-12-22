import AppKit
import ImageIO
import UniformTypeIdentifiers

private enum Text {
    static let copy = "Copy"
    static let copyCode = "Copy Code"
    static let copied = "Copied"
    static let copyResponse = "Copy"
    static let share = "Share"
    static let copyLink = "Copy Link"
}

// Everything in the transcript that is not text (code block header, image, table, file chips, the response copy
// control) is a text attachment whose view TextKit 2 places, moves and recycles with its paragraph.

/// What attachment views may ask of the transcript.
@MainActor
final class TranscriptContext {
    weak var view: TranscriptView?
    var bodySize: CGFloat
    /// The chat shown and the message being rendered, for the diagnostics log (Diag.swift).
    var chat = ""
    var message = ""

    init(bodySize: CGFloat) {
        self.bodySize = bodySize
    }

    func preview(_ paths: [String], index: Int) {
        view?.onPreview?(paths, index)
    }

    func copyToPasteboard(_ string: String) {
        let pb = TranscriptView.pasteboard
        pb.clearContents()
        pb.setString(string, forType: .string)
    }
}

// MARK: - Base

class TranscriptAttachment: NSTextAttachment {
    /// A blank image stops TextKit from painting its generic document icon under the hosted view; overriding
    /// the image methods instead would switch TextKit to image drawing and drop the view.
    private static let blank = NSImage(size: NSSize(width: 1, height: 1))

    override init(data contentData: Data?, ofType uti: String?) {
        super.init(data: contentData, ofType: uti)
        image = Self.blank
    }

    required init?(coder: NSCoder) { fatalError("TranscriptAttachment is never archived") }

    /// The view is kept by the attachment so that a re-rendered streaming tail that reuses the attachment gets
    /// the very same view back from TextKit (no flash of an empty frame).
    @MainActor private var cachedView: NSView?

    /// Size for the given available line width. Called by TextKit during layout.
    func size(forWidth width: CGFloat) -> CGSize { CGSize(width: width, height: 1) }

    @MainActor func makeView() -> NSView { NSView() }

    @MainActor func obtainView() -> NSView {
        if let v = cachedView { return v }
        let v = makeView()
        v.wantsLayer = true
        v.layerContentsRedrawPolicy = .onSetNeedsDisplay
        cachedView = v
        return v
    }

    @MainActor var loadedView: NSView? { cachedView }

    /// Diagnostics (Diag.swift): a row of files or a picture is followed from made to dropped, so a row that vanishes
    /// and comes back can be read afterwards. Nil for every other attachment (code headers, tables), which are not.
    private var diagRow: [String: any Sendable]?

    @MainActor func diagFollow(kind: String, context: TranscriptContext, files: Int) {
        diagRow = ["row": Diag.nextRow(), "kind": kind, "chat": context.chat, "msg": context.message]
        diag("row.insert", ["files": files, "reason": Diag.crumb])
    }

    func diag(_ event: String, _ extra: [String: any Sendable] = [:]) {
        guard let row = diagRow else { return }
        Diag.log(event, row.merging(extra) { a, _ in a })
    }

    deinit { diag("row.remove", ["reason": Diag.crumb]) }

    override func attachmentBounds(for attributes: [NSAttributedString.Key: Any], location: any NSTextLocation,
                                   textContainer: NSTextContainer?, proposedLineFragment: CGRect,
                                   position: CGPoint) -> CGRect {
        // The proposed fragment spans the container; the paragraph's indents narrow the line.
        var width = proposedLineFragment.width
        if let style = attributes[.paragraphStyle] as? NSParagraphStyle {
            width -= style.headIndent
            if style.tailIndent < 0 { width += style.tailIndent }
        }
        let size = size(forWidth: max(40, width))
        return CGRect(x: 0, y: 0, width: ceil(size.width), height: ceil(size.height))
    }

    override func viewProvider(for parentView: NSView?, location: any NSTextLocation,
                               textContainer: NSTextContainer?) -> NSTextAttachmentViewProvider? {
        let provider = TranscriptAttachmentViewProvider(textAttachment: self, parentView: parentView,
                                                        textLayoutManager: textContainer?.textLayoutManager,
                                                        location: location)
        provider.tracksTextAttachmentViewBounds = false
        diag("row.provider", ["reason": Diag.crumb])
        // TextKit 2 asks for the provider after the layout pass that placed the paragraph and loads and inserts
        // the view only in a later pass. While text streams, later passes come anyway; a block that nothing
        // follows (a user message of file chips only, the model working silently) stayed blank until a click
        // or scroll laid the text view out again. So every new provider asks for that pass: an edit that
        // re-lays a paragraph whose view was made already also drops the view until a later pass.
        let box = MainThreadBox(value: (attachment: self, parent: parentView))
        MainActor.assumeIsolated {
            guard let parent = box.value.parent else { return }
            DispatchQueue.main.async { [weak parent] in
                MainActor.assumeIsolated { parent?.needsLayout = true }
            }
        }
        return provider
    }
}

/// Lets a non-Sendable object cross into `MainActor.assumeIsolated` from TextKit callbacks that are declared
/// nonisolated but, for an NSTextView, always run on the main thread (they create or measure views).
struct MainThreadBox<T>: @unchecked Sendable { // safe: only unwrapped inside MainActor.assumeIsolated
    let value: T
}

final class TranscriptAttachmentViewProvider: NSTextAttachmentViewProvider {
    override func loadView() {
        let box = MainThreadBox(value: self)
        MainActor.assumeIsolated {
            (box.value.textAttachment as? TranscriptAttachment).map { $0.diag("row.view", ["reused": $0.loadedView != nil]) }
            box.value.view = (box.value.textAttachment as? TranscriptAttachment)?.obtainView()
        }
    }
}

// MARK: - Symbols in a label colour

extension NSImage {
    /// An SF Symbol in one colour, drawn at exactly that colour, as text in it is. AppKit's palette colour applies a
    /// translucent colour's opacity twice (measured 2026-12-13 on macOS 27, dark: secondaryLabelColor drew the Copy and
    /// Share glyphs at 97 of 255 beside the «Worked for» text's 153), so the glyph is
    /// tinted with the colour made opaque and drawn at its opacity. The colour resolves when drawn, in the appearance of
    /// whatever draws it (light, dark, a selection), so the image may be kept across appearance changes.
    static func symbol(_ name: String, configuration: NSImage.SymbolConfiguration, color: NSColor,
                       accessibilityDescription: String? = nil) -> NSImage? {
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: accessibilityDescription)?
            .withSymbolConfiguration(configuration) else { return nil }
        let image = NSImage(size: base.size, flipped: false) { rect in
            guard let resolved = color.usingColorSpace(.sRGB),
                  let tinted = base.withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [resolved.withAlphaComponent(1)]))
            else { return false }
            tinted.draw(in: rect, from: .zero, operation: .sourceOver, fraction: resolved.alphaComponent)
            return true
        }
        image.accessibilityDescription = accessibilityDescription
        return image
    }
}

// MARK: - Code block copy (language + Copy, at the end of the block's first line)

/// The code block's control: «Copy» (and the language, when the block names one) at the right end of the block's first
/// line, inside the line, so a one-line block stays one line (the old header row
/// made a one-line password a tall box with empty space). A first line too long to share its line with the control
/// gets the control on a line of its own above it, as compact as a line of code.
/// Taken from: Apple Notes (no header bar, the block hugs its text), GitHub and Obsidian (the copy control at the
/// block's top right, on the first line), Telegram (the language beside it; a click on monospace copies it,
/// TranscriptTextView.mouseDown).
final class CodeCopyAttachment: TranscriptAttachment {
    @MainActor var language: String { didSet { (loadedView as? CodeCopyView)?.needsDisplay = true } }
    @MainActor var code: String
    @MainActor let context: TranscriptContext
    /// The code font, whose line the control fits into.
    private let font: NSFont
    /// Width of the control itself (language, glyph, «Copy» and their padding): the least the attachment takes.
    private let minWidth: CGFloat

    /// The glyph alone, its word only as the tooltip: the Copy under an answer is an icon
    /// with a checkmark on click, as ChatGPT draws it. A code block's Copy keeps its word.
    let iconOnly: Bool

    @MainActor init(language: String, code: String, font: NSFont, context: TranscriptContext, iconOnly: Bool = false) {
        self.language = language
        self.code = code
        self.font = font
        self.context = context
        self.iconOnly = iconOnly
        minWidth = iconOnly ? CodeCopyView.iconWidth(bodySize: context.bodySize) : CodeCopyView.width(language: language, bodySize: context.bodySize)
        super.init(data: nil, ofType: nil)
    }

    required init?(coder: NSCoder) { fatalError("CodeCopyAttachment is never archived") }

    /// Its own width; a right tab stop at the text's right edge puts it there (MarkdownRenderer.codeParagraph).
    var width: CGFloat { minWidth }

    override func attachmentBounds(for attributes: [NSAttributedString.Key: Any], location: any NSTextLocation,
                                   textContainer: NSTextContainer?, proposedLineFragment: CGRect,
                                   position: CGPoint) -> CGRect {
        // As tall as the code's own line, so the line does not grow: from the descender to the ascender.
        CGRect(x: 0, y: font.descender, width: minWidth, height: ceil(font.ascender - font.descender))
    }

    @MainActor override func makeView() -> NSView { CodeCopyView(attachment: self) }

    /// A click elsewhere on the block copied it: the control says so.
    @MainActor func showCopied() { (loadedView as? CodeCopyView)?.showCopied() }

    @MainActor func copyCode() {
        context.copyToPasteboard(code)
        showCopied()
    }
}

@MainActor
final class CodeCopyView: NSView {
    private weak var attachment: CodeCopyAttachment?
    private var copied = false
    private var hovered = false
    private var resetTask: Task<Void, Never>?

    init(attachment: CodeCopyAttachment) {
        self.attachment = attachment
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("CodeCopyView is never archived") }

    private static func font(_ bodySize: CGFloat) -> NSFont { .systemFont(ofSize: round(bodySize * 0.8)) }
    private static func padH(_ bodySize: CGFloat) -> CGFloat { round(bodySize * 0.4) }
    private static func gap(_ bodySize: CGFloat) -> CGFloat { round(bodySize * 0.25) }

    /// The glyph and its padding: an icon-only control.
    static func iconWidth(bodySize: CGFloat) -> CGFloat { ceil(padH(bodySize) * 2 + font(bodySize).pointSize * 1.1) + 2 }

    /// Room for the widest state («Copied» with its checkmark) so nothing moves when it changes.
    static func width(language: String, bodySize: CGFloat) -> CGFloat {
        let f = font(bodySize)
        let word = max((Text.copy as NSString).size(withAttributes: [.font: f]).width,
                       (Text.copied as NSString).size(withAttributes: [.font: f]).width)
        let lang = language.isEmpty ? 0 : (language as NSString).size(withAttributes: [.font: f]).width + padH(bodySize) * 2
        return ceil(lang + padH(bodySize) * 2 + f.pointSize * 1.1 + gap(bodySize) + word) + 2
    }

    private var bodySize: CGFloat { attachment?.context.bodySize ?? 15 }
    private var iconOnly: Bool { attachment?.iconOnly ?? false }

    /// The clickable part: glyph and word at the right end, with their padding.
    private var buttonRect: CGRect {
        let f = Self.font(bodySize)
        let word = (copied ? Text.copied : Text.copy) as NSString
        let w = iconOnly ? ceil(Self.padH(bodySize) * 2 + f.pointSize * 1.1)
            : ceil(Self.padH(bodySize) * 2 + f.pointSize * 1.1 + Self.gap(bodySize) + word.size(withAttributes: [.font: f]).width)
        let h = min(bounds.height + 4, ceil(f.ascender - f.descender) + 6)
        // The text column ends codePadH in from the block's edge; the control's own padding reaches into it a little.
        // Alone (icon only, under an answer) the view is just the control's width (iconWidth), so it is centred in it:
        // the half-padding shift drew it 3 points past the view's edge, clipped.
        let x = iconOnly ? (bounds.width - w) / 2 : bounds.width - w + Self.padH(bodySize) * 0.5
        return CGRect(x: x, y: (bounds.height - h) / 2, width: w, height: h)
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let attachment else { return }
        let f = Self.font(bodySize)
        let r = buttonRect
        if hovered {
            NSColor.quaternaryLabelColor.setFill()
            NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5).fill()
        }
        let color = hovered ? NSColor.labelColor : NSColor.secondaryLabelColor
        let attrs: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: color]
        let word = (copied ? Text.copied : Text.copy) as NSString
        let wordSize = word.size(withAttributes: attrs)
        let textY = (bounds.height - wordSize.height) / 2
        var x = r.minX + Self.padH(bodySize)
        let symbolName = copied ? "checkmark" : "doc.on.doc"
        let config = NSImage.SymbolConfiguration(pointSize: f.pointSize * 0.9, weight: .regular)
        if let image = NSImage.symbol(symbolName, configuration: config, color: color, accessibilityDescription: word as String) {
            let iw = f.pointSize * 1.1
            let size = image.size
            image.draw(in: CGRect(x: x + (iw - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height))
            x += iw + Self.gap(bodySize)
        }
        if !iconOnly { word.draw(at: CGPoint(x: x, y: textY), withAttributes: attrs) }
        if !attachment.language.isEmpty {
            let lang = attachment.language as NSString
            let la: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: NSColor.secondaryLabelColor]
            let lw = lang.size(withAttributes: la).width
            lang.draw(at: CGPoint(x: r.minX - Self.padH(bodySize) - lw, y: textY), withAttributes: la)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: buttonRect, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
        if iconOnly { toolTip = Text.copy }
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(iconOnly ? Text.copy : Text.copyCode)
    }

    override func accessibilityPerformPress() -> Bool { attachment?.copyCode(); return true }

    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }

    /// Only the control takes clicks; the empty rest of the line passes them to the text (selection, click to copy).
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let superview else { return nil }
        let p = convert(point, from: superview)
        return buttonRect.contains(p) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        guard buttonRect.contains(convert(event.locationInWindow, from: nil)) else { return }
        attachment?.copyCode()
    }

    func showCopied() {
        copied = true
        needsDisplay = true
        resetTask?.cancel()
        resetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.6))
            guard let self, !Task.isCancelled else { return }
            self.copied = false
            self.needsDisplay = true
        }
    }
}

// MARK: - Share

/// The system's Share beside an answer's Copy, as everywhere on macOS: the share glyph;
/// a click opens the system's own sharing menu (NSSharingServicePicker) with the answer's
/// text, the same text Copy takes.
final class ShareAttachment: TranscriptAttachment {
    @MainActor var text: String
    @MainActor let context: TranscriptContext
    private let font: NSFont
    private let width: CGFloat

    @MainActor init(text: String, font: NSFont, context: TranscriptContext) {
        self.text = text
        self.font = font
        self.context = context
        width = CodeCopyView.iconWidth(bodySize: context.bodySize)
        super.init(data: nil, ofType: nil)
    }
    required init?(coder: NSCoder) { fatalError("ShareAttachment is never archived") }

    override func attachmentBounds(for attributes: [NSAttributedString.Key: Any], location: any NSTextLocation,
                                   textContainer: NSTextContainer?, proposedLineFragment: CGRect,
                                   position: CGPoint) -> CGRect {
        CGRect(x: 0, y: font.descender, width: width, height: ceil(font.ascender - font.descender))
    }

    @MainActor override func makeView() -> NSView { ShareView(attachment: self) }
}

@MainActor
private final class ShareView: NSView {
    private weak var attachment: ShareAttachment?
    private var hovered = false

    init(attachment: ShareAttachment) {
        self.attachment = attachment
        super.init(frame: .zero)
        toolTip = Text.share
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(Text.share)
    }
    required init?(coder: NSCoder) { fatalError("ShareView is never archived") }

    override var isFlipped: Bool { true }
    private var bodySize: CGFloat { attachment?.context.bodySize ?? 15 }
    private var fontSize: CGFloat { round(bodySize * 0.8) }

    private var buttonRect: CGRect {
        let h = min(bounds.height + 4, ceil(fontSize * 1.2) + 6)
        return CGRect(x: 0, y: (bounds.height - h) / 2, width: bounds.width, height: h)
    }

    override func draw(_ dirtyRect: NSRect) {
        if hovered {
            NSColor.quaternaryLabelColor.setFill()
            NSBezierPath(roundedRect: buttonRect, xRadius: 5, yRadius: 5).fill()
        }
        let color = hovered ? NSColor.labelColor : NSColor.secondaryLabelColor
        let config = NSImage.SymbolConfiguration(pointSize: fontSize * 0.9, weight: .regular)
        guard let image = NSImage.symbol("square.and.arrow.up", configuration: config, color: color, accessibilityDescription: Text.share) else { return }
        let size = image.size
        // The arrow sits a little high in its box: centred on the box's lower part, level with the Copy glyph beside it.
        image.draw(in: CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2 - 1, width: size.width, height: size.height))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: buttonRect, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }
    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }
    override func resetCursorRects() { addCursorRect(buttonRect, cursor: .arrow) }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let superview else { return nil }
        return buttonRect.contains(convert(point, from: superview)) ? self : nil
    }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        guard buttonRect.contains(convert(event.locationInWindow, from: nil)) else { return }
        share()
    }
    override func accessibilityPerformPress() -> Bool { share(); return true }

    private func share() {
        guard let text = attachment?.text, !text.isEmpty else { return }
        NSSharingServicePicker(items: [text]).show(relativeTo: bounds, of: self, preferredEdge: .minY)
    }
}

// MARK: - Images

/// Reads an image's size from its header only (no decode), so the attachment has its final size before the
/// pixels arrive and nothing jumps when they do.
enum ImageInfo {
    /// Only a regular file (or a link to one) is read as a picture: an answer's «![](/tmp/pipe)» or «![](/dev/fd/5)»
    /// named a FIFO, whose open(2) waits for a writer for good, and the transcript read it here on the main thread.
    static func isRegularFile(_ path: String) -> Bool {
        var st = stat()
        return stat(path, &st) == 0 && st.st_mode & S_IFMT == S_IFREG
    }

    static func pointSize(ofImageAt path: String) -> CGSize? {
        // Only in iCloud: its header would come with the whole download, waited for on the main thread (ShownFile shows its name).
        var st = stat()
        guard stat(path, &st) == 0, st.st_flags & UInt32(SF_DATALESS) == 0 else { return nil }
        guard isRegularFile(path), let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let pw = props[kCGImagePropertyPixelWidth] as? CGFloat,
              let ph = props[kCGImagePropertyPixelHeight] as? CGFloat, pw > 0, ph > 0
        else { return nil }
        let dpi = (props[kCGImagePropertyDPIWidth] as? CGFloat).flatMap { $0 > 0 ? $0 : nil } ?? 72
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        let factor = 72 / dpi
        let size = CGSize(width: pw * factor, height: ph * factor)
        return orientation >= 5 ? CGSize(width: size.height, height: size.width) : size
    }
}

/// Decodes downscaled images off the main thread; keeps the decoded ones for redraws, zoom and re-renders. Keyed by the
/// file's stamp too (FileWatch.swift), so a picture overwritten at the same path is decoded anew, never served from
/// the old one; the old version's entries are dropped when the change is seen. The views hold what they draw, so
/// the cache only spares re-decodes: its cost limit keeps it to a few dozen screen-sized pictures.
@MainActor
final class ImageLoader {
    static let shared = ImageLoader()
    /// Decoded bytes kept for reuse at most (a 1480 × 1110 px picture is 6.6 MB).
    static let costLimit = 160 * 1024 * 1024
    private(set) var inFlight = 0
    private let cache: NSCache<NSString, CGImageBox> = {
        let c = NSCache<NSString, CGImageBox>()
        c.totalCostLimit = ImageLoader.costLimit
        return c
    }()
    private var waiting: [String: [(CGImage?) -> Void]] = [:]
    /// The keys stored for each path, to drop an old version's pictures at once.
    private var keys: [String: Set<String>] = [:]

    final class CGImageBox: Sendable {
        let image: CGImage
        init(_ image: CGImage) { self.image = image }
        var cost: Int { image.bytesPerRow * image.height }
    }

    func cached(path: String, stamp: FileStamp, maxPixel: Int) -> CGImage? {
        cache.object(forKey: key(path, stamp, maxPixel) as NSString)?.image
    }

    /// Decodes the version `stamp` names; `completion` gets nil when the file changed or went during the decode (the
    /// bytes read may be of neither version), and FileWatch then reports the change, which asks again.
    func load(path: String, stamp: FileStamp, maxPixel: Int, completion: @escaping (CGImage?) -> Void) {
        let k = key(path, stamp, maxPixel)
        if let hit = cache.object(forKey: k as NSString) { completion(hit.image); return }
        if waiting[k] != nil { waiting[k]?.append(completion); return }
        waiting[k] = [completion]
        inFlight += 1
        Diag.log("img.miss", ["path": path, "px": maxPixel, "stamp": stamp.description])
        let asked = Date()
        Task.detached(priority: .userInitiated) {
            let box = Self.decode(path: path, maxPixel: maxPixel)
            let after = FileStamp.of(path)
            await MainActor.run {
                let loader = ImageLoader.shared
                let kept = box != nil && after == stamp
                if let box, kept {
                    loader.cache.setObject(box, forKey: k as NSString, cost: box.cost)
                    loader.keys[path, default: []].insert(k)
                }
                Diag.log("img.made", ["path": path, "px": maxPixel, "ms": Diag.ms(Date().timeIntervalSince(asked)),
                                      "stamp": after?.description ?? "gone", "ok": box != nil, "kept": kept])
                let callbacks = loader.waiting.removeValue(forKey: k) ?? []
                loader.inFlight -= 1
                for c in callbacks { c(kept ? box?.image : nil) }
            }
        }
    }

    /// Drops every picture decoded from the file (its version changed).
    func forget(path: String) {
        for k in keys.removeValue(forKey: path) ?? [] { cache.removeObject(forKey: k as NSString) }
    }

    private func key(_ path: String, _ stamp: FileStamp, _ maxPixel: Int) -> String { "\(maxPixel)|\(stamp)|\(path)" }

    nonisolated private static func decode(path: String, maxPixel: Int) -> CGImageBox? {
        // Not cached by ImageIO: the source is read once, and the bytes it read must be those of the version asked.
        // A picture replaced on disk by a FIFO (ImageInfo.isRegularFile) would hold this pool thread for good.
        guard ImageInfo.isRegularFile(path),
              let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL,
                                                      [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return CGImageBox(image)
    }
}

final class ImageAttachment: TranscriptAttachment {
    let path: String
    /// The size its header gave, and the version it was read from; both follow the file when it changes on disk.
    private(set) var naturalSize: CGSize
    @MainActor private(set) var stamp: FileStamp?
    private let maxHeight: CGFloat
    /// What the answer says of the picture: VoiceOver's words for it.
    let alt: String
    @MainActor let gallery: [String]
    @MainActor let index: Int
    @MainActor let context: TranscriptContext

    @MainActor init(path: String, naturalSize: CGSize, stamp: FileStamp?, maxHeight: CGFloat, gallery: [String], index: Int,
                    context: TranscriptContext, alt: String = "") {
        self.alt = alt
        self.path = path
        self.naturalSize = naturalSize
        self.stamp = stamp
        self.maxHeight = maxHeight
        self.gallery = gallery
        self.index = index
        self.context = context
        super.init(data: nil, ofType: nil)
        diagFollow(kind: "image", context: context, files: 1)
    }

    required init?(coder: NSCoder) { fatalError("ImageAttachment is never archived") }

    override func size(forWidth width: CGFloat) -> CGSize {
        var w = min(naturalSize.width, width)
        var h = w * naturalSize.height / naturalSize.width
        if h > maxHeight {
            h = maxHeight
            w = h * naturalSize.width / naturalSize.height
        }
        return CGSize(width: max(1, floor(w)), height: max(1, floor(h)))   // a strip much wider than high had no height, and was not shown
    }

    @MainActor override func makeView() -> NSView { InlineImageView(attachment: self) }

    /// The file's version now. When it differs from the one shown: the new size is read from its header and, if the
    /// picture's proportions or size changed, the paragraph is laid out again (old pixels are never stretched into the
    /// new frame); the old version's decoded pictures are dropped. Returns whether it changed.
    @MainActor @discardableResult func refreshFromDisk() -> Bool {
        let now = FileStamp.of(path)
        guard now != stamp else { return false }
        stamp = now
        ImageLoader.shared.forget(path: path)
        guard now != nil, let size = ImageInfo.pointSize(ofImageAt: path), size != naturalSize else { return true }
        naturalSize = size
        diag("img.resize", ["path": path, "w": Int(size.width), "h": Int(size.height)])
        context.view?.relayout(self)
        return true
    }
}

@MainActor
private final class InlineImageView: NSView {
    private weak var attachment: ImageAttachment?
    private var image: CGImage?
    private var requestedPixel = 0
    /// The version the drawn picture came from.
    private var shownStamp: FileStamp?

    init(attachment: ImageAttachment) {
        self.attachment = attachment
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(attachment.alt.isEmpty ? (attachment.path as NSString).lastPathComponent : attachment.alt)
    }

    override func accessibilityPerformPress() -> Bool {
        guard let attachment else { return false }
        attachment.context.preview(attachment.gallery, index: attachment.index)
        return true
    }

    required init?(coder: NSCoder) { fatalError("InlineImageView is never archived") }

    override func layout() {
        super.layout()
        requestImageIfNeeded()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        attachment?.diag(window == nil ? "row.detach" : "row.attach")
        guard let attachment else { return }
        if window == nil {
            FileWatch.shared.unwatch(self)
            // Its pixels are let go once it has been out of sight for a while (the loader keeps the last ones): every picture ever
            // scrolled past stayed decoded until the chat was left. Not at once: a row laid out again is back in a moment.
            letGo?.cancel()
            letGo = Task { [weak self] in
                try? await Task.sleep(for: .seconds(20))
                guard let self, !Task.isCancelled, self.window == nil else { return }
                self.image = nil
                self.requestedPixel = 0
                self.drawn = (nil, 0)
            }
            return
        }
        letGo?.cancel()
        FileWatch.shared.watch([attachment.path], by: self) { [weak self] _ in self?.fileChanged() }
        // Changed while it was off screen.
        attachment.refreshFromDisk()
        requestImageIfNeeded()
    }

    /// The file changed on disk: the new version is asked for; the old picture stays drawn until it comes (no blank
    /// flash), unless the file is gone, when it stays for good, as a chip keeps its last picture.
    private func fileChanged() {
        guard let attachment else { return }
        attachment.refreshFromDisk()
        requestImageIfNeeded()
    }

    private func requestImageIfNeeded() {
        guard let attachment, bounds.width > 0, let stamp = attachment.stamp else { return }
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        // Bucketed so that small width changes during a live resize reuse the decoded image.
        let wanted = Int((max(bounds.width, bounds.height) * scale / 256).rounded(.up)) * 256
        guard wanted > requestedPixel || stamp != shownStamp else { return }
        requestedPixel = wanted
        shownStamp = stamp
        if let hit = ImageLoader.shared.cached(path: attachment.path, stamp: stamp, maxPixel: wanted) {
            image = hit
            drawn = (stamp, wanted)
            needsDisplay = true
            return
        }
        ImageLoader.shared.load(path: attachment.path, stamp: stamp, maxPixel: wanted) { [weak self] image in
            // A picture of a version already replaced is not drawn, nor a smaller one that ended after the larger.
            guard let self, let image, stamp == self.shownStamp, self.drawn.stamp != stamp || wanted >= self.drawn.pixel else { return }
            self.image = image
            self.drawn = (stamp, wanted)
            self.needsDisplay = true
        }
    }
    private var drawn: (stamp: FileStamp?, pixel: Int) = (nil, 0)
    private var letGo: Task<Void, Never>?

    /// Moved to a sharper display: asked again at its scale.
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        requestImageIfNeeded()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        // CGPath(roundedRect:) asserts on a corner more than half the rect: a picture under 24 pt a side (a 16 px icon,
        // a thin strip, a tall one cut to maxHeight) stopped the app at its first draw.
        let radius = min(12 * (attachment?.context.bodySize ?? 15) / 15, bounds.width / 2, bounds.height / 2)
        let path = CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
        context.saveGState()
        context.addPath(path)
        context.clip()
        if let image {
            context.interpolationQuality = .high
            context.draw(image, in: bounds)
        } else {
            context.setFillColor(NSColor.quaternarySystemFill.cgColor)
            context.fill(bounds)
        }
        context.restoreGState()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }

    /// While Quick Look is open its panel is key: the first click here must switch the preview, not only focus the window.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { QuickLook.shared.isOpen }

    private var downAt: NSPoint?

    override func mouseDown(with event: NSEvent) { downAt = event.locationInWindow }

    override func mouseUp(with event: NSEvent) {
        guard downAt != nil, let attachment, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        downAt = nil
        attachment.context.preview(attachment.gallery, index: attachment.index)
    }

    /// Dragging the picture carries its file out (Finder, the Desktop, Telegram).
    override func mouseDragged(with event: NSEvent) {
        guard let start = downAt, let attachment, let image,
              hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) > 3,
              FileManager.default.fileExists(atPath: attachment.path) else { return }
        downAt = nil
        FileDrag.begin(attachment.path, from: self, event: event, frame: bounds, image: NSImage(cgImage: image, size: bounds.size))
    }

    /// Finder's file menu for the picture, with Save (SaveFolder.swift).
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let attachment else { return super.menu(for: event) }
        return FileMenu.make(path: attachment.path, preview: { [weak attachment] in
            guard let attachment else { return }
            attachment.context.preview(attachment.gallery, index: attachment.index)
        }, save: true)
    }
}

extension InlineImageView: NSDraggingSource {
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        FileDrag.operation(context)
    }
}

// MARK: - Tables

struct TableModel {
    var header: [NSAttributedString]
    var rows: [[NSAttributedString]]
    var columns: Int { max(header.count, rows.map(\.count).max() ?? 0) }
}

/// Column widths follow the browsers' automatic table layout: natural widths when they fit, otherwise shrink
/// toward each column's longest word; a table that cannot fit even then scrolls sideways inside its row.
struct TableLayout {
    var columnWidths: [CGFloat]   // cell widths including their padding
    var rowHeights: [CGFloat]     // header first
    var padH: CGFloat
    var width: CGFloat { columnWidths.reduce(0, +) }
    var height: CGFloat { rowHeights.reduce(0, +) }

    /// The first column's text starts at the prose's left edge and the last one ends at the column's right
    /// edge; inner cells are padded on both sides.
    func insets(_ column: Int) -> (left: CGFloat, right: CGFloat) {
        (column == 0 ? 0 : padH, column == columnWidths.count - 1 ? 0 : padH)
    }

    /// Browser-like automatic layout: columns whose natural width is within a fair share keep it; the rest share
    /// what is left in proportion to their natural widths, never below their longest word. A table that still
    /// cannot fit scrolls sideways.
    static func make(_ model: TableModel, available: CGFloat, padH: CGFloat, padV: CGFloat) -> TableLayout {
        let n = model.columns
        guard n > 0 else { return TableLayout(columnWidths: [], rowHeights: [], padH: padH) }
        let all = [model.header] + model.rows
        var natural = [CGFloat](repeating: 0, count: n)
        var minimum = [CGFloat](repeating: 0, count: n)
        let wordCap: CGFloat = 220
        for row in all {
            for (c, cell) in row.enumerated() where c < n {
                natural[c] = max(natural[c], ceil(cell.size().width) + 1)
                minimum[c] = max(minimum[c], min(wordCap, longestWord(cell)))
            }
        }
        let layoutForPadding = TableLayout(columnWidths: [CGFloat](repeating: 0, count: n), rowHeights: [], padH: padH)
        let pads = (0..<n).map { layoutForPadding.insets($0).left + layoutForPadding.insets($0).right }
        let avail = available - pads.reduce(0, +)
        var text = natural
        if natural.reduce(0, +) > avail {
            var fixed = Set<Int>()
            var remaining = avail
            var changed = true
            while changed {
                changed = false
                let open = (0..<n).filter { !fixed.contains($0) }
                guard !open.isEmpty else { break }
                let share = remaining / CGFloat(open.count)
                for c in open where natural[c] <= share {
                    fixed.insert(c)
                    remaining -= natural[c]
                    changed = true
                }
            }
            let open = (0..<n).filter { !fixed.contains($0) }
            let openNatural = open.map { natural[$0] }.reduce(0, +)
            for c in open {
                text[c] = max(minimum[c], floor(remaining * natural[c] / max(1, openNatural)))
            }
        }
        let widths = (0..<n).map { text[$0] + pads[$0] }
        var heights: [CGFloat] = []
        for row in all {
            var h: CGFloat = 0
            for c in 0..<n where c < row.count {
                let r = row[c].boundingRect(with: CGSize(width: text[c], height: .greatestFiniteMagnitude),
                                            options: [.usesLineFragmentOrigin, .usesFontLeading])
                h = max(h, ceil(r.height))
            }
            heights.append(max(h, 1) + 2 * padV)
        }
        return TableLayout(columnWidths: widths, rowHeights: heights, padH: padH)
    }

    private static func longestWord(_ cell: NSAttributedString) -> CGFloat {
        var longest: CGFloat = 0
        let string = cell.string as NSString
        string.enumerateSubstrings(in: NSRange(location: 0, length: string.length), options: .byWords) { _, range, _, _ in
            longest = max(longest, ceil(cell.attributedSubstring(from: range).size().width))
        }
        return longest
    }
}

/// An `.amboCopy` value that builds its text only when the selection is copied.
protocol CopyTextProviding: AnyObject {
    var copyText: String { get }
}

final class TableAttachment: TranscriptAttachment, CopyTextProviding {
    /// The table as Markdown.
    var copyText: String {
        // As many cells as the widest row has: an empty last heading has no text to be seen by, and its column was lost.
        let n = max(1, model.columns)
        func row(_ cells: [NSAttributedString]) -> String {
            let words = cells.map { $0.string.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\u{2028}", with: "<br>") }
            return "| " + (words + Array(repeating: "", count: max(0, n - words.count))).joined(separator: " | ") + " |"
        }
        var lines = [row(model.header), "|" + String(repeating: " --- |", count: n)]
        lines += model.rows.map(row)
        return lines.joined(separator: "\n")
    }

    private(set) var model: TableModel
    private var cachedLayout: (CGFloat, TableLayout)?
    let padH: CGFloat
    let padV: CGFloat

    @MainActor private(set) weak var context: TranscriptContext?

    @MainActor init(model: TableModel, bodySize: CGFloat, context: TranscriptContext?) {
        self.context = context
        self.model = model
        padH = round(bodySize * 0.6)
        padV = round(bodySize * 0.4)
        super.init(data: nil, ofType: nil)
    }

    required init?(coder: NSCoder) { fatalError("TableAttachment is never archived") }

    @MainActor func update(model: TableModel) {
        self.model = model
        cachedLayout = nil
        (loadedView as? TableContainerView)?.modelChanged()
    }

    func layout(forWidth width: CGFloat) -> TableLayout {
        if let (w, l) = cachedLayout, w == width { return l }
        let l = TableLayout.make(model, available: width, padH: padH, padV: padV)
        cachedLayout = (width, l)
        return l
    }

    override func size(forWidth width: CGFloat) -> CGSize {
        let l = layout(forWidth: width)
        return CGSize(width: width, height: l.height)
    }

    @MainActor override func makeView() -> NSView { TableContainerView(attachment: self) }
}

/// Holds the grid; scrolls sideways only when the table is wider than the column. Vertical wheel events go on to
/// the transcript so the page never sticks on a table.
@MainActor
private final class TableContainerView: NSScrollView {
    private weak var attachment: TableAttachment?
    private let grid = TableGridView()

    init(attachment: TableAttachment) {
        self.attachment = attachment
        super.init(frame: .zero)
        drawsBackground = false
        hasHorizontalScroller = true
        hasVerticalScroller = false
        autohidesScrollers = true
        scrollerStyle = .overlay
        horizontalScrollElasticity = .automatic
        verticalScrollElasticity = .none
        documentView = grid
        grid.attachment = attachment
    }

    required init?(coder: NSCoder) { fatalError("TableContainerView is never archived") }

    func modelChanged() {
        needsLayout = true
        grid.needsDisplay = true
    }

    /// Over the table, never beside it: with a mouse plugged in the system sets the other kind, whose bar covered the last row.
    override var scrollerStyle: NSScroller.Style {
        get { super.scrollerStyle }
        set { super.scrollerStyle = .overlay }
    }

    override func layout() {
        super.layout()
        guard let attachment else { return }
        let l = attachment.layout(forWidth: bounds.width)
        grid.layoutInfo = l
        grid.frame = CGRect(x: 0, y: 0, width: max(l.width, bounds.width), height: l.height)
        grid.needsDisplay = true
        grid.changed()
    }

    override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) || grid.frame.width <= bounds.width + 0.5 {
            nextResponder?.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
    }
}

/// A drawn part of a view that VoiceOver finds and presses as a control of its own.
@MainActor
final class PressElement: NSAccessibilityElement {
    var press: (() -> Void)?
    /// Asked on the main thread, as every accessibility call of a view is.
    nonisolated override func accessibilityPerformPress() -> Bool {
        let box = MainThreadBox(value: self)
        return MainActor.assumeIsolated { box.value.press?(); return box.value.press != nil }
    }
}

@MainActor
final class TableGridView: NSView {
    weak var attachment: TableAttachment?
    var layoutInfo: TableLayout?

    override var isFlipped: Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
        for l in links() { addCursorRect(l.rect, cursor: .pointingHand) }
    }

    // MARK: links and VoiceOver. The cells are drawn, not views, so where a link stands is asked of a layout like the drawing's.

    /// Every cell's text and the rectangle it is drawn in, the header's row first.
    private func cells() -> [(row: Int, column: Int, text: NSAttributedString, rect: NSRect)] {
        guard let attachment, let l = layoutInfo else { return [] }
        var out: [(Int, Int, NSAttributedString, NSRect)] = [], y: CGFloat = 0
        for (r, row) in ([attachment.model.header] + attachment.model.rows).enumerated() where r < l.rowHeights.count {
            var x: CGFloat = 0
            for c in 0..<l.columnWidths.count {
                let w = l.columnWidths[c], inset = l.insets(c)
                if c < row.count {
                    out.append((r, c, row[c], NSRect(x: x + inset.left, y: y + attachment.padV, width: w - inset.left - inset.right,
                                                     height: l.rowHeights[r] - 2 * attachment.padV)))
                }
                x += w
            }
            y += l.rowHeights[r]
        }
        return out
    }

    /// Where each link of the table stands (one that breaks over two lines: a rectangle a line).
    private func links() -> [(rect: NSRect, link: Any)] {
        var out: [(NSRect, Any)] = []
        for cell in cells() where cell.text.length > 0 {
            let all = NSRange(location: 0, length: cell.text.length)
            var found: [(NSRange, Any)] = []
            cell.text.enumerateAttribute(.link, in: all) { v, r, _ in if let v { found.append((r, v)) } }
            guard !found.isEmpty else { continue }
            let storage = NSTextStorage(attributedString: cell.text), manager = NSLayoutManager()
            let container = NSTextContainer(size: NSSize(width: cell.rect.width, height: .greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            manager.addTextContainer(container)
            storage.addLayoutManager(manager)
            for (r, link) in found {
                let glyphs = manager.glyphRange(forCharacterRange: r, actualCharacterRange: nil)
                manager.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container) { rect, _ in
                    out.append((rect.offsetBy(dx: cell.rect.minX, dy: cell.rect.minY), link))
                }
            }
        }
        return out
    }

    func link(at point: NSPoint) -> Any? { links().first { $0.rect.contains(point) }?.link }
    private func address(_ link: Any) -> String { (link as? URL)?.absoluteString ?? link as? String ?? "" }

    private var pressed: Any?
    override func mouseDown(with event: NSEvent) {
        pressed = link(at: convert(event.locationInWindow, from: nil))
        if pressed == nil { super.mouseDown(with: event) }
    }
    override func mouseUp(with event: NSEvent) {
        guard let was = pressed else { super.mouseUp(with: event); return }
        pressed = nil
        guard let now = link(at: convert(event.locationInWindow, from: nil)), address(now) == address(was) else { return }
        attachment?.context?.view?.openLink(now, at: 0)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let link = link(at: convert(event.locationInWindow, from: nil)) else { return super.menu(for: event) }
        let menu = NSMenu()
        let item = NSMenuItem(title: Text.copyLink, action: #selector(copyLink(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = address(link)
        menu.addItem(item)
        return menu
    }
    @objc private func copyLink(_ sender: NSMenuItem) {
        if let s = sender.representedObject as? String { attachment?.context?.copyToPasteboard(s) }
    }

    /// The table or its place changed: the links' addresses under the pointer again.
    func changed() {
        removeAllToolTips()
        for l in links() { addToolTip(l.rect, owner: address(l.link) as NSString, userData: nil) }
        spoken = nil
        window?.invalidateCursorRects(for: self)
    }

    /// Each cell is read with its column's heading, a cell with a link opens it at a press.
    private var spoken: [NSAccessibilityElement]?
    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? {
        if let spoken { return spoken }
        let heads = attachment?.model.header.map(\.string) ?? []
        let made = cells().filter { !$0.text.string.isEmpty }.map { cell -> NSAccessibilityElement in
            let e = PressElement()
            let link = links().first { cell.rect.insetBy(dx: -1, dy: -1).contains($0.rect.origin) }?.link
            e.setAccessibilityRole(link == nil ? .staticText : .link)
            let head = cell.row > 0 && heads.indices.contains(cell.column) ? heads[cell.column] : ""
            let words = head.isEmpty ? cell.text.string : head + ": " + cell.text.string
            e.setAccessibilityLabel(words)
            if link == nil { e.setAccessibilityValue(words) }
            e.setAccessibilityParent(self)
            // Flipped here, not in the space the system reads the frame in.
            e.setAccessibilityFrameInParentSpace(NSRect(x: cell.rect.minX, y: bounds.height - cell.rect.maxY, width: cell.rect.width, height: cell.rect.height))
            if let link { e.press = { [weak self] in self?.attachment?.context?.view?.openLink(link, at: 0) } }
            return e
        }
        spoken = made
        return made
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let attachment, let l = layoutInfo, let context = NSGraphicsContext.current?.cgContext else { return }
        let model = attachment.model
        let rows = [model.header] + model.rows
        let tableWidth = l.width
        var y: CGFloat = 0
        for (r, row) in rows.enumerated() where r < l.rowHeights.count {   // a picture taken while the table grows (Rewind) comes before its layout
            let h = l.rowHeights[r]
            var x: CGFloat = 0
            for c in 0..<l.columnWidths.count {
                let w = l.columnWidths[c]
                if c < row.count {
                    let inset = l.insets(c)
                    let rect = CGRect(x: x + inset.left, y: y + attachment.padV,
                                      width: w - inset.left - inset.right, height: h - 2 * attachment.padV)
                    row[c].draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading])
                }
                x += w
            }
            y += h
            if r < rows.count - 1 {
                // A full line under the header, hairlines between rows.
                let color = r == 0 ? NSColor.separatorColor : NSColor.separatorColor.withAlphaComponent(0.5)
                context.setFillColor(color.cgColor)
                context.fill(CGRect(x: 0, y: y - 0.5, width: tableWidth, height: r == 0 ? 1 : 0.5))
            }
        }
    }
}

// MARK: - File chips on user messages

/// The files sent with a user message, above its bubble: one tile per file in the composer chip's look (its picture as
/// Finder draws it, name, size), all of one width so that rows line up as a grid, right-aligned like the bubble. Rows that
/// must wrap share the files evenly (5 in a row of room for 4 make 3 + 2, not 4 + 1).
final class ChipsAttachment: TranscriptAttachment {
    @MainActor let paths: [String]
    @MainActor let context: TranscriptContext
    let names: [String]
    /// Each file's size as Finder writes it, read again when the file changes on disk (refreshSizes).
    private(set) var sizes: [String?]
    let font: NSFont
    let detailFont: NSFont
    /// Rows from the left: files an answer names. The user's own stand at the right, over the pill.
    let leading: Bool
    private var cachedLayout: (CGFloat, [CGRect])?

    @MainActor init(paths: [String], bodySize: CGFloat, context: TranscriptContext, leading: Bool = false) {
        self.leading = leading
        self.paths = paths
        self.context = context
        names = paths.map { ($0 as NSString).lastPathComponent }
        sizes = paths.map { FileThumbnails.sizeText(of: $0) }
        font = .systemFont(ofSize: round(bodySize * 13 / 15))
        detailFont = .systemFont(ofSize: round(bodySize * 11 / 15))
        super.init(data: nil, ofType: nil)
        diagFollow(kind: "chips", context: context, files: paths.count)
    }

    required init?(coder: NSCoder) { fatalError("ChipsAttachment is never archived") }

    /// 1 at the default body size (15 pt); every metric follows the reader's text size.
    var scale: CGFloat { font.pointSize / 13 }
    var chipHeight: CGFloat { ceil(44 * scale) }
    var thumbSide: CGFloat { round(32 * scale) }
    var gap: CGFloat { round(6 * scale) }
    var padL: CGFloat { round(6 * scale) }
    var padR: CGFloat { round(12 * scale) }
    var thumbGap: CGFloat { round(8 * scale) }
    var lineGap: CGFloat { round(1 * scale) }

    /// Chip frames (top-left origin): equal widths, rows right-aligned and filled evenly, fuller rows first.
    func chipFrames(forWidth width: CGFloat) -> [CGRect] {
        if let (w, frames) = cachedLayout, w == width { return frames }
        let n = names.count
        guard n > 0 else { return [] }
        let fixed = padL + thumbSide + thumbGap + padR
        let nameAttrs: [NSAttributedString.Key: Any] = [.font: font]
        let detailAttrs: [NSAttributedString.Key: Any] = [.font: detailFont]
        let widest = zip(names, sizes).map { name, size in
            max(ceil((name as NSString).size(withAttributes: nameAttrs).width),
                ceil(((size ?? "") as NSString).size(withAttributes: detailAttrs).width))
        }.max() ?? 0
        let tile = min(width, fixed + min(widest, 200 * scale)).rounded(.up)
        let cols = max(1, Int((width + gap) / (tile + gap)))
        let rowCount = (n + cols - 1) / cols
        let base = n / rowCount, extra = n % rowCount
        var frames: [CGRect] = []
        frames.reserveCapacity(n)
        for r in 0..<rowCount {
            let count = base + (r < extra ? 1 : 0)
            let total = tile * CGFloat(count) + gap * CGFloat(count - 1)
            var x = leading ? 0 : width - total
            let y = CGFloat(r) * (chipHeight + gap)
            for _ in 0..<count {
                frames.append(CGRect(x: x, y: y, width: tile, height: chipHeight))
                x += tile + gap
            }
        }
        cachedLayout = (width, frames)
        return frames
    }

    override func size(forWidth width: CGFloat) -> CGSize {
        let frames = chipFrames(forWidth: width)
        return CGSize(width: width, height: (frames.map(\.maxY).max() ?? chipHeight))
    }

    @MainActor override func makeView() -> NSView { ChipsView(attachment: self) }

    /// Re-reads the sizes; when a new one changes the tiles' width the paragraph is laid out again. Returns whether
    /// any size text changed.
    @MainActor @discardableResult func refreshSizes() -> Bool {
        let now = paths.map { FileThumbnails.sizeText(of: $0) }
        guard now != sizes else { return false }
        let width = cachedLayout?.0
        let before = width.map { chipFrames(forWidth: $0) }
        sizes = now
        cachedLayout = nil
        if let width, chipFrames(forWidth: width) != before { context.view?.relayout(self) }
        return true
    }
}

@MainActor
final class ChipsView: NSView {
    private weak var attachment: ChipsAttachment?
    /// VoiceOver: each file a button with its name and size, a press opens it.
    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? {
        guard let a = attachment else { return nil }
        return a.chipFrames(forWidth: bounds.width).enumerated().map { i, f in
            let e = PressElement()
            e.setAccessibilityRole(.button)
            e.setAccessibilityLabel([a.names[i], a.sizes[i]].compactMap { $0 }.joined(separator: ", "))
            if missing.contains(i) { e.setAccessibilityEnabled(false) }
            e.setAccessibilityParent(self)
            e.setAccessibilityFrameInParentSpace(NSRect(x: f.minX, y: bounds.height - f.maxY, width: f.width, height: f.height))
            e.press = { [weak self] in
                guard let self, let a = self.attachment else { return }
                self.checkFiles()
                if !self.missing.contains(i) { self.preview(from: i, a) }
            }
            return e
        }
    }

    private var pressed: Int?
    private var thumbnails: [Int: NSImage] = [:]
    private var requestedScale: CGFloat = 0
    /// The version of each file its picture was asked for (FileWatch.swift): a chip whose file changed asks again.
    private var stamps: [Int: FileStamp] = [:]
    /// Chips whose file is gone: drawn faded, name kept, a click does nothing. Checked each time the row is shown
    /// and on a click.
    private var missing: Set<Int> = []

    init(attachment: ChipsAttachment) {
        self.attachment = attachment
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("ChipsView is never archived") }

    override var isFlipped: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        attachment?.diag(window == nil ? "row.detach" : "row.attach")
        watchSelection()
        guard window != nil, let a = attachment else {
            FileWatch.shared.unwatch(self)
            return
        }
        FileWatch.shared.watch(a.paths, by: self) { [weak self] _ in self?.filesChanged() }
        checkFiles()
        // Files changed while the row was off screen.
        if !stamps.isEmpty { filesChanged() }
        requestThumbnails()
    }

    /// A file of the row changed, came back or went: the fade, the size text and the picture of each chip whose file
    /// is not the version its picture was made from.
    private func filesChanged() {
        guard let a = attachment, let window else { return }
        checkFiles()
        if a.refreshSizes() { needsDisplay = true }
        let scale = window.backingScaleFactor
        for (i, path) in a.paths.enumerated() {
            let now = FileStamp.of(path)
            guard let now, now != stamps[i] else { continue }
            request(i, path: path, stamp: now, scale: scale)
        }
    }

    /// Asks for chip `i`'s picture of this version; the picture drawn now stays until the new one comes.
    private func request(_ i: Int, path: String, stamp: FileStamp?, scale: CGFloat) {
        guard let a = attachment else { return }
        stamps[i] = stamp
        if let hit = FileThumbnails.shared.cached(path: path, side: a.thumbSide, scale: scale) {
            thumbnails[i] = hit
            needsDisplay = true
            return
        }
        // Another size of it (a zoom step) stands in until this one comes, and stays if the file is gone.
        if thumbnails[i] == nil { thumbnails[i] = FileThumbnails.shared.anySize(path: path) }
        FileThumbnails.shared.thumbnail(path: path, side: a.thumbSide, scale: scale) { [weak self] image in
            // A picture of a version already replaced is not drawn.
            guard let self, self.stamps[i] == stamp else { return }
            self.thumbnails[i] = image
            self.needsDisplay = true
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateCover()
    }

    // A selection that reaches the row is not painted under the chips as a blue block (right after
    // sending): while one does, the row is opaque in the transcript's own colour. Only then: an always-opaque row
    // composited 2/255 lighter than the page around it in a real window (measured 2026-12-09), a faint block of its own.
    private weak var textView: NSTextView?
    private var selectionObserver: (any NSObjectProtocol)?
    private var covered = false

    private func watchSelection() {
        if let o = selectionObserver { NotificationCenter.default.removeObserver(o); selectionObserver = nil }
        var v = superview
        while let x = v, !(x is NSTextView) { v = x.superview }
        textView = v as? NSTextView
        guard window != nil, let textView else { return }
        selectionObserver = NotificationCenter.default.addObserver(forName: NSTextView.didChangeSelectionNotification,
                                                                   object: textView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateCover() }
        }
        updateCover()
    }

    /// Whether a non-empty selection of the text view covers this row's attachment character.
    var selectionCoversRow: Bool {
        guard let tv = textView, let storage = tv.textStorage, let a = attachment else { return false }
        let ranges = tv.selectedRanges.map(\.rangeValue).filter { $0.length > 0 }
        guard !ranges.isEmpty else { return false }
        var hit = false
        for r in ranges where !hit {
            let clipped = NSIntersectionRange(r, NSRange(location: 0, length: storage.length))
            storage.enumerateAttribute(.attachment, in: clipped) { value, _, stop in
                if (value as AnyObject?) === a { hit = true; stop.pointee = true }
            }
        }
        return hit
    }

    private func updateCover() {
        covered = selectionCoversRow
        let color = enclosingScrollView?.backgroundColor ?? .textBackgroundColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = covered ? color.cgColor : nil
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        requestThumbnails()
    }

    private func checkFiles() {
        guard let a = attachment else { return }
        let now = Set(a.paths.indices.filter { !FileThumbnails.exists(a.paths[$0]) })
        if now != missing { missing = now; needsDisplay = true }
    }

    /// Whether chip `i` is drawn as a file that is gone (the harness reads it).
    func isMissing(_ i: Int) -> Bool { missing.contains(i) }

    /// Asks once per backing scale for every file of the message; each picture arrives on its own.
    private func requestThumbnails() {
        guard let a = attachment, let window, window.backingScaleFactor != requestedScale else { return }
        let scale = window.backingScaleFactor
        requestedScale = scale
        for (i, path) in a.paths.enumerated() { request(i, path: path, stamp: FileStamp.of(path), scale: scale) }
        needsDisplay = true
    }

    /// Whether Quick Look's picture (not the icon) is drawn for chip `i` (the harness reads it).
    func hasThumbnail(_ i: Int) -> Bool { thumbnails[i] != nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let a = attachment, let context = NSGraphicsContext.current?.cgContext else { return }
        let frames = a.chipFrames(forWidth: bounds.width)
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingMiddle
        let nameAttrs: [NSAttributedString.Key: Any] = [.font: a.font, .foregroundColor: NSColor.labelColor, .paragraphStyle: para]
        let detailAttrs: [NSAttributedString.Key: Any] = [.font: a.detailFont, .foregroundColor: NSColor.secondaryLabelColor,
                                                          .paragraphStyle: para]
        let nameHeight = ceil(a.font.ascender - a.font.descender + a.font.leading)
        let detailHeight = ceil(a.detailFont.ascender - a.detailFont.descender + a.detailFont.leading)
        for (i, f) in frames.enumerated() where f.intersects(dirtyRect) {
            let radius = min(f.height / 2, 10 * a.scale)
            context.addPath(CGPath(roundedRect: f, cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.setFillColor((i == pressed ? NSColor.tertiarySystemFill : TranscriptColors.bubble).cgColor)
            context.fillPath()
            context.saveGState()
            if missing.contains(i) { context.setAlpha(0.4) }
            let thumbRect = CGRect(x: f.minX + a.padL, y: f.midY - a.thumbSide / 2, width: a.thumbSide, height: a.thumbSide)
            FileTile.draw(path: a.paths[i], thumbnail: thumbnails[i], in: thumbRect)
            let textX = thumbRect.maxX + a.thumbGap
            let textW = f.maxX - a.padR - textX
            let detail = a.sizes[i]
            let block = nameHeight + (detail == nil ? 0 : a.lineGap + detailHeight)
            let top = f.midY - block / 2
            (a.names[i] as NSString).draw(with: CGRect(x: textX, y: top, width: textW, height: nameHeight),
                                          options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: nameAttrs)
            if let detail {
                (detail as NSString).draw(with: CGRect(x: textX, y: top + nameHeight + a.lineGap, width: textW, height: detailHeight),
                                          options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: detailAttrs)
            }
            context.restoreGState()
        }
    }

    private func chipIndex(at event: NSEvent) -> Int? {
        guard let a = attachment else { return nil }
        let p = convert(event.locationInWindow, from: nil)
        return a.chipFrames(forWidth: bounds.width).firstIndex { $0.contains(p) }
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }

    /// While Quick Look is open its panel is key: the first click here must switch the preview, not only focus the window.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { QuickLook.shared.isOpen }

    private var downAt: NSPoint?

    override func mouseDown(with event: NSEvent) {
        checkFiles()
        pressed = chipIndex(at: event).flatMap { missing.contains($0) ? nil : $0 }
        downAt = event.locationInWindow
        needsDisplay = true
    }

    /// Dragging a chip carries its file out (Finder, the Desktop, Telegram), the chip's picture under the pointer.
    override func mouseDragged(with event: NSEvent) {
        guard let i = pressed, let a = attachment, let start = downAt,
              hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) > 3 else { return }
        pressed = nil
        downAt = nil
        needsDisplay = true
        let f = a.chipFrames(forWidth: bounds.width)[i]
        FileDrag.begin(a.paths[i], from: self, event: event, frame: f, image: snapshot(f))
    }

    /// The chip as drawn, for the drag.
    func snapshot(_ rect: NSRect) -> NSImage {
        let image = NSImage(size: rect.size)
        if let rep = bitmapImageRepForCachingDisplay(in: rect) {
            cacheDisplay(in: rect, to: rep)
            image.addRepresentation(rep)
        }
        return image
    }

    /// A click opens Quick Look on the files still there, from the clicked one; a gone file does nothing.
    override func mouseUp(with event: NSEvent) {
        let hit = chipIndex(at: event)
        let was = pressed
        pressed = nil
        needsDisplay = true
        guard let hit, hit == was, let a = attachment else { return }
        checkFiles()
        guard !missing.contains(hit) else { return }
        preview(from: hit, a)
    }

    private func preview(from i: Int, _ a: ChipsAttachment) {
        let shown = a.paths.indices.filter { !missing.contains($0) }
        a.context.preview(shown.map { a.paths[$0] }, index: shown.firstIndex(of: i) ?? 0)
    }

    /// Finder's file menu for the chip under the pointer; between chips the transcript's own menu.
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let a = attachment, let i = chipIndex(at: event) else { return super.menu(for: event) }
        checkFiles()
        return FileMenu.make(path: a.paths[i], preview: { [weak self, weak a] in
            guard let self, let a else { return }
            self.preview(from: i, a)
        }, save: true)
    }
}

extension ChipsView: NSDraggingSource {
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        FileDrag.operation(context)
    }
}

extension ChipsView: QuickLookSource {
    /// Quick Look zooms out of the clicked chip, not the whole row.
    func quickLookRect(at point: NSPoint) -> NSRect? {
        attachment?.chipFrames(forWidth: bounds.width).first { $0.contains(point) }
    }
}
