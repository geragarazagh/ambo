// The answers' Markdown, drawn natively. MarkdownBlocks (the Mac's file) cuts a message into top-level groups, so a
// streaming answer redraws only its last group; here each group is cut once more into what needs a view of its own:
// prose (headings, paragraphs, lists, block quotes: one selectable text view with Quote in its menu), fenced code
// (monospaced, scrolling sideways), tables (a grid, scrolling sideways) and rules. Inline syntax is Foundation's own
// (AttributedString(markdown:), inline only), as the Mac's renderer reads it: a soft break is a space.
import SwiftUI
import UIKit

enum Segment: Equatable {
    case prose(String)
    case code(String)
    case table([[String]])   // the header row first; the delimiter row dropped
    case rule
    case picture(src: String, alt: String)   // a file of the Mac's (RemoteFile.src) standing in the text
}

enum MarkdownSegments {
    /// `pictures`: the links of the pictures the Mac serves for this message (RemoteFile.src); a Markdown image with one
    /// of them becomes a picture of its own where it stands, any other stays text.
    static func segments(_ source: String, pictures: Set<String> = []) -> [Segment] {
        // «\r\n» is one character, no «\n»: a Windows file's text was one paragraph.
        let group = source.utf8.contains(13) ? source.replacingOccurrences(of: "\r\n", with: "\n") : source
        var out: [Segment] = []
        var prose: [Substring] = []
        var code: [Substring]?
        var fence: (char: Character, count: Int)?
        var table: [Substring] = []
        var indent = 0, inList = false

        func flushProse() {
            let t = prose.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !t.isEmpty { out.append(.prose(t)) }
            prose = []
        }
        func flushTable() {
            guard !table.isEmpty else { return }
            if table.count >= 2, isDelimiter(table[1]) {
                var rows = [cells(table[0])]
                rows += table.dropFirst(2).map(cells)
                out.append(.table(rows))
            } else {
                prose += table
            }
            table = []
        }

        let lines = group.split(separator: "\n", omittingEmptySubsequences: false)
        for (n, line) in lines.enumerated() {
            if var c = code {
                if let f = fence, closes(line, f) {
                    out.append(.code(c.joined(separator: "\n")))
                    code = nil
                    fence = nil
                } else {
                    // The item's own indentation is not the code's: copied, Python broke.
                    c.append(line.dropFirst(min(indent, line.prefix { $0 == " " }.count)))
                    code = c
                }
                continue
            }
            // «1. ```bash»: the number stands as a line of its own, the block under it, as on the Mac.
            if let m = line.prefixMatch(of: /( *(?:[-*+]|\d{1,9}[.)]) +)[`~]{3}/), let f = opens(line[m.1.endIndex...], inList: true) {
                flushTable()
                prose.append(m.1)
                flushProse()
                indent = m.1.count
                inList = true
                fence = f
                code = []
                continue
            }
            // Inside a list a fence stands indented by its item; at the top level four spaces make plain code of it.
            if let f = opens(line, inList: inList) {
                indent = line.prefix { $0 == " " }.count
                flushTable()
                flushProse()
                fence = f
                code = []
                continue
            }
            let trimmed = line.drop(while: { $0 == " " })
            if trimmed.first.map({ "-*+0123456789".contains($0) }) ?? false { inList = true }
            // A table's rows may come without the outer pipes: then its second line, the rule of dashes, says that it is one.
            let bare = line.contains("|") && (!table.isEmpty || (n + 1 < lines.count && lines[n + 1].contains("|") && isDelimiter(lines[n + 1])))
            if trimmed.first == "|" || bare {
                table.append(line)
                continue
            }
            flushTable()
            if isRule(trimmed) {
                flushProse()
                out.append(.rule)
                continue
            }
            if !pictures.isEmpty, line.contains("![") {
                var rest = line
                while let m = picture(in: rest, pictures: pictures) {
                    let before = rest[rest.startIndex..<m.range.lowerBound]
                    if words(before) { prose.append(before) }
                    flushProse()
                    out.append(.picture(src: m.src, alt: m.alt))
                    rest = rest[m.range.upperBound...]
                    // A picture that is a link, «[![…](…)](https://…)»: the link's end is no text.
                    if before.last == "[", rest.hasPrefix("]("), let end = closing(rest, from: rest.index(rest.startIndex, offsetBy: 2)) { rest = rest[rest.index(after: end)...] }
                }
                if words(rest) { prose.append(rest) }
                continue
            }
            prose.append(line)
        }
        if let c = code { out.append(.code(c.joined(separator: "\n"))) }   // still streaming: the fence is open
        flushTable()
        flushProse()
        return out
    }

    /// Something to read, not a lone bullet, bracket or «**» left beside a picture.
    private static func words(_ s: Substring) -> Bool { s.contains { !$0.isWhitespace && !"-*+•[]()_>".contains($0) } }

    /// The first `![alt](link)` in the line whose link (bare or in <…>, a title after it allowed) is one of `pictures`.
    static func picture(in line: Substring, pictures: Set<String>) -> (range: Range<Substring.Index>, src: String, alt: String)? {
        var from = line.startIndex
        while let open = line[from...].range(of: "![") {
            guard let close = line[open.upperBound...].range(of: "]("),
                  let end = closing(line, from: close.upperBound) else { return nil }
            let alt = String(line[open.upperBound..<close.lowerBound])
            var dest = line[close.upperBound..<end].trimmingCharacters(in: .whitespaces)
            if dest.hasPrefix("<"), let gt = dest.firstIndex(of: ">") { dest = String(dest[dest.index(after: dest.startIndex)..<gt]) }
            else if let sp = dest.firstIndex(of: " ") { dest = String(dest[..<sp]) }
            let decoded = dest.removingPercentEncoding ?? dest
            if let src = pictures.first(where: { $0 == dest || ($0.removingPercentEncoding ?? $0) == decoded }) {
                return (open.lowerBound..<line.index(after: end), src, alt)
            }
            from = open.upperBound
        }
        return nil
    }

    /// The «)» that ends a link's address: brackets in pairs belong to the address («Screenshot (1).png»), as all do within <…>.
    private static func closing(_ line: Substring, from: Substring.Index) -> Substring.Index? {
        if line[from...].drop(while: { $0 == " " }).first == "<", let gt = line[from...].firstIndex(of: ">") { return line[gt...].firstIndex(of: ")") }
        var depth = 0
        for i in line[from...].indices {
            if line[i] == "(" { depth += 1 } else if line[i] == ")" { if depth == 0 { return i }; depth -= 1 }
        }
        return line[from...].firstIndex(of: ")")
    }

    private static func opens(_ line: Substring, inList: Bool) -> (char: Character, count: Int)? {
        let indent = line.prefix(while: { $0 == " " }).count
        guard indent <= 3 || inList else { return nil }
        let rest = line.dropFirst(indent)
        guard let c = rest.first, c == "`" || c == "~" else { return nil }
        let run = rest.prefix(while: { $0 == c }).count
        guard run >= 3 else { return nil }
        if c == "`", rest.dropFirst(run).contains("`") { return nil }
        return (c, run)
    }

    private static func closes(_ line: Substring, _ f: (char: Character, count: Int)) -> Bool {
        let rest = line.drop(while: { $0 == " " })
        let run = rest.prefix(while: { $0 == f.char }).count
        return run >= f.count && rest.dropFirst(run).allSatisfy { $0 == " " || $0 == "\t" }
    }

    private static func isRule(_ t: Substring) -> Bool {
        let s = t.filter { $0 != " " }
        guard s.count >= 3, let c = s.first, "-*_".contains(c) else { return false }
        return s.allSatisfy { $0 == c }
    }

    private static func isDelimiter(_ line: Substring) -> Bool {
        let cs = cells(line)
        return !cs.isEmpty && cs.allSatisfy { c in !c.isEmpty && c.allSatisfy { $0 == "-" || $0 == ":" } && c.contains("-") }
    }

    private static func cells(_ line: Substring) -> [String] {
        var t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("|") { t.removeFirst() }
        if t.hasSuffix("|") { t.removeLast() }
        // An escaped pipe, and one inside backticks, is the cell's own.
        var out: [String] = [], cell = "", code = false, escaped = false
        var ticks = t.count { $0 == "`" }   // the last of an odd number opens nothing: it swallowed the rest of the row
        for c in t {
            if escaped { if c != "|" { cell.append("\\") }; if c == "`" { ticks -= 1 }; cell.append(c); escaped = false; continue }
            if c == "\\" { escaped = true; continue }
            if c == "`" { ticks -= 1; if code || ticks > 0 { code.toggle() } }
            if c == "|", !code { out.append(cell); cell = "" } else { cell.append(c) }
        }
        if escaped { cell.append("\\") }
        return (out + [cell]).map { $0.trimmingCharacters(in: .whitespaces) }
    }
}

/// Links an answer's words lead to: web and mail go at once, any other address starts an app with what the model wrote in it, so it is
/// shown whole and asked first, as on the Mac.
@MainActor enum LinkAsk {
    private enum Text {
        static let title = "Open this link?"
        static let open = "Open", cancel = "Cancel"
    }
    static func plain(_ url: URL) -> Bool { ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") }

    static func open(_ url: URL) {
        guard !plain(url) else { UIApplication.shared.open(url); return }
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
        guard var top = scene?.keyWindow?.rootViewController else { return }
        while let next = top.presentedViewController { top = next }
        let a = UIAlertController(title: Text.title, message: url.absoluteString, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: Text.cancel, style: .cancel))
        a.addAction(UIAlertAction(title: Text.open, style: .default) { _ in UIApplication.shared.open(url) })
        top.present(a, animated: true)
    }
}

/// Prose to an attributed string: headings, list items with hanging indents, block quotes, paragraphs.
enum ProseRenderer {
    static func render(_ text: String, size: DynamicTypeSize) -> NSAttributedString {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))
        let body = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits)
        let out = NSMutableAttributedString()
        var paragraph: [String] = []
        var quote = false, blank = false

        func emit(_ s: NSAttributedString) {
            if out.length > 0 { out.append(NSAttributedString(string: "\n")) }
            out.append(s)
        }
        func flush() {
            guard !paragraph.isEmpty else { return }
            var joined = paragraph.joined(separator: " ").replacingOccurrences(of: "\u{2028} ", with: "\u{2028}")
            while joined.last == "\u{2028}" { joined.removeLast() }   // a break after the last line is an empty line
            let style = NSMutableParagraphStyle()
            style.paragraphSpacing = body.pointSize * 0.6
            if quote {
                style.firstLineHeadIndent = 14
                style.headIndent = 14
            }
            emit(inline(joined, font: body, color: quote ? .secondaryLabel : .label, style: style))
            paragraph = []
        }

        let listItem = /^(\s*)([-*+]|\d{1,9}[.)])\s+(.*)$/
        let heading = /^(#{1,6})\s+(.*?)(?:\s+#+)?\s*$/
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = String(raw)
            var isQuote = false
            if line.drop(while: { $0 == " " }).hasPrefix(">") {
                isQuote = true
                line = String(line.drop(while: { $0 == " " }).dropFirst())
                if line.hasPrefix(" ") { line.removeFirst() }
            }
            if isQuote != quote { flush(); quote = isQuote }
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                flush()
                blank = true
                continue
            }
            defer { blank = false }
            if let m = line.wholeMatch(of: heading) {
                flush()
                let level = m.1.count
                let styleName: UIFont.TextStyle = level == 1 ? .title2 : level == 2 ? .title3 : .headline
                let base = UIFont.preferredFont(forTextStyle: styleName, compatibleWith: traits)
                let font = UIFont(descriptor: base.fontDescriptor.withSymbolicTraits(.traitBold) ?? base.fontDescriptor,
                                  size: base.pointSize)
                let style = NSMutableParagraphStyle()
                style.paragraphSpacing = body.pointSize * 0.4
                style.paragraphSpacingBefore = body.pointSize * 0.3
                let title = NSMutableAttributedString(attributedString: inline(String(m.2), font: font, color: .label, style: style))
                title.addAttribute(.accessibilityTextHeadingLevel, value: level, range: NSRange(location: 0, length: title.length))   // VoiceOver's rotor
                emit(title)
                continue
            }
            if let m = line.wholeMatch(of: listItem) {
                flush()
                let level = min(m.1.count / 2, 4)
                let bullet = m.2.first.map { "-*+".contains($0) } == true
                let indent = CGFloat(level) * 20
                let style = NSMutableParagraphStyle()
                style.firstLineHeadIndent = indent
                style.paragraphSpacing = body.pointSize * 0.25
                let item: NSMutableAttributedString
                let color = quote ? UIColor.secondaryLabel : UIColor.label
                if bullet {
                    // 16 pt, wider once the bullet grows past it: at the largest text sizes the tab had no stop left
                    // and the item's words were not drawn at all (2026-12-22).
                    let dot = ceil(("•" as NSString).size(withAttributes: [.font: body]).width)
                    let column = max(16, dot + (body.pointSize * 0.3).rounded())
                    style.headIndent = indent + column
                    style.tabStops = [NSTextTab(textAlignment: .left, location: indent + column)]
                    item = NSMutableAttributedString(string: "•\t", attributes: [.font: body, .foregroundColor: color, .paragraphStyle: style])
                } else {
                    // A numbered item as the Mac draws it (MarkdownRenderer): the number in digits of one width, set
                    // right in a column that holds two digits («10.»), so the dots stand under each other, then a gap
                    // and the text. The column was 26 pt at every text size, which «20.» fills: the text stood against
                    // its number (2026-12-13). A number of three digits or more pushes its own first line.
                    let font = UIFont.monospacedDigitSystemFont(ofSize: body.pointSize, weight: .regular)
                    let gap = (body.pointSize * 0.4).rounded()
                    func width(_ s: String) -> CGFloat { ceil((s as NSString).size(withAttributes: [.font: font]).width) }
                    let column = width("00."), number = width(String(m.2))
                    // Set right by where the line starts, not by a tab before the number: a copy of the text then
                    // begins with the number, as it did.
                    style.firstLineHeadIndent = indent + max(0, column - number)
                    style.headIndent = indent + column + gap
                    style.tabStops = [NSTextTab(textAlignment: .left, location: indent + max(column, number) + gap)]
                    item = NSMutableAttributedString(string: String(m.2) + "\t", attributes: [
                        .font: font, .foregroundColor: color, .paragraphStyle: style,
                    ])
                }
                item.append(inline(String(m.3), font: body, color: quote ? .secondaryLabel : .label, style: style))
                emit(item)
                continue
            }
            // A continuation line of a list item (indented, no marker) joins the item.
            if paragraph.isEmpty, raw.first == " ", out.length > 0 {
                let above = out.attribute(.paragraphStyle, at: out.length - 1, effectiveRange: nil) as? NSParagraphStyle
                if blank, let style = above?.mutableCopy() as? NSMutableParagraphStyle {
                    style.firstLineHeadIndent = style.headIndent
                    emit(inline(line.trimmingCharacters(in: .whitespaces), font: body, color: quote ? .secondaryLabel : .label, style: style))
                    continue
                }
                out.append(inline(" " + line.trimmingCharacters(in: .whitespaces), font: body,
                                  color: quote ? .secondaryLabel : .label,
                                  style: out.attribute(.paragraphStyle, at: out.length - 1, effectiveRange: nil) as? NSParagraphStyle
                                    ?? NSParagraphStyle()))
                continue
            }
            // Two spaces or a backslash at a line's end break the line there (Markdown's hard break).
            let hard = line.hasSuffix("  ") || line.hasSuffix("\\")
            var words = line.trimmingCharacters(in: .whitespaces)
            if hard, words.hasSuffix("\\") { words.removeLast() }
            paragraph.append(hard ? words + "\u{2028}" : words)
        }
        flush()
        return out
    }

    /// Inline Markdown (bold, italic, code, strikethrough, links) as Foundation parses it.
    static func inline(_ s: String, font: UIFont, color: UIColor, style: NSParagraphStyle) -> NSAttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace,
                                                              failurePolicy: .returnPartiallyParsedIfPossible)
        let parsed = (try? AttributedString(markdown: s, options: options)) ?? AttributedString(s)
        let out = NSMutableAttributedString()
        let mono = UIFont.monospacedSystemFont(ofSize: font.pointSize * 0.94, weight: .regular)
        for run in parsed.runs {
            let text = String(parsed[run.range].characters)
            var f = font
            var attrs: [NSAttributedString.Key: Any] = [.foregroundColor: color, .paragraphStyle: style]
            if let intent = run.inlinePresentationIntent {
                var t: UIFontDescriptor.SymbolicTraits = []
                if intent.contains(.stronglyEmphasized) { t.insert(.traitBold) }
                if intent.contains(.emphasized) { t.insert(.traitItalic) }
                if intent.contains(.code) {
                    f = mono
                    attrs[.backgroundColor] = UIColor.quaternarySystemFill
                }
                if !t.isEmpty, let d = f.fontDescriptor.withSymbolicTraits(f.fontDescriptor.symbolicTraits.union(t)) {
                    f = UIFont(descriptor: d, size: f.pointSize)
                }
                if intent.contains(.strikethrough) { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            }
            if let link = run.link { attrs[.link] = link }
            attrs[.font] = f
            let piece = NSMutableAttributedString(string: text, attributes: attrs)
            // An address written bare is a link too, as on the Mac (MarkdownRenderer.detectLinks); not inside code.
            if run.link == nil, run.inlinePresentationIntent?.contains(.code) != true, text.contains("http") || text.contains("www."), let detector {
                for m in detector.matches(in: text, range: NSRange(location: 0, length: piece.length)) {
                    if let url = m.url { piece.addAttribute(.link, value: url, range: m.range) }
                }
            }
            out.append(piece)
        }
        return out
    }

    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
}

/// Selectable text with «Quote» first in its edit menu (the Mac's Quote: the passage goes into the composer as a quote
/// to answer).
struct ProseView: UIViewRepresentable {
    let text: String
    var color: UIColor? = nil
    var onQuote: ((String) -> Void)?
    @Environment(\.dynamicTypeSize) private var size
    /// A tap on a link to a file of the Mac (ChatScreen opens it as a chip opens).
    @Environment(\.openMacFile) private var openMacFile

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UITextView { Self.make(context.coordinator) }

    func updateUIView(_ v: UITextView, context: Context) {
        context.coordinator.onQuote = onQuote
        context.coordinator.openMacFile = openMacFile
        if Self.fill(v, context.coordinator, text: text, color: color, size: size) { v.invalidateIntrinsicContentSize() }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let w = proposal.width ?? 320
        guard w.isFinite, w > 0 else { return nil }
        return CGSize(width: w, height: Self.height(text, size: size, width: w))
    }

    static func make(_ c: Coordinator) -> UITextView {
        let v = UITextView()
        v.isEditable = false
        v.isSelectable = true
        v.isScrollEnabled = false
        v.scrollsToTop = false   // the tap on the status bar is the feed's: with two takers iOS gives it to none
        v.backgroundColor = .clear
        v.textContainerInset = .zero
        v.textContainer.lineFragmentPadding = 0
        v.delegate = c
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        v.dataDetectorTypes = []
        v.writingToolsBehavior = .none
        // Links and the selection in the system's accent, as on the Mac, whatever tint the chrome around has.
        v.tintColor = .systemBlue
        return v
    }

    /// Whether the text changed.
    @discardableResult static func fill(_ v: UITextView, _ c: Coordinator, text: String, color: UIColor?, size: DynamicTypeSize, marks: String? = nil) -> Bool {
        let key = "\(marks ?? "")|\(size)|\(color.map { "\($0)" } ?? "")|" + text
        guard c.key != key else { return false }
        c.key = key
        var s = rendered(text, size)
        if let color {
            let m = NSMutableAttributedString(attributedString: s)
            m.addAttribute(.foregroundColor, value: color, range: NSRange(location: 0, length: m.length))
            s = m
        }
        if let marks {
            let m = NSMutableAttributedString(attributedString: s)
            for r in SearchWords(marks).ranges(in: s.string) { m.addAttribute(.backgroundColor, value: UIColor.foundMark, range: NSRange(r, in: s.string)) }
            s = m
        }
        v.attributedText = s
        return true
    }

    /// A text's height at a width, laid out once: SwiftUI asks for it at every pass, and laying the same words out each time was a
    /// quarter of the main thread while a chat scrolled (his iPhone 15 Pro, 2026-12-20).
    static func height(_ text: String, size: DynamicTypeSize, width: CGFloat) -> CGFloat {
        let key = "\(size)|\(width)|\(text)" as NSString
        if let h = heights.object(forKey: key) { return CGFloat(h.doubleValue) }
        ruler.attributedText = rendered(text, size)
        let h = ceil(ruler.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
        heights.setObject(NSNumber(value: Double(h)), forKey: key, cost: key.length)
        return h
    }

    /// How far down the text the words begin.
    static func place(_ words: SearchWords, in text: String, size: DynamicTypeSize, width: CGFloat) -> CGFloat? {
        let s = rendered(text, size)
        return words.best(in: s.string).flatMap { place(NSRange($0, in: s.string), in: s, width: width) }
    }
    static func place(_ r: NSRange, in s: NSAttributedString, width: CGFloat) -> CGFloat {
        ruler.attributedText = s
        // The height down to the words' line: that of the text cut after them.
        ruler.attributedText = s.attributedSubstring(from: NSRange(location: 0, length: r.location + r.length))
        return max(0, ruler.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height - 22)
    }

    private static func rendered(_ text: String, _ size: DynamicTypeSize) -> NSAttributedString {
        let key = "\(size)|\(text)" as NSString
        if let s = texts.object(forKey: key) { return s }
        let s = ProseRenderer.render(text, size: size)
        texts.setObject(s, forKey: key, cost: key.length)
        return s
    }

    private static let rulerOwner = Coordinator()   // the view holds its delegate weakly
    private static let ruler = make(rulerOwner)
    private static let heights: NSCache<NSString, NSNumber> = { let c = NSCache<NSString, NSNumber>(); c.countLimit = 8000; c.totalCostLimit = 8 << 20; return c }()
    private static let texts: NSCache<NSString, NSAttributedString> = { let c = NSCache<NSString, NSAttributedString>(); c.countLimit = 2000; c.totalCostLimit = 4 << 20; return c }()   // in characters: every step of a long answer being written is one

    final class Coordinator: NSObject, UITextViewDelegate {
        private enum Text {
            static let quote = "Quote"
            static let selectAll = "Select All"
        }
        // nosemgrep (an empty text buffer, not a secret)
        var key = ""
        var onQuote: ((String) -> Void)?
        var openMacFile: MacFileOpener?

        private static let readOnlyActions: Set<Selector> = [
            #selector(UIResponderStandardEditActions.copy(_:)),
            #selector(UIResponderStandardEditActions.select(_:)),
            #selector(UIResponderStandardEditActions.selectAll(_:)),
        ]

        /// Keep only the plain read-only text actions (Copy, Select, Select All) and drop system extras
        /// (Writing Tools, Look Up, Translate, Search Web, Share, Find Selection; dev/rules.md §3).
        static func readOnlyMenu(_ elements: [UIMenuElement]) -> [UIMenuElement] {
            elements.flatMap { e -> [UIMenuElement] in
                if let c = e as? UICommand { return readOnlyActions.contains(c.action) ? [c] : [] }
                if let m = e as? UIMenu {
                    let kept = readOnlyMenu(m.children)
                    return kept.isEmpty ? [] : [m.replacingChildren(kept)]
                }
                return []
            }
        }

        private static func hasAction(_ action: Selector, in elements: [UIMenuElement]) -> Bool {
            elements.contains { e in
                if let c = e as? UICommand { return c.action == action }
                if let m = e as? UIMenu { return hasAction(action, in: m.children) }
                return false
            }
        }

        /// «Model.swift:42» reads as a scheme with a point in it, which no app has.
        private static func isPath(_ url: URL) -> Bool { url.scheme.map { $0.contains(".") } ?? true }
        /// A link with no scheme, or file://, names a file on the Mac: iOS has nothing to open it with, and a tap did nothing.
        func textView(_ textView: UITextView, primaryActionFor item: UITextItem, defaultAction: UIAction) -> UIAction? {
            guard case .link(let url) = item.content else { return defaultAction }
            guard let path = Self.macPath(url), let openMacFile else { return LinkAsk.plain(url) ? defaultAction : UIAction { _ in LinkAsk.open(url) } }
            return UIAction { _ in openMacFile.open(path) }
        }
        /// The file on the Mac a link names; nil for an address.
        static func macPath(_ url: URL) -> String? {
            guard url.isFileURL || isPath(url) else { return nil }
            return url.isFileURL ? url.path : url.absoluteString.removingPercentEncoding ?? url.absoluteString
        }

        func textView(_ textView: UITextView, editMenuForTextInRanges ranges: [NSValue],
                      suggestedActions: [UIMenuElement]) -> UIMenu? {
            let range = ranges.first?.rangeValue ?? textView.selectedRange
            var items: [UIMenuElement] = []
            if let onQuote, range.length > 0 {
                let passage = (textView.text as NSString).substring(with: range)
                items.append(UIAction(title: Text.quote) { _ in
                    onQuote(passage)
                    textView.selectedTextRange = nil
                })
            }
            let kept = Self.readOnlyMenu(suggestedActions)
            items.append(contentsOf: kept)
            let total = (textView.text as NSString).length
            if total > 0, range.length < total,
               !Self.hasAction(#selector(UIResponderStandardEditActions.selectAll(_:)), in: kept) {
                items.append(UIAction(title: Text.selectAll) { _ in
                    textView.selectAll(nil)
                })
            }
            return items.isEmpty ? nil : UIMenu(children: items)
        }
    }
}

struct CodeView: View {
    let code: String
    @Environment(\.foundWords) private var words
    @State private var copied = false
    @State private var uncopy: Task<Void, Never>?

    /// Copy stands over the block's top right corner, as on the Mac; the code itself is only selected, never copied by a tap.
    var body: some View {
        block.overlay(alignment: .topTrailing) {
            Button {
                UIPasteboard.general.string = code
                Haptic.tap()
                copied = true
                uncopy?.cancel()
                uncopy = Task { @MainActor in
                    try? await Task.sleep(for: CopyGlyph.shown)
                    if !Task.isCancelled { copied = false }
                }
            } label: {
                CopyGlyph(copied: copied)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("copyCode")
        }
    }

    private var block: some View {
        ScrollView(.horizontal) {
            Text({ var a = AttributedString(code); a.mark(words); return a }())
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: true, vertical: false)
                .padding(12)
        }
        .scrollIndicators(.hidden)
        // The lines end before Copy and scroll under nothing.
        .padding(.trailing, 36)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// A cell as wide as its words up to 260 pt, then wrapped. A frame alone is asked for its height in a scroll view that offers no
/// width, answers for one line, and long cells were cut.
private struct CappedCell: ViewModifier {
    private struct Capped: Layout {
        private func fit(_ s: LayoutSubview) -> ProposedViewSize { ProposedViewSize(width: min(s.sizeThatFits(.unspecified).width, 260), height: nil) }
        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { subviews.first.map { $0.sizeThatFits(fit($0)) } ?? .zero }
        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            if let s = subviews.first { s.place(at: bounds.origin, proposal: fit(s)) }
        }
    }
    func body(content: Content) -> some View { Capped { content } }
}

struct TableView: View {
    let rows: [[String]]
    @Environment(\.foundWords) private var words
    @Environment(\.openMacFile) private var openMacFile

    var body: some View {
        table.environment(\.openURL, OpenURLAction { url in
            if let path = ProseView.Coordinator.macPath(url), let openMacFile { openMacFile.open(path); return .handled }
            guard !LinkAsk.plain(url) else { return .systemAction }
            LinkAsk.open(url)
            return .handled
        })
    }

    private var table: some View {
        ScrollView(.horizontal) {
            Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 6) {
                ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            Text({ var a = Self.inline(cell); a.mark(words); return a }())
                                .font(i == 0 ? .subheadline.weight(.semibold) : .subheadline)
                                .modifier(CappedCell())
                        }
                    }
                    if i == 0 { Divider().gridCellUnsizedAxes(.horizontal) }
                }
            }
            .textSelection(.enabled)
            .padding(.vertical, 2)
        }
        .scrollIndicators(.hidden)
    }

    static func inline(_ s: String) -> AttributedString {
        let o = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace,
                                                        failurePolicy: .returnPartiallyParsedIfPossible)
        var out = (try? AttributedString(markdown: s, options: o)) ?? AttributedString(s)
        // <br> is the one line break a cell can have; within backticks it is the cell's words.
        for r in out.runs.reversed() where r.inlinePresentationIntent?.contains(.inlineHTML) == true {
            if String(out[r.range].characters).wholeMatch(of: /<br\s*\/?>/.ignoresCase()) != nil { out.replaceSubrange(r.range, with: AttributedString("\n")) }
        }
        // An address written bare is a link here too.
        let plain = String(out.characters)
        guard plain.contains("http") || plain.contains("www."), let detector else { return out }
        for m in detector.matches(in: plain, range: NSRange(plain.startIndex..., in: plain)) {
            guard let url = m.url, let r = Range(m.range, in: plain), let at = Range(r, in: out),
                  out[at].runs.allSatisfy({ $0.link == nil && $0.inlinePresentationIntent?.contains(.code) != true }) else { continue }
            out[at].link = url
        }
        return out
    }
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
}

/// One piece of an answer (Feed.swift gives each a row of its own).
struct SegmentView: View {
    let segment: Segment
    var media: [RemoteFile] = []
    /// A command's own answer, in the second colour.
    var quiet = false
    var onQuote: ((String) -> Void)?

    var body: some View {
        switch segment {
        case .prose(let t): ProseView(text: t, color: quiet ? .secondaryLabel : nil, onQuote: onQuote)
        case .code(let c): CodeView(code: c)
        case .table(let r): TableView(rows: r)
        case .rule: Divider()
        case .picture(let src, let alt):
            if let f = media.first(where: { $0.src == src }) { FileInTextView(file: f, alt: alt) }
        }
    }
}

extension Color {
    /// The accent where the Mac has one (Send and Stop, the composer's quote, quote bars, links, the iPad's selected
    /// row): iOS's own default tint. Not Color.accentColor: that follows the environment's tint, which is .primary for
    /// the navigation chrome (AmboApp.swift), so it came out black.
    static let systemAccent = Color(uiColor: .systemBlue)
}
