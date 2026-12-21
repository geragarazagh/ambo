// AMBO_SELFTEST=night1213: offscreen, on a copy of real chats, checks the reader's
// place: a chat left mid-way opens again at the same line after another chat was shown; a chat left at
// its end opens at its end.
import AppKit

#if STUB_TRANSCRIPT
@MainActor enum Night1213 { static func run() async { SelfTest.log("night1213 needs the real transcript") } }
#else
@MainActor enum Night1213 {
    private static var pass = 0, fail = 0
    private static func check(_ ok: Bool, _ what: String) {
        if ok { pass += 1 } else { fail += 1 }
        SelfTest.log((ok ? "ok   " : "FAIL ") + what)
    }
    private static func pause(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }

    static func run() async {
        if ProcessInfo.processInfo.environment["NIGHT1213"] == "setup" { await setup(); return }
        if ProcessInfo.processInfo.environment["NIGHT1213"] == "timeline" { await timeline(); return }
        if ProcessInfo.processInfo.environment["NIGHT1213"] == "install" { await install(); return }
        if ProcessInfo.processInfo.environment["NIGHT1213"] == "stream" { await stream(); return }
        guard let main = (NSApp.delegate as? AppDelegate)?.main, let w = main.window else { SelfTest.log("no window"); return }
        let t = main.pane.transcript
        let big = Store.shared.chats.values.sorted { $0.messages.count > $1.messages.count }
        guard big.count >= 3 else { SelfTest.log("needs three chats"); return }
        let a = big[0].id, b = big[1].id, c = big[2].id
        func open(_ id: UUID) async { main.show(id); main.sidebar.select(id); w.displayIfNeeded(); await pause(0.4) }

        await open(a)
        check(t.debugPinned && t.place() == nil, "a chat opens at its end, with no place kept")
        t.debugReadBack(t.debugScrollView.contentView.bounds.height * 6)
        await pause(0.4)
        let p = t.place()
        check(p != nil && !t.debugPinned, "read back six screens: a place, not pinned ")
        await open(b)
        check(t.debugPinned, "another chat opens at its end")
        await open(a)
        let p2 = t.place()
        // The y itself moves: where the user left, the text above was only estimated by TextKit; on return it is laid out.
        check(p2?.message == p?.message && p2?.offset == p?.offset, "back in the first chat: the same line at the top (\(String(describing: p?.offset)) / \(String(describing: p2?.offset)))")
        check(abs((p2?.fraction ?? -1) - (p?.fraction ?? 1)) < 0.05, "at the same point of that line (\(String(format: "%.3f / %.3f", p?.fraction ?? -1, p2?.fraction ?? -1)))")
        check(!t.debugPinned, "and not following the end")
        // The second chat was left at its end: it opens at its end.
        await open(b)
        check(t.debugPinned, "a chat left at its end opens at its end")
        // A third chat never opened: its end.
        await open(c)
        check(t.debugPinned, "a chat never opened opens at its end")
        SelfTest.log("night1213 place: \(pass)/\(pass + fail)")
    }
    private static func buttons(in v: NSView) -> [NSButton] {
        v.subviews.flatMap { ($0 as? NSButton).map { [$0] } ?? [] } + v.subviews.flatMap { buttons(in: $0) }
    }

    /// NIGHT1213=setup, with AMBO_SHOW=welcome AMBO_ACCOUNTS=claude:none,gemini:out and no folder chosen: the welcome
    /// sheet, its rows' buttons, Install's Terminal script, Continue; the folder a chat keeps.
    static func setup() async {
        await pause(2)
        guard let main = (NSApp.delegate as? AppDelegate)?.main, let w = main.window else { SelfTest.log("no window"); return }
        check(!WorkingFolder.chosen, "no folder chosen before the welcome (test defaults cleared)")
        guard let sheet = w.attachedSheet, let content = sheet.contentView else { check(false, "welcome sheet shown"); return }
        check(true, "welcome sheet shown")
        let titles = buttons(in: content).filter { !$0.isHidden }.map(\.title)
        check(titles.contains("Install…") && titles.contains("Sign In…") && titles.contains("Continue"),
              "rows: Install… (not installed), Sign In… (not signed in), Continue (\(titles))")
        buttons(in: content).first { $0.title == "Install…" }?.performClick(nil)
        await pause(0.5)
        check(Accounts.shared.pending[.claude] == Accounts.Words.installing, "Install: the row says it installs in Terminal")
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent(Bundle.main.bundleIdentifier ?? "")
        let script = (try? String(contentsOf: dir.appendingPathComponent("claude-setup.command"), encoding: .utf8)) ?? ""
        check(script.contains("brew' install --cask claude-code") || script.contains("brew install --cask claude-code"),
              "Install: the Terminal script runs Homebrew's cask (\(script.split(separator: "\n").dropFirst(2).first ?? ""))")
        let disabled = buttons(in: content).first { $0.title == "Install…" }.map { !$0.isEnabled } ?? false
        check(disabled, "Install: the button waits while the step runs")
        buttons(in: content).first { $0.title == "Continue" }?.performClick(nil)
        await pause(0.8)
        check(w.attachedSheet == nil, "Continue closes the welcome")
        check(WorkingFolder.chosen, "Continue keeps the folder shown (\(WorkingFolder.display(WorkingFolder.current)))")
        // The folder a chat runs in.
        var c = Chat(id: UUID(), title: "", provider: .claude, model: "opus", effort: "high", sessionId: nil, pinned: false,
                     created: Date(), updated: Date(), messages: [])
        check(c.runFolder == WorkingFolder.current, "a new chat runs in the working folder")
        c.sessionId = "old"
        check(c.runFolder == WorkingFolder.current, "a chat with a session but no folder kept runs in the working folder")
        c.folder = "/tmp"
        check(c.runFolder == "/tmp", "a chat with its folder runs there")
        check(Accounts.withSignInHint("Not logged in · Please run /login") == "Not logged in. Sign in from Settings > Accounts.", "a signed-out Claude's error says where to sign in, without the terminal's /login")
        check(Accounts.withSignInHint("Codex is not signed in (codex login): 401 Unauthorized") == "Codex is not signed in: 401 Unauthorized. Sign in from Settings > Accounts.", "so does Codex's")
        check(Accounts.withSignInHint("Not logged in. Sign in from Settings > Accounts.") == "Not logged in. Sign in from Settings > Accounts.", "the hint is added once")
        check(Accounts.withSignInHint("API Error: Connection error.") == "API Error: Connection error.", "other errors stay as the CLI said them")
        SelfTest.log("night1213 setup: \(pass)/\(pass + fail)")
    }
    /// NIGHT1213=timeline, AMBO_TIMELINE_CHAT=<id prefix>, AMBO_TIMELINE_SHOT=<png>: the newest time line of a chat in
    /// view, its text not in a copy of its message, and a shot.
    static func timeline() async {
        await pause(1.5)
        guard let main = (NSApp.delegate as? AppDelegate)?.main, let w = main.window,
              let prefix = ProcessInfo.processInfo.environment["AMBO_TIMELINE_CHAT"],
              let c = Store.shared.chats.values.first(where: { $0.id.uuidString.lowercased().hasPrefix(prefix.lowercased()) }) else { SelfTest.log("no chat"); return }
        main.show(c.id); main.sidebar.select(c.id); w.displayIfNeeded()
        await pause(1)
        let t = main.pane.transcript
        let tv = t.debugTextView
        let msgs = c.messages
        var expected: String?
        for i in msgs.indices.reversed() where msgs[i].role == .user {
            if let s = TimeLine.text(for: msgs[i].date, after: i > 0 ? msgs[i - 1].date : nil) { expected = s; break }
        }
        guard let expected else { check(false, "the chat has a pause of an hour before one of his messages"); return }
        let r = (tv.string as NSString).range(of: expected, options: .backwards)
        check(r.location != NSNotFound, "the time line «\(expected)» is in the transcript")
        if r.location != NSNotFound {
            tv.scrollRangeToVisible(r)
            let copy = t.plainText(in: [NSRange(location: r.location, length: min(r.length + 40, (tv.string as NSString).length - r.location))])
            check(!copy.contains(expected) && !copy.hasPrefix("\n"), "a copy across it leaves it out (\(copy.prefix(30)))")
        }
        await pause(1)
        if let path = ProcessInfo.processInfo.environment["AMBO_TIMELINE_SHOT"] { _ = TestShot.shot(to: path) }
        // On a test machine's real screen the script beside it shoots while this holds (`vm … shot`).
        else { SelfTest.log("STEP timeline"); await pause(10) }
        SelfTest.log("night1213 timeline: \(pass)/\(pass + fail)")
    }
    /// NIGHT1213=install, on a test machine with AMBO_SHOW=welcome AMBO_TERMINAL=1 and no Claude Code: Install… on the
    /// Claude Code row runs the vendor's installer in Terminal, and the row turns to Not signed in by itself.
    static func install() async {
        await pause(4)
        let env = ProcessInfo.processInfo.environment
        let p = env["AMBO_INSTALL_PROVIDER"].flatMap(Provider.init(rawValue:)) ?? .claude
        let name = ProviderSetup.of(p)?.name ?? ""
        guard let main = (NSApp.delegate as? AppDelegate)?.main, let w = main.window, let content = w.attachedSheet?.contentView else {
            check(false, "welcome sheet shown"); return
        }
        check(Accounts.shared.states[p]?.installed == false, "\(name) not installed at first")
        guard let b = buttons(in: content).first(where: { $0.accessibilityLabel() == name && $0.title == "Install…" }) else {
            check(false, "an Install… button on the \(name) row"); return
        }
        b.performClick(nil)
        SelfTest.log("STEP clicked")
        let until = Date().addingTimeInterval(240)
        while Date() < until, Accounts.shared.states[p]?.installed != true { await pause(2) }
        check(Accounts.shared.states[p]?.installed == true, "installed, seen by Ambo without a click")
        await pause(4)
        check(Accounts.shared.pending[p] == nil, "the row's step is over")
        if case .no? = Accounts.shared.states[p]?.signed { check(true, "the row now asks to sign in") } else {
            check(false, "the row now asks to sign in (\(String(describing: Accounts.shared.states[p])))")
        }
        SelfTest.log("STEP installed")
        // AMBO_SIGNIN=1: Sign In… too, which opens the CLI's own sign-in in Terminal (the browser part is the person's).
        if env["AMBO_SIGNIN"] == "1", let s = buttons(in: content).first(where: { $0.accessibilityLabel() == name && $0.title == "Sign In…" }) {
            s.performClick(nil)
            await pause(1)
            check(Accounts.shared.pending[p] == Accounts.Words.signingIn, "Sign In: the row says it signs in through Terminal")
            SelfTest.log("STEP signing-in")
            await pause(20)
        }
        await pause(10)
        SelfTest.log("night1213 install: \(pass)/\(pass + fail)")
    }
    /// NIGHT1213=stream (streaming stalls were the worst instability, 167 of them on 12-09…12-11, up to 6 s):
    /// in the largest chat, a long Markdown answer (headings, lists, code, a table) streamed in 24-character pieces every
    /// 16 ms while the composer is typed into every 80 ms; the main thread's longest pause must stay under 250 ms.
    static func stream() async {
        await pause(1.5)
        guard let main = (NSApp.delegate as? AppDelegate)?.main, let w = main.window,
              let c = Store.shared.chats.values.max(by: { $0.messages.count < $1.messages.count }) else { SelfTest.log("no chat"); return }
        main.show(c.id); main.sidebar.select(c.id); w.displayIfNeeded()
        await pause(1)
        let pane = main.pane
        pane.composer.textView.string = "Stream test"
        pane.composer.textView.didChangeText()
        pane.composer.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        while Chats.shared.isBusy(c.id) { await pause(0.2) }
        guard let engine = FakeEngine.all.last else { check(false, "an engine"); return }
        var block = "## Part {n}\n\nThe build reads every source, **checks** each file and writes `Ambo.app`; this paragraph is long enough to wrap twice in the column at its usual width, as answers are.\n\n- one point with `code`\n- another point, a little longer than the first\n  - and a nested one\n\n```swift\nlet value{n} = compute(input: {n})\nprint(value{n})\n```\n\n| Step | Time | Result |\n|---|---|---|\n| build | 12 s | ok |\n| test | 40 s | ok |\n\n"
        var answer = ""
        for n in 1...40 { answer += block.replacingOccurrences(of: "{n}", with: "\(n)") }
        block = ""
        var last = CACurrentMediaTime(), worst = 0.0, over = 0
        let beat = Timer(timeInterval: 0.005, repeats: true) { _ in
            MainActor.assumeIsolated {
                let now = CACurrentMediaTime()
                let gap = (now - last) * 1000
                if gap > worst { worst = gap }
                if gap > 250 { over += 1 }
                last = now
            }
        }
        RunLoop.main.add(beat, forMode: .common)
        engine.emit(.busy(true))
        var i = answer.startIndex, typed = 0, tick = 0
        let start = CACurrentMediaTime()
        while i < answer.endIndex {
            let j = answer.index(i, offsetBy: 24, limitedBy: answer.endIndex) ?? answer.endIndex
            engine.emit(.assistantText(String(answer[i..<j])))
            i = j
            tick += 1
            if tick % 5 == 0 { pane.composer.textView.insertText("x", replacementRange: pane.composer.textView.selectedRange()); typed += 1 }
            try? await Task.sleep(for: .milliseconds(16))
        }
        engine.emit(.busy(false))
        await pause(1)
        beat.invalidate()
        let secs = CACurrentMediaTime() - start
        SelfTest.log(String(format: "stream: %d characters in %.1f s into a chat of %d messages, %d keys typed; longest main-thread pause %.0f ms, %d over 250 ms",
                            answer.count, secs, c.messages.count, typed, worst, over))
        check(worst < 250, "no stall of 250 ms or more while a long answer streams and he types")
        SelfTest.log("night1213 stream: \(pass)/\(pass + fail)")
    }
}
#endif
