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
    }
}
