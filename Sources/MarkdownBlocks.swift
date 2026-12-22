import Foundation

// Splits assistant Markdown into top-level block groups. Each group is parsed and rendered on its own, so a
// streaming message re-renders only its last (open) group, and a finished message renders to exactly the same
// text as it did while streaming (no jump at the end of a turn).
//
// A group ends at a blank line outside a code fence when the next line starts a new top-level block: it is not
// indented and is not a list marker (so loose lists and indented continuations stay in one group).
enum MarkdownBlocks {
    struct Split {
        var complete: [String]   // groups followed by a confirmed boundary
        var open: String         // the last group; may still grow
    }

    /// `streaming`: the text may still grow, so its unfinished last line (no newline after it yet) cannot end a group.
    /// Its first characters may not yet say what it is: «-» alone starts a new block, «- House» is a list item of the
    /// group before; a group closed on «-» and reopened on «- House» was drawn twice (the heading
    /// twice in a row). A group, once complete, must stay complete as the text grows.
    static func split(_ source: String, streaming: Bool = false) -> Split {
        var groups: [String] = []
        var current: [Substring] = []
        var fence: (byte: UInt8, count: Int, deep: Int)?   // the opening fence while inside a fenced block
        var sawBlank = false

        // Lines are cut on UTF-8 bytes: Character iteration is grapheme-aware and several times slower.
        let lines = source.utf8.split(separator: newline, omittingEmptySubsequences: false)
        for (index, bytes) in lines.enumerated() {
            let line = Substring(bytes)
            if streaming, index == lines.count - 1 {
                current.append(line)
                break
            }
            if let open = fence {
                current.append(line)
                if closesFence(line, byte: open.byte, count: open.count, deep: open.deep) { fence = nil }
                continue
            }
            if isBlank(line) {
                sawBlank = true
                current.append(line)
                continue
            }
            if sawBlank, startsTopLevelBlock(line), current.contains(where: { !isBlank($0) }) {
                groups.append(joinTrimmed(current))
                current = []
            }
            sawBlank = false
            current.append(line)
            if let marker = fenceMarker(line) { fence = marker }
        }
        return Split(complete: groups, open: joinTrimmed(current))
    }

    /// All groups of a finished message, in order.
    static func groups(_ source: String) -> [String] {
        let s = split(source)
        let all = s.complete + (s.open.isEmpty ? [] : [s.open])
        let known = definitions(source)
        guard !known.isEmpty else { return all }
        // Each group is parsed alone, so the addresses of its «[Docs][1]» go with it. Not into a block of code.
        return all.map { g in
            let used = known.filter { g.localizedCaseInsensitiveContains("[" + $0.label + "]") && !g.contains($0.line) }
            return used.isEmpty || g.contains("```") || g.contains("~~~") ? g : g + "\n\n" + used.map(\.line).joined(separator: "\n")
        }
    }

    /// The lines that give a reference link its address: «[1]: https://…», at most three spaces in, not a footnote.
    static func definitions(_ source: String) -> [(label: String, line: String)] {
        guard has(source, "]: ") else { return [] }
        var fence: (byte: UInt8, count: Int, deep: Int)?
        return source.split(separator: "\n").compactMap { l in
            let t = l.drop { $0 == " " }
            if let f = fence {
                if closesFence(l, byte: f.byte, count: f.count, deep: f.deep) { fence = nil }
                return nil
            }
            if let f = fenceMarker(l) { fence = f; return nil }
            guard t.first == "[", l.count - t.count <= 3, let end = t.range(of: "]: "),
                  t.range(of: pattern, options: .regularExpression) != nil else { return nil }
            return (String(t[t.index(after: t.startIndex)..<end.lowerBound]), String(t))
        }
    }
    /// A byte search: `contains` of a string compares characters, a tenth of a long chat's loading.
    static func has(_ s: String, _ ascii: StaticString) -> Bool {
        var s = s
        return s.withUTF8 { b in memmem(b.baseAddress, b.count, ascii.utf8Start, ascii.utf8CodeUnitCount) != nil }
    }
    private static let pattern = #"^\[[^\]\^][^\]]*\]: +(<[^>]+>|\S+)( +("[^"]*"|'[^']*'|\([^)]*\)))? *$"#

    // While streaming, the unfinished last line is held back when its first characters may still change the
    // kind of block it becomes (a fence's language, a table header before its delimiter row): showing it early
    // would flash the wrong rendering for one frame.
    static func stableStreamingPrefix(of open: String) -> String {
        var text = open
        if !text.isEmpty, !text.hasSuffix("\n") {
            let cut = text.lastIndex(of: "\n").map { text.index(after: $0) } ?? text.startIndex
            let last = text[cut...]
            let trimmed = last.drop(while: { $0 == " " })
            let first = trimmed.first
            // One or two backticks may yet be a fence; `code` that opens a sentence is not held back.
            let fence = first == "`" || first == "~" ? trimmed.prefix(3).allSatisfy { $0 == first } : false
            let risky = fence || first == "|"
                || (trimmed.count < 3 && (first.map { "-*+#>_=".contains($0) || $0.isNumber } ?? false))
            if risky { text = String(text[..<cut]) }
        }
        // A table is only a table once its delimiter row has arrived.
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).filter { !isBlank($0) }
        if let lastLine = lines.last, lastLine.drop(while: { $0 == " " }).first == "|" {
            var tableLines: [Substring] = []
            for l in lines.reversed() {
                if l.drop(while: { $0 == " " }).first == "|" { tableLines.append(l) } else { break }
            }
            if tableLines.count < 2 || !tableLines.contains(where: isDelimiterRow) {
                // Hide the pending header row; text before it stays.
                if let range = text.range(of: String(tableLines.last ?? lastLine), options: .backwards) {
                    text = String(text[..<range.lowerBound])
                }
            }
        }
        while text.hasSuffix("\n") { text.removeLast() }
        return text
    }

    // MARK: - Line tests

    private static let newline = UInt8(ascii: "\n")
    private static let space = UInt8(ascii: " ")
    private static let tab = UInt8(ascii: "\t")

    private static func isBlank(_ line: Substring) -> Bool {
        line.utf8.allSatisfy { $0 == space || $0 == tab }
    }

    private static func startsTopLevelBlock(_ line: Substring) -> Bool {
        let u = line.utf8
        guard let first = u.first, first != space, first != tab else { return false }
        let second = u.dropFirst().first
        // A list marker is followed by a space; "---" and "***" are thematic breaks and do start a block.
        if first == UInt8(ascii: "-") || first == UInt8(ascii: "*") || first == UInt8(ascii: "+") {
            return second != space
        }
        if (48...57).contains(first) {
            let digits = u.prefix(while: { (48...57).contains($0) }).count
            let after = u.dropFirst(digits)
            if digits <= 9, let mark = after.first, mark == UInt8(ascii: ".") || mark == UInt8(ascii: ")"),
               after.dropFirst().first == space {
                return false
            }
        }
        return true
    }

    private static func fenceMarker(_ line: Substring) -> (byte: UInt8, count: Int, deep: Int)? {
        let u = line.utf8
        let indent = u.prefix(while: { $0 == space }).count
        guard indent <= 3 else { return nil }
        var rest = u.dropFirst(indent)
        // «1. ```bash»: past one list marker.
        let digits = rest.prefix { (48...57).contains($0) }.count
        let mark = digits > 0 && digits <= 9 ? rest.dropFirst(digits) : rest
        if let m = mark.first, digits > 0 ? m == UInt8(ascii: ".") || m == UInt8(ascii: ")") : "-*+".utf8.contains(m), mark.dropFirst().first == space {
            rest = mark.dropFirst().drop { $0 == space }
        }
        guard let c = rest.first, c == UInt8(ascii: "`") || c == UInt8(ascii: "~") else { return nil }
        let run = rest.prefix(while: { $0 == c }).count
        guard run >= 3 else { return nil }
        if c == UInt8(ascii: "`"), rest.dropFirst(run).contains(c) { return nil }
        // How deep its closing line may stand: three columns past where the block's text begins.
        return (c, run, u.count - rest.count > indent ? u.count - rest.count + 3 : 3)
    }

    private static func closesFence(_ line: Substring, byte: UInt8, count: Int, deep: Int) -> Bool {
        let u = line.utf8
        let indent = u.prefix(while: { $0 == space }).count
        guard indent <= deep else { return false }
        let rest = u.dropFirst(indent)
        let run = rest.prefix(while: { $0 == byte }).count
        return run >= count && rest.dropFirst(run).allSatisfy { $0 == space || $0 == tab }
    }

    private static func isDelimiterRow(_ line: Substring) -> Bool {
        let cells = line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return !cells.isEmpty && cells.allSatisfy { cell in
            cell.allSatisfy { $0 == "-" || $0 == ":" } && cell.contains("-")
        }
    }

    private static func joinTrimmed(_ lines: [Substring]) -> String {
        var end = lines.count
        while end > 0, isBlank(lines[end - 1]) { end -= 1 }
        return lines[..<end].joined(separator: "\n")
    }
}

/// The time line Messages draws over a message after a pause (a day-long chat showed no time
/// at all): centred, small, grey, «Today at 14:32» in the system's relative date format, over the first message of a
/// chat and over the user's message that follows an hour or more of quiet. Shared by the Mac and the phone (MarkdownBlocks.swift
/// is compiled by both).
enum TimeLine {
    static let pause: TimeInterval = 3600

    /// The words over a message sent at `date`, after the chat's previous message at `previous` (nil: the first).
    static func text(for date: Date, after previous: Date?) -> String? {
        if let previous, date.timeIntervalSince(previous) < pause { return nil }
        let f = DateFormatter()
        f.doesRelativeDateFormatting = true
        f.dateStyle = .medium
        f.timeStyle = .short
        return f.string(from: date)
    }
}

/// The times on the messages, as Telegram, WhatsApp and Signal place them (not in a
/// separate column right of the text): the user's message's send time inside the bubble at
/// its bottom right, after the last line (on a full last line it takes a line of its own); the answer's time, the send
/// plus «Worked for» (which counts from the send), packed after that line: «Worked for 21s · 9:18 AM». Always shown, no
/// Show Times. No «Read»: the CLI takes a message at once, so it would only repeat the send.
/// System font, tabular figures, the secondary colour; Copy leaves them out. Shared by the Mac (MarkdownRenderer.
/// renderUser, TranscriptWork.workedLine) and the phone (ChatScreen.UserPill, WorkRuns.WorkedLine).
enum MessageTimes {
    /// The system's short time in the person's 12- or 24-hour clock («9:18 AM», «09:18»), its spaces unbreakable so a
    /// time never splits over two lines; the day is said by the time line over a message after a pause (TimeLine).
    static func text(_ d: Date) -> String {
        d.formatted(date: .omitted, time: .shortened).replacingOccurrences(of: " ", with: "\u{00A0}")
    }
    /// «Worked for 21s · 9:18 AM»: the closing line's words with the time the answer came.
    static func worked(_ words: String, end: Date?) -> String {
        guard let end else { return words }
        return words + " · " + text(end)
    }
}

/// A path as models write it in a link: «~» for the home folder, «:42», «:42:7», «:42-58», «#L42» or «#L42-L58» for a place in the file.
enum TranscriptPaths {
    static func file(_ raw: String) -> String {
        let path = raw.hasPrefix("~") ? (raw as NSString).expandingTildeInPath : raw
        guard !FileManager.default.fileExists(atPath: path), let r = path.range(of: #"((:\d+(-\d+)?){1,2}|#L\d+(-L?\d+)?)$"#, options: .regularExpression) else { return path }
        return String(path[..<r.lowerBound])
    }
}
