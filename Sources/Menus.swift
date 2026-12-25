// The menu bar and the text fields' context menu. Menus: Apple's names and keys, only what this app does (Siri AI's
// Conversation menu is the model for Chat). Banned everywhere : Writing Tools, AutoFill, Dictation,
// Emoji & Symbols, Spelling and Grammar, Substitutions, Speech, Services. AppKit inserts some of these into the Edit
// menu by itself; they are turned off at the source where a switch exists and taken out when the menu opens otherwise.
import AppKit

private enum Text {
    static let app = "Ambo"
    static let about = "About Ambo"
    static let checkForUpdates = "Check for Updates…"
    static let settings = "Settings…"
    static let hide = "Hide Ambo"
    static let hideOthers = "Hide Others"
    static let showAll = "Show All"
    static let quit = "Quit Ambo"
    static let file = "File"
    static let newChat = "New Chat"
    static let openInNewWindow = "Open in New Window"
    static let close = "Close"
    static let edit = "Edit"
    static let undo = "Undo"
    static let redo = "Redo"
    static let cut = "Cut"
    static let copy = "Copy"
    static let paste = "Paste"
    static let selectAll = "Select All"
    static let find = "Find"
    static let findEllipsis = "Find…"
    static let findNext = "Find Next"
    static let findPrevious = "Find Previous"
    static let useSelection = "Use Selection for Find"
    static let searchChats = "Search Chats"
    static let view = "View"
    static let toggleSidebar = "Hide Sidebar"
    static let bigger = "Make Text Bigger"
    static let smaller = "Make Text Smaller"
    static let normal = "Make Text Normal Size"
    static let expandAll = "Expand All"
    static let collapseAll = "Collapse All"
    static let chat = "Chat"
    static let rename = "Rename"
    // nosemgrep (interface text, not a secret)
    static let pin = "Pin"
    static let recover = "Recover"
    static let recentlyDeleted = "Recently Deleted"
    static let attach = "Attach File…"
    static let send = "Send"
    static let stop = "Stop"
    static let window = "Window"
    static let help = "Help"
    static let minimize = "Minimize"
    static let zoom = "Zoom"
    static let front = "Bring All to Front"
    static let previousChat = "Go to Previous Chat"
    static let nextChat = "Go to Next Chat"
    static let usage = "Usage"
}

/// The actions the menus send down the responder chain; panes and windows implement them.
@MainActor @objc protocol ChatActions {
    @objc optional func newChat(_ sender: Any?)
    @objc optional func searchChats(_ sender: Any?)
    @objc optional func openChatInNewWindow(_ sender: Any?)
    @objc optional func renameChat(_ sender: Any?)
    @objc optional func toggleReadChat(_ sender: Any?)
    @objc optional func togglePinChat(_ sender: Any?)
    @objc optional func recoverChat(_ sender: Any?)
    @objc optional func deleteChat(_ sender: Any?)
    @objc optional func toggleRecentlyDeleted(_ sender: Any?)
    @objc optional func attachFile(_ sender: Any?)
    @objc optional func sendMessage(_ sender: Any?)
    @objc optional func stopChat(_ sender: Any?)
    @objc optional func makeTextBigger(_ sender: Any?)
    @objc optional func makeTextSmaller(_ sender: Any?)
    @objc optional func makeTextNormalSize(_ sender: Any?)
    @objc optional func toggleShowWork(_ sender: Any?)
    @objc optional func showSettings(_ sender: Any?)   // the app delegate's
    @objc optional func selectPreviousChat(_ sender: Any?)
    @objc optional func selectNextChat(_ sender: Any?)
    @objc optional func copyChat(_ sender: Any?)
    @objc optional func copyChatWithoutWork(_ sender: Any?)
    @objc optional func showUsage(_ sender: Any?)
}

/// The two copies' names, in the Chat menu and the bar's «…» menu (ChatOptions.swift says why these words).
enum CopyWords {
    static let copyWithSteps = "Copy Chat with Steps"
    static let copyChat = "Copy Chat"
    static let delete = "Delete"
}

@MainActor enum Menus {
    /// Delete into Recently Deleted happens at once; the one there asks, so it has the dots.
    static let delete = "Delete", erase = "Delete…"
    static func install() {
        // AppKit's own additions to the Edit menu, off at the source (Dictation, Emoji & Symbols).
        UserDefaults.standard.register(defaults: ["NSDisabledDictationMenuItem": true, "NSDisabledCharacterPaletteMenuItem": true])
        NSWindow.allowsAutomaticWindowTabbing = false
        let main = NSMenu()

        func item(_ title: String, _ action: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command, tag: Int = 0) -> NSMenuItem {
            let it = NSMenuItem(title: title, action: action, keyEquivalent: key)
            it.keyEquivalentModifierMask = key.isEmpty ? [] : mods
            it.tag = tag
            return it
        }
        func top(_ m: NSMenu) {
            m.automaticallyInsertsWritingToolsItems = false
            let it = NSMenuItem(title: m.title, action: nil, keyEquivalent: "")
            it.submenu = m
            main.addItem(it)
        }

        let app = NSMenu(title: Text.app)
        app.addItem(item(Text.about, #selector(NSApplication.orderFrontStandardAboutPanel(_:))))
        // Under About, as in the family's windowed apps (Merum, Grids, TTS) and Sparkle's own sample; greyed out in a copy
        // that does not update itself (a test copy, a build without a feed: Updates.swift, `active`).
        let updates = item(Text.checkForUpdates, #selector(Updates.check(_:)))
        updates.target = Updates.shared
        app.addItem(updates)
        app.addItem(.separator())
        app.addItem(item(Text.settings, #selector(ChatActions.showSettings(_:)), ","))
        app.addItem(.separator())
        app.addItem(item(Text.hide, #selector(NSApplication.hide(_:)), "h"))
        app.addItem(item(Text.hideOthers, #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]))
        app.addItem(item(Text.showAll, #selector(NSApplication.unhideAllApplications(_:))))
        app.addItem(.separator())
        app.addItem(item(Text.quit, #selector(NSApplication.terminate(_:)), "q"))
        top(app)

        let file = NSMenu(title: Text.file)
        file.addItem(item(Text.newChat, #selector(ChatActions.newChat(_:)), "n"))
        file.addItem(item(Text.openInNewWindow, #selector(ChatActions.openChatInNewWindow(_:))))
        file.addItem(.separator())
        file.addItem(item(Text.close, #selector(NSWindow.performClose(_:)), "w"))
        top(file)

        let edit = NSMenu(title: Text.edit)
        edit.addItem(item(Text.undo, Selector(("undo:")), "z"))
        edit.addItem(item(Text.redo, Selector(("redo:")), "z", [.command, .shift]))
        edit.addItem(.separator())
        edit.addItem(item(Text.cut, #selector(NSText.cut(_:)), "x"))
        edit.addItem(item(Text.copy, #selector(NSText.copy(_:)), "c"))
        edit.addItem(item(Text.paste, #selector(NSText.paste(_:)), "v"))
        edit.addItem(item(Text.selectAll, #selector(NSText.selectAll(_:)), "a"))
        edit.addItem(.separator())
        let find = #selector(NSTextView.performFindPanelAction(_:))
        let findMenu = NSMenu(title: Text.find)
        findMenu.addItem(item(Text.findEllipsis, find, "f", tag: NSTextFinder.Action.showFindInterface.rawValue))
        findMenu.addItem(item(Text.findNext, find, "g", tag: NSTextFinder.Action.nextMatch.rawValue))
        findMenu.addItem(item(Text.findPrevious, find, "g", [.command, .shift], tag: NSTextFinder.Action.previousMatch.rawValue))
        findMenu.addItem(item(Text.useSelection, find, "e", tag: NSTextFinder.Action.setSearchString.rawValue))
        findMenu.addItem(.separator())
        findMenu.addItem(item(Text.searchChats, #selector(ChatActions.searchChats(_:)), "f", [.command, .option]))
        let findItem = NSMenuItem(title: Text.find, action: nil, keyEquivalent: "")
        findItem.submenu = findMenu
        edit.addItem(findItem)
        edit.delegate = EditMenuCleaner.shared
        top(edit)

        let view = NSMenu(title: Text.view)
        view.addItem(item(Text.toggleSidebar, #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .control]))
        view.addItem(.separator())
        // The text size is the app's, not a pane's: aimed at the app delegate, so the keys work wherever the focus is
        // (aimed down the responder chain they reached only a chat pane, and with the focus in the chat list or its
        // search field ⌘+ ⌘− ⌘0 did nothing). ⌘+ also answers to ⌘= and the keypad's +, as in Safari.
        for (title, action, key) in [(Text.bigger, #selector(ChatActions.makeTextBigger(_:)), "+"),
                                     (Text.smaller, #selector(ChatActions.makeTextSmaller(_:)), "-"),
                                     (Text.normal, #selector(ChatActions.makeTextNormalSize(_:)), "0")] {
            let it = item(title, action, key)
            it.target = NSApp.delegate
            view.addItem(it)
        }
        view.addItem(.separator())
        // Every thinking piece and tool step of every turn shown, or, when anything is open (all of it, or steps opened
        // one by one), all back to the one-line summaries; the title says which (set when the menu opens).
        view.addItem(item(showWorkTitle(open: false), #selector(ChatActions.toggleShowWork(_:)), ""))
        view.addItem(item(Text.recentlyDeleted, #selector(ChatActions.toggleRecentlyDeleted(_:))))
        view.addItem(.separator())
        // Enter Full Screen (🌐F) is added here by AppKit itself, as in every app's View menu.
        top(view)

        let chat = NSMenu(title: Text.chat)
        // Keys: Rename ⌥⌘R and Pin ⌥⌘P as ChatGPT and Claude Desktop have them.
        chat.addItem(item(Text.rename, #selector(ChatActions.renameChat(_:)), "r", [.command, .option]))
        // Mail's Mark as Unread / Mark as Read with its key, ⇧⌘U; the title follows the open chat (WindowPane).
        chat.addItem(item(readTitle(anyUnread: false), #selector(ChatActions.toggleReadChat(_:)), "u", [.command, .shift]))
        chat.addItem(item(Text.pin, #selector(ChatActions.togglePinChat(_:)), "p", [.command, .option]))
        chat.addItem(.separator())
        // The menu bar holds every command (HIG «The menu bar»): the two copies the bar's «…» menu has, by their names.
        chat.addItem(item(CopyWords.copyChat, #selector(ChatActions.copyChatWithoutWork(_:))))
        chat.addItem(item(CopyWords.copyWithSteps, #selector(ChatActions.copyChat(_:))))
        chat.addItem(.separator())
        // Siri's Conversation menu holds Open in New Window too; File keeps it as well (Mail and Notes put it there).
        chat.addItem(item(Text.openInNewWindow, #selector(ChatActions.openChatInNewWindow(_:))))
        chat.addItem(item(Text.attach, #selector(ChatActions.attachFile(_:)), "a", [.command, .shift]))
        // ⌘Return sends under either Send with; as a menu's key it does so from the transcript and the chat list too, not only
        // from the text (2026-12-25). Off (WindowPane, validateMenuItem), the key goes on to whatever has the keyboard.
        chat.addItem(item(Text.send, #selector(ChatActions.sendMessage(_:)), "\r"))
        chat.addItem(item(Text.stop, #selector(ChatActions.stopChat(_:)), "."))
        chat.addItem(.separator())
        chat.addItem(item(Text.recover, #selector(ChatActions.recoverChat(_:))))
        chat.addItem(item(delete, #selector(ChatActions.deleteChat(_:)), "\u{8}"))
        top(chat)

        let window = NSMenu(title: Text.window)
        window.addItem(item(Text.minimize, #selector(NSWindow.performMiniaturize(_:)), "m"))
        window.addItem(item(Text.zoom, #selector(NSWindow.performZoom(_:))))
        window.addItem(.separator())
        // Messages' «Go to Previous / Next Conversation» with its keys, ⌃⇧⇥ and ⌃⇥ (Safari's for tabs): the list's
        // neighbour above or below, from the composer as from the list.
        window.addItem(item(Text.previousChat, #selector(ChatActions.selectPreviousChat(_:)), "\t", [.control, .shift]))
        window.addItem(item(Text.nextChat, #selector(ChatActions.selectNextChat(_:)), "\t", .control))
        window.addItem(.separator())
        // The window of tokens and dollars, until then only behind a click on the title's line (the menu bar holds every window).
        let usage = item(Text.usage, #selector(ChatActions.showUsage(_:)))
        usage.target = NSApp.delegate
        window.addItem(usage)
        window.addItem(.separator())
        window.addItem(item(Text.front, #selector(NSApplication.arrangeInFront(_:))))
        top(window)

        // Every Mac app's last menu: its search field (AppKit adds it to the menu set as helpMenu) finds any command by
        // name, the way a mouse user finds one the user forgot. No help book yet, so nothing else in it.
        let help = NSMenu(title: Text.help)
        top(help)

        NSApp.mainMenu = main
        NSApp.windowsMenu = window
        NSApp.helpMenu = help
    }

    // MARK: titles that follow the chat

    /// The item's title: Collapse All while any work is open (TranscriptView.anyWorkOpen), Expand All otherwise.
    static func showWorkTitle(open: Bool) -> String { open ? Text.collapseAll : Text.expandAll }
    static func pinTitle(_ pinned: Bool) -> String { pinned ? "Unpin" : Text.pin }
    /// Mail's words (Mail.app, Localizable.loctable: MarkReadMenuItem, MarkUnreadMenuItem; checked on macOS
    /// 27): Mark as Read while any of the chats is unread, as Mail decides.
    static func readTitle(anyUnread: Bool) -> String { anyUnread ? "Mark as Read" : "Mark as Unread" }
}

/// Takes out of the Edit menu, each time it opens, what AppKit adds by itself and no switch turns off (AutoFill,
/// Writing Tools, Dictation, Emoji & Symbols).
@MainActor final class EditMenuCleaner: NSObject, NSMenuDelegate {
    static let shared = EditMenuCleaner()
    private static let banned: Set<String> = ["orderFrontCharacterPalette:", "startDictation:", "showWritingTools:",
                                               "_handleInsertFromContactsCommand:", "_handleInsertFromPasswordsCommand:"]
    func menuNeedsUpdate(_ menu: NSMenu) { Self.clean(menu) }

    static func clean(_ menu: NSMenu) {
        for it in menu.items.reversed() {
            let action = it.action.map(NSStringFromSelector) ?? ""
            let sub = it.submenu?.items.compactMap { $0.action.map(NSStringFromSelector) } ?? []
            if banned.contains(action) || action.contains("AutoFill") || action.contains("WritingTools")
                || sub.contains(where: { $0.contains("AutoFill") || $0.contains("WritingTools") || $0.contains("Contacts") || $0.contains("Passwords") }) {
                menu.removeItem(it)
            }
        }
        // No separator left at the end or doubled.
        while let last = menu.items.last, last.isSeparatorItem { menu.removeItem(last) }
        var prevSep = false
        for it in menu.items {
            if it.isSeparatorItem, prevSep { menu.removeItem(it) } else { prevSep = it.isSeparatorItem }
        }
    }
}

/// The context menu of every editable text (the composer, the search field, the rename field): Cut, Copy, Paste and
/// Select All, each only when it applies; nothing else.
@MainActor enum TextMenu {
    static func minimal(for t: NSTextView, canPaste: Bool) -> NSMenu? {
        let m = NSMenu()
        m.allowsContextMenuPlugIns = false
        m.automaticallyInsertsWritingToolsItems = false
        let sel = t.selectedRange().length > 0
        if t.isEditable, sel { m.addItem(NSMenuItem(title: Text.cut, action: #selector(NSText.cut(_:)), keyEquivalent: "")) }
        if sel { m.addItem(NSMenuItem(title: Text.copy, action: #selector(NSText.copy(_:)), keyEquivalent: "")) }
        if t.isEditable, canPaste { m.addItem(NSMenuItem(title: Text.paste, action: #selector(NSText.paste(_:)), keyEquivalent: "")) }
        if !t.string.isEmpty, t.selectedRange().length < (t.string as NSString).length {
            m.addItem(NSMenuItem(title: Text.selectAll, action: #selector(NSText.selectAll(_:)), keyEquivalent: ""))
        }
        for it in m.items { it.target = t }
        return m.items.isEmpty ? nil : m
    }

    /// The pasteboard holds something a paste would put in (text, files or an image).
    static var pasteboardHasContent: Bool {
        let pb = NSPasteboard.general
        return pb.availableType(from: [.string, .fileURL, .png, .tiff] + Intake.whole.map(\.type)) != nil
    }

    /// Spelling, grammar, substitutions, Writing Tools and the rest off for one text view.
    static func strip(_ t: NSTextView) {
        t.writingToolsBehavior = .none
        t.isContinuousSpellCheckingEnabled = false
        t.isGrammarCheckingEnabled = false
        t.isAutomaticSpellingCorrectionEnabled = false
        t.isAutomaticQuoteSubstitutionEnabled = false
        t.isAutomaticDashSubstitutionEnabled = false
        t.isAutomaticTextReplacementEnabled = false
        t.isAutomaticLinkDetectionEnabled = false
        t.isAutomaticDataDetectionEnabled = false
        t.isAutomaticTextCompletionEnabled = false
        t.smartInsertDeleteEnabled = false
        t.inlinePredictionType = .no
    }
}

/// The window's field editor (search field, rename field): AppKit's own, with the minimal menu and nothing banned.
final class PlainFieldEditor: NSTextView {
    static func make() -> PlainFieldEditor {
        let f = PlainFieldEditor(frame: .zero)
        f.isFieldEditor = true
        TextMenu.strip(f)
        return f
    }
    override func menu(for event: NSEvent) -> NSMenu? { TextMenu.minimal(for: self, canPaste: TextMenu.pasteboardHasContent) }
    override func paste(_ sender: Any?) { pasteAsPlainText(sender) }
}
