// AMBO_SELFTEST=slash1213: the «/» menu (Slash.swift, SlashCatalog.swift,
// SlashMenu.swift). First the parsing of each maker's list in its own shape (Claude Code's
// initialize answer, init line, commands_changed and a local command's answer; ACP's available_commands_update), with an
// entry with no description and one with a very long one; then, on the stand-in engine fed those lists: the list opens on
// «/» at the start only (not mid-text, not in a path, not after a quote token), narrows as typed, ↑ ↓, Esc, Tab, Return
// and a click; «/compact⏎» typed at speed sends exactly that; the list per provider and per chat after a switch; a new
// chat with no process shows the kept list; nothing of Ambo's own in it (no phrases); a command's
// answer shown quietly. SLASH1213_SHOTS (a folder) takes the list unfiltered and filtered, light and dark. Run offscreen on a scratch
// AMBO_DATA_DIR.
import AppKit

#if STUB_TRANSCRIPT
@MainActor enum Slash1213 { static func run() async { SelfTest.log("slash1213 needs the real transcript") } }
#else
@MainActor enum Slash1213 {
    private static var pass = 0, fail = 0
    private static func check(_ ok: Bool, _ what: String, _ got: @autoclosure () -> String = "") {
        if ok { pass += 1 } else { fail += 1 }
        SelfTest.log((ok ? "ok   " : "FAIL ") + what + (ok ? "" : "  got: " + got()))
    }
    private static func pause(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
    private static let env = ProcessInfo.processInfo.environment

    private static func idle(_ ctl: ChatController) async {
        for _ in 0..<300 where ctl.busy { await pause(0.05) }
        await pause(0.2)
    }

    private static func shot(_ name: String) async {
        guard let dir = env["SLASH1213_SHOTS"] else { return }
        for dark in [false, true] {
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            await pause(0.8)
            if let e = TestShot.shot(to: dir + "/mac-" + name + (dark ? "-dark" : "-light") + ".png") { SelfTest.log("shot failed: " + e) }
        }
        NSApp.appearance = nil
    }

    /// A key as the keyboard sends it, through the window to the composer (interpretKeyEvents: insertText, doCommand).
    private static func key(_ w: NSWindow, _ chars: String, code: UInt16 = 0) {
        guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: w.windowNumber, context: nil, characters: chars,
                                       charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) else { return }
        w.sendEvent(e)
    }
    private static func type(_ w: NSWindow, _ s: String) { for c in s { key(w, String(c)) } }
    private static let ret = ("\r", UInt16(36)), tab = ("\t", UInt16(48)), esc = ("\u{1B}", UInt16(53))
    private static let down = (String(UnicodeScalar(NSDownArrowFunctionKey)!), UInt16(125))
    private static let up = (String(UnicodeScalar(NSUpArrowFunctionKey)!), UInt16(126))

    // MARK: the makers' shapes (trimmed from real lines)

    static let longDescription = String(repeating: "Builds long things, every one of them, with every detail spelled out. ", count: 12) + "(user)"
    static let claudeInitialize = """
    {"type":"control_response","response":{"subtype":"success","request_id":"ambo-initialize","response":{"commands":[\
    {"name":"echo-word","description":"Replies with the single word given as its argument, and nothing else. (project)","argumentHint":"<word>"},\
    {"name":"research","description":"\(longDescription)","argumentHint":""},\
    {"name":"bare","description":"","argumentHint":""},\
    {"name":"shout","description":"Says the given text back in capitals. (project)","argumentHint":"<text>"},\
    {"name":"code-review","description":"Review the current diff","argumentHint":"[low|medium|high]","builtin":true,"aliases":["review"]},\
    {"name":"clear","description":"Clear conversation history","argumentHint":"[name]","builtin":true,"aliases":["reset","new"]},\
    {"name":"compact","description":"Free up context by summarizing the conversation so far","argumentHint":"<optional custom summarization instructions>","builtin":true},\
    {"name":"context","description":"Show current context usage","argumentHint":"","builtin":true},\
    {"name":"model","description":"Set the AI model for Claude Code","argumentHint":"<model>","builtin":true},\
    {"name":"effort","description":"Set the model's effort level","argumentHint":"<low|medium|high>","builtin":true},\
    {"name":"doctor","description":"Diagnose and verify your Claude Code installation","argumentHint":"","builtin":true},\
    {"name":"__remote-workflow","description":"server-launched sessions only","argumentHint":"","builtin":true},\
    {"name":"usage","description":"Show session cost, plan usage","argumentHint":"","builtin":true,"aliases":["cost","stats"]},\
    {"name":"cinemac:weekend_picks (MCP)","description":"What to watch this weekend.","argumentHint":""}]}}}
    """
    static let claudeInit = """
    {"type":"system","subtype":"init","session_id":"s1","skills":["echo-word","research","bare","code-review"],\
    "slash_commands":["echo-word","research","bare","code-review","shout","clear","compact","context","model","effort","doctor","usage","mcp__cinemac__weekend_picks"],\
    "terminal_slash_commands":["doctor","color","focus","reload-plugins"]}
    """
    static let claudeChanged = """
    {"type":"system","subtype":"commands_changed","session_id":"s1","commands":[{"name":"echo-word","description":"Echo.","argumentHint":"<word>"}]}
    """
    static let claudeUsage = """
    {"type":"assistant","session_id":"s1","parent_tool_use_id":null,"local_command_source":"<local-command-stdout>x</local-command-stdout>",\
    "local_command_run":{"command":"usage","args":""},"message":{"model":"<synthetic>","role":"assistant","content":[{"type":"text",\
    "text":"You are currently using your subscription\\n\\nCurrent week (all models): 89% used"}],"usage":{"input_tokens":0,"output_tokens":0}}}
    """
    static let acpUpdate = """
    {"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"g1","update":{"sessionUpdate":"available_commands_update",\
    "availableCommands":[{"name":"goal","description":"Run until the specified goal is completely finished."},\
    {"name":"compact","description":"Compact the conversation now (summarize history to free up the context window)."},\
    {"name":"plan","description":"Plan carefully before executing a task.","input":{"hint":"<task>"}},\
    {"name":"accounts","description":""}]}}}
    """

    private static func object(_ s: String) -> [String: Any] { (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any] ?? [:] }

    /// The engines' own reading of these lines (ClaudeWire, GeminiWire) is checked by the engine harness's «slash» suite;
    /// here the same shapes go through SlashParse as the engines hand them over.
    static func claudeEntries() -> [SlashEntry] {
        let answer = ((object(claudeInitialize)["response"] as? [String: Any])?["response"] as? [String: Any])?["commands"]
        let initLine = object(claudeInit)
        guard let raw = SlashParse.claudeRaw(answer) else { return [] }
        return SlashParse.claude(raw, skills: Set(initLine["skills"] as? [String] ?? []),
                                 terminal: Set(initLine["terminal_slash_commands"] as? [String] ?? []))
    }

    static func geminiEntries() -> [SlashEntry] {
        let update = (object(acpUpdate)["params"] as? [String: Any])?["update"] as? [String: Any]
        return SlashParse.acp(update?["availableCommands"]) ?? []
    }

    static func parse() {
        let c = claudeEntries()
        check(c.map(\.name) == ["echo-word", "research", "bare", "shout", "code-review", "compact", "context", "usage", "mcp__cinemac__weekend_picks"],
              "Claude: the initialize answer's list, without model, effort, clear, the terminal-only and «__» ones; MCP as typed",
              c.map(\.name).joined(separator: " "))
        check(c.filter { $0.kind == .skill }.map(\.name) == ["echo-word", "research", "bare", "code-review"], "Claude: skills by the init line",
              c.filter { $0.kind == .skill }.map(\.name).joined(separator: " "))
        let echo = c.first { $0.name == "echo-word" }
        check(echo?.hint == "<word>" && echo?.detail.hasPrefix("Replies with") == true, "Claude: description and argument hint", "\(String(describing: echo))")
        check(c.first { $0.name == "bare" }.map { $0.detail.isEmpty && $0.hint == nil } == true, "Claude: an entry with no description, no hint")
        check(c.first { $0.name == "research" }?.detail.count == SlashParse.oneLine(longDescription).count, "Claude: a very long description kept whole (the row cuts it)")
        check(c.first { $0.name == "usage" }?.aliases == ["cost", "stats"], "Claude: aliases kept")
        let changed = SlashParse.claudeRaw(object(claudeChanged)["commands"])
        check(changed?.count == 1 && changed?.first?.name == "echo-word", "Claude: commands_changed's list parsed")
        check(Compaction.isCommand("/compact") && Compaction.isCommand("/compact keep the plan") && !Compaction.isCommand("/compacted")
              && !Compaction.isCommand("please /compact"), "«/compact» typed takes Compact's road; «/compacted» does not")
        let g = geminiEntries()
        check(g.map(\.name) == ["goal", "compact", "plan", "accounts"] && g.allSatisfy { $0.kind == .command }, "ACP: the update's list, one Commands section",
              g.map(\.name).joined(separator: " "))
        check(g.first { $0.name == "plan" }?.hint == "<task>" && g.first { $0.name == "accounts" }?.detail == "", "ACP: input hint when sent, empty description kept empty")

        // When the list applies.
        let q = SlashMenuLogic.query
        check(q("/", 1) == "" && q("/co", 3) == "co" && q("  /co", 5) == "co" && q("\n/co", 4) == "co", "opens on «/» at the start, after only whitespace")
        check(q("a/b", 3) == nil && q("see /co", 7) == nil, "not mid-text")
        check(q("/Users/x", 8) == nil, "not in a path")
        check(q("\u{FFFC} /co", 5) == nil, "not after a quote token")
        check(q("/compact ", 9) == nil && q("/compact go", 11) == nil, "closed once a space follows the name")
        check(q("/compact", 3) == "co", "the query is what stands before the caret")
        let f = SlashMenuLogic.filter(c, "co")
        check(f.map(\.name) == ["code-review", "compact", "context", "usage"], "narrows: names that begin with it, then descriptions («cost»), by section",
              f.map(\.name).joined(separator: " "))
        let byWord = SlashMenuLogic.filter(c, "capitals")
        check(byWord.map(\.name) == ["shout"], "a description finds it", byWord.map(\.name).joined(separator: " "))
        check(SlashMenuLogic.filter(c, "cost").map(\.name) == ["usage"], "an alias finds it")
        let mid = SlashMenuLogic.filter(c, "view")
        check(mid.first?.name == "code-review", "names that contain it come after those that begin with it")
    }

    // MARK: the menu

    static func run() async {
        await pause(1)
        parse()
        guard let m = (NSApp.delegate as? AppDelegate)?.main, let w = m.window else { SelfTest.log("FAIL no window"); return finish() }
        guard let claude = Catalog.models(of: .claude).first, let gemini = Catalog.models(of: .gemini).first else {
            SelfTest.log("FAIL no Claude or Gemini model in the catalog"); return finish()
        }
        let composer = m.pane.composer
        let tv = composer.textView
        let c = Store.shared.newDraft(model: claude, effort: Catalog.effort("low", for: claude))
        m.show(c.id); m.sidebar.select(c.id)
        w.displayIfNeeded()
        await pause(0.4)
        let ctl = Chats.shared.controller(c.id)
        w.makeFirstResponder(tv)
        type(w, "/")
        check(!composer.slash.isShown, "no list before any session reported one (and no stand-in for the one-shot)")
        tv.string = ""; tv.didChangeText()
        ctl.send(text: "Hello", attachments: [], quote: nil)
        await idle(ctl)
        guard let engine = FakeEngine.all.last(where: { $0.provider == .claude }) else { SelfTest.log("FAIL no engine"); return finish() }
        engine.emit(.commands(claudeEntries(), terminal: ["doctor", "color", "focus", "reload-plugins"]))
        await pause(0.1)
        check(SlashCatalog.shared.entries(.claude, folder: Store.shared.chat(c.id)?.runFolder ?? "").count == 9, "the session's list is kept for its folder")
        let file = (try? String(contentsOf: Store.root.appendingPathComponent("commands.json"), encoding: .utf8)) ?? ""
        check(file.contains("echo-word"), "and on disk (commands.json)")

        w.makeFirstResponder(tv)
        type(w, "/")
        check(composer.slash.isShown && composer.slash.shownTitles.first == "[Skills]" && !composer.slash.shownTitles.contains("[Phrases]"),
              "«/» opens the list: Skills then Commands, no Phrases section while there are none", composer.slash.shownTitles.prefix(3).joined(separator: " "))
        check(composer.slash.shownTitles.contains("[Commands]") && composer.slash.shownTitles.contains("/compact"), "Commands listed")
        check(w.firstResponder === tv, "the composer keeps the keyboard")
        await shot("list")
        type(w, "co")
        check(composer.slash.shownTitles == ["[Skills]", "/code-review", "[Commands]", "/compact", "/context", "/usage"], "typing narrows it",
              composer.slash.shownTitles.joined(separator: " "))
        await shot("filtered")
        check(composer.slash.selectedEntry?.name == "code-review", "the first row is selected")
        key(w, down.0, code: down.1)
        check(composer.slash.selectedEntry?.name == "compact", "↓ moves to the next row, over the heading")
        key(w, up.0, code: up.1)
        key(w, up.0, code: up.1)
        check(composer.slash.selectedEntry?.name == "code-review", "↑ stops at the first row")
        key(w, esc.0, code: esc.1)
        check(!composer.slash.isShown && tv.string == "/co" && !ctl.busy, "Esc closes it, the text stays, nothing stops", tv.string)
        tv.setSelectedRange(NSRange(location: 2, length: 0))
        check(!composer.slash.isShown, "a caret move does not bring it back after Esc")
        tv.setSelectedRange(NSRange(location: 3, length: 0))
        type(w, "m")
        check(composer.slash.isShown && composer.slash.shownTitles == ["[Commands]", "/compact"], "typing again reopens it", composer.slash.shownTitles.joined(separator: " "))
        key(w, tab.0, code: tab.1)
        check(tv.string == "/compact " && !composer.slash.isShown && FakeEngine.received.last?.prompt == "Hello", "Tab takes the row: «/compact », nothing sent", tv.string)
        check(tv.argHint?.hint == "<optional custom summarization instructions>", "the argument hint stands after it")
        await shot("hint")
        tv.string = ""; tv.didChangeText()

        // A click, and Return on a partial name: taken, not sent.
        type(w, "/ec")
        composer.slash.click("/echo-word")
        check(tv.string == "/echo-word " && !composer.slash.isShown, "a click takes the row", tv.string)
        tv.string = ""; tv.didChangeText()
        type(w, "/sho")
        key(w, ret.0, code: ret.1)
        check(tv.string == "/shout " && FakeEngine.received.last?.prompt == "Hello", "Return on a partial name takes the row, sends nothing", tv.string)
        type(w, "hi")
        key(w, ret.0, code: ret.1)
        await idle(ctl)
        check(FakeEngine.received.last?.prompt == "/shout hi", "then Return sends «/shout hi» as typed", FakeEngine.received.last?.prompt ?? "nil")

        // At speed: «/compact⏎» sends exactly that, whatever the list shows.
        type(w, "/compact")
        key(w, ret.0, code: ret.1)
        check(FakeEngine.received.last?.prompt == "/compact" && tv.string.isEmpty && !composer.slash.isShown, "«/compact⏎» typed at speed sends «/compact»",
              FakeEngine.received.last?.prompt ?? "nil")
        await idle(ctl)
        type(w, "/cost")
        key(w, ret.0, code: ret.1)
        check(FakeEngine.received.last?.prompt == "/cost", "an alias typed whole sends as typed", FakeEngine.received.last?.prompt ?? "nil")
        await idle(ctl)

        // Not mid-text, not after a quote.
        type(w, "see /co")
        check(!composer.slash.isShown, "no list for a slash mid-text")
        tv.string = ""; tv.didChangeText()
        composer.insertQuote("Some quoted line")
        type(w, "/co")
        check(!composer.slash.isShown, "no list after a quote token")
        tv.string = ""; tv.didChangeText()

        // A command's own answer, quietly.
        engine.emit(.busy(true))
        engine.emit(.commandOutput("Current week (all models): 89% used"))
        engine.emit(.busy(false))
        await idle(ctl)
        let out = ctl.chat?.messages.last
        check(out?.role == .assistant && out?.auto == true && out?.text == "Current week (all models): 89% used", "a command's answer is kept as the CLI's, quiet")
        check(m.pane.transcript.debugTextView.string.contains("Current week (all models): 89% used"), "and shown in the transcript")

        if case .ok(let d) = Commands.slash(.claude, folder: Store.shared.chat(c.id)?.runFolder ?? "", json: false) {
            let s = String(decoding: d, as: UTF8.self)
            check(s.hasPrefix("Skills\n/echo-word <word>\tReplies with") && s.contains("\nCommands\n/shout <text>"),
                  "ambo-cli commands prints what the list offers", String(s.prefix(200)))
        }

        // A new chat with no process: the kept list. Another provider: its own list.
        let c2 = Store.shared.newDraft(model: claude, effort: Catalog.effort("low", for: claude))
        m.show(c2.id); m.sidebar.select(c2.id)
        await pause(0.3)
        w.makeFirstResponder(tv)
        type(w, "/ec")
        check(composer.slash.shownTitles.contains("/echo-word"), "a new chat with no process shows the kept list")
        tv.string = ""; tv.didChangeText()
        let g = Store.shared.newDraft(model: gemini, effort: Catalog.effort("low", for: gemini))
        m.show(g.id); m.sidebar.select(g.id)
        await pause(0.3)
        let gctl = Chats.shared.controller(g.id)
        gctl.send(text: "hello", attachments: [], quote: nil)
        await idle(gctl)
        FakeEngine.all.last(where: { $0.provider == .gemini })?.emit(.commands(geminiEntries(), terminal: nil))
        w.makeFirstResponder(tv)
        type(w, "/")
        let gt = composer.slash.shownTitles
        check(gt.contains("/goal") && gt.contains("/plan") && !gt.contains("/echo-word") && gt.contains("[Commands]") && !gt.contains("[Skills]"),
              "a Gemini chat shows Antigravity's list", gt.joined(separator: " "))
        tv.string = ""; tv.didChangeText()
        // A begun chat stays with its provider (his word 2026-12-19), and so does its list.
        check(!gctl.setModel(claude.id) && Store.shared.chat(g.id)?.provider == .gemini, "a begun chat does not change provider")
        check(CLICall.parse(["phrases"]) == nil, "no ambo-cli phrases: nothing of Ambo's own in the list")
        finish()
    }

    private static func finish() {
        SelfTest.log("slash1213: \(pass) ok, \(fail) failed")
        SelfTest.log(fail == 0 ? "ALL OK" : "\(fail) FAILED")
    }
}
#endif
