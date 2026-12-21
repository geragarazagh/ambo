import Foundation

// What Ambo knows about each provider's compaction and prompt cache, from the makers' own documents only (a «compact» offer when the context is nearly full; a soft notice when the user comes back after the cache has gone;
// and the idle compaction Claude Code makes by itself in a terminal, IdleMode below). Where a maker documents no compaction Ambo can ask for, its chats get no offer; where
// it documents no cache lifetime, no notice: nothing unverified is shown as a cause. Read from those documents in December 2026:
//
// - Claude Code compacts by itself near the auto-compact window: «Current models with a native 1M window compact near
//   400K tokens by default … On `auto` at 400K, compaction runs at about 367K tokens»; «Sonnet 4.6 and Opus 4.6 without
//   extended context compact at the 200K boundary» (code.claude.com/docs/en/model-config, «Default auto-compact
//   thresholds»). The window is the person's to move: `autoCompactWindow` in settings.json, or
//   CLAUDE_CODE_AUTO_COMPACT_WINDOW, which «takes precedence over the command, the flag, and the `autoCompactWindow`
//   setting»; DISABLE_AUTO_COMPACT=1 turns it off and DISABLE_COMPACT=1 turns off «all compaction, including
//   `/compact`» (code.claude.com/docs/en/env-vars).
// - `/compact` is sent as the message itself: «To run a command, start your prompt string with `/<name>` … Commands that
//   act on conversation history, such as `/compact`, need prior messages to work with»; the stream then carries a
//   `system` line of subtype `compact_boundary` with `compact_metadata.pre_tokens` and `trigger` («manual»), and «A
//   `compact_boundary` message only arrives when compaction ran … The result text then carries the reason, for example
//   `Not enough messages to compact.`» (code.claude.com/docs/en/agent-sdk/slash-commands).
// - The cache: «For subscription users within included usage, Claude Code requests the 1-hour TTL automatically on the
//   main conversation»; otherwise «the default 5 minutes» (code.claude.com/docs/en/env-vars, ENABLE_PROMPT_CACHING_1H);
//   «your first message after a break longer than the cache lifetime misses the cache» (code.claude.com/docs/en/costs).
// - Antigravity: «Antigravity automatically compacts older turns when a conversation approaches the model's context
//   limit, and `/compact` lets you trigger that same checkpointing step on demand»; bare `/compact` compacts and stops
//   (antigravity.google/docs/commands/compact). Over ACP, the protocol Ambo speaks to `agy`, it lists `compact` among
//   its available commands (asked live 2026-12-15, agy 1.5.30: session/new, then available_commands_update).
//   AGY_CLI_AUTO_COMPACT_OVERRIDE moves the point: «a token count (`700000`), a `K` or `M` shorthand (`800K`, `0.5M`),
//   or a percentage (`80%`)» (its 1.5.15 notes). No idle compaction and no cache lifetime documented: no idle notice.
// - Codex: the app-server's generated schema has `thread/compact/start {threadId}` and a `contextCompaction` item, but
//   its README documents neither, nor the auto-compact point or a cache lifetime, and nothing of it can be tried here
//   (no Codex sign-in): no offer, no notice, until it is checked. (OpenAI's own Python SDK calls it,
//   `thread_compact`, so it is the route once a Codex account can try it.)
//
// The offer's words are simple («Context 84% full»), and Compact does not compact at once: it chooses
// compaction for the next message (switchable until it is sent), which runs right before that message goes.
enum Compaction {
    enum Words {
        /// How far the conversation is on the way to the provider's own compaction (simpler than
        /// Claude Code's «Context left until auto-compact: 5%»).
        static let offer = "Context %d%% full"
        static let action = "Compact"
        /// Compact chosen for the next message, and the word that takes it back.
        static let armed = "Compacts before your next message"
        static let cancel = "Cancel"
        /// While it runs and after it, Claude Code's own words («Compacting conversation…», «Conversation compacted»).
        static let running = "Compacting conversation"
        static let done = "Conversation compacted"
        static let idle = "Idle %@ · the next message re-reads %@ tokens"
    }

    /// The message that asks the provider to compact (sent as the app's own: Message.auto); nil: none Ambo can ask for.
    static func command(_ p: Provider) -> String? {
        switch p {
        case .claude: return env["DISABLE_COMPACT"] == "1" ? nil : "/compact"
        case .gemini: return "/compact"
        case .codex: return nil
        }
    }

    /// «/compact», alone or with instructions after it, as the user types it or takes it from the «/» list (Slash.swift): it
    /// takes Compact's road (ClaudeEngine.send).
    static func isCommand(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return t == "/compact" || t.hasPrefix("/compact ") || t.hasPrefix("/compact\n")
    }

    /// The token count at which the provider compacts by itself, for a model whose window it reported; nil: unknown or
    /// off. Claude: the auto-compact window (the person's setting, else 400K, and never past the model's own window),
    /// of which compaction runs at about 367/400.
    static func autoPoint(_ p: Provider, window: Int) -> Int? {
        guard window > 0 else { return nil }
        switch p {
        case .claude:
            guard env["DISABLE_AUTO_COMPACT"] != "1" else { return nil }
            let set = env["CLAUDE_CODE_AUTO_COMPACT_WINDOW"].flatMap(tokens) ?? settingsWindow ?? defaultWindow
            return Int(Double(min(set, window)) * runsAt)
        case .gemini:
            // «approaches the model's context limit»: the window itself, unless the person moved it.
            guard let o = env["AGY_CLI_AUTO_COMPACT_OVERRIDE"]?.trimmingCharacters(in: .whitespaces), !o.isEmpty else { return window }
            if o.hasSuffix("%"), let pc = Double(o.dropLast()), pc.isFinite { return Int(Double(window) * min(max(pc, 0), 100) / 100) }
            return tokens(o).map { min($0, window) } ?? window
        case .codex: return nil
        }
    }
    static let defaultWindow = 400_000
    /// «On `auto` at 400K, compaction runs at about 367K tokens.»
    static let runsAt = 367.0 / 400.0

    /// The offer shows from this share of the way to the automatic point: comfortably before it (on a 1M-window model
    /// about 294K of the 367K; on a 200K one about 147K), so the user can compact on their own terms, with a turn or two of room
    /// left: one turn reading a few large files can add tens of thousands of tokens.
    static let offerShare = 0.8

    /// How full the context is on the way to the automatic point, in percent, when the offer applies; nil when not.
    /// `reported`: the point the CLI itself named (Claude Code's get_context_usage; 0 = it never compacts by itself),
    /// which wins: Claude's point depends on its version and the session (967K on 2.1.332, where the
    /// documented «about 367K» made the line say «100% full» in a 501K chat). A Claude chat whose CLI has not named it
    /// yet gets no offer rather than a guess.
    static func percentFull(_ p: Provider, used: Int?, window: Int, reported: Int? = nil) -> Int? {
        let point: Int?
        if let reported { point = reported > 0 ? reported : nil } else { point = p == .claude ? nil : autoPoint(p, window: window) }
        guard LongMode.current == .ask, command(p) != nil, let used, let point, point > 0,
              Double(used) >= Double(point) * offerShare else { return nil }
        return min(100, Int((Double(used) * 100 / Double(point)).rounded()))
    }

    /// The prompt cache's life for the chat's main conversation, as documented; nil: not documented. Claude: an hour on
    /// a subscription's included usage; on an API key five minutes; on usage credits five minutes too, which Ambo cannot
    /// see, so there the notice may come later than the cache went, never early.
    static func cacheLifetime(_ p: Provider) -> TimeInterval? {
        switch p {
        case .claude:
            // settings.json's `env` is Claude Code's environment too, over the login shell's.
            let settings = claudeSettings
            let own = (settings?["env"] as? [String: Any])?.compactMapValues { $0 as? String } ?? [:]
            let env = env.merging(own) { _, new in new }
            if let t = env["CLAUDE_CODE_PROMPT_CACHE_TTL"] { return t == "5m" ? 300 : 3600 }
            if env["FORCE_PROMPT_CACHING_5M"] == "1" { return 300 }
            if env["ENABLE_PROMPT_CACHING_1H"] == "1" { return 3600 }
            // Claude Code takes a key (the variable, or settings.json's apiKeyHelper) or a cloud provider before the sign-in
            // (`claude auth status`: authMethod api_key), and there the cache lives five minutes: the idle compaction timed
            // for an hour would read everything again at full price.
            let set = { (k: String) in env[k].map { !$0.isEmpty && $0 != "0" && $0.lowercased() != "false" } ?? false }
            if set("ANTHROPIC_API_KEY") || set("ANTHROPIC_AUTH_TOKEN") || set("CLAUDE_CODE_USE_BEDROCK")
                || set("CLAUDE_CODE_USE_VERTEX") || (settings?["apiKeyHelper"] as? String)?.isEmpty == false { return 300 }
            return 3600
        case .gemini, .codex: return nil
        }
    }

    /// Settings ▸ Chats ▸ Compact long chats (his word 2026-12-20):
    /// - automatic: the provider compacts by itself near the full context, with nothing said before;
    /// - ask: the offer on the line (percentFull) as well, the default;
    /// - never: no offer, and Claude Code's own switch off (DISABLE_AUTO_COMPACT=1, its settings reference). Antigravity has
    ///   none, so there it still compacts near the model's limit.
    enum LongMode: String, CaseIterable {
        case automatic, ask, never
        // nosemgrep (the name of a settings key, not a secret)
        static let key = "compactLongChats"
        static var current: LongMode { UserDefaults.standard.string(forKey: key).flatMap(LongMode.init(rawValue:)) ?? .ask }
    }
    /// What Ambo does with a Claude chat left idle (`ambo-cli idle-compact`).
    /// Claude Code compacts an idle conversation by itself only in a live terminal («After about 54 minutes idle, a
    /// conversation of 200K tokens or more gets compacted, just ahead of the one-hour prompt cache expiry», its changelog
    /// 2026-10-14); measured 2026-12-15: a `claude -p` stream-json session, Ambo's route, held 183K tokens for 65 minutes
    /// and never compacted. So Ambo sends the same `/compact` at the same moment:
    /// - expire: before the cache's end, as Claude Code does (the default, as it is Claude Code's);
    /// - comeBack: nothing while the user is away; when they come back past the cache's life, the next message compacts first
    ///   (Compact is already chosen on the line, Cancel takes it back);
    /// - never.
    /// `"idleCompaction": false` in Claude Code's settings.json, the person's own word to Claude Code, makes the default
    /// never; a choice made in Ambo wins over it.
    enum IdleMode: String, CaseIterable {
        case expire, comeBack = "come-back", never
        // nosemgrep (the name of a settings key, not a secret)
        static let key = "idleCompaction"
        static var current: IdleMode {
            get {
                if let raw = UserDefaults.standard.string(forKey: key), let m = IdleMode(rawValue: raw) { return m }
                return claudeSettings?["idleCompaction"] as? Bool == false ? .never : .expire
            }
            // nosemgrep (a setting of the app, not sensitive data)
            set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
        }
    }

    /// The context an idle compaction needs, as Claude Code counts it: 200K, moved by CLAUDE_CODE_IDLE_COMPACT_MIN_TOKENS,
    /// never under 100K («Values below `100000` are raised to `100000`», its settings reference).
    static var idleCompactMinTokens: Int {
        max(100_000, env["CLAUDE_CODE_IDLE_COMPACT_MIN_TOKENS"].flatMap { Int($0) } ?? 200_000)
    }

    /// How long after the last turn the idle compaction goes: Claude Code's «about 54 minutes» of its one-hour cache;
    /// nil where the cache lives five minutes (Claude Code itself compacts idle only on the one-hour cache).
    static func idleCompactAfter(_ p: Provider) -> TimeInterval? {
        guard p == .claude, cacheLifetime(p) == 3600 else { return nil }
        return 54 * 60
    }

    /// Below this the notice stays quiet: a fresh Claude Code session alone (its system prompt and tools) is about
    /// 20K tokens, so 50K is where the conversation itself, not the CLI's fixed prompt, is most of what is re-read.
    static let idleMinTokens = 50_000

    /// «1h 12m», «45m», «2d 3h».
    static func span(_ t: TimeInterval) -> String {
        let m = max(0, Int(t / 60))
        if m < 60 { return "\(m)m" }
        if m < 24 * 60 { return "\(m / 60)h" + (m % 60 > 0 ? " \(m % 60)m" : "") }
        return "\(m / 1440)d" + ((m / 60) % 24 > 0 ? " \((m / 60) % 24)h" : "")
    }

    static func number(_ n: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.locale = Locale(identifier: "en_US")
        return f.string(from: NSNumber(value: n)) ?? String(n)
    }

    /// As the CLIs get it: the login shell's, where the person's exports are (an app opened from the Dock has none of them,
    /// so DISABLE_COMPACT in ~/.zshrc was not seen here).
    private static var env: [String: String] { EngineEnvironment.ready ?? [:] }

    /// Claude Code's settings.json, read when asked: the user may change it at any time.
    private static var claudeSettings: [String: Any]? {
        guard let data = FileManager.default.contents(atPath: ClaudeRegistry.root + "/settings.json") else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// settings.json's `autoCompactWindow` (a number, or «500k», «1M»).
    private static var settingsWindow: Int? {
        guard let o = claudeSettings else { return nil }
        if let n = o["autoCompactWindow"] as? Int { return n }
        return (o["autoCompactWindow"] as? String).flatMap(tokens)
    }

    /// «500k», «1M», «400000» → tokens; «auto» and anything else → nil.
    static func tokens(_ s: String) -> Int? {
        let t = s.trimmingCharacters(in: .whitespaces).lowercased()
        if let n = Int(t) { return n }
        // Int(_: Double) traps on a value it cannot hold («infk», «nan%», «1e30m»): such a value is no count.
        if t.hasSuffix("k"), let n = Double(t.dropLast()) { return Int(exactly: (n * 1_000).rounded(.towardZero)) }
        if t.hasSuffix("m"), let n = Double(t.dropLast()) { return Int(exactly: (n * 1_000_000).rounded(.towardZero)) }
        return nil
    }
}
