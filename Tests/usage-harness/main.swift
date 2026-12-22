import Foundation

// Harness for Usage.swift, ChatTitler.swift and ChatMarkdown.swift. Offline checks on
// fixtures, then, unless OFFLINE=1, the reader on real local Claude Code and agy logs (read only) compared with
// `aiusage` over the same span, and the time a first full read takes. LIVE=1 also asks Haiku for one real title.
//
//   Tests/usage-harness/run [out-dir]

@main struct Main {
    static func main() async {
        let h = Harness()
        await h.run()
        print(h.failures.isEmpty ? "ALL OK (\(h.checks) checks)" : "FAILED \(h.failures.count) of \(h.checks):\n" + h.failures.joined(separator: "\n"))
        exit(h.failures.isEmpty ? 0 : 1)
    }
}

final class Harness: @unchecked Sendable {
    var failures: [String] = []
    var checks = 0
    let env = ProcessInfo.processInfo.environment

    func check(_ ok: Bool, _ what: String) {
        checks += 1
        if !ok { failures.append("  ✗ " + what) }
    }

    func run() async {
        limits()
        await backoff()
        await keepsLastKnown()
        prices()
        await MainActor.run { antigravity() }
        codex()
        names()
        await reader()
        fullAnswers()
        periods()
        await split()
        await archive()
        titles()
        markdown()
        if env["OFFLINE"] == nil { await realLogs() }
        claudeEnvironment()
        if env["LIVE"] != nil { await liveTitle() }
    }

    // MARK: limits

    /// `claude -p /usage --output-format json` as Claude Code 2.1.332 answered 2026-12-10 (cut after the limits).
    static let claudeUsage = #"{"is_error":false,"duration_api_ms":0,"num_turns":0,"total_cost_usd":0,"usage":{"input_tokens":0,"output_tokens":0},"subtype":"success","result":"You are currently using your subscription to power your Claude Code usage\n\nCurrent session: 94% used · resets Dec 10 at 2:19pm (Europe/Kiev)\nCurrent week (all models): 55% used · resets Dec 15 at 3:59pm (Europe/Kiev)\nCurrent week (Fable): 0% used · resets Dec 15 at 4pm (Europe/Kiev)\n\nWhat's contributing to your usage?\n","local_command":"usage","type":"result"}"#

    func limits() {
        let now = UsageDates.parse("2026-12-10T10:20:00Z") ?? Date()
        let p = PlanLimits.parse(Data(Self.claudeUsage.utf8), now: now)
        check(p?.fiveHour?.used == 94 && p?.week?.used == 55, "limits: session and week parsed")
        check(p?.fiveHour?.resets == UsageDates.parse("2026-12-10T12:19:00Z"), "limits: «Dec 10 at 2:19pm (Europe/Kiev)» (\(String(describing: p?.fiveHour?.resets)))")
        check(p?.week?.resets == UsageDates.parse("2026-12-15T13:59:00Z"), "limits: week reset")
        check(p?.pools.count == 2 && p?.pools.last?.name == "Fable" && p?.pools.last?.week?.resets == UsageDates.parse("2026-12-15T14:00:00Z"),
              "limits: a family's week («Current week (Fable)», «4pm») as its own pool")
        check(p?.fiveHour?.length == 5 * 3600 && p?.week?.length == 7 * 86400, "limits: window lengths")
        do {
            var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Europe/Kyiv")!
            let late = cal.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 23))!
            check(PlanLimits.claudeReset("2:19am (Europe/Kyiv)", now: late).map { $0 > late && $0.timeIntervalSince(late) < 4 * 3600 } == true,
                  "a time alone after midnight is tomorrow's")
        }
        check(PlanLimits.claudeReset("Jan 2 at 9am (Europe/Kiev)", now: now).map { Calendar.current.component(.year, from: $0) } == 2027,
              "limits: a reset early next year lands in next year")
        check(PlanLimits.parse(Data(#"{"is_error":true,"result":"Not logged in"}"#.utf8)) == nil, "limits: error answer is no value")
        check(PlanLimits.parse(Data(#"{"is_error":false,"result":"Estimated cost: $0.0000"}"#.utf8)) == nil, "limits: no plan (API key) is no value")
        check(PlanLimits.parse(Data("not json".utf8)) == nil, "limits: garbage is no value")
        check(p?.pools.first?.line == "5h 94% · week 55%", "limits: line rounds to whole percent used (\(p?.pools.first?.line ?? "nil"))")
        guard env["OFFLINE"] == nil, let claude = EngineBinary.claude() else { return }
        // The real command, as the app runs it: a local command, no model turn, no tokens, no transcript left.
        let out = OneShot.run(claude, ["-p", "/usage", "--output-format", "json", "--no-session-persistence", "--setting-sources", "project"],
                              environment: EngineEnvironment.base, cwd: "/tmp", timeout: 30)
        let o = out.flatMap { try? JSONSerialization.jsonObject(with: $0.stdout) as? [String: Any] }
        let tokens = (o?["usage"] as? [String: Any]).map { u in ["input_tokens", "output_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"]
            .reduce(0) { $0 + ((u[$1] as? NSNumber)?.intValue ?? 0) } } ?? -1
        let live = out.flatMap { PlanLimits.parse($0.stdout) }
        print("claude /usage live: \(live?.pools.map { "\($0.name): \($0.line)" }.joined(separator: "; ") ?? "nil"), tokens \(tokens), turns \(o?["num_turns"] ?? "?")")
        check(live != nil, "limits live: today's /usage answer parses")
        check(o?["local_command"] as? String == "usage" && tokens == 0 && (o?["num_turns"] as? NSNumber)?.intValue == 0,
              "limits live: /usage ran locally, no model turn, 0 tokens")
    }

    /// A rate-limited endpoint is asked once, not on every refresh request.
    func backoff() async {
        let dir = NSTemporaryDirectory() + "ambo-usage-stub-\(getpid())"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let script = dir + "/claude-usage"
        try? "#!/bin/sh\necho x >> \(dir)/calls\necho '{\"is_error\":true,\"result\":\"rate_limit_error\"}'\n".write(toFile: script, atomically: true, encoding: .utf8)
        chmod(script, 0o755)
        setenv("AMBO_CLAUDE_USAGE", script, 1)
        for _ in 0..<3 {
            await MainActor.run { UsageLimits.claude.refresh() }
            try? await Task.sleep(for: .milliseconds(700))
        }
        await MainActor.run { UsageLimits.claude.refreshAfterTurn() }
        let calls = ((try? String(contentsOfFile: dir + "/calls", encoding: .utf8)) ?? "").split(separator: "\n").count
        check(calls == 1, "limits: a failing endpoint is asked once, then left alone (\(calls) calls)")
        let line = await MainActor.run { UsageLimits.claude.line() }
        check(line == "", "limits: no value shows nothing (\(line))")
    }

    /// The line was empty through a turn because fetches failed for over 20 minutes and
    /// the old rule blanked a value that old. Now a failure keeps the last value, shown at any age, also after a
    /// relaunch; only a window past its reset drops, and only that window.
    func keepsLastKnown() async {
        let suite = "ambo.usage-harness"   // one name for every run: each removed domain leaves its empty plist behind
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        await MainActor.run {
            guard let d = UserDefaults(suiteName: suite) else { check(false, "limits: test defaults"); return }
            let t0 = Date()
            let p = PlanLimits(fiveHour: LimitWindow(used: 57, resets: t0.addingTimeInterval(3 * 3600), length: 5 * 3600),
                               week: LimitWindow(used: 52, resets: t0.addingTimeInterval(4 * 86400), length: 7 * 86400))
            let u = UsageLimits(provider: .claude, defaults: d)
            check(u.shown(at: t0) == nil, "limits: nothing known before the first fetch")
            u.finish(p, now: t0)
            check(u.line(at: t0) == "5h 57% · week 52%", "limits: a fetched value shows")
            // Fetches fail for 40 minutes (rate limit), past the 20 minutes that used to blank the line.
            for m in [2, 6, 14, 29, 40] { u.finish(nil, now: t0.addingTimeInterval(Double(m) * 60)) }
            let later = t0.addingTimeInterval(41 * 60)
            check(u.line(at: later) == "5h 57% · week 52%",
                  "limits: failed fetches keep the last value on the line (\(u.line(at: later)))")
            // A new window or a relaunch: the saved value shows before any fetch.
            let relaunched = UsageLimits(provider: .claude, defaults: d)
            check(relaunched.line(at: later) == "5h 57% · week 52%",
                  "limits: the last value survives a relaunch (\(relaunched.line(at: later)))")
            // Past the 5-hour reset its old figure is known wrong: only that window drops, the week stays.
            let afterReset = t0.addingTimeInterval(3 * 3600 + 1)
            check(relaunched.line(at: afterReset) == "week 52%",
                  "limits: a window past its reset drops alone (\(relaunched.line(at: afterReset)))")
        }
    }

    // MARK: prices

    /// Excerpts of the providers' own pages as served 2026-12-10, so the parsers are checked offline.
    static let anthropicExcerpt = """
    ## Model pricing

    The following table shows pricing for all Claude models:

    | Model | Base input tokens | 5m cache writes | 1h cache writes | Cache hits and refreshes | Output tokens |
    | :---- | :---- | :---- | :---- | :---- | :---- |
    | Claude Fable 5.2 | $8 / MTok | $10 / MTok | $16 / MTok | $0.20 / MTok<sup>1</sup> | $40 / MTok |
    | Claude Mythos 5.2 ([limited availability](https://support.claude.com/en/articles/14604842)) | $8 / MTok | $10 / MTok | $16 / MTok | $0.20 / MTok<sup>1</sup> | $40 / MTok |
    | Claude Opus 5.5 | $4 / MTok | $5 / MTok | $8 / MTok | $0.20 / MTok<sup>2</sup> | $20 / MTok |
    | Claude Opus 5 | $5 / MTok | $6.25 / MTok | $10 / MTok | $0.50 / MTok | $25 / MTok |
    | Claude Opus 4.1 ([retired, except on Claude Models on Google Cloud (Google managed) and Bedrock](https://platform.claude.com/docs/en/about-claude/model-deprecations)) | $15 / MTok | $18.75 / MTok | $30 / MTok | $1.50 / MTok | $75 / MTok |
    | Claude Sonnet 5.5 | $2 / MTok | $2.50 / MTok | $4 / MTok | $0.10 / MTok<sup>2</sup> | $10 / MTok |
    | Claude Sonnet 5 | $2 / MTok<sup>3</sup> | $2.50 / MTok | $4 / MTok | $0.20 / MTok | $10 / MTok<sup>3</sup> |
    | Claude Haiku 5.5 (for prompts up to 100,000 tokens) | $0.10 / MTok | $0.125 / MTok | $0.20 / MTok | $0.01 / MTok | $0.50 / MTok |
    | Claude Haiku 5.5 (for prompts over 100,000 tokens) | $0.50 / MTok | $0.625 / MTok | $1 / MTok | $0.05 / MTok | $2.50 / MTok |

    ## Cloud platform pricing

    ### Fast mode pricing

    | Model | Input | Output |
    | ----- | ----- | ----- |
    | Claude Opus 5.5 | $8 USD / MTok | $40 USD / MTok |
    | Claude Opus 5 | $10 USD / MTok | $50 USD / MTok |

    Fast mode pricing stacks with other pricing modifiers:
    """

    static let googleExcerpt = """
    # Pricing

    ## Gemini 4 Neon  {% id="gemini-4-neon" %}

    {% tabs %}
      {% tab title="Standard" %}
      {% table %}
      * Feature
      * Free Tier
      * Paid Tier, per 1M tokens in USD

      ---

      * Input price
      * Not available
      * $3.00

      ---

      * Output price (including thinking tokens)
      * Not available
      * $15.00

      ---

      * Context caching price
      * Not available
      * $0.15
      Implicit caching only (explicit caching is not supported).
      {% /table %}
      {% /tab %}

      {% tab title="Batch" %}
      {% table %}
      * Feature
      * Free Tier
      * Paid Tier, per 1M tokens in USD

      ---

      * Input price
      * Not available
      * $1.50
      {% /table %}
      {% /tab %}
    {% /tabs %}

    ## Gemini 3.1 Pro Preview  {% id="gemini-3.1-pro-preview" %}

    {% tabs %}
      {% tab title="Standard" %}
      {% table %}
      * Feature
      * Free Tier
      * Paid Tier, per 1M tokens in USD

      ---

      * Input price
      * Not available
      * $2.00, prompts <= 200k tokens
      $4.00, prompts > 200k tokens

      ---

      * Output price (including thinking tokens)
      * Not available
      * $12.00, prompts <= 200k tokens
      $18.00, prompts > 200k

      ---

      * Context caching price
      * Not available
      * $0.20, prompts <= 200k tokens
      $0.40, prompts > 200k
      $4.50 / 1,000,000 tokens per hour (storage price)
      {% /table %}
      {% /tab %}
    {% /tabs %}

    ## Gemini 2.5 Flash-Lite  {% id="gemini-2.5-flash-lite" %}

    {% table %}
    * Feature
    * Free Tier
    * Paid Tier, per 1M tokens in USD

    ---

    * Input price
    * Free of charge
    * $0.10 (text / image / video)
    $0.30 (audio)

    ---

    * Output price (including thinking tokens)
    * Free of charge
    * $0.40
    {% /table %}
    """

    func checkBook(_ b: PriceBook, _ label: String) {
        func cost(_ m: String, _ t: Tally, fast: Bool = false) -> Double { b.cost(t, model: m, fast: fast) ?? -1 }
        func near(_ a: Double, _ e: Double) -> Bool { abs(a - e) < 1e-9 }
        let mOut = Tally(output: 1_000_000)
        check(near(cost("claude-opus-5-5", mOut), 20), "\(label): Opus 5.5 output $20/M (\(cost("claude-opus-5-5", mOut)))")
        check(near(cost("claude-opus-5-5-20261101", mOut), 20), "\(label): a dated id is priced as its model")
        check(near(cost("claude-opus-5", mOut), 25), "\(label): Opus 5 output $25/M (not Opus 5.5's)")
        check(near(cost("claude-fable-5-2", Tally(input: 1_000_000)), 8), "\(label): Fable 5.2 input $8/M")
        check(near(cost("claude-sonnet-5-5", Tally(cacheRead: 1_000_000)), 0.10), "\(label): Sonnet 5.5 cache read $0.10/M")
        check(near(cost("claude-sonnet-5", Tally(cacheRead: 1_000_000)), 0.20), "\(label): Sonnet 5 cache read $0.20/M")
        check(near(cost("claude-opus-5-5", Tally(write5m: 1_000_000, write1h: 1_000_000)), 13), "\(label): Opus 5.5 writes $5 + $8")
        check(near(cost("claude-haiku-5-5", Tally(input: 50_000)), 0.005), "\(label): Haiku 5.5 short prompt")
        check(near(cost("claude-haiku-5-5", Tally(input: 200_000)), 0.1), "\(label): Haiku 5.5 over 100K at $0.50/M")
        check(near(cost("claude-opus-5-5", mOut, fast: true), 40), "\(label): Opus 5.5 fast output from the fast table, $40/M")
        check(near(cost("claude-opus-5-5", Tally(cacheRead: 1_000_000), fast: true), 0.40), "\(label): fast mode scales cache reads too")
        check(b.prices(for: "claude-mythos-5-2") != nil, "\(label): a name with a link in its cell parsed")
        check(near(cost("gemini-4-neon", Tally(input: 1_000_000, output: 1_000_000, cacheRead: 1_000_000)), 3 + 15 + 0.15),
              "\(label): Gemini 4 Neon $3 in, $15 out, $0.15 cache (\(cost("gemini-4-neon", Tally(input: 1_000_000, output: 1_000_000, cacheRead: 1_000_000))))")
        check(near(cost("gemini-3.1-pro-preview", Tally(input: 100_000)), 0.2), "\(label): Gemini 3.1 Pro short prompt $2/M")
        check(near(cost("gemini-3.1-pro-preview", Tally(input: 300_000)), 1.2), "\(label): Gemini 3.1 Pro long prompt $4/M")
        check(near(cost("gemini-2.5-flash-lite", Tally(input: 1_000_000)), 0.10), "\(label): text price, not audio")
        check(b.prices(for: "gemini-9-unknown") == nil, "\(label): a model with no official price has none")
    }

    func prices() {
        let book = PriceBook(fetched: Date(), models: PricePages.anthropic(Self.anthropicExcerpt) + PricePages.google(Self.googleExcerpt))
        checkBook(book, "price excerpt")
        check(PricePages.anthropic("<html>moved</html>").isEmpty && PricePages.google("nothing").isEmpty, "price: a changed page parses to nothing")
        guard env["OFFLINE"] == nil else { return }
        // The live pages, today: the same figures must come out of what the providers serve now.
        func get(_ u: URL) -> String? {
            let out = OneShot.run("/usr/bin/curl", ["-sL", "-m", "20", u.absoluteString], environment: ProcessInfo.processInfo.environment, timeout: 25)
            return out.flatMap { $0.status == 0 ? String(data: $0.stdout, encoding: .utf8) : nil }
        }
        let a = get(PricePages.anthropic).map(PricePages.anthropic) ?? []
        let g = get(PricePages.google).map(PricePages.google) ?? []
        print("live prices: \(a.count) Claude models, \(g.count) Google models")
        check(a.count >= 10 && g.count >= 20, "price live: both pages parse (\(a.count), \(g.count))")
        checkBook(PriceBook(fetched: Date(), models: a + g), "price live")
    }

    // MARK: Antigravity

    /// Codex: the model list exactly as codex-cli 0.177.0 answered model/list with includeHidden (no
    /// sign-in), and account/rateLimits/read built from its generated schema (no sign-in to measure it).
    func codex() {
        func result(_ name: String) -> [String: Any]? {
            guard let d = try? Data(contentsOf: Self.fixtures.appendingPathComponent(name)),
                  let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
            return o["result"] as? [String: Any]
        }
        guard let list = result("codex-model-list.json").flatMap(ModelParse.codex) else { check(false, "codex: model list parsed"); return }
        let ids = list.map(\.id)
        check(!ids.contains("codex-auto-review") && !ids.contains { $0.contains("daybreak") }, "codex: hidden models left out \(ids)")
        check(Array(ids.prefix(4)) == ["gpt-sol", "gpt-6.1-sol", "gpt-6-sol", "gpt-5.6-sol"], "codex: Sol family newest first under gpt-sol \(ids)")
        let sol = list.first { $0.id == "gpt-sol" }
        check(sol?.engineID == "gpt-6.2-sol" && sol?.latest == true && sol?.name == "GPT-6.2-Sol", "codex: gpt-sol runs gpt-6.2-sol \(String(describing: sol))")
        check(sol?.efforts == ["low", "medium", "high", "xhigh", "max", "ultra"], "codex: efforts as Codex lists them, ultra last \(sol?.efforts ?? [])")
        check(list.first { $0.id == "gpt-luna" }?.engineID == "gpt-6-luna", "codex: Luna family's newest is 6 \(ids)")
        check(list.first { $0.engineID == "gpt-5.5" }?.efforts == ["low", "medium", "high", "xhigh"], "codex: gpt-5.5 has no max")
        check(list.allSatisfy { $0.provider == .codex }, "codex: every row is Codex's")
        check(ModelParse.codex(["data": [[String: Any]]()]) == [], "codex: an empty list is empty, not a failure")
        check(ModelParse.codex([:]) == nil, "codex: no data is a failure")

        guard let r = result("codex-rate-limits.json"), let l = PlanLimits.parseCodex(r) else { check(false, "codex: limits parsed"); return }
        check(l.pools.map(\.name) == ["Codex", "GPT-6.2-Astra"], "codex: pools named as Codex names them \(l.pools.map(\.name))")
        check(l.pools[0].fiveHour?.used == 12.5 && l.pools[0].week?.used == 41, "codex: 300 min is the 5-hour window, 10 080 the week")
        check(l.pools[0].fiveHour?.resets == Date(timeIntervalSince1970: 1797116400), "codex: resetsAt in seconds")
        check(l.pools[0].line == "5h 13% · week 41%", "codex: the title line \(l.pools[0].line)")
        check(l.pools[1].fiveHour == nil && l.pools[1].week?.used == 3 && l.pools[1].models == ["gpt-6.2-astra"], "codex: a weekly-only pool")
        check(PlanLimits.parseCodex(["rateLimits": ["limitId": "codex", "primary": ["usedPercent": 5, "windowDurationMins": 60]]]) == nil,
              "codex: a window of another length is not shown under a wrong name")
        let signedOut = CodexAccount(["account": NSNull(), "userId": NSNull(), "requiresOpenaiAuth": true])
        check(signedOut?.signedIn == false, "codex: account null + requiresOpenaiAuth is not signed in")
        let signedIn = CodexAccount(["account": ["type": "chatgpt", "email": "x@y", "planType": "plus"], "requiresOpenaiAuth": true])
        check(signedIn?.signedIn == true && signedIn?.description == "chatgpt plus", "codex: a ChatGPT sign-in")
        check(CodexAccount(["account": NSNull(), "requiresOpenaiAuth": false])?.signedIn == true, "codex: a provider without OpenAI auth runs")
    }

    func antigravity() {
        // `agy usage --json` as it answered 2026-12-10 (the Gemini pool's weekly limit used up, its 5-hour one off).
        let fixture = #"{"conversation_id":"","status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","description":"Models within this group: Gemini 4 Neon, Gemini 4 Carbon, Gemini 4 Hydrogen, Orchestrator (Neon), Orchestrator (Carbon), Orchestrator (Argon)","buckets":[{"id":"gemini-weekly","name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":0,"reset_time":"2026-12-13T04:08:15Z"},{"id":"gemini-5h","name":"Five Hour Limit Remaining","window":"5h","disabled":true,"remaining_fraction":1}]},{"name":"Claude and GPT models","description":"Models within this group: Claude Opus 5.5, Claude Sonnet 5.5","buckets":[{"id":"3p-weekly","name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":0.45575791597366333,"reset_time":"2026-12-15T14:20:24Z"},{"id":"3p-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":1,"reset_time":"1970-01-01T00:00:00Z"}]}]}}}"#
        let p = PlanLimits.parseAntigravity(Data(fixture.utf8))
        check(p?.pools.map(\.name) == ["Gemini Models", "Claude and GPT models"], "agy: both pools, named as agy names them")
        check(p?.pools.first?.models.first == "Gemini 4 Neon" && p?.pools.first?.models.count == 6, "agy: the pool's models from its description")
        check(p?.pools.first?.week?.used == 100 && p?.pools.first?.fiveHourOff == true && p?.pools.first?.fiveHour == nil,
              "agy: weekly used up, 5-hour off")
        check(p?.pools.first?.line == "week 100%", "agy: a window off is left out of the line (\(p?.pools.first?.line ?? "nil"))")
        let other = p?.pools.last
        check(other?.fiveHour?.used == 0 && other?.fiveHour?.resets == nil, "agy: a window not started has no reset (1970)")
        check(Int(other?.week?.used.rounded() ?? -1) == 54, "agy: used = 1 − remaining")
        check(p?.pool(for: "Gemini 4 Carbon")?.name == "Gemini Models" && p?.pool(for: "Claude Sonnet 5.5")?.name == "Claude and GPT models",
              "agy: a model finds its pool")
        check(PlanLimits.parseAntigravity(Data(#"{"status":"ERROR","error":"signed out"}"#.utf8)) == nil, "agy: an error is no value")
        // A 5-hour window no message has started yet (measured 2026-12-13, agy 1.5.25): remaining 1 and a reset_time of
        // the asking moment plus five hours, moving with the clock on every ask. Not a countdown: no reset, not started.
        let iso = Date.ISO8601FormatStyle()
        let asked = Date()
        func agy5h(remaining: Double, reset: Date) -> PlanLimits? {
            PlanLimits.parseAntigravity(Data(#"{"status":"SUCCESS","command":{"data":{"groups":[{"name":"Gemini Models","description":"Models within this group: Gemini 4 Neon","buckets":[{"window":"5h","remaining_fraction":\#(remaining),"reset_time":"\#(reset.formatted(iso))"}]}]}}}"#.utf8), now: asked)
        }
        let idle = agy5h(remaining: 1, reset: asked.addingTimeInterval(5 * 3600 - 2))?.pools.first?.fiveHour
        check(idle != nil && idle?.resets == nil && idle?.used == 0 && idle?.started == false,
              "agy: a full 5-hour window whose reset floats five hours ahead is not started (\(String(describing: idle)))")
        let begun = agy5h(remaining: 0.996, reset: asked.addingTimeInterval(5 * 3600 - 40))?.pools.first?.fiveHour
        check(begun?.resets != nil && begun?.started == true, "agy: a window with use in it counts down from its first message")
        let full = agy5h(remaining: 1, reset: asked.addingTimeInterval(3 * 3600))?.pools.first?.fiveHour
        check(full?.resets != nil && full?.started == true, "agy: a full window started hours ago keeps its reset")
        check(other?.fiveHour?.started == false, "agy: a 1970 reset is not started either")
        check(LimitWindow(used: 0.3, resets: asked, length: 18000).percent == "<1%" && LimitWindow(used: 0, resets: asked, length: 18000).percent == "0%"
              && LimitWindow(used: 46.4, resets: asked, length: 18000).percent == "46%",
              "limits: a little use reads «<1%», not a stale-looking «0%»")
        let suite = "ambo.usage-harness.agy"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        if let p, let d = UserDefaults(suiteName: suite) {
            MainActor.assumeIsolated {
                // Read on the fixture's own day: its weekly reset (2026-12-13 04:08 UTC) has passed since, and a window
                // past its reset is rightly left out (these three failed from that day on, the code unchanged).
                let then = Date(timeIntervalSince1970: 1796904000)   // 2026-12-10 12:00 UTC, the fixture's day
                let u = UsageLimits(provider: .gemini, defaults: d)
                u.finish(p, now: then)
                check(u.line(model: "Gemini 4 Neon", at: then) == "week 100%", "agy: a Gemini chat's line (\(u.line(model: "Gemini 4 Neon", at: then)))")
                u.finish(nil, now: then.addingTimeInterval(3600), reason: "test")
                check(u.line(model: "Gemini 4 Neon", at: then) == "week 100%", "agy: a failed fetch keeps the line")
                check(UsageLimits(provider: .gemini, defaults: d).line(model: "Gemini 4 Neon", at: then) == "week 100%", "agy: kept across a relaunch")
            }
        }
        if env["OFFLINE"] == nil, let agy = EngineBinary.agy() {
            let out = OneShot.run(agy, ["usage", "--json"], environment: EngineEnvironment.base, cwd: "/tmp", timeout: 30)
            let live = out.flatMap { PlanLimits.parseAntigravity($0.stdout) }
            print("agy live: \(live?.pools.map { "\($0.name): \($0.line)" }.joined(separator: "; ") ?? "nil")")
            check(live != nil, "agy live: today's answer parses")
        }
    }

    func names() {
        check(UsageModels.name("claude-opus-5-5") == "Opus 5.5", "name: Opus 5.5 (\(UsageModels.name("claude-opus-5-5")))")
        check(UsageModels.name("claude-haiku-5-5") == "Haiku 5.5", "name: Haiku 5.5")
        check(UsageModels.name("gemini-4-neon") == "Gemini 4 Neon", "name: Gemini 4 Neon (\(UsageModels.name("gemini-4-neon")))")
        check(UsageModels.name("gemini-3.5-flash-lite") == "Gemini 3.5 Flash Lite", "name: Gemini 3.5 Flash Lite (\(UsageModels.name("gemini-3.5-flash-lite")))")
        check(UsageModels.name("claude-sonnet-5-5-low") == "Sonnet 5.5", "name: effort suffix dropped")
    }

    // MARK: the reader

    func claudeLine(id: String, ts: String, out: Int, model: String = "claude-opus-5-5") -> String {
        #"{"type":"assistant","timestamp":"\#(ts)","message":{"id":"\#(id)","model":"\#(model)","usage":{"input_tokens":2,"cache_read_input_tokens":1000,"cache_creation_input_tokens":500,"cache_creation":{"ephemeral_5m_input_tokens":0,"ephemeral_1h_input_tokens":500},"output_tokens":\#(out)}}}"#
    }

    func reader() async {
        let root = NSTemporaryDirectory() + "ambo-usage-fixture-\(getpid())"
        let fm = FileManager.default
        try? fm.removeItem(atPath: root)
        try? fm.createDirectory(atPath: root + "/claude/proj/sess/subagents", withIntermediateDirectories: true)
        try? fm.createDirectory(atPath: root + "/gemini/conv/.system_generated/logs", withIntermediateDirectories: true)
        defer { try? fm.removeItem(atPath: root) }
        let now = Date()
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let t1 = iso.string(from: now.addingTimeInterval(-3600))
        let old = iso.string(from: now.addingTimeInterval(-40 * 86400))
        let main = root + "/claude/proj/sess.jsonl"
        // One message on three lines (its blocks), the last with the final output count; a synthetic line; a user line.
        let lines = [
            claudeLine(id: "m1", ts: t1, out: 5),
            #"{"type":"user","timestamp":"\#(t1)","message":{"role":"user","content":"hi"}}"#,
            claudeLine(id: "m1", ts: t1, out: 5),
            claudeLine(id: "m1", ts: t1, out: 40),
            #"{"type":"assistant","timestamp":"\#(t1)","message":{"id":"s","model":"<synthetic>","usage":{"output_tokens":9}}}"#,
            claudeLine(id: "m0", ts: old, out: 1000),
        ]
        try? (lines.joined(separator: "\n") + "\n").write(toFile: main, atomically: true, encoding: .utf8)
        try? (claudeLine(id: "sub1", ts: t1, out: 7, model: "claude-haiku-5-5") + "\n")
            .write(toFile: root + "/claude/proj/sess/subagents/agent-1.jsonl", atomically: true, encoding: .utf8)
        let g = root + "/gemini/conv/.system_generated/logs/transcript.jsonl"
        let gl = #"{"step_index":1,"type":"PLANNER_RESPONSE","created_at":"\#(iso.string(from: now.addingTimeInterval(-1800)))","model":"gemini-4-neon-high","input_tokens":100,"cache_read_tokens":50,"output_tokens":4,"content":"OK"}"#
        try? (gl + "\n").write(toFile: g, atomically: true, encoding: .utf8)

        let book = PriceBook(fetched: Date(), models: PricePages.anthropic(Self.anthropicExcerpt))
        let h = UsageHistory(sources: [.init(root: root + "/claude", gemini: false), .init(root: root + "/gemini", gemini: true)],
                             prices: { book })
        var s = await h.summary(since: now.addingTimeInterval(-86400), now: now)
        let opus = s.byModel.first { $0.model == "claude-opus-5-5" }?.tally
        check(opus?.requests == 1 && opus?.output == 40, "reader: a message on three lines counts once, last line's usage (\(String(describing: opus)))")
        check(opus?.cacheRead == 1000 && opus?.write1h == 500 && opus?.write5m == 0, "reader: cache kinds")
        check(s.byModel.contains { $0.model == "claude-haiku-5-5" && $0.tally.output == 7 }, "reader: helpers' logs counted")
        let gem = s.byModel.first { $0.model == "gemini-4-neon" }?.tally
        check(gem?.total == 154 && gem?.unpriced == 1 && gem?.cost == 0, "reader: Gemini step counted, effort dropped, unpriced")
        check(!s.byModel.contains { $0.model == "<synthetic>" }, "reader: synthetic lines skipped")
        check(s.total.requests == 3, "reader: 3 requests in the last day (\(s.total.requests))")
        let month = await h.summary(since: now.addingTimeInterval(-60 * 86400), now: now)
        check(month.total.output == 40 + 7 + 4 + 1000, "reader: an old message in a recent file still counts in a longer span")

        // Appended: the same message's later line, a line cut mid-write, then its end.
        let fh = FileHandle(forWritingAtPath: main)!
        fh.seekToEndOfFile()
        fh.write(Data((claudeLine(id: "m1", ts: t1, out: 60) + "\n").utf8))
        let next = claudeLine(id: "m2", ts: t1, out: 3)
        let cut = next.index(next.startIndex, offsetBy: next.count / 2)
        fh.write(Data(next[..<cut].utf8))
        try? fh.close()
        s = await h.summary(since: now.addingTimeInterval(-86400), now: now)
        let opus2 = s.byModel.first { $0.model == "claude-opus-5-5" }?.tally
        check(opus2?.requests == 1 && opus2?.output == 60, "reader: an appended later line replaces the message's count; a half line waits")
        let fh2 = FileHandle(forWritingAtPath: main)!
        fh2.seekToEndOfFile()
        fh2.write(Data((String(next[cut...]) + "\n").utf8))
        try? fh2.close()
        s = await h.summary(since: now.addingTimeInterval(-86400), now: now)
        let opus3 = s.byModel.first { $0.model == "claude-opus-5-5" }?.tally
        check(opus3?.requests == 2 && opus3?.output == 63, "reader: the finished line is read (\(String(describing: opus3)))")

        // Rewritten shorter: read again from the start.
        try? (claudeLine(id: "m9", ts: t1, out: 11) + "\n").write(toFile: main, atomically: true, encoding: .utf8)
        s = await h.summary(since: now.addingTimeInterval(-86400), now: now)
        let opus4 = s.byModel.first { $0.model == "claude-opus-5-5" }?.tally
        check(opus4?.requests == 1 && opus4?.output == 11, "reader: a rewritten file is read again, the old counts gone")
        try? fm.removeItem(atPath: g)
        s = await h.summary(since: now.addingTimeInterval(-86400), now: now)
        check(!s.byModel.contains { $0.model == "gemini-4-neon" }, "reader: a deleted log drops out")
    }


    // MARK: usage panel v2 (everything the commands return, split by provider, four periods)

    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("fixtures")

    /// Today's whole answers of both commands, as dumped 2026-12-10: every part of them lands somewhere.
    func fullAnswers() {
        guard let cd = try? Data(contentsOf: Self.fixtures.appendingPathComponent("claude-usage-2026-12-10.json")),
              let ad = try? Data(contentsOf: Self.fixtures.appendingPathComponent("agy-usage-2026-12-10.json")) else {
            check(false, "v2: fixtures read"); return
        }
        let c = PlanLimits.parse(cd)
        check(c?.pools.map(\.name) == ["Claude", "Fable"], "v2 claude: session + all-models week in the main pool, Fable its own")
        check(c?.plan == "You are currently using your subscription to power your Claude Code usage", "v2 claude: the plan line kept (\(c?.plan ?? "nil"))")
        check(c?.notes?.hasPrefix("What's contributing to your usage?") == true && c?.notes?.hasSuffix("Top MCP servers: t3-code 1%") == true,
              "v2 claude: «What's contributing» kept whole, to its last line")
        check(c?.notes?.contains("Current ") == false, "v2 claude: the limits are not repeated in the notes")
        let a = PlanLimits.parseAntigravity(ad)
        check(a?.notes?.hasPrefix("Within each group, models share a weekly limit") == true, "v2 agy: the command's description kept")
        check(a?.pools.first?.week?.note?.contains("AI credits") == true, "v2 agy: a bucket's own sentence kept on its window")
        check(a?.pools.first?.offNote?.contains("does not currently apply") == true, "v2 agy: the sentence of a window not in effect kept")
        check(a?.pools.last?.fiveHour?.note == nil, "v2 agy: a bucket without a description has no note")
        // Kept across launches with the new fields (Codable), and an old saved value without them still decodes.
        let round = c.flatMap { try? JSONEncoder().encode($0) }.flatMap { try? JSONDecoder().decode(PlanLimits.self, from: $0) }
        check(round == c, "v2: limits with notes survive a save")
        let oldSaved = #"{"pools":[{"name":"Claude","models":[],"fiveHourOff":false,"week":{"used":5,"length":604800}}]}"#
        check((try? JSONDecoder().decode(PlanLimits.self, from: Data(oldSaved.utf8)))?.week?.used == 5, "v2: a value saved by the old build still reads")
        check(c?.shown(at: UsageDates.parse("2026-12-10T12:00:00Z")!)?.notes == c?.notes, "v2: shown() keeps the notes")
    }

    /// The periods' first hours and bar units, on a fixed calendar and moment.
    func periods() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Europe/Kyiv")!
        let now = UsageDates.parse("2026-12-10T12:39:50Z")!          // 14:39:50 in Kyiv
        let first = UsageDates.parse("2026-11-30T04:04:44Z")!        // 06:04 in Kyiv
        check(UsagePeriod.day.start(now: now, first: first, calendar: cal) == UsageDates.parse("2026-12-09T13:00:00Z"),
              "period: 24 Hours = the current hour and the 23 before")
        check(UsagePeriod.week.start(now: now, first: first, calendar: cal) == UsageDates.parse("2026-12-03T22:00:00Z"),
              "period: 7 Days from midnight six days back (Kyiv)")
        check(UsagePeriod.month.start(now: now, first: first, calendar: cal) == UsageDates.parse("2026-11-10T22:00:00Z"),
              "period: 30 Days from midnight 29 days back")
        check(UsagePeriod.all.start(now: now, first: first, calendar: cal) == UsageDates.parse("2026-11-29T22:00:00Z"),
              "period: All Time from the midnight before the first record")
        check(UsagePeriod.all.start(now: now, first: nil, calendar: cal) == UsageDates.parse("2026-12-09T22:00:00Z"),
              "period: All Time with no record is today")
        check(UsagePeriod.day.unit(from: now, now: now) == .hour && UsagePeriod.month.unit(from: now.addingTimeInterval(-30 * 86400), now: now) == .day,
              "period: hours for a day, days for a month")
        check(UsagePeriod.all.unit(from: now.addingTimeInterval(-92 * 86400), now: now) == .day
              && UsagePeriod.all.unit(from: now.addingTimeInterval(-93 * 86400), now: now) == .weekOfYear
              && UsagePeriod.all.unit(from: now.addingTimeInterval(-800 * 86400), now: now) == .month,
              "period: All Time by day to 92 days, by week to two years, then by month")
        check(UsagePeriod.allCases.map(\.title) == ["24 Hours", "7 Days", "30 Days", "All Time"], "period: his four, in order")

        // Bars: hours folded into days per provider; every token lands in exactly one bar.
        let h0 = Int(UsageDates.parse("2026-12-09T21:00:00Z")!.timeIntervalSince1970 / 3600)   // 23:00 Kyiv, Dec 9
        var s = UsageSummary()
        s.providers[.claude] = UsageSlice(total: Tally(), byModel: [], byHour: [h0: Tally(output: 10, cost: 1), h0 + 1: Tally(output: 20, cost: 2)])
        s.providers[.gemini] = UsageSlice(total: Tally(), byModel: [], byHour: [h0 + 1: Tally(output: 5), h0 - 500: Tally(output: 99)])
        let start = UsagePeriod.week.start(now: now, first: nil, calendar: cal)
        let bars = UsageBar.bars(s, period: .week, start: start, now: now, calendar: cal)
        let claude = bars.filter { $0.provider == .claude }, gemini = bars.filter { $0.provider == .gemini }
        check(claude.count == 2 && claude.map(\.tokens) == [10, 20] && claude.map(\.cost) == [1, 2],
              "bars: 23:00 and 00:00 Kyiv fall on two days (\(claude.map(\.tokens)))")
        check(gemini.map(\.tokens) == [5], "bars: an hour before the period is left out, the provider kept apart")
        check(claude.last?.start == gemini.first?.start && claude.last?.id != gemini.first?.id, "bars: the same day, one bar per provider")
        let hourly = UsageBar.bars(s, period: .day, start: UsagePeriod.day.start(now: now, first: nil, calendar: cal), now: now, calendar: cal)
        check(hourly.reduce(0) { $0 + $1.tokens } == 35, "bars: 24 Hours sums every hour in the span (\(hourly.reduce(0) { $0 + $1.tokens }))")
    }

    /// Tokens split by where they were spent: Claude Code's logs are Claude's, agy's are Antigravity's, whatever the model.
    func split() async {
        let root = NSTemporaryDirectory() + "ambo-usage-split-\(getpid())"
        let fm = FileManager.default
        try? fm.removeItem(atPath: root)
        defer { try? fm.removeItem(atPath: root) }
        try? fm.createDirectory(atPath: root + "/claude/p", withIntermediateDirectories: true)
        try? fm.createDirectory(atPath: root + "/gemini/c/.system_generated/logs", withIntermediateDirectories: true)
        let now = Date()
        let iso = ISO8601DateFormatter()
        let t = iso.string(from: now.addingTimeInterval(-600))
        let old = iso.string(from: now.addingTimeInterval(-10 * 86400))
        try? ([claudeLine(id: "a", ts: t, out: 100), claudeLine(id: "b", ts: old, out: 1, model: "claude-sonnet-5-5")].joined(separator: "\n") + "\n")
            .write(toFile: root + "/claude/p/s.jsonl", atomically: true, encoding: .utf8)
        let g = [#"{"created_at":"\#(t)","model":"gemini-4-neon-high","input_tokens":10,"output_tokens":3}"#,
                 #"{"created_at":"\#(t)","model":"claude-opus-5-5-low","input_tokens":7,"output_tokens":2}"#]
        try? (g.joined(separator: "\n") + "\n").write(toFile: root + "/gemini/c/.system_generated/logs/transcript.jsonl", atomically: true, encoding: .utf8)
        let book = PriceBook(fetched: Date(), models: PricePages.anthropic(Self.anthropicExcerpt) + PricePages.google(Self.googleExcerpt))
        let h = UsageHistory(sources: [.init(root: root + "/claude", gemini: false), .init(root: root + "/gemini", gemini: true)], prices: { book })
        let day = await h.summary(since: now.addingTimeInterval(-86400), now: now)
        let c = day.slice(.claude), a = day.slice(.gemini)
        check(c.total.output == 100 && a.total.output == 5, "split: each provider its own tokens (\(c.total.output), \(a.total.output))")
        check(a.byModel.map(\.model).sorted() == ["claude-opus-5-5", "gemini-4-neon"], "split: Opus through agy counts under Antigravity")
        check(!c.byModel.contains { $0.model.hasPrefix("gemini") }, "split: no Antigravity model under Claude")
        var sum = c.total; sum += a.total
        var noCost = sum, totalNoCost = day.total
        noCost.cost = 0; totalNoCost.cost = 0
        check(noCost == totalNoCost && abs(sum.cost - day.total.cost) < 1e-12, "split: the providers add up to the total, cost included")
        check(abs(a.total.cost - ((7 * 4 + 2 * 20) / 1e6 + (10 * 3 + 3 * 15) / 1e6)) < 1e-12,
              "split: Antigravity's cost from both makers' prices ($\(a.total.cost))")
        check(c.byHour.values.reduce(0) { $0 + $1.total } == c.total.total, "split: a provider's hours add up to its total")
        let all = await h.summary(since: .distantPast, now: now)
        check(all.slice(.claude).total.output == 101, "split: All Time takes the old line too")
        let firstClaude = all.firstOf[.claude].map { Int($0.timeIntervalSince1970 / 3600) }
        check(firstClaude == Int(iso.date(from: old)!.timeIntervalSince1970 / 3600) && all.first == all.firstOf[.claude],
              "split: All Time starts at the first record's hour")
    }

    /// A log that disappears keeps its hours in Ambo's archive, across a relaunch; an unreadable folder archives nothing.
    func archive() async {
        let root = NSTemporaryDirectory() + "ambo-usage-archive-\(getpid())"
        let fm = FileManager.default
        try? fm.removeItem(atPath: root)
        defer { try? fm.removeItem(atPath: root) }
        try? fm.createDirectory(atPath: root + "/claude/p", withIntermediateDirectories: true)
        let url = URL(fileURLWithPath: root + "/data/usage-archive.json")
        let now = Date()
        let t = ISO8601DateFormatter().string(from: now.addingTimeInterval(-20 * 86400))
        let log = root + "/claude/p/s.jsonl"
        try? (claudeLine(id: "x", ts: t, out: 42) + "\n").write(toFile: log, atomically: true, encoding: .utf8)
        let src: [UsageHistory.Source] = [.init(root: root + "/claude", gemini: false)]
        let h = UsageHistory(sources: src, archive: url, prices: { nil })
        var s = await h.summary(since: .distantPast, now: now)
        check(s.total.output == 42 && !fm.fileExists(atPath: url.path), "archive: nothing written while the log is there")
        try? fm.removeItem(atPath: log)
        s = await h.summary(since: .distantPast, now: now)
        check(s.total.output == 42 && fm.fileExists(atPath: url.path), "archive: a deleted log's hours stay counted and are saved")
        let again = await UsageHistory(sources: src, archive: url, prices: { nil }).summary(since: .distantPast, now: now)
        check(again.total.output == 42 && again.slice(.claude).total.output == 42, "archive: read back after a relaunch")
        check(await UsageHistory(sources: src, archive: url, prices: { nil }).summary(since: now.addingTimeInterval(-86400), now: now).total.output == 0,
              "archive: its hours obey the period")
        // A folder that cannot be listed (moved, a volume away) says nothing about its logs: nothing archived twice.
        try? (claudeLine(id: "y", ts: t, out: 8) + "\n").write(toFile: log, atomically: true, encoding: .utf8)
        let h2 = UsageHistory(sources: src, archive: url, prices: { nil })
        _ = await h2.summary(since: .distantPast, now: now)
        try? fm.moveItem(atPath: root + "/claude", toPath: root + "/away")
        let gone = await h2.summary(since: .distantPast, now: now)
        check(gone.total.output == 50, "archive: an unreadable folder keeps what was read (\(gone.total.output))")
        let fresh = await UsageHistory(sources: src, archive: url, prices: { nil }).summary(since: .distantPast, now: now)
        check(fresh.total.output == 42, "archive: and archives nothing of it (\(fresh.total.output))")
    }

    // MARK: titles

    func titles() {
        check(ChatTitler.clean("«Иконка Ambo».") == "Иконка Ambo", "title: quotes and period off")
        check(ChatTitler.clean("Title: Usage popover\nsecond line") == "Usage popover", "title: label and second line off")
        check(ChatTitler.clean("  \"Лимиты Claude\"  ") == "Лимиты Claude", "title: spaces and straight quotes off")
        check(ChatTitler.named("Архив вместо удаления чатов") == .unclear && ChatTitler.named("Электроэнцефалографическое исследование") == .unclear
              && ChatTitler.named("Недавно удалённые чаты") == .title("Недавно удалённые чаты"), "title: over three words or 32 characters it is dropped, not cut")
        check(ChatTitler.maxLength == 32, "title: at most 32 characters")
        check(ChatTitler.due(messages: 1, times: 0) && !ChatTitler.due(messages: 1, times: 1) && !ChatTitler.due(messages: 4, times: 3)
              && ChatTitler.due(messages: 5, times: 3) && !ChatTitler.due(messages: 900, times: 9), "title: written at 1, 2, 3, 5 … messages, nine times at most")
        let on = ChatTitler.prompt(user: "Что по задачам?", current: "Список задач", recent: ["Доводим Ambo до выпуска"])
        check(on.contains("Current title: Список задач") && on.contains("- Доводим Ambo до выпуска"), "title: a chat that went on gives its title and latest messages")
        check(ChatTitler.needsAnswer(user: "") && ChatTitler.needsAnswer(user: "привет") && !ChatTitler.needsAnswer(user: "Сделай короткие названия чатов"),
              "title: short or empty start waits for the first answer")
        check(ChatTitler.prompt(user: "глянь", assistant: "Это ошибка 500 в API").contains("Assistant:\nЭто ошибка 500 в API"),
              "title: deferred prompt carries the assistant answer")
        check(ChatTitler.clean("  ") == nil && ChatTitler.clean("\"\".") == nil, "title: nothing usable is nil")
        check(ChatTitler.result(Data(#"{"type":"result","is_error":false,"result":"Белая полоска"}"#.utf8)) == "Белая полоска", "title: CLI JSON result read")
        check(ChatTitler.result(Data(#"{"type":"result","is_error":true,"result":"Not logged in"}"#.utf8)) == nil, "title: CLI error is no title")
        check(ChatTitler.named("?") == .unclear && ChatTitler.named("«?».\nToo early.") == .unclear && ChatTitler.named("\"?\"") == .unclear
              && ChatTitler.named("Иконка Ambo") == .title("Иконка Ambo") && ChatTitler.named("  ") == nil, "title: «?» says the subject is not clear yet")
        func first(_ t: String, _ files: [String] = []) -> String { Chat.autoTitle(text: t, attachments: files) }
        check(first("Почини звук. Потом займись остальным.") == "Почини звук. Потом займись…", "title: a short first sentence goes on (\(first("Почини звук. Потом займись остальным.")))")
        check(first("Сделай иконку для Ambo. Потом остальное.") == "Сделай иконку для Ambo", "title: the first sentence (\(first("Сделай иконку для Ambo. Потом остальное.")))")
        check(first("Здравствуй") == "Здравствуй" && first("", ["/a/IMG 1.png", "/a/b.mp4"]) == "IMG 1.png", "title: a greeting as it is, no words: the first file")
        let cut = first("Надо провести полноценное исследование на тему графиков")
        check(cut.count <= 32 && cut == "Надо провести полноценное…", "title: cut at a word, 32 with its mark (\(cut))")
        let args = ChatTitler.arguments()
        check(args.contains("--no-session-persistence") && args.contains("--strict-mcp-config") && args.contains("haiku"),
              "title: lean headless request (no session saved, no MCP, Haiku)")
        check(ChatTitler.prompt(user: String(repeating: "a", count: 5000)).count < 2100, "title: prompt cut short")
        check(ChatTitler.prompt(user: "x", taken: ["Один", "Два"]).contains("- Один\n- Два"), "title: the newest titles go with the prompt")
        check(!ChatTitler.prompt(user: "x").contains("already"), "title: no list when there are no other chats")
        // Each provider names its own chats.
        let agy = ModelParse.antigravity(Data("""
            gemini-4-neon-high\tGemini 4 Neon (High)
            gemini-4-neon-low\tGemini 4 Neon (Low)
            gemini-4-carbon-medium\tGemini 4 Carbon (Medium)
            gemini-4-hydrogen-high\tGemini 4 Hydrogen (High)
            gemini-4-hydrogen-low\tGemini 4 Hydrogen (Low)
            gemini-pro-orchestrator\tOrchestrator (Carbon)
            claude-sonnet-5-5-low\tClaude Sonnet 5.5 (Low)
            """.utf8)) ?? []
        let pickG = ChatTitler.smallest(.gemini, among: agy)
        check(pickG?.model == "gemini-4-hydrogen-low" && pickG?.effort == nil,
              "title: Antigravity's smallest Gemini at its lowest effort (\(pickG?.model ?? "nil"))")
        let noSmall = (ModelParse.antigravity(Data("gemini-4-carbon-medium\tGemini 4 Carbon (Medium)\nclaude-haiku-5-5-low\tClaude Haiku 5.5 (Low)\n".utf8)) ?? [])
        check(ChatTitler.smallest(.gemini, among: noSmall) == nil,
              "title: no small Gemini listed, no request (never a large model, never another maker's from Antigravity's pool)")
        check(ChatTitler.smallest(.claude, among: [])?.model == "haiku", "title: Claude's is its haiku alias")
        let codexModels = [ModelInfo(id: "gpt-astra", name: "Astra", provider: .codex, efforts: ["low", "high"], wire: "gpt-6.2-astra"),
                           ModelInfo(id: "gpt-luna", name: "Luna", provider: .codex, efforts: ["low", "medium"], wire: "gpt-6-luna")]
        let pickC = ChatTitler.smallest(.codex, among: codexModels)
        check(pickC?.model == "gpt-6-luna" && pickC?.effort == "low", "title: Codex's smallest at its lowest effort")
        check(ChatTitler.smallest(.codex, among: agy) == nil, "title: a provider's pick is among its own models only")
        let rG = ChatTitler.request(.gemini, model: "gemini-4-hydrogen-low", effort: nil, prompt: "User:\nhello")
        check(rG.stdin == nil && rG.arguments.first == "-p" && rG.arguments[1].hasPrefix(ChatTitler.instructions) && rG.arguments[1].hasSuffix("User:\nhello")
              && rG.arguments.contains("--disable-slash-commands") && rG.arguments.contains("json"),
              "title: agy's request carries the instructions and the message in its prompt")
        let rC = ChatTitler.request(.codex, model: "gpt-6-luna", effort: "low", prompt: "User:\nhello")
        check(rC.arguments.prefix(2) == ["exec", "--ephemeral"] && rC.arguments.contains("read-only") && rC.arguments.last == "-"
              && rC.stdin.map { String(decoding: $0, as: UTF8.self) }?.hasSuffix("User:\nhello") == true,
              "title: Codex's request is ephemeral, read-only and not on the command line")
        let aG = ChatTitler.answer(.gemini, Data(#"{"conversation_id":"abc-1","status":"SUCCESS","response":"Белая полоска\n","usage":{}}"#.utf8))
        check(aG.text == "Белая полоска\n" && aG.conversation == "abc-1", "title: agy's answer and the conversation it saved")
        let aF = ChatTitler.answer(.gemini, Data(#"{"conversation_id":"abc-2","status":"ERROR","response":"quota"}"#.utf8))
        check(aF.text == nil && aF.conversation == "abc-2", "title: a failed agy request still names its conversation, to delete")
        check(ChatTitler.forget(conversation: "abc-1") == ["conversations", "clean", "-y", "abc-1"], "title: agy's own delete command")
        check(ChatTitler.answer(.codex, Data("  Usage popover design\n".utf8)).text == "Usage popover design", "title: Codex's answer is its output")
    }

    // MARK: Copy Chat

    func markdown() {
        let d = Date()
        let edit = ToolStep(id: "t1", verb: "Edited", detail: "Sources/A.swift", symbol: "pencil",
                            input: "Sources/A.swift\n-old line\n+new line", output: "ok")
        let cmd = ToolStep(id: "t2", verb: "Ran", detail: "echo ```", symbol: "terminal", failed: true,
                           input: "echo ```", output: "``` inside output")
        let chat = Chat(id: UUID(), title: "Тест", provider: .claude, model: "opus", effort: "medium", sessionId: nil,
                        pinned: false, created: d, updated: d, messages: [
            Message(id: UUID(), role: .user, text: "Посмотри файл", attachments: ["/Users/x/a b.png"], quote: "цитата\nвторая", date: d),
            Message(id: UUID(), role: .assistant, text: "думаю\n\nдальше", attachments: [], quote: nil, date: d, kind: .thinking),
            Message(id: UUID(), role: .assistant, text: "Сейчас посмотрю файл.", attachments: [], quote: nil, date: d),
            Message(id: UUID(), role: .assistant, text: "", attachments: [], quote: nil, date: d, kind: .tool, tool: edit),
            Message(id: UUID(), role: .assistant, text: "", attachments: [], quote: nil, date: d, kind: .tool, tool: cmd),
            Message(id: UUID(), role: .assistant, text: "Готово.", attachments: [], quote: nil, date: d),
        ], contextPercent: nil)
        let md = ChatMarkdown.markdown(chat, work: true)
        try? md.write(toFile: NSTemporaryDirectory() + "ambo-copy-chat.md", atomically: true, encoding: .utf8)
        check(md.hasPrefix("# Тест\n\n## User\n\n> цитата\n> вторая\n\nПосмотри файл\n\nAttachments:\n- /Users/x/a b.png"), "copy: user part (quote, text, absolute path)")
        check(md.components(separatedBy: "## Assistant").count == 2, "copy: one Assistant heading for the whole turn")
        check(md.contains("> **Thinking**\n>\n> думаю\n>\n> дальше"), "copy: thinking whole, as a quote")
        check(md.contains("**Edited** `Sources/A.swift`\n\n```diff\nSources/A.swift\n-old line\n+new line\n```\n\nOutput:\n```\nok\n```"), "copy: an edit as a diff with its output")
        check(md.contains("**Ran** ```` echo ``` ```` (failed)") && md.contains("````\n``` inside output\n````"), "copy: backticks inside never close a fence")
        check(md.hasSuffix("Готово.\n"), "copy: the answer last")
        let plain = ChatMarkdown.markdown(chat, work: false)
        check(md.contains("Сейчас посмотрю файл."), "copy: the narration between steps in the transcript")
        check(!plain.contains("Thinking") && !plain.contains("Edited") && plain.contains("Готово.") && plain.contains("/Users/x/a b.png"),
              "copy conversation: only what was said, attachments kept")
        check(!plain.contains("Сейчас посмотрю"), "copy conversation: the narration before the last step left out")
        // A turn with no steps keeps all its prose; a turn stopped on a step keeps its last prose.
        let turns = [
            Message(id: UUID(), role: .user, text: "Первый", attachments: [], quote: nil, date: d),
            Message(id: UUID(), role: .assistant, text: "Часть один.", attachments: [], quote: nil, date: d),
            Message(id: UUID(), role: .assistant, text: "Часть два.", attachments: [], quote: nil, date: d),
            Message(id: UUID(), role: .user, text: "Второй", attachments: [], quote: nil, date: d),
            Message(id: UUID(), role: .assistant, text: "Начинаю.", attachments: [], quote: nil, date: d),
            Message(id: UUID(), role: .assistant, text: "Проверяю.", attachments: [], quote: nil, date: d),
            Message(id: UUID(), role: .assistant, text: "", attachments: [], quote: nil, date: d, kind: .tool, tool: cmd),
        ]
        let t = ChatMarkdown.markdown(title: "", messages: turns, work: false)
        check(t.contains("Часть один.") && t.contains("Часть два."), "copy conversation: a turn without steps whole")
        check(!t.contains("Начинаю.") && t.contains("Проверяю.") && !t.contains("**Ran**"), "copy conversation: a turn stopped on a step keeps its last words")
    }

    // MARK: real logs

    func realLogs() async {
        // An hour boundary a week back, so the reader's hours and aiusage's timestamps cut at the same instant.
        let now = Date()
        let since = Date(timeIntervalSince1970: (floor(now.timeIntervalSince1970 / 3600) - 7 * 24) * 3600)
        // Prices from the providers' pages, kept in a folder of the harness's own (never the user's data folder).
        let pdir = NSTemporaryDirectory() + "ambo-prices-\(getpid())"
        setenv("AMBO_PRICES_DIR", pdir, 1)
        defer { try? FileManager.default.removeItem(atPath: pdir) }
        await Prices.shared.refreshIfOld()
        let models = await Prices.shared.current()?.models.count ?? 0
        print("prices read live: \(models) models")
        check(models > 30, "real logs: prices read from both pages (\(models) models)")
        let h = UsageHistory()
        let t0 = Date()
        let s = await h.summary(since: since, now: now)
        let first = Date().timeIntervalSince(t0)
        let t1 = Date()
        _ = await h.summary(since: since, now: Date())
        let again = Date().timeIntervalSince(t1)
        print(String(format: "real logs: first read %.2f s, next %.3f s; 7 days %ld requests, %ld tokens, $%.2f", first, again,
                     s.total.requests, s.total.total, s.total.cost))
        check(again < 1.0, "real logs: a second look reads only what is new (\(again) s)")

        let iso = ISO8601DateFormatter()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: NSHomeDirectory() + "/.local/bin/aiusage")
        p.arguments = ["--since", iso.string(from: since), "--no-limits", "--json", "-p", "all"]
        // aiusage is the agents' own cross-check (never a source of the app): tokens of both, cost of Claude's logs, whose
        // official prices both read the same; its Gemini prices are its own table.
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { check(false, "real logs: aiusage runs"); return }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let g = o["global"] as? [String: Any] else { check(false, "real logs: aiusage answer"); return }
        let theirTokens = (g["total_tokens"] as? NSNumber)?.intValue ?? -1
        let theirCost = (g["cost_usd"] as? NSNumber)?.doubleValue ?? -1
        let theirTurns = (g["turns"] as? NSNumber)?.intValue ?? -1
        print("aiusage same span: \(theirTurns) requests, \(theirTokens) tokens, $\(theirCost)")
        // The logs grow while both run (the running agents write to them): a small difference is the newest lines.
        let dt = abs(Double(s.total.total - theirTokens)) / Double(max(1, theirTokens))
        check(dt < 0.002, "real logs: tokens match aiusage within 0.2 % (\(s.total.total) vs \(theirTokens))")
        _ = theirCost
        let claudeOnly = await UsageHistory(sources: [UsageHistory.defaultSources[0]]).summary(since: since, now: now)
        let q = Process()
        q.executableURL = p.executableURL
        q.arguments = ["--since", iso.string(from: since), "--no-limits", "--json", "-p", "claude"]
        let qp = Pipe()
        q.standardOutput = qp
        q.standardError = FileHandle.nullDevice
        guard (try? q.run()) != nil else { return }
        let qd = qp.fileHandleForReading.readDataToEndOfFile()
        q.waitUntilExit()
        let qo = try? JSONSerialization.jsonObject(with: qd) as? [String: Any]
        let claudeCost = (((qo?["providers"] as? [String: Any])?["claude"] as? [String: Any])?["stats"] as? [String: Any])?["cost_usd"] as? NSNumber
        let dc = abs(claudeOnly.total.cost - (claudeCost?.doubleValue ?? -1)) / max(0.01, claudeCost?.doubleValue ?? 1)
        check(dc < 0.005, "real logs: Claude's API-price cost matches aiusage within 0.5 % ($\(claudeOnly.total.cost) vs $\(claudeCost ?? -1))")
    }

    /// Claude Code's children say who started them (the documented client-app name and Ambo's own entrypoint)
    /// (EngineEnvironment.claude; anthropics/claude-code#97074).
    func claudeEnvironment() {
        let base = EngineEnvironment.base, claude = EngineEnvironment.claude
        check(claude[EngineEnvironment.clientAppKey] == (base[EngineEnvironment.clientAppKey] ?? "ambo"),
              "Claude children: CLAUDE_AGENT_SDK_CLIENT_APP names the app (a value from the person's shell stays)")
        check(claude[EngineEnvironment.entrypointKey] == (base[EngineEnvironment.entrypointKey] ?? "ambo"),
              "Claude children: CLAUDE_CODE_ENTRYPOINT is Ambo's own (a value from the person's shell stays)")
        check(Set(claude.keys).subtracting(base.keys).subtracting([EngineEnvironment.clientAppKey, EngineEnvironment.entrypointKey]).isEmpty,
              "Claude children: nothing else is added to the login shell's environment")
    }

    func liveTitle() async {
        let out = OneShot.run(EngineBinary.claude() ?? "/opt/homebrew/bin/claude", ChatTitler.arguments(),
                              stdin: Data(ChatTitler.prompt(user: "Почему под полем ввода видна белая полоска с @@?").utf8),
                              environment: EngineEnvironment.claude, timeout: 60)
        let title = out.flatMap { ChatTitler.result($0.stdout) }.flatMap(ChatTitler.clean)
        print("live title: \(title ?? "nil")")
        check(title != nil && (title?.count ?? 99) <= ChatTitler.maxLength, "live: Haiku wrote a usable title")
        // Two day chats opened the same way: the second must not repeat the first's title.
        let taken = ["Статус текущих задач", "Задачи по проекту", "Обзор входящих и задач"]
        let out2 = OneShot.run(EngineBinary.claude() ?? "/opt/homebrew/bin/claude", ChatTitler.arguments(),
                               stdin: Data(ChatTitler.prompt(user: "Статус текущих задач. Что там с иконкой Ambo и ночной сборкой?", taken: taken).utf8),
                               environment: EngineEnvironment.claude, timeout: 60)
        let title2 = out2.flatMap { ChatTitler.result($0.stdout) }.flatMap(ChatTitler.clean)
        print("live title with taken ones: \(title2 ?? "nil")")
        check(title2 != nil && !taken.contains(title2 ?? ""), "live: a title differs from the chats already in the list")
        // Antigravity's route, when agy is installed and lists a small Gemini: one real request, its conversation deleted.
        if let agy = EngineBinary.agy(),
           let listed = OneShot.run(agy, ["models"], environment: EngineEnvironment.base, cwd: "/tmp", timeout: 30).flatMap({ ModelParse.antigravity($0.stdout) }),
           let pick = ChatTitler.smallest(.gemini, among: listed) {
            let req = ChatTitler.request(.gemini, model: pick.model, effort: pick.effort,
                                         prompt: ChatTitler.prompt(user: "Почему под полем ввода видна белая полоска с @@?"))
            let out3 = OneShot.run(agy, req.arguments, environment: EngineEnvironment.base, timeout: 90)
            let a: (text: String?, conversation: String?) = out3.map { ChatTitler.answer(.gemini, $0.stdout) } ?? (nil, nil)
            let title3 = a.text.flatMap(ChatTitler.clean)
            print("live agy title (\(pick.model)): \(title3 ?? "nil")")
            check(title3 != nil && (title3?.count ?? 99) <= ChatTitler.maxLength, "live: Antigravity's smallest model wrote a usable title")
            var gone = false
            if let id = a.conversation {
                _ = OneShot.run(agy, ChatTitler.forget(conversation: id), environment: EngineEnvironment.base, timeout: 30)
                let left = OneShot.run(agy, ["conversations", "list", "--limit", "0"], environment: EngineEnvironment.base, timeout: 30)
                gone = left.map { !String(decoding: $0.stdout, as: UTF8.self).contains(id) } ?? false
            }
            check(gone, "live: the conversation agy saved for the title is deleted")
        }
    }
}
