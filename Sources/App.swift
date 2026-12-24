// Ambo: a native macOS 27 window onto Claude and Gemini (PLAN.md). The binary is also its command line, ambo-cli
// (CLI.swift): every chat, window action and setting from a terminal, all through the running app. The app keeps running
// with its windows closed, as Messages; quitting shuts every engine down, and asks first while chats work (Quit.swift).
import AppKit

@main
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private(set) var main: MainWindowController?
    private var standalone: [StandaloneWindowController] = []

    /// Started by ambo-cli (`--background`): no window shown until the user or a command asks for one.
    private var background = false
    private var commands: CommandServer?
    /// The quit question was answered «Quit» (or `ambo-cli stop --force`): the next terminate goes through (Quit.swift).
    var quitAnswered = false
    /// The quit question is on screen.
    var quitAsking = false

    static func main() {
        // A CLI call exits inside; what comes back is how the app opens.
        let background = runCLI(CommandLine.arguments)
        let app = NSApplication.shared
        // A test copy off every screen has no Dock tile and no place in ⌘Tab (.accessory: it can still be made active,
        // which the `list` self-test needs); a normal build is a regular app.
        app.setActivationPolicy(TestShot.offscreen ? .accessory : .regular)
        let d = AppDelegate()
        d.background = background
        app.delegate = d
        app.run()
    }

    /// The chats open in windows of their own.
    var standaloneChats: [UUID] { standalone.map(\.chatID) }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A test copy never opens the user's own chats.
        if TestBuild.on, (ProcessInfo.processInfo.environment["AMBO_DATA_DIR"] ?? "").isEmpty {
            FileHandle.standardError.write(Data("Ambo test build: AMBO_DATA_DIR is required\n".utf8))
            NSApp.terminate(nil)
            return
        }
        // Two copies on one folder (the disk image's beside the installed one) overwrote each other's chats. One that is
        // quitting, an update's old copy, is waited for; one that stays is brought forward instead of this one. Two
        // seconds: a quitting copy closes its socket first of all (applicationWillTerminate), so it stops answering at
        // once; a longer wait only held this launch's bouncing icon before bringing the other copy forward.
        // A copy whose quit question is still up (Quit while chats work, then Ambo opened again) answers all along: it is
        // brought forward with its question, and this launch waits for the answer, so Quit there does not leave the
        // person without Ambo; Cancel keeps that copy, and this one goes. Two minutes at most, then as before.
        if !TestBuild.on {
            let until = Date().addingTimeInterval(2)
            while CommandServer.answering, Date() < until { usleep(200_000) }
            if CommandServer.answering {
                NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "").first { $0 != .current }?.activate()
                let asked = Date().addingTimeInterval(120)
                while CommandServer.quitting, Date() < asked { usleep(300_000) }
                if CommandServer.answering { exit(0) }
            }
        }
        Diag.start(root: Store.root)
        EngineEnvironment.prewarm()
        ProcessGroups.endSurvivors()
        CodexSkills.paths = { SlashCatalog.shared.codexSkillPaths($0) }
        Menus.install()
        // Sparkle's daily check (Updates.swift; nothing in a test copy or a build without a feed).
        Updates.shared.start()
        Dictation.shared.front = { ChatPane.dictationField }
        Dictation.shared.typingElsewhere = { ChatPane.typingElsewhere }
        Dictation.shared.deliver = { ChatPane.dictated(in: $0, $1, send: $2) }
        Dictation.shared.held = { Store.shared.chat($0) == nil ? nil : Chats.shared.controller($0).draft }
        Dictation.shared.sendHeld = { ChatPane.dictated(in: $0, $1, send: true, held: $2) }
        Dictation.shared.rested = { InstallGate.shared.chatsChanged() }
        Dictation.shared.begin()
        // Scripted checks only (screenshots of the test build in both looks): AMBO_APPEARANCE=dark or light sets this
        // app's own appearance, never the system's. Unset, the app follows the system.
        switch TestBuild.env("AMBO_APPEARANCE") {
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        default: break
        }
        // The text size is one for every transcript and kept across launches, as Notes keeps its own.
        TranscriptView.restoreZoom()
        var files = rlimit()
        if getrlimit(RLIMIT_NOFILE, &files) == 0, files.rlim_cur < 4096 {
            files.rlim_cur = min(4096, files.rlim_max)
            setrlimit(RLIMIT_NOFILE, &files)
        }
        _ = Store.shared
        StoreTrouble.start()
        Store.shared.sweepPasted()
        EngineEnvironment.whenRead {
            UsageLimits.startAll()
            ModelDiscovery.shared.start()
        }
        AutoResume.shared.start()
        Reachability.shared.start()
        KeepAwake.shared.start()
        CLIUpdates.shared.start()
        Unread.shared.start()
        Chats.shared.startErasing()
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { MainActor.assumeIsolated { SessionFiles.sweep() } }   // past the grace of a delete just before the quit
        // The first look at the sessions on the disk reads them all, some seconds of work aside: not while the window opens.
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { MainActor.assumeIsolated { Store.shared.lookAtSessions() } }
        let m = MainWindowController()
        main = m
        commands = CommandServer()
        // Ambo on the iPhone and iPad (RemoteServer.swift): on the local network while the app runs, once a device is paired.
        if RemoteServer.shared.wantedAtLaunch { RemoteServer.shared.start() }
        // The agents' rewind ring (Rewind.swift), only if an agent left it on; off it costs nothing.
        Rewind.shared.restore()
        if !background {
            m.showWindow(nil)
            Diag.launchShown()
            m.pane.focusComposer()
            // A first launch asks for the folder and the accounts (Welcome.swift); AMBO_SHOW=welcome for a scripted look.
            if Welcome.due || TestBuild.env("AMBO_SHOW") == "welcome", let w = m.window { Welcome.show(over: w) }
        }
        // Scripted checks only: AMBO_SHOW=settings opens Settings (=settings-models its Models pane), AMBO_SHOW=picker the composer's model picker (=effort its
        // effort picker), AMBO_SHOW=usage the limits' detail under the title, a moment after launch, so a screenshot
        // needs no click on the screen.
        switch TestBuild.env("AMBO_SHOW") {
        case "settings": SettingsWindowController.shared.show(pane: 0)
        case "settings-chats": SettingsWindowController.shared.show(pane: 2)
        case "settings-models": SettingsWindowController.shared.show(pane: 3)
        case "settings-accounts": SettingsWindowController.shared.show(pane: 1)
        case "settings-devices": SettingsWindowController.shared.show(pane: 4)
        case "picker", "effort":
            // Opens the composer's picker and closes it again 2.5 s later: a scripted menu must not keep the mouse
            // and keyboard (menu tracking takes both) while the user works beside the test copy.
            let tip = TestBuild.env("AMBO_SHOW") == "picker" ? "Model" : "Effort"
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                let picker = m.window?.contentView.flatMap { Self.views(NSPopUpButton.self, in: $0) }?.first { $0.toolTip == tip }
                Self.closeSoon(picker?.menu)
                picker?.performClick(nil)
            }
        case "options":
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                guard let w = m.window, let v = w.contentView else { return }
                let menu = ChatOptions.menu(m.pane)
                Self.closeSoon(menu)
                menu.popUp(positioning: nil, at: NSPoint(x: v.bounds.maxX - 330, y: v.bounds.maxY - 56), in: v)
            }
        case "under":
            // The transcript scrolled so its content passes under the composer (the strip below it must stay clean).
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                let sv = m.pane.transcript.debugScrollView
                let clip = sv.contentView
                let y = max(0, (sv.documentView?.frame.height ?? 0) - clip.bounds.height - 420)
                clip.scroll(to: NSPoint(x: 0, y: y))
                sv.reflectScrolledClipView(clip)
            }
        case "usage":
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { m.pane.titleView.showDetail() }
        default: break
        }
        // Scripted checks (Tests/shell-stubs/SelfTest.swift) exist only in a build with stand-ins; a real build has no such
        // class and this does nothing.
        _ = (NSClassFromString("AmboSelfTest") as? NSObject.Type)?.init()
    }

    /// Scripted checks: a menu opened by AMBO_SHOW closes by itself.
    private static func closeSoon(_ menu: NSMenu?) {
        guard let menu else { return }
        let box = MenuBox(menu: menu)
        let t = Timer(timeInterval: 2.5, repeats: false) { _ in MainActor.assumeIsolated { box.menu.cancelTracking() } }
        RunLoop.main.add(t, forMode: .common)
    }

    private static func views<T: NSView>(_ type: T.Type, in v: NSView) -> [T] {
        ((v as? T).map { [$0] } ?? []) + v.subviews.flatMap { views(type, in: $0) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // A click on the Dock icon: an update Sparkle found while Ambo was behind other windows comes to the front.
        Updates.shared.appOpened()
        // The main window closed while a chat's own window, Settings or Usage stays up: the Dock brings it back too, as
        // nothing else does but File ▸ New Chat (a minimised one is the Dock's own to restore).
        if !flag || main?.window.map({ !$0.isVisible && !$0.isMiniaturized }) == true { main?.reopen() }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        // What is typed and not sent stays with its chat.
        Dictation.shared.quitting()
        main?.pane.saveDraftNow()
        standalone.forEach { $0.pane.saveDraftNow() }
        RemoteServer.shared.stop()
        commands?.stop()
        Chats.shared.shutdownAll()
        // Every chat's CLI is gone before the app is: none outlives it to work beside the next Ambo's (ProcessGroups.swift).
        ProcessGroups.endAllBeforeQuit()
        Diag.flush()
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    // MARK: text size

    // View > Make Text Bigger / Smaller / Normal Size, aimed at the app itself (Menus.swift), so they work wherever the
    // focus is (the chat list, the search field, no window at all) and change every open chat at once, as Safari's
    // and Notes' zoom does. Each item is greyed out where it would do nothing.
    @objc func makeTextBigger(_ sender: Any?) { TranscriptView.setZoomStep(TranscriptView.zoomStep + 1) }
    @objc func makeTextSmaller(_ sender: Any?) { TranscriptView.setZoomStep(TranscriptView.zoomStep - 1) }
    @objc func makeTextNormalSize(_ sender: Any?) { TranscriptView.setZoomStep(TranscriptView.defaultZoomStep) }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(makeTextBigger(_:)): return TranscriptView.zoomStep < TranscriptView.zoomPercents.count - 1
        case #selector(makeTextSmaller(_:)): return TranscriptView.zoomStep > 0
        case #selector(makeTextNormalSize(_:)): return TranscriptView.zoomStep != TranscriptView.defaultZoomStep
        default: return true
        }
    }

    // MARK: windows

    /// Ambo ▸ Settings… (⌘,): the one settings window (Settings.swift).
    @objc func showUsage(_ sender: Any?) { UsageWindowController.shared.show() }
    @objc func showSettings(_ sender: Any?) { SettingsWindowController.shared.show() }

    func openStandalone(_ id: UUID) {
        // A chat has one window of its own: asked again, that one comes forward.
        if let open = standalone.first(where: { $0.chatID == id }) { open.showWindow(nil); open.pane.focusComposer(); return }
        let w = StandaloneWindowController(chat: id, cascadeFrom: main?.window)
        w.onClose = { [weak self] c in self?.standalone.removeAll { $0 === c } }
        standalone.append(w)
        w.showWindow(nil)
        w.pane.focusComposer()
    }

    /// File > New Chat from a chat's own window, or with no window open: the main window takes it.
    @objc func newChat(_ sender: Any?) { startNewChat() }

    /// New Chat as File ▸ New Chat, the Dock menu and `ambo-cli new` start it: the main window's empty chat (shown
    /// again if closed), then on `model` and `effort` where given (a chat with no message takes any model, another
    /// provider's too). The window
    /// closed: New Chat shows it itself, without first loading the last chat it had only to leave it. The chat's id;
    /// nil while the app has no window yet.
    @discardableResult func startNewChat(model: ModelInfo? = nil, effort: String? = nil) -> UUID? {
        guard let m = main else { return nil }
        m.newChat(nil)
        m.window?.makeKeyAndOrderFront(nil)
        guard let id = m.pane.chatID, let c = Chats.shared.existing(id) else { return nil }
        // At the drafts' limit New Chat is the oldest draft: it keeps the model it was written for.
        guard c.chat?.isDraftWithText != true else { return id }
        if let model, c.chat?.model != model.id { c.setModel(model.id) }
        if let effort { c.setEffort(effort) }
        return id
    }

    // MARK: Dock menu

    /// The Dock icon's menu (right click or a long press), above the system's own items: New Chat, and a new chat per
    /// provider while the picker shows several (NewChatActions.swift: the same items as the iPhone's and iPad's Quick
    /// Actions). Made anew each time it opens, so it follows the user's lineup without being told.
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        for a in NewChatActions.items(Catalog.picker.map { ($0.id, $0.provider.rawValue) }) {
            let item = NSMenuItem(title: a.title, action: #selector(newChatFromDock(_:)), keyEquivalent: "")
            item.target = self
            item.identifier = NSUserInterfaceItemIdentifier(a.type)
            item.representedObject = a.model
            menu.addItem(item)
        }
        return menu
    }

    /// A Dock menu item: the app comes forward (an item chosen from the Dock does not activate it by itself; Terminal's
    /// New Window does) with the new chat on the item's model. A model the CLI has dropped since the menu opened
    /// leaves New Chat's own.
    @objc func newChatFromDock(_ sender: NSMenuItem) {
        if !TestShot.offscreen { NSApp.activate() }   // a test copy off every screen never takes the focus
        startNewChat(model: (sender.representedObject as? String).flatMap(Catalog.model))
    }
}

/// A menu handed to a main-run-loop timer (unchecked: only touched inside MainActor.assumeIsolated).
private struct MenuBox: @unchecked Sendable { let menu: NSMenu } // unchecked: the menu is only touched inside MainActor.assumeIsolated
