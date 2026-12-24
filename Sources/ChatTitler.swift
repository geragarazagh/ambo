// A chat's title, written by the smallest model of the chat's own provider, and written again as the chat goes on: at
// the user's messages 1, 2, 3, 5, 8, 13, 21, 34 and 55 (nine times at most, ever rarer), so the list says what is being done
// there now, not what the first message happened to be (his word 2026-12-20). The model keeps the title while it still fits.
// Until the model names it the chat is called by the beginning of the first sentence (Chat.autoTitle), and so it stays while the
// subject is not clear: the model then answers «?» and is asked again at the next of those messages (his word 2026-12-20: no name
// of a model's until the model itself sees what the chat is about). A short message («yes», «look») or files alone wait for the
// answer. One or two everyday words, three at most, within 32 characters, in the chat's language, naming the thing and never the
// conversation («Greeting»); an answer over the limits is dropped. A title the user gave is never touched (Chat.autoTitle). A title
// is for eyes only: a chat is known everywhere by its id, its session by the provider's. The session carries the title too
// (Engine.rename), so other sessions and `/resume` show the name the list shows. Native provider titles are ignored so every chat keeps
// this format. Each provider names its own chats
// («Claude: Haiku; Gemini: Hydrogen; Codex: its own small one»): a person with only Antigravity or only Codex gets titles
// too, nobody's other plan is spent behind their back, and a chat's words go to no other company than the chat's own.
// One small headless request through the provider's official CLI on the person's own sign-in, leaving no session behind:
// - Claude Code: `claude -p --model haiku`, no tools, no settings, no CLAUDE.md, no MCP, `--no-session-persistence`.
//   Measured ~670 input tokens, ~2 s.
// - Antigravity: `agy -p … --model <smallest>-<lowest effort> --output-format json --disable-slash-commands`; its
//   answer is {status, response, conversation_id, usage}. agy 1.5.25 has no switch against saving, so the conversation
//   it saved (544 KB each) is deleted right after with its own command, `agy conversations clean -y ID`. The message
//   must stand in the prompt itself (print mode does not read it from standard input). Measured on Hydrogen
//   low: ~2.2 s, ~20 300 input tokens (agy's own prompt and the person's GEMINI.md come with every request), four
//   requests did not move the 5-hour or the weekly figure by a whole percent. A headless call as a tool is what
//   Antigravity's terms allow (PLAN.md, «Terms checked»); one per new chat is such a call, not a loop.
// - Codex: `codex exec --ephemeral` («Run without persisting session files to disk») in a read-only sandbox, the answer
//   on standard output. Written from `codex exec --help` (0.177.0); no real request ran (no sign-in was available).
// Which model is the smallest: neither `agy models` nor Codex's model/list says a size or a price, so the order of each
// maker's small families is written here (`small`), and the first listed model of the first family found is taken at
// its lowest effort; Claude's alias «haiku» follows its family by itself. When a maker renames its small family the
// list here is to be extended; until then that provider's chats keep their first-message titles: a large model is never
// spent on a title. Any failure, a provider not signed in, or no small model listed leaves the title the first message
// gave; chats that already have a title keep it.
import Foundation

enum ChatTitler {
    static let model = "haiku"
    /// Longer answers are dropped.
    static let maxLength = 32
    /// The user's messages at which a title is written, first to last (the head comment).
    static let at = [1, 2, 3, 5, 8, 13, 21, 34, 55]

    /// A title is due: `messages` of the user's, `times` written already.
    static func due(messages: Int, times: Int) -> Bool { times < at.count && messages >= at[times] }
    /// A first message shorter than this (e.g. "hi", "look", or attachments-only) waits for the first assistant answer.
    static let minImmediateChars = 15

    static func needsAnswer(user: String) -> Bool {
        user.trimmingCharacters(in: .whitespacesAndNewlines).count < minImmediateChars
    }

    /// A title has this many words at most; a longer answer is no title (`named`).
    static let maxWords = 3

    // Begins with PastSessions.ownRequest, by which the search over sessions knows and leaves out these.
    static let instructions = """
        You name chats in a narrow chat list. The name is the thing the chat is about, in one or two plain everyday words, \
        three at most, up to 32 characters, in the language the user writes in, whichever it is, first letter \
        capitalized: "Ambo icon", "Binance taxes", "API errors", "Чехол для iPhone". Longer names are thrown away.
        Name the thing, never the conversation: no greeting, start of work, question, request, help, discussion, summary, \
        overview, continuation, task list, and not that a photo, video or file was sent. A name that would fit almost any \
        chat ("Good morning", "Project work", "New tasks") is no name.
        If what you read does not yet say what the chat is about (a greeting, "look at this", a question about tasks in \
        general, a file with no word on what it is for), make nothing up: reply with a single question mark. The chat then \
        keeps the user's own first words as its name and you are asked again later.
        If a current name is given, repeat it exactly as long as the chat is still about that thing, also when you could \
        word it better; give another only when the chat has moved to another thing.
        Reply with the name alone: no quotes, no period, no colon, no emoji, no label.
        """

    /// What the model reads: the first message (and the first assistant reply when the start was too short), cut short,
    /// plus the titles of the newest chats so a new one differs from them.
    /// `current` and `recent`: a chat that has gone on, its title now and the user's latest messages after the first.
    static func prompt(user: String, assistant: String? = nil, taken: [String] = [], current: String? = nil,
                       recent: [String] = []) -> String {
        let list = taken.isEmpty ? "" : "Titles already in the list; yours must differ from each of them, by what this chat is about:\n"
            + taken.prefix(20).map { "- " + $0 }.joined(separator: "\n") + "\n\n"
        var body = list + (current.map { "Current title: " + $0 + "\n\n" } ?? "")
            + (recent.isEmpty ? "User:\n" : "The chat's first message:\n") + String(user.prefix(recent.isEmpty ? 2000 : 500))
        if !recent.isEmpty {
            body += "\n\nThe user's latest messages, oldest first:\n" + recent.map { "- " + String($0.prefix(700)) }.joined(separator: "\n")
        }
        if let a = assistant?.trimmingCharacters(in: .whitespacesAndNewlines), !a.isEmpty {
            body += "\n\nAssistant:\n" + String(a.prefix(1500))
        }
        return body
    }

    /// The newest chats' titles, for `prompt`: only those of the chat's own provider, or a title made of one maker's chat
    /// (its first words, often) went to another.
    @MainActor static func taken(except id: UUID) -> [String] {
        let provider = Store.shared.chat(id)?.provider
        return Store.shared.all.filter { $0.id != id && !$0.title.isEmpty && $0.provider == provider }
            .sorted { $0.updated > $1.updated }.prefix(20).map(\.title)
    }

    static func arguments() -> [String] {
        ["-p", "--model", model, "--no-session-persistence", "--setting-sources", "", "--tools", "",
         "--strict-mcp-config", "--disable-slash-commands", "--output-format", "json",
         "--system-prompt", instructions]
    }

    /// Each maker's small families, smallest first, as words of a model's id (the head comment says why a written list).
    static let small: [Provider: [String]] = [
        .gemini: ["flash-lite", "flash", "hydrogen"],
        .codex: ["luna", "nano", "mini", "terra"],
    ]

    /// The model a provider's titles are asked of, as its CLI takes it: Claude's alias; for the others the first listed
    /// model of the smallest family found, at its lowest effort (Antigravity's ids carry the effort: «…-hydrogen-low»).
    /// Antigravity also serves other makers' models from a small pool of their own: only its Gemini models count.
    /// nil: none of the small families is listed.
    static func smallest(_ provider: Provider, among models: [ModelInfo]) -> (model: String, effort: String?)? {
        if provider == .claude { return (model, nil) }
        let own = models.filter { $0.provider == provider && (provider != .gemini || $0.engineID.hasPrefix("gemini")) }
        for word in small[provider] ?? [] {
            guard let m = own.first(where: { $0.engineID.split(separator: "-").joined(separator: "-").contains(word) }) else { continue }
            let effort = m.efforts.first
            if provider == .gemini { return (effort.map { m.engineID + "-" + $0 } ?? m.engineID, nil) }
            return (m.engineID, effort)
        }
        return nil
    }

    /// The whole request of a provider that takes no separate system prompt: the instructions, then the message.
    static func whole(_ prompt: String) -> String { instructions + "\n\n" + prompt }

    /// The command line of one title request (after the CLI's own path) and what goes to its standard input.
    static func request(_ provider: Provider, model: String, effort: String?, prompt: String) -> (arguments: [String], stdin: Data?) {
        switch provider {
        case .claude:
            return (arguments(), Data(prompt.utf8))
        case .gemini:
            return (["-p", whole(prompt), "--model", model, "--output-format", "json", "--disable-slash-commands"], nil)
        case .codex:
            var a = ["exec", "--ephemeral", "--skip-git-repo-check", "--sandbox", "read-only", "--color", "never", "--model", model]
            if let effort { a += ["-c", "model_reasoning_effort=\(effort)"] }
            // Through standard input («-»), not the command line, which every account of the Mac can read in `ps`.
            return (a + ["-"], Data(whole(prompt).utf8))
        }
    }

    /// A provider's answer to a title request: the text, and for Antigravity the conversation it saved (to delete).
    static func answer(_ provider: Provider, _ data: Data) -> (text: String?, conversation: String?) {
        switch provider {
        case .claude:
            return (result(data), nil)
        case .gemini:
            guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return (nil, nil) }
            let id = o["conversation_id"] as? String
            guard o["status"] as? String == "SUCCESS", let r = o["response"] as? String else { return (nil, id) }
            return (r, id)
        case .codex:
            let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return (text.isEmpty ? nil : text, nil)
        }
    }

    /// Antigravity's own command that deletes one saved conversation.
    static func forget(conversation id: String) -> [String] { ["conversations", "clean", "-y", id] }

    /// The model's answer as a title: one line, no wrapping quotes or end punctuation; nil when nothing usable is left.
    /// The title without one pair of quotes around the whole of it: «…», "…", “…”, „…“, '…'; nested quotes inside stay.
    static func unwrap(_ s: String) -> String {
        let pairs: [(Character, Character)] = [("«", "»"), ("\"", "\""), ("“", "”"), ("„", "“"), ("'", "'")]
        guard s.count >= 2, let f = s.first, let l = s.last, pairs.contains(where: { $0.0 == f && $0.1 == l }) else { return s }
        let inner = String(s.dropFirst().dropLast())
        // «Crash «Movie»»: the first « opens the whole and the last » closes it only when the inner quotes balance.
        if f == "«" { var depth = 0
            for ch in inner { if ch == "«" { depth += 1 } else if ch == "»" { depth -= 1; if depth < 0 { return s } } }
            if depth != 0 { return s }
        }
        return inner
    }

    /// What came of a request: a title, or the model's word that the subject is not clear yet. A failed request is nil.
    enum Named: Equatable, Sendable { case title(String), unclear }
    static func named(_ raw: String) -> Named? {
        // The answer may come wrapped («"?"», «?.») and once in a while with a reason after it.
        let line = (raw.split(whereSeparator: \.isNewline).first.map(String.init) ?? "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "`*\"«». ").union(.whitespaces))
        if line.hasPrefix("?") { return .unclear }
        guard let t = clean(raw) else { return nil }
        // Over the limits it is dropped, not cut: the user's own first words are a better name than a piece of a sentence.
        let words = t.split(separator: " ").filter { $0.contains { $0.isLetter || $0.isNumber } }.count
        return t.count <= maxLength && words <= maxWords ? .title(t) : .unclear
    }

    static func clean(_ raw: String) -> String? {
        var s = raw.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        s = s.trimmingCharacters(in: .whitespaces)
        for prefix in ["Title:", "title:", "Название:"] where s.hasPrefix(prefix) { s = String(s.dropFirst(prefix.count)) }
        // Markdown marks and spaces go from both ends; a quote only as a wrapping pair, so a title ending in a quoted
        // word keeps its closing quote («Script crash «Movie»» lost its last »).
        let marks = CharacterSet(charactersIn: "`*#").union(.whitespaces)
        s = Self.unwrap(s.trimmingCharacters(in: marks)).trimmingCharacters(in: marks)
        while let last = s.last, ".!,;:".contains(last) { s.removeLast() }
        s = Self.unwrap(s.trimmingCharacters(in: marks)).trimmingCharacters(in: marks)
        return s.isEmpty ? nil : s
    }

    /// The `result` of the CLI's JSON answer, when the request succeeded.
    static func result(_ data: Data) -> String? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (o["is_error"] as? Bool) != true, let r = o["result"] as? String else { return nil }
        return r
    }

    /// Asks the chat's own provider for a title off the main thread; `done` gets it on the main actor, or nil.
    @MainActor static func make(provider: Provider = .claude, user: String, assistant: String? = nil, taken: [String] = [],
                                current: String? = nil, recent: [String] = [],
                                done: @escaping @MainActor @Sendable (Named?) -> Void) {
        // A test build asks a real model only when a check needs the real request (AMBO_LIVE_TITLES=1).
        if TestBuild.on, ProcessInfo.processInfo.environment["AMBO_LIVE_TITLES"] == nil { done(nil); return }
        let binary: String?
        switch provider {
        case .claude: binary = EngineBinary.claude()
        case .gemini: binary = EngineBinary.agy()
        case .codex: binary = EngineBinary.codex()
        }
        guard let binary, let pick = smallest(provider, among: Catalog.models) else { done(nil); return }
        let req = request(provider, model: pick.model, effort: pick.effort, prompt: prompt(user: user, assistant: assistant, taken: taken,
                                                                                                 current: current, recent: recent))
        Task.detached(priority: .utility) {
            // The login shell's environment is read here, off the main thread (it can take seconds the first time).
            let env = provider == .claude ? EngineEnvironment.claude : EngineEnvironment.base
            let out = OneShot.run(binary, req.arguments, stdin: req.stdin, environment: env, timeout: 60)
            let a: (text: String?, conversation: String?) = out.map { answer(provider, $0.stdout) } ?? (nil, nil)
            // Whatever the request's end, the conversation agy saved for it goes.
            // The folder of its steps is left by agy's own clean (SessionFiles); a clean that failed is tried again there.
            if provider == .gemini, let id = a.conversation {
                let gone = OneShot.run(binary, forget(conversation: id), environment: env, timeout: 30)?.status == 0
                SessionFiles.removeBrain(id)
                if !gone { await MainActor.run { SessionFiles.forgetLater(.gemini, session: id) } }
            }
            let title = (out?.status == 0 ? a.text : nil).flatMap(named)
            await MainActor.run { done(title) }
        }
    }
}
