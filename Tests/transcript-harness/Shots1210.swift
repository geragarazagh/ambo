import AppKit

// Fixture pictures rendered offscreen (never on screen): code blocks in an answer
// and in open steps, quotes in the user's pill. SHOTS=dir names the folder; the same file builds against older sources, so
// «before» pictures come from the same fixture.
extension Harness {
    func shotsChat() -> [Message] {
        [
            msg(.user, "Покажи пароль кодовым блоком."),
            msg(.assistant, """
            Записал правило: всё, что тебе нужно скопировать, идёт отдельным блоком кода, по одному на блок. Например:

            ```
            gubwox-6vuRko-sesjen
            ```

            Логин `Geragaraza`, пароль выше. Многострочный блок с языком:

            ```swift
            let window = NSWindow(contentRect: rect, styleMask: [.titled], backing: .buffered, defer: false)
            window.title = "Ambo"
            window.makeKeyAndOrderFront(nil)
            ```

            И блок, чья первая строка длинная, во всю ширину колонки и даже длиннее, чтобы перенестись:

            ```
            curl -s https://api.example.com/v1/some/really/long/path/that/keeps/going?with=params&and=more&and=evenmore
            echo done
            ```
            """),
        ]
    }

    func quoteChat() -> [Message] {
        [
            msg(.assistant, "Токен Gmail для will истёк, надо пройти вход заново. Три пункта на проверку ниже."),
            msg(.user, "> Токен Gmail для will истёк, надо пройти вход заново.\n\nДержится"),
            msg(.assistant, "Хорошо."),
            msg(.user, "> 3. Напиши, держится ли список после переключения вкладок, и нет ли «Команды» в заголовке таблицы алертов, который теперь длинный.\n\nДержится, «Команды» нет."),
            msg(.assistant, "Принято."),
            msg(.user, "> Одна строка цитаты без моих слов."),
        ]
    }

    func renderShots() {
        let dir = ProcessInfo.processInfo.environment["SHOTS"] ?? "/tmp/ambo-shots"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        for dark in [false, true] {
            let name = dark ? "dark" : "light"
            let (w1, v1) = makeWindow(width: 900, height: 640, dark: dark)
            v1.load(shotsChat())
            settle(w1, v1)
            capture(v1, to: "\(dir)/code-\(name).png")
            w1.close()
            let (w2, v2) = makeWindow(width: 900, height: 560, dark: dark)
            v2.load(quoteChat())
            settle(w2, v2)
            capture(v2, to: "\(dir)/quote-\(name).png")
            w2.close()
        }
        let (wn, vn) = makeWindow(width: 520, height: 900, dark: false)
        vn.load(shotsChat())
        settle(wn, vn)
        capture(vn, to: "\(dir)/code-narrow-light.png")
        wn.close()
        // A double and a triple click on a paragraph of prose and in a code block (the system's word and paragraph, Ambo item 15).
        for clicks in [2, 3] {
            let (ws, vs) = makeWindow(width: 900, height: 640, dark: false)
            vs.load(shotsChat())
            settle(ws, vs)
            let tv = vs.debugTextView
            let o = tv.textContainerOrigin
            func clickAt(_ p: NSPoint) {
                let at = tv.convert(NSPoint(x: o.x + p.x, y: o.y + p.y), to: nil)
                func ev(_ t: NSEvent.EventType) -> NSEvent {
                    NSEvent.mouseEvent(with: t, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: ws.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
                }
                NSApp.postEvent(ev(.leftMouseUp), atStart: false)
                tv.mouseDown(with: ev(.leftMouseDown))
            }
            if let storage = tv.textStorage, let tlm = tv.textLayoutManager {
                let text = storage.string as NSString
                for needle in ["идёт отдельным", "window.title"] {
                    let r = text.range(of: needle)
                    guard r.location != NSNotFound, let loc = tlm.location(tlm.documentRange.location, offsetBy: r.location),
                          let f = tlm.textLayoutFragment(for: loc) else { continue }
                    var actual = NSRange()
                    let screen = tv.firstRect(forCharacterRange: NSRange(location: r.location + 2, length: 1), actualRange: &actual)
                    let local = tv.convert(ws.convertFromScreen(screen), from: nil)
                    _ = f
                    clickAt(NSPoint(x: local.midX - o.x, y: local.midY - o.y))
                    settle(ws, vs)
                    let tag = needle == "window.title" ? "code" : "prose"
                    print("selection \(clicks) clicks on \(tag): \(tv.selectedRanges.map(\.rangeValue))")
                    capture(vs, to: "\(dir)/select-\(clicks)-\(tag).png")
                }
            }
            ws.close()
        }
        // An open step: its command and output, and a thinking piece with a code block.
        let base = Date()
        let think = Message(id: UUID(), role: .assistant, text: "Смотрю, что вернула команда:\n\n```\nExit code 1\n```",
                            attachments: [], quote: nil, date: base, kind: .thinking)
        let ran = Message(id: UUID(), role: .assistant, text: "", attachments: [], quote: nil, date: base.addingTimeInterval(4),
                          kind: .tool, tool: step("Ran", "tail -3 /tmp/gws-will.txt", "terminal",
                                                  input: "# Check will login progress\ntail -3 /tmp/gws-will.txt; pgrep -fl 'gwscli auth'",
                                                  output: "Exit code 1\n - https://www.googleapis.com/auth/gmail.readonly"))
        let one = Message(id: UUID(), role: .assistant, text: "", attachments: [], quote: nil, date: base.addingTimeInterval(6),
                          kind: .tool, tool: step("Ran", "date", "terminal", input: "date", output: "Thu Dec 10 05:55:00 EET 2026"))
        let answer = Message(id: UUID(), role: .assistant, text: "All three signed in.", attachments: [], quote: nil,
                             date: base.addingTimeInterval(8))
        let (w3, v3) = makeWindow(width: 900, height: 620, dark: true)
        v3.load([msg(.user, "Проверь вход"), think, ran, one, answer])
        settle(w3, v3)
        v3.debugToggle("r:" + think.id.uuidString)
        for m in [think, ran, one] { v3.debugToggle("s:" + m.id.uuidString) }
        settle(w3, v3)
        capture(v3, to: "\(dir)/work-dark.png")
        w3.close()
    }
}
