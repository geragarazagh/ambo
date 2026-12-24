// Copy Chat with Steps: the whole chat as clean Markdown for another model or a text editor (select-all and
// ⌘C lose the attachments' paths, the folded thinking and the steps). The user's messages and the answers in full, under role
// headings; the thinking as a block quote; every step as its line with its whole input and output in fenced blocks
// (an edit's diff included); attachments as absolute paths. The other copy (`work: false`: the user's
// messages and the final answers only) keeps the user's messages and each turn's final answer: the prose after the turn's
// last work step, so the model's interim narration between steps («Let me check the build…») goes with the steps. A
// turn that ended on a step (stopped mid-work) keeps its last prose. A selection in the transcript across more than one
// message is copied the same way (TranscriptView.copyText).
import Foundation

enum ChatMarkdown {
    /// How much of the work goes in: all of it (Copy Chat with Steps), none (Copy Chat), or, for a handover to another
    /// model (Handover below), every prose piece and each step as its one line, with no thinking, inputs or outputs.
    enum Detail { case full, conversation, handover }

    static func markdown(title: String, messages: [Message], work: Bool, name: (String) -> String = { $0 }) -> String {
        markdown(title: title, messages: messages, detail: work ? .full : .conversation, name: name)
    }

    /// `name`: a model's id as the picker names it, for the line where the model changed (ModelLine); `modelBefore`: the
    /// model of the turn before `messages` when they are a later part of a chat.
    static func markdown(title: String, messages: [Message], detail: Detail, name: (String) -> String = { $0 },
                         modelBefore: String? = nil) -> String {
        var out: [String] = []
        if !title.isEmpty { out.append("# " + title) }
        var lastRole: Role?
        let interim = detail == .conversation ? interimNarration(messages) : []
        let changes = ModelLine.changes(messages, before: modelBefore)
        // The compaction mark is the app's line, as the transcript's status lines are: no copy carries it.
        for m in messages where !m.isQuietReply && m.compacted == nil {
            if detail == .conversation, m.kind != nil || interim.contains(m.id) { continue }
            if detail == .handover, m.kind == .thinking { continue }
            // One short line where another model took over, above the turn it answered (the transcript's ModelLine).
            if let model = changes[m.id] {
                out.append("*" + String(format: ModelLine.markdown, name(model)) + "*")
                lastRole = nil
            }
            if m.role != lastRole {
                out.append(m.role == .user ? (m.auto == true ? "## User (sent by the app)" : "## User") : "## Assistant")
                lastRole = m.role
            }
            switch m.kind {
            case nil:
                var parts: [String] = []
                if let q = m.quote, !q.isEmpty { parts.append(quoted(q)) }
                let text = m.text.trimmingCharacters(in: .newlines)
                if !text.isEmpty { parts.append(text) }
                if !m.attachments.isEmpty {
                    parts.append("Attachments:\n" + m.attachments.map { "- " + $0 }.joined(separator: "\n"))
                }
                if !parts.isEmpty { out.append(parts.joined(separator: "\n\n")) }
            case .thinking:
                let t = m.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !t.isEmpty else { continue }
                out.append(quoted("**Thinking**\n\n" + t))
            case .tool:
                guard let s = m.tool else { continue }
                if detail == .handover {
                    // The step as the transcript's summary line names it: verb and object, nothing it read or wrote.
                    out.append("- " + s.verb + (s.detail.isEmpty ? "" : " " + code(s.detail)) + (s.failed ? " (failed)" : ""))
                    continue
                }
                var head = "**" + s.verb + "**"
                if !s.detail.isEmpty { head += " " + code(s.detail) }
                if s.failed { head += " (failed)" }
                var block = [head]
                let input = s.input.trimmingCharacters(in: .newlines)
                if !input.isEmpty, input != s.detail { block.append(fenced(input, language: isDiff(input) ? "diff" : "")) }
                if let o = s.output?.trimmingCharacters(in: .newlines), !o.isEmpty {
                    block.append("Output:\n" + fenced(o, language: ""))
                }
                out.append(block.joined(separator: "\n\n"))
            }
        }
        return out.joined(separator: "\n\n") + "\n"
    }

    /// The model's words in each turn that are not its final answer: the prose before the turn's last work step, or,
    /// when no prose follows that step, all but the last prose piece.
    static func interimNarration(_ messages: [Message]) -> Set<UUID> {
        var out: Set<UUID> = []
        var turn: [Message] = []
        func close() {
            let prose = turn.filter { $0.kind == nil && !$0.isQuietReply }
            // A work step is a tool call: thinking that came after the answer (before a closing line) made all the
            // answer's prose before it read as interim.
            if let lastStep = turn.lastIndex(where: { $0.kind == .tool }) {
                let after = turn[(lastStep + 1)...].filter { $0.kind == nil && !$0.isQuietReply }
                let keep = after.isEmpty ? prose.last.map { [$0.id] } ?? [] : after.map(\.id)
                for m in prose where !keep.contains(m.id) { out.insert(m.id) }
            }
            turn = []
        }
        for m in messages {
            if m.role == .user { close() } else { turn.append(m) }
        }
        close()
        return out
    }

    /// Each line with «> » before it (an empty line as «>»).
    static func quoted(_ s: String) -> String {
        s.components(separatedBy: "\n").map { $0.isEmpty ? ">" : "> " + $0 }.joined(separator: "\n")
    }

    /// A fence longer than any run of backticks inside, so the content never closes it early.
    static func fenced(_ s: String, language: String) -> String {
        let fence = String(repeating: "`", count: max(3, longestRun(of: "`", in: s) + 1))
        return fence + language + "\n" + s + "\n" + fence
    }

    /// Inline code that survives backticks inside.
    static func code(_ s: String) -> String {
        let n = longestRun(of: "`", in: s) + 1
        let tick = String(repeating: "`", count: n)
        let pad = s.hasPrefix("`") || s.hasSuffix("`") ? " " : ""
        return tick + pad + s + pad + tick
    }

    private static func longestRun(of c: Unicode.Scalar, in s: String) -> Int {
        var best = 0, run = 0, s = s
        s.makeContiguousUTF8()
        // By bytes: by characters a long chat's copy held the window half a second.
        let c = UInt8(ascii: c)
        for ch in s.utf8 { if ch == c { run += 1; best = max(best, run) } else { run = 0 } }
        return best
    }

    /// An edit's input as WorkSteps writes it: unified-diff lines.
    private static func isDiff(_ s: String) -> Bool {
        let lines = s.split(separator: "\n", omittingEmptySubsequences: false)
        let marked = lines.filter { $0.hasPrefix("+") || $0.hasPrefix("-") || $0.hasPrefix("@@") }.count
        return lines.count > 1 && marked * 2 >= lines.count
    }
}

/// Where the model changed in a chat (one chat may move between Claude, Gemini and Codex): a
/// quiet centred line above the first message of a turn answered by another model than the turn before it, drawn as the
/// time line (TimeLine) and holding the model's name as the picker names it. Known only from the user's messages that carry the
/// model they were sent to (Message.model): an older chat says nothing.
enum ModelLine {
    /// Copy Chat with Steps's and Copy Chat's line: «*Model: Gemini 4 Neon*».
    static let markdown = "Model: %@"

    /// The message ids that begin a turn on another model than the turn before, with that model's id.
    static func changes(_ messages: [Message], before: String? = nil) -> [UUID: String] {
        var out: [UUID: String] = [:]
        var last = before
        for m in messages where m.role == .user {
            guard let model = m.model else { continue }
            if let last, last != model { out[m.id] = model }
            last = model
        }
        return out
    }

    /// The model the turn before message `index` was sent to, if known.
    static func previous(_ messages: [Message], before index: Int) -> String? {
        var i = index - 1
        while i >= 0 {
            if messages[i].role == .user, let m = messages[i].model { return m }
            i -= 1
        }
        return nil
    }
}

/// The conversation handed to another provider's model when a chat moves to it
/// (ChatController.setModel): the part that model has not seen, as one block before the first message sent after the
/// switch, in a plainly named tag under one sentence saying what it is and nothing more (each CLI has its own system
/// prompt; the block is context, not instructions). Inside: Copy Chat with Steps's Markdown at the handover detail (the user's
/// messages and every prose piece in order under who said them, attachments as paths, each step as its one line, no
/// thinking or outputs). The block is the app's: never shown, stored or copied as the user's text.
/// Size: at most half of the target model's context window, estimated at one token per three bytes of UTF-8 (a
/// conservative figure: English runs about four characters a token, Cyrillic about two to three, i.e. 4-6 bytes); a
/// longer conversation loses its oldest messages whole, and the block says how many.
enum Handover {
    static let tag = "conversation_so_far"
    static let whole = "This is the conversation so far in this chat, held with another model. Continue it."
    static let missed = "This is the part of the conversation in this chat that you have not seen, held with another model. Continue it."
    static let leftOut = "The first %d messages are left out."
    /// The window assumed for a model whose window no engine has reported yet: the smallest the three providers offer
    /// today (Claude's 200K; Gemini 1M, Codex about 272K), so the bound errs on the small side.
    static let defaultWindow = 200_000

    static func tokens(_ s: String) -> Int { (s.utf8.count + 2) / 3 }

    /// The block for `messages` (the part to hand over), or nil when there is nothing in it; `missed`: the target's own
    /// session saw the rest.
    /// `modelBefore`: the model of the turn before `messages` (a later part of the chat), so the first turn of another
    /// model is named there too.
    static func block(_ messages: [Message], missed: Bool, window: Int, name: (String) -> String = { $0 },
                      modelBefore: String? = nil) -> String? {
        let shown = messages.filter { !$0.isQuietReply && $0.kind != .thinking }
        guard shown.contains(where: { $0.kind == nil || $0.kind == .tool }), !shown.isEmpty else { return nil }
        let budget = max(1, window / 2)
        // Whole messages from the front until it fits; a step or prose of the model never stands without the message
        // of the user's it answered when that message could still fit, so the cut moves on to the next message of the user's.
        // A first guess from the messages' own sizes (an underestimate: headings and marks come on top), so a long chat
        // is rendered a few times, not once per message it drops.
        let sizes = shown.map { m in
            m.text.utf8.count + (m.quote?.utf8.count ?? 0) + m.attachments.reduce(0) { $0 + $1.utf8.count + 3 }
                + (m.tool.map { $0.verb.utf8.count + $0.detail.utf8.count + 8 } ?? 0)
        }
        var from = shown.count, sum = 0
        while from > 0, (sum + sizes[from - 1]) / 3 <= budget { from -= 1; sum += sizes[from] }
        from = min(from, shown.count - 1)
        while from > 0, from < shown.count - 1, shown[from].role != .user { from += 1 }
        while true {
            let part = Array(shown[from...])
            let dropped = shown[..<from].filter { $0.kind == nil }.count
            var body = ChatMarkdown.markdown(title: "", messages: part, detail: .handover, name: name,
                                             modelBefore: ModelLine.previous(shown, before: from) ?? modelBefore)
                .trimmingCharacters(in: .newlines)
            if dropped > 0 { body = String(format: leftOut, dropped) + "\n\n" + body }
            let text = (missed ? Handover.missed : Handover.whole) + "\n\n<" + tag + ">\n" + body + "\n</" + tag + ">"
            if tokens(text) <= budget || from >= shown.count - 1 { return text }
            from += 1
            while from < shown.count - 1, shown[from].role != .user { from += 1 }
        }
    }
}
