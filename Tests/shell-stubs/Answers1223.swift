// AMBO_SELFTEST=answers1223: a chat's file whose automatic continue Ambo did not write itself does not hold (ChatSeal): anything
// that can write a file could otherwise make a chat run a command by itself.
import AppKit

@MainActor enum Answers1223 {
    private static func check(_ ok: Bool, _ what: String, _ got: @autoclosure () -> String = "") {
        SelfTest.log((ok ? "ok   " : "FAIL ") + what + (ok ? "" : "  got: " + got()))
    }
    static func run() async {
        guard let claude = Catalog.models(of: .claude).first else { SelfTest.log("FAIL no models"); return }
        let c = Store.shared.newDraft(model: claude, effort: Catalog.effort("low", for: claude))
        Store.shared.update(c.id) { $0.messages.append(Message(id: UUID(), role: .user, text: "second question", attachments: [], quote: nil, date: Date())) }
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

        // An automatic continue that meets no connection is tried again by itself, and Try Again beside it keeps that so.
        let on = AutoResume.on
        AutoResume.on = true
        let id = Store.shared.newDraft(model: claude, effort: Catalog.effort("low", for: claude)).id, ctl = Chats.shared.controller(id)
        func rest() async { for _ in 0..<100 { try? await Task.sleep(for: .milliseconds(100)); if !ctl.busy { return } } }
        func wait() -> Int? { Store.shared.chat(id)?.autoResume.map { Int(($0.timeIntervalSinceNow / 60).rounded()) } }
        func fire() async { Store.shared.update(id) { $0.autoResume = Date().addingTimeInterval(-1) }; AutoResume.shared.fireDue(); await rest() }
        ctl.send(text: "Hello", attachments: [], quote: nil)
        await rest()
        FakeEngine.failText = "API Error: Unable to connect"; FakeEngine.failAll = true
        await fire()
        check(wait() == 5, "no connection: again in 5 minutes", "\(String(describing: wait())) \(ctl.lastError ?? "")")
        await fire()
        check(wait() == 10, "then in 10", "\(String(describing: wait()))")
        check(ctl.statusActions.map(\.title).first == "Try Again" && ctl.statusActions.count == 2, "Try Again stands beside Turn Off", "\(ctl.statusActions.map(\.title))")
        ctl.statusAction(0)
        await rest()
        check(wait() == 5, "pressed and failed again, it waits anew", "\(String(describing: wait()))")
        FakeEngine.failAll = false; FakeEngine.failText = nil
        await fire()
        check(wait() == nil && ctl.lastError == nil, "the connection back, it goes on", "\(String(describing: wait())) \(ctl.lastError ?? "")")
        AutoResume.on = on

        // A dictation sent takes what stood in the field then; what is typed after stays, and a file gone since brings it all back.
        let files = ["one.txt", "two.txt"].map { Store.root.appendingPathComponent($0) }
        for u in files { try? Data("x".utf8).write(to: u) }
        let taken = ComposerDraft(text: "Field", attachments: [files[0].path])
        ctl.draftEdited(ComposerDraft(text: "Next", attachments: [files[1].path]), by: nil)
        ChatPane.dictated(in: id, "first words", sending: taken)
        let sent = Store.shared.chat(id)?.messages.last { $0.role == .user }
        check(sent?.text == "Field first words" && sent?.attachments == [files[0].path], "it goes with its own", "\(sent?.text ?? "") \(sent?.attachments ?? [])")
        check(ctl.draft.text == "Next" && ctl.draft.attachments == [files[1].path], "the next message stays", "\(ctl.draft)")
        check(Store.shared.chat(id)?.draft?.text == "Next", "also on the disk")
        await rest()
        let n = Store.shared.chat(id)?.messages.count
        try? FileManager.default.removeItem(at: files[0])
        ChatPane.dictated(in: id, "words", sending: taken)
        check(Store.shared.chat(id)?.messages.count == n && ctl.draft.text == "Field words\n\nNext" && ctl.draft.attachments == files.map(\.path), "a file gone: nothing is sent, nothing lost", "\(ctl.draft)")
    }
}
