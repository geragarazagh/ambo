import AppKit

// Dictation in the composer, with STT's messages given by hand: the button, the row while speaking, the words into the
// field or sent, and what the model gets. Pictures of every state: dictation-*.png.
extension Harness {
    func checkDictation() {
        let d = Dictation.shared
        check("no STT, no button", buttons(), ["Attach Files", "Send"])
        d.take(["is": "ready", "model": true])
        check("the microphone in Send's place", buttons(), ["Attach Files", "Dictate"])
        shoot("ready")
        type("Смотри")
        check("beside Send with something to send", buttons(), ["Attach Files", "Dictate", "Send"])
        shoot("typed")
        composer.setBusy(true); composer.draft = ComposerDraft()
        check("beside Stop while the model works", buttons(), ["Attach Files", "Dictate", "Stop"])
        shoot("busy")
        composer.setBusy(false)
        type("Смотри")

        d.front = { [composer] in composer }
        d.take(["is": "recording"])
        for i in 0..<150 { d.take(["is": "level", "level": abs(sin(Double(i) * 0.37) * sin(Double(i) * 0.06)) * 0.9]) }
        check("while speaking", buttons(), ["Cancel", "Done", "Send"])
        d.take(["is": "failed", "why": "busy"])
        check("a refused second start ends nothing", buttons(), ["Cancel", "Done", "Send"])
        shoot("recording")
        d.take(["is": "reading"])
        shoot("reading")
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))   // undo groups by event: the typing was an earlier one
        sent = nil
        d.take(["is": "text", "text": "всё чёртко, стильно.", "marked": "всё чёртко, {чётко} стильно."])
        check("the words after what was typed", tv.string, "Смотри всё чёртко, стильно.")
        check("not sent", sent == nil, true)
        check("one step of undo", { tv.undoManager?.undo(); return tv.string }(), "Смотри")
        tv.undoManager?.redo()
        check("edited, it goes as it stands", d.heard("Смотри всё чётко, стильно.", in: nil), nil as String?)
        check("nothing dictated in it", d.heard("Привет", in: nil), nil as String?)
        check("another chat's message is not marked", d.heard("Смотри всё чёртко, стильно.", in: UUID()), nil as String?)
        check("the model gets the marks", d.heard("Смотри всё чёртко, стильно.", in: nil) ?? "", "Смотри всё чёртко, {чётко} стильно.\n\n" + Dictation.legend)
        check("once", d.heard("всё чёртко, стильно.", in: nil), nil as String?)
        d.keep(text: "Да", marked: "{Да}", chat: nil)
        check("not inside a word", d.heard("Дата", in: nil), nil as String?)
        check("the last of two places", d.heard("Да, Да", in: nil) ?? "", "Да, {Да}\n\n" + Dictation.legend)

        composer.draft = ComposerDraft()
        d.take(["is": "recording"])
        press(keyCode: 36, [])   // Return: the end, and sent when the words come
        d.take(["is": "reading"])
        d.take(["is": "text", "text": "Сделай.", "marked": "Сделай."])
        check("Return while speaking sends", sent?.text ?? "", "Сделай.")
        type("Вот"); d.take(["is": "recording"]); d.take(["is": "reading"]); sent = nil
        press(keyCode: 36, [])
        check("Send waits for the words being read", sent == nil, true)
        d.take(["is": "text", "text": "так.", "marked": "так."])
        check("and goes with them", sent?.text ?? "", "Вот так.")
        d.take(["is": "recording"]); d.take(["is": "cancelled"])
        check("cancelled, nothing changes", tv.string + "\(buttons())", "[\"Attach Files\", \"Dictate\"]")
        // Another chat comes into the composer while the first one's words are read: they go to the first, its Send too.
        var here = UUID(), went: (chat: UUID, text: String, send: Bool)?
        let first = here
        composer.chatID = { here }
        d.deliver = { went = ($0, $1, $2) }
        d.take(["is": "recording"]); press(keyCode: 36, []); d.take(["is": "reading"])
        here = UUID(); composer.draft = ComposerDraft(); type("Другому"); sent = nil
        press(keyCode: 36, [])
        check("the other chat's Return sends its own", sent?.text ?? "", "Другому")
        sent = nil
        d.take(["is": "text", "text": "Первому.", "marked": "Первому."])
        check("the words go to the chat they were said in", went?.chat == first && went?.text == "Первому." && went?.send == true && sent == nil, true)
        // STT that never answers: Esc takes the Send back, a second one stops waiting; words that come after all go to the chat, unsent.
        went = nil
        let late = here
        d.take(["is": "recording"]); press(keyCode: 36, []); d.take(["is": "reading"])
        d.unsend()
        check("the first Esc still waits for the words", d.state == .reading, true)
        d.unsend()
        check("the second gives the field back", d.state == .ready && buttons().contains("Dictate"), true)
        d.take(["is": "text", "text": "Поздно.", "marked": "Поздно."])
        check("late words go into their chat's draft", went?.chat == late && went?.text == "Поздно." && went?.send == false, true)
        composer.chatID = nil; d.deliver = { _, _, _ in }; composer.draft = ComposerDraft()
        d.take(["is": "ready", "model": false])
        check("STT without a model, no button", buttons(), ["Attach Files", "Send"])
        d.front = { nil }
        composer.draft = ComposerDraft()
    }

    /// The buttons shown, left to right, by their names.
    private func buttons() -> [String] {
        window.contentView?.layoutSubtreeIfNeeded()
        func all(_ v: NSView) -> [NSButton] { v.isHidden ? [] : v.subviews.flatMap { [$0 as? NSButton].compactMap { $0 }.filter { !$0.isHidden && !($0 is NSPopUpButton) } + all($0) } }
        return all(composer).sorted { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }.compactMap { $0.toolTip }.filter { $0 != "Remove Attachment" }
    }

    private func shoot(_ name: String) {
        for (look, a) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            window.appearance = NSAppearance(named: a)
            guard let v = window.contentView else { return }
            v.layoutSubtreeIfNeeded()
            guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
            window.effectiveAppearance.performAsCurrentDrawingAppearance {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                NSColor.textBackgroundColor.setFill(); v.bounds.fill()
                NSGraphicsContext.restoreGraphicsState()
                v.cacheDisplay(in: v.bounds, to: rep)
            }
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: outDir + "/dictation-\(name)-\(look).png"))
        }
        window.appearance = nil
    }
}
