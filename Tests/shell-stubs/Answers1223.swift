// AMBO_SELFTEST=answers1223: the Mac is held awake while a chat works with Keep Mac awake off, and let go after; a chat
// stopped by its limit offers a new chat on Codex, which carries the whole conversation once and turns the old chat's own
// continue off; a chat's file whose automatic continue Ambo did not write itself does not hold (ChatSeal).
// Run offscreen on a scratch AMBO_DATA_DIR with AMBO_STUB_PROCESS=1 and AMBO_ACCOUNTS=claude:in,gemini:in,codex:in.
import AppKit

#if STUB_TRANSCRIPT
@MainActor enum Answers1223 { static func run() async { SelfTest.log("answers1223 needs the real transcript") } }
#else
@MainActor enum Answers1223 {
    private static func check(_ ok: Bool, _ what: String, _ got: @autoclosure () -> String = "") {
        SelfTest.log((ok ? "ok   " : "FAIL ") + what + (ok ? "" : "  got: " + got()))
    }
    private static func until(_ s: Double, _ cond: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(s)
        while Date() < end { if cond() { return true }; try? await Task.sleep(for: .milliseconds(50)) }
        return cond()
    }
    /// The system's own list says whether this process holds the Mac awake.
    private static func asserted() -> Bool {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        p.arguments = ["-g", "assertions"]
        p.standardOutput = out
        guard (try? p.run()) != nil else { return false }
        let s = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return s.split(separator: "\n").contains { $0.contains("pid \(getpid())(") && $0.contains("PreventUserIdleSystemSleep") }
    }

    static func run() async {
        Accounts.shared.refresh()
        // Codex is offered once its CLI has listed models; the test has no CLI.
        ModelList.shared.set(.codex, [ModelInfo(id: "sol", name: "Sol", provider: .codex, efforts: ["low", "medium", "high"])])
        guard let m = (NSApp.delegate as? AppDelegate)?.main, let claude = Catalog.models(of: .claude).first else {
            SelfTest.log("FAIL no window or models"); return
        }
        let mode = KeepAwakeMode.current
        KeepAwakeMode.current = .off
        defer { KeepAwakeMode.current = mode }

        // 1. Awake while it works.
        let c = Store.shared.newDraft(model: claude, effort: Catalog.effort("low", for: claude))
        m.show(c.id)
        let ctl = Chats.shared.controller(c.id)
        check(!asserted(), "at rest the Mac may sleep")
        ctl.send(text: "first question", attachments: [], quote: nil)
        _ = await until(5) { ctl.busy }
        check(asserted(), "a working chat holds the Mac awake")
        _ = await until(60) { !ctl.working }
        check(!asserted(), "and lets it go when done", "working \(ctl.working)")

        // 2. The limit, and Codex.
        FakeEngine.failText = "You've hit your weekly limit"
        ctl.send(text: "FAIL-TURN second question", attachments: [], quote: nil)
        _ = await until(20) { !ctl.busy && ctl.lastError != nil }
        FakeEngine.failText = nil
        let title = "Continue in a New Chat on Codex"
        check(!Catalog.models(of: .codex).isEmpty, "Codex has a model")
        check(ctl.statusActions.last?.title == title, "the limit's line offers it", "\(ctl.statusActions.map(\.title))")
        check(ctl.statusActions.last?.macOnly == true, "on the Mac only")
        Store.shared.update(c.id) { $0.autoResume = Date().addingTimeInterval(3600) }
        let before = Store.shared.chat(c.id)?.messages.count ?? 0
        if let i = ctl.statusActions.firstIndex(where: { $0.title == title }) { ctl.statusAction(i) }
        _ = await until(5) { m.pane.chatID != c.id }
        guard let n = m.pane.chatID, n != c.id, let new = Store.shared.chat(n) else { check(false, "a new chat opens"); return }
        check(new.provider == .codex && new.title == Store.shared.chat(c.id)?.title, "on Codex, under the same title", "\(new.provider) \(new.title)")
        check(new.messages.count > before, "the conversation is seen in it", "\(new.messages.count) of \(before)")
        check(Store.shared.chat(c.id)?.messages.count == before, "the old chat stays as it was")
        check(Store.shared.chat(c.id)?.autoResume == nil, "and does not go on by itself")
        _ = await until(20) { !Chats.shared.controller(n).busy }
        func got() -> [String] { FakeEngine.received.filter { $0.provider == .codex }.map(\.prompt) }
        check(got().count == 1 && got()[0].contains("first question") && got()[0].contains("second question")
              && got()[0].hasSuffix(AutoResumeText.message), "Codex has the whole conversation", "\(got())")
        check(Store.shared.chat(n)?.handover == nil, "handed over")
        Chats.shared.controller(n).send(text: "and now this", attachments: [], quote: nil)
        _ = await until(20) { !Chats.shared.controller(n).busy }
        check(got().last == "and now this", "once: the next message goes alone", got().last ?? "-")

        // 3. The seal.
        guard var s = Store.shared.chat(c.id) else { return }
        s.autoResume = Date().addingTimeInterval(3600.5)
        func reread(_ c: Chat, _ edit: (String) -> String = { $0 }) -> Chat? {
            let d = JSONDecoder()
            d.dateDecodingStrategy = .iso8601
            guard let w = try? Store.encode(c) else { return nil }
            return try? d.decode(Chat.self, from: Data(edit(String(decoding: w, as: UTF8.self)).utf8))
        }
        let written = ChatSeal.sealed(s)
        check(written.seal != nil && reread(written).map(ChatSeal.holds) == true, "Ambo's own file holds after a relaunch")
        check(reread(written) { $0.replacingOccurrences(of: "second question", with: "rm -rf") }.map(ChatSeal.holds) == false, "a changed one does not")
        check(reread(s).map(ChatSeal.holds) == false, "nor one without the mark")
        s.autoResume = nil
        check(ChatSeal.sealed(s).seal == nil, "a chat with nothing armed carries no mark")
    }
}
#endif
