import AppKit

// ⌘Z / ⇧⌘Z in the composer in Notes' and TextEdit's steps (pasting a text, typing a dot and pressing
// ⌘Z took the whole text). Real key events through the window, the run loop turned between them so the window's undo
// manager closes its groups as it does between keystrokes, and the real Edit ▸ Undo action (undo: down the
// responder chain from the composer). Typing is one step per run of keys, a paste its own step, a quote its own step,
// files from a paste or a drop their own step; another chat's draft and a sent message drop the text's steps and keep
// the window's chat steps (ChatUndo.swift).
extension Harness {
    private func spin(_ s: Double = 0.03) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }

    /// One key as the keyboard delivers it: through the event queue, then the window.
    private func key(_ c: String, code: UInt16 = 0) {
        guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: window.windowNumber, context: nil, characters: c,
                                       charactersIgnoringModifiers: c, isARepeat: false, keyCode: code) else { return }
        NSApp.postEvent(e, atStart: false)
        if let got = NSApp.nextEvent(matching: .keyDown, until: Date().addingTimeInterval(1), inMode: .default, dequeue: true) {
            window.sendEvent(got)
        }
        spin(0.005)
    }

    private func typeKeys(_ s: String) {
        for c in s { key(String(c), code: c == "." ? 47 : 0) }
        spin()
    }

    /// Edit ▸ Undo / Redo as the menu sends it: to the first responder, up the chain to whoever answers.
    private func menu(_ action: String) {
        _ = window.firstResponder?.tryToPerform(Selector((action + ":")), with: nil)
        spin()
    }

    /// The Edit menu's title for undo: or redo:, as the window sets it when the menu opens.
    private func title(_ action: String) -> String {
        let it = NSMenuItem(title: action == "undo" ? "Undo" : "Redo", action: Selector((action + ":")), keyEquivalent: "")
        var r: NSResponder? = window.firstResponder
        while let x = r, !x.responds(to: it.action) { r = x.nextResponder }
        _ = (r as? NSMenuItemValidation)?.validateMenuItem(it)
        return it.title
    }

    func checkUndo1212(pasteboard pb: NSPasteboard) {
        window.makeFirstResponder(tv)
        composer.draft = ComposerDraft()
        spin()

        // 1. His case: text pasted, a dot typed, ⌘Z takes the dot, ⌘Z the paste, ⌘Z the typing; ⇧⌘Z back in order.
        typeKeys("Hello ")
        pb.clearContents()
        pb.setString("a pasted paragraph of text", forType: .string)
        tv.paste(nil)
        spin()
        typeKeys(".")
        check("undo: after paste and a dot", tv.string, "Hello a pasted paragraph of text.")
        check("undo: menu says Undo Typing", title("undo"), "Undo Typing")
        menu("undo")
        check("undo 1 takes the dot alone", tv.string, "Hello a pasted paragraph of text")
        check("undo: menu now says Undo Paste", title("undo"), "Undo Paste")
        menu("undo")
        check("undo 2 takes the paste", tv.string, "Hello ")
        menu("undo")
        check("undo 3 takes the typing", tv.string, "")
        menu("redo")
        check("redo 1 types again", tv.string, "Hello ")
        check("redo: menu says Redo Paste", title("redo"), "Redo Paste")
        menu("redo")
        check("redo 2 pastes again", tv.string, "Hello a pasted paragraph of text")
        menu("redo")
        check("redo 3 the dot", tv.string, "Hello a pasted paragraph of text.")

        // 2. A quote is its own step between typing.
        composer.draft = ComposerDraft()
        spin()
        typeKeys("abc ")
        composer.insertQuote("quoted line")
        spin()
        typeKeys("d")
        check("quote: one token", tokens, 1)
        menu("undo")
        check("quote: undo takes the typing after it", tv.string.hasSuffix("d"), false)
        check("quote: the token still there", tokens, 1)
        check("quote: menu says Undo Quote", title("undo"), "Undo Quote")
        menu("undo")
        check("quote: undo takes the token", tokens, 0)
        check("quote: the typing before it stays", tv.string, "abc ")

        // 3. Files pasted are a step; a chip's × is a step; both come back with redo / undo.
        composer.draft = ComposerDraft()
        spin()
        let file = "/System/Library/CoreServices/Finder.app"
        typeKeys("look ")
        pb.clearContents()
        pb.writeObjects([URL(fileURLWithPath: file) as NSURL])
        tv.paste(nil)
        spin()
        check("files: pasted as a chip", chipsBar?.chips.count ?? 0, 1)
        check("files: menu says Undo Paste", title("undo"), "Undo Paste")
        menu("undo")
        check("files: undo takes the chip", chipsBar?.chips.count ?? 0, 0)
        check("files: the text stays", tv.string, "look ")
        menu("redo")
        check("files: redo brings the chip", chipsBar?.paths ?? [], [file])
        chipsBar?.chips.first?.perform(Selector(("remove")))
        spin()
        check("files: × removes the chip", chipsBar?.chips.count ?? 0, 0)
        check("files: menu says Undo Remove Attachment", title("undo"), "Undo Remove Attachment")
        menu("undo")
        check("files: undo of × brings it back", chipsBar?.paths ?? [], [file])
        composer.addFiles(["/System/Library/CoreServices/Dock.app"])
        spin()
        check("files: a drop is Undo Attach File", title("undo"), "Undo Attach File")
        menu("undo")
        check("files: undo of the drop", chipsBar?.paths ?? [], [file])

        // 4. Another chat's draft and a send drop the text's steps and keep the window's chat steps.
        composer.draft = ComposerDraft()
        spin()
        typeKeys("draft one")
        ChatStepStandIn.register(on: tv.undoManager, name: "Pin Chat")
        spin()
        typeKeys(" more")
        check("chat step: the newest step is the typing", title("undo"), "Undo Typing")
        composer.draft = ComposerDraft(text: "another chat's draft")
        spin()
        check("chat step: kept across a draft switch", title("undo"), "Undo Pin Chat")
        menu("undo")
        check("chat step: undone", ChatStepStandIn.undone, 1)
        check("chat step: the other draft untouched", tv.string, "another chat's draft")
        typeKeys("!")
        ChatStepStandIn.register(on: tv.undoManager, name: "Pin Chat")
        spin()
        typeKeys(" sent")
        _ = send()
        spin()
        check("send: the text's steps gone, the chat step kept", title("undo"), "Undo Pin Chat")
        composer.draft = ComposerDraft()
        tv.undoManager?.removeAllActions()
    }
}

/// A chat step as ChatUndo registers it: its own target, outside the composer.
@MainActor final class ChatStepStandIn: NSObject {
    static let shared = ChatStepStandIn()
    static var undone = 0
    static func register(on um: UndoManager?, name: String) {
        um?.registerUndo(withTarget: shared) { _ in MainActor.assumeIsolated { undone += 1 } }
        um?.setActionName(name)
    }
}
