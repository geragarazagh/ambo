import AppKit

// The model's work in the transcript (the default mode shows the intermediate and the last main messages:
// never everything hidden, never everything shown at all times).
// Prose stays normal text. Each run of consecutive work (thinking pieces and tool steps) between two pieces of prose is
// one quiet secondary line with a chevron («Read 2 files, ran 3 commands», «Thought for 6s»); a click opens it into
// one row per step (glyph, verb, dim monospaced detail), a click on a row opens the step whole: the thinking text, the
// command and what it printed, the edit as a diff. All of it is ordinary selectable text, so Copy and Quote work on
// it as on prose. The turn closes with a dim «Worked for 1m 3s»; while it runs the transcript's last line is a live
// «Working 0:42».

extension NSAttributedString.Key {
    /// The run of work a character belongs to (its first message's id, as a String), over the run's whole range.
    static let amboWork = NSAttributedString.Key("ambo.work")
    /// On a summary line («r:<run id>») or a step row («s:<message id>»): a click there opens or closes it.
    static let amboWorkToggle = NSAttributedString.Key("ambo.workToggle")
}

/// What one run of work shows: its items, which of them are open, and how long each thinking piece took.
struct WorkRun {
    var items: [Message]
    /// Seconds each thinking piece took (to the next message's start), when known.
    var thinkingSeconds: [UUID: Double]
    /// The turn is still running and this run is its last piece: a thinking piece without an end is «Thinking».
    var live: Bool
    var expanded: Bool
    var open: Set<UUID>
    var key: UUID { items[0].id }
}

enum WorkText {
    static let thinking = "Thinking"
    static let thought = "Thought"
    static let workedFor = "Worked for %@"
    static let failed = "failed"
    static let more = "and %d more"

    /// «6s», «1m 3s», «1h 2m».
    static func duration(_ t: Double) -> String {
        let s = t.isFinite ? max(1, Int(min(t, 1e9).rounded())) : 1
        if s < 60 { return "\(s)s" }
        if s < 3600 { return s % 60 == 0 ? "\(s / 60)m" : "\(s / 60)m \(s % 60)s" }
        return s / 60 % 60 == 0 ? "\(s / 3600)h" : "\(s / 3600)h \(s / 60 % 60)m"
    }

    /// The run's one line: at most three clauses by priority (edits and commands first, as T3 and Claude Desktop
    /// rank them), then «and N more» for the remaining steps; a run of thinking only reads «Thought for 6s».
    static func summary(_ run: WorkRun) -> String {
        let tools = run.items.compactMap(\.tool)
        if tools.isEmpty {
            let thinking = run.items.filter { $0.kind == .thinking }
            if run.live, let last = thinking.last, run.thinkingSeconds[last.id] == nil { return thinking.count > 1 ? thought : Self.thinking }
            let known = thinking.compactMap { run.thinkingSeconds[$0.id] }
            return known.isEmpty ? thought : thought + " for " + duration(known.reduce(0, +))
        }
        enum Group: Int, CaseIterable { case edit, move, delete, command, read, search, web, page, list, other }
        var counts: [Group: Int] = [:], steps: [Group: Int] = [:], files = Set<String>()
        for t in tools {
            let g: Group
            switch t.verb {
            case "Edited", "Wrote": g = .edit
            case "Moved": g = .move
            case "Deleted": g = .delete
            case "Ran", "Started", "Checked", "Stopped": g = .command
            case "Read": g = .read
            case "Searched": g = .search
            case "Searched the web": g = .web
            case "Opened": g = .page
            case "Listed": g = .list
            default: g = .other
            }
            steps[g, default: 0] += 1
            // Files are counted, not steps: five edits of one file are one file.
            // Read in parts, its lines stand after the name (WorkSteps, «Read»).
            let file = g == .read ? t.detail.replacingOccurrences(of: #"  (from line \d+|lines \d+–-?\d+)$"#, with: "", options: .regularExpression) : t.detail
            if [.edit, .move, .delete, .read].contains(g), !file.isEmpty, !files.insert("\(g) \(file)").inserted { continue }
            counts[g, default: 0] += 1
        }
        func plural(_ n: Int, _ one: String, _ many: String) -> String { n == 1 ? "1 " + one : "\(n) " + many }
        func times(_ n: Int) -> String { n == 1 ? "once" : n == 2 ? "twice" : "\(n) times" }
        var clauses: [String] = []
        var shown = 0
        // Three clauses at most; a fourth kind is named rather than counted («and 1 more» says less in as many words).
        let limit = counts.count == 4 ? 4 : 3
        for g in Group.allCases {
            guard let n = counts[g], clauses.count < limit else { continue }
            switch g {
            case .edit: clauses.append("edited " + plural(n, "file", "files"))
            case .move: clauses.append("moved " + plural(n, "file", "files"))
            case .delete: clauses.append("deleted " + plural(n, "file", "files"))
            case .command: clauses.append("ran " + plural(n, "command", "commands"))
            case .read: clauses.append("read " + plural(n, "file", "files"))
            case .search: clauses.append("searched " + times(n))
            case .web: clauses.append("searched the web " + times(n))
            case .page: clauses.append("opened " + plural(n, "page", "pages"))
            case .list: clauses.append("listed " + plural(n, "folder", "folders"))
            case .other: clauses.append("used " + plural(n, "tool", "tools"))
            }
            shown += steps[g] ?? n
        }
        let rest = tools.count - shown
        if rest > 0 { clauses.append(String(format: more, rest)) }
        // Said on the folded line too: a run whose steps failed looked like any other.
        let failed = tools.filter { $0.failed == true }.count
        if failed > 0 { clauses.append("\(failed) failed") }
        let line = clauses.joined(separator: ", ")
        return line.prefix(1).uppercased() + line.dropFirst()
    }
}


extension MarkdownRenderer {
    /// The glyph of a step that started a helper (WorkSteps: Claude's Agent call, Codex's spawnAgent).
    static let helperSymbol = "person.2"
    private var rowGlyphX: CGFloat { (style.size * 1.0).rounded() }
    /// Where a row's verb and an open step's content begin.
    var workContentX: CGFloat { (style.size * 2.3).rounded() }

    /// One run of work as paragraphs: the summary line, then (expanded) a row per step, each open step's content
    /// under its row. `gapBefore` is the space above the summary.
    func renderWork(_ run: WorkRun, gapBefore: CGFloat) -> NSMutableAttributedString {
        let out = NSMutableAttributedString()
        let key = run.key.uuidString
        let size = style.size

        // Summary line: secondary text and a secondary chevron that turns down when open (tertiary was nearly invisible
        // in the light look at 75 % zoom).
        let summary = NSMutableAttributedString(string: WorkText.summary(run) + " ", attributes: [
            .font: style.body, .foregroundColor: NSColor.secondaryLabelColor,
        ])
        summary.append(symbol(run.expanded ? "chevron.down" : "chevron.right", size: (size * 0.62).rounded(),
                              weight: .semibold, color: .secondaryLabelColor, font: style.body))
        let sp = NSMutableParagraphStyle()
        sp.paragraphSpacingBefore = gapBefore
        sp.lineHeightMultiple = 1.17
        summary.addAttributes([.paragraphStyle: sp, .amboWorkToggle: "r:" + key, .cursor: NSCursor.pointingHand,
                               .amboBlock: BlockInfo(kind: .text, scale: style.scale)],
                              range: NSRange(location: 0, length: summary.length))
        Self.appendParagraph(summary, to: out)

        if run.expanded {
            for (i, m) in run.items.enumerated() {
                Self.appendParagraph(row(m, run: run, first: i == 0), to: out)
                if run.open.contains(m.id) {
                    for piece in content(m) { Self.appendParagraph(piece, to: out) }
                }
            }
        }
        out.addAttribute(.amboWork, value: key, range: NSRange(location: 0, length: out.length))
        return out
    }

    private func row(_ m: Message, run: WorkRun, first: Bool) -> NSMutableAttributedString {
        let size = style.size
        let detailFont = style.font(size: style.codeSize, mono: true)
        let glyphName: String
        let verb: String
        var detail: String
        switch m.kind {
        case .tool:
            let t = m.tool ?? ToolStep(id: "", verb: "Tool", detail: "", symbol: "gearshape")
            glyphName = t.symbol
            verb = t.verb
            detail = t.detail
            if t.failed { detail += (detail.isEmpty ? "" : "  ") + WorkText.failed }
            // A helper at work: what it does now after what it was given, on the same one line (cut at its end, so the
            // row never grows and nothing below moves).
            if t.symbol == Self.helperSymbol, let now = context.view?.helperNow?(t.id), !now.isEmpty {
                detail += (detail.isEmpty ? "" : "  ·  ") + now
            }
        default:
            glyphName = "brain"
            if let s = run.thinkingSeconds[m.id] {
                verb = WorkText.thought
                detail = "for " + WorkText.duration(s)
            } else {
                verb = run.live && m.id == run.items.last?.id ? WorkText.thinking : WorkText.thought
                detail = ""
            }
            // The thinking's first line says what it was about (summaries open with a bold heading).
            let head = ToolSummary.oneLine(m.text.replacingOccurrences(of: "**", with: ""))
            if !head.isEmpty { detail = detail.isEmpty ? head : detail + "  " + head }
        }
        // A failed step's glyph, and only it, in the system red: the row stays quiet, the failure is seen at a glance.
        let failed = m.kind == .tool && m.tool?.failed == true
        let out = NSMutableAttributedString(string: "\t")
        out.append(symbol(glyphName, size: (size * 0.8).rounded(), weight: .regular,
                          color: failed ? .systemRed : .secondaryLabelColor, font: style.body))
        out.append(NSAttributedString(string: "\t" + verb, attributes: [
            .font: style.body, .foregroundColor: NSColor.secondaryLabelColor,
        ]))
        if !detail.isEmpty {
            out.append(NSAttributedString(string: "  " + detail, attributes: [
                .font: detailFont, .foregroundColor: NSColor.secondaryLabelColor,   // the command run and the file: words to be read
            ]))
        }
        let p = NSMutableParagraphStyle()
        p.tabStops = [NSTextTab(textAlignment: .left, location: rowGlyphX), NSTextTab(textAlignment: .left, location: workContentX)]
        p.defaultTabInterval = 0
        p.headIndent = workContentX
        p.paragraphSpacingBefore = first ? (size * 0.35).rounded() : (size * 0.12).rounded()
        p.lineBreakMode = .byTruncatingTail
        out.addAttributes([.paragraphStyle: p, .amboWorkToggle: "s:" + m.id.uuidString, .cursor: NSCursor.pointingHand,
                           .amboBlock: BlockInfo(kind: .text, scale: style.scale)],
                          range: NSRange(location: 0, length: out.length))
        // The leading tab is layout only.
        out.addAttribute(.amboCopy, value: "", range: NSRange(location: 0, length: 1))
        return out
    }

    /// An open step: the thinking as secondary prose, or a tool's input and output as monospaced blocks.
    private func content(_ m: Message) -> [NSAttributedString] {
        let x = workContentX
        let gap = (style.size * 0.45).rounded()
        if m.kind == .thinking {
            var prev: Prev = .none
            reuse = [:]
            let text = renderOutsideQueue(groups: MarkdownBlocks.groups(m.text), prev: &prev)
            let full = NSRange(location: 0, length: text.length)
            text.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: full)
            var styles: [(NSRange, NSParagraphStyle)] = []
            text.enumerateAttribute(.paragraphStyle, in: full) { value, r, _ in
                guard let ps = (value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle else { return }
                ps.headIndent += x
                ps.firstLineHeadIndent += x
                // A right tab holds a code block's Copy at the column's right edge, which does not move.
                ps.tabStops = ps.tabStops.map { $0.alignment == .right ? $0 : NSTextTab(textAlignment: $0.alignment, location: $0.location + x) }
                if r.location == 0 { ps.paragraphSpacingBefore = gap }
                styles.append((r, ps))
            }
            for (r, ps) in styles { text.addAttribute(.paragraphStyle, value: ps, range: r) }
            // Chrome drawn from container positions (a code block's background, quote bars, rules) moves in with the text.
            var blocks: [(NSRange, BlockInfo)] = []
            text.enumerateAttribute(.amboBlock, in: full) { value, r, _ in
                guard let b = value as? BlockInfo, [.code, .quote, .rule].contains(b.kind) else { return }
                blocks.append((r, BlockInfo(kind: b.kind, indent: b.indent + x, bars: b.bars.map { $0 + x },
                                            isFirstInQuote: b.isFirstInQuote, isLastInQuote: b.isLastInQuote,
                                            naturalWidth: b.naturalWidth, hasInlineCode: b.hasInlineCode, scale: b.scale)))
            }
            for (r, b) in blocks { text.addAttribute(.amboBlock, value: b, range: r) }
            return text.length > 0 ? [text] : []
        }
        guard let t = m.tool else { return [] }
        var blocks: [NSAttributedString] = []
        let edit = Self.isEdit(t)
        if !t.input.isEmpty {
            let block = codeBlock(t.input, key: m.id.uuidString + "/in", indent: x, gap: gap)
            // Claude's Write carries «path, blank line, content»: the content is all new.
            if edit { Self.colorDiff(block, written: t.symbol == "square.and.pencil") }
            blocks.append(block)
        }
        if let o = t.output, !o.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let block = codeBlock(o, key: m.id.uuidString + "/out", indent: x, gap: (style.size * 0.3).rounded())
            // agy's edits come back as ACP diffs in the output («path», «@@», «-»/«+» lines: WorkSteps.acpOutput).
            if edit { Self.colorDiff(block, written: false) }
            blocks.append(block)
        }
        return blocks
    }

    /// A step that changes a file: Claude's Edit, MultiEdit, NotebookEdit and Write, agy's kind «edit»
    /// (WorkSteps: verbs Edited / Wrote, glyphs pencil / square.and.pencil).
    static func isEdit(_ t: ToolStep) -> Bool {
        ["Edited", "Wrote"].contains(t.verb) || ["pencil", "square.and.pencil"].contains(t.symbol)
    }

    /// Removed and added lines of an open edit, as in Xcode's and GitHub's diffs but calm: removed lines on a faint
    /// red with red-tinted text, added lines on a faint green; system colours at low alpha, so light and dark both
    /// read. Inside a hunk (after an «@@» line) a line's own «-» or «+» decides; with `written` every line after the
    /// first blank one is added (Write's content). The markers stay as the content has them, nothing is added.
    static func colorDiff(_ block: NSMutableAttributedString, written: Bool) {
        let text = block.string as NSString
        var inHunk = false, content = false
        var at = 0
        while at < text.length {
            var end = text.range(of: "\u{2028}", range: NSRange(location: at, length: text.length - at)).location
            if end == NSNotFound { end = text.length }
            var range = NSRange(location: at, length: end - at)
            // The first line ends with the block's copy control (codeParagraph): not part of the line.
            if range.length > 0, text.character(at: NSMaxRange(range) - 1) == 0xFFFC { range.length -= 1 }
            let line = text.substring(with: range)
            var kind: DiffLine?
            if written {
                if content { kind = .added } else if line.isEmpty { content = true }
            } else if line.hasPrefix("@@") {
                inHunk = true
            } else if inHunk, line.hasPrefix("-") {
                kind = .removed
            } else if inHunk, line.hasPrefix("+") {
                kind = .added
            } else if !line.hasPrefix(" ") {
                inHunk = false   // a path or anything else ends the hunk
            }
            if let kind, range.length > 0 { block.addAttributes(kind.attributes, range: range) }
            at = end + 1
        }
    }

    enum DiffLine {
        case removed, added
        // Resolved per appearance: the system red and green differ between light and dark.
        static var removedBackground: NSColor { tint(.systemRed, 0.12) }
        static var addedBackground: NSColor { tint(.systemGreen, 0.14) }
        private static func tint(_ color: NSColor, _ alpha: CGFloat) -> NSColor {
            NSColor(name: nil) { appearance in
                var out = color.withAlphaComponent(alpha)
                appearance.performAsCurrentDrawingAppearance {
                    if let c = color.usingColorSpace(.sRGB) { out = c.withAlphaComponent(alpha) }
                }
                return out
            }
        }
        var attributes: [NSAttributedString.Key: Any] {
            switch self {
            case .removed: [.backgroundColor: Self.removedBackground, .foregroundColor: NSColor.systemRed]
            case .added: [.backgroundColor: Self.addedBackground]
            }
        }
    }

    /// A step's input or output as a code block with its own Copy, as in answers (the blocks in open
    /// steps had none). The control is kept per step and part, so a redraw of the run does not make a new view.
    private func codeBlock(_ text: String, key: String, indent: CGFloat, gap: CGFloat) -> NSMutableAttributedString {
        var body = text
        while body.hasSuffix("\n") { body.removeLast() }
        let copy = workCopies[key] ?? CodeCopyAttachment(language: "", code: body, font: style.font(size: style.codeSize, mono: true),
                                                         context: context)
        copy.code = body
        workCopies[key] = copy
        return codeParagraph(body, copy: copy, indent: indent, spacingBefore: gap)
    }

    /// The dim line that closes a turn: «Worked for 1m 3s», then a quiet Copy (its glyph) and Share of the turn's answer,
    /// its prose without the work, as Markdown (Claude Desktop, ChatGPT and Gemini put Copy under every reply,
    /// Siri on every answer; the right-click Copy of a message takes one message only).
    /// `end`: when the answer came, packed after the words («Worked for 21s · 9:18 AM», MessageTimes).
    func workedLine(_ seconds: Double, gapBefore: CGFloat, answer: String = "", end: Date? = nil) -> NSMutableAttributedString {
        let line = statusParagraph(MessageTimes.worked(String(format: WorkText.workedFor, WorkText.duration(seconds)), end: end),
                                   gapBefore: gapBefore)
        guard !answer.isEmpty else { return line }
        let font = NSFont.monospacedDigitSystemFont(ofSize: style.smallSize, weight: .regular)
        let attrs = line.attributes(at: 0, effectiveRange: nil)
        // Copy as its glyph alone, a checkmark on click (ChatGPT's), then the system's Share.
        let copy = CodeCopyAttachment(language: "", code: answer, font: font, context: context, iconOnly: true)
        let share = ShareAttachment(text: answer, font: font, context: context)
        line.append(NSAttributedString(string: "  ", attributes: attrs))
        for a in [copy, share] as [NSTextAttachment] {
            let control = NSMutableAttributedString(attachment: a)
            control.addAttributes(attrs, range: NSRange(location: 0, length: control.length))
            line.append(control)
        }
        return line
    }

    /// A quiet one-line paragraph in the secondary colour, figures tabular (the live «Working 0:42» and the
    /// «Worked for» line); a copy of the transcript leaves it out (it is the app's, not the conversation's).
    /// `wraps`: what stands after a turn (an error, a limit) is read whole; the live line, changing every second, keeps to one line.
    func statusParagraph(_ text: String, gapBefore: CGFloat, wraps: Bool = false) -> NSMutableAttributedString {
        let font = NSFont.monospacedDigitSystemFont(ofSize: style.smallSize, weight: .regular)
        let p = NSMutableParagraphStyle()
        p.paragraphSpacingBefore = gapBefore
        p.lineBreakMode = wraps ? .byWordWrapping : .byTruncatingTail
        return NSMutableAttributedString(string: text, attributes: [
            .font: font, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: p,
            .amboBlock: BlockInfo(kind: .text, scale: style.scale), .amboCopy: "",
        ])
    }

    /// An SF Symbol as an inline image in one colour (as bright as the text beside it: NSImage.symbol), centred on the
    /// font's capital height.
    private func symbol(_ name: String, size: CGFloat, weight: NSFont.Weight, color: NSColor,
                        font: NSFont) -> NSAttributedString {
        let config = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
        guard let image = NSImage.symbol(name, configuration: config, color: color)
                ?? NSImage.symbol("gearshape", configuration: config, color: color) else { return NSAttributedString() }
        let a = NSTextAttachment()
        a.image = image
        a.bounds = CGRect(x: 0, y: ((font.capHeight - image.size.height) / 2).rounded(),
                          width: image.size.width, height: image.size.height)
        let out = NSMutableAttributedString(attachment: a)
        out.addAttributes([.font: font, .amboCopy: ""], range: NSRange(location: 0, length: out.length))
        return out
    }
}
