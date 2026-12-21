// Quotes inside a message, the same on the Mac and the phone: any number of them, each where the user answers it.
import Foundation

/// The pure text side of quote tokens: Markdown on send and copy, the draft's encoding.
enum QuoteText {
    enum Piece: Equatable { case text(String), quote(String) }
    /// Private-use marks around a quote in a draft string; never typed, stripped from quotes on the way in.
    static let open: Character = "\u{E000}", close: Character = "\u{E001}"

    static func clean(_ q: String) -> String {
        q.replacingOccurrences(of: "\r\n", with: "\n")
            .filter { $0 != open && $0 != close && $0 != "\u{FFFC}" }.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func isSpace(_ c: unichar) -> Bool {
        guard let u = Unicode.Scalar(c) else { return false }
        return CharacterSet.whitespacesAndNewlines.contains(u)
    }

    /// Each quote on its own lines, «> » before each of its lines, a blank line before and after; the spaces and line
    /// breaks the user left around a token give way to that blank line.
    static func markdown(_ pieces: [Piece]) -> String {
        var out = ""
        var afterQuote = false
        for p in pieces {
            switch p {
            case .text(let t):
                if afterQuote {
                    let rest = t.drop(while: \.isWhitespace)
                    if !rest.isEmpty { out += "\n\n" + rest; afterQuote = false }
                } else {
                    out += t
                }
            case .quote(let q):
                while out.last?.isWhitespace == true { out.removeLast() }
                if !out.isEmpty { out += "\n\n" }
                out += q.components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespaces).isEmpty ? ">" : "> " + $0 }
                    .joined(separator: "\n")
                afterQuote = true
            }
        }
        return out
    }

    static func encode(_ pieces: [Piece]) -> String {
        pieces.map { p in
            switch p {
            case .text(let t): t
            case .quote(let q): String(open) + q + String(close)
            }
        }.joined()
    }

    static func decode(_ s: String) -> [Piece] {
        var out: [Piece] = []
        var rest = Substring(s)
        while let o = rest.firstIndex(of: open), let c = rest[o...].firstIndex(of: close) {
            if o > rest.startIndex { out.append(.text(String(rest[..<o]))) }
            out.append(.quote(String(rest[rest.index(after: o)..<c])))
            rest = rest[rest.index(after: c)...]
        }
        if !rest.isEmpty { out.append(.text(String(rest))) }
        return out
    }

    /// A sent message taken apart again: runs of `> ` lines are quotes, the rest is the user's text.
    static func split(_ markdown: String) -> [Piece] {
        var out: [Piece] = [], lines: [String] = [], quoting = false
        func flush() {
            let t = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { out.append(quoting ? .quote(t) : .text(t)) }
            lines = []
        }
        for l in markdown.components(separatedBy: "\n") {
            let q = l == ">" || l.hasPrefix("> ")   // as `markdown` writes them: «>100» is the user's own text
            if q != quoting { flush(); quoting = q }
            lines.append(q ? String(l.dropFirst(l.hasPrefix("> ") ? 2 : 1)) : l)
        }
        flush()
        return out
    }
}
