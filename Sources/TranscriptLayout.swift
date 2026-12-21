import AppKit

// TextKit 2 chrome of the transcript: user pills, code block backgrounds, block quote bars, rules and inline code
// backgrounds are drawn by the layout fragment of their paragraph, so they move, resize and select together with
// the text and never drift the way overlaid views do.

extension NSAttributedString.Key {
    /// `BlockInfo`, set on a whole paragraph (its terminating newline included).
    static let amboBlock = NSAttributedString.Key("ambo.block")
    /// `true` on inline code runs; their rounded background is drawn by the fragment.
    static let amboInlineCode = NSAttributedString.Key("ambo.inlineCode")
    /// The text copied instead of the run's characters (attachments, list markers, code block headers).
    static let amboCopy = NSAttributedString.Key("ambo.copy")
    /// The id of the user's message on its «Not Delivered» line (MarkdownRenderer.notDelivered), found again to take it away.
    static let amboNotDelivered = NSAttributedString.Key("ambo.notDelivered")
}

enum BlockKind: Int, Sendable {
    case text, userBubble, userQuote, code, quote, rule, attachment
}

/// Per-paragraph layout facts the fragment needs. Immutable; a new one is made for every rendered paragraph.
final class BlockInfo: NSObject, Sendable {
    let kind: BlockKind
    /// Leading edge of the block's chrome (code background, first quote bar), in container coordinates.
    let indent: CGFloat
    /// Quote bars, x positions in container coordinates (block quotes may nest).
    let bars: [CGFloat]
    let isFirstInQuote: Bool
    let isLastInQuote: Bool
    /// User pill and quote line: the unwrapped width of the text, used to hug it from the right.
    let naturalWidth: CGFloat
    let hasInlineCode: Bool
    /// Body size / 15: paddings and radii follow the zoom.
    let scale: CGFloat
    /// User pill: it is drawn by the paragraphs of the user's message together (the words and the quotes between them each
    /// a paragraph); these say whether this one opens and closes the pill, and whether it is a quote.
    let opensBubble: Bool
    let closesBubble: Bool
    let isBubbleQuote: Bool

    /// The same facts (not `isEqual`, which stays identity: equal values would merge two paragraphs' runs, and
    /// TranscriptView.updateUserIndents takes one paragraph style per run).
    func sameLayout(as o: BlockInfo) -> Bool {
        kind == o.kind && indent == o.indent && bars == o.bars && isFirstInQuote == o.isFirstInQuote && isLastInQuote == o.isLastInQuote
            && naturalWidth == o.naturalWidth && hasInlineCode == o.hasInlineCode && scale == o.scale
            && opensBubble == o.opensBubble && closesBubble == o.closesBubble && isBubbleQuote == o.isBubbleQuote
    }

    init(kind: BlockKind, indent: CGFloat = 0, bars: [CGFloat] = [], isFirstInQuote: Bool = false,
         isLastInQuote: Bool = false, naturalWidth: CGFloat = 0, hasInlineCode: Bool = false, scale: CGFloat,
         opensBubble: Bool = true, closesBubble: Bool = true, isBubbleQuote: Bool = false) {
        self.opensBubble = opensBubble
        self.closesBubble = closesBubble
        self.isBubbleQuote = isBubbleQuote
        self.kind = kind
        self.indent = indent
        self.bars = bars
        self.isFirstInQuote = isFirstInQuote
        self.isLastInQuote = isLastInQuote
        self.naturalWidth = naturalWidth
        self.hasInlineCode = hasInlineCode
        self.scale = scale
    }
}

/// Paddings shared by the renderer (which reserves the space) and the fragment (which draws into it).
enum TranscriptMetrics {
    static let bubblePadH: CGFloat = 13
    static let bubblePadV: CGFloat = 7.5
    static let bubbleRadius: CGFloat = 18
    static let bubbleMaxFraction: CGFloat = 0.72
    static let codePadH: CGFloat = 14
    /// Above and below the code's lines inside its background (no header row: the control sits on the first line).
    static let codePadV: CGFloat = 10
    static let codeRadius: CGFloat = 10
    static let quoteBarWidth: CGFloat = 3
    static let quoteLineBarGap: CGFloat = 8
    /// A quote inside the user's pill, Telegram's way: a tinted block as wide as the pill's text, a bar the block's full
    /// height on its left (clipped by its rounded corners), a closing quote mark at its top right (the old short bar sat high and fought the pill's rounded corner).
    static let bubbleQuoteTextInset: CGFloat = 12     // block's left edge to the quoted text
    static let bubbleQuoteMarkRoom: CGFloat = 22      // right of the quoted text, for the quote mark
    static let bubbleQuotePadV: CGFloat = 4           // above and below the quoted lines inside the block
    static let bubbleQuoteGap: CGFloat = 6            // between the block and the user's words
    static let bubbleQuoteRadius: CGFloat = 7
}

final class TranscriptLayoutFragment: NSTextLayoutFragment {
    private let info: BlockInfo

    init(textElement: NSTextElement, range: NSTextRange?, info: BlockInfo) {
        self.info = info
        super.init(textElement: textElement, range: range)
    }

    required init?(coder: NSCoder) {
        fatalError("TranscriptLayoutFragment is never archived")
    }

    override var renderingSurfaceBounds: CGRect {
        let base = super.renderingSurfaceBounds
        guard let chrome = chromeRect() else { return base }
        return base.union(chrome.insetBy(dx: -1, dy: -1))
    }

    override func draw(at point: CGPoint, in context: CGContext) {
        context.saveGState()
        context.translateBy(x: point.x, y: point.y)
        drawChrome(in: context)
        if info.hasInlineCode { drawInlineCodeBackgrounds(in: context) }
        context.restoreGState()
        super.draw(at: point, in: context)
    }

    // MARK: - Geometry

    private var containerWidth: CGFloat {
        textLayoutManager?.textContainer?.size.width ?? layoutFragmentFrame.maxX
    }

    /// TextKit 2 places a fragment's frame at its paragraph's indent; chrome positions given in container
    /// coordinates are shifted by this to land in the fragment's own coordinates.
    private var originX: CGFloat { layoutFragmentFrame.minX }

    private func textBounds() -> CGRect? {
        var rect: CGRect?
        for line in textLineFragments {
            let b = line.typographicBounds
            rect = rect.map { $0.union(b) } ?? b
        }
        return rect
    }

    /// Union of the lines' used extents (typographic bounds may span the whole line fragment).
    private func usedTextBounds() -> CGRect? {
        var rect: CGRect?
        for line in textLineFragments {
            let b = line.typographicBounds
            let range = line.characterRange
            var end = range.location + range.length
            let string = line.attributedString.string as NSString
            while end > range.location {
                let c = string.character(at: end - 1)
                if c == 0x0A || c == 0x2028 || c == 0x20 { end -= 1 } else { break }
            }
            let startX = line.locationForCharacter(at: range.location).x
            let endX = line.locationForCharacter(at: end).x
            let used = CGRect(x: b.minX + startX, y: b.minY, width: max(0, endX - startX), height: b.height)
            rect = rect.map { $0.union(used) } ?? used
        }
        return rect
    }

    private func chromeRect() -> CGRect? {
        let s = info.scale
        let ox = originX
        switch info.kind {
        case .userBubble:
            guard let t = usedTextBounds() else { return nil }
            let padH = TranscriptMetrics.bubblePadH * s
            let padV = TranscriptMetrics.bubblePadV * s
            let quotePad = info.isBubbleQuote ? TranscriptMetrics.bubbleQuotePadV * s : 0
            // The pill's text column starts at the paragraph's indent (a quote's text sits further in); its right edge
            // is the column's, where every pill ends, as in Messages.
            let left = (paragraphHeadIndent() - (info.isBubbleQuote ? TranscriptMetrics.bubbleQuoteTextInset * s : 0)) - padH - ox
            let right = info.opensBubble && info.closesBubble && textLineFragments.count == 1 && !info.isBubbleQuote
                ? t.maxX + padH : containerWidth - ox
            // A paragraph that does not open or close the pill meets its neighbours at the fragment's own edges.
            let top = info.opensBubble ? t.minY - padV - quotePad : 0
            let bottom = info.closesBubble ? t.maxY + padV + quotePad : layoutFragmentFrame.height
            return CGRect(x: left, y: top, width: right - left, height: bottom - top)
        case .userQuote:
            guard let t = usedTextBounds() else { return nil }
            let x = t.minX - TranscriptMetrics.quoteLineBarGap * s
            return CGRect(x: x, y: t.minY, width: TranscriptMetrics.quoteBarWidth * s * 0.7, height: t.height)
        case .code:
            guard let t = textBounds() else { return nil }
            let pad = TranscriptMetrics.codePadV * s
            return CGRect(x: info.indent - ox, y: t.minY - pad, width: containerWidth - info.indent, height: t.height + 2 * pad)
        case .quote:
            guard let t = textBounds(), let first = info.bars.first, let last = info.bars.last else { return nil }
            let spacingAbove = info.isFirstInQuote ? 0 : paragraphSpacingBefore()
            return CGRect(x: first - ox, y: t.minY - spacingAbove,
                          width: last - first + TranscriptMetrics.quoteBarWidth * s,
                          height: t.height + spacingAbove)
        case .rule:
            guard let t = textBounds() else { return nil }
            return CGRect(x: info.indent - ox, y: t.midY - 0.5, width: containerWidth - info.indent, height: 1)
        case .text, .attachment:
            return nil
        }
    }

    private func paragraphHeadIndent() -> CGFloat {
        guard let p = textElement as? NSTextParagraph, p.attributedString.length > 0,
              let style = p.attributedString.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        else { return originX }
        return style.headIndent
    }

    private func paragraphSpacingBefore() -> CGFloat {
        guard let p = textElement as? NSTextParagraph, p.attributedString.length > 0,
              let style = p.attributedString.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        else { return 0 }
        return style.paragraphSpacingBefore
    }

    // MARK: - Drawing

    private func drawChrome(in context: CGContext) {
        guard let rect = chromeRect() else { return }
        let s = info.scale
        switch info.kind {
        case .userBubble:
            let whole = info.opensBubble && info.closesBubble
            let radius = whole ? min(TranscriptMetrics.bubbleRadius * s, rect.height / 2) : TranscriptMetrics.bubbleRadius * s
            context.setFillColor(TranscriptColors.bubble.cgColor)
            context.addPath(Self.roundedPath(rect, radius: radius, top: info.opensBubble, bottom: info.closesBubble))
            context.fillPath()
            if info.isBubbleQuote { drawBubbleQuote(pill: rect, in: context) }
        case .userQuote:
            fill(rect, radius: rect.width / 2, color: NSColor.tertiaryLabelColor, in: context)
        case .code:
            fill(rect, radius: TranscriptMetrics.codeRadius * s, color: TranscriptColors.codeBackground, in: context)
        case .quote:
            let w = TranscriptMetrics.quoteBarWidth * s
            for x in info.bars {
                let bar = CGRect(x: x - originX, y: rect.minY, width: w, height: rect.height)
                let top = info.isFirstInQuote, bottom = info.isLastInQuote
                fillBar(bar, roundTop: top, roundBottom: bottom, color: TranscriptColors.quoteBar, in: context)
            }
        case .rule:
            fill(rect, radius: 0, color: NSColor.separatorColor, in: context)
        case .text, .attachment:
            break
        }
    }

    /// A rect with its top and/or bottom corners rounded (flipped coordinates: minY is the top).
    static func roundedPath(_ r: CGRect, radius: CGFloat, top: Bool, bottom: Bool) -> CGPath {
        let path = CGMutablePath()
        let rt = top ? radius : 0, rb = bottom ? radius : 0
        path.move(to: CGPoint(x: r.minX + rt, y: r.minY))
        path.addLine(to: CGPoint(x: r.maxX - rt, y: r.minY))
        if rt > 0 { path.addArc(tangent1End: CGPoint(x: r.maxX, y: r.minY), tangent2End: CGPoint(x: r.maxX, y: r.minY + rt), radius: rt) }
        path.addLine(to: CGPoint(x: r.maxX, y: r.maxY - rb))
        if rb > 0 { path.addArc(tangent1End: CGPoint(x: r.maxX, y: r.maxY), tangent2End: CGPoint(x: r.maxX - rb, y: r.maxY), radius: rb) }
        path.addLine(to: CGPoint(x: r.minX + rb, y: r.maxY))
        if rb > 0 { path.addArc(tangent1End: CGPoint(x: r.minX, y: r.maxY), tangent2End: CGPoint(x: r.minX, y: r.maxY - rb), radius: rb) }
        path.addLine(to: CGPoint(x: r.minX, y: r.minY + rt))
        if rt > 0 { path.addArc(tangent1End: CGPoint(x: r.minX, y: r.minY), tangent2End: CGPoint(x: r.minX + rt, y: r.minY), radius: rt) }
        path.closeSubpath()
        return path
    }

    /// The quote block inside the pill: a tint as wide as the pill's text column, as tall as the quoted lines and
    /// their padding, a bar along its whole left side and a closing quote mark at its top right.
    private func drawBubbleQuote(pill: CGRect, in context: CGContext) {
        guard let t = textBounds() else { return }
        let s = info.scale
        let padH = TranscriptMetrics.bubblePadH * s
        let pad = TranscriptMetrics.bubbleQuotePadV * s
        let block = CGRect(x: pill.minX + padH, y: t.minY - pad, width: pill.width - 2 * padH, height: t.height + 2 * pad)
        let shape = CGPath(roundedRect: block, cornerWidth: TranscriptMetrics.bubbleQuoteRadius * s,
                           cornerHeight: TranscriptMetrics.bubbleQuoteRadius * s, transform: nil)
        context.saveGState()
        context.addPath(shape)
        context.clip()
        context.setFillColor(TranscriptColors.quoteTint.cgColor)
        context.fill(block)
        context.setFillColor(TranscriptColors.quoteAccent.cgColor)
        context.fill(CGRect(x: block.minX, y: block.minY, width: TranscriptMetrics.quoteBarWidth * s, height: block.height))
        context.restoreGState()
        // The mark: SF Symbols' closing quote, in the bar's colour, at the block's top right.
        let size = (9.5 * s).rounded()
        let config = NSImage.SymbolConfiguration(pointSize: size, weight: .bold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [TranscriptColors.quoteAccent]))
        guard let image = NSImage(systemSymbolName: "quote.closing", accessibilityDescription: nil)?.withSymbolConfiguration(config),
              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        let w = image.size.width, h = image.size.height
        let mark = CGRect(x: block.maxX - w - 6 * s, y: block.minY + 5 * s, width: w, height: h)
        // Flipped context: the image is drawn upside down unless flipped back around its own rect.
        context.saveGState()
        context.translateBy(x: mark.minX, y: mark.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        context.restoreGState()
    }

    private func drawInlineCodeBackgrounds(in context: CGContext) {
        let s = info.scale
        for line in textLineFragments {
            let attributed = line.attributedString
            let range = line.characterRange
            let origin = line.typographicBounds.origin
            let baseline = origin.y + line.glyphOrigin.y
            attributed.enumerateAttribute(.amboInlineCode, in: range) { value, r, _ in
                guard value as? Bool == true, r.length > 0 else { return }
                var end = NSMaxRange(r)
                let string = attributed.string as NSString
                while end > r.location, string.character(at: end - 1) == 0x0A { end -= 1 }
                let x0 = line.locationForCharacter(at: r.location).x
                let x1 = line.locationForCharacter(at: end).x
                guard x1 > x0, let font = attributed.attribute(.font, at: r.location, effectiveRange: nil) as? NSFont
                else { return }
                let padX = 3 * s, padY = 1.5 * s
                let rect = CGRect(x: origin.x + x0 - padX, y: baseline - font.ascender - padY,
                                  width: x1 - x0 + 2 * padX, height: font.ascender - font.descender + 2 * padY)
                fill(rect, radius: 4 * s, color: TranscriptColors.inlineCode, in: context)
            }
        }
    }

    private func fill(_ rect: CGRect, radius: CGFloat, color: NSColor, in context: CGContext) {
        context.setFillColor(color.cgColor)
        // CGPath(roundedRect:) asserts on a corner more than half the rect: inline code a sliver wide (a backticked hair
        // space) is narrower than its 4 pt corners twice over.
        let radius = min(radius, rect.width / 2, rect.height / 2)
        if radius > 0 {
            context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.fillPath()
        } else {
            context.fill(rect)
        }
    }

    private func fillBar(_ rect: CGRect, roundTop: Bool, roundBottom: Bool, color: NSColor, in context: CGContext) {
        let r = rect.width / 2
        var body = rect
        context.setFillColor(color.cgColor)
        if roundTop {
            context.fillEllipse(in: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.width))
            body.origin.y += r
            body.size.height -= r
        }
        if roundBottom {
            context.fillEllipse(in: CGRect(x: rect.minX, y: rect.maxY - rect.width, width: rect.width, height: rect.width))
            body.size.height -= r
        }
        if body.height > 0 { context.fill(body) }
    }
}

/// Dynamic system colours only; they resolve against the appearance AppKit sets while the fragment draws.
enum TranscriptColors {
    static var bubble: NSColor { .secondarySystemFill }
    static var codeBackground: NSColor { .quaternarySystemFill }
    static var inlineCode: NSColor { .quaternarySystemFill }
    static var quoteBar: NSColor { .quaternaryLabelColor }
    /// A quote in the user's pill: Telegram's accent bar and mark on a faint tint of the same colour.
    static var quoteAccent: NSColor { .controlAccentColor }
    static var quoteTint: NSColor {
        NSColor(name: nil) { appearance in
            var out = NSColor.controlAccentColor.withAlphaComponent(0.12)
            appearance.performAsCurrentDrawingAppearance {
                if let c = NSColor.controlAccentColor.usingColorSpace(.sRGB) { out = c.withAlphaComponent(0.12) }
            }
            return out
        }
    }
}

/// Hands out the custom fragment only to paragraphs that draw chrome; everything else gets TextKit's own.
final class TranscriptLayoutDelegate: NSObject, NSTextLayoutManagerDelegate {
    func textLayoutManager(_ textLayoutManager: NSTextLayoutManager, textLayoutFragmentFor location: any NSTextLocation,
                           in textElement: NSTextElement) -> NSTextLayoutFragment {
        let range = textElement.elementRange
        if let paragraph = textElement as? NSTextParagraph, paragraph.attributedString.length > 0,
           let info = paragraph.attributedString.attribute(.amboBlock, at: 0, effectiveRange: nil) as? BlockInfo,
           info.kind != .attachment, info.kind != .text || info.hasInlineCode {
            return TranscriptLayoutFragment(textElement: textElement, range: range, info: info)
        }
        return NSTextLayoutFragment(textElement: textElement, range: range)
    }
}
