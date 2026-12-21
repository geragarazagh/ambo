// AMBO_SELFTEST=updates1213: Sparkle in Ambo (Sources/Updates.swift). What a
// test copy can check without a network: the app menu's Check for Updates… stands under About Ambo, aimed at the updater,
// and is greyed out here, since a test copy never starts Sparkle; the gate that decides it (`Updates.wanted`) on made-up
// bundles: on only with a feed, off for a test copy, a self-test, an offscreen run. The feed, the key and the framework
// against the family's are checked on the built bundles by Tests/updates-harness/run.
// The install that waits for the chats (InstallGate), with a stand-in for Sparkle's block that sends
// the installer's quit again: Install with a working chat is held without a question and goes when the chat ends; a
// chat started meanwhile holds it on; Install Now goes to the quit question; a quit of the user's own is not held; the app's
// own applicationShouldTerminate holds the installer's quit while a real stand-in turn runs.
import AppKit

@MainActor enum Updates1213 {
    private static var pass = 0, fail = 0
    private static func check(_ ok: Bool, _ what: String) {
        if ok { pass += 1 } else { fail += 1 }
        SelfTest.log((ok ? "ok   " : "FAIL ") + what)
    }

    static func run() async {
        try? await Task.sleep(for: .seconds(1))

        // The menu item, where the family's windowed apps have it.
        let appMenu = NSApp.mainMenu?.items.first?.submenu
        let titles = appMenu?.items.map(\.title) ?? []
        check(titles.first == "About Ambo" && titles.dropFirst().first == "Check for Updates…", "app menu: About Ambo, then Check for Updates… \(titles.prefix(3))")
        let item = appMenu?.items.first { $0.title == "Check for Updates…" }
        check(item?.target === Updates.shared && item?.action == #selector(Updates.check(_:)), "Check for Updates… is aimed at the updater")
        check(item?.keyEquivalent == "", "Check for Updates… has no key (as Sparkle's sample and the family)")

        // A test copy: no feed in its bundle, no updater, the item greyed out.
        check(Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") == nil, "the test copy's bundle carries no feed")
        check(!Updates.wanted(), "a test copy does not update itself")
        check(!Updates.shared.active, "no updater runs in the test copy")
        appMenu?.update()
        check(item.map { Updates.shared.validateMenuItem($0) } == false && item?.isEnabled == false, "Check for Updates… is greyed out in the test copy")
        let asked = Updates.shared.checkAsked()
        check(asked.done && asked.lines.first?.state == "error", "ambo-cli update in the test copy says updates are off: \(asked.lines.first?.text ?? "")")

        // The gate on made-up bundles (a fresh folder each, since Bundle caches by path).
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("updates1213-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        func bundle(_ name: String, _ keys: [String: Any]) -> Bundle? {
            let contents = root.appendingPathComponent(name + ".app/Contents")
            try? FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            var plist: [String: Any] = ["CFBundleIdentifier": "com.geragaraza.ambo.gate." + name, "CFBundlePackageType": "APPL"]
            plist.merge(keys) { $1 }
            // nosemgrep (a test fixture written into a temporary bundle, nothing of the person)
            (plist as NSDictionary).write(to: contents.appendingPathComponent("Info.plist"), atomically: true)
            return Bundle(url: root.appendingPathComponent(name + ".app"))
        }
        let feed: [String: Any] = ["SUFeedURL": "https://github.com/geragarazagh/ambo/releases/latest/download/appcast.xml"]
        if let b = bundle("release", feed) {
            check(Updates.wanted(bundle: b, environment: [:]), "a build with a feed updates itself")
            check(!Updates.wanted(bundle: b, environment: ["AMBO_SELFTEST": "list"]), "not in a self-test")
            check(!Updates.wanted(bundle: b, environment: ["AMBO_OFFSCREEN": "1"]), "not offscreen")
            check(Updates.wanted(bundle: b, environment: ["AMBO_OFFSCREEN": "", "AMBO_SELFTEST": ""]), "empty switches change nothing")
        } else { check(false, "made-up bundle") }
        if let b = bundle("test", feed.merging(["AmboTestBuild": true]) { $1 }) {
            check(!Updates.wanted(bundle: b, environment: [:]), "not in a test copy, even one given a feed")
        } else { check(false, "made-up test bundle") }
        if let b = bundle("nofeed", [:]) {
            check(!Updates.wanted(bundle: b, environment: [:]), "not in a build without a feed (built from source elsewhere)")
        } else { check(false, "made-up bundle without a feed") }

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
