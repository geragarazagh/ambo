// AMBO_SELFTEST=compact1213: the «compact» offer near a full context and the soft notice after the cache's life
// (Compaction.swift, ChatController.compact / cameBack). On the
// stand-in engine, whose turns report the context figures a test chooses: the offer at and above its bound and not
// below; Compact sends the provider's request as the app's own message; «Compacting conversation» while it runs, the
// quiet mark after, the readout waiting for the next figures; writing on is never blocked; no offer for a provider with
// no documented compaction; the notice only past the cache's life (the clock moved through ChatController.now, no
// waiting), only over the size bound, gone with the next message; neither line in the chat file or a copy. COMPACT1213_SHOTS
// (a folder) takes the offer and the notice, light and dark. Run offscreen on a scratch AMBO_DATA_DIR.
import AppKit

#if STUB_TRANSCRIPT
@MainActor enum Compact1213 { static func run() async { SelfTest.log("compact1213 needs the real transcript") } }
#else
@MainActor enum Compact1213 {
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
        guard let dir = env["COMPACT1213_SHOTS"] else { return }
        for dark in [false, true] {
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            await pause(0.8)
            if let e = TestShot.shot(to: dir + "/mac-" + name + (dark ? "-dark" : "-light") + ".png") { SelfTest.log("shot failed: " + e) }
        }
        NSApp.appearance = nil
    }

    static func run() async {
        await pause(1)
        let lineup = Catalog.lineup
        defer { Catalog.lineup = lineup; ChatController.now = { Date() } }
        Catalog.lineup = ModelLineup(order: Catalog.arranged.map(\.id), shown: Set(Catalog.models.map(\.id)))
        guard let m = (NSApp.delegate as? AppDelegate)?.main, let w = m.window else { SelfTest.log("FAIL no window"); return }
        guard let claude = Catalog.models(of: .claude).first, let gemini = Catalog.models(of: .gemini).first else {
            SelfTest.log("FAIL no Claude or Gemini model in the catalog"); return
        }
        let c = Store.shared.newDraft(model: claude, effort: Catalog.effort("low", for: claude))
        m.show(c.id); m.sidebar.select(c.id)
        w.displayIfNeeded()
        await pause(0.5)
        let ctl = Chats.shared.controller(c.id)
        let tv = m.pane.transcript.debugTextView
        ctl.send(text: "How do I read the router's log?", attachments: [], quote: nil)
        await idle(ctl)
        guard let engine = FakeEngine.all.last(where: { $0.provider == .claude }) else { SelfTest.log("FAIL no engine"); return finish() }
        let window = 200_000
        // The stand-in reports a 200K window: Claude compacts by itself at about 367/400 of it, and the offer comes at
        // 80 % of that point.
        let point = ctl.chat?.compactPoint ?? 0
        let bound = Int((Double(point) * Compaction.offerShare).rounded(.up))
        check(point == 183_500 && bound == 146_800, "Claude's automatic point and the offer's bound on a 200K window", "\(point) \(bound)")
        check(Compaction.percentFull(.claude, used: 500_000, window: 1_000_000, reported: 967_000) == nil
              && Compaction.percentFull(.claude, used: 900_000, window: 1_000_000, reported: 967_000) == 93
              && Compaction.percentFull(.claude, used: 900_000, window: 1_000_000) == nil
              && Compaction.percentFull(.claude, used: 900_000, window: 1_000_000, reported: 0) == nil,
              "the point Claude Code names wins: 500K of 967K no offer, 900K is 93 %; none named, or never: no offer")
        engine.emit(.context(used: 30_000, window: window))
        check(ctl.statusActions.isEmpty && ctl.statusLine == nil, "a small context: no offer", "\(ctl.statusActions) \(ctl.statusLine ?? "nil")")
        engine.emit(.context(used: bound - 1, window: window))
        check(ctl.statusActions.isEmpty && ctl.statusLine == nil, "one token under the bound: no offer", "\(ctl.statusLine ?? "nil")")
        engine.emit(.context(used: bound, window: window))
        await pause(0.2)
        check(ctl.statusActions == [.compact], "at the bound: Compact is the line's action", "\(ctl.statusActions)")
        check(ctl.statusLine == TranscriptView.status("Context 80% full", actions: ["Compact"]),
              "at the bound: «Context 80% full» · Compact", ctl.statusLine ?? "nil")
        engine.emit(.context(used: 175_000, window: window))
        await pause(0.2)
        check(tv.string.contains("Context 95% full · Compact"), "the transcript's foot shows the offer and its action",
              String(tv.string.suffix(120)))
        await shot("offer")

        // The user keeps writing: nothing blocks it, the turn runs, the offer is back after it while the figure stands.
        ctl.send(text: "And the second log?", attachments: [], quote: nil)
        check(ctl.busy && ctl.statusActions.isEmpty, "writing on is not blocked; no offer while the turn runs", "\(ctl.busy) \(ctl.statusActions)")
        engine.setUsed(176_000)
        await idle(ctl)
        check(ctl.statusActions == [.compact], "after his turn, still over the bound: the offer is back", "\(ctl.statusActions) \(ctl.contextTokens ?? -1)")
        let fileBefore = (try? String(contentsOfFile: Store.shared.dir.appendingPathComponent(c.id.uuidString + ".json").path, encoding: .utf8)) ?? ""
        check(!fileBefore.contains("% full"), "the offer is not in the chat's file")
        let copied = ChatMarkdown.markdown(ctl.chat!, work: true)
        check(!copied.contains("% full"), "the offer is not in Copy Chat with Steps")

        // Compact chooses compaction for the next message: nothing is sent yet, Cancel takes it back.
        let count = ctl.chat?.messages.count ?? 0
        let sent = FakeEngine.received.count
        let shownBefore = ctl.contextTokens
        ctl.statusAction(0)
        check(FakeEngine.received.count == sent && ctl.compactNext, "Compact sends nothing at once; it is chosen for the next message")
        let fullNow = Compaction.percentFull(.claude, used: ctl.contextTokens, window: window, reported: ctl.chat?.compactPoint) ?? -1
        check(ctl.statusLine == TranscriptView.status("Context \(fullNow)% full · Compacts before your next message", actions: ["Cancel"]),
              "chosen: «… · Compacts before your next message» · Cancel", ctl.statusLine ?? "nil")
        await pause(0.2)
        await shot("armed")
        ctl.statusAction(0)
        check(!ctl.compactNext && ctl.statusActions == [.compact], "Cancel takes it back", "\(ctl.statusActions)")
        ctl.statusAction(0)
        check(ctl.compactNext, "chosen again")

        // The user's next message: «/compact» goes first as the app's own, the message waits in the queue and goes after it.
        ctl.send(text: "Next question", attachments: [], quote: nil)
        check(FakeEngine.received.count == sent + 1 && FakeEngine.received.last?.prompt == "/compact",
              "his send sends «/compact» to the engine first", FakeEngine.received.last?.prompt ?? "nil")
        let asked = ctl.chat?.messages.last
        check(asked?.role == .user && asked?.auto == true && asked?.text == "/compact" && (ctl.chat?.messages.count ?? 0) == count + 1,
              "the request stands as the app's own message", "\(asked?.role.rawValue ?? "") \(asked?.auto ?? false) \(asked?.text ?? "")")
        check(ctl.queued.map(\.text) == ["Next question"] && !ctl.compactNext, "his message waits in the queue; the choice is spent",
              "\(ctl.queued.map(\.text))")
        await pause(0.1)
        check(ctl.statusLine?.hasPrefix("Compacting conversation ") == true, "while it runs: «Compacting conversation 0:00»", ctl.statusLine ?? "nil")
        check(!ctl.compact(), "a second compaction while it runs is refused")
        for _ in 0..<100 where FakeEngine.received.last?.prompt != "Next question" { await pause(0.05) }
        await idle(ctl)
        let msgs = ctl.chat?.messages ?? []
        let ci = msgs.lastIndex { $0.text == "/compact" && $0.auto == true }
        let mi = msgs.lastIndex { $0.compacted != nil }
        let hi = msgs.lastIndex { $0.role == .user && $0.text == "Next question" }
        check(ci != nil && mi != nil && hi != nil && ci! < mi! && mi! < hi!, "order: «/compact», the mark, his message",
              "\(String(describing: ci)) \(String(describing: mi)) \(String(describing: hi))")
        check(FakeEngine.received.last?.prompt == "Next question" && ctl.queued.isEmpty, "his message went after the compaction")
        check(mi.map { msgs[$0].compacted } == shownBefore, "the mark with the tokens before", "\(mi.map { msgs[$0].compacted ?? -1 } ?? -1)")
        check((ctl.contextTokens ?? 0) >= 21_000 && (ctl.contextTokens ?? 0) < 30_000, "the next turn's figures show", "\(ctl.contextTokens ?? -1)")
        check(ctl.statusLine == nil && ctl.statusActions.isEmpty, "no offer after it", ctl.statusLine ?? "nil")
        check(tv.string.contains("Conversation compacted"), "the transcript shows «Conversation compacted»", String(tv.string.suffix(160)))
        let after = ChatMarkdown.markdown(ctl.chat!, work: true)
        check(!after.contains("Conversation compacted") && after.contains("## User (sent by the app)\n\n/compact"),
              "Copy Chat with Steps: the request as the app's, no mark", String(after.suffix(200)))

        // A Stop during the compaction: the message stays in the queue, as any queued message after a Stop.
        engine.emit(.context(used: 175_000, window: window))
        ctl.statusAction(0)
        ctl.send(text: "Kept back", attachments: [], quote: nil)
        ctl.stop()
        await idle(ctl)
        check(ctl.queued.map(\.text) == ["Kept back"] && FakeEngine.received.last?.prompt == "/compact",
              "after a Stop of the compaction his message waits in the queue", "\(ctl.queued.map(\.text)) \(FakeEngine.received.last?.prompt ?? "")")
        ctl.clearQueue()

        // The notice: past the cache's life, over the size bound, once, gone with the next message.
        engine.emit(.context(used: 120_000, window: window))
        let ended = ctl.chat?.updated ?? Date()
        ChatController.now = { ended.addingTimeInterval(1800) }
        ctl.cameBack()
        check(ctl.idleNotice == nil && ctl.statusLine == nil, "half an hour away: no notice", ctl.statusLine ?? "nil")
        ChatController.now = { ended.addingTimeInterval(3600 + 12 * 60) }
        ctl.cameBack()
        check(ctl.statusLine == TranscriptView.status("Idle 1h 12m · the next message re-reads 120,000 tokens", actions: ["Compact"]),
              "1h 12m away: the notice with the size and Compact", ctl.statusLine ?? "nil")
        await pause(0.2)
        check(tv.string.hasSuffix("Idle 1h 12m · the next message re-reads 120,000 tokens · Compact"), "the transcript's foot shows the notice",
              String(tv.string.suffix(80)))
        await shot("notice")
        let file = (try? String(contentsOfFile: Store.shared.dir.appendingPathComponent(c.id.uuidString + ".json").path, encoding: .utf8)) ?? ""
        check(!file.contains("Idle ") && !ChatMarkdown.markdown(ctl.chat!, work: true).contains("Idle "), "the notice is not stored or copied")
        ctl.send(text: "Back again", attachments: [], quote: nil)
        check(ctl.idleNotice == nil, "his message takes the notice away")
        await idle(ctl)
        check(ctl.statusLine == nil, "after the turn: no notice", ctl.statusLine ?? "nil")
        engine.emit(.context(used: 40_000, window: window))
        ChatController.now = { (ctl.chat?.updated ?? Date()).addingTimeInterval(7200) }
        ctl.cameBack()
        check(ctl.idleNotice == nil, "under 50,000 tokens: no notice however long away")
        engine.emit(.context(used: 170_000, window: window))
        ctl.cameBack()
        check(ctl.statusActions == [.compact] && ctl.statusLine?.hasPrefix("Idle 2h · the next message re-reads 170,000 tokens") == true,
              "over the offer's bound too: the notice carries Compact", ctl.statusLine ?? "nil")
        await shot("notice-compact")
        ChatController.now = { Date() }

        // Idle compaction (Compaction.IdleMode; the copy runs with AMBO_IDLE_COMPACT_AFTER=2): «expire» sends «/compact»
        // by itself once the chat is idle over Claude Code's 200K bound; «never» does not; «come-back» chooses Compact
        // for the next message when the user comes back.
        Compaction.IdleMode.current = .expire
        engine.setUsed(210_000)
        ctl.send(text: "Big context", attachments: [], quote: nil)
        await idle(ctl)
        let before = FakeEngine.received.count
        for _ in 0..<80 where FakeEngine.received.count == before { await pause(0.05) }
        check(FakeEngine.received.last?.prompt == "/compact", "expire: idle over 200K, «/compact» goes by itself",
              FakeEngine.received.last?.prompt ?? "nil")
        await idle(ctl)
        // One that fails is not tried again until the next real turn: it left `updated` as it was, and was due again at
        // once, a request each round until the cache hour was over.
        FakeEngine.compactFails = true
        engine.setUsed(210_000)
        ctl.send(text: "Big context again", attachments: [], quote: nil)
        await idle(ctl)
        let n1 = FakeEngine.received.count
        for _ in 0..<80 where FakeEngine.received.count == n1 { await pause(0.05) }
        await idle(ctl)
        await pause(3)
        let tries = FakeEngine.received.dropFirst(n1).filter { $0.prompt == "/compact" }.count
        check(tries == 1, "expire: a compaction that failed is not tried again by itself", "\(tries) tries")
        check(ctl.chat?.undelivered == nil, "and leaves his answered message as delivered", "\(ctl.chat?.undelivered as Any)")
        FakeEngine.compactFails = false
        Compaction.IdleMode.current = .never
        engine.setUsed(210_000)
        ctl.send(text: "Big again", attachments: [], quote: nil)
        await idle(ctl)
        let n2 = FakeEngine.received.count
        await pause(3)
        check(FakeEngine.received.count == n2, "never: nothing goes by itself")
        Compaction.IdleMode.current = .comeBack
        let ended2 = ctl.chat?.updated ?? Date()
        ChatController.now = { ended2.addingTimeInterval(3700) }
        ctl.cameBack()
        ChatController.now = { Date() }
        check(ctl.compactNext && ctl.statusActions == [.cancelCompact], "come-back: Compact chosen when he is back", "\(ctl.statusActions)")
        ctl.statusAction(0)
        UserDefaults.standard.removeObject(forKey: Compaction.IdleMode.key)

        // Gemini: agy's `/compact` over ACP and its point at the model's window (Compaction.swift); no cache lifetime,
        // so no idle notice.
        let g = Store.shared.newDraft(model: gemini, effort: Catalog.effort("low", for: gemini))
        m.show(g.id); m.sidebar.select(g.id)
        await pause(0.3)
        let gctl = Chats.shared.controller(g.id)
        gctl.send(text: "hello", attachments: [], quote: nil)
        await idle(gctl)
        let ge = FakeEngine.all.last(where: { $0.provider == .gemini })
        ge?.emit(.context(used: 150_000, window: window))
        check(gctl.statusActions.isEmpty, "Gemini under 80 % of its window: no offer", "\(gctl.statusActions)")
        ge?.emit(.context(used: 190_000, window: window))
        check(gctl.statusLine == TranscriptView.status("Context 95% full", actions: ["Compact"]), "Gemini at 95 % of its window: the offer",
              gctl.statusLine ?? "nil")
        ChatController.now = { Date().addingTimeInterval(86_400) }
        gctl.cameBack()
        ChatController.now = { Date() }
        check(gctl.idleNotice == nil, "Gemini: no idle notice (no documented cache)")
        gctl.statusAction(0)
        gctl.send(text: "go on", attachments: [], quote: nil)
        check(FakeEngine.received.last(where: { $0.provider == .gemini })?.prompt == "/compact", "Gemini: «/compact» first")
        await pause(1.0)
        await idle(gctl)
        check(FakeEngine.received.last(where: { $0.provider == .gemini })?.prompt == "go on", "then his message")
        finish()
    }

    private static func finish() {
        SelfTest.log("compact1213: \(pass) ok, \(fail) failed")
        SelfTest.log(fail == 0 ? "ALL OK" : "\(fail) FAILED")
    }
}
#endif
