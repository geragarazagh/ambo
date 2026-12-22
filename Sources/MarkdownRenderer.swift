import AppKit

// Turns Markdown into the transcript's attributed text. Parsing is Foundation's (cmark-gfm behind
// `AttributedString(markdown:)` with full syntax and presentation intents); this file only maps the parsed blocks
// onto paragraphs, attachments and the BlockInfo the layout fragments draw from.

/// Fonts and sizes for one zoom level. Everything scales from the body size.
@MainActor
final class MarkdownStyle {
    let size: CGFloat
    var scale: CGFloat { size / 15 }
    private struct FontKey: Hashable {
        let size: CGFloat, weight: CGFloat, italic: Bool, mono: Bool
    }
    private var cache: [FontKey: NSFont] = [:]

    init(size: CGFloat) {
        self.size = size
    }

    func font(size: CGFloat, weight: NSFont.Weight = .regular, italic: Bool = false, mono: Bool = false) -> NSFont {
        let key = FontKey(size: size, weight: weight.rawValue, italic: italic, mono: mono)
        if let hit = cache[key] { return hit }
        var font = mono ? NSFont.monospacedSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight)
        if italic {
            let descriptor = font.fontDescriptor.withSymbolicTraits(.italic)
            font = NSFont(descriptor: descriptor, size: size) ?? font
        }
        cache[key] = font
        return font
    }

    var body: NSFont { font(size: size) }
    var codeSize: CGFloat { (size * 0.87 * 2).rounded() / 2 }
    var smallSize: CGFloat { (size * 0.87 * 2).rounded() / 2 }
    var tableSize: CGFloat { (size * 0.93 * 2).rounded() / 2 }

    func headingSize(_ level: Int) -> CGFloat {
        switch level {
        case 1: return (size * 1.47).rounded()
        case 2: return (size * 1.27).rounded()
        case 3: return (size * 1.13).rounded()
        default: return size
        }
    }

    func headingWeight(_ level: Int) -> NSFont.Weight { level == 1 ? .bold : .semibold }
}

@MainActor
final class MarkdownRenderer {
    let style: MarkdownStyle
    let context: TranscriptContext
    /// Width of the text container; user pills are placed against its right edge.
    var containerWidth: CGFloat

    /// Attachments of the previous render of the streaming tail, by key; reused so their views stay put.
    var reuse: [String: TranscriptAttachment] = [:]
    private(set) var produced: [String: TranscriptAttachment] = [:]
    /// Copy controls of the open steps' blocks, by step and part, kept across the run's redraws so their views stay.
    var workCopies: [String: CodeCopyAttachment] = [:]
    /// The chat's folder (TranscriptView.folder): a relative image or file path in an answer is one of its files, as a
    /// relative link already was.
    var folder: (() -> String)?

    nonisolated private static let options = AttributedString.MarkdownParsingOptions(
        allowsExtendedAttributes: false, interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible)

    init(style: MarkdownStyle, context: TranscriptContext, containerWidth: CGFloat) {
        self.style = style
        self.context = context
        self.containerWidth = containerWidth
    }

    // MARK: - Flow between blocks

    /// What came before the next paragraph: decides the space above it.
    enum Prev: Equatable {
        case none
        case turn(CGFloat)      // first paragraph of a message: the gap between turns
        case heading
        case text
        case list(item: Int)    // identity of the list item, so its next paragraph stays close
        case code
        case block              // table, image, rule
        case quote(id: Int)
        case user
    }

    // MARK: - Assistant Markdown

    /// Renders block groups (see MarkdownBlocks) one after another into one attributed string of paragraphs.
    func render(groups: [String], firstKey: Int, prev: inout Prev) -> NSMutableAttributedString {
        produced = [:]
        let out = NSMutableAttributedString()
        for (i, group) in groups.enumerated() {
            let paras = parse(group)
            var ordinal = 0
            for para in paras {
                let piece = attributed(para, key: "g\(firstKey + i)/\(ordinal)", prev: &prev)
                ordinal += 1
                Self.appendParagraph(piece, to: out)
            }
        }
        return out
    }

    // MARK: - User message

    /// `stamp`: the send time, inside the pill at its bottom right (MessageTimes, MarkdownBlocks.swift).
    /// `notDelivered`: the message's id when the agent has not had it (ChatController.notDelivered): a line says so under it.
    func renderUser(text: String, attachments: [String], quote: String?, time: String? = nil, stamp: String? = nil,
                    notDelivered: UUID? = nil, prev: inout Prev) -> NSMutableAttributedString {
        let s = style.scale
        let out = NSMutableAttributedString()
        let turnGap: CGFloat
        switch prev {
        case .none: turnGap = 0
        case .turn(let g): turnGap = g
        default: turnGap = style.size * 1.7
        }
        var gap = turnGap

        // The time over the message after a pause (TimeLine), centred as Messages draws it; Copy leaves it out.
        if let time {
            let p = NSMutableParagraphStyle()
            p.alignment = .center
            p.paragraphSpacingBefore = gap
            let line = NSMutableAttributedString(string: time, attributes: [
                .font: style.font(size: style.smallSize), .foregroundColor: NSColor.secondaryLabelColor,
                .paragraphStyle: p, .amboCopy: "",
            ])
            Self.appendParagraph(line, to: out)
            gap = style.size * 0.8
        }

        if let quote, !quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let line = Self.quoteLine(quote)
            let font = style.font(size: style.smallSize)
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.secondaryLabelColor]
            let content = NSMutableAttributedString(string: line, attributes: attrs)
            let natural = ceil(content.size().width) + 2
            let barRoom = (TranscriptMetrics.quoteLineBarGap + 2) * s
            let maxText = containerWidth * TranscriptMetrics.bubbleMaxFraction - 2 * TranscriptMetrics.bubblePadH * s - barRoom
            let width = min(natural, maxText)
            let p = NSMutableParagraphStyle()
            p.headIndent = containerWidth - TranscriptMetrics.bubblePadH * s - width
            p.firstLineHeadIndent = p.headIndent
            p.tailIndent = -TranscriptMetrics.bubblePadH * s
            p.paragraphSpacingBefore = gap
            p.lineBreakMode = .byWordWrapping
            let info = BlockInfo(kind: .userQuote, naturalWidth: natural, scale: s)
            content.addAttributes([.paragraphStyle: p, .amboBlock: info], range: NSRange(location: 0, length: content.length))
            Self.appendParagraph(content, to: out)
            gap = style.size * 0.45
        }

        if !attachments.isEmpty {
            let chips = ChipsAttachment(paths: attachments, bodySize: style.size, context: context)
            let piece = attachmentParagraph(chips, indent: 0, spacingBefore: gap,
                                            copy: attachments.joined(separator: "\n"))
            Self.appendParagraph(piece, to: out)
            gap = style.size * 0.45
        }

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let segments = trimmed.isEmpty ? [] : Self.userSegments(trimmed.utf8.contains(13) ? trimmed.replacingOccurrences(of: "\r\n", with: "\n") : trimmed, font: style.body)
        if !segments.isEmpty {
            let padV = TranscriptMetrics.bubblePadV * s
            let qIn = TranscriptMetrics.bubbleQuoteTextInset * s
            let qOut = TranscriptMetrics.bubbleQuoteMarkRoom * s
            let qPad = TranscriptMetrics.bubbleQuotePadV * s
            let qGap = TranscriptMetrics.bubbleQuoteGap * s
            func measure(_ a: NSAttributedString) -> CGFloat {
                ceil(a.boundingRect(with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude),
                                    options: [.usesLineFragmentOrigin, .usesFontLeading]).width) + 2
            }
            // His send time after the last line, pushed to the pill's right edge by a right tab (Stamp below); an em
            // space before it keeps it off the message's words, and on a last line with no room left both go to a line of their own.
            let stampPiece = stamp.map { Self.stampPiece($0, body: style.body, small: style.smallSize) }
            // One width for the whole pill: the widest of the user's lines and of the quotes with their block's room; the last
            // line with the time after it, so a one-line pill grows just enough to hold it.
            var natural = segments.map { measure($0.text) + ($0.quote ? qIn + qOut : 0) }.max() ?? 0
            if let stampPiece, let last = segments.last {
                let lastLine = (last.text.string as NSString).range(of: "\u{2028}", options: .backwards)
                let tail = lastLine.location == NSNotFound ? last.text
                    : last.text.attributedSubstring(from: NSRange(location: NSMaxRange(lastLine), length: last.text.length - NSMaxRange(lastLine)))
                natural = max(natural, measure(tail) + measure(stampPiece) + (last.quote ? qIn + qOut : 0))
            }
            let indent = Self.bubbleIndent(natural: natural, containerWidth: containerWidth, scale: s)
            for (i, seg) in segments.enumerated() {
                let first = i == 0, last = i == segments.count - 1
                let p = NSMutableParagraphStyle()
                p.headIndent = indent + (seg.quote ? qIn : 0)
                p.firstLineHeadIndent = p.headIndent
                p.tailIndent = -TranscriptMetrics.bubblePadH * s - (seg.quote ? qOut : 0)
                p.lineHeightMultiple = 1.12
                // A quote's block padding lies inside its own paragraph (before and after it), so its fragment draws
                // the whole block; between parts there is a little air.
                let pad: CGFloat = seg.quote ? qPad : 0
                p.paragraphSpacingBefore = (first ? gap + padV : qGap) + pad
                p.paragraphSpacing = (last ? padV : 0) + pad
                let info = BlockInfo(kind: .userBubble, naturalWidth: natural, scale: s, opensBubble: first,
                                     closesBubble: last, isBubbleQuote: seg.quote)
                let content = seg.text
                if last, let stampPiece {
                    p.tabStops = [NSTextTab(textAlignment: .right, location: Self.stampTabLocation(containerWidth: containerWidth, tailIndent: p.tailIndent))]
                    content.append(stampPiece)
                }
                content.addAttributes([.paragraphStyle: p, .amboBlock: info], range: NSRange(location: 0, length: content.length))
                if first {
                    Self.appendParagraph(content, to: out)
                } else {
                    // The break between two parts of one message copies as the blank line that stood there.
                    var attrs = out.attributes(at: out.length - 1, effectiveRange: nil)
                    for key in [NSAttributedString.Key.attachment, .link, .amboInlineCode, .toolTip, .cursor] { attrs.removeValue(forKey: key) }
                    attrs[.amboCopy] = "\n\n"
                    out.append(NSAttributedString(string: "\n", attributes: attrs))
                    out.append(content)
                }
            }
        }
        if let notDelivered, out.length > 0 { out.append(self.notDelivered(notDelivered, after: out)) }
        prev = .user
        // The time line and the break after it copy as nothing, so a copied message starts with its own words.
        if let time, out.length > (time as NSString).length {
            out.addAttribute(.amboCopy, value: "", range: NSRange(location: 0, length: (time as NSString).length + 1))
        }
        return out
    }

    /// «Not Delivered» under the user's message `id`, with the paragraph break before it, to follow `text` (the message's
    /// end): small, in the secondary colour, at the right under the pill as Messages sets the line under a message it could
    /// not deliver, inset by half the pill's side padding so it sits inside its rounded corner. The app's word, not the
    /// conversation's: Copy leaves it out, the break before it too.
    func notDelivered(_ id: UUID, after text: NSAttributedString) -> NSAttributedString {
        let p = NSMutableParagraphStyle()
        p.alignment = .right
        p.tailIndent = -TranscriptMetrics.bubblePadH * style.scale / 2
        p.paragraphSpacingBefore = (style.size * 0.3).rounded()
        let out = NSMutableAttributedString(attributedString: Self.paragraphBreak(after: text))
        out.append(NSAttributedString(string: Self.notDeliveredWords, attributes: [
            .font: style.font(size: style.smallSize), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: p,
            .amboBlock: BlockInfo(kind: .text, scale: style.scale),
        ]))
        out.addAttributes([.amboCopy: "", .amboNotDelivered: id.uuidString], range: NSRange(location: 0, length: out.length))
        return out
    }
    static let notDeliveredWords = "Not Delivered"

    /// The user's text for the pill, cut into parts: runs of the user's own lines and runs of quoting lines (the composer sends each
    /// quote as «> » lines), each part a paragraph of lines joined by line separators. A quote's lines lose the marker
    /// (copied back with it) and take the secondary colour; the blank lines around a quote are dropped (the break
    /// between parts copies as one).
    static func userSegments(_ text: String, font: NSFont) -> [(quote: Bool, text: NSMutableAttributedString)] {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        func isQuote(_ i: Int) -> Bool { i >= 0 && i < lines.count && (lines[i].hasPrefix("> ") || lines[i] == ">") }
        let plain: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor]
        var out: [(quote: Bool, text: NSMutableAttributedString)] = []
        var another = false   // a blank line between two quoting ones: two quotes, not one
        for (i, line) in lines.enumerated() {
            let quote = isQuote(i)
            let blank = line.trimmingCharacters(in: .whitespaces).isEmpty
            if blank, isQuote(i - 1) || isQuote(i + 1) { another = true; continue }
            defer { another = false }
            let piece: NSAttributedString
            if quote {
                var rest = line.dropFirst()
                if rest.hasPrefix(" ") { rest = rest.dropFirst() }
                let shown = NSMutableAttributedString(string: String(rest).isEmpty ? " " : String(rest), attributes: [
                    .font: font, .foregroundColor: NSColor.secondaryLabelColor,
                ])
                shown.addAttribute(.amboCopy, value: "> " + rest, range: NSRange(location: 0, length: shown.length))
                piece = shown
            } else {
                piece = NSAttributedString(string: line, attributes: plain)
            }
            if let last = out.last, last.quote == quote, !(quote && another) {
                last.text.append(NSAttributedString(string: "\u{2028}", attributes: plain))
                last.text.append(piece)
            } else {
                out.append((quote, NSMutableAttributedString(attributedString: piece)))
            }
        }
        return out
    }

    /// The send time as it ends the pill's last line: a widened space, a right tab, the time small and grey; Copy leaves
    /// all of it out.
    static func stampPiece(_ stamp: String, body: NSFont, small: CGFloat) -> NSAttributedString {
        // A plain space widened by kerning to about three quarters of an em: the least room between the last word and
        // the time, and the one place the line may break, so a last line with no room sends the time to a line of its
        // own whole. A word joiner after the tab keeps the tab with the time (measured: without it the tab
        // hung on its line and the time began the next one at the left; an em space glued the last word to the time).
        let out = NSMutableAttributedString(string: " ", attributes: [.font: body, .kern: body.pointSize * 0.5])
        out.append(NSAttributedString(string: "\t\u{2060}" + stamp, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: small, weight: .regular), .foregroundColor: NSColor.secondaryLabelColor,
        ]))
        out.addAttribute(.amboCopy, value: "", range: NSRange(location: 0, length: out.length))
        return out
    }

    /// The right tab stop that puts the time at the line's right end, inside the pill's padding (the paragraph's
    /// tail indent is negative: its distance from the container's right edge).
    static func stampTabLocation(containerWidth: CGFloat, tailIndent: CGFloat) -> CGFloat { containerWidth + tailIndent }

    static func bubbleIndent(natural: CGFloat, containerWidth: CGFloat, scale: CGFloat) -> CGFloat {
        let padH = TranscriptMetrics.bubblePadH * scale
        let maxText = containerWidth * TranscriptMetrics.bubbleMaxFraction - 2 * padH
        return max(padH, containerWidth - padH - min(natural, maxText))
    }

    static func quoteIndent(natural: CGFloat, containerWidth: CGFloat, scale: CGFloat) -> CGFloat {
        let padH = TranscriptMetrics.bubblePadH * scale
        let barRoom = (TranscriptMetrics.quoteLineBarGap + 2) * scale
        let maxText = containerWidth * TranscriptMetrics.bubbleMaxFraction - 2 * padH - barRoom
        return max(padH + barRoom, containerWidth - padH - min(natural, maxText))
    }

    private static func quoteLine(_ quote: String) -> String {
        let flat = quote.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        let limit = 180
        return flat.count > limit ? String(flat.prefix(limit)).trimmingCharacters(in: .whitespaces) + "…" : flat
    }

    // MARK: - Paragraph assembly

    /// Joins a paragraph to the text before it with a newline that carries the previous paragraph's attributes
    /// (TextKit takes a paragraph's style from its characters, the terminator included).
    static func appendParagraph(_ piece: NSAttributedString, to out: NSMutableAttributedString) {
        guard piece.length > 0 else { return }
        if out.length > 0 { out.append(paragraphBreak(after: out)) }
        out.append(piece)
    }

    static func paragraphBreak(after text: NSAttributedString) -> NSAttributedString {
        var attrs = text.attributes(at: text.length - 1, effectiveRange: nil)
        for key in [NSAttributedString.Key.attachment, .link, .amboInlineCode, .amboCopy, .toolTip, .amboWork, .amboWorkToggle,
                    .cursor] {
            attrs.removeValue(forKey: key)
        }
        return NSAttributedString(string: "\n", attributes: attrs)
    }

    /// `copy` is the text copied for this attachment: a String, or an object that makes it on demand
    /// (CopyTextProviding), so that costly copy text is only built when someone copies.
    private func attachmentParagraph(_ attachment: TranscriptAttachment, indent: CGFloat, spacingBefore: CGFloat,
                                     copy: Any) -> NSMutableAttributedString {
        let p = NSMutableParagraphStyle()
        p.firstLineHeadIndent = indent
        p.headIndent = indent
        p.paragraphSpacingBefore = spacingBefore
        // A tiny font keeps the line exactly as tall as the attachment (no descent below it).
        let attrs: [NSAttributedString.Key: Any] = [
            .attachment: attachment, .font: NSFont.systemFont(ofSize: 1), .paragraphStyle: p,
            .amboBlock: BlockInfo(kind: .attachment, indent: indent, scale: style.scale), .amboCopy: copy,
        ]
        return NSMutableAttributedString(string: "\u{FFFC}", attributes: attrs)
    }

    /// The attachment the previous render made at the same place, when `same` accepts it (a picture only of the same
    /// file and version), else a new one.
    private func reused<T: TranscriptAttachment>(_ key: String, as type: T.Type, same: (T) -> Bool = { _ in true },
                                                 make: () -> T) -> T {
        let attachment = (reuse[key] as? T).flatMap { same($0) ? $0 : nil } ?? make()
        produced[key] = attachment
        return attachment
    }

    // MARK: - Parsed blocks

    private enum Wrap {
        case list(ordered: Bool)
        case quote(id: Int)
    }

    private struct Para {
        enum Kind {
            case text(heading: Int)
            case code(language: String)
            case table
            case image(path: String, alt: String, size: CGSize, stamp: FileStamp?, gallery: Int)
            case file(path: String, title: String, shown: ShownFile?, stamp: FileStamp?, gallery: Int)   // TranscriptFiles.swift; not shown: gone
            case rule
        }
        var kind: Kind
        var content = NSMutableAttributedString()
        // nosemgrep (an empty text buffer, not a secret)
        var code = ""
        var tableHeader: [NSMutableAttributedString] = []
        var tableRows: [[NSMutableAttributedString]] = []
        var tableAlignments: [NSTextAlignment] = []
        var wraps: [Wrap] = []
        var marker: (ordered: Bool, ordinal: Int, depth: Int)?
        var listItem: Int?
        var hasInlineCode = false
        var isFirstInQuote = false
        var isLastInQuote = false

        var quoteID: Int? {
            for w in wraps { if case .quote(let id) = w { return id } }
            return nil
        }
    }

    /// One run of the parsed text with what is read of it. Taken out of the AttributedString beside its parsing, on all cores: asked
    /// for run by run on the main thread they were a quarter of a long chat's loading.
    struct Run: Sendable {
        let text: String
        let presentationIntent: PresentationIntent?
        let inlinePresentationIntent: InlinePresentationIntent?
        let link: URL?
        let imageURL: URL?
    }

    nonisolated static func parseMarkdown(_ markdown: String) -> [Run]? {
        guard let parsed = try? AttributedString(markdown: markdown, options: options) else { return nil }
        return parsed.runs.map { r in
            Run(text: String(parsed.characters[r.range]), presentationIntent: r.presentationIntent,
                inlinePresentationIntent: r.inlinePresentationIntent, link: r.link, imageURL: r.imageURL)
        }
    }

    /// Parses many groups at once on all cores (the parser is pure Foundation and its result is Sendable);
    /// conversion to attributed paragraphs then runs on the main thread.
    nonisolated static func parseConcurrently(_ groups: [String]) -> [[Run]?] {
        var results = [[Run]?](repeating: nil, count: groups.count)
        // Written through the buffer, not the array: each index has one writer, but every write through `results[i]` also
        // touches the array's own reference count, which ThreadSanitizer caught as a race (2026-12-19).
        results.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let slots = buffer
            DispatchQueue.concurrentPerform(iterations: groups.count) { i in slots[i] = parseMarkdown(groups[i]) }
        }
        return results
    }

    /// Parsed groups handed in by `load`, consumed in order by `parse`.
    var preparsed: [[Run]?] = []
    private var preparsedIndex = 0

    func usePreparsed(_ items: [[Run]?]) {
        preparsed = items
        preparsedIndex = 0
    }

    /// Renders text that is not in the preparsed queue (an open thinking piece in the middle of `load`), leaving
    /// the queue where it was for the messages after it.
    func renderOutsideQueue(groups: [String], prev: inout Prev) -> NSMutableAttributedString {
        let saved = (preparsed, preparsedIndex)
        preparsed = []
        preparsedIndex = 0
        defer { (preparsed, preparsedIndex) = saved }
        return render(groups: groups, firstKey: 0, prev: &prev)
    }

    private func parse(_ markdown: String) -> [Para] {
        let parsedOrNil: [Run]?
        if preparsedIndex < preparsed.count {
            parsedOrNil = preparsed[preparsedIndex]
            preparsedIndex += 1
        } else {
            parsedOrNil = Self.parseMarkdown(markdown)
        }
        guard let parsed = parsedOrNil else {
            let p = Para(kind: .text(heading: 0))
            p.content.append(NSAttributedString(string: markdown, attributes: [.font: style.body, .foregroundColor: NSColor.labelColor]))
            return [p]
        }
        var paras: [Para] = []
        var currentBlock: Int?
        var currentTable: Int?
        var seenItems = Set<Int>()
        var galleryPaths: [String] = []

        for run in parsed {
            let comps = run.presentationIntent?.components ?? []
            let text = run.text

            // Tables collect their cells into one paragraph.
            if let tableComp = comps.first(where: { if case .table = $0.kind { return true } else { return false } }) {
                if currentTable != tableComp.identity {
                    currentTable = tableComp.identity
                    currentBlock = nil
                    var p = Para(kind: .table)
                    p.wraps = wraps(from: comps)
                    if let item = innermostListItem(comps) {
                        p.listItem = item.identity
                        if seenItems.insert(item.identity).inserted {
                            paras.append(Para(kind: .text(heading: 0), wraps: p.wraps, marker: (item.ordered, item.ordinal, item.depth), listItem: p.listItem))
                        }
                    }
                    if case .table(let columns) = tableComp.kind {
                        p.tableAlignments = columns.map {
                            switch $0.alignment {
                            case .center: return .center
                            case .right: return .right
                            default: return .natural
                            }
                        }
                    }
                    paras.append(p)
                }
                var row: Int?
                var column = 0
                for c in comps {
                    switch c.kind {
                    case .tableCell(let index): column = index
                    case .tableHeaderRow: row = -1
                    case .tableRow(let index): row = index
                    default: break
                    }
                }
                guard let row, var p = paras.popLast() else { continue }
                let cellFont = row < 0 ? style.font(size: style.tableSize, weight: .semibold) : style.font(size: style.tableSize)
                let piece = inline(text, run: run, base: cellFont, color: .labelColor, para: &p)
                if row < 0 {
                    while p.tableHeader.count <= column { p.tableHeader.append(NSMutableAttributedString()) }
                    p.tableHeader[column].append(piece)
                } else {
                    while p.tableRows.count < row { p.tableRows.append([]) }
                    while p.tableRows[row - 1].count <= column { p.tableRows[row - 1].append(NSMutableAttributedString()) }
                    p.tableRows[row - 1][column].append(piece)
                }
                paras.append(p)
                continue
            }
            currentTable = nil

            let inner = comps.first
            let id = inner?.identity ?? -1
            if id != currentBlock {
                currentBlock = id
                var p: Para
                switch inner?.kind {
                case .codeBlock(let language): p = Para(kind: .code(language: language ?? ""))
                case .thematicBreak: p = Para(kind: .rule)
                case .header(let level): p = Para(kind: .text(heading: level))
                default: p = Para(kind: .text(heading: 0))
                }
                p.wraps = wraps(from: comps)
                if let item = innermostListItem(comps) {
                    p.listItem = item.identity
                    if !seenItems.contains(item.identity) {
                        seenItems.insert(item.identity)
                        if case .text = p.kind {
                            p.marker = (item.ordered, item.ordinal, item.depth)
                        } else {
                            // An item that begins with code: its number stands on a line of its own over the block.
                            paras.append(Para(kind: .text(heading: 0), wraps: p.wraps, marker: (item.ordered, item.ordinal, item.depth), listItem: p.listItem))
                        }
                    }
                }
                paras.append(p)
            }
            guard var p = paras.popLast() else { continue }
            switch p.kind {
            case .code:
                p.code += text
                paras.append(p)
            case .rule:
                paras.append(p)
            case .text:
                // The stamp before the size: a change between the two then shows as a newer stamp, which re-reads the size.
                if let url = run.imageURL, let path = localPath(url), case let stamp = FileStamp.of(path),
                   let size = ImageInfo.pointSize(ofImageAt: path) {
                    let continuation = Para(kind: p.kind, wraps: p.wraps, listItem: p.listItem)
                    if p.content.length > 0 || p.marker != nil { paras.append(p) }
                    var image = Para(kind: .image(path: path, alt: text, size: size, stamp: stamp, gallery: galleryPaths.count))
                    image.wraps = p.wraps
                    image.listItem = p.listItem
                    galleryPaths.append(path)
                    paras.append(image)
                    paras.append(continuation)
                } else if let url = run.imageURL, let path = localPath(url), case let stamp = FileStamp.of(path),
                          case let shown = ShownFile.of(path, stamp), shown != nil || stamp == nil {
                    let continuation = Para(kind: p.kind, wraps: p.wraps, listItem: p.listItem)
                    if p.content.length > 0 || p.marker != nil { paras.append(p) }
                    paras.append(Para(kind: .file(path: path, title: text, shown: shown, stamp: stamp, gallery: galleryPaths.count),
                                      wraps: p.wraps, listItem: p.listItem))
                    if shown != nil { galleryPaths.append(path) }
                    paras.append(continuation)
                } else {
                    let base = textFont(for: p)
                    let color: NSColor = p.quoteID != nil ? .secondaryLabelColor : .labelColor
                    p.content.append(inline(text, run: run, base: base, color: color, para: &p))
                    paras.append(p)
                }
            case .table, .image, .file:
                paras.append(p)
            }
        }

        // Drop empty text paragraphs left by images; mark the ends of block quotes for their bars.
        var afterFile = false
        paras.removeAll { p in
            // The space between two files written on one line.
            let blank = afterFile && p.content.string.allSatisfy(\.isWhitespace) && p.marker == nil
            switch p.kind {
            case .image, .file: afterFile = true; return false
            case .text where blank: return true
            default: afterFile = false
            }
            // A numbered item that begins with a file keeps its number: the person answers by it.
            if case .text = p.kind { return p.content.length == 0 && p.marker?.ordered != true }
            return false
        }
        for i in paras.indices {
            guard let q = paras[i].quoteID else { continue }
            paras[i].isFirstInQuote = i == 0 || paras[i - 1].quoteID != q
            paras[i].isLastInQuote = i == paras.count - 1 || paras[i + 1].quoteID != q
        }
        // Images of one group open in Quick Look together, in order.
        lastGallery = galleryPaths
        return paras
    }

    private var lastGallery: [String] = []

    private func wraps(from comps: [PresentationIntent.IntentType]) -> [Wrap] {
        var result: [Wrap] = []
        var ordered = false
        for c in comps.reversed() {
            switch c.kind {
            case .orderedList: ordered = true
            case .unorderedList: ordered = false
            case .listItem: result.append(.list(ordered: ordered))
            case .blockQuote: result.append(.quote(id: c.identity))
            default: break
            }
        }
        return result
    }

    private func innermostListItem(_ comps: [PresentationIntent.IntentType]) -> (identity: Int, ordinal: Int, ordered: Bool, depth: Int)? {
        guard let index = comps.firstIndex(where: { if case .listItem = $0.kind { return true } else { return false } }),
              case .listItem(let ordinal) = comps[index].kind else { return nil }
        var ordered = false
        if index + 1 < comps.count, case .orderedList = comps[index + 1].kind { ordered = true }
        let depth = comps.filter { if case .listItem = $0.kind { return true } else { return false } }.count
        return (comps[index].identity, ordinal, ordered, depth)
    }

    private func localPath(_ url: URL) -> String? {
        if url.isFileURL { return url.path }
        guard url.scheme == nil else { return nil }
        let raw = url.relativeString.removingPercentEncoding ?? url.relativeString
        if raw.hasPrefix("/") { return raw }
        if raw.hasPrefix("~/") { return (raw as NSString).expandingTildeInPath }
        guard !raw.isEmpty, !raw.hasPrefix("#"), let base = folder?(), !base.isEmpty else { return nil }
        // Only a file that is there: a relative name with nothing behind it in the folder stays the text it was, not a
        // missing-file chip (an absolute path is a file's for certain, and shows gone when it is).
        let path = ((base as NSString).appendingPathComponent(raw) as NSString).standardizingPath
        return FileManager.default.fileExists(atPath: path) ? path : nil
    }

    private func textFont(for p: Para) -> NSFont {
        if case .text(let level) = p.kind, level > 0 {
            return style.font(size: style.headingSize(level), weight: style.headingWeight(level))
        }
        return style.body
    }

    private func inline(_ text: String, run: Run, base: NSFont, color: NSColor,
                        para: inout Para) -> NSAttributedString {
        let intent = run.inlinePresentationIntent ?? []
        var string = text
        if intent.contains(.lineBreak) { string = "\u{2028}" }
        if intent.contains(.softBreak) { string = " " }
        // The one tag models write in a table's cell, where Markdown has no line break of its own.
        if intent.contains(.inlineHTML), string.wholeMatch(of: /<br\s*\/?>/.ignoresCase()) != nil { string = "\u{2028}" }
        let bold = intent.contains(.stronglyEmphasized)
        let italic = intent.contains(.emphasized)
        let code = intent.contains(.code)
        var weight: NSFont.Weight = base.fontDescriptor.symbolicTraits.contains(.bold) ? .semibold : .regular
        if case .text(let level) = para.kind, level > 0 { weight = style.headingWeight(level) }
        if bold { weight = weight == .regular ? .semibold : .bold }
        let size = code ? (base.pointSize * 0.88 * 2).rounded() / 2 : base.pointSize
        let font = style.font(size: size, weight: code ? (bold ? .semibold : .regular) : weight, italic: italic && !code, mono: code)
        var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        if code {
            attrs[.amboInlineCode] = true
            para.hasInlineCode = true
        }
        if intent.contains(.strikethrough) { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if let link = run.link { attrs[.link] = link; attrs[.toolTip] = link.absoluteString }
        let result = NSMutableAttributedString(string: string, attributes: attrs)
        if run.link == nil, !code, Self.mayContainURL(string) {
            Self.detectLinks(in: result)
        }
        return result
    }

    /// Byte scan for "http" or "www." before the (costly) data detector runs.
    private static func mayContainURL(_ s: String) -> Bool {
        var previous: [UInt8] = [0, 0, 0]
        for b in s.utf8 {
            if (previous[0], previous[1], previous[2], b) == (104, 116, 116, 112) { return true }   // http
            if (previous[0], previous[1], previous[2], b) == (119, 119, 119, 46) { return true }    // www.
            previous[0] = previous[1]; previous[1] = previous[2]; previous[2] = b
        }
        return false
    }

    /// "\n" → U+2028 (a line break inside one paragraph), on UTF-8 bytes.
    static func lineSeparated(_ s: String) -> String {
        guard s.utf8.contains(10) else { return s }
        return s.utf8.split(separator: 10, omittingEmptySubsequences: false).map { Substring($0) }.joined(separator: "\u{2028}")
    }

    private static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    private static func detectLinks(in text: NSMutableAttributedString) {
        guard let detector = linkDetector else { return }
        let range = NSRange(location: 0, length: text.length)
        for match in detector.matches(in: text.string, range: range) {
            if let url = match.url { text.addAttribute(.link, value: url, range: match.range) }
        }
    }

    // MARK: - Para → attributed paragraph

    private func spacing(prev: Prev, for p: Para) -> CGFloat {
        let s = style.size
        let isList = p.listItem != nil
        let before: CGFloat
        switch p.kind {
        case .text(let level) where level > 0: before = level == 1 ? s * 1.5 : (level == 2 ? s * 1.35 : s * 1.15)
        case .code, .table, .image, .file, .rule: before = s * 0.85
        default: before = isList ? s * 0.6 : s * 0.75
        }
        switch prev {
        case .none: return 0
        case .turn(let gap): return gap
        case .user: return s * 1.3
        case .heading:
            switch p.kind {
            case .code, .table, .image, .file: return s * 0.6
            default: return s * 0.4
            }
        case .list:
            if p.listItem != nil { return s * 0.3 }
            return max(s * 0.75, before)
        // The block's padding below lies inside its background: the gap under it is the gap above it.
        case .code: return max(s * 0.85, before)
        case .block: return max(s * 0.85, before)
        case .quote(let id):
            if p.quoteID == id { return s * 0.35 }
            return max(s * 0.75, before)
        case .text:
            if isList { return s * 0.6 }
            return before
        }
    }

    /// The gap between a numbered item's number and its text.
    private var orderedGap: CGFloat { (style.size * 0.4).rounded() }
    private var orderedFont: NSFont { NSFont.monospacedDigitSystemFont(ofSize: style.size, weight: .regular) }

    /// A numbered list's step: room for a two-digit number («10.», digits of one width so the dots stand in a column) and
    /// the gap before the text. It was the bullets' 1.55 em, which «10.» fills to the last point: from the tenth item on
    /// the text stood against its number (a twenty-item answer).
    private var orderedStep: CGFloat {
        ceil(("00." as NSString).size(withAttributes: [.font: orderedFont]).width) + orderedGap
    }

    private func indents(for p: Para) -> (text: CGFloat, marker: CGFloat, bars: [CGFloat]) {
        let listStep = (style.size * 1.55).rounded()
        let quoteStep = (style.size * 1.05).rounded()
        var x: CGFloat = 0
        var bars: [CGFloat] = []
        var last: CGFloat = listStep
        for w in p.wraps {
            switch w {
            case .quote:
                bars.append(x)
                x += quoteStep
            case .list(let ordered):
                last = ordered ? max(listStep, orderedStep) : listStep
                x += last
            }
        }
        return (x, x - last, bars)
    }

    private func attributed(_ p: Para, key: String, prev: inout Prev) -> NSAttributedString {
        let s = style.scale
        let space = spacing(prev: prev, for: p)
        let (x, markerX, bars) = indents(for: p)
        let result: NSMutableAttributedString

        switch p.kind {
        case .text(let level):
            let para = NSMutableParagraphStyle()
            para.firstLineHeadIndent = x
            para.headIndent = x
            para.paragraphSpacingBefore = space
            para.lineHeightMultiple = level > 0 ? 1.05 : 1.17
            result = NSMutableAttributedString()
            if let m = p.marker {
                para.tabStops = []
                para.defaultTabInterval = 0
                let markerFont: NSFont
                let markerString: String
                let markerColor: NSColor
                if m.ordered {
                    markerFont = orderedFont
                    markerString = "\t\(m.ordinal).\t"
                    markerColor = .labelColor
                    para.firstLineHeadIndent = markerX
                    // A number of three digits or more is wider than the step: its first line's text starts after it,
                    // the lines under it stay in the list's column.
                    let wide = ceil(("\(m.ordinal)." as NSString).size(withAttributes: [.font: markerFont]).width) + orderedGap
                    let textX = max(x, markerX + wide)
                    para.tabStops = [NSTextTab(textAlignment: .right, location: textX - orderedGap),
                                     NSTextTab(textAlignment: .left, location: textX)]
                } else {
                    markerFont = style.body
                    markerString = m.depth % 2 == 1 ? "•\t" : "◦\t"
                    markerColor = .secondaryLabelColor
                    para.firstLineHeadIndent = markerX + (style.size * 0.15).rounded()
                    para.tabStops = [NSTextTab(textAlignment: .left, location: x)]
                }
                let copy = String(repeating: "  ", count: max(0, m.depth - 1)) + (m.ordered ? "\(m.ordinal). " : "• ")
                result.append(NSAttributedString(string: markerString, attributes: [
                    .font: markerFont, .foregroundColor: markerColor, .amboCopy: copy,
                ]))
            }
            result.append(p.content)
            let kind: BlockKind = bars.isEmpty ? .text : .quote
            let info = BlockInfo(kind: kind, indent: x, bars: bars, isFirstInQuote: p.isFirstInQuote,
                                 isLastInQuote: p.isLastInQuote, hasInlineCode: p.hasInlineCode, scale: s)
            result.addAttributes([.paragraphStyle: para, .amboBlock: info], range: NSRange(location: 0, length: result.length))
            if level > 0 { prev = .heading }
            else if let q = p.quoteID { prev = .quote(id: q) }
            else if let item = p.listItem { prev = .list(item: item) }
            else { prev = .text }

        case .code(let language):
            var code = p.code
            while code.hasSuffix("\n") { code.removeLast() }
            let copy = reused(key, as: CodeCopyAttachment.self) {
                CodeCopyAttachment(language: language, code: code, font: style.font(size: style.codeSize, mono: true), context: context)
            }
            if copy.language != language { copy.language = language }
            copy.code = code
            result = codeParagraph(code, copy: copy, indent: x, spacingBefore: space)
            prev = .code

        case .table:
            let model = TableModel(header: alignedRow(p.tableHeader, p.tableAlignments),
                                   rows: p.tableRows.map { alignedRow($0, p.tableAlignments) })
            let table = reused(key, as: TableAttachment.self) { TableAttachment(model: model, bodySize: style.size, context: context) }
            table.update(model: model)
            result = attachmentParagraph(table, indent: x, spacingBefore: space, copy: table)
            prev = .block

        case .image(let path, let alt, let size, let stamp, let index):
            let gallery = lastGallery
            let image = reused(key, as: ImageAttachment.self, same: { $0.path == path && $0.stamp == stamp }) {
                ImageAttachment(path: path, naturalSize: size, stamp: stamp, maxHeight: (style.size * 38).rounded(),
                                gallery: gallery.isEmpty ? [path] : gallery, index: gallery.isEmpty ? 0 : index, context: context, alt: alt)
            }
            // Kept from an earlier flush, it knew only the pictures there were then: ← → in Quick Look had nowhere to go.
            if !gallery.isEmpty { image.gallery = gallery; image.index = index }
            result = attachmentParagraph(image, indent: x, spacingBefore: space, copy: "![\(alt)](\(path))")
            prev = .block

        case .file(let path, let title, let shown, let stamp, let index):
            let gallery = lastGallery.isEmpty ? [path] : lastGallery
            let row: TranscriptAttachment
            switch shown?.kind {
            case .audio:
                row = reused(key, as: AudioAttachment.self, same: { $0.path == path && $0.stamp == stamp }) {
                    AudioAttachment(path: path, title: title, stamp: stamp, context: context)
                }
            case nil, .other:
                // No picture of it (an archive, a folder) or gone: the chip the user's own files have.
                row = reused(key, as: ChipsAttachment.self, same: { $0.paths == [path] }) {
                    ChipsAttachment(paths: [path], bodySize: style.size, context: context, leading: true)
                }
            default:
                row = reused(key, as: FileAttachment.self, same: { $0.path == path && $0.stamp == stamp }) {
                    FileAttachment(path: path, title: title, shown: shown!, stamp: stamp, gallery: gallery,
                                   index: min(index, gallery.count - 1), style: style, context: context)
                }
                if let f = row as? FileAttachment { f.gallery = gallery; f.index = min(index, gallery.count - 1) }
            }
            result = attachmentParagraph(row, indent: x, spacingBefore: space, copy: "![\(title)](\(path))")
            prev = .block

        case .rule:
            let para = NSMutableParagraphStyle()
            para.firstLineHeadIndent = x
            para.headIndent = x
            para.paragraphSpacingBefore = space
            para.minimumLineHeight = style.size
            para.maximumLineHeight = style.size
            let info = BlockInfo(kind: .rule, indent: x, scale: s)
            result = NSMutableAttributedString(string: "\u{00A0}", attributes: [
                .font: style.body, .paragraphStyle: para, .amboBlock: info, .amboCopy: "---",
            ])
            prev = .block
        }
        return result
    }

    /// A code block: monospaced lines on the block background (drawn by the fragment, codePadV above and below), the
    /// copy control at the end of the first line. Used by answers and by the open steps of work (TranscriptWork).
    func codeParagraph(_ code: String, copy: CodeCopyAttachment, indent x: CGFloat, spacingBefore: CGFloat) -> NSMutableAttributedString {
        let s = style.scale
        let body = code.isEmpty ? " " : code.utf8.contains(13) ? code.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n") : code
        let font = style.font(size: style.codeSize, mono: true)
        let para = NSMutableParagraphStyle()
        let padH = TranscriptMetrics.codePadH * s
        para.firstLineHeadIndent = x + padH
        para.headIndent = x + padH
        para.tailIndent = -padH
        para.paragraphSpacingBefore = spacingBefore + TranscriptMetrics.codePadV * s
        para.paragraphSpacing = TranscriptMetrics.codePadV * s
        para.lineHeightMultiple = 1.12
        let info = BlockInfo(kind: .code, indent: x, scale: s)
        let base: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor,
                                                    .paragraphStyle: para, .amboBlock: info]
        // Literal tabs would run to the control's tab stop: shown as four spaces, each four copied back as the tab it
        // stands for (a selection, Quote or a drag gave spaces; the Copy button keeps the code as it is anyway).
        var tabs: [NSRange] = []
        var shown = body
        if body.utf8.contains(9) {
            var at = 0
            for u in body.utf16 {
                if u == 9 { tabs.append(NSRange(location: at, length: 4)); at += 4 } else { at += 1 }
            }
            // Literally: the default search takes a tab with a combining mark after it for another character and leaves it,
            // so the ranges counted above ran past the end and the chat raised an exception at every opening.
            shown = body.replacingOccurrences(of: "\t", with: "    ", options: .literal)
        }
        let lines = Self.lineSeparated(shown) as NSString
        let firstEnd = lines.range(of: "\u{2028}").location
        let split = firstEnd == NSNotFound ? lines.length : firstEnd
        let first = lines.substring(to: split)
        // The control right-aligned at the text's right edge by a right tab stop (kept in step with the column:
        // TranscriptView.updateUserIndents).
        para.tabStops = [NSTextTab(textAlignment: .right, location: Self.codeTabLocation(containerWidth: containerWidth, scale: s))]
        para.defaultTabInterval = 0
        var control = base
        control[.amboCopy] = ""
        let tab = NSAttributedString(string: "\t", attributes: control)
        control[.attachment] = copy
        let attachment = NSAttributedString(string: "\u{FFFC}", attributes: control)
        let available = containerWidth - x - 2 * padH
        let firstWidth = ceil((first as NSString).size(withAttributes: [.font: font]).width)
        let result = NSMutableAttributedString()
        if firstWidth + style.size + copy.width <= available {
            result.append(NSAttributedString(string: first, attributes: base))
            result.append(tab)
            result.append(attachment)
            result.append(NSAttributedString(string: lines.substring(from: split), attributes: base))
            for (n, r) in tabs.enumerated() {
                result.addAttribute(.amboCopy, value: CodeTab(n), range: NSRange(location: r.location + (r.location < split ? 0 : 2), length: r.length))
            }
        } else {
            result.append(tab)
            result.append(attachment)
            var separator = base
            separator[.amboCopy] = ""
            result.append(NSAttributedString(string: "\u{2028}", attributes: separator))
            result.append(NSAttributedString(string: lines as String, attributes: base))
            for (n, r) in tabs.enumerated() { result.addAttribute(.amboCopy, value: CodeTab(n), range: NSRange(location: r.location + 3, length: r.length)) }
        }
        return result
    }

    /// Where a code block's text ends on the right, in container terms: the control's right tab stop.
    static func codeTabLocation(containerWidth: CGFloat, scale: CGFloat) -> CGFloat {
        containerWidth - TranscriptMetrics.codePadH * scale
    }

    private func alignedRow(_ cells: [NSMutableAttributedString], _ alignments: [NSTextAlignment]) -> [NSAttributedString] {
        for (column, cell) in cells.enumerated() {
            let para = NSMutableParagraphStyle()
            para.alignment = column < alignments.count ? alignments[column] : .natural
            para.lineHeightMultiple = 1.08
            cell.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: cell.length))
            // Drawn, not in a text view that colours its links itself (TranscriptView.linkTextAttributes).
            cell.enumerateAttribute(.link, in: NSRange(location: 0, length: cell.length)) { v, r, _ in
                if v != nil { cell.addAttribute(.foregroundColor, value: NSColor.controlAccentColor, range: r) }
            }
        }
        return cells
    }
}

/// The `.amboCopy` of the four spaces a code block shows for a tab: copied as the tab. Numbered within its block, so two
/// tabs side by side stay two runs (equal values would merge into one run and copy as one tab), while the same block
/// rendered again compares equal (a streaming flush keeps what did not change: TranscriptView.sharedPrefix).
final class CodeTab: NSObject, CopyTextProviding {
    let n: Int
    init(_ n: Int) { self.n = n }
    var copyText: String { "\t" }
    override func isEqual(_ object: Any?) -> Bool { (object as? CodeTab)?.n == n }
    override var hash: Int { n }
}
