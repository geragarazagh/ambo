// The bar's «…» menu, as Notes' View Options: the chat's rarer actions, out of sight until wanted.
// Copy Chat with Steps and Copy Chat first (ChatMarkdown.swift), then showing all the work or none, then what the Chat menu also has. Aimed at
// the chat's pane itself, so every item works wherever the focus is (the chat list, the search field).
import AppKit

private enum Text {
    static let options = "Chat Options"
    // Said as what is copied: «Copy Chat» is the messages and the final answers, «with Steps» adds the thinking and the tool
    // steps. Until 2026-12-19 «Conversation» and «Transcript», after Claude Code's own words: nobody could tell
    // which was which (his word), and both got pressed to be safe.
    static let copyWithSteps = CopyWords.copyWithSteps
    static let copyChat = CopyWords.copyChat
    static let recover = "Recover"
}


extension NSToolbarItem.Identifier {
    static let chatOptions = NSToolbarItem.Identifier("chatOptions")
}

@MainActor enum ChatOptions {
    static func item(_ pane: ChatPane) -> NSToolbarItem {
        let it = NSMenuToolbarItem(itemIdentifier: .chatOptions)
        it.image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: Text.options)
        it.label = Text.options
        it.toolTip = Text.options
        it.showsIndicator = false
        it.menu = menu(pane)
        return it
    }

    static func menu(_ pane: ChatPane) -> NSMenu {
        let m = NSMenu(title: Text.options)
        func add(_ title: String, _ action: Selector, _ key: String = "", _ mods: NSEvent.ModifierFlags = [.command]) {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            i.target = pane
            m.addItem(i)
        }
        add(Text.copyChat, #selector(ChatPane.copyChatWithoutWork(_:)))
        add(Text.copyWithSteps, #selector(ChatPane.copyChat(_:)))
        m.addItem(.separator())
        add(Menus.showWorkTitle(open: TranscriptView.anyWorkOpen), #selector(ChatPane.toggleShowWork(_:)))
        m.addItem(.separator())
        add(Menus.pinTitle(false), #selector(ChatPane.togglePinChat(_:)))
        m.addItem(.separator())
        add(Text.recover, #selector(ChatPane.recoverChat(_:)))
        add(Menus.delete, #selector(ChatPane.deleteChat(_:)))
        return m
    }
}
