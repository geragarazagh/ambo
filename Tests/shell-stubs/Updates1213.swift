// AMBO_SELFTEST=updates1213: an update never cuts a working chat (InstallGate, Updates.swift), with a stand-in for Sparkle's block that
// sends the installer's quit again: the quit is held without a question while chats work and goes when the last one ends;
// Install Now goes to the quit question; the user's own quit is not held; the app's own applicationShouldTerminate holds
// the installer's quit while a real stand-in turn runs.
import AppKit

@MainActor enum Updates1213 {
    private static var pass = 0, fail = 0
    private static func check(_ ok: Bool, _ what: String) {
        if ok { pass += 1 } else { fail += 1 }
        SelfTest.log((ok ? "ok   " : "FAIL ") + what)
    }

    static func run() async {
        try? await Task.sleep(for: .seconds(1))

        await installGate()

        SelfTest.log("updates1213: \(pass)/\(pass + fail)")
    }

    private static func installGate() async {
        let gate = InstallGate.shared
        let working0 = gate.working, say0 = gate.say
        defer { gate.working = working0; gate.say = say0; gate.reset() }
        var chats = 2
        var said: [Int] = []
        var retries = 0
        gate.working = { chats }
        gate.say = { said.append($0) }
        func settle() async { try? await Task.sleep(for: .seconds(0.2)) }

        check(!gate.holdsQuit(), "a quit nobody expected from the installer is not held (his own ⌘Q asks as always)")
        gate.expectQuit(byPerson: true)
        check(gate.holdsQuit() && gate.waiting, "Install and Relaunch with 2 chats working: the installer's quit is held, no question")
        await settle()
        check(said == [2], "the sentence is said once: \(InstallGate.sentence(chats: 2))")
        check(InstallGate.sentence(chats: 2) == "Ambo will update when 2 chats finish." && InstallGate.sentence(chats: 1) == "Ambo will update when the chat finishes.",
              "the sentence's words")
        check(gate.waitingLine == "An update is downloaded. Ambo will update when 2 chats finish.", "ambo-cli update's waiting line: \(gate.waitingLine ?? "nil")")
        gate.installing { retries += 1 }
        await settle()
        check(retries == 0, "nothing installs while chats work")
        chats = 1
        gate.chatsChanged()
        await settle()
        check(retries == 0, "one chat left: still held (a chat started meanwhile counts the same)")
        chats = 0
        gate.chatsChanged()
        await settle()
        check(retries == 1, "the first moment no chat works, the installer's quit goes again by itself")
        check(!gate.holdsQuit(), "and that quit is let through")
        gate.reset()

        // Install Now: the quit question decides.
        chats = 3; said = []; retries = 0
        gate.expectQuit(byPerson: true)
        _ = gate.holdsQuit()
        gate.installing { retries += 1 }
        gate.installNow()
        check(retries == 1, "Install Now sends the installer's quit at once")
        check(!gate.holdsQuit(), "…and it is not held: it goes to the quit question")
        await settle()   // the sentence of that press is said before the next case counts
        gate.reset()

        // The command's install: held the same, nothing said on the user's screen.
        chats = 1; said = []
        gate.expectQuit(byPerson: false)
        check(gate.holdsQuit(), "ambo-cli update's install is held too")
        await settle()
        check(said.isEmpty, "without the window's sentence (the command reports it)")
        gate.reset()

        // The app's own quit path with a real stand-in turn running.
        gate.working = working0
        let model = Catalog.models(of: .claude).first ?? Catalog.models[0]
        let c = Store.shared.newDraft(model: model, effort: Catalog.effort("low", for: model))
        let ctl = Chats.shared.controller(c.id)
        ctl.send(text: "LONG-TURN installing", attachments: [], quote: nil)
        try? await Task.sleep(for: .seconds(0.4))
        retries = 0
        gate.expectQuit(byPerson: false)
        let reply = (NSApp.delegate as? AppDelegate)?.applicationShouldTerminate(NSApp)
        check(reply == .terminateCancel, "applicationShouldTerminate cancels the installer's quit while a turn runs")
        gate.installing { retries += 1 }
        ctl.stop()
        for _ in 0..<60 where ctl.working || retries == 0 { try? await Task.sleep(for: .seconds(0.1)) }
        check(retries == 1, "when the turn ends the install goes")
    }
}
