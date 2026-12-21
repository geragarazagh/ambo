import AppKit

// Settings ▸ General ▸ Send with: real key events for Return, Shift-Return, Option-Return,
// ⌘Return and the keypad's Enter, through the window as the keyboard delivers them, under each setting; and a Return
// that is no key event (a script) still sends.
extension Harness {
    /// Delivers one key down as AppKit does: through the event queue, so NSApp.currentEvent is this event.
    func press(keyCode: UInt16, _ mods: NSEvent.ModifierFlags) {
        guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: window.windowNumber, context: nil, characters: "\r",
                                       charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: keyCode) else { return }
        NSApp.postEvent(e, atStart: true)
        if let got = NSApp.nextEvent(matching: .keyDown, until: Date().addingTimeInterval(1), inMode: .default, dequeue: true) {
            window.sendEvent(got)
        }
    }

    func checkSendKey() {
        let saved = UserDefaults.standard.string(forKey: SendKey.defaultsKey)
        // nosemgrep (a setting of the app, not sensitive data)
        defer { UserDefaults.standard.set(saved, forKey: SendKey.defaultsKey) }
        window.makeFirstResponder(tv)
        let cases: [(String, UInt16, NSEvent.ModifierFlags)] = [
            ("Return", 36, []), ("Shift-Return", 36, .shift), ("Option-Return", 36, .option), ("⌘Return", 36, .command),
            ("⌘Shift-Return", 36, [.command, .shift]), ("Enter", 76, []), ("⌘Enter", 76, .command),
        ]
        let want: [SendKey: Set<String>] = [
            .returnKey: ["Return", "⌘Return", "Enter", "⌘Enter"],
            .commandReturn: ["⌘Return", "⌘Shift-Return", "⌘Enter"],
        ]
        check("send with: Return is the default", { UserDefaults.standard.removeObject(forKey: SendKey.defaultsKey); return SendKey.current }(), SendKey.returnKey)
        for key in SendKey.allCases {
            SendKey.current = key
            for (name, code, mods) in cases {
                composer.draft = ComposerDraft()
                sent = nil
                type("строка")
                press(keyCode: code, mods)
                let sends = want[key]?.contains(name) ?? false
                check("send with \(key.rawValue): \(name) \(sends ? "sends" : "makes a new line")", sent?.text ?? "newline:" + tv.string,
                      sends ? "строка" : "newline:строка\n")
            }
            // A Return that is no key event (Accessibility, a script) sends under either setting.
            composer.draft = ComposerDraft()
            type("скрипт")
            check("send with \(key.rawValue): a scripted Return sends", send()?.text, Optional("скрипт"))
        }
        composer.draft = ComposerDraft()
    }
}
