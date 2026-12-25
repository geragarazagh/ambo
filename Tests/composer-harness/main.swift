import AppKit

// Offscreen harness for the composer's quote tokens: inserts quotes and text, sends, and checks the exact string
// passed to onSend; drafts, deleting, copying, pasting, undo; Never shows a window.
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

        // 6b. A click anywhere on the pill that is no control's puts the keyboard in the text (2026-12-25: beside the files and in
        // the margins it did nothing, and ⌘Return after it sent nothing).
        checkClicks()

        // 6c. Undo in small steps, as Notes and TextEdit take them (Undo1212.swift).
        checkUndo1212(pasteboard: NSPasteboard.general)
        NSPasteboard.general.releaseGlobally()

        print(failures == 0 ? "ALL OK" : "\(failures) FAILED")
        return failures == 0
    }
}

extension NSPasteboard {
    static let harnessName = NSPasteboard.Name("ambo-composer-harness-\(getpid())")
    @objc class func harnessGeneral() -> NSPasteboard { NSPasteboard(name: harnessName) }
}

extension Harness {
    var chipsBar: ChipsBar? { Self.find(ChipsBar.self, in: composer) }

    static func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let v = view as? T { return v }
        for s in view.subviews { if let hit = find(type, in: s) { return hit } }
        return nil
    }

    func checkClicks() {
        let file = NSTemporaryDirectory() + "ambo-click-\(getpid()).txt"
        try? Data("x".utf8).write(to: URL(fileURLWithPath: file))
        composer.addFiles([file])
        window.contentView?.layoutSubtreeIfNeeded()
        var free = 0, dead: [NSPoint] = [], y = composer.bounds.minY + 2
        while y < composer.bounds.maxY {
            for x in stride(from: composer.bounds.minX + 24, to: composer.bounds.maxX - 24, by: 12) {
                let p = composer.convert(NSPoint(x: x, y: y), to: nil)
                guard let hit = composer.hitTest(composer.superview?.convert(p, from: nil) ?? p) else { continue }
                // What has a click of its own: the text, a file, a button.
                if sequence(first: hit as NSView, next: \.superview).contains(where: { $0 is NSTextView || $0 is FileChip || $0 is NSControl }) { continue }
                free += 1
                window.makeFirstResponder(nil)
                if let e = NSEvent.mouseEvent(with: .leftMouseDown, location: p, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                              context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { hit.mouseDown(with: e) }
                if window.firstResponder !== tv { dead.append(NSPoint(x: x, y: y)) }
            }
            y += 4
        }
        check("the pill has free places to click", free > 50, true)
        check("a click on every one of them puts the caret in the text (\(free))", dead.count, 0)
        window.makeFirstResponder(tv)
        _ = send()
        try? FileManager.default.removeItem(atPath: file)
    }

    /// Delivers one key down as AppKit does: through the event queue, so NSApp.currentEvent is this event.
    func press(keyCode: UInt16, _ mods: NSEvent.ModifierFlags, _ typed: String = "\r") {
        guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: window.windowNumber, context: nil, characters: typed,
                                       charactersIgnoringModifiers: typed, isARepeat: false, keyCode: keyCode) else { return }
        NSApp.postEvent(e, atStart: true)
        if let got = NSApp.nextEvent(matching: .keyDown, until: Date().addingTimeInterval(1), inMode: .default, dequeue: true) {
            window.sendEvent(got)
        }
    }
}
