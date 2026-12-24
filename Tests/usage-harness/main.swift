import Foundation

// Harness for Usage.swift, on fixtures; unless OFFLINE=1 also today's real `agy usage` answer.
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
        await backoff()
        await keepsLastKnown()
        await MainActor.run { antigravity() }
        await reader()
        await archive()
    }

    // MARK: limits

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

    // MARK: Antigravity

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
        // Claude's limits name a family, its models a version too: a spent family week showed as the plan's.
        let fable = PlanLimits.parse(Data(#"{"type":"result","is_error":false,"result":"Current session: 40% used\nCurrent week (all models): 21% used\nCurrent week (Fable): 100% used"}"#.utf8))
        check(fable?.pool(for: "Fable 5.2")?.week?.used == 100 && fable?.pool(for: "Fable 5.2")?.fiveHour?.used == 40, "Claude: a model of the family has its week and the plan's session")
        check(fable?.pool(for: "Opus 5.6")?.week?.used == 21, "Claude: another model has the plan's")
        func far(_ p: LimitPool) -> RemoteLimitPool {
            func w(_ w: LimitWindow?) -> RemoteLimitWindow? { w.map { RemoteLimitWindow(used: $0.used, resets: $0.resets, length: 0) } }
            return RemoteLimitPool(name: p.name, models: p.models, fiveHour: w(p.fiveHour), week: w(p.week), fiveHourOff: p.fiveHourOff)
        }
        let phone = RemoteLimits(provider: "claude", name: "Claude", pools: (fable?.pools ?? []).map(far))
        check(phone.line(model: "Fable 5.2") == "5h 40% · week 100%" && phone.line(model: "Opus 5.6") == "5h 40% · week 21%", "the phone's line says the same: \(phone.line(model: "Fable 5.2"))")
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
}
