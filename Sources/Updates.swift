// Updates through Sparkle (sparkle-project.org), the usual open source updater for Mac apps.
// The windowed apps of the family share this file (Grids' and TTS's updates.swift, with the `<slug>-cli update` part);
// this is that file brought into Ambo. What differs from Grids' copy, and why:
// - Nothing for Swift 6: Grids' file type-checks clean as it is under Ambo's flags (Swift 6, complete concurrency
//   checking, warnings as errors; measured), since Sparkle 2.10's protocols are main-actor already.
// - Ambo's command line is one request and one reply per connection on a Unix socket (CLI.swift, CommandSocket), not a
//   connection held open, so the steps of a check `ambo-cli update` asked for are kept here as lines and fetched by the
//   command (`update --poll`) until the last.
// - Ambo has a Dock icon and runs turns that must not be cut (Quit.swift): see the two points below the family's ones.
// - It never starts in a TEST copy, a self-test, an offscreen run or a bundle without a feed (`active`).
//
// - Once a day the app reads the feed named in Info.plist (SUFeedURL): appcast.xml attached to the
//   newest GitHub release. Nothing about the Mac is sent. A newer version is shown in Sparkle's window
//   and installed only when the person clicks Install Update; nothing is downloaded before that
//   (SUAllowsAutomaticUpdates is off, so Sparkle doesn't offer to do it by itself either).
// - `ambo-cli update` is the menu's Check for Updates… typed in a terminal: the command itself is the person's yes, so
//   that one check answers Sparkle's questions by itself (install) and sends each step back to the command instead of
//   showing a window. Every other check goes to Sparkle's standard window as before: the user driver below passes each
//   call on to SPUStandardUserDriver unless the running check was asked by the command.
// - The feed and the disk image are signed with an EdDSA key (SUPublicEDKey), and Sparkle checks that
//   the new app carries the same Developer ID signature, so a changed file on the way is refused.
// - Sparkle shows a found update in front only soon after launch or after the Mac sat idle; otherwise it waits behind
//   other windows, so it is not lost there: opening the app (a click on its Dock icon, ⌘Tab) brings it to the front.
// - These apps keep nothing outside their own settings. Sparkle downloads through URLSessionConfiguration.default,
//   which keeps a disk cache in ~/Library/Caches/<bundle id> and cookies in ~/Library/HTTPStorages/<bundle id>
//   (measured on macOS 14, 2026-11-08), and it has no setting for that. So before it starts, the default
//   configuration is swapped for the ephemeral one, memory only. Ambo's own one request (Prices.swift, the price
//   pages) has an ephemeral session of its own. Sparkle also leaves its emptied
//   working folders after an install; they are removed at the next launch, only when no file is left in them.
// - Install and Relaunch while chats work («an update installs only while no chat works»):
//   Sparkle's installer quits the app with an ordinary quit event, which an app may cancel, and hands the user driver a
//   block to send it again (SPUUserDriver.h, showInstallingUpdateWithApplicationTerminated:retryTerminatingApplication:).
//   So the installer's quit is cancelled while chats work, with no question, and the app says once «Ambo will update
//   when 2 chats finish.» (OK, or Install Now, which asks Ambo's quit question, Quit.swift); the first moment no chat
//   works, the app sends that block itself and the update goes in and Ambo opens again (InstallGate). A chat started
//   while it waits holds it too: nothing installs under a working chat, however long; Check for Updates… then shows
//   Sparkle's own «Ready to Install», whose Install and Relaunch is the same «install now» (the quit question). Only
//   these documented pieces: no updater delegate (shouldPostponeRelaunch is asked once, before the quit, and does not
//   hold the quit itself). An update is never installed by the app's own initiative while a chat works: automatic
//   updates are off (SUAllowsAutomaticUpdates), so Sparkle never downloads one silently to install on quit; a
//   downloaded one that the user dismissed goes in at a quit the user chose.
// - `ambo-cli update` while chats work does not cut them either: the update downloads, waits the same way without the
//   window's sentence, and the command says so («waiting», as Pixlift's says during a recording), as `ambo-cli stop`
//   refuses.

import AppKit
import Sparkle

extension URLSessionConfiguration {
    @objc fileprivate class func memoryOnly() -> URLSessionConfiguration { .ephemeral }
}

@MainActor final class Updates: NSObject, SPUStandardUserDriverDelegate, SPUUserDriver {
    static let shared = Updates()
    private var updater: SPUUpdater?
    private var standard: SPUStandardUserDriver?
    private var waiting = false     // a found update sits behind other windows
    private var asked: AskedCheck?  // the running check was asked by the command line, which reads its steps
    private var found: String?      // the version that check found
    private var installAfterRead: (() -> Void)?   // the command's install, held until it has read «installing»

    /// Whether this copy updates itself: a bundle with a feed (the build gives one only to a non-TEST build), outside a
    /// test copy, a self-test and an offscreen run. Nothing else here starts when it is false.
    nonisolated static func wanted(bundle: Bundle = .main, environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        guard let feed = bundle.object(forInfoDictionaryKey: "SUFeedURL") as? String, !feed.isEmpty else { return false }
        if bundle.object(forInfoDictionaryKey: "AmboTestBuild") as? Bool == true { return false }
        if !(environment["AMBO_SELFTEST"] ?? "").isEmpty || environment["AMBO_OFFSCREEN"] == "1" { return false }
        return true
    }

    /// Sparkle runs: Check for Updates… is enabled and `ambo-cli update` checks.
    var active: Bool { updater != nil }

    override init() {
        super.init()
        guard Self.wanted() else { return }
        let c: AnyClass = URLSessionConfiguration.self
        if let a = class_getClassMethod(c, NSSelectorFromString("defaultSessionConfiguration")),
           let b = class_getClassMethod(c, #selector(URLSessionConfiguration.memoryOnly)) { method_exchangeImplementations(a, b) }
        Self.removeEmptyLeftovers()
        standard = SPUStandardUserDriver(hostBundle: .main, delegate: self)
        let u = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: self, delegate: nil)
        do { try u.start(); updater = u } catch { FileHandle.standardError.write(Data("Updates off: \(error)\n".utf8)) }
    }

    /// Starts the daily check (at launch, App.swift).
    func start() { _ = updater }

    private static func removeEmptyLeftovers() {
        let fm = FileManager.default
        guard let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first, let id = Bundle.main.bundleIdentifier else { return }
        let mine = caches.appendingPathComponent(id), sparkle = mine.appendingPathComponent("org.sparkle-project.Sparkle")
        let files = (fm.enumerator(at: sparkle, includingPropertiesForKeys: [.isRegularFileKey])?.allObjects as? [URL] ?? [])
            .contains { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
        if !files { try? fm.removeItem(at: sparkle) }
        if (try? fm.contentsOfDirectory(atPath: mine.path))?.isEmpty == true { try? fm.removeItem(at: mine) }
    }

    @objc func check(_ sender: Any?) { updater?.checkForUpdates() }

    // The app was opened by the person: a waiting update comes to the front.
    func appOpened() { if waiting { check(nil) } }

    // MARK: `ambo-cli update`

    /// The steps of one check the command line asked for, as lines «<state> <text>»: progress (more follows), current,
    /// waiting (downloaded, installs when Ambo quits), installing (Ambo quits and Sparkle opens the new one), busy, error.
    final class AskedCheck {
        var lines: [(state: String, text: String)] = []
        var done = false
    }
    /// The last asked check, kept after its end until the command has read its last line.
    private var lastAsked: AskedCheck?

    /// `update`: starts one check answered here; the first line comes back at once.
    @discardableResult func checkAsked() -> AskedCheck {
        // Kept for polling only once its check starts: a second command's at-once answer («busy») replaced the running
        // check's record, and the first command then read «busy» while its check went on and installed.
        let r = AskedCheck()
        guard let updater else {
            r.lines.append(("error", "Updates are off in this copy of Ambo (a test copy, or built without a feed).")); r.done = true
            return r
        }
        // An install already waits for the chats (InstallGate): that is the state, not «busy».
        if let line = InstallGate.shared.waitingLine {
            r.lines.append(("waiting", line)); r.done = true
            return r
        }
        // A found update waiting behind other windows keeps its session open for as long as it waits: «busy» would be the
        // answer every time. It comes to the front instead, where the person answers it.
        if asked == nil, waiting {
            check(nil)
            r.lines.append(("error", "\(name) found an update and shows it in its window: answer it there.")); r.done = true
            return r
        }
        guard asked == nil, !updater.sessionInProgress, updater.canCheckForUpdates else {
            // «busy»: the command asks again a few times (right after a launch Sparkle's own first check runs).
            r.lines.append(("busy", "An update is already being checked or installed; try again in a minute.")); r.done = true
            return r
        }
        asked = r
        lastAsked = r
        found = nil
        updater.checkForUpdates()
        return r
    }

    /// `update --poll`: the lines since the last poll, and whether the check has ended.
    func pollAsked() -> (lines: [(state: String, text: String)], done: Bool) {
        guard let r = lastAsked else { return ([], true) }
        let out = r.lines
        r.lines.removeAll()
        if out.contains(where: { $0.state == "installing" }) { releaseInstall() }
        if r.done && out.isEmpty { lastAsked = nil }
        return (out, r.done && out.isEmpty)
    }

    private func reply(_ state: String, _ text: String) {
        guard let r = asked else { return }
        r.lines.append((state, text))
        if state != "progress" { r.done = true; asked = nil }
    }

    /// After the reply that carried «installing» has gone back to the command.
    private func releaseInstall() {
        guard let go = installAfterRead else { return }
        installAfterRead = nil
        DispatchQueue.main.async { go() }
    }

    private var name: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "The app" }

    // MARK: SPUStandardUserDriverDelegate

    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool { true }

    nonisolated func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        let behind = !state.userInitiated
        MainActor.assumeIsolated { waiting = behind }
    }

    nonisolated func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        MainActor.assumeIsolated { waiting = false }
    }

    nonisolated func standardUserDriverWillFinishUpdateSession() {
        MainActor.assumeIsolated { waiting = false }
    }

    // MARK: SPUUserDriver: Sparkle's own window, or the command's answers while `asked`

    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        standard?.show(request, reply: reply)
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        if asked != nil { reply("progress", "Checking for updates…") } else { standard?.showUserInitiatedUpdateCheck(cancellation: cancellation) }
    }

    func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState, reply choice: @escaping (SPUUserUpdateChoice) -> Void) {
        guard asked != nil else { standard?.showUpdateFound(with: appcastItem, state: state, reply: choice); return }
        let v = appcastItem.displayVersionString
        if appcastItem.isInformationOnlyUpdate {
            reply("error", "\(name) \(v) is only described, not downloadable.")
            return choice(.dismiss)
        }
        found = v
        reply("progress", "Found \(name) \(v); downloading…")
        choice(.install)
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {
        if asked == nil { standard?.showUpdateReleaseNotes(with: downloadData) }
    }

    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: any Error) {
        if asked == nil { standard?.showUpdateReleaseNotesFailedToDownloadWithError(error) }
    }

    func showUpdateNotFoundWithError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        guard asked != nil else { standard?.showUpdateNotFoundWithError(error, acknowledgement: acknowledgement); return }
        let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        reply("current", "\(name) \(current) is the newest version.")
        acknowledgement()
    }

    func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        guard asked != nil else { standard?.showUpdaterError(error, acknowledgement: acknowledgement); return }
        reply("error", "Update failed: \(error.localizedDescription)")
        acknowledgement()
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        if asked == nil { standard?.showDownloadInitiated(cancellation: cancellation) }
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        if asked == nil { standard?.showDownloadDidReceiveExpectedContentLength(expectedContentLength) }
    }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        if asked == nil { standard?.showDownloadDidReceiveData(ofLength: length) }
    }

    func showDownloadDidStartExtractingUpdate() {
        if asked == nil { standard?.showDownloadDidStartExtractingUpdate() }
    }

    func showExtractionReceivedProgress(_ progress: Double) {
        if asked == nil { standard?.showExtractionReceivedProgress(progress) }
    }

    func showReady(toInstallAndRelaunch choice: @escaping (SPUUserUpdateChoice) -> Void) {
        guard asked != nil else {
            // His Install and Relaunch: the quit the installer sends next is the installer's (InstallGate holds it
            // while chats work).
            standard?.showReady { c in
                if c == .install { MainActor.assumeIsolated { InstallGate.shared.expectQuit(byPerson: true) } }
                choice(c)
            }
            return
        }
        // An agent's update must not end the user's turns (the same as `ambo-cli stop`): it waits for them, without the
        // window's sentence (the command reports it), and goes in the first moment no chat works.
        let now = Chats.shared.workingNow
        if now.chats > 0 || Dictation.shared.active {
            reply("waiting", "\(name) \(found ?? "update") is downloaded. " + (now.chats > 0 ? QuitQuestion.sentence(chats: now.chats, tasks: now.tasks) + " " : "")
                  + InstallGate.sentence(chats: now.chats))
            InstallGate.shared.expectQuit(byPerson: false)
            return choice(.install)
        }
        reply("installing", "\(found ?? "new") Installing \(name) \(found ?? "update"); it opens again by itself.")
        // Ambo quits the moment the installer asks, which with an update already downloaded (a «waiting» one) came before
        // the command's next poll: it saw Ambo gone and reported a failure of an update that went in (measured
        // 2026-12-13 in a test machine). So the install waits until the line is read, or 3 s if nobody reads it.
        installAfterRead = { InstallGate.shared.expectQuit(byPerson: false); choice(.install) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.releaseInstall() }
    }

    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool, retryTerminatingApplication: @escaping () -> Void) {
        // The quit was cancelled (chats work, or the user answered Cancel): the block that sends it again is the install's.
        if !applicationTerminated { InstallGate.shared.installing(retry: retryTerminatingApplication) }
        standard?.showInstallingUpdate(withApplicationTerminated: applicationTerminated, retryTerminatingApplication: retryTerminatingApplication)
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        InstallGate.shared.reset()
        standard?.showUpdateInstalledAndRelaunched(relaunched, acknowledgement: acknowledgement)
    }

    func showUpdateInFocus() { standard?.showUpdateInFocus() }

    func dismissUpdateInstallation() {
        // A session that ends without an answer yet (cancelled, or ended by Sparkle) still ends the command's wait.
        reply("error", "The update check ended.")
        InstallGate.shared.reset()
        standard?.dismissUpdateInstallation()
    }
}

extension Updates: NSMenuItemValidation {
    /// Check for Updates… only while Sparkle runs and is not already checking or installing.
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.action == #selector(check(_:)) ? updater?.canCheckForUpdates ?? false : true
    }
}

/// The install that waits for the chats: which quit is the installer's,
/// whether it is held, and the moment it goes. Kept apart from Sparkle so a test copy, which runs no updater, checks it
/// with a stand-in for the installer's block (Updates1213).
@MainActor final class InstallGate {
    static let shared = InstallGate()
    /// The next quit comes from Sparkle's installer: the user's Install and Relaunch, the command's install, or the block sent
    /// again here. A quit by the user (⌘Q, the Dock) between the press and the installer's quit, a fraction of a second,
    /// is taken for the installer's too: it is held the same way.
    private var expected = false
    /// The press was the user's in the window: the held quit says so in a sentence (the command reports its own).
    private var byPerson = false
    /// An install is held until no chat works.
    private(set) var waiting = false
    /// Sparkle's block that sends the installer's quit again (nil until Sparkle gives it).
    private var retry: (() -> Void)?
    /// Install Now: the next quit is the user's choice and asks the quit question as any quit does.
    private var now = false
    /// Every held quit the installer sent, and every block sent again (Updates1213 counts them).
    private(set) var held = 0, sent = 0
    /// The chats that work now (the quit question's count); a seam for the self-test.
    var working: () -> Int = { Chats.shared.workingNow.chats }
    /// How the sentence is said (an alert); a seam for the self-test.
    var say: (Int) -> Void = { InstallGate.showWaiting($0) }
    private var token: NSObjectProtocol?

    /// «Ambo will update when 2 chats finish.»
    static func sentence(chats: Int) -> String {
        let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Ambo"
        if chats == 0 { return "\(name) will update when the dictation ends." }
        return chats == 1 ? "\(name) will update when the chat finishes." : "\(name) will update when \(chats) chats finish."
    }

    /// While an install waits: what `ambo-cli update` reports.
    var waitingLine: String? {
        guard waiting else { return nil }
        let n = working()
        return n > 0 || Dictation.shared.active ? "An update is downloaded. " + Self.sentence(chats: n) : "An update is downloaded and installing."
    }

    func expectQuit(byPerson: Bool) {
        expected = true
        self.byPerson = byPerson
    }

    /// The app is asked to quit (Quit.swift, first thing): true when it is the installer's quit while chats work, so
    /// it is cancelled and the install waits.
    func holdsQuit() -> Bool {
        let installer = expected
        let person = byPerson
        expected = false
        byPerson = false
        if now { now = false; return false }
        guard installer else { return false }
        let n = working()
        guard n > 0 || Dictation.shared.active else { return false }
        held += 1
        if !waiting {
            waiting = true
            token = NotificationCenter.default.addObserver(forName: ChatController.statusChanged, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { InstallGate.shared.chatsChanged() }
            }
        }
        // Said after this quit has been answered (the alert runs a loop of its own when no window shows).
        if person { DispatchQueue.main.async { MainActor.assumeIsolated { self.say(n) } } }
        return true
    }

    /// Sparkle's block for sending the quit again; it may come before or after the held quit.
    func installing(retry: @escaping () -> Void) {
        self.retry = retry
        if now { fire() } else { chatsChanged() }
    }

    /// A chat's status moved: the first moment none works, the installer's quit goes again.
    func chatsChanged() {
        // Nor under a dictation: the next message is being said.
        guard waiting, retry != nil, working() == 0, !Dictation.shared.active else { return }
        // On the next pass: the chat that just ended finishes its turn (its file, its mark) before the app quits.
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard self.waiting, self.working() == 0, !Dictation.shared.active else { return }
                self.expected = true
                Self.notice?()
                self.fire()
            }
        }
    }

    /// Install Now (the sentence's button): the quit question decides, as for any quit.
    func installNow() {
        now = true
        expected = false
        if retry != nil { fire() }
    }

    private func fire() {
        guard let retry else { return }
        sent += 1
        retry()
    }

    /// The update session ended (installed, or dismissed): nothing waits.
    func reset() {
        waiting = false
        expected = false
        byPerson = false
        now = false
        retry = nil
        if let token { NotificationCenter.default.removeObserver(token) }
        token = nil
    }

    /// The sentence in the system's plain way: an informational alert, OK by default, and Install Now.
    static func waitingAlert(_ chats: Int) -> NSAlert {
        let a = NSAlert()
        a.alertStyle = .informational
        a.messageText = sentence(chats: chats)
        a.addButton(withTitle: "OK")
        a.addButton(withTitle: "Install Now")
        // AppKit refuses a quit while a sheet or an alert stands, and this one stood in the way of the very quit it announces.
        a.window.preventsApplicationTerminationWhenModal = false
        return a
    }

    /// Takes the notice off the screen: what it waited for has come.
    private static var notice: (() -> Void)?

    static func showWaiting(_ chats: Int) {
        let a = waitingAlert(chats)
        let done: (NSApplication.ModalResponse) -> Void = { r in
            notice = nil
            if r == .alertSecondButtonReturn { InstallGate.shared.installNow() }
        }
        if let w = NSApp.keyWindow ?? NSApp.mainWindow, w.attachedSheet == nil, w.isVisible {
            notice = { [weak w] in w?.endSheet(a.window, returnCode: .alertFirstButtonReturn) }
            a.beginSheetModal(for: w, completionHandler: done)
        } else {
            // Not in the main queue's own block: the queue, and every chat with it, would stand still until OK.
            RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { NSApp.activate(); if a.runModal() == .alertSecondButtonReturn { InstallGate.shared.installNow() } } }
        }
    }
}
