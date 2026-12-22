// Quitting while chats work. The window's buttons, ⌘W, ⌘M and ⌘H only close, minimise or hide:
// every chat and its background tasks go on, the app stays in the Dock (an engine lives while its chat works, shown or
// not: ChatController), and only quitting ends them, since a chat's turn and its subagents live inside the CLI process
// the app started. So ⌘Q, the Dock's Quit or a script's quit event asks once, «2 chats are working (3 background
// tasks). Quit?», Cancel by default; with nothing working the app quits at once. Under it, what quitting does to them:
// a chat whose turn runs is cut and waits for Continue after the next launch (Interrupted.swift); its
// background tasks and helpers are gone (they live in the CLI's process), as is what runs in the terminal; so «They
// stop; Continue in each chat picks it up later. Background tasks stop.». `ambo-cli stop` refuses
// instead of asking (an agent installing a build must not end the user's work unseen); `--force` quits.
// A system logout, restart or shutdown asks the same, and quits by itself after 30 seconds without an answer: the
// question is there for the user when they are at the Mac, and a night restart (an update) must not hang on it; macOS's own
// confirmation of a logout waits 60 s the same way. Force Quit stays the emergency exit.
// While a chat works the app holds a user-initiated activity, so App Nap does not slow its pipes and timers when its
// windows are hidden or closed (idle sleep of the Mac stays allowed: that is the user's setting).
import AppKit

enum QuitQuestion {
    private static let quit = "Quit"
    private static let cancel = "Cancel"
    /// Without an answer, a system logout or restart goes on after this long.
    static let systemTimeout: TimeInterval = 30

    /// «2 chats are working (3 background tasks).»
    static func sentence(chats: Int, tasks: Int) -> String {
        let head = chats == 1 ? "1 chat is working" : "\(chats) chats are working"
        let tail = tasks == 0 ? "" : tasks == 1 ? " (1 background task)" : " (\(tasks) background tasks)"
        return head + tail + "."
    }

    /// The quit comes from a logout, restart or shutdown (the quit event's reason), not from the user or a script.
    @MainActor static var fromSystem: Bool {
        guard let e = NSAppleEventManager.shared().currentAppleEvent,
              e.eventClass == AEEventClass(kCoreEventClass), e.eventID == AEEventID(kAEQuitApplication),
              let why = e.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason))?.enumCodeValue else { return false }
        return [kAELogOut, kAEReallyLogOut, kAEShowRestartDialog, kAEShowShutdownDialog, kAERestart, kAEShutDown]
            .map { OSType($0) }.contains(why)
    }

    /// What quitting does to what works, said under the question: the chats in a turn wait for Continue after the next
    /// launch, the rest stops. `turns`: the working chats that can be continued (those whose file holds the work's mark: all
    /// of them, in practice).
    static func consequence(chats: Int, turns: Int, tasks: Int) -> String {
        var parts: [String] = []
        if turns > 0 {
            if turns == chats { parts.append(turns == 1 ? "It stops; Continue in the chat picks it up later." : "They stop; Continue in each chat picks it up later.") }
            else { parts.append(turns == 1 ? "1 chat stops; Continue in it picks it up later." : "\(turns) chats stop; Continue in each picks it up later.") }
        }
        // Only the chats' tasks stop for good: said when there are any.
        if tasks > 0 { parts.append(tasks == 1 ? "The background task stops." : "Background tasks stop.") }
        return parts.joined(separator: " ")
    }

    /// The question as an alert: the sentence and «Quit?», what quitting does under it, Cancel first.
    @MainActor static func alert(chats: Int, turns: Int, tasks: Int) -> NSAlert {
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = sentence(chats: chats, tasks: tasks) + " Quit?"
        a.informativeText = consequence(chats: chats, turns: turns, tasks: tasks)
        a.addButton(withTitle: cancel)              // first: the default, Return and Escape
        a.addButton(withTitle: quit).hasDestructiveAction = true
        return a
    }


    /// Asks on `window` as a sheet, or as an alert of its own when no window is on screen; `done(true)` to quit.
    @MainActor static func ask(chats: Int, turns: Int, tasks: Int, on window: NSWindow?, timeout: TimeInterval?,
                               done: @escaping @MainActor (Bool) -> Void) {
        let a = alert(chats: chats, turns: turns, tasks: tasks)
        var answered = false
        // The system's timeout, taken down with the answer: left armed, it ended whatever sheet or modal alert came up
        // next with its second button (an update's «Install Now» among them).
        var timer: Timer?
        let answer: (Bool) -> Void = { q in
            guard !answered else { return }
            answered = true
            timer?.invalidate()
            armSystemTimeout = nil
            done(q)
        }
        let seconds = timeout ?? systemTimeout
        let arm: () -> Void
        if let window {
            arm = { [weak window] in
                guard timer == nil else { return }
                let t = Timer(timeInterval: seconds, repeats: false) { [weak window] _ in
                    MainActor.assumeIsolated { if let s = window?.attachedSheet { window?.endSheet(s, returnCode: .alertSecondButtonReturn) } }
                }
                RunLoop.main.add(t, forMode: .common)
                timer = t
            }
        } else {
            arm = {
                guard timer == nil else { return }
                let t = Timer(timeInterval: seconds, repeats: false) { _ in
                    MainActor.assumeIsolated { NSApp.stopModal(withCode: .alertSecondButtonReturn) }
                }
                RunLoop.main.add(t, forMode: .modalPanel)
                timer = t
            }
        }
        if timeout != nil { arm() } else { armSystemTimeout = arm }
        if let window {
            // Asked from the Dock or by a script, the window may be behind others or in another space.
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            a.beginSheetModal(for: window) { r in answer(r == .alertSecondButtonReturn) }
        } else {
            NSApp.activate()
            answer(a.runModal() == .alertSecondButtonReturn)
        }
    }

    /// While the person's own question is up (no timeout): a logout or restart that comes meanwhile gives it the
    /// system's timeout, so the restart goes on after it instead of being cancelled by the open question.
    @MainActor static var armSystemTimeout: (() -> Void)?
}

extension AppDelegate {
    /// What is typed and said is on the disk, or the person, told that it is not, quits all the same. A logout or a restart is
    /// not held by it.
    private static func saved(this app: AppDelegate) -> Bool {
        app.main?.pane.saveDraftNow()
        app.standalone.forEach { $0.pane.saveDraftNow() }
        guard let why = Store.shared.saveAll(), !QuitQuestion.fromSystem, !TestShot.offscreen else { return true }
        let a = NSAlert()
        a.alertStyle = .critical
        a.messageText = "Some chats are not saved. Quit?"
        a.informativeText = why + " What is not saved will be lost."
        a.addButton(withTitle: "Cancel")
        a.addButton(withTitle: "Quit").hasDestructiveAction = true
        NSApp.activate()
        return a.runModal() == .alertSecondButtonReturn
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if quitAnswered { return .terminateNow }
        // Sparkle's installer quitting for an update while chats work: no question, the install waits (Updates.swift).
        if InstallGate.shared.holdsQuit() { return .terminateCancel }
        let now = Chats.shared.workingNow
        guard now.chats > 0 else { return Self.saved(this: self) ? .terminateNow : .terminateCancel }
        // A second ⌘Q while the question is up changes nothing. A logout or restart meanwhile is not cancelled: it waits
        // for the same question, which now ends by itself after the system's timeout (its answer replies to both).
        if quitAsking {
            guard QuitQuestion.fromSystem, let arm = QuitQuestion.armSystemTimeout else { return .terminateCancel }
            arm()
            return .terminateLater
        }
        quitAsking = true
        let windows = NSApp.windows.filter { $0.isVisible && !$0.isMiniaturized && $0.attachedSheet == nil && $0.canBecomeKey && !($0 is NSPanel) }
        let window = windows.first { $0.isKeyWindow } ?? main?.window.flatMap { windows.contains($0) ? $0 : nil } ?? windows.first
        let timeout = QuitQuestion.fromSystem ? QuitQuestion.systemTimeout : nil
        // Asked after this call has returned «later»: a window-less alert runs its own modal loop, and the reply must
        // not come before the «later» it answers.
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated {
                QuitQuestion.ask(chats: now.chats, turns: now.turns, tasks: now.tasks, on: window, timeout: timeout) { quit in
                    self?.quitAsking = false
                    if quit { self?.quitAnswered = true }
                    NSApp.reply(toApplicationShouldTerminate: quit)
                }
            }
        }
        return .terminateLater
    }
}
