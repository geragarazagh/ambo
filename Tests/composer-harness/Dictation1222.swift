import AppKit

// Dictation in the composer, with STT's messages given by hand: the button, the row while speaking, the words into the
// field or sent, and what the model gets. Pictures of every state: dictation-*.png.
extension Harness {
    func checkDictation() {
        let d = Dictation.shared
        check("no STT, no button", buttons(), ["Attach Files", "Send"])
        d.take(["is": "ready", "model": true])
        check("the microphone beside Send, always", buttons(), ["Attach Files", "Dictate", "Send"])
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
        d.take(["is": "recording", "seconds": 15.2])
        let tall = composer.frame.height
        d.take(["is": "level", "level": 0, "at": 0, "levels": (0..<300).map { abs(sin(Double($0) * 0.37) * sin(Double($0) * 0.06)) * 0.9 }])
        d.take(["is": "level", "level": 0, "at": 298, "levels": [0.1, 0.2, 0.3]])
        check("a level said twice counts once", d.levels.count, 301)
        check("while speaking", buttons(), ["Attach Files", "Cancel Dictation", "Stop Dictation", "Send"])
        press(keyCode: 0, [])
        check("no typing while speaking", tv.string, "Смотри")
        check("the composer keeps its size", composer.frame.height, tall)
        d.take(["is": "failed", "why": "busy"])
        check("a refused second start ends nothing", buttons(), ["Attach Files", "Cancel Dictation", "Stop Dictation", "Send"])
        shoot("recording")
        d.take(["is": "reading"])
        shoot("reading")
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))   // undo groups by event: the typing was an earlier one
        tv.setSelectedRange(NSRange(location: 2, length: 0))   // left in the middle of a word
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

        // Files added while speaking: each named where it came; one taken off again leaves no mark.
        let said = "вот эта [+1] картинка [+2] и эта. [+3]", plain = "вот эта картинка и эта."
        d.keep(text: plain, marked: said, added: ["/a/1.png", "/a/2.png", "/a/1.png"], chat: nil)
        check("files at their moment", d.heard(plain, in: nil, files: ["/a/2.png", "/a/1.png"]) ?? "",
              "вот эта картинка [+2.png] и эта. [+1.png]\n\n" + Dictation.legend.dropLast() + Dictation.fileLegend + ")")
        d.keep(text: plain, marked: said, added: ["a", "b", "c"], chat: nil)
        check("no file left, no marks", d.heard(plain, in: nil, files: ["/x/d"]), nil as String?)
        d.keep(text: plain, marked: "вот эта [+1] картинка и эта.", added: ["IMG.png"], chat: nil)
        check("a phone's file under the name it has here", d.heard(plain, in: nil, files: ["/p/IMG 2.png"])?.hasPrefix("вот эта [+IMG 2.png] картинка") ?? false, true)

        // A phone's dictation: its marks wait under the phone and go with its own message alone.
        let phone = UUID(), chat = UUID()
        d.keep(text: "и Мавин паспорт", marked: "и Мавин {мамин} паспорт", chat: phone)
        check("another message of the phone's takes none", d.moved(from: phone, to: chat, in: "Да."), false)
        check("its own takes them", d.moved(from: phone, to: chat, in: "Смотри, и Мавин паспорт."), true)
        check("into the chat it went to", d.heard("Смотри, и Мавин паспорт.", in: chat) ?? "", "Смотри, и Мавин {мамин} паспорт.\n\n" + Dictation.legend)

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
        // The same words pasted twice are written twice, and are one file; other words are another.
        try? FileManager.default.createDirectory(at: Intake.dir, withIntermediateDirectories: true)
        let pasted = ["а", "а", "б"].enumerated().map { i, t in
            let u = Intake.dir.appendingPathComponent("Pasted Text \(i).txt")
            try? Data(t.utf8).write(to: u)
            return u.path
        }
        for p in pasted { composer.addFiles([p], pasted: true) }
        check("the same text pasted again adds nothing", composer.draft.attachments, [pasted[0], pasted[2]])
        check("and no file is deleted for it", pasted.allSatisfy(FileManager.default.fileExists), true)
        for p in pasted { try? FileManager.default.removeItem(atPath: p) }
        composer.draft = ComposerDraft()
        d.take(["is": "recording"]); d.take(["is": "cancelled"])
        check("cancelled, nothing changes", tv.string + "\(buttons())", "[\"Attach Files\", \"Dictate\", \"Send\"]")
        // Begun over one chat and ended over another: the words are the second one's.
        var two = UUID(); composer.chatID = { two }
        d.take(["is": "recording", "seconds": 40.0])
        check("begun elsewhere, counted from there", Int(Date().timeIntervalSince(d.since ?? Date())), 40)
        two = UUID(); composer.draft = ComposerDraft(text: "Второй:", attachments: [])
        composer.dictationChanged()
        check("goes on over the other chat", buttons(), ["Attach Files", "Cancel Dictation", "Stop Dictation", "Send"])
        d.take(["is": "reading"]); d.take(["is": "text", "text": "сюда.", "marked": "сюда."])
        check("the words are where it ended", composer.draft.text, "Второй: сюда.")
        composer.draft = ComposerDraft()
        // A long draft: its height is given up; files and quotes stay, can be added, and the wave stands under them.
        type("Строка\nещё\nещё\nещё\nещё\nещё\nещё"); window.contentView?.layoutSubtreeIfNeeded(); let full = composer.frame.height
        composer.insertQuote("Первая проверка, когда iPhone готов: выбери два снимка и отправь их на Мак")
        d.take(["is": "recording", "seconds": 15.2])
        d.take(["is": "level", "level": 0, "at": 0, "levels": (0..<300).map { abs(sin(Double($0) * 0.37) * sin(Double($0) * 0.06)) * 0.9 }])
        window.contentView?.layoutSubtreeIfNeeded()
        check("a long text gives up its height (\(full), \(composer.frame.height))", composer.frame.height < full && composer.frame.height < 150, true)
        composer.addFiles([NSTemporaryDirectory(), "/System/Applications/Calendar.app"])
        composer.insertQuote("Вторая цитата")
        window.contentView?.layoutSubtreeIfNeeded()
        check("quotes and files while speaking", composer.draft.attachments.count == 2 && tv.quotes.count == 2, true)
        check("one row, however many", composer.frame.height < 150, true)
        check("+ is there", buttons().filter { $0 != "Remove" }, ["Attach Files", "Cancel Dictation", "Stop Dictation", "Send"])
        check("still no typing", { press(keyCode: 0, []); return tv.string.hasSuffix("\n") }(), true)
        shoot("files")
        func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
        // As a click goes: from the window down.
        func hit(_ v: NSView) -> NSView? {
            guard let c = window.contentView, let over = c.superview else { return nil }
            let r = v === tv ? v.visibleRect : v.bounds   // a pop-up's visibleRect is not its own bounds here
            return c.hitTest(over.convert(v.convert(NSPoint(x: r.midX, y: r.midY), to: nil), from: nil))
        }
        let popups = all(composer).compactMap { $0 as? NSPopUpButton }
        for (p, t) in zip(popups, ["Opus 5.6", "Medium"]) where p.numberOfItems == 0 { p.addItem(withTitle: t) }
        window.contentView?.layoutSubtreeIfNeeded()
        check("model and effort can be pressed while speaking", popups.count == 2 && popups.allSatisfy { $0.isEnabled && $0.alphaValue == 1 && hit($0) === $0 }, true)
        check("the text cannot", hit(tv) === composer, true)
        // The clipboard is the person's own: only on a test machine (CLIPBOARD=1).
        if ProcessInfo.processInfo.environment["CLIPBOARD"] != nil {
            let pb = NSPasteboard.general, paste = NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
            func press() { if tv.validateUserInterfaceItem(paste), tv.validateMenuItem(paste) { tv.paste(nil) } }
            pb.clearContents(); pb.writeObjects([NSURL(fileURLWithPath: "/System/Applications/Clock.app")]); press()
            check("a file pasted while speaking", composer.draft.attachments.last ?? "", "/System/Applications/Clock.app")
            let before = tv.string
            pb.clearContents(); pb.setString("слова", forType: .string); press()
            let words = composer.draft.attachments.last ?? ""
            check("words pasted while speaking are a file", tv.string == before && composer.draft.attachments.count == 4
                && words.hasSuffix(".txt") && (try? String(contentsOfFile: words, encoding: .utf8)) == "слова", true)
            let long = String(repeating: "длинный текст ", count: 48_000)
            pb.clearContents(); pb.setString(long, forType: .string); press()
            check("a long text too", composer.draft.attachments.count == 5
                && (try? String(contentsOfFile: composer.draft.attachments.last ?? "", encoding: .utf8)) == long, true)
            pb.clearContents(); pb.setString("", forType: .string); press()
            check("an empty text is nothing", composer.draft.attachments.count, 5)
            shoot("pasted")
            let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
            pb.clearContents(); pb.setData(r?.representation(using: .png, properties: [:]), forType: .png); press()
            check("a picture pasted while speaking", composer.draft.attachments.count, 6)
        }
        d.take(["is": "reading"]); d.take(["is": "text", "text": "Про вторую.", "marked": "Про вторую."])
        check("the words follow the last quote", tv.string.hasSuffix("\u{FFFC}\nПро вторую."), true)
        window.contentView?.layoutSubtreeIfNeeded()
        check("the text has its height again", composer.frame.height > full, true)
        composer.draft = ComposerDraft()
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
        check("the words go to the chat they were ended in", went?.chat == first && went?.text == "Первому." && went?.send == true && sent == nil, true)
        // Esc while the words are read: they still come into the field, unsent, however often it is pressed.
        composer.draft = ComposerDraft()
        d.take(["is": "recording"]); press(keyCode: 36, []); d.take(["is": "reading"])
        d.unsend(); d.unsend()
        check("Esc still waits for the words", d.state == .reading, true)
        sent = nil
        d.take(["is": "text", "text": "Дождались.", "marked": "Дождались."])
        check("they come into the field, unsent", composer.draft.text == "Дождались." && sent == nil, true)
        // Letters typed while the last words are read wait and go after them.
        composer.draft = ComposerDraft()
        d.take(["is": "recording"]); d.take(["is": "reading"])
        press(keyCode: 0, [], "и"); press(keyCode: 0, [], "х"); press(keyCode: 51, [], "\u{7F}"); press(keyCode: 123, [], "\u{F702}")
        check("no letter in the field yet", tv.string, "")
        d.take(["is": "text", "text": "Слова.", "marked": "Слова."])
        check("typed meanwhile, after the words", tv.string, "Слова. и")
        // The chat left before its words came: letters typed there go after them, those typed after Send into no message of it.
        var all2: [String] = []
        let old = UUID(); here = old
        composer.draft = ComposerDraft()
        d.deliver = { all2.append(($0 == old ? "" : "wrong chat ") + $1 + ($2 ? " >" : "")) }
        d.take(["is": "recording"]); d.take(["is": "reading"]); press(keyCode: 0, [], "а")
        press(keyCode: 36, []); press(keyCode: 0, [], "б")
        here = UUID(); composer.draft = ComposerDraft(); composer.dictationChanged()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        check("nothing goes before the words", all2.isEmpty, true)
        d.take(["is": "text", "text": "Слова.", "marked": "Слова."])
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        check("typed, left, sent: each in its message", all2, ["Слова. а >", "б"])
        here = old; all2 = []
        composer.draft = ComposerDraft()
        d.take(["is": "recording"]); d.take(["is": "reading"]); press(keyCode: 0, [], "в")
        here = UUID(); composer.draft = ComposerDraft(); composer.dictationChanged()
        d.take(["is": "failed", "why": "x"])
        check("no words came: the letters are kept", all2, ["в"])
        d.deliver = { went = ($0, $1, $2) }
        // A second one begun by STT's key before the first one's words came: each keeps its own chat, files and Send.
        here = old; all2 = []
        composer.draft = ComposerDraft()
        d.deliver = { all2.append(($0 == old ? "" : "wrong chat ") + $1 + ($2 ? " >" : "")) }
        d.held = { [composer] _ in composer.draft }
        d.sendHeld = { all2.append(($0 == old ? "" : "wrong chat ") + $1 + " > with " + $2.text) }
        type("Поле")
        d.take(["is": "recording"]); d.added(["/a/1.png"]); d.take(["is": "reading"]); press(keyCode: 0, [], "г"); press(keyCode: 36, []); press(keyCode: 0, [], "д")
        d.take(["is": "recording"]); d.added(["/a/2.png"])
        check("Stop, × and Send work in the second", buttons(), ["Attach Files", "Cancel Dictation", "Stop Dictation", "Send"])
        d.take(["is": "text", "text": "Первая.", "marked": "Первая. [+1]"])
        check("the first one's words go with its Send, its field and its letters", all2, ["Первая. г > with Поле", "д"])
        composer.draft = ComposerDraft()
        check("and its file", d.heard("Первая.", in: old, files: ["/a/1.png"])?.hasPrefix("Первая. [+1.png]") ?? false, true)
        check("the second one runs on", { if case .recording = d.state { return true } else { return false } }(), true)
        d.take(["is": "reading"]); d.take(["is": "text", "text": "Вторая.", "marked": "Вторая. [+1]"])
        check("its words are its own", composer.draft.text, "Вторая.")
        check("and its file too", d.heard("Вторая.", in: old, files: ["/a/2.png"])?.hasPrefix("Вторая. [+2.png]") ?? false, true)
        composer.draft = ComposerDraft()
        d.take(["is": "recording"]); d.take(["is": "reading"]); d.take(["is": "recording"])
        d.take(["is": "failed", "why": "x"])
        check("the first one failed, the second runs on", { if case .recording = d.state { return true } else { return false } }(), true)
        d.take(["is": "cancelled"])
        // The same with STT's numbers: files added in the second before the first one's words came keep their places, whichever words come first.
        d.held = { _ in nil }; d.sendHeld = { _, _, _ in }
        composer.draft = ComposerDraft(); all2 = []
        d.take(["is": "recording", "take": 7]); d.added(["/a/1.png"]); d.take(["is": "reading"])
        d.take(["is": "recording", "take": 8]); d.added(["/a/2.png"])
        d.take(["is": "text", "take": 7, "text": "Седьмая.", "marked": "Седьмая. [+1]"]); d.take(["is": "recording", "take": 8, "seconds": 2.0])
        d.added(["/a/3.png"]); d.take(["is": "reading"])
        composer.draft = ComposerDraft()
        d.take(["is": "text", "take": 8, "text": "Восьмая эта.", "marked": "Восьмая [+1] эта. [+2]"])
        check("numbered: each its own", all2 == ["Седьмая."] && composer.draft.text == "Восьмая эта.", true)
        check("the second keeps the file added before the first one's words", d.heard("Восьмая эта.", in: old, files: ["/a/2.png", "/a/3.png"])?.hasPrefix("Восьмая [+2.png] эта. [+3.png]") ?? false, true)
        composer.draft = ComposerDraft(); all2 = []
        d.take(["is": "recording", "take": 9]); d.take(["is": "reading"]); d.take(["is": "recording", "take": 10]); d.take(["is": "reading"])
        d.take(["is": "text", "take": 10, "text": "Десятая.", "marked": "Десятая."])
        check("one never answered takes no other's words", composer.draft.text == "Десятая." && all2.isEmpty, true)
        d.take(["is": "text", "take": 9, "text": "Девятая.", "marked": "Девятая."])
        check("and its own when they come", all2, ["Девятая."])
        d.deliver = { went = ($0, $1, $2) }
        // Send pressed first: what is typed after it is the next message's.
        composer.draft = ComposerDraft(); sent = nil
        d.take(["is": "recording"]); press(keyCode: 36, []); press(keyCode: 0, [], "и")
        d.take(["is": "text", "text": "Отправь.", "marked": "Отправь."])
        check("typed after Send stays for the next message", sent?.text == "Отправь." && tv.string == "и", true)
        // ⌘W while speaking: the recording ends, and its words go to the chat of that window.
        composer.draft = ComposerDraft(); went = nil
        let closed = here
        d.take(["is": "recording"]); d.closing(composer)
        check("a closed window ends its recording", d.state == .reading, true)
        composer.chatID = { nil }
        d.take(["is": "text", "text": "Допишу.", "marked": "Допишу."])
        check("its words go to that chat's draft", went?.chat == closed && went?.text == "Допишу." && went?.send == false, true)
        // Return makes a new line in the field (Send with ⌘Return): while speaking it only ends the recording.
        composer.chatID = { here }
        let sends = SendKey.current; SendKey.current = .commandReturn
        d.take(["is": "recording"]); press(keyCode: 36, []); sent = nil
        d.take(["is": "text", "text": "Ещё не всё.", "marked": "Ещё не всё."])
        check("Return that makes a line sends nothing", composer.draft.text == "Ещё не всё." && sent == nil, true)
        SendKey.current = sends
        composer.chatID = nil; d.deliver = { _, _, _ in }; composer.draft = ComposerDraft()
        d.take(["is": "ready", "model": false])
        check("STT without a model, no button", buttons(), ["Attach Files", "Send"])
        d.front = { nil }
        composer.draft = ComposerDraft()
    }

    /// The buttons shown, left to right, by their names.
    /// Those that can be pressed or seen: a control given up to a dictation is transparent.
    private func buttons() -> [String] {
        window.contentView?.layoutSubtreeIfNeeded()
        func all(_ v: NSView) -> [NSButton] { v.isHidden ? [] : v.subviews.flatMap { [$0 as? NSButton].compactMap { $0 }.filter { !$0.isHidden && $0.alphaValue > 0 && !($0 is NSPopUpButton) } + all($0) } }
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
