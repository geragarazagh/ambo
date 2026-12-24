// Both providers' plan limits and the tokens spent, for the line under the chat's title («5h 46% · week 12%», % USED,
// never left) and the detail it opens (UsagePopover.swift). The line shows the limits of the chat's
// own provider, always, in an empty chat too; the detail shows Claude and Antigravity one under the other.
//
// Each figure comes from the provider's own CLI and its own usage command, never from a call the app makes itself,
// so Ambo never touches a CLI's credentials and depends on no user script:
// - Claude: `claude -p /usage --output-format json`, Claude Code's /usage run as a local command (measured
//   with Claude Code 2.1.332: local_command "usage", num_turns 0, every token count 0, ~2 s), whose text gives
//   «Current session» (the 5-hour window), «Current week (all models)» and a week per model family where the plan
//   has one («Current week (Fable)»). --no-session-persistence leaves no transcript; --setting-sources project from
//   /tmp leaves the user's hooks unrun. (--bare does not do: it skips the keychain and so the subscription.) The command
//   reads the same usage endpoint Claude Code's /usage always reads.
// - Antigravity: `agy usage --json` (official, 0 tokens), two pools as agy names them («Gemini Models», «Claude and
//   GPT models»), each with a weekly and a 5-hour limit.
// - Codex: `codex app-server`'s account/rateLimits/read (CodexCLI.swift; 0 tokens), each metered limit as Codex names
//   it with its 5-hour and weekly windows; asked only while Codex is installed and signed in.
// Each is fetched at launch, a few seconds after a turn of its provider, every five minutes, and when the detail
// opens; account-wide, so one copy serves every window.
//
// Tokens: read from the CLIs' own local logs, no request at all. Claude Code writes every assistant message with its
// `usage` into ~/.claude/projects/**/*.jsonl (one line per content block, the same message id repeated: counted once);
// agy writes each model step with its token counts into ~/.gemini/antigravity-cli/brain/*/.system_generated/logs/
// transcript.jsonl. Every log is read, for All Time (2.4 GB, a first read ~4 s), once, then only what was
// appended; a log that disappears stays counted through Ambo's archive (UsageHistory).
// Prices: read at run time from the providers' own pricing pages (Prices.swift); a model with no official price shows
// tokens only. The title requests (ChatTitler) are not saved to disk by the CLI and so are not counted (~700 tokens
// each).
import AppKit

// MARK: - limits

struct LimitWindow: Sendable, Equatable, Codable, LimitFigures {
    var used: Double            // percent used, 0...100
    var resets: Date?
    var length: TimeInterval    // the window's length, for how much of it has passed
    /// The provider's own sentence about this window, as it gives it (agy's bucket description: «You have hit your
    /// weekly limit, it refreshes in 2 days, 15 hours. If on a supported paid plan, you can use AI credits…»).
    var note: String?
}

/// A share of a plan whose models draw on the same limits. Claude's plan is one pool; Antigravity has two.
struct LimitPool: Sendable, Equatable, Codable {
    var name: String            // as the provider names it
    var models: [String]        // the models drawing on it, as the provider lists them (display names)
    var fiveHour: LimitWindow?
    var week: LimitWindow?
    /// Antigravity's «the 5-hour limit does not currently apply» (while the weekly one is used up): no figure for it.
    var fiveHourOff = false
    /// agy's own sentence for a window not in effect («the 5-hour limit does not currently apply…»).
    var offNote: String?

    /// «5h 46% · week 12%»; a window not known, not in effect or past its reset is left out, never a dash or a guess
    /// («5h — · week —» reads as broken).
    var line: String {
        let five: String? = fiveHourOff ? nil : fiveHour.map { "5h " + $0.percent }
        let week: String? = self.week.map { "week " + $0.percent }
        return [five, week].compactMap { $0 }.joined(separator: " · ")
    }
}

struct PlanLimits: Sendable, Equatable, Codable {
    var pools: [LimitPool]
    /// What else the usage command says, verbatim, so nothing it returns is dropped (nothing is hidden:
    /// everything the official usage commands return): Claude's first line («You are currently using your
    /// subscription…») in `plan`, its «What's contributing to your usage?» part in `notes`; agy's description of how
    /// its pools work in `notes`.
    var plan: String?
    var notes: String?

    /// Claude's one pool.
    init(fiveHour: LimitWindow?, week: LimitWindow?) {
        pools = [LimitPool(name: "Claude", models: [], fiveHour: fiveHour, week: week)]
    }
    init(pools: [LimitPool]) { self.pools = pools }

    /// Claude's windows (its plan is one pool); AutoResume reads these.
    var fiveHour: LimitWindow? { pools.first?.fiveHour }
    var week: LimitWindow? { pools.first?.week }

    /// The pool a model draws on: the one whose list names it, else the first. Claude's limits name a family («Fable»), its
    /// models a version too («Fable 5.2»), and a family's week stands beside the plan's own windows, which hold for it as well:
    /// then the session's window comes from the plan, and the week is whichever is nearer its end.
    func pool(for modelName: String?) -> LimitPool? {
        guard let main = pools.first, let n = modelName?.lowercased() else { return pools.first }
        func family(_ m: String) -> Bool {
            let f = m.lowercased()
            return n == f || (n.hasPrefix(f + " ") && n.dropFirst(f.count + 1).allSatisfy { $0.isNumber || $0 == "." })
        }
        guard main.models.isEmpty else { return pools.first { $0.models.contains { $0.lowercased() == n } } ?? main }
        guard var p = pools.dropFirst().first(where: { $0.models.contains(where: family) }) else { return main }
        p.fiveHour = p.fiveHour ?? main.fiveHour
        p.fiveHourOff = p.fiveHourOff || main.fiveHourOff
        if let all = main.week, all.used > (p.week?.used ?? -1) { p.week = all }
        return p
    }

    /// What is still true of these figures at `now`: a window whose reset has passed is left out, since its old figure
    /// is known to be wrong (the reset fetch normally replaces it seconds later); nil when nothing is left.
    func shown(at now: Date) -> PlanLimits? {
        func live(_ w: LimitWindow?) -> LimitWindow? { w.flatMap { w in (w.resets.map { $0 > now } ?? true) ? w : nil } }
        let p = pools.map { var p = $0; p.fiveHour = live(p.fiveHour); p.week = live(p.week); return p }
            .filter { $0.fiveHour != nil || $0.week != nil || $0.fiveHourOff }
        guard !p.isEmpty else { return nil }
        var out = self
        out.pools = p
        return out
    }

    var resets: [Date] { pools.flatMap { [$0.fiveHour?.resets, $0.week?.resets] }.compactMap { $0 } }

    /// The answer of `claude -p /usage --output-format json`: its «result» text, one line per limit,
    /// «Current session: 94% used · resets Dec 10 at 2:19pm (Europe/Kiev)», «Current week (all models): 55% used · …»,
    /// «Current week (Fable): 0% used · resets Dec 15 at 4pm (Europe/Kiev)». nil when it is not that answer (an API-key
    /// sign-in has no plan limits, an error).
    static func parse(_ data: Data, now: Date = Date()) -> PlanLimits? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], o["is_error"] as? Bool != true,
              let text = o["result"] as? String else { return nil }
        var main = LimitPool(name: "Claude", models: [])
        var extra: [LimitPool] = []
        let lines = text.components(separatedBy: "\n")
        // The text after the limits (from the first non-empty line past them) is Claude Code's own breakdown of what the
        // usage went to; kept as it is.
        var plan: String?
        var notes: String?
        if let lastLimit = lines.lastIndex(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("Current ") }) {
            let after = lines[(lastLimit + 1)...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            notes = after.isEmpty ? nil : after
            let before = lines[..<lastLimit].map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && !$0.hasPrefix("Current ") }
            plan = before.isEmpty ? nil : before.joined(separator: " ")
        }
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("Current "), let colon = line.firstIndex(of: ":") else { continue }
            let label = String(line[line.index(line.startIndex, offsetBy: 8)..<colon])   // «session», «week (Fable)»
            let rest = line[line.index(after: colon)...]
            guard let pr = rest.range(of: #"[0-9]+(\.[0-9]+)?%"#, options: .regularExpression),
                  let used = Double(rest[pr].dropLast()) else { continue }
            var resets: Date?
            if let r = rest.range(of: "resets ") { resets = claudeReset(String(rest[r.upperBound...]), now: now) }
            if label == "session" {
                main.fiveHour = LimitWindow(used: min(100, used), resets: resets, length: 5 * 3600)
            } else if label.hasPrefix("week") {
                let w = LimitWindow(used: min(100, used), resets: resets, length: 7 * 86400)
                let family = label.range(of: #"\(([^)]*)\)"#, options: .regularExpression).map { String(label[$0].dropFirst().dropLast()) }
                if family == nil || family == "all models" { main.week = w } else if let family {
                    extra.append(LimitPool(name: family, models: [family], week: w))
                }
            }
        }
        guard main.fiveHour != nil || main.week != nil else { return nil }
        var out = PlanLimits(pools: [main] + extra)
        out.plan = plan
        out.notes = notes
        return out
    }

    /// «Dec 10 at 2:19pm (Europe/Kiev)», «Dec 15 at 4pm (Europe/Kiev)», «2:19pm (Europe/Kiev)» → the date, in the year
    /// that puts it nearest after `now` (the text names no year).
    static func claudeReset(_ s: String, now: Date) -> Date? {
        var text = s.trimmingCharacters(in: .whitespaces)
        var zone = TimeZone.current
        if let r = text.range(of: #"\(([^)]*)\)"#, options: .regularExpression) {
            zone = TimeZone(identifier: String(text[r].dropFirst().dropLast())) ?? zone
            text = text[..<r.lowerBound].trimmingCharacters(in: .whitespaces)
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = zone
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        // Missing fields come from today's midnight there: the year (and the day for a time alone), never the minutes.
        f.defaultDate = cal.startOfDay(for: now)
        for format in ["MMM d 'at' h:mma", "MMM d 'at' ha", "MMM d", "h:mma", "ha"] {
            f.dateFormat = format
            guard let d = f.date(from: text.replacingOccurrences(of: "am", with: "AM").replacingOccurrences(of: "pm", with: "PM")) else { continue }
            // defaultDate supplies the missing year (and day); a date well behind now belongs to the next year (or day).
            // A time alone names its next coming: «2:19am» read at 23:00 was this morning's, long past, and the window left the title.
            let behind: TimeInterval = format.hasPrefix("MMM") ? 86400 : 600
            if d < now.addingTimeInterval(-behind), let next = cal.date(byAdding: format.hasPrefix("MMM") ? .year : .day, value: 1, to: d) {
                return next
            }
            return d
        }
        return nil
    }

    /// The answer of `agy usage --json`: status SUCCESS, command.data.groups, each with its models in its description
    /// («Models within this group: Gemini 4 Neon, …») and buckets by window («weekly», «5h») with remaining_fraction
    /// (used = 1 − remaining), reset_time and «disabled» for one not in effect. A window no message has started has a
    /// reset_time of 1970, or (the Gemini pool's 5-hour window, measured with agy 1.5.25) the moment of asking
    /// plus the window's length, moving with the clock on every ask: either is no reset, so not a countdown before the
    /// first message (`now`: when agy answered).
    static func parseAntigravity(_ data: Data, now: Date = Date()) -> PlanLimits? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], o["status"] as? String == "SUCCESS",
              let groups = ((o["command"] as? [String: Any])?["data"] as? [String: Any])?["groups"] as? [[String: Any]] else { return nil }
        var pools: [LimitPool] = []
        for g in groups {
            guard let name = g["name"] as? String else { continue }
            let desc = g["description"] as? String ?? ""
            let list = desc.range(of: ":").map { desc[$0.upperBound...] } ?? ""
            var pool = LimitPool(name: name, models: list.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: "."))) }
                .filter { !$0.isEmpty })
            for b in g["buckets"] as? [[String: Any]] ?? [] {
                let kind = b["window"] as? String
                let length: TimeInterval = kind == "5h" ? 5 * 3600 : 7 * 86400
                let off = b["disabled"] as? Bool ?? false
                guard let rem = (b["remaining_fraction"] as? NSNumber)?.doubleValue else { continue }
                // A full window whose reset stands a whole window ahead (two minutes' slack for the time agy took to
                // answer) is the floating placeholder of one not started.
                let floating = { (d: Date) in rem >= 1 && d.timeIntervalSince(now) > length - 120 }
                let reset = (b["reset_time"] as? String).flatMap(UsageDates.parse)
                    .flatMap { $0.timeIntervalSince1970 > 86400 && !floating($0) ? $0 : nil }
                let w = LimitWindow(used: max(0, min(100, (1 - rem) * 100)), resets: reset, length: length,
                                    note: (b["description"] as? String).flatMap { $0.isEmpty ? nil : $0 })
                if kind == "5h" { pool.fiveHour = off ? nil : w; pool.fiveHourOff = off; pool.offNote = off ? w.note : nil }
                else if kind == "weekly" { pool.week = w }
            }
            if pool.week != nil || pool.fiveHour != nil || pool.fiveHourOff { pools.append(pool) }
        }
        guard !pools.isEmpty else { return nil }
        var out = PlanLimits(pools: pools)
        out.notes = ((o["command"] as? [String: Any])?["data"] as? [String: Any])?["description"] as? String
        return out
    }
}

enum UsageDates {
    /// Made once: a formatter made per line cost most of a month's first read (ICU setup, measured).
    private static let withFractions = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let plain = Date.ISO8601FormatStyle()

    /// ISO 8601 as the CLIs and the endpoint write it, with or without fractions of a second, «Z» or an offset.
    static func parse(_ s: String) -> Date? {
        (try? withFractions.parse(s)) ?? (try? plain.parse(s))
    }
}

/// One provider's limits, fetched and kept: `claude` and `gemini` (Antigravity).
@MainActor final class UsageLimits {
    static let claude = UsageLimits(provider: .claude)
    static let gemini = UsageLimits(provider: .gemini)
    static let codex = UsageLimits(provider: .codex)
    static func of(_ p: Provider) -> UsageLimits {
        switch p {
        case .claude: claude
        case .gemini: gemini
        case .codex: codex
        }
    }
    /// Posted by either; the object is the UsageLimits that changed.
    static let didChange = Notification.Name("ambo.usage.limitsChanged")

    let provider: Provider
    /// The last figures the provider gave, kept through failed fetches and across launches (the
    /// limits are always shown, in a new chat, before an answer, during a turn; the line was seen
    /// empty through a turn because a value older than 20 minutes used to be blanked while fetches failed).
    private(set) var limits: PlanLimits?
    private(set) var fetched: Date?
    private var running = false
    private var attempted: Date?
    /// After a failed fetch (Claude's endpoint rate-limits: measured after a dozen launches in a few
    /// minutes), nothing is asked until this time; the pause doubles from 2 to 15 minutes while failures go on.
    private var quietUntil: Date?
    private var pause: TimeInterval = 120
    private var timer: Timer?
    private var activeToken: NSObjectProtocol?

    /// The command that prints the limits: the provider's CLI and its usage command. AMBO_CLAUDE_USAGE / AMBO_AGY_USAGE
    /// point tests at stand-in scripts, run with no arguments.
    private var command: (path: String, args: [String])? {
        let env = EngineBinary.readsStandIns ? ProcessInfo.processInfo.environment : [:]   // the real app runs no program named there
        switch provider {
        case .claude:
            if let s = env["AMBO_CLAUDE_USAGE"], !s.isEmpty { return (s, []) }
            return EngineBinary.claude().map {
                ($0, ["-p", "/usage", "--output-format", "json", "--no-session-persistence", "--setting-sources", "project"])
            }
        case .gemini:
            if let s = env["AMBO_AGY_USAGE"], !s.isEmpty { return (s, []) }
            return EngineBinary.agy().map { ($0, ["usage", "--json"]) }
        case .codex:
            // A stand-in script prints account/rateLimits/read's result; the real one is a conversation (fetchCodex).
            if let s = env["AMBO_CODEX_USAGE"], !s.isEmpty { return (s, []) }
            return nil
        }
    }
    private func parse(_ d: Data) -> PlanLimits? {
        switch provider {
        case .claude: PlanLimits.parse(d)
        case .gemini: PlanLimits.parseAntigravity(d)
        case .codex: ((try? JSONSerialization.jsonObject(with: d)) as? [String: Any]).flatMap(PlanLimits.parseCodex)
        }
    }

    /// A value older than this is not `current`: what decides something (AutoResume, `ambo-cli status`) wants a fresh
    /// figure. The line and the detail show the last known value regardless (`shown`).
    private static let stale: TimeInterval = 20 * 60
    /// Where the last value is kept between launches, so a new window shows the limits before its first fetch.
    private var savedKey: String { "lastLimits." + provider.rawValue }

    init(provider: Provider, defaults: UserDefaults = .standard) {
        self.provider = provider
        self.defaults = defaults
        if let d = defaults.data(forKey: savedKey), let saved = try? JSONDecoder().decode(Saved.self, from: d) {
            limits = saved.limits
            fetched = saved.fetched
        }
    }
    private let defaults: UserDefaults
    private struct Saved: Codable { var limits: PlanLimits; var fetched: Date }

    /// Starts both providers' refreshes and the token history's first read.
    static func startAll() {
        claude.start()
        gemini.start()
        codex.start()
        // Scripted checks only (a test copy): AMBO_SHOW=usage-window opens the Usage window a moment after launch, as
        // AMBO_SHOW=usage opens the popover (App.swift).
        if TestBuild.on, ProcessInfo.processInfo.environment["AMBO_SHOW"] == "usage-window" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { UsageWindowController.shared.show() }
        }
        // The token history is read once in the background soon after launch (~3 s of one core for a month of logs),
        // so the detail opens complete; later it reads only what was appended. Prices first, from the cache at once.
        Task.detached(priority: .background) {
            await Prices.shared.refreshIfOld()
            try? await Task.sleep(for: .seconds(8))
            _ = await UsageHistory.shared.summary(since: Date())
        }
    }

    /// Starts the refreshes; the first fetch runs at once.
    func start() {
        guard timer == nil else { return }
        // Every five minutes (the 5-hour figure moves by a few percent in that time); the tolerance lets the system
        // batch the wake-up with others.
        let t = Timer(timeInterval: 300, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
        t.tolerance = 60
        RunLoop.main.add(t, forMode: .common)
        timer = t
        activeToken = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                                             queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh(ifOlderThan: 60) }
        }
        refresh()
    }

    /// After a turn: the provider counts the turn within a few seconds.
    func refreshAfterTurn() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in self?.refresh(ifOlderThan: 10) }
    }

    func refresh(ifOlderThan age: TimeInterval = 0) {
        let now = Date()
        if let f = fetched, f <= now, now.timeIntervalSince(f) < age { return }
        // The usage endpoint behind /usage rate-limits (measured) and other clients read it too: one
        // request a minute at most.
        if let a = attempted, now.timeIntervalSince(a) < 60 { return }
        if let q = quietUntil, now < q { return }
        guard !running else { return }
        if provider == .codex, command == nil { fetchCodex(at: now); return }
        guard let cmd = command else { finish(nil, reason: "no \(provider == .claude ? "claude" : "agy") CLI installed"); return }
        running = true
        attempted = now
        let claude = provider == .claude
        Task.detached(priority: .utility) { [weak self] in
            // agy treats its working folder as a workspace; /tmp needs none.
            let env = claude ? EngineEnvironment.claude : EngineEnvironment.base
            let out = OneShot.run(cmd.path, cmd.args, environment: env, cwd: claude ? NSTemporaryDirectory() : "/tmp", timeout: 20)   // /tmp is every account's (ModelDiscovery)
            let data = out.flatMap { $0.status == 0 ? $0.stdout : nil }
            await MainActor.run {
                guard let self else { return }
                let parsed = data.flatMap(self.parse)
                // Why a fetch failed (rate limit, sign-in, network), so the next gap can be read afterwards.
                let reason = parsed != nil ? nil
                    : out.map { "status \($0.status): " + String(decoding: $0.stdout.prefix(200), as: UTF8.self) }
                    ?? "no answer (did not start or timed out)"
                self.finish(parsed, reason: reason)
            }
        }
    }

    /// Codex's limits: account/rateLimits/read in a short app-server run. Not installed or not signed in, nothing is
    /// asked and nothing is shown (a limit not reported is not drawn).
    private func fetchCodex(at now: Date) {
        guard let binary = EngineBinary.codex(), CodexCLI.signedIn == true else { return }
        if TestBuild.on, (ProcessInfo.processInfo.environment["AMBO_CODEX_BIN"] ?? "").isEmpty { return }
        running = true
        attempted = now
        Task.detached(priority: .utility) { [weak self] in
            let answers = CodexAsk.run(binary, [("account/rateLimits/read", Data("{}".utf8))], timeout: 20)
            let line = answers?.first ?? nil
            let parsed = line.flatMap(CodexAsk.result).flatMap(PlanLimits.parseCodex)
            let reason = parsed != nil ? nil : line.flatMap(CodexAsk.error) ?? (answers == nil ? "no answer (did not start or timed out)" : "no limits")
            await MainActor.run { self?.finish(parsed, reason: reason) }
        }
    }

    /// Forgets the figures (Codex signed out or removed: its old limits are no longer its account's).
    func clear() {
        guard limits != nil else { return }
        limits = nil
        fetched = nil
        defaults.removeObject(forKey: savedKey)
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    /// A fetch's end. A failure keeps the last value (shown as it was) and backs off; it never blanks the line.
    func finish(_ parsed: PlanLimits?, now: Date = Date(), reason: String? = nil) {
        running = false
        if let parsed {
            limits = parsed
            fetched = now
            quietUntil = nil
            pause = 120
            if let d = try? JSONEncoder().encode(Saved(limits: parsed, fetched: now)) { defaults.set(d, forKey: savedKey) }
        } else {
            Diag.log("usage.fail", ["provider": provider.rawValue, "answer": reason ?? ""])
            quietUntil = now.addingTimeInterval(pause)
            pause = min(pause * 2, 900)
        }
        scheduleAtReset()
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    /// A fetch a few seconds after the nearest window reset, so the line drops at the reset, not up to five minutes on.
    private var resetTimer: Timer?
    private func scheduleAtReset() {
        resetTimer?.invalidate()
        resetTimer = nil
        let now = Date()
        guard let next = (limits?.resets ?? []).filter({ $0 > now }).min() else { return }
        let t = Timer(fire: next.addingTimeInterval(5), interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        t.tolerance = 2
        RunLoop.main.add(t, forMode: .common)
        resetTimer = t
    }

    /// A fresh value, for what decides on it: nil when the last fetch that worked is older than `stale`.
    var current: PlanLimits? {
        guard let f = fetched, Date().timeIntervalSince(f) <= Self.stale else { return nil }
        return limits
    }

    /// What the line and the detail show: the last known value, however old, less a window already past its reset.
    func shown(at now: Date = Date()) -> PlanLimits? { limits?.shown(at: now) }

    /// The line for a chat on this provider with this model (its display name picks Antigravity's pool).
    func line(model: String? = nil, at now: Date = Date()) -> String { shown(at: now)?.pool(for: model)?.line ?? "" }
}

// MARK: - a command run once

enum OneShot {
    struct Output: Sendable { var status: Int32; var stdout: Data }

    /// Runs a command to its end and returns its exit status and output; nil when it cannot start or overruns the
    /// limit (then it is killed). Blocking: call it off the main thread.
    static func run(_ executable: String, _ arguments: [String], stdin: Data? = nil, environment: [String: String],
                    cwd: String = NSTemporaryDirectory(), timeout: TimeInterval) -> Output? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = arguments
        p.environment = environment
        p.currentDirectoryURL = URL(fileURLWithPath: cwd)
        let out = Pipe(), input = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = stdin == nil ? FileHandle.nullDevice : input
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        do { try p.run() } catch { return nil }
        if let stdin {
            // A child that ended before reading its input fails the write with EPIPE instead of ending the app with
            // SIGPIPE (the engines' pipe has the same guard, Engine.swift).
            _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            try? input.fileHandleForWriting.write(contentsOf: stdin)
            try? input.fileHandleForWriting.close()
        }
        // Read while it runs, so a full pipe never blocks the child.
        let collected = DataBox()
        let reader = DispatchQueue(label: "ambo.oneshot.read")
        let readDone = DispatchSemaphore(value: 0)
        reader.async {
            collected.data = out.fileHandleForReading.readDataToEndOfFile()
            readDone.signal()
        }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            p.terminate()
            kill(p.processIdentifier, SIGKILL)
            _ = readDone.wait(timeout: .now() + 2)
            return nil
        }
        _ = readDone.wait(timeout: .now() + 5)
        return Output(status: p.terminationStatus, stdout: collected.data)
    }

    private final class DataBox: @unchecked Sendable { var data = Data() } // written once by the reader, read after its signal
}

// MARK: - token history

/// Tokens of some requests, by kind, and what they would cost at API prices (`unpriced`: requests with no official price).
struct Tally: Sendable, Equatable, Codable {
    var input = 0, output = 0, cacheRead = 0, write5m = 0, write1h = 0
    var cost = 0.0
    var requests = 0
    var unpriced = 0            // requests whose model has no official price (Prices.swift)

    var total: Int { input + output + cacheRead + write5m + write1h }
    var cacheWrite: Int { write5m + write1h }

    static func += (a: inout Tally, b: Tally) {
        a.input += b.input; a.output += b.output; a.cacheRead += b.cacheRead; a.write5m += b.write5m; a.write1h += b.write1h
        a.cost += b.cost; a.requests += b.requests; a.unpriced += b.unpriced
    }
    static func -= (a: inout Tally, b: Tally) {
        a.input -= b.input; a.output -= b.output; a.cacheRead -= b.cacheRead; a.write5m -= b.write5m; a.write1h -= b.write1h
        a.cost -= b.cost; a.requests -= b.requests; a.unpriced -= b.unpriced
    }
}

/// One request as a log line tells it.
struct UsageRecord: Sendable, Equatable {
    var id: String?             // Claude's message id, repeated on each line of the same message
    var date: Date
    var model: String
    var tally: Tally

    /// A line of a Claude Code session log; nil unless it is an assistant message with usage.
    static func claude(_ line: Data, prices: PriceBook?) -> UsageRecord? {
        guard let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let msg = o["message"] as? [String: Any], let u = msg["usage"] as? [String: Any],
              let model = msg["model"] as? String, !model.isEmpty, model != "<synthetic>",
              let ts = o["timestamp"] as? String, let date = UsageDates.parse(ts) else { return nil }
        func n(_ d: [String: Any]?, _ k: String) -> Int { (d?[k] as? NSNumber)?.intValue ?? 0 }
        var t = Tally(input: n(u, "input_tokens"), output: n(u, "output_tokens"), cacheRead: n(u, "cache_read_input_tokens"))
        let cc = u["cache_creation"] as? [String: Any]
        t.write5m = n(cc, "ephemeral_5m_input_tokens")
        t.write1h = n(cc, "ephemeral_1h_input_tokens")
        if t.write5m == 0, t.write1h == 0 { t.write5m = n(u, "cache_creation_input_tokens") }
        t.requests = 1
        price(&t, model: model, fast: (u["speed"] as? String) == "fast", prices)
        return UsageRecord(id: msg["id"] as? String, date: date, model: model, tally: t)
    }

    /// A step of an agy transcript with token counts; nil otherwise.
    static func gemini(_ line: Data, prices: PriceBook?) -> UsageRecord? {
        guard let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let model = o["model"] as? String, !model.isEmpty,
              let ts = o["created_at"] as? String, let date = UsageDates.parse(ts) else { return nil }
        func n(_ k: String) -> Int { (o[k] as? NSNumber)?.intValue ?? 0 }
        var t = Tally(input: n("input_tokens"), output: n("output_tokens"), cacheRead: n("cache_read_tokens"))
        guard t.total > 0 else { return nil }
        t.requests = 1
        let plain = UsageModels.withoutEffort(model)
        price(&t, model: plain, fast: false, prices)
        return UsageRecord(id: nil, date: date, model: plain, tally: t)
    }

    private static func price(_ t: inout Tally, model: String, fast: Bool, _ prices: PriceBook?) {
        if let c = prices?.cost(t, model: model, fast: fast) {
            t.cost = c
        } else {
            t.unpriced = 1
        }
    }
}

enum UsageModels {
    /// agy names a model with its effort («claude-sonnet-5-5-low»): the model alone.
    static func withoutEffort(_ m: String) -> String {
        for s in ["-xhigh", "-medium", "-high", "-low", "-max"] where m.hasSuffix(s) { return String(m.dropLast(s.count)) }
        return m
    }

    /// «claude-opus-5-5» → «Opus 5.5», «gemini-4-neon» → «Gemini 4 Neon».
    static func name(_ id: String) -> String {
        var parts = withoutEffort(id).split(separator: "-").map(String.init)
        if parts.first == "claude" { parts.removeFirst() }
        guard let family = parts.first else { return id }
        let rest = parts.dropFirst().filter { !($0.count == 8 && Int($0) != nil) }   // the date a snapshot carries
        let digits = rest.prefix { Int($0) != nil }
        let words = rest.dropFirst(digits.count).map { $0.prefix(1).uppercased() + $0.dropFirst() }
        return ([family.prefix(1).uppercased() + family.dropFirst()] + (digits.isEmpty ? [] : [digits.joined(separator: ".")]) + words)
            .joined(separator: " ")
    }
}

/// The spans the detail offers (24 Hours, 7 Days, 30 Days, All Time).
enum UsagePeriod: Int, CaseIterable, Identifiable, Sendable {
    case day, week, month, all
    var id: Int { rawValue }
    var title: String { ["24 Hours", "7 Days", "30 Days", "All Time"][rawValue] }

    /// The first hour the period counts: the last 24 whole-and-current hours, the last 7 or 30 days from midnight, or
    /// the midnight before the first record of all (`first`; today when there is none).
    func start(now: Date, first: Date?, calendar cal: Calendar = .current) -> Date {
        switch self {
        case .day:
            let hour = cal.dateInterval(of: .hour, for: now)?.start ?? now
            return hour.addingTimeInterval(-23 * 3600)
        case .week, .month:
            return cal.date(byAdding: .day, value: self == .week ? -6 : -29, to: cal.startOfDay(for: now)) ?? now
        case .all:
            return cal.startOfDay(for: min(first ?? now, now))
        }
    }

    /// What one bar of the chart holds: an hour for 24 Hours, a day up to three months, then a week, past two years a
    /// month, so All Time stays a readable number of bars (at most ~100) however long the record grows.
    func unit(from start: Date, now: Date) -> Calendar.Component {
        if self == .day { return .hour }
        let days = now.timeIntervalSince(start) / 86400
        return days <= 92 ? .day : days <= 731 ? .weekOfYear : .month
    }
}

/// One bar of the chart: one provider's tokens in an hour, a day, a week or a month.
struct UsageBar: Identifiable, Sendable, Equatable {
    var start: Date
    var provider: Provider
    var tokens: Int
    var cost: Double
    var id: String { "\(provider.rawValue)-\(start.timeIntervalSince1970)" }

    /// The bars of a span, each provider apart, from the summary's hours at or after `start`.
    static func bars(_ s: UsageSummary, period: UsagePeriod, start: Date, now: Date, calendar cal: Calendar = .current) -> [UsageBar] {
        let unit = period.unit(from: start, now: now)
        let from = Int(start.timeIntervalSince1970 / 3600)
        var sums: [String: UsageBar] = [:]
        for (p, slice) in s.providers {
            for (hour, t) in slice.byHour where hour >= from && t.total > 0 {
                let d = Date(timeIntervalSince1970: TimeInterval(hour) * 3600)
                let b = unit == .hour ? d : cal.dateInterval(of: unit, for: d)?.start ?? d
                let key = "\(p.rawValue)-\(b.timeIntervalSince1970)"
                sums[key, default: UsageBar(start: b, provider: p, tokens: 0, cost: 0)].tokens += t.total
                sums[key]?.cost += t.cost
            }
        }
        return sums.values.sorted { $0.start != $1.start ? $0.start < $1.start : $0.provider.rawValue < $1.provider.rawValue }
    }
}

/// One provider's part of a span: its tokens, by model and by hour.
struct UsageSlice: Sendable {
    var total = Tally()
    var byModel: [(model: String, tally: Tally)] = []
    var byHour: [Int: Tally] = [:]      // hours since 1970 → tally
}

/// Totals for a span of time: all of it, by model and by hour, and each provider apart (tokens and
/// dollars split by provider). A provider is where the tokens were spent, Claude Code or Antigravity, not the maker of
/// the model: Claude Opus run through Antigravity counts under Antigravity, on its plan.
struct UsageSummary: Sendable {
    var total = Tally()
    var byModel: [(model: String, tally: Tally)] = []
    var byHour: [Int: Tally] = [:]      // hours since 1970 → tally
    var providers: [Provider: UsageSlice] = [:]
    /// The first hour any log (or the archive) holds, of either provider: where «All Time» starts.
    var first: Date?
    /// The first hour each provider's records hold.
    var firstOf: [Provider: Date] = [:]

    func slice(_ p: Provider) -> UsageSlice { providers[p] ?? UsageSlice() }
}

/// The local logs, read once and then only as they grow, kept for the app's life; and what Ambo keeps of logs that are
/// gone. Claude Code deletes a session's log 30 days after its last change (its cleanupPeriodDays, default 30), so the
/// logs alone never reach past a month: «All Time» would be the same as «30 Days». So when a log that was read
/// disappears, its hourly totals go into an archive of Ambo's own (<data>/usage-archive.json, a few KB a month) and
/// stay counted. What was deleted while Ambo did not run is not there to keep.
actor UsageHistory {
    static let shared = UsageHistory(archive: Store.root.appendingPathComponent("usage-archive.json"))

    struct Source: Sendable {
        var root: String
        var provider: Provider
        init(root: String, provider: Provider) { self.root = root; self.provider = provider }
        init(root: String, gemini: Bool) { self.init(root: root, provider: gemini ? .gemini : .claude) }
        var gemini: Bool { provider == .gemini }
    }

    /// AMBO_USAGE_ROOTS (tests): «claude:/path,gemini:/path»; otherwise Claude Code's and agy's own folders.
    static var defaultSources: [Source] {
        if let s = ProcessInfo.processInfo.environment["AMBO_USAGE_ROOTS"], !s.isEmpty {
            return s.split(separator: ",").compactMap { part in
                let kv = part.split(separator: ":", maxSplits: 1).map(String.init)
                return kv.count == 2 ? Source(root: kv[1], gemini: kv[0] == "gemini") : nil
            }
        }
        return [Source(root: ClaudeRegistry.root + "/projects", gemini: false),
                Source(root: NSHomeDirectory() + "/.gemini/antigravity-cli/brain", gemini: true)]
    }

    private struct FileState {
        var offset: UInt64 = 0
        var modified: Date = .distantPast
        var provider: Provider
        var buckets: [Int: [String: Tally]] = [:]     // hour → model → tally
        var seen: [String: (hour: Int, model: String, tally: Tally)] = [:]   // Claude message id → what it added
    }

    private let sources: [Source]
    private var files: [String: FileState] = [:]
    /// Where prices come from (tests give their own book); the book the counts were priced with.
    private let priceSource: @Sendable () async -> PriceBook?
    private var book: PriceBook?
    /// Hourly totals of logs that are gone: provider → hour → model → tally. Priced when their log was read.
    private var archive: [Provider: [Int: [String: Tally]]] = [:]
    private let archiveURL: URL?

    @Sendable static func officialPrices() async -> PriceBook? { await Prices.shared.current() }

    init(sources: [Source] = UsageHistory.defaultSources, archive: URL? = nil,
         prices: @escaping @Sendable () async -> PriceBook? = UsageHistory.officialPrices) {
        self.sources = sources
        self.priceSource = prices
        self.archiveURL = archive
        if let archive, let d = try? Data(contentsOf: archive) {
            if let a = try? JSONDecoder().decode(ArchiveFile.self, from: d) { self.archive = a.decoded } else {
                // The only record of sessions already gone: set aside, not written over by the next one filed.
                try? FileManager.default.moveItem(at: archive, to: archive.deletingPathExtension()
                    .appendingPathExtension("damaged-\(Int(Date().timeIntervalSince1970)).json"))
            }
        }
    }

    /// The archive on disk: {"claude": {"491234": {"claude-opus-5-5": Tally}}}, hours since 1970 as text keys.
    private struct ArchiveFile: Codable {
        var providers: [String: [String: [String: Tally]]]
        init(_ a: [Provider: [Int: [String: Tally]]]) {
            providers = Dictionary(uniqueKeysWithValues: a.map { p, hours in
                (p.rawValue, Dictionary(uniqueKeysWithValues: hours.map { (String($0.key), $0.value) }))
            })
        }
        var decoded: [Provider: [Int: [String: Tally]]] {
            var out: [Provider: [Int: [String: Tally]]] = [:]
            for (k, hours) in providers {
                guard let p = Provider(rawValue: k) else { continue }
                for (h, models) in hours { if let hour = Int(h) { out[p, default: [:]][hour] = models } }
            }
            return out
        }
    }

    /// Reads what is new in the logs, then sums the span from `since` to now (`.distantPast`: all there is).
    func summary(since: Date, now: Date = Date()) async -> UsageSummary {
        // New prices (a day's fresh read): the costs are made again from the start (a month of logs is ~3 s of a core).
        let fresh = await priceSource()
        // Only when a price moved (the day's read alone changes `fetched`), and after the logs gone since the last look are put
        // into the archive: emptied before that, All Time lost them.
        if fresh?.models != book?.models { update(now: now); files = [:] }
        book = fresh
        update(now: now)
        let from = since <= .distantPast ? Int.min : Int(since.timeIntervalSince1970 / 3600)
        var s = UsageSummary()
        var models: [String: Tally] = [:]
        var perModel: [Provider: [String: Tally]] = [:]
        var firstHour: [Provider: Int] = [:]
        func add(_ p: Provider, _ buckets: [Int: [String: Tally]]) {
            for (hour, byModel) in buckets {
                if byModel.values.contains(where: { $0.total > 0 }) { firstHour[p] = min(firstHour[p] ?? hour, hour) }
                guard hour >= from else { continue }
                for (m, t) in byModel {
                    s.total += t
                    models[m, default: Tally()] += t
                    s.byHour[hour, default: Tally()] += t
                    s.providers[p, default: UsageSlice()].total += t
                    s.providers[p, default: UsageSlice()].byHour[hour, default: Tally()] += t
                    perModel[p, default: [:]][m, default: Tally()] += t
                }
            }
        }
        for f in files.values { add(f.provider, f.buckets) }
        for (p, buckets) in archive { add(p, buckets) }
        s.byModel = Self.sorted(models)
        for (p, m) in perModel { s.providers[p]?.byModel = Self.sorted(m) }
        s.firstOf = firstHour.mapValues { Date(timeIntervalSince1970: TimeInterval($0) * 3600) }
        s.first = s.firstOf.values.min()
        return s
    }

    private static func sorted(_ m: [String: Tally]) -> [(model: String, tally: Tally)] {
        m.filter { $0.value.total > 0 }.sorted { $0.value.total != $1.value.total ? $0.value.total > $1.value.total : $0.key < $1.key }
            .map { ($0.key, $0.value) }
    }

    private func update(now: Date) {
        var alive = Set<String>()
        var listed = Set<Provider>()
        for src in sources {
            guard let paths = Self.logs(in: src) else { continue }
            listed.insert(src.provider)
            for path in paths {
                alive.insert(path)
                read(path, provider: src.provider)
            }
        }
        // A log that is gone (Claude Code's 30-day cleanup, a deleted conversation) keeps its hours in the archive. Only
        // when its folder could be listed: a folder that cannot be read (moved, a volume away) says nothing of its logs.
        var archived = archiveOwed
        for (k, st) in files where !alive.contains(k) && listed.contains(st.provider) {
            files[k] = nil
            guard archiveURL != nil else { continue }
            for (hour, byModel) in st.buckets {
                for (m, t) in byModel where t.total > 0 { archive[st.provider, default: [:]][hour, default: [:]][m, default: Tally()] += t }
            }
            archived = true
        }
        if archived, let url = archiveURL, let d = try? JSONEncoder().encode(ArchiveFile(archive)) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            archiveOwed = (try? d.write(to: url, options: .atomic)) == nil
        }
    }
    /// The archive in memory holds more than its file.
    private var archiveOwed = false

    /// Every log there is: Claude's session files and their helpers' (any *.jsonl under the root), agy's transcript.jsonl
    /// per conversation. nil when the folder cannot be read.
    private static func logs(in src: Source) -> [String]? {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: src.root, isDirectory: &isDir), isDir.boolValue,
              let e = fm.enumerator(at: URL(fileURLWithPath: src.root), includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
                                    options: []) else { return nil }
        var out: [String] = []
        for case let url as URL in e {
            let name = url.lastPathComponent
            guard src.gemini ? name == "transcript.jsonl" : name.hasSuffix(".jsonl") else { continue }
            let v = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
            guard v?.isRegularFile == true else { continue }
            out.append(url.path)
        }
        return out
    }

    private func read(_ path: String, provider: Provider) {
        let gemini = provider == .gemini
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        let size = (attrs?[.size] as? NSNumber)?.uint64Value ?? 0
        let modified = attrs?[.modificationDate] as? Date ?? .distantPast
        var st = files[path] ?? FileState(provider: provider)
        if st.modified == modified, st.offset == size { return }
        // Shorter than what was read: the file was rewritten; read it again from the start.
        if size < st.offset { st = FileState(provider: provider) }
        guard let h = FileHandle(forReadingAtPath: path) else { return }
        defer { try? h.close() }
        try? h.seek(toOffset: st.offset)
        let marker = Array((gemini ? "\"output_tokens\"" : "\"usage\"").utf8)
        var carry = Data()
        while true {
            // Each chunk and each line in a pool of its own: JSONSerialization's objects are autoreleased, and a task
            // on the cooperative pool drains none until it ends, so reading all the logs (2.6 GB on a heavy user's Mac) once held
            // every parsed line at once: the app peaked at 2.8 GB at launch and on each day's price refresh (measured
            // with `footprint`; ~0.2 GB with the pools).
            let more: Bool = autoreleasepool {
                guard let chunk = try? h.read(upToCount: 8 << 20), !chunk.isEmpty else { return false }
                var buf = carry
                buf.append(chunk)
                // Whole lines only; a line still being written waits for the next read.
                let lines = Self.matchingLines(buf, marker)
                for r in lines.ranges {
                    let rec = autoreleasepool {
                        let line = buf.subdata(in: r)
                        return gemini ? UsageRecord.gemini(line, prices: book) : UsageRecord.claude(line, prices: book)
                    }
                    if let rec { add(rec, to: &st) }
                }
                st.offset += UInt64(lines.consumed)
                carry = lines.consumed < buf.count ? buf.subdata(in: lines.consumed..<buf.count) : Data()
                return true
            }
            if !more { break }
        }
        st.modified = modified
        files[path] = st
    }

    private func add(_ r: UsageRecord, to st: inout FileState) {
        let hour = Int(r.date.timeIntervalSince1970 / 3600)
        // The same Claude message on several lines: the last line's usage counts, once.
        if let id = r.id, let old = st.seen[id] {
            st.buckets[old.hour]?[old.model]? -= old.tally
        }
        st.buckets[hour, default: [:]][r.model, default: Tally()] += r.tally
        if let id = r.id { st.seen[id] = (hour, r.model, r.tally) }
    }

    /// The lines of `buf` that hold `marker`, found by jumping from one occurrence to the next (memmem, memchr) instead
    /// of walking every line: most lines of a session log are tool output without usage. `consumed` ends after the
    /// last newline; what follows it is an unfinished line. Measured: a month of logs (1.8 GB) splitting
    /// every line took 19 s, this way it takes a few.
    static func matchingLines(_ buf: Data, _ marker: [UInt8]) -> (ranges: [Range<Int>], consumed: Int) {
        buf.withUnsafeBytes { raw -> ([Range<Int>], Int) in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self), raw.count > 0 else { return ([], 0) }
            let n = raw.count
            // macOS has no memrchr: back from the end to the last newline (a line's length at most).
            func back(_ from: Int, _ floor: Int) -> Int? {
                var i = from - 1
                while i >= floor { if base[i] == 0x0A { return i }; i -= 1 }
                return nil
            }
            guard let lastNL = back(n, 0) else { return ([], 0) }
            let consumed = lastNL + 1
            var out: [Range<Int>] = []
            var pos = 0
            marker.withUnsafeBytes { m in
                while pos < consumed, let hit = memmem(base + pos, consumed - pos, m.baseAddress!, marker.count) {
                    let at = base.distance(to: hit.assumingMemoryBound(to: UInt8.self))
                    let start = back(at, pos).map { $0 + 1 } ?? pos
                    let end = memchr(base + at, 0x0A, consumed - at).map { base.distance(to: $0.assumingMemoryBound(to: UInt8.self)) } ?? consumed
                    out.append(start..<end)
                    pos = end + 1
                }
            }
            return (out, consumed)
        }
    }
}
