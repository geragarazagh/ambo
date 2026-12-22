// What an answer that is over asks the person, for the chat's row in the list. The row's two lines were the beginning of
// the last answer («Done. I went through all the files…»), while the one thing that needs the person, the question, stands
// at its end: to learn which of ten chats waits for a decision, each had to be opened. So a chat whose last answer ends
// with a question shows that question; any other shows the answer's beginning, as before. Nothing is asked of a model and
// nothing is guessed from the meaning: only the shape of the text's end is read, so the same answer always gives the
// same row. The Mac's sidebar, the phone's list (it takes the Mac's preview) and `ambo-cli list --json` read it from here.
// Foundation only: Tests/asked-harness builds this file and PlainText alone, on Linux too.
import Foundation

enum AskedQuestion {
    /// The part of the answer that is read: a question that needs the person stands at the end, and an answer may be
    /// hundreds of kilobytes long.
    static let tail = 4_000
    /// The most of one line that is read, from its end: PlainText's expressions are slow on a line of tens of kilobytes
    /// (one line of JSON), and a question is never that long.
    static let line = 600
    /// A question shorter than this says too little alone («OK?», «Shall I?»): the sentence before it goes with it.
    static let alone = 16
    /// An answer whose beginning already fits the row's two lines (about 70 characters in the narrowest list) shows
    /// whole, its question with it.
    static let fits = 70
    /// The longest question given whole: of a longer one its end, where the asking is.
    static let most = 300

    /// The question an answer ends with, as plain text; nil when it ends with none.
    /// After the question only what belongs to it may stand: the choices as a list, and one short line of prose
    /// («I'd take the first.»). A question further up was a turn of speech, or the answer went on to answer it itself.
    static func text(in markdown: String) -> String? {
        let lines = proseLines(markdown)
        var i = lines.count - 1
        var said = 0
        while i >= 0, !asks(lines[i].plain) {
            // Choices carry a number or a letter; plain bullets under «What changed?» are the answer to it.
            if lines[i].item { guard lines[i].choice else { return nil }; i -= 1; continue }
            said += 1
            guard said == 1, lines[i].plain.count <= 160 else { return nil }
            i -= 1
        }
        guard i >= 0 else { return nil }
        // Several numbered questions one under another are one asking: from the first of them.
        var from = i
        if lines[i].item {
            while from > 0, lines[from - 1].item, asks(lines[from - 1].plain) { from -= 1 }
        }
        var out = lines[from...i].map(\.plain)
        out[0] = question(out[0])
        // «Which one is it to be?» alone says it; «OK?» takes the line above when it had none of its own.
        if from == i, out[0].count < alone, i > 0, !lines[i - 1].item { out.insert(lastSentence(lines[i - 1].plain), at: 0) }
        let asking = out.joined(separator: " ")
        guard asking.count > most else { return asking }
        let end = asking.suffix(most)
        return "…" + (end.firstIndex(of: " ").map { end[end.index(after: $0)...] } ?? end)
    }

    // MARK: the text's end

    private struct Line { var plain: String; var item: Bool; var choice: Bool }

    /// The last lines a person reads as prose: no code, no table, no heading, no quote (the person's own words given back).
    private static func proseLines(_ markdown: String) -> [Line] {
        // The cut may fall inside a code block. A fence's line opens or closes, so what the kept part begins in is known
        // from the number of fences before it.
        let cut = markdown.utf8.count > tail ? markdown.index(markdown.endIndex, offsetBy: -tail, limitedBy: markdown.startIndex) ?? markdown.startIndex
                                             : markdown.startIndex
        var fenced = cut > markdown.startIndex
            && markdown[..<cut].split(separator: "\n").filter { isFence($0) }.count % 2 == 1
        var part = markdown[cut...]
        // From a whole line on.
        if cut > markdown.startIndex, let n = part.firstIndex(of: "\n") { part = part[part.index(after: n)...] }
        var out: [Line] = []
        for raw in part.split(separator: "\n") {
            if isFence(raw) { fenced.toggle(); continue }
            if fenced { continue }
            let t = raw.trimmingCharacters(in: .whitespaces)
            guard let first = t.first, first != "|", first != ">", first != "#" else { continue }
            let plain = PlainText.from(markdown: t.count > line ? String(t.suffix(line)) : t, limit: line)
            if !plain.isEmpty { 
                let bullet = ["- ", "* ", "+ ", "• "].contains(where: t.hasPrefix)
                out.append(Line(plain: plain, item: isItem(t), choice: bullet ? isItem(t.dropFirst(2).trimmingCharacters(in: .whitespaces)) : isItem(t)))
            }
        }
        return out
    }

    private static func isFence(_ l: Substring) -> Bool {
        let t = l.drop { $0 == " " }
        return t.hasPrefix("```") || t.hasPrefix("~~~")
    }

    /// «- », «* », «+ », «1. », «1) », «a) », «A. »: a line of a list, or a choice written by hand.
    private static func isItem(_ t: String) -> Bool {
        if ["- ", "* ", "+ ", "• "].contains(where: t.hasPrefix) { return true }
        // «**A.** Keep it» and «**1)** Keep it» are written so as often as without the stars.
        let bare = t.hasPrefix("**") ? t.dropFirst(2) : t[...]
        let mark = bare.prefix { $0.isNumber }
        let label = mark.isEmpty ? bare.prefix(bare.first?.isLetter == true ? 1 : 0) : mark
        guard !label.isEmpty, label.count <= 3, let end = bare.dropFirst(label.count).first, end == "." || end == ")" else { return false }
        return bare.dropFirst(label.count + 1).first.map { $0 == " " || $0 == "*" } ?? false
    }

    // MARK: sentences

    private static let marks: Set<Character> = ["?", "？", "؟"]
    private static let ends: Set<Character> = [".", "!", "…", "。", "！", "?", "？", "؟"]
    /// What may close a sentence after its mark.
    private static let closers: Set<Character> = [")", "]", "»", "”", "\"", "’", "'", "*", "_"]

    /// The line's last sentence is a question.
    private static func asks(_ s: String) -> Bool {
        s.last { !closers.contains($0) && !$0.isWhitespace }.map(marks.contains) ?? false
    }

    /// The line cut into sentences. A mark ends one only before a space, so «config.json?», «v1.2» and an address with a
    /// «?» in it stay whole.
    private static func sentences(_ s: String) -> [String] {
        var out: [String] = [], now = "", over = false
        for c in s {
            if over, c.isWhitespace {
                out.append(now)
                now = ""
                over = false
                continue
            }
            if ends.contains(c) { over = true } else if !closers.contains(c) { over = false }
            now.append(c)
        }
        if !now.trimmingCharacters(in: .whitespaces).isEmpty { out.append(now) }
        return out
    }

    /// The line from the first of the questions it ends with; a short one takes the sentence before it along.
    private static func question(_ s: String) -> String {
        let all = sentences(s)
        guard var from = all.indices.last else { return s }
        while from > 0, asks(all[from - 1]) { from -= 1 }
        if from > 0, all[from...].joined(separator: " ").count < alone { from -= 1 }
        return all[from...].joined(separator: " ")
    }

    private static func lastSentence(_ s: String) -> String { sentences(s).last ?? s }
}
