// AMBO_SELFTEST=dock1213: the Dock icon's menu (AppDelegate.applicationDockMenu; NewChatActions.swift;
// Terminal's Dock menu is the reference). With one provider in the picker: New Chat alone. With two (Antigravity
// first in the user's provider order, Settings ▸ Models): New Chat, New Antigravity Chat, New Claude Chat, made anew from the
// lineup each time the menu opens, and turned when the providers are; in one list (Group by: None) by the first model
// of each. Each item chosen as the Dock chooses it (the item's action through its menu) opens the window's empty chat:
// New Chat keeps it as File ▸ New Chat does, a provider's item puts it on that provider's first model; a second
// provider item switches the same empty chat rather than making another. With the window closed (⌘W), an item brings it back. Run on a
// scratch AMBO_DATA_DIR, offscreen.
import AppKit

@MainActor enum Dock1213 {
    private static var pass = 0, fail = 0
    private static func check(_ ok: Bool, _ what: String) {
        if ok { pass += 1 } else { fail += 1 }
        SelfTest.log((ok ? "ok   " : "FAIL ") + what)
    }
    private static func pause(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }

    static func run() async {
        await pause(1)
        guard let app = NSApp.delegate as? AppDelegate, let m = app.main, let w = m.window else { SelfTest.log("FAIL no window"); return }
        // The test copy's settings are shared by every later run (ios/test-real seeds its chats on the last used
        // model): the lineup and the last used model and effort go back as they were.
        let saved = Catalog.lineup, savedPrefs = Catalog.prefs, d = UserDefaults.standard
        let savedModel = d.string(forKey: "lastModel"), savedEffort = d.string(forKey: "lastEffort")
        defer {
            Catalog.lineup = saved
            Catalog.prefs = savedPrefs
            d.set(savedModel, forKey: "lastModel")
            d.set(savedEffort, forKey: "lastEffort")
        }
        guard let claude = Catalog.models(of: .claude).first, let gemini = Catalog.models(of: .gemini).first else {
            SelfTest.log("FAIL the catalog lacks a Claude or an Antigravity model: \(Catalog.models.map(\.id))"); return
        }
        func titles() -> [String] { app.applicationDockMenu(NSApp)?.items.map(\.title) ?? [] }
        func choose(_ title: String) async {
            guard let menu = app.applicationDockMenu(NSApp), let i = menu.items.firstIndex(where: { $0.title == title }) else {
                check(false, "no item \(title)"); return
            }
            menu.performActionForItem(at: i)
            await pause(0.5)
        }
        var open: Chat? { m.pane.chatID.flatMap { Store.shared.chat($0) } }

        // One provider shown: nothing but New Chat.
        Catalog.lineup = ModelLineup(order: [claude.id], shown: [claude.id])
        check(titles() == ["New Chat"], "one provider: \(titles())")

        // Two, Antigravity first in the user's provider order: its item first, whatever the models' own order.
        var prefs = PickerPrefs()
        prefs.providers = [.gemini, .claude]
        Catalog.prefs = prefs
        Catalog.lineup = ModelLineup(order: [claude.id, gemini.id], shown: [gemini.id, claude.id])
        check(titles() == ["New Chat", "New Antigravity Chat", "New Claude Chat"], "two providers in his provider order: \(titles())")
        let items = app.applicationDockMenu(NSApp)?.items ?? []
        check(items.map { $0.identifier?.rawValue ?? "" } == NewChatActions.items(Catalog.picker.map { ($0.id, $0.provider.rawValue) }).map(\.type),
              "identifiers are the Quick Actions' types")
        prefs.providers = [.claude, .gemini]
        Catalog.prefs = prefs
        check(titles() == ["New Chat", "New Claude Chat", "New Antigravity Chat"], "providers turned: \(titles())")
        // One list: the providers by their first model in the user's order.
        prefs.layout = .oneList
        Catalog.prefs = prefs
        Catalog.lineup = ModelLineup(order: [gemini.id, claude.id], shown: [gemini.id, claude.id])
        check(titles() == ["New Chat", "New Antigravity Chat", "New Claude Chat"], "one list, by first model: \(titles())")
        check(items.allSatisfy { $0.image == nil && $0.keyEquivalent.isEmpty }, "no icons, no keys (as Terminal's)")

        // New Chat, as File ▸ New Chat: the window's empty chat stays as it is (model and all), else a new one.
        let before = m.pane.chatID, beforeModel = open?.model
        await choose("New Chat")
        check(m.pane.chatID == before && open?.model == beforeModel && open?.messages.isEmpty == true,
              "New Chat: the window's empty chat kept, on \(beforeModel ?? "-"), got \(open?.model ?? "-")")
        let first = m.pane.chatID

        // A provider's item: the same empty chat, now on that provider's first model.
        await choose("New Antigravity Chat")
        check(m.pane.chatID == first, "New Antigravity Chat: the same empty chat, not another")
        check(open?.provider == .gemini && open?.model == gemini.id, "New Antigravity Chat: on \(gemini.id), got \(open?.model ?? "-")")
        await choose("New Claude Chat")
        check(open?.provider == .claude && open?.model == claude.id, "New Claude Chat: on \(claude.id), got \(open?.model ?? "-")")
        check(Array(Store.shared.chats.values).filter { $0.messages.isEmpty }.count <= 1, "no pile of empty chats")

        // The window closed: an item brings it back with the new chat. A chat with a message is in the list first: with
        // none, closing the window drops the empty New Chat from the list, whose onEmpty starts New Chat and shows the
        // window again (main's behaviour, measured here, not the Dock's).
        let kept = Store.shared.newDraft(model: claude, effort: Catalog.defaultEffort)
        Store.shared.update(kept.id) {
            $0.title = "Kept"
            $0.messages = [Message(id: UUID(), role: .user, text: "Hello", attachments: [], quote: nil, date: Date())]
        }
        await pause(0.3)
        w.close()
        await pause(0.5)
        check(!w.isVisible, "window closed")
        await choose("New Antigravity Chat")
        check(w.isVisible, "the Dock item shows the window again")
        check(open?.model == gemini.id, "and its chat is on \(gemini.id), got \(open?.model ?? "-")")

        // The lineup back to one provider: the menu follows without a relaunch.
        Catalog.lineup = ModelLineup(order: [gemini.id], shown: [gemini.id])
        check(titles() == ["New Chat"], "back to one provider: \(titles())")

        SelfTest.log("dock1213: \(pass) ok, \(fail) failed")
    }
}
