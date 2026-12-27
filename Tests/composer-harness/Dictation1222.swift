import AppKit

// Dictation in the composer, with STT's messages given by hand: the button, the field while speaking, the words into the
// field or sent, and what the model gets. Pictures of every state: dictation-*.png.
extension Harness {
    func checkDictation() {
        let d = Dictation.shared
        // The app's own (ChatPane.dictated, putBack), in little: one chat, its field this composer's.
        var here = UUID()
        composer.chatID = { here }
        func go(_ c: UUID, _ t: String, _ files: [String], _ held: ComposerDraft?) {
            guard c == here, let held else { return }
            sent = ([held.text, t].filter { !$0.isEmpty }.joined(separator: " "), held.attachments + files, nil)
        }
        d.deliver = go
        d.putBack = { [composer] _, h in composer.draft = ComposerDraft(text: h.text + composer.draft.text, attachments: h.attachments) }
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
        check("while speaking", buttons(), ["Attach Files", "Stop Dictation", "Send"])
        type(" и")
        check("typing while speaking", tv.string, "Смотри и")
        tv.deleteBackward(nil); tv.deleteBackward(nil)
        check("the composer keeps its size", composer.frame.height, tall)
        d.take(["is": "failed", "why": "busy"])
        check("a refused second start ends nothing", buttons(), ["Attach Files", "Stop Dictation", "Send"])
        shoot("recording")
        d.take(["is": "reading"])
        shoot("reading")
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))   // undo groups by event: the typing was an earlier one
        tv.setSelectedRange(NSRange(location: 2, length: 0))   // left in the middle of a word
        sent = nil
        d.take(["is": "text", "text": "всё чёртко, стильно.", "marked": "всё чёртко, {чётко} стильно."])
        check("the words after what was typed", tv.string, "Смотри всё чёртко, стильно.")
        check("the caret stays where it was", tv.selectedRange().location, 2)
        check("not sent", sent == nil, true)
        check("one step of undo", { tv.undoManager?.undo(); return tv.string }(), "Смотри")
        tv.undoManager?.redo(); tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
        check("edited, it goes as it stands", d.heard("Смотри всё чётко, стильно.", in: here), nil as String?)
        check("nothing dictated in it", d.heard("Привет", in: here), nil as String?)
        check("another chat's message is not marked", d.heard("Смотри всё чёртко, стильно.", in: UUID()), nil as String?)
        check("the model gets the marks", d.heard("Смотри всё чёртко, стильно.", in: here) ?? "", "Смотри всё чёртко, {чётко} стильно.\n\n" + Dictation.legend)
        check("once", d.heard("всё чёртко, стильно.", in: here), nil as String?)
        d.keep(text: "Да", marked: "{Да}", chat: here)
        check("not inside a word", d.heard("Дата", in: here), nil as String?)
        check("the last of two places", d.heard("Да, Да", in: here) ?? "", "Да, {Да}\n\n" + Dictation.legend)

        // Files added while speaking: each named where it came; one taken off again leaves no mark.
        let said = "вот эта [+1] картинка [+2] и эта. [+3]", plain = "вот эта картинка и эта."
        d.keep(text: plain, marked: said, added: ["/a/1.png", "/a/2.png", "/a/1.png"], chat: here)
        check("files at their moment", d.heard(plain, in: here, files: ["/a/2.png", "/a/1.png"]) ?? "",
              "вот эта картинка [+2.png] и эта. [+1.png]\n\n" + Dictation.legend.dropLast() + Dictation.fileLegend + ")")
        d.keep(text: plain, marked: said, added: ["a", "b", "c"], chat: here)
        check("no file left, no marks", d.heard(plain, in: here, files: ["/x/d"]), nil as String?)
        d.keep(text: plain, marked: "вот эта [+1] картинка и эта.", added: ["IMG.png"], chat: here)
        check("a phone's file under the name it has here", d.heard(plain, in: here, files: ["/p/IMG 2.png"])?.hasPrefix("вот эта [+IMG 2.png] картинка") ?? false, true)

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
        d.take(["is": "recording", "seconds": 40.0])
        check("begun elsewhere, counted from there", Int(Date().timeIntervalSince(d.since ?? Date())), 40)
        here = UUID(); composer.draft = ComposerDraft(text: "Второй:", attachments: [])
        composer.dictationChanged()
        check("goes on over the other chat", buttons(), ["Attach Files", "Stop Dictation", "Send"])
        d.take(["is": "reading"]); d.take(["is": "text", "text": "сюда.", "marked": "сюда."])
        check("the words are where it ended", composer.draft.text, "Второй: сюда.")
        // Nothing of the text gives way: a long draft keeps its height, quotes go to the caret, files are added.
        composer.draft = ComposerDraft()
        type("Строка\nещё\nещё\nещё"); window.contentView?.layoutSubtreeIfNeeded(); let full = composer.frame.height
        d.take(["is": "recording"])
        window.contentView?.layoutSubtreeIfNeeded()
        check("a long text keeps its height", composer.frame.height, full)
        composer.insertQuote("Цитата"); type("про неё")
        composer.addFiles([NSTemporaryDirectory()])
        check("quotes, files and words while speaking", composer.draft.attachments.count == 1 && tv.quotes.count == 1 && tv.string.hasSuffix("\nпро неё"), true)
        shoot("files")
        d.take(["is": "reading"]); d.take(["is": "text", "text": "Слова.", "marked": "Слова."])
        check("the words come last", tv.string.hasSuffix("\nпро неё Слова."), true)
        // Another chat comes into the composer while the first one's words are read: they go to the first, its Send too.
        var went: [String] = []
        let first = here
        d.deliver = { went.append(($0 == first ? "" : "wrong chat ") + ($3.map { $0.text + " + " } ?? "") + $1 + $2.map { " +" + ($0 as NSString).lastPathComponent }.joined() + ($3 == nil ? "" : " >")) }
        composer.draft = ComposerDraft(); type("Поле")
        d.take(["is": "recording"]); press(keyCode: 36, []); d.take(["is": "reading"])
        check("Send frees the field at once", tv.string, "")
        here = UUID(); composer.draft = ComposerDraft(); composer.dictationChanged(); type("Другому"); sent = nil
        press(keyCode: 36, [])
        check("the other chat's Return sends its own", sent?.text ?? "", "Другому")
        d.take(["is": "text", "text": "Первому.", "marked": "Первому."])
        check("the words go to the chat they were ended in", went, ["Поле + Первому. >"])
        here = first; went = []
        // Send pressed first: what is typed after it is the next message's, and its Send waits.
        composer.draft = ComposerDraft(); sent = nil
        d.take(["is": "recording"]); press(keyCode: 36, []); type("и"); press(keyCode: 36, [])
        d.take(["is": "text", "text": "Отправь.", "marked": "Отправь."])
        check("typed after Send stays for the next message", went == [" + Отправь. >"] && tv.string == "и" && sent == nil, true)
        // Esc while the words are read: what Send took is back in the field, and the words come there.
        composer.draft = ComposerDraft(); went = []; type("Взято")
        d.take(["is": "recording"]); press(keyCode: 36, []); d.take(["is": "reading"])
        press(keyCode: 53, [], "\u{1B}"); press(keyCode: 53, [], "\u{1B}")
        check("Esc still waits for the words", d.state == .reading && tv.string == "Взято", true)
        d.take(["is": "text", "text": "дождались.", "marked": "дождались."])
        check("they come into the field, unsent", tv.string == "Взято дождались." && went.isEmpty, true)
        // No words came: what Send took is back.
        for end in [["is": "failed", "why": "x"], ["is": "cancelled"]] {
            composer.draft = ComposerDraft(); type("Цело")
            d.take(["is": "recording"]); press(keyCode: 36, []); d.take(["is": "reading"])
            d.take(end)
            check("\(end["is"] ?? ""): what was typed is back", tv.string == "Цело" && went.isEmpty, true)
        }
        // What was copied while speaking comes with the words: a file as it is, a long text moved among the pasted ones; marked in its place.
        let shot = NSTemporaryDirectory() + "shot 1.png", long = NSTemporaryDirectory() + "\(UUID()).txt"
        try? Data("p".utf8).write(to: URL(fileURLWithPath: shot)); try? Data("long".utf8).write(to: URL(fileURLWithPath: long))
        composer.draft = ComposerDraft(); went = []
        d.take(["is": "recording"]); d.added(["/a/1.png"]); d.take(["is": "reading"])
        d.take(["is": "text", "text": "Вот и ошибка тут.", "marked": "[+1] Вот [+2] и [+3] <copied>ошибка</copied> тут. [+4]", "marks": 1,
                "copied": [["path": shot], ["path": "/gone.png"], ["path": long, "made": "text"]]])
        let got = composer.draft.attachments, moved = got.last ?? ""
        check("copied files are attached", got.count == 2 && got[0] == shot && moved.hasPrefix(Intake.dir.path + "/Pasted Text ") && !FileManager.default.fileExists(atPath: long), true)
        check("and the words are there", composer.draft.text, "Вот и ошибка тут.")
        check("each marked in its place", d.heard("Вот и ошибка тут.", in: here, files: ["/a/1.png"] + got) ?? "",
              "[+1.png] Вот [+shot 1.png] и <copied>ошибка</copied> тут. [+\((moved as NSString).lastPathComponent)]\n\n" + Dictation.legend.dropLast() + Dictation.fileLegend + Dictation.copiedLegend + ")")
        composer.draft = ComposerDraft(); type("Поле")
        d.take(["is": "recording"]); press(keyCode: 36, []); d.take(["is": "reading"]); d.take(["is": "text", "text": "и вот.", "marked": "и вот. [+1]", "marks": 0, "copied": [["path": shot]]])
        check("sent with the words", went, ["Поле + и вот. +shot 1.png >"])
        composer.draft = ComposerDraft()
        d.take(["is": "recording"]); d.take(["is": "cancelled", "copied": [["path": shot]]])
        check("a dead microphone loses no file", composer.draft.attachments, [shot])
        // The person has gone to another chat, and no words came: the file is the first one's all the same.
        composer.draft = ComposerDraft(); went = []
        d.take(["is": "recording"]); d.take(["is": "reading"]); here = UUID(); composer.dictationChanged()
        d.take(["is": "failed", "why": "x", "copied": [["path": shot]]])
        check("a failed one's file goes to its own chat", went == [" +shot 1.png"] && composer.draft.attachments.isEmpty, true)
        here = first
        try? FileManager.default.removeItem(atPath: shot); try? FileManager.default.removeItem(atPath: moved)
        went = []
        // A second one begun by STT's key before the first one's words came: each keeps its own files and Send.
        composer.draft = ComposerDraft(); type("Поле")
        d.take(["is": "recording"]); d.added(["/a/1.png"]); press(keyCode: 36, []); d.take(["is": "reading"])
        d.take(["is": "recording"]); d.added(["/a/2.png"])
        check("Stop and Send work in the second", buttons(), ["Attach Files", "Stop Dictation", "Send"])
        d.take(["is": "text", "text": "Первая.", "marked": "Первая. [+1]"])
        check("the first one's words go with its Send and its field", went, ["Поле + Первая. >"])
        check("and its file", d.heard("Первая.", in: here, files: ["/a/1.png"])?.hasPrefix("Первая. [+1.png]") ?? false, true)
        check("the second one runs on", { if case .recording = d.state { return true } else { return false } }(), true)
        d.take(["is": "reading"]); d.take(["is": "text", "text": "Вторая.", "marked": "Вторая. [+1]"])
        check("its words are its own", composer.draft.text, "Вторая.")
        check("and its file too", d.heard("Вторая.", in: here, files: ["/a/2.png"])?.hasPrefix("Вторая. [+2.png]") ?? false, true)
        // The same with STT's numbers: files added in the second before the first one's words came keep their places, whichever words come first.
        composer.draft = ComposerDraft(); went = []
        d.take(["is": "recording", "take": 7]); d.added(["/a/1.png"]); d.take(["is": "reading"])
        d.take(["is": "recording", "take": 8]); d.added(["/a/2.png"])
        d.take(["is": "text", "take": 7, "text": "Седьмая.", "marked": "Седьмая. [+1]"]); d.take(["is": "recording", "take": 8, "seconds": 2.0])
        d.added(["/a/3.png"]); d.take(["is": "reading"])
        d.take(["is": "text", "take": 8, "text": "Восьмая эта.", "marked": "Восьмая [+1] эта. [+2]"])
        check("numbered: each its own", went == ["Седьмая."] && composer.draft.text == "Восьмая эта.", true)
        check("the second keeps the file added before the first one's words", d.heard("Восьмая эта.", in: here, files: ["/a/2.png", "/a/3.png"])?.hasPrefix("Восьмая [+2.png] эта. [+3.png]") ?? false, true)
        composer.draft = ComposerDraft(); went = []
        d.take(["is": "recording", "take": 9]); d.take(["is": "reading"]); d.take(["is": "recording", "take": 10]); d.take(["is": "reading"])
        d.take(["is": "text", "take": 10, "text": "Десятая.", "marked": "Десятая."])
        check("one never answered takes no other's words", composer.draft.text == "Десятая." && went.isEmpty, true)
        d.take(["is": "text", "take": 9, "text": "Девятая.", "marked": "Девятая."])
        check("and its own when they come", went, ["Девятая."])
        // ⌘W while speaking: the recording ends, and its words go to the chat of that window.
        composer.draft = ComposerDraft(); went = []
        d.take(["is": "recording"]); d.closing(composer)
        check("a closed window ends its recording", d.state == .reading, true)
        composer.chatID = { nil }
        d.take(["is": "text", "text": "Допишу.", "marked": "Допишу."])
        check("its words go to that chat's draft", went, ["Допишу."])
        composer.chatID = { here }
        // Send with ⌘Return: Return makes a new line, also while speaking.
        let sends = SendKey.current; SendKey.current = .commandReturn
        d.take(["is": "recording"]); type("а"); press(keyCode: 36, []); type("б")
        check("Return makes a line and the recording runs on", tv.string == "а\nб" && d.stopped == nil && d.since != nil, true)
        press(keyCode: 53, [], "\u{1B}"); d.take(["is": "cancelled"])
        check("thrown away, the text stays", tv.string, "а\nб")
        SendKey.current = sends
        composer.chatID = nil; d.deliver = { _, _, _, _ in }; d.putBack = { _, _ in }; composer.draft = ComposerDraft()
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
