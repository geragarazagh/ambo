// The attachment chips above the composer's text, and the quote tokens inside it. A chip is a file by its absolute
// path: its picture as Finder draws it (FileThumbnails.swift), its name and size, × to remove; a click opens Quick Look, a
// right click gives Finder's file menu. Nothing is copied, and thumbnails are made off the main thread, so 50 videos
// take as long as one. The chips sit in one row that scrolls sideways, so any count keeps the composer one row taller.
// A quote token is one character of the text (an attachment): «❝ first words…» in the accent colour, the whole quote
// as its tooltip; it is selected, cut and deleted whole and cannot be edited inside.
import AppKit

private enum Text {
    static let remove = "Remove"
    static let quote = "Quote"
}

/// A tile that Full Keyboard Access reaches: Tab stops on it, Space or Return opens it, Delete takes it off. A click never takes the
/// keyboard out of the field.
class KeyTile: NSView {
    func keyOpen() {}
    func keyRemove() {}
    var keyRadius: CGFloat { 8 }
    override var acceptsFirstResponder: Bool { NSApp.isFullKeyboardAccessEnabled && ![.leftMouseDown, .rightMouseDown].contains(NSApp.currentEvent?.type) }
    override var canBecomeKeyView: Bool { acceptsFirstResponder && !isHiddenOrHasHiddenAncestor }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: keyRadius, yRadius: keyRadius).fill() }
    override func becomeFirstResponder() -> Bool { focusRingType = .exterior; needsDisplay = true; return super.becomeFirstResponder() }
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 49, 76: keyOpen()
        case 51, 117: keyRemove()
        case 48: if event.modifierFlags.contains(.shift) { window?.selectPreviousKeyView(nil) } else { window?.selectNextKeyView(nil) }
        default: super.keyDown(with: event)
        }
    }
}

/// A rounded, quietly filled chip background that follows light and dark.
class ChipBackground: KeyTile {
    override var wantsUpdateLayer: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override func updateLayer() { layer?.backgroundColor = NSColor.quaternaryLabelColor.withAlphaComponent(0.14).cgColor }
}

/// A file's picture in a composer chip, as Finder draws it: Quick Look's once made, the file's icon until then.
final class FileThumbView: NSView {
    let path: String
    private var thumbnail: NSImage?
    /// The version of the file the picture was asked for (FileWatch.swift).
    private var stamp: FileStamp?

    init(path: String, side: CGFloat) {
        self.path = path
        super.init(frame: NSRect(x: 0, y: 0, width: side, height: side))
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        reload()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        reload()
    }

    /// Asks for the picture of the file as it is now (shown, or changed on disk); the one drawn stays until it comes.
    func reload() {
        guard let window else { return }
        let side = max(bounds.width, 1), scale = window.backingScaleFactor
        let now = FileStamp.of(path)
        stamp = now
        if let hit = FileThumbnails.shared.cached(path: path, side: side, scale: scale) { thumbnail = hit; needsDisplay = true; return }
        // Another size of it stands in until this one comes, and stays if the file is gone.
        if thumbnail == nil, let other = FileThumbnails.shared.anySize(path: path) { thumbnail = other; needsDisplay = true }
        FileThumbnails.shared.thumbnail(path: path, side: side, scale: scale) { [weak self] image in
            // A picture of a version already replaced is not drawn.
            guard let self, self.stamp == now else { return }
            self.thumbnail = image
            self.needsDisplay = true
        }
    }

    /// Whether Quick Look's picture (not the icon) is drawn (the harness reads it).
    var hasThumbnail: Bool { thumbnail != nil }

    override func draw(_ dirtyRect: NSRect) {
        FileTile.draw(path: path, thumbnail: thumbnail, in: bounds)
    }
}

final class FileChip: ChipBackground {
    static let height: CGFloat = 44
    static let thumbSide: CGFloat = 32
    let path: String
    let thumb: FileThumbView
    private var lines: NSView?
    private var sizeLabel: NSTextField?
    /// The file is gone: thumbnail and name faded, a click does nothing; checked each time the chip is shown and on
    /// a click (the harness reads it).
    private(set) var isMissing = false
    var onOpen: (() -> Void)?
    var onRemove: (() -> Void)?

    init(path: String) {
        self.path = path
        thumb = FileThumbView(path: path, side: Self.thumbSide)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let name = NSTextField(labelWithString: (path as NSString).lastPathComponent)
        name.font = .systemFont(ofSize: 12)
        name.textColor = .labelColor
        name.lineBreakMode = .byTruncatingMiddle
        name.toolTip = path
        let size = NSTextField(labelWithString: FileThumbnails.sizeText(of: path) ?? "")
        size.font = .systemFont(ofSize: 11)
        size.textColor = .secondaryLabelColor
        let lines = NSStackView(views: [name, size])
        lines.orientation = .vertical
        lines.alignment = .leading
        lines.spacing = 1
        lines.detachesHiddenViews = true
        size.isHidden = size.stringValue.isEmpty
        self.lines = lines
        sizeLabel = size
        let close = NSButton(image: NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: Text.remove) ?? NSImage(),
                             target: nil, action: nil)
        close.isBordered = false
        close.contentTintColor = .tertiaryLabelColor
        close.symbolConfiguration = .init(pointSize: 11, weight: .regular)
        close.target = self
        close.action = #selector(remove)
        close.toolTip = Text.remove
        for v in [thumb, lines, close] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            thumb.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            thumb.centerYAnchor.constraint(equalTo: centerYAnchor),
            thumb.widthAnchor.constraint(equalToConstant: Self.thumbSide), thumb.heightAnchor.constraint(equalToConstant: Self.thumbSide),
            lines.leadingAnchor.constraint(equalTo: thumb.trailingAnchor, constant: 8),
            lines.centerYAnchor.constraint(equalTo: centerYAnchor),
            name.widthAnchor.constraint(lessThanOrEqualToConstant: 170),
            close.leadingAnchor.constraint(equalTo: lines.trailingAnchor, constant: 6),
            close.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            close.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel((path as NSString).lastPathComponent)
        setAccessibilityCustomActions([NSAccessibilityCustomAction(name: Text.remove) { [weak self] in MainActor.assumeIsolated { self?.remove() }; return true }])
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func remove() { onRemove?() }
    override func keyOpen() { if checkFile() { onOpen?() } }
    override func keyRemove() { onRemove?() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { FileWatch.shared.unwatch(self); return }
        FileWatch.shared.watch([path], by: self) { [weak self] _ in self?.fileChanged() }
        checkFile()
        updateSize()
    }

    /// The file changed on disk, came back or went: fade, size and picture follow it.
    private func fileChanged() {
        checkFile()
        updateSize()
        if !isMissing { thumb.reload() }
    }

    private func updateSize() {
        guard let sizeLabel else { return }
        let text = FileThumbnails.sizeText(of: path) ?? ""
        guard text != sizeLabel.stringValue, !(text.isEmpty && isMissing) else { return }
        sizeLabel.stringValue = text
        sizeLabel.isHidden = text.isEmpty
    }

    /// The size shown under the name (the harness reads it).
    var sizeText: String { sizeLabel?.stringValue ?? "" }

    /// Re-reads whether the file is there and fades the chip if not (the × stays as it is).
    @discardableResult func checkFile() -> Bool {
        isMissing = !FileThumbnails.exists(path)
        let alpha: CGFloat = isMissing ? 0.4 : 1
        thumb.alphaValue = alpha
        lines?.alphaValue = alpha
        return !isMissing
    }

    /// While Quick Look is open its panel is key: the first click here must switch the preview, not only focus the window.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { QuickLook.shared.isOpen }
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)), checkFile() { onOpen?() }
    }
    override func mouseDown(with event: NSEvent) {}
    override func accessibilityPerformPress() -> Bool { if checkFile() { onOpen?() }; return true }
    override func menu(for event: NSEvent) -> NSMenu? {
        checkFile()
        return FileMenu.make(path: path, preview: { [weak self] in self?.onOpen?() }, remove: { [weak self] in self?.onRemove?() })
    }
}

/// The chips' scroll view: a mouse wheel (which only scrolls up and down) moves the row sideways, since the row has
/// nothing to scroll vertically; a trackpad's sideways swipe works as it always does.
private final class ChipsScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        guard !event.hasPreciseScrollingDeltas, event.scrollingDeltaX == 0, event.scrollingDeltaY != 0,
              let doc = documentView, doc.frame.width > contentView.bounds.width else { return super.scrollWheel(with: event) }
        var origin = contentView.bounds.origin
        origin.x = min(max(0, origin.x - event.scrollingDeltaY * 10), doc.frame.width - contentView.bounds.width)
        contentView.scroll(to: origin)
        reflectScrolledClipView(contentView)
    }
}

/// A quote of the message as a tile of the chips' row, while a dictation stands in the text's place: the block of the text
/// (QuoteTokenCell) in little, two lines at most, the whole in its tooltip.
final class QuoteChip: NSView {
    let quote: String
    init(_ quote: String) {
        self.quote = quote
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let w = words.boundingRect(with: NSSize(width: 230, height: CGFloat.greatestFiniteMagnitude), options: [.usesLineFragmentOrigin]).width
        NSLayoutConstraint.activate([heightAnchor.constraint(equalToConstant: FileChip.height), widthAnchor.constraint(equalToConstant: w.rounded(.up) + 36)])
        toolTip = quote
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("\(Text.quote): \(quote)")
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    private var words: NSAttributedString {
        NSAttributedString(string: quote.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.joined(separator: "\n"),
                           attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor])
    }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).addClip()
        TranscriptColors.quoteTint.setFill()
        bounds.fill(using: .sourceOver)
        TranscriptColors.quoteAccent.setFill()
        NSRect(x: 0, y: 0, width: TranscriptMetrics.quoteBarWidth, height: bounds.height).fill()
        NSGraphicsContext.restoreGraphicsState()
        if let mark = NSImage(systemSymbolName: "quote.closing", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .bold).applying(.init(paletteColors: [TranscriptColors.quoteAccent]))) {
            mark.draw(in: NSRect(x: bounds.maxX - mark.size.width - 6, y: 6, width: mark.size.width, height: mark.size.height),
                      from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        let room = NSSize(width: bounds.width - 32, height: 32)
        let h = min(room.height, words.boundingRect(with: NSSize(width: room.width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin]).height.rounded(.up))
        words.draw(with: NSRect(x: 12, y: ((bounds.height - h) / 2).rounded(), width: room.width, height: h), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}

/// The row of file chips; hidden when empty. One row at any count: it scrolls sideways, and its overlay scroller
/// runs in a band of its own under the chips, never across them.
final class ChipsBar: NSView {
    /// The band under the chips that the horizontal scroller owns: a small scroller's full width in either style (an
    /// overlay knob grows on hover to fill it), so the knob never crosses a chip (2026-12-08: it ran over their names).
    static let scrollerBand: CGFloat = max(NSScroller.scrollerWidth(for: .small, scrollerStyle: .overlay),
                                           NSScroller.scrollerWidth(for: .small, scrollerStyle: .legacy))
    private(set) var paths: [String] = []
    /// The message's quotes, before the files, while the text they stand in is out of sight (Composer.dictate).
    var quotes: [String] = [] {
        didSet {
            guard quotes != oldValue else { return }
            for v in stack.arrangedSubviews where v is QuoteChip { v.removeFromSuperview() }
            for (i, q) in quotes.enumerated() { stack.insertArrangedSubview(QuoteChip(q), at: i) }
            isHidden = isEmpty
            guard quotes.count > oldValue.count else { return }
            layoutSubtreeIfNeeded()
            // The one just added is in sight.
            if let last = stack.arrangedSubviews.last(where: { $0 is QuoteChip }) { last.scrollToVisible(last.bounds) }
        }
    }
    private var isEmpty: Bool { paths.isEmpty && quotes.isEmpty }
    var onChange: (() -> Void)?
    /// A chip's own × clicked: the composer removes it as an undoable step. Unset, the chip is removed here.
    var onUserRemove: ((String) -> Void)?
    private let scroll: NSScrollView = ChipsScrollView()
    private let stack = NSStackView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .horizontal
        stack.alignment = .top
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        let doc = FlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(stack)
        scroll.documentView = doc
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = false
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.horizontalScroller?.controlSize = .small
        scroll.verticalScrollElasticity = .none
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: FileChip.height + Self.scrollerBand),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor), scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor), scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor), stack.topAnchor.constraint(equalTo: doc.topAnchor),
            doc.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
            doc.heightAnchor.constraint(equalTo: scroll.contentView.heightAnchor),
            doc.widthAnchor.constraint(greaterThanOrEqualTo: scroll.contentView.widthAnchor),
        ])
        isHidden = true
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    /// The chips in order (the harness reads them).
    var chips: [FileChip] { stack.arrangedSubviews.compactMap { $0 as? FileChip } }
    /// The horizontal scroller, when it exists (the harness checks it lies below every chip).
    var scroller: NSScroller? { scroll.horizontalScroller }

    /// Adds files not already there, in order, and scrolls to the last.
    func add(_ new: [String]) {
        let have = Set(paths)
        let fresh = new.filter { !have.contains($0) }
        guard !fresh.isEmpty else { return }
        paths += fresh
        for p in fresh { stack.addArrangedSubview(makeChip(p)) }
        isHidden = false
        layoutSubtreeIfNeeded()
        scroll.documentView?.scroll(NSPoint(x: max(0, stack.frame.maxX - scroll.contentView.bounds.width), y: 0))
        onChange?()
    }

    /// The others off, the row staying where it was scrolled to.
    func keep(only some: [String]) {
        for c in chips where !some.contains(c.path) { c.removeFromSuperview() }
        paths = some
        isHidden = isEmpty
        onChange?()
    }

    func set(_ all: [String]) {
        paths = []
        chips.forEach { $0.removeFromSuperview() }
        isHidden = isEmpty
        add(all)
        if all.isEmpty { onChange?() }
    }

    private func makeChip(_ p: String) -> FileChip {
        let c = FileChip(path: p)
        c.onOpen = { [weak self, weak c] in
            guard let self, let c else { return }
            let shown = self.chips.filter { $0 === c || $0.checkFile() }.map(\.path)
            guard let i = shown.firstIndex(of: c.path) else { return }
            QuickLook.shared.show(shown, at: i)
        }
        c.onRemove = { [weak self, weak c] in
            guard let self, let c else { return }
            if let remove = self.onUserRemove { remove(c.path); return }
            self.paths.removeAll { $0 == c.path }
            c.removeFromSuperview()
            self.isHidden = self.isEmpty
            self.onChange?()
        }
        return c
    }
}

/// A quote placed in the composer's text, kept whole until sending expands it into a Markdown block quote.
final class QuoteToken: NSTextAttachment {
    let quote: String

    @MainActor init(_ quote: String, font: NSFont) {
        self.quote = quote
        super.init(data: nil, ofType: nil)
        let cell = QuoteTokenCell(quote: quote, font: font)
        cell.setAccessibilityLabel("\(Text.quote): \(quote)")
        attachmentCell = cell
    }
    required init?(coder: NSCoder) { fatalError("not used") }
}

/// Draws a quote as the sent message shows it (TranscriptLayout, drawBubbleQuote), on a line of its own as wide as the field:
/// a faint accent block, a bar down its left side, a closing quote mark at its top right, the quoted words in grey, two lines
/// at most (the tooltip has them all). His word 2026-12-19: it must read as a quote, and as the same one, before and after sending.
private final class QuoteTokenCell: NSTextAttachmentCell {
    private let words: NSAttributedString
    private let font_: NSFont
    private let scale: CGFloat
    private static let lines: CGFloat = 2
    /// Air above and below the block, inside the cell: the field's text has no paragraph spacing.
    private var gap: CGFloat { (3 * scale).rounded() }
    private var padV: CGFloat { TranscriptMetrics.bubbleQuotePadV * scale }
    private var lineHeight: CGFloat { (font_.ascender - font_.descender + font_.leading).rounded(.up) }

    @MainActor init(quote: String, font: NSFont) {
        font_ = font
        scale = font.pointSize / Composer.baseTextSize
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byWordWrapping
        // Blank lines of the quote would spend the two lines on nothing.
        let shown = quote.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.joined(separator: "\n")
        words = NSAttributedString(string: shown, attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: p])
        super.init(textCell: "")
    }
    required init(coder: NSCoder) { fatalError("not used") }

    private func textWidth(_ width: CGFloat) -> CGFloat {
        max(width - (TranscriptMetrics.bubbleQuoteTextInset + TranscriptMetrics.bubbleQuoteMarkRoom) * scale, 20)
    }
    private func size(width: CGFloat) -> NSSize {
        let h = words.boundingRect(with: NSSize(width: textWidth(width), height: .greatestFiniteMagnitude),
                                   options: [.usesLineFragmentOrigin, .usesFontLeading]).height.rounded(.up)
        return NSSize(width: width, height: min(h, lineHeight * Self.lines) + 2 * padV + 2 * gap)
    }

    nonisolated override func cellSize() -> NSSize { MainActor.assumeIsolated { size(width: 200) } }
    nonisolated override func cellBaselineOffset() -> NSPoint { .zero }
    /// The whole line, whatever stands before the caret: a word typed before the block goes to the line above it.
    nonisolated override func cellFrame(for textContainer: NSTextContainer, proposedLineFragment lineFrag: NSRect,
                                        glyphPosition position: NSPoint, characterIndex charIndex: Int) -> NSRect {
        let width = max(textContainer.size.width - 2 * textContainer.lineFragmentPadding, 40)
        return MainActor.assumeIsolated { NSRect(origin: .zero, size: size(width: width)) }
    }
    override func wantsToTrackMouse() -> Bool { false }
    override func wantsToTrackMouse(for event: NSEvent, in cellFrame: NSRect, of controlView: NSView?, atCharacterIndex i: Int) -> Bool { false }

    override func draw(withFrame frame: NSRect, in controlView: NSView?) {
        let block = frame.insetBy(dx: 0, dy: gap)
        let radius = TranscriptMetrics.bubbleQuoteRadius * scale
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: block, xRadius: radius, yRadius: radius).addClip()
        TranscriptColors.quoteTint.setFill()
        block.fill(using: .sourceOver)
        TranscriptColors.quoteAccent.setFill()
        NSRect(x: block.minX, y: block.minY, width: TranscriptMetrics.quoteBarWidth * scale, height: block.height).fill()
        NSGraphicsContext.restoreGraphicsState()
        let config = NSImage.SymbolConfiguration(pointSize: (9.5 * scale).rounded(), weight: .bold)
            .applying(.init(paletteColors: [TranscriptColors.quoteAccent]))
        if let mark = NSImage(systemSymbolName: "quote.closing", accessibilityDescription: nil)?.withSymbolConfiguration(config) {
            mark.draw(in: NSRect(x: block.maxX - mark.size.width - 6 * scale, y: block.minY + 5 * scale,
                                 width: mark.size.width, height: mark.size.height),
                      from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        words.draw(with: NSRect(x: block.minX + TranscriptMetrics.bubbleQuoteTextInset * scale, y: block.minY + padV,
                                width: textWidth(block.width), height: block.height - 2 * padV),
                   options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine])
    }
}

final class FlippedView: NSView { override var isFlipped: Bool { true } }
