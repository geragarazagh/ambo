// Settings ▸ Chats: which Return sends (SendKey), what a message sent during a reply does (FollowUp.swift), how long a deleted
// chat is kept (RecentlyDeleted.swift), whether long and idle chats are compacted (Compaction.swift) and whether a chat goes
// on by itself after a usage limit (AutoResume.swift). Split from General 2026-12-20, when compaction got its settings
// (his word: each person chooses; until then only `ambo-cli idle-compact` did).
import AppKit

private enum Text {
    static let sendWith = "Send with:"
    // nosemgrep (the name of a settings key, not a secret)
    static let returnKey = "Return"
    static let commandReturn = "⌘Return"
    static let returnNote = "Shift-Return starts a new line."
    static let commandReturnNote = "Return and Shift-Return start a new line."
    // As Codex names it.
    static let followUp = "Follow-up behavior:"
    static let steer = "Steer"
    static let queue = "Queue"
    static let steerNote = "A message sent while a reply runs goes into it at once and can change its direction. Antigravity stops what it is doing for it."
    static let queueNote = "A message sent while a reply runs waits above the composer and is sent when the reply ends."
    static let keepDeleted = "Keep deleted chats:"
    static let keepNote = "Then they’re permanently deleted from this Mac."
    static let keepForeverNote = "They stay in Recently Deleted until you delete them there."
    static let shorterTitle = "Are you sure you want to permanently delete these %d chats?"
    static let shorterOne = "Are you sure you want to permanently delete 1 chat?"
    static let shorterNote = "They have been in Recently Deleted for longer. You can’t undo this action."
    static let shorterOneNote = "It has been in Recently Deleted for longer. You can’t undo this action."
    static let long = "Compact long chats:"
    static let idle = "Compact idle chats:"
    static let limits = "Usage limits:"
    static let goOn = "Continue chats after a limit resets"
}

extension Compaction {
    /// The environment variable goes to a process as it starts: those at rest end, and the next message starts anew.
    @MainActor static func set(_ m: LongMode) {
        guard m != .current else { return }
        // nosemgrep (a setting of the app, not sensitive data)
        UserDefaults.standard.set(m.rawValue, forKey: LongMode.key)
        Chats.shared.endIdleEngines(.claude)
        Chats.shared.compactionChanged()
    }
    @MainActor static func set(_ m: IdleMode) {
        IdleMode.current = m
        Chats.shared.compactionChanged()
    }
}

extension Compaction.LongMode {
    var title: String {
        switch self { case .automatic: "Automatically"; case .ask: "Offer"; case .never: "Never" }
    }
    var note: String {
        switch self {
        case .automatic: "Claude Code and Antigravity summarize a chat when its context is nearly full."
        case .ask: "Compact is offered under the chat as its context fills. Nearly full, it is compacted anyway."
        case .never: "A Claude chat with a full context can’t go on. Antigravity still compacts one nearly full."
        }
    }
}
extension Compaction.IdleMode {
    var title: String {
        switch self { case .expire: "After an Hour"; case .comeBack: "With the Next Message"; case .never: "Never" }
    }
    static let note = "Claude chats of 200,000 tokens or more: after an hour the prompt cache is gone, and the next message re-reads them whole."
}

@MainActor final class ChatsSettings: NSViewController, SettingsPane {
    static let paneTitle = "Chats"
    private let send = NSPopUpButton(), follow = NSPopUpButton(), keep = NSPopUpButton(), long = NSPopUpButton(), idle = NSPopUpButton()
    private let goOn = NSButton(checkboxWithTitle: Text.goOn, target: nil, action: nil)
    private let sendNote = ChatsSettings.note(), followNote = ChatsSettings.note(), keepNote = ChatsSettings.note(),
                longNote = ChatsSettings.note(), idleNote = ChatsSettings.note()
    /// Set elsewhere (`ambo-cli`): the open pane follows. On the main queue: defaults written on another thread post there.
    private var observer: NSObjectProtocol?
    isolated deinit { observer.map(NotificationCenter.default.removeObserver) }

    private static func note() -> NSTextField {
        let n = NSTextField(wrappingLabelWithString: "")
        n.textColor = .secondaryLabelColor
        n.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        return n
    }

    override func loadView() {
        func fill(_ p: NSPopUpButton, _ items: [(String, Any)], _ action: Selector) {
            for (title, value) in items { p.addItem(withTitle: title); p.lastItem?.representedObject = value }
            p.target = self
            p.action = action
        }
        fill(send, [(Text.returnKey, SendKey.returnKey.rawValue), (Text.commandReturn, SendKey.commandReturn.rawValue)], #selector(sendChosen))
        fill(follow, [(Text.steer, FollowUp.steer.rawValue), (Text.queue, FollowUp.queue.rawValue)], #selector(followChosen))
        fill(keep, KeepDeleted.allCases.map { ($0.title, $0.rawValue) }, #selector(keepChosen))
        fill(long, Compaction.LongMode.allCases.map { ($0.title, $0.rawValue) }, #selector(longChosen))
        fill(idle, Compaction.IdleMode.allCases.map { ($0.title, $0.rawValue) }, #selector(idleChosen))
        goOn.target = self
        goOn.action = #selector(goOnChosen)
        let v = NSView()
        // The measures of General: the controls' edge 50 pt left of the middle, 18 between the settings, 6 to a note.
        v.widthAnchor.constraint(equalToConstant: 460).isActive = true
        var above: NSView?
        let rows: [(String, NSControl, NSTextField?)] = [
            (Text.sendWith, send, sendNote), (Text.followUp, follow, followNote), (Text.keepDeleted, keep, keepNote),
            (Text.long, long, longNote), (Text.idle, idle, idleNote), (Text.limits, goOn, nil)]
        for (title, control, note) in rows {
            let label = NSTextField(labelWithString: title)
            label.alignment = .right
            control.setAccessibilityTitleUIElement(label)
            for s in [label, control, note].compactMap({ $0 }) { s.translatesAutoresizingMaskIntoConstraints = false; v.addSubview(s) }
            NSLayoutConstraint.activate([
                control.topAnchor.constraint(equalTo: above?.bottomAnchor ?? v.topAnchor, constant: above == nil ? 20 : 18),
                control.leadingAnchor.constraint(equalTo: v.centerXAnchor, constant: control === goOn ? -48 : -50),
                label.trailingAnchor.constraint(equalTo: v.centerXAnchor, constant: -58),
                label.firstBaselineAnchor.constraint(equalTo: control.firstBaselineAnchor),
            ])
            above = note ?? control
            guard let note else { continue }
            NSLayoutConstraint.activate([
                note.topAnchor.constraint(equalTo: control.bottomAnchor, constant: 6),
                note.leadingAnchor.constraint(equalTo: v.centerXAnchor, constant: -47),
                note.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -20),
            ])
        }
        above?.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -20).isActive = true
        view = v
        reload()
        observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.view.window?.isVisible == true { self?.reload() } }
        }
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        reload()
    }

    func reload() {
        func pick(_ p: NSPopUpButton, _ value: Any) { p.selectItem(at: p.indexOfItem(withRepresentedObject: value)) }
        pick(send, SendKey.current.rawValue)
        sendNote.stringValue = SendKey.current == .returnKey ? Text.returnNote : Text.commandReturnNote
        pick(follow, FollowUp.current.rawValue)
        followNote.stringValue = FollowUp.current == .steer ? Text.steerNote : Text.queueNote
        pick(keep, KeepDeleted.current.rawValue)
        keepNote.stringValue = KeepDeleted.current == .forever ? Text.keepForeverNote : Text.keepNote
        pick(long, Compaction.LongMode.current.rawValue)
        longNote.stringValue = Compaction.LongMode.current.note
        pick(idle, Compaction.IdleMode.current.rawValue)
        idleNote.stringValue = Compaction.IdleMode.note
        goOn.state = AutoResume.on ? .on : .off
        (parent as? SettingsTabs)?.fitWindow()
    }

    private func word(_ p: NSPopUpButton) -> String { p.selectedItem?.representedObject as? String ?? "" }

    @objc private func sendChosen() { SendKey(rawValue: word(send)).map { SendKey.current = $0 }; reload() }
    /// Applies to the next message sent; what is queued already stays queued.
    @objc private func followChosen() { FollowUp(rawValue: word(follow)).map { FollowUp.current = $0 }; reload() }
    @objc private func longChosen() { Compaction.LongMode(rawValue: word(long)).map(Compaction.set); reload() }
    @objc private func idleChosen() { Compaction.IdleMode(rawValue: word(idle)).map(Compaction.set); reload() }
    @objc private func goOnChosen() { AutoResume.on = goOn.state == .on }

    /// A shorter time that would delete chats at once asks first, as Messages does for its «Keep messages».
    @objc private func keepChosen() {
        guard let k = (keep.selectedItem?.representedObject as? Int).flatMap(KeepDeleted.init(rawValue:)) else { return }
        let n = Chats.shared.due(k).count
        guard n > 0, let w = view.window else { KeepDeleted.set(k); reload(); return }
        reload()   // the old choice stands until the answer
        ChatOps.ask(n == 1 ? Text.shorterOne : String(format: Text.shorterTitle, n), n == 1 ? Text.shorterOneNote : Text.shorterNote, in: w) { [weak self] in
            KeepDeleted.set(k)
            self?.reload()
        }
    }
}
