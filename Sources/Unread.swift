// Unread chats, as Mail and Messages keep unread conversations (the mark Apple's own apps use, no
// «Waiting for you» label). A chat turns unread when its work ends (an answer, a question, an error, a limit
// pause) with nothing of it left running or waiting (ChatController.turnOver), while it is not on screen: not shown in the key window of the active app. It turns read when the user sees it
// there: they open it, or comes back to the window or the app that shows it; or when they open it on an iPhone or iPad
// (RemoteServer.swift). Mark as Read / Mark as Unread change it by hand, one step of Edit ▸ Undo each (ChatUndo.swift);
// a chat the user marks unread while it is open stays unread until they leave it, as in Mail. Kept in the chat's file
// (`unread`), so it survives a relaunch.
//
// Dock bounce (Settings ▸ General, off by default): a turn that leaves a chat unread while Ambo is not the
// active app asks for the user's attention with a critical request, so the Dock icon keeps bouncing until the user brings
// Ambo forward. No notification, no badge, no permission asked. The request is cancelled
// when Ambo becomes active, when no chat is unread any more, or when the setting goes off. A test copy never asks:
// it counts what it would have asked (`bounceAsked`) so a self-test can check the logic without the Dock moving.
import AppKit

private enum Text {
    // Mail's own words for the undo step (Mail.app, Localizable.loctable: UndoMarkRead, UndoMarkUnread; checked
    // 2026-12-12 on macOS 27); the menu items' words are Menus.readTitle.
    static let undoRead = "Mark As Read"
    static let undoUnread = "Mark As Unread"
}

@MainActor final class Unread {
    static let shared = Unread()

    /// The menu item's title for a chat or a selection: Mark as Read while any of them is unread, as Mail decides.
    static func menuTitle(anyUnread: Bool) -> String { Menus.readTitle(anyUnread: anyUnread) }
    static func undoName(_ unread: Bool) -> String { unread ? Text.undoUnread : Text.undoRead }

    // MARK: the setting

    // nosemgrep (the name of a settings key, not a secret)
    static let bounceKey = "bounceDock"
    /// Bounce the Dock icon while a chat waits. Off by default: a public app does not move its icon unasked.
    static var bounces: Bool {
        get { UserDefaults.standard.bool(forKey: bounceKey) }
        set {
            // nosemgrep (a setting of the app, not sensitive data)
            UserDefaults.standard.set(newValue, forKey: bounceKey)
            if !newValue { shared.cancelBounce() }
        }
    }

    // MARK: test seams

    /// Self-tests only: a test copy is never the active app and never has a key window (making it active would take
    /// the focus), so a self-test says what «active» and «key» are. Unused in a release build.
    var testActive: Bool?
    var testKey: NSWindow?
    /// What the test copy would have asked of the Dock: requests made, and whether one is standing now.
    private(set) var bounceAsked = 0
    var bouncing: Bool { attention != nil || testBouncing }
    private var testBouncing = false

    private var appActive: Bool { testActive ?? NSApp.isActive }
    private var keyWindow: NSWindow? { testActive != nil ? testKey : NSApp.keyWindow }

    // MARK: state

    private var attention: Int?
    /// The chat the user marked unread while it was on screen: coming back to the app does not read it again; leaving it ends
    /// this (Mail keeps a message marked unread until another is selected).
    private var heldByHand: UUID?
    private var tokens: [NSObjectProtocol] = []

    func start() {
        let nc = NotificationCenter.default
        tokens = [
            nc.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    Unread.shared.cancelBounce()
                    Unread.shared.readShown()
                }
            },
            nc.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { Unread.shared.readShown() }
            },
            // The last unread chat read elsewhere (the phone, ambo-cli, another window): nothing waits, the Dock rests.
            nc.addObserver(forName: Store.didChange, object: nil, queue: .main) { n in
                MainActor.assumeIsolated { Unread.shared.restIfNothingWaits() }
            },
        ]
    }

    /// The chat shown in a window: the main window's pane or a chat's own window.
    static func chatShown(in w: NSWindow?) -> UUID? {
        if let m = w?.windowController as? MainWindowController { return m.pane.chatID }
        if let s = w?.windowController as? StandaloneWindowController { return s.chatID }
        return nil
    }

    /// On screen: shown in the key window of the active app, not minimised.
    func isSeen(_ id: UUID) -> Bool {
        guard appActive, let w = keyWindow, w.isVisible, !w.isMiniaturized else { return false }
        return Self.chatShown(in: w) == id
    }

    /// A turn of the chat ended (ChatController): unread unless the user sees it now; with the setting on and Ambo in the
    /// background, the Dock icon bounces.
    func turnEnded(_ id: UUID) {
        guard Store.shared.chats[id] != nil, !isSeen(id) else { return }
        if !(Store.shared.chat(id)?.isUnread ?? false) { Store.shared.update(id) { $0.unread = true } }
        if !appActive { bounce() }
    }

    /// The chat in the key window of the active app is read, unless the user marked it unread while there. Called when a
    /// pane shows another chat, a window becomes key, the app becomes active.
    func readShown() {
        let shown = appActive ? Self.chatShown(in: keyWindow) : nil
        if let held = heldByHand, held != shown, shown != nil || Chats.shared.existing(held)?.isShown != true { heldByHand = nil }
        guard let id = shown, heldByHand != id, Store.shared.chat(id)?.isUnread == true else { return }
        Store.shared.update(id) { $0.unread = nil }
    }

    /// Opened on the phone: the user reads it there.
    func readRemotely(_ id: UUID) {
        guard Store.shared.chat(id)?.isUnread == true else { return }
        Store.shared.update(id) { $0.unread = nil }
    }

    /// Mark as Read / Mark as Unread, one undo step in the window it was done in (none from ambo-cli or the phone).
    func set(_ ids: [UUID], unread: Bool, in window: NSWindow?) {
        let ids = ids.filter { Store.shared.chats[$0].map { !$0.messages.isEmpty } ?? false }
        guard !ids.isEmpty else { return }
        ChatUndo.change(ids, name: Self.undoName(unread), in: window) { $0.unread = unread ? true : nil }
        if unread, appActive, let shown = Self.chatShown(in: keyWindow), ids.contains(shown) { heldByHand = shown }
    }

    // MARK: the Dock

    private func bounce() {
        guard Self.bounces, attention == nil, !testBouncing else { return }
        bounceAsked += 1
        // A test copy (TEST=1, accessory, off every screen) never touches the Dock; only a normal build, a regular app, asks.
        if TestBuild.on || NSApp.activationPolicy() != .regular {
            testBouncing = true
            return
        }
        attention = NSApp.requestUserAttention(.criticalRequest)
    }

    private func cancelBounce() {
        testBouncing = false
        guard let a = attention else { return }
        attention = nil
        NSApp.cancelUserAttentionRequest(a)
    }

    private func restIfNothingWaits() {
        guard bouncing, !Array(Store.shared.chats.values).contains(where: \.isUnread) else { return }
        cancelBounce()
    }
}
