// Edit ▸ Undo and Redo for what is done to chats, as Mail, Notes and Finder undo theirs: Pin, Unpin,
// Rename, Mark as Read / Unread (Unread.swift) and Delete, for one chat or every chat selected (every action undoes). The steps live on the window's own undo manager, the one the composer's typing
// uses too, so ⌘Z takes back whatever was done last in that window, a chat action or a word typed, wherever the focus
// is. A chat action first closes the composer's running typing step (breakUndoCoalescing), so the two never merge into one step. A deleted chat
// waits in Recently Deleted, where its undo finds it; erased for good there, its undo does nothing. A
// chat that was open in the window when the action took it away comes back open. Actions from `ambo-cli` and the
// model's own title are not the user's clicks and register nothing.
import AppKit

private enum Text {
    // nosemgrep (interface text, not a secret)
    static let pin = "Pin Chat", pins = "Pin Chats"
    // nosemgrep (interface text, not a secret)
    static let unpin = "Unpin Chat", unpins = "Unpin Chats"
    static let rename = "Rename Chat"
    static let delete = "Delete Chat", deletes = "Delete Chats"
    static let recover = "Recover Chat", recovers = "Recover Chats"
}

/// The target every chat step is registered with: NSUndoManager keeps its targets unretained, so it must outlive them.
@MainActor final class ChatUndo: NSObject {
    static let shared = ChatUndo()

    /// What an action may change on a chat; undo and redo put back only the fields the action changed.
    struct Marks: Equatable {
        var pinned: Bool, title: String, unread: Bool
        /// The title's owner with it: a Rename undone gives the app back a title it made (Rename sets autoTitle to "").
        var autoTitle: String?
        init(_ c: Chat) { pinned = c.pinned; title = c.title; unread = c.isUnread; autoTitle = c.autoTitle }
        func apply(to c: inout Chat, changed: Marks) {
            if pinned != changed.pinned { c.pinned = pinned }
            if title != changed.title { c.title = title; c.autoTitle = autoTitle }
            if unread != changed.unread { c.unread = unread ? true : nil }
        }
    }

    static func pinName(_ pinned: Bool, count: Int) -> String {
        pinned ? (count > 1 ? Text.pins : Text.pin) : (count > 1 ? Text.unpins : Text.unpin)
    }

    /// The undo manager a chat action in this window goes to: the window's own; a chat's own window (which closes when
    /// its chat is deleted) hands its steps to the main window, so a Delete there can still be taken back.
    static func manager(for window: NSWindow?, deleting: Bool = false) -> UndoManager? {
        guard let window else { return nil }
        if deleting, window.windowController is StandaloneWindowController, let main = (NSApp.delegate as? AppDelegate)?.main?.window {
            return main.undoManager
        }
        return window.undoManager
    }

    /// The chat open in that window, so an undo that brings it back opens it again.
    static func openChat(in window: NSWindow?) -> UUID? {
        (window?.windowController as? MainWindowController)?.pane.chatID
    }

    /// Closes the running typing step of whatever text view has the focus, so a chat step stands on its own.
    static func breakTyping(in window: NSWindow?) {
        (window?.firstResponder as? NSTextView)?.breakUndoCoalescing()
    }

    /// Changes the chats and registers one step that changes them back.
    static func change(_ ids: [UUID], name: String, in window: NSWindow?, _ body: (inout Chat) -> Void) {
        let before = marks(ids)
        for id in ids { Store.shared.update(id, body) }
        let after = marks(ids)
        let changed = before.filter { after[$0.key] != $0.value }
        guard !changed.isEmpty, let um = manager(for: window) else { return }
        breakTyping(in: window)
        register(um, name: name, from: after.filter { changed[$0.key] != nil }, to: changed)
    }

    private static func marks(_ ids: [UUID]) -> [UUID: Marks] {
        var m: [UUID: Marks] = [:]
        for id in ids { if let c = Store.shared.chat(id) { m[id] = Marks(c) } }
        return m
    }

    /// One step from `current` back to `target`; performing it registers the step the other way (redo).
    private static func register(_ um: UndoManager, name: String, from current: [UUID: Marks], to target: [UUID: Marks]) {
        um.registerUndo(withTarget: shared) { _ in
            MainActor.assumeIsolated {
                for (id, t) in target {
                    guard let now = current[id] else { continue }
                    Store.shared.update(id) { t.apply(to: &$0, changed: now) }
                }
                register(um, name: name, from: target, to: current)
            }
        }
        um.setActionName(name)
    }

    // MARK: delete

    /// Puts the chats into Recently Deleted, one step of Undo. A new chat with nothing in it is not worth a step: there is
    /// nothing to bring back.
    static func delete(_ ids: [UUID], in window: NSWindow?) {
        if let mw = window?.windowController as? MainWindowController, let open = mw.pane.chatID, ids.contains(open) {
            mw.pane.saveDraftNow()
        }
        let open = openChat(in: window).flatMap { ids.contains($0) ? $0 : nil }
        // What sleeping takes off a chat, put back by the undo: the unread mark, the continue armed for a limit's reset.
        let was = ids.compactMap { Store.shared.chats[$0] }.map { ($0.id, $0.unread, $0.autoResume) }
        let kept = ids.compactMap { Store.shared.chats[$0] }.filter { !$0.messages.isEmpty || $0.isKeptDraft }.map(\.id)
        ids.forEach(Chats.shared.delete)
        step(kept, name: kept.count > 1 ? Text.deletes : Text.delete, in: window) {
            // One written to meanwhile is back by itself, with an answer of its own.
            let back = kept.filter { Store.shared.deleted[$0] != nil }
            back.forEach(Chats.shared.recover)
            for (id, unread, resume) in was where back.contains(id) { Store.shared.update(id) { $0.unread = unread; $0.autoResume = resume } }
            if let open { reopenChat(open, in: window) }
        } redo: { sleepIdle(kept) }
    }

    /// Brings the chats back from Recently Deleted, one step of Undo.
    static func recover(_ ids: [UUID], in window: NSWindow?) {
        let ids = ids.filter { Store.shared.deleted[$0] != nil }
        ids.forEach(Chats.shared.recover)
        step(ids, name: ids.count > 1 ? Text.recovers : Text.recover, in: window) { sleepIdle(ids) }
            redo: { ids.forEach(Chats.shared.recover) }
    }

    /// ⌘Z and ⇧⌘Z ask nothing, so they never cut work: a chat written to since stays in the list.
    private static func sleepIdle(_ ids: [UUID]) { ids.filter { !Chats.shared.isWorking($0) }.forEach(Chats.shared.delete) }

    /// One step done already: `undo` takes it back, `redo` does it again, as often as asked.
    private static func step(_ ids: [UUID], name: String, in window: NSWindow?, undo: @escaping @MainActor () -> Void,
                             redo: @escaping @MainActor () -> Void) {
        guard !ids.isEmpty, let um = manager(for: window, deleting: true) else { return }
        breakTyping(in: window)
        flip(um, name: name, now: undo, then: redo)
    }

    private static func flip(_ um: UndoManager, name: String, now: @escaping @MainActor () -> Void, then: @escaping @MainActor () -> Void) {
        um.registerUndo(withTarget: shared) { _ in
            MainActor.assumeIsolated {
                now()
                flip(um, name: name, now: then, then: now)
            }
        }
        um.setActionName(name)
    }

    // MARK: rename

    static func rename(_ id: UUID, to name: String, in window: NSWindow?) {
        change([id], name: Text.rename, in: window) { $0.title = name; $0.autoTitle = "" }
    }

    private static func reopenChat(_ id: UUID, in window: NSWindow?) {
        guard Store.shared.chat(id) != nil else { return }
        let mw = (window?.windowController as? MainWindowController) ?? (NSApp.delegate as? AppDelegate)?.main
        mw?.open(id)
    }
}
