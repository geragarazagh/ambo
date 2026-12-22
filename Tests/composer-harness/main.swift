import AppKit

// Offscreen harness for the composer's quote tokens: inserts quotes and text, sends, and checks the exact string
// passed to onSend; drafts, deleting, copying, pasting, undo; renders the composer to PNG. Never shows a window.
//
//   Tests/composer-harness/run [out-dir]

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "/tmp/ambo-composer-harness"

MainActor.assumeIsolated {
    NSApplication.shared.setActivationPolicy(.prohibited)
    let h = Harness()
    exit(h.run() ? 0 : 1)
}

@MainActor final class Harness {
    var failures = 0
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 260), styleMask: [.titled],
                          backing: .buffered, defer: false)
    let composer = Composer(frame: .zero)
    var sent: (text: String, files: [String], quote: String?)?
    var tv: ComposerTextView { composer.textView }

    let q1 = "Для себя, но если даже будем выкладывать — то потом.\nВторая строка цитаты."
    let q2 = "Компактный список, название + 2 строки превью"

    func check(_ name: String, _ got: some Equatable, _ want: some Equatable) {
        let ok = "\(got)" == "\(want)"
        if !ok { failures += 1 }
        print(ok ? "ok   \(name)" : "FAIL \(name)\n  got:  \(String(reflecting: got))\n  want: \(String(reflecting: want))")
    }

    var tokens: Int { tv.string.filter { $0 == "\u{FFFC}" }.count }

    func type(_ s: String) { tv.insertText(s, replacementRange: tv.selectedRange()) }

    func send() -> (text: String, files: [String], quote: String?)? {
        sent = nil
        tv.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        return sent
    }

    func run() -> Bool {
        let bg = NSView()
        bg.wantsLayer = true
        window.contentView = bg
        bg.addSubview(composer)
        NSLayoutConstraint.activate([
            composer.leadingAnchor.constraint(equalTo: bg.leadingAnchor, constant: 20),
            composer.trailingAnchor.constraint(equalTo: bg.trailingAnchor, constant: -20),
            composer.bottomAnchor.constraint(equalTo: bg.bottomAnchor, constant: -20),
        ])
        composer.onSend = { [weak self] t, f, q in self?.sent = (t, f, q) }
        window.makeFirstResponder(tv)
        checkDictation()

        // 1. Text, a quote, a comment, a second quote, a comment: the exact message.
        type("Here is my take.")
        composer.insertQuote(q1)
        check("caret under the quote", tv.selectedRange().location, (tv.string as NSString).length)
        check("first responder", window.firstResponder === tv, true)
        type("my comment one")
        composer.insertQuote(q2)
        type("my comment two")
        check("two tokens", tokens, 2)
        check("typed text carries no tooltip",
              tv.textStorage?.attribute(.toolTip, at: (tv.string as NSString).length - 1, effectiveRange: nil) == nil, true)
        check("token tooltip is the whole quote",
              tv.textStorage?.attribute(.toolTip, at: (tv.string as NSString).range(of: "\u{FFFC}").location,
                                        effectiveRange: nil) as? String, Optional(q1))
        let want = """
            Here is my take.

            > Для себя, но если даже будем выкладывать — то потом.
            > Вторая строка цитаты.

            my comment one

            > Компактный список, название + 2 строки превью

            my comment two
            """
        let drafted = composer.draft
        let s = send()
        check("send text", s?.text ?? "<nothing sent>", want)
        check("send quote is nil", s?.quote == nil, true)
        check("composer empty after send", tv.string, "")

        // 2. Drafts: switching away and back restores tokens, not «> » text.
        check("draft has no separate quote", drafted.quote == nil, true)
        composer.draft = ComposerDraft()
        check("cleared", tv.string, "")
        composer.draft = drafted
        check("draft restores two tokens", tokens, 2)
        check("restored draft sends the same", send()?.text ?? "", want)
        composer.draft = ComposerDraft(text: "And this?", attachments: [], quote: "  old single quote\n")
        check("old draft quote becomes a token", tokens, 1)
        check("old draft sends", send()?.text ?? "", "> old single quote\n\nAnd this?")

        // 3. One backspace deletes a whole token; a quote at the start and the end, adjacent quotes.
        composer.insertQuote("alpha")
        composer.insertQuote("beta")
        check("adjacent tokens", tokens, 2)
        tv.deleteBackward(nil) // the line break after beta
        tv.deleteBackward(nil) // beta, whole
        check("one backspace removes one token", tokens, 1)
        composer.insertQuote("beta\r\nline two")
        check("quotes only", send()?.text ?? "", "> alpha\n\n> beta\n> line two")

        // 4. Undo of an insert removes the token.
        type("x ")
        composer.insertQuote("undo me")
        check("undo manager exists", tv.undoManager != nil, true)
        tv.undoManager?.undo()
        check("undo removes the token", tokens, 0)
        tv.string = ""

        // 5. The real Copy, Cut and Paste, against a private pasteboard standing in for the general one (the real
        // clipboard is not touched): copy gives Markdown, pasted «> » text stays text.
        guard let real = class_getClassMethod(NSPasteboard.self, #selector(getter: NSPasteboard.general)),
              let mine = class_getClassMethod(NSPasteboard.self, #selector(NSPasteboard.harnessGeneral)) else { return false }
        method_exchangeImplementations(real, mine)
        defer { method_exchangeImplementations(real, mine) }
        let pb = NSPasteboard.general
        guard pb.name == NSPasteboard.harnessName else { print("FAIL pasteboard stand-in"); return false }
        type("before ")
        composer.insertQuote("copied quote")
        type("after")
        tv.selectAll(nil)
        tv.copy(nil)
        check("copy all", pb.string(forType: .string) ?? "", "before\n\n> copied quote\n\nafter")
        tv.setSelectedRange((tv.string as NSString).range(of: "\u{FFFC}"))
        tv.copy(nil)
        check("copy one token", pb.string(forType: .string) ?? "", "> copied quote")
        tv.setSelectedRange(NSRange(location: 0, length: 6))
        tv.copy(nil)
        check("copy plain text", pb.string(forType: .string) ?? "", "before")
        tv.setSelectedRange((tv.string as NSString).range(of: "\u{FFFC}"))
        tv.cut(nil)
        check("cut token: Markdown", pb.string(forType: .string) ?? "", "> copied quote")
        check("cut token: gone", tokens, 0)
        tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
        tv.paste(nil)
        check("paste of a cut token makes no token", tokens, 0)
        check("paste of a cut token is its text", tv.string.hasSuffix("after> copied quote"), true)
        pb.clearContents()
        pb.setString("> pasted\n> lines", forType: .string)
        tv.paste(nil)
        check("paste makes no token", tokens, 0)
        pb.releaseGlobally()
        tv.string = ""

        // 6. A file chip and a quote together: files pass through, quote nil.
        composer.addFiles(["/System/Library/CoreServices/Finder.app"])
        composer.insertQuote("with a file")
        let f = send()
        check("files with quote", f?.files ?? [], ["/System/Library/CoreServices/Finder.app"])
        check("text with file", f?.text ?? "", "> with a file")

        // 6b. A pasted file (Save as Markdown's «copy file», Pixlift, Finder's Copy: a file URL and nothing else as text)
        // becomes one chip, never the file's text poured into the composer, however long the file.
        let pasted = NSTemporaryDirectory() + "ambo-harness 2026-12-09 12-00-00 Page.md"
        try? Data(String(repeating: "# Page\n\nA paragraph of the saved page.\n\n", count: 2_000).utf8)
            .write(to: URL(fileURLWithPath: pasted))
        let pbFile = NSPasteboard.general
        pbFile.clearContents()
        pbFile.writeObjects([URL(fileURLWithPath: pasted) as NSURL])
        tv.paste(nil)
        check("paste of a file URL: one chip", chipsBar?.chips.count ?? 0, 1)
        check("paste of a file URL: no text", tv.string, "")
        check("paste of a file URL: sent as the file", send()?.files ?? [], [pasted])
        pbFile.releaseGlobally()
        try? FileManager.default.removeItem(atPath: pasted)

        // 6c. Undo in small steps, as Notes and TextEdit take them (Undo1212.swift).
        checkUndo1212(pasteboard: NSPasteboard.general)
        NSPasteboard.general.releaseGlobally()

        // The picture: a file chip, text and two tokens, light and dark.
        composer.addFiles(["/System/Library/CoreServices/Finder.app"])
        type("А если у меня не будет идеально работать, то я этим и не буду пользоваться, поэтому тут палка о двух концах.")
        composer.insertQuote(q1)
        type("и ещё вот это:")
        composer.insertQuote(q2)
        type("тут подумать.")
        render("composer-tokens")

        // 7. The zoom: text and tokens grow with it, the message stays the same, the caret stays put.
        let before = tv.draftText
        let caret = tv.selectedRange()
        let tokenHeight = { () -> CGFloat in
            var w: CGFloat = 0
            self.tv.textStorage?.enumerateAttribute(.attachment, in: NSRange(location: 0, length: self.tv.textStorage?.length ?? 0)) { v, _, stop in
                if let t = v as? NSTextAttachment, let c = t.attachmentCell { w = c.cellSize().height; stop.pointee = true }
            }
            return w
        }
        let q100 = tokenHeight()
        let h100 = composer.fittingSize.height
        composer.setTextScale(150)
        window.layoutIfNeeded()
        check("zoom 150: font", tv.font?.pointSize ?? 0, 21.0)
        check("zoom 150: typed text at the new size", (tv.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize ?? 0, 21.0)
        check("zoom 150: token grew", tokenHeight() > q100 * 1.3, true)
        check("zoom 150: composer taller", composer.fittingSize.height > h100, true)
        check("zoom 150: same message", tv.draftText, before)
        check("zoom 150: caret kept", tv.selectedRange(), caret)
        render("composer-zoom150")
        composer.setTextScale(100)
        check("zoom back: font", tv.font?.pointSize ?? 0, 14.0)
        composer.draft = ComposerDraft()
        checkChips()
        checkNewChat1213()
        checkLineup(fixtures: URL(fileURLWithPath: CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "fixtures"))
        checkPicker()
        checkSendKey()
        print(failures == 0 ? "ALL OK" : "\(failures) FAILED")
        return failures == 0
    }

    func render(_ name: String) {
        for (suffix, appearance) in [("", NSAppearance.Name.aqua), ("-dark", .darkAqua)] {
            window.appearance = NSAppearance(named: appearance)
            window.contentView?.layer?.backgroundColor = appearance == .aqua ? NSColor.white.cgColor : NSColor.black.cgColor
            window.contentView?.layoutSubtreeIfNeeded()
            composer.layoutSubtreeIfNeeded()
            guard let v = window.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
            v.cacheDisplay(in: v.bounds, to: rep)
            let url = URL(fileURLWithPath: "\(outDir)/\(name)\(suffix).png")
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
        }
    }
}

extension NSPasteboard {
    static let harnessName = NSPasteboard.Name("ambo-composer-harness-\(getpid())")
    @objc class func harnessGeneral() -> NSPasteboard { NSPasteboard(name: harnessName) }
}
