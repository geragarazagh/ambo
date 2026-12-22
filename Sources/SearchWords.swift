// What is typed into the search of chats, as words. The search took the whole line as one piece of text, so «router
// port» did not find the chat that says «the port on the router», and the person had to remember the exact phrase. Now
// every word has to be there, in any order, as in Mail, Notes and Finder; words in quotes ("…", “…”, «…») are one piece
// again. The Mac's sidebar, `ambo-cli search` and the phone's list draw on it. Foundation only; the phone's app compiles
// this file too, for the words in bold (ios/project.yml). Tests/search-harness checks it, on Linux as well.
import Foundation

struct SearchWords: Equatable, Sendable {
    /// Each piece that must be found; empty when nothing but spaces was typed.
    let words: [String]
    /// The whole line, for a place that holds it exactly as typed.
    let phrase: String

    static let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
    private static let quotes: [Character: Character] = ["\"": "\"", "“": "”", "«": "»", "„": "“"]

    init(_ line: String) {
        var out: [String] = [], word = "", close: Character?
        func end() {
            let w = word.trimmingCharacters(in: .whitespacesAndNewlines)
            if !w.isEmpty, !out.contains(w) { out.append(w) }
            word = ""
        }
        for c in line {
            if let q = close {
                if c == q { end(); close = nil } else { word.append(c) }
            } else if word.isEmpty, let q = Self.quotes[c] {
                close = q
            } else if c.isWhitespace {
                end()
            } else {
                word.append(c)
            }
        }
        // A quote not closed yet is still being typed: its words so far are one piece.
        end()
        words = out
        phrase = out.count == 1 ? out[0] : line.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    var isEmpty: Bool { words.isEmpty }

    /// The words `text` does not hold.
    func missing(from text: String) -> [String] { words.filter { text.range(of: $0, options: Self.options) == nil } }

    /// Every place of every word, in order, none inside another: what a result shows in bold.
    func ranges(in text: String) -> [Range<String.Index>] {
        var all: [Range<String.Index>] = []
        for w in words {
            var from = text.startIndex
            while from < text.endIndex, let r = text.range(of: w, options: Self.options, range: from..<text.endIndex) {
                all.append(r)
                from = r.upperBound > r.lowerBound ? r.upperBound : text.index(after: r.lowerBound)
            }
        }
        all.sort { $0.lowerBound == $1.lowerBound ? $0.upperBound > $1.upperBound : $0.lowerBound < $1.lowerBound }
        var out: [Range<String.Index>] = []
        for r in all where out.last.map({ $0.upperBound <= r.lowerBound }) ?? true { out.append(r) }
        return out
    }

    /// The one place to show: the phrase as typed, else the word with the most of the others close after it (the first
    /// such place), so a line cut around it shows as many of them as can be. nil when no word is there.
    func best(in text: String) -> Range<String.Index>? {
        if let r = text.range(of: phrase, options: Self.options) { return r }
        // The first places of each word are enough: a word on every line of a long log would make a long evening.
        var places: [(range: Range<String.Index>, word: Int)] = []
        for (i, w) in words.enumerated() {
            var from = text.startIndex, n = 0
            while n < 200, from < text.endIndex, let r = text.range(of: w, options: Self.options, range: from..<text.endIndex) {
                places.append((r, i))
                from = r.upperBound > r.lowerBound ? r.upperBound : text.index(after: r.lowerBound)
                n += 1
            }
        }
        places.sort { $0.range.lowerBound < $1.range.lowerBound }
        var found: (range: Range<String.Index>, count: Int)?
        for (i, p) in places.enumerated() {
            let end = text.index(p.range.lowerBound, offsetBy: Self.near, limitedBy: text.endIndex) ?? text.endIndex
            let count = Set(places[i...].prefix { $0.range.lowerBound < end }.map(\.word)).count
            if count > found?.count ?? 0 { found = (p.range, count) }
            if count == words.count { break }
        }
        return found?.range
    }
    /// «Close after»: about what a result's two lines show.
    static let near = 120
}
