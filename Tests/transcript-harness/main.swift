import AppKit

// Offscreen harness for TranscriptView: renders a fixture chat to PNG (light/dark, narrow/wide), measures load,
// streaming and memory, and checks the context menu and copy text. Never shows a window.
//
//   Tests/transcript-harness/run [out-dir]

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : FileManager.default.currentDirectoryPath + "/transcript-out"
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    Harness().run()
}

@MainActor
final class Harness {
    let screenshots = NSHomeDirectory() + "/.local/share/ambo/handoff/media/screenshots"
    var textKit1Fallbacks = 0
    var failures: [String] = []

    func run() {
        TranscriptView.pasteboard = NSPasteboard(name: NSPasteboard.Name("ambo-transcript-harness"))
        NotificationCenter.default.addObserver(forName: NSTextView.willSwitchToNSLayoutManagerNotification, object: nil,
                                               queue: nil) { _ in
            MainActor.assumeIsolated { self.textKit1Fallbacks += 1 }
        }
        // LOADLOOP=1: load the big chat 60 times, for `sample` profiling.
        if ProcessInfo.processInfo.environment["LOADLOOP"] != nil {
            let chat = bigChat()
            let (_, view) = makeWindow(width: 1200, height: 900, dark: false)
            for _ in 0..<60 { view.load(chat) }
            exit(0)
        }
        // ONLY=name,name: just those checks (Items1210.swift), for a quick round.
        if let only = ProcessInfo.processInfo.environment["ONLY"] { runOnly(only) }
        print(String(format: "resident at start: %.0f MB", residentMB()))
        renderFixtures()
        print(String(format: "resident after fixtures: %.0f MB", residentMB()))
        checkMenus()
        checkCopyText()
        checkCodeTabsAndStreamingSelection()
        measureLoad()
        print(String(format: "resident after load: %.0f MB", residentMB()))
        measureStreaming()
        renderStreamingResult()
        checkChipsOnlyAppend()
        checkBigVideoWhileWorking()
        checkTurnSteadiness()
        checkChipsZoom()
        checkZoomKeepsPlace()
        checkSelectionAfterAppend()
        checkWork()
        checkWorkColors()
        checkLiveTurn()
        checkDecoding()
        checkFileChips()
        checkReaderScrollUp()
        checkCodeCopy()
        checkSelection()
        checkBubbleQuotes()
        checkNarration()
        checkStreamSplit()
        checkFileChange()
        checkFiles()
        checkNight()
        print("TextKit 1 fallbacks: \(textKit1Fallbacks)")
        if textKit1Fallbacks > 0 { failures.append("TextKit 1 fallback happened") }
        print(failures.isEmpty ? "RESULT: all checks passed" : "RESULT: FAILED\n - " + failures.joined(separator: "\n - "))
        exit(failures.isEmpty ? 0 : 1)
    }

    // MARK: - Fixture

    func msg(_ role: Role, _ text: String, attachments: [String] = [], quote: String? = nil) -> Message {
        Message(id: UUID(), role: role, text: text, attachments: attachments, quote: quote, date: Date())
    }

    var richAnswer: String {
        """
        ## Как устроен рендер

        Текст абзаца с **жирным**, *курсивом*, ***обоими сразу***, ~~зачёркнутым~~, `inline code` и [ссылкой на Apple](https://www.apple.com). \
        Ещё ссылка на файл: [скриншот Siri](\(screenshots)/siri-ai-light-editorial.png) и голый адрес https://developer.apple.com/documentation/uikit/textkit.

        ### Списки

        - Первый пункт с длинным текстом, который переносится на вторую строку, чтобы проверить висячий отступ у маркера.
        - Второй пункт
          - Вложенный пункт
          - Ещё вложенный, с `кодом` внутри
            1. Глубже, нумерованный
            2. И ещё один
        - Третий пункт

        1. Шаг первый: открыть приложение.
        2. Шаг второй: выбрать чат.
        3. Шаг третий: написать вопрос и дождаться ответа модели, которая думает дольше обычного.

        > Приложение — это окно, рычаг, прослойка между мной и моделью. Всё, что можно, спихиваем на систему.
        >
        > Второй абзац цитаты, чтобы проверить непрерывную полоску слева.

        #### Код на Swift

        ```swift
        import AppKit

        @MainActor
        final class TranscriptView: NSView {
            static let columnWidth: CGFloat = 700
            func load(_ messages: [Message]) { messages.forEach { append(user: $0) } } // очень длинная строка комментария, которая обязана перенестись внутри блока кода, а не уехать за край
        }
        ```

        И на bash:

        ```bash
        swiftc -O -strict-concurrency=complete -target arm64-apple-macos27.0 Sources/*.swift -o ambo
        ./ambo --version
        ```

        | Модель | Контекст | Ввод, $/М | Вывод, $/М | Комментарий |
        |---|---:|---:|---:|---|
        | Opus 5.5 | 1 000 000 | 15 | 75 | Самая сильная, для оркестратора и тяжёлых задач |
        | Sonnet 5 | 1 000 000 | 3 | 15 | Рабочая лошадь для помощников |
        | Haiku 5 | 200 000 | 0,8 | 4 | Механика: переместить, посчитать, скачать |
        | Gemini 4 Neon | 2 000 000 | 1,25 | 10 | Читает видео и PDF целиком |

        ---

        Картинка ниже вставлена как Markdown с абсолютным путём:

        ![Siri AI, светлая тема](\(screenshots)/siri-ai-light-editorial.png)

        Итог: всё на месте.
        """
    }

    var longAnswer: String {
        var parts = ["# Очень длинный ответ\n"]
        for i in 1...30 {
            parts.append("""
            ### Раздел \(i)

            Абзац номер \(i). Нативное приложение должно выглядеть и вести себя как приложения Apple: Messages, Notes, Siri AI. \
            Никаких рывков, никакой отсебятины, текст читается легко на любой ширине окна, а выделение проходит через все сообщения сразу.

            - пункт \(i).1 с **жирным** словом
            - пункт \(i).2 с `кодом`

            """)
            if i % 6 == 0 {
                parts.append("```python\ndef section_\(i)():\n    return [x * x for x in range(\(i))]\n```\n")
            }
        }
        return parts.joined(separator: "\n")
    }

    func fixture() -> [Message] {
        let three = ["\(screenshots)/2026-12-08 06-05-56.png", "\(screenshots)/siri-ai-light-editorial.png",
                     NSHomeDirectory() + "/.local/share/ambo/handoff/interview-spec.md"]
        let exts = ["mov", "png", "pdf", "txt", "mp3", "jpg", "docx", "swift", "zip", "m4a"]
        let fifty = (1...50).map { "/Users/me/Desktop/Материалы/файл-\($0)-\(String(repeating: "x", count: $0 % 9)).\(exts[$0 % exts.count])" }
        return [
            msg(.user, "Привет! Покажи, как выглядит разметка."),
            msg(.assistant, richAnswer),
            msg(.user, "А почему так? Объясни подробнее этот кусок, мне непонятно, зачем вообще прослойка.",
                quote: "Приложение — это окно, рычаг, прослойка между мной и моделью. Всё, что можно, спихиваем на систему."),
            msg(.assistant, "Потому что всё, что делает система, она делает лучше и быстрее: выделение, поиск, прокрутка.\n\nА приложение остаётся тонким."),
            msg(.user, "Вот три файла, посмотри.", attachments: three),
            msg(.assistant, "Посмотрел. На первом скриншоте Messages, на втором Siri AI, третий файл — спецификация."),
            msg(.user, "", attachments: fifty),
            msg(.user, "И ещё длинное надиктованное сообщение без знаков препинания как я обычно пишу когда диктую в STT и мысль скачет туда сюда а потом возвращается обратно и в конце я передумываю и прошу сделать по-другому\nновая строка после переноса"),
            msg(.assistant, "Ок."),
            msg(.assistant, longAnswer),
        ]
    }

    // MARK: - Offscreen rendering

    func makeWindow(width: CGFloat, height: CGFloat, dark: Bool) -> (NSWindow, TranscriptView) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.isReleasedWhenClosed = false
        let view = TranscriptView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        view.wantsLayer = true
        window.contentView = view
        view.onPreview = { paths, index in print("onPreview(\(paths.count) paths, index \(index))") }
        view.onQuote = { print("onQuote: \($0)") }
        return (window, view)
    }

    /// Pumps what AppKit's display cycle does for an on-screen window: prepare the visible content, lay out the
    /// viewport (twice: attachment views are created on one pass and inserted on the next), display, and wait for
    /// images to decode.
    func settle(_ window: NSWindow, _ view: TranscriptView, timeout: TimeInterval = 3) {
        let deadline = Date().addingTimeInterval(timeout)
        var passes = 0
        repeat {
            let tv = view.debugTextView
            tv.prepareContent(in: tv.visibleRect)
            tv.needsLayout = true
            view.layoutSubtreeIfNeeded()
            tv.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            passes += 1
        } while (ImageLoader.shared.inFlight > 0 || passes < 3) && Date() < deadline
    }

    /// Renders the real layer tree (TextKit 2 draws into per-fragment layers and hosts attachment views there;
    /// cacheDisplay would take AppKit's non-layer drawing path instead and miss them).
    func capture(_ view: NSView, to path: String) {
        autoreleasepool { captureNow(view, to: path) }
    }

    private func captureNow(_ view: NSView, to path: String) {
        guard let layer = view.layer else { return }
        let scale: CGFloat = 2
        let w = Int(view.bounds.width * scale), h = Int(view.bounds.height * scale)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)
        else { return }
        ctx.scaleBy(x: scale, y: scale)
        if view.isFlipped { ctx.translateBy(x: 0, y: view.bounds.height); ctx.scaleBy(x: 1, y: -1) }
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            layer.render(in: ctx)
        }
        guard let image = ctx.makeImage() else { return }
        let rep = NSBitmapImageRep(cgImage: image)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    func scroll(_ view: TranscriptView, to y: CGFloat) {
        view.debugScrollView.contentView.scroll(to: NSPoint(x: 0, y: y))
        view.debugScrollView.reflectScrolledClipView(view.debugScrollView.contentView)
    }

    func renderFixtures() {
        for (width, label) in [(CGFloat(620), "narrow"), (CGFloat(1200), "wide")] {
            for dark in [false, true] { autoreleasepool {
                let height: CGFloat = 1300
                let (window, view) = makeWindow(width: width, height: height, dark: dark)
                view.load(fixture())
                settle(window, view)
                // Pages from the top; the first pages hold every kind of block.
                var y: CGFloat = 0
                var page = 1
                while page <= 5 {
                    scroll(view, to: y)
                    settle(window, view)
                    capture(view, to: "\(outDir)/\(label)-\(dark ? "dark" : "light")-p\(page).png")
                    y += height - 100
                    page += 1
                }
                // Bottom, as after load.
                view.debugTextView.scrollToEndOfDocument(nil)
                settle(window, view)
                capture(view, to: "\(outDir)/\(label)-\(dark ? "dark" : "light")-bottom.png")
                if width == 620 && !dark { checkLayoutInvariants(view) }
                window.close()
            } }
        }
        // Selection across a pill and prose, and a zoomed page.
        let (window, view) = makeWindow(width: 900, height: 1000, dark: false)
        view.load(fixture())
        settle(window, view)
        scroll(view, to: 0)
        let tv = view.debugTextView
        tv.window?.makeFirstResponder(tv)
        tv.setSelectedRange(NSRange(location: 10, length: 260))
        settle(window, view)
        capture(view, to: "\(outDir)/selection-light.png")
        view.zoomIn(); view.zoomIn(); view.zoomIn()
        scroll(view, to: 0)
        settle(window, view)
        capture(view, to: "\(outDir)/zoom-max-ish.png")
        for _ in 0..<12 { view.zoomOut() }
        scroll(view, to: 0)
        settle(window, view)
        capture(view, to: "\(outDir)/zoom-min.png")
        print("zoom bounds: min \(TranscriptView.zoomSizes.first ?? 0) pt, step now \(TranscriptView.zoomStep) (expected 0)")
        if TranscriptView.zoomStep != 0 { failures.append("zoomOut did not clamp at the minimum") }
        view.zoomReset()
        window.close()
    }

    func checkLayoutInvariants(_ view: TranscriptView) {
        let tv = view.debugTextView
        guard let tlm = tv.textLayoutManager, let width = tv.textContainer?.size.width else { return }
        tlm.ensureLayout(for: tlm.documentRange)
        var overflow = 0
        var fragments = 0
        tlm.enumerateTextLayoutFragments(from: tlm.documentRange.location, options: [.ensuresLayout]) { fragment in
            fragments += 1
            for line in fragment.textLineFragments where line.typographicBounds.maxX > width + 1 {
                overflow += 1
            }
            return true
        }
        print("layout: \(fragments) fragments, container width \(width), lines wider than the column: \(overflow)")
        if overflow > 0 { failures.append("\(overflow) lines overflow the column") }
    }

    // MARK: - Context menu and copy

    func checkMenus() {
        let (window, view) = makeWindow(width: 900, height: 800, dark: false)
        view.load(fixture())
        settle(window, view)
        let tv = view.debugTextView
        let event = NSEvent.mouseEvent(with: .rightMouseDown, location: NSPoint(x: 300, y: 600), modifierFlags: [],
                                       timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                       clickCount: 1, pressure: 1)
        // Beside the column (no message under the pointer): Select All alone.
        let beside = NSEvent.mouseEvent(with: .rightMouseDown, location: NSPoint(x: 4, y: 600), modifierFlags: [],
                                        timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                        clickCount: 1, pressure: 1)
        guard let event, let beside else { return }
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        let empty = tv.menu(for: beside)?.items.map(\.title) ?? []
        // On a message with nothing selected: Quote and Copy of that message, as Messages acts on a bubble.
        let onMessage = tv.menu(for: event)?.items.map(\.title) ?? []
        tv.setSelectedRange(NSRange(location: 5, length: 40))
        let selected = tv.menu(for: event)?.items.map(\.title) ?? []
        print("menu without selection, beside the text: \(empty)")
        print("menu without selection, on a message:    \(onMessage)")
        print("menu with selection:    \(selected)")
        if empty != ["Select All"] { failures.append("menu without selection: \(empty)") }
        if onMessage != ["Quote", "Copy", "Select All"] { failures.append("menu on a message: \(onMessage)") }
        if selected != ["Quote", "Copy", "Select All"] { failures.append("menu with selection: \(selected)") }
        let requestor = tv.validRequestor(forSendType: .string, returnType: nil)
        print("Services requestor: \(requestor == nil ? "none" : "PRESENT")")
        if requestor != nil { failures.append("Services still offered") }
        let stock = NSTextView(usingTextLayoutManager: true)
        stock.string = "stock text view"
        stock.isEditable = false
        stock.setSelectedRange(NSRange(location: 0, length: 5))
        print("for contrast, a stock read-only NSTextView offers: \(NSTextView.defaultMenu?.items.map(\.title) ?? [])")
        window.close()
    }

    func checkCopyText() {
        let (window, view) = makeWindow(width: 900, height: 800, dark: false)
        view.load([msg(.assistant, "- один\n- два\n  - вложенный\n\n```swift\nlet a = 1\nlet b = 2\n```\n\n| A | B |\n|---|---|\n| 1 | 2 |\n\nКонец.")])
        settle(window, view)
        let length = view.debugTextView.textStorage?.length ?? 0
        let text = view.plainText(in: [NSRange(location: 0, length: length)])
        let expected = "• один\n• два\n  • вложенный\nlet a = 1\nlet b = 2\n| A | B |\n| --- | --- |\n| 1 | 2 |\nКонец."
        print("copy of the whole message:\n---\n\(text)\n---")
        if text != expected { failures.append("copy text differs from expected:\n\(expected.debugDescription)\n\(text.debugDescription)") }
        window.close()
    }

    /// Tabs in code are shown as spaces and copied as tabs (a selection, Quote, a drag); a selection in the open block of
    /// a streaming answer stays while text comes after it.
    func checkCodeTabsAndStreamingSelection() {
        do {
            let (window, view) = makeWindow(width: 900, height: 800, dark: false)
            // 2026-12-22: a tab before a combining mark raised an exception; a stray quote in a CSV padded every row to the file's size.
            view.load([msg(.assistant, "```\na\t\u{0301}\n\t\u{05B0}\t\n```")])
            let csv = "a,\"" + String(repeating: "x", count: 4_000) + "\nb,c\n" + String(repeating: "1,2\n", count: 2_000)
            let wide = "k," + String(repeating: "y", count: 4_000) + ",z\n" + String(repeating: "1,2,3\n", count: 2_000)
            for c in [csv, wide] where ShownFile.columns(c, tab: false).count > 200_000 { failures.append("a CSV with one long cell grew to \(ShownFile.columns(c, tab: false).count)") }
            if ShownFile.columns("a,b\nccc,d", tab: false) != "a    b\nccc  d" { failures.append("CSV columns no longer line up") }
            view.load([msg(.assistant, "```go\nfunc a() {\n\tif x {\n\t\ty()\n\t}\n}\n```")])
            settle(window, view)
            let length = view.debugTextView.textStorage?.length ?? 0
            let text = view.plainText(in: [NSRange(location: 0, length: length)])
            print("copy of code with tabs: \(text.debugDescription)")
            if text != "func a() {\n\tif x {\n\t\ty()\n\t}\n}" { failures.append("code copied without its tabs: \(text.debugDescription)") }
            window.close()
        }
        let (window, view) = makeWindow(width: 900, height: 700, dark: false)
        view.load([msg(.user, "привет")])
        settle(window, view)
        view.beginAssistant()
        view.appendAssistant("Первые слова ответа, которые он выделяет, пока ответ ещё пишется")
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        let tv = view.debugTextView
        // The first words are drawn 30 ms after they come, later under load: waited for, not guessed at.
        for _ in 0..<40 where !(tv.textStorage?.string ?? "").contains("Первые слова") { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        let picked = ((tv.textStorage?.string ?? "") as NSString).range(of: "Первые слова ответа")
        tv.setSelectedRange(picked)
        for i in 1...5 { view.appendAssistant(" и ещё \(i)"); RunLoop.main.run(until: Date().addingTimeInterval(0.06)) }
        let after = tv.selectedRanges.map(\.rangeValue)
        print("selection while streaming: before \(picked), after \(after)")
        if after != [picked] { failures.append("a selection in the streaming block did not stay (\(picked) → \(after))") }
        view.endAssistant()
        window.close()
    }

    // MARK: - Measurements

    func bigChat() -> [Message] {
        var messages: [Message] = []
        for i in 0..<150 {
            messages.append(msg(.user, "Вопрос номер \(i): как сделать так, чтобы всё работало быстро и без рывков?"))
            var answer = "## Ответ \(i)\n\nВот разбор с кодом и таблицей. " + String(repeating: "Длинный абзац русского текста с **выделением**, `кодом` и [ссылкой](https://example.com). ", count: 6) + "\n\n"
            answer += "```swift\n" + (0..<40).map { "let value\($0) = compute(\($0)) // строка \($0) длинного блока кода" }.joined(separator: "\n") + "\n```\n\n"
            answer += "| Колонка | Значение | Пояснение |\n|---|---:|---|\n" + (0..<8).map { "| ряд \($0) | \($0 * 17) | текст ячейки \($0) |" }.joined(separator: "\n") + "\n\n"
            answer += "- пункт один\n- пункт два\n  - вложенный\n\nИтог."
            messages.append(msg(.assistant, answer))
        }
        return messages
    }

    func residentMB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? Double(info.resident_size) / 1_048_576 : 0
    }

    func measureLoad() {
        let chat = bigChat()
        let chars = chat.reduce(0) { $0 + $1.text.count }
        var times: [Double] = []
        let before = residentMB()
        var keep: [NSWindow] = []
        for _ in 0..<3 {
            let (window, view) = makeWindow(width: 1200, height: 900, dark: false)
            let t0 = CFAbsoluteTimeGetCurrent()
            view.load(chat)
            view.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            times.append((CFAbsoluteTimeGetCurrent() - t0) * 1000)
            keep.append(window)
        }
        let after = residentMB()
        let sorted = times.sorted()
        print(String(format: "load 300 messages (%d chars): first paint %.0f / %.0f / %.0f ms (median %.0f)",
                     chars, times[0], times[1], times[2], sorted[1]))
        print(String(format: "memory: +%.0f MB for 3 loaded 300-message transcripts (resident %.0f MB)", after - before, after))
        if sorted[1] > 150 { failures.append(String(format: "load median %.0f ms > 150 ms", sorted[1])) }
        if let (window, view) = keep.first.map({ ($0, $0.contentView as? TranscriptView) }), let view {
            // Scroll through the whole document once: every fragment laid out and drawn.
            let t0 = CFAbsoluteTimeGetCurrent()
            var y: CGFloat = 0
            let height = view.debugTextView.frame.height
            while y < height {
                scroll(view, to: y)
                view.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                y += 800
            }
            print(String(format: "full scroll-through of the 300-message chat: %.0f ms (%d pages)", (CFAbsoluteTimeGetCurrent() - t0) * 1000, Int(height / 800)))
        }
        keep.forEach { $0.close() }
    }

    var streamSource: String {
        var s = "Сейчас покажу пример.\n\n"
        s += "```swift\n" + (0..<30).map { "let item\($0) = makeItem(index: \($0), name: \"элемент \($0)\")" }.joined(separator: "\n") + "\n```\n\n"
        s += "| Шаг | Время | Комментарий |\n|---|---:|---|\n" + (0..<10).map { "| \($0) | \($0 * 30) мс | всё ровно |" }.joined(separator: "\n") + "\n\n"
        while s.count < 5000 { s += "Абзац потокового текста с **жирным** и `кодом`, который приходит кусками по пятьдесят символов. " }
        return String(s.prefix(5000))
    }

    func measureStreaming() {
        let (window, view) = makeWindow(width: 1200, height: 900, dark: false)
        view.load(bigChat())
        settle(window, view)
        let source = streamSource
        let chunks = stride(from: 0, to: source.count, by: 50).map { i -> String in
            let start = source.index(source.startIndex, offsetBy: i)
            let end = source.index(start, offsetBy: min(50, source.count - i))
            return String(source[start..<end])
        }

        var busy: [Double] = []
        var iterationStart = CFAbsoluteTimeGetCurrent()
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue,
                                                          true, 0) { _, activity in
            let now = CFAbsoluteTimeGetCurrent()
            if activity == .afterWaiting { iterationStart = now } else { busy.append((now - iterationStart) * 1000) }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)

        view.beginAssistant()
        var index = 0
        let t0 = CFAbsoluteTimeGetCurrent()
        // 100 chunks per second, and a display pass every 16 ms like the window server would ask for.
        let feeder = Timer(timeInterval: 0.01, repeats: true) { _ in
            MainActor.assumeIsolated {
                if index < chunks.count { view.appendAssistant(chunks[index]); index += 1 }
            }
        }
        let display = Timer(timeInterval: 1.0 / 60, repeats: true) { _ in
            MainActor.assumeIsolated { window.displayIfNeeded() }
        }
        RunLoop.main.add(feeder, forMode: .common)
        RunLoop.main.add(display, forMode: .common)
        while index < chunks.count { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
        feeder.invalidate()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        view.endAssistant()
        window.displayIfNeeded()
        let wall = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        display.invalidate()
        CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)

        let total = busy.reduce(0, +)
        let worst = busy.max() ?? 0
        let over16 = busy.filter { $0 > 16 }.count
        print(String(format: "streaming %d chars in %d chunks at 100/s: wall %.0f ms, main thread busy %.0f ms (%.0f%%), worst iteration %.1f ms, iterations over 16 ms: %d",
                     source.count, chunks.count, wall, total, total / wall * 100, worst, over16))
        if total / wall > 0.5 { failures.append("streaming keeps the main thread busy over 50%") }
        if worst > 32 { failures.append(String(format: "streaming worst iteration %.1f ms", worst)) }

        // The streamed message must end exactly where the view is (auto-follow) and match a fresh render.
        let clip = view.debugScrollView.contentView
        let gap = view.debugTextView.frame.height - clip.bounds.maxY
        print(String(format: "after streaming, distance from bottom: %.1f pt", gap))
        if abs(gap) > 2 { failures.append(String(format: "auto-scroll did not follow (%.1f pt from bottom)", gap)) }

        let streamed = view.debugTextView.textStorage?.string ?? ""
        let (w2, fresh) = makeWindow(width: 1200, height: 900, dark: false)
        var all = bigChat()
        all.append(msg(.assistant, source))
        fresh.load(all)
        let freshText = fresh.debugTextView.textStorage?.string ?? ""
        let marker = "Сейчас покажу пример."
        let streamedTail = streamed.range(of: marker, options: .backwards).map { String(streamed[$0.lowerBound...]) } ?? ""
        let freshTail = freshText.range(of: marker, options: .backwards).map { String(freshText[$0.lowerBound...]) } ?? "-"
        print("streamed text equals a fresh render of the same message: \(streamedTail == freshTail)")
        if streamedTail != freshTail {
            let a = Array(streamedTail), b = Array(freshTail)
            if let i = (0..<min(a.count, b.count)).first(where: { a[$0] != b[$0] }) {
                print("first difference at \(i): streamed \(String(a[max(0, i - 40)..<min(a.count, i + 40)]).debugDescription)\n  fresh \(String(b[max(0, i - 40)..<min(b.count, i + 40)]).debugDescription)")
            } else { print("lengths \(a.count) vs \(b.count)") }
        }
        if streamedTail != freshTail { failures.append("streamed render differs from fresh render") }
        w2.close()

        // Scrolled up: streaming must not move the view.
        view.beginAssistant()
        settle(window, view)
        scroll(view, to: 2000)
        settle(window, view)
        let y0 = clip.bounds.minY
        for c in chunks.prefix(30) { view.appendAssistant(c) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        settle(window, view)
        view.endAssistant()
        settle(window, view)
        let moved = clip.bounds.minY - y0
        print(String(format: "scrolled-up reader moved by %.1f pt while streaming", moved))
        if abs(moved) > 0.5 { failures.append("view moved while the reader was scrolled up") }
        window.close()
    }

    /// The character at the top of the visible text, and where a character's line now stands from the visible top.
    func topLocation(_ view: TranscriptView) -> Int {
        let tv = view.debugTextView
        guard let tlm = tv.textLayoutManager else { return 0 }
        let clip = view.debugScrollView.contentView
        let p = CGPoint(x: 1, y: clip.bounds.minY + clip.contentInsets.top - tv.textContainerOrigin.y + 1)
        guard let f = tlm.textLayoutFragment(for: p) else { return 0 }
        return tlm.offset(from: tlm.documentRange.location, to: f.rangeInElement.location)
    }

    /// The paragraph's top from the visible top, and its height.
    func lineY(_ view: TranscriptView, _ location: Int) -> (y: CGFloat, height: CGFloat)? {
        let tv = view.debugTextView
        guard let tlm = tv.textLayoutManager, let l = tlm.location(tlm.documentRange.location, offsetBy: location),
              let f = tlm.textLayoutFragment(for: l) else { return nil }
        let clip = view.debugScrollView.contentView
        return (f.layoutFragmentFrame.minY + tv.textContainerOrigin.y - clip.bounds.minY - clip.contentInsets.top, f.layoutFragmentFrame.height)
    }

    /// ⌘+ / ⌘− / ⌘0 keep the reader's place: at the bottom the user stays at the bottom; mid-chat the paragraph at the top
    /// of the view stays at the top (a zoom step jumped toward the top of the chat).
    func checkZoomKeepsPlace() {
        func expect(_ ok: Bool, _ what: String) { if !ok { failures.append(what) } }
        let (window, view) = makeWindow(width: 1200, height: 900, dark: false)
        // A toolbar's worth of top inset, as in the real window.
        view.debugScrollView.automaticallyAdjustsContentInsets = false
        view.debugScrollView.contentInsets = NSEdgeInsets(top: 52, left: 0, bottom: 120, right: 0)
        view.load(bigChat())
        settle(window, view)
        let clip = view.debugScrollView.contentView
        func gapToBottom() -> CGFloat { view.debugTextView.frame.height + 120 - clip.bounds.maxY }
        for (name, act) in [("in", { view.zoomIn() }), ("in", { view.zoomIn() }), ("out", { view.zoomOut() }), ("reset", { view.zoomReset() })] {
            act()
            settle(window, view)
            let gap = gapToBottom()
            print(String(format: "zoom %@ at the bottom: %.1f pt from the bottom", name, gap))
            expect(abs(gap) < 2, String(format: "zoom %@ left the bottom (%.1f pt)", name, gap))
        }
        for y in [CGFloat(9000), 9420, 31000, 31700, 52000] {
            scroll(view, to: y)
            settle(window, view)
            for (name, act) in [("in", { view.zoomIn() }), ("in", { view.zoomIn() }), ("out", { view.zoomOut() }), ("reset", { view.zoomReset() })] {
                let loc = topLocation(view)
                let b = lineY(view, loc) ?? (0, 1)
                act()
                settle(window, view)
                let a = lineY(view, loc) ?? (.infinity, 1)
                // The visible top falls at the same point of the same paragraph (a fraction of its height).
                let fb = -b.y / b.height, fa = -a.y / a.height
                let text = (view.debugTextView.textStorage?.string as NSString?)?.substring(with: NSRange(location: loc, length: 16)) ?? ""
                print(String(format: "zoom %@ mid-chat (from y %.0f): visible top at %.2f of «%@…» before, %.2f after", name, y, fb, text.replacingOccurrences(of: "\n", with: " "), fa))
                expect(abs(fa - fb) < 0.05 || abs(a.y - b.y * a.height / b.height) < 4,
                       String(format: "zoom %@ mid-chat lost the place (%.2f of the paragraph, was %.2f)", name, fa, fb))
            }
        }
        window.close()
    }

    /// A selection made before sending (a quote taken, Select All, a caret at the end) never grows over what is added
    /// after it (the new chips paragraph was painted as one blue selection block right after a send).
    func checkSelectionAfterAppend() {
        func expect(_ ok: Bool, _ what: String) { if !ok { failures.append(what) } }
        let paths = ["/Users/me/.local/share/captures/screenshots/a.png", "/Users/me/.local/share/captures/screenshots/b.png"]
        for scenario in ["last paragraph", "select all", "caret at end", "status line"] {
            let (window, view) = makeWindow(width: 900, height: 700, dark: false)
            view.load([msg(.user, "привет"), msg(.assistant, "Первый абзац ответа.\n\nПоследний абзац, который он выделил.")])
            view.setStatus("Working 0:03", running: true)
            settle(window, view)
            let tv = view.debugTextView
            let text = (tv.textStorage?.string ?? "") as NSString
            let last = text.range(of: "Последний абзац, который он выделил.")
            switch scenario {
            case "last paragraph": tv.setSelectedRange(last)
            case "select all": tv.selectAll(nil)
            case "caret at end": tv.setSelectedRange(NSRange(location: text.length, length: 0))
            default: tv.setSelectedRange(text.range(of: "Working 0:03"))
            }
            let before = tv.selectedRanges.map(\.rangeValue)
            view.setStatus(nil, running: true)
            view.append(user: msg(.user, "вот файлы", attachments: paths))
            view.setStatus("Working 0:04", running: true)
            settle(window, view)
            let storage = tv.textStorage!
            var chipsAt = -1
            storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { v, r, _ in
                if v is ChipsAttachment { chipsAt = r.location }
            }
            let after = tv.selectedRanges.map(\.rangeValue)
            let covers = after.contains { $0.length > 0 && NSLocationInRange(chipsAt, $0) }
            let added = after.contains { $0.length > 0 && NSMaxRange($0) > last.location + last.length + 1 }
            print("selection (\(scenario)) before \(before), after the send \(after); chips at \(chipsAt); covers chips: \(covers)")
            expect(!covers && !added, "selection (\(scenario)) grew over the text added after it")
            if scenario == "last paragraph" { expect(after == before, "the reader's own selection was not kept through the send") }
            window.close()
        }

        // The cause seen in a screen recording: a click that reached the text view on the chips paragraph (its
        // view not placed yet, the row blank) selected the attachment character, and the row then drew as one blue
        // block. A click on an attachment selects nothing; a drag still selects across it.
        let (window, view) = makeWindow(width: 900, height: 700, dark: false)
        view.load([msg(.user, "привет"), msg(.assistant, "Ответ."), msg(.user, "вот файлы", attachments: paths)])
        settle(window, view)
        let tv = view.debugTextView
        guard let tlm = tv.textLayoutManager, let storage = tv.textStorage else { return }
        var chipsAt = -1
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { v, r, _ in
            if v is ChipsAttachment { chipsAt = r.location }
        }
        guard let loc = tlm.location(tlm.documentRange.location, offsetBy: chipsAt), let f = tlm.textLayoutFragment(for: loc) else {
            failures.append("chips paragraph not found"); return
        }
        let frame = f.layoutFragmentFrame
        let o = tv.textContainerOrigin
        func click(_ x: CGFloat, drag toX: CGFloat? = nil) {
            tv.setSelectedRange(NSRange(location: 0, length: 0))
            let p = tv.convert(NSPoint(x: o.x + x, y: o.y + frame.midY), to: nil)
            let q = toX.map { tv.convert(NSPoint(x: o.x + $0, y: o.y + frame.midY), to: nil) } ?? p
            func ev(_ t: NSEvent.EventType, _ at: NSPoint) -> NSEvent {
                NSEvent.mouseEvent(with: t, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            if toX != nil { NSApp.postEvent(ev(.leftMouseDragged, q), atStart: false) }
            NSApp.postEvent(ev(.leftMouseUp, q), atStart: false)
            tv.mouseDown(with: ev(.leftMouseDown, p))
        }
        for x in [CGFloat(20), frame.width - 20] {
            click(x)
            let sel = tv.selectedRanges.map(\.rangeValue)
            print(String(format: "click on the chips paragraph at x %.0f: selection %@", x, "\(sel)"))
            expect(!sel.contains { $0.length > 0 }, String(format: "a click on the chips paragraph (x %.0f) selected it", x))
        }
        click(2, drag: frame.width - 2)
        print("drag across the chips paragraph: selection \(tv.selectedRanges.map(\.rangeValue))")
        window.close()
    }

    /// A user message of file chips only, appended while nothing follows it (the chips stayed blank
    /// until a click). Only what AppKit's own display cycle does runs here (layout, display, the run loop), no
    /// prepareContent: the view must be on screen without any later edit, scroll or click.
    func checkChipsOnlyAppend() {
        let (window, view) = makeWindow(width: 900, height: 700, dark: false)
        view.load([msg(.user, "привет"), msg(.assistant, longAnswer)])
        settle(window, view)
        let paths = ["/Users/me/.local/share/captures/screenshots/a.png", "/Users/me/.local/share/captures/screenshots/b.png"]
        view.append(user: msg(.user, "", attachments: paths))
        var placed = false
        for _ in 0..<5 where !placed {
            view.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            placed = chipsViewInWindow(view)
        }
        print("chips-only message appended: chips view on screen without a click: \(placed)")
        if !placed { failures.append("chips of an attachment-only message not on screen after append") }
        capture(view, to: "\(outDir)/chips-only-append.png")
        window.close()
    }

    /// A 250 MB video sent alone while the model thinks silently: the row was drawn, then
    /// gone from the first «Working 0:01» until the model's first words, because each tick of the status line
    /// re-ended the message's paragraph and TextKit dropped its view. The row must be on screen in the first display
    /// after send and stay, the same view, through every tick, with no extra layout pass between.
    func checkBigVideoWhileWorking() {
        let (window, view) = makeWindow(width: 900, height: 700, dark: false)
        view.load([msg(.user, "привет"), msg(.assistant, longAnswer)])
        settle(window, view)
        let path = "\(outDir)/big-video.mp4"
        FileManager.default.createFile(atPath: path, contents: nil)
        if let h = FileHandle(forWritingAtPath: path) { try? h.truncate(atOffset: 250_000_000); try? h.close() } // sparse: no disk
        defer { try? FileManager.default.removeItem(atPath: path) }
        let t0 = Date()
        view.append(user: msg(.user, "", attachments: [path]))
        view.setStatus("Working 0:00", running: true)
        var first: ChipsView?
        for _ in 0..<5 where first == nil {
            view.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
            first = chipsView(view)
        }
        let ms = Int(Date().timeIntervalSince(t0) * 1000)
        print("big video sent: row on screen after \(ms) ms")
        if first == nil || ms > 100 { failures.append("big video row not on screen at once after send (\(ms) ms)") }
        for tick in 1...3 {
            view.setStatus("Working 0:0\(tick)", running: true)
            view.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let same = first != nil && chipsView(view) === first
            print("status tick \(tick): big video row still on screen, same view: \(same)")
            if !same { failures.append("big video row dropped at status tick \(tick)") }
        }
        // The rest of the turn (the row went as the answer began).
        func work(_ kind: MessageKind, _ text: String = "", tool: ToolStep? = nil) -> Message {
            Message(id: UUID(), role: .assistant, text: text, attachments: [], quote: nil, date: Date(), kind: kind, tool: tool)
        }
        var think = work(.thinking, "Смотрю видео")
        var t1 = work(.tool, tool: step("Read", path, "doc.text"))
        let steps: [(String, () -> Void)] = [
            ("thinking", { view.appendWork(think) }),
            ("thinking grows", { think.text += " целиком."; view.updateWork(think) }),
            ("tool starts", { view.appendWork(t1) }),
            ("tool done", { t1.tool?.output = "ok"; view.updateWork(t1) }),
            ("answer begins", { view.beginAssistant() }),
            ("answer streams", { view.appendAssistant("Посмотрел: ") }),
            ("answer streams more", { view.appendAssistant("в видео полоска под композером.\n\nДальше — исправление.") }),
            ("answer ends", { view.endAssistant() }),
            ("turn ends", { view.endTurn(worked: 4); view.setStatus(nil, running: false) }),
        ]
        for (name, act) in steps {
            act()
            for _ in 0..<3 {
                view.layoutSubtreeIfNeeded(); window.displayIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            }
            let now = chipsView(view)
            print("big video row at «\(name)»: on screen \(now != nil), same view \(now === first)")
            if now == nil { failures.append("big video row gone at «\(name)»") }
        }
        window.close()
    }

    /// While a turn streams (status ticks, thinking, steps starting and finishing, the summary line changing, prose
    /// landing), the text only grows: its height never goes down and back up, which is the feed «twitching» up and down
    /// (instant changes are fine, a back-and-forth is not). The turn's end may fold the work.
    func checkTurnSteadiness() {
        let (window, view) = makeWindow(width: 900, height: 700, dark: false)
        view.load([msg(.user, "привет"), msg(.assistant, longAnswer)])
        settle(window, view)
        var heights: [(String, CGFloat)] = []
        func note(_ what: String) {
            view.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.06))   // past the transcript's own debounces
            view.layoutSubtreeIfNeeded()
            heights.append((what, view.debugTextView.frame.height))
        }
        func work(_ kind: MessageKind, _ text: String = "", tool: ToolStep? = nil) -> Message {
            Message(id: UUID(), role: .assistant, text: text, attachments: [], quote: nil, date: Date(), kind: kind, tool: tool)
        }
        view.append(user: msg(.user, "Почини полоску под композером"))
        note("sent")
        view.setStatus("Working 0:00", running: true); note("status 0")
        var think = work(.thinking, "Смотрю, где рисуется транскрипт")
        view.appendWork(think); note("thinking")
        think.text += " и где стоит композер."; view.updateWork(think); note("thinking grows")
        view.setStatus("Working 0:01", running: true); note("status 1")
        var t1 = work(.tool, tool: step("Ran", "grep -n composer", "terminal", input: "grep -n composer Sources/*.swift"))
        view.appendWork(t1); note("tool 1 starts")
        t1.tool?.output = "WindowPane.swift:55"; view.updateWork(t1); note("tool 1 done")
        view.setStatus("Working 0:02", running: true); note("status 2")
        let t2 = work(.tool, tool: step("Read", "WindowPane.swift", "doc.text", output: "…"))
        view.appendWork(t2); note("tool 2")
        view.beginAssistant(); note("answer begins")
        for chunk in ["Нашёл: ", "транскрипт рисуется ", "до самого низа окна, ", "а композер висит на 14 пт выше."] {
            view.appendAssistant(chunk); note("answer +\(chunk.count)")
        }
        view.endAssistant(); note("answer ends")
        let inTurn = heights.map(\.1)
        var backAndForth: [String] = []
        for i in 1..<inTurn.count where inTurn[i] < inTurn[i - 1] - 0.5 {
            backAndForth.append(String(format: "%@ %.0f→%.0f", heights[i].0, inTurn[i - 1], inTurn[i]))
        }
        print("turn steadiness: heights " + inTurn.map { String(format: "%.0f", $0) }.joined(separator: " "))
        if !backAndForth.isEmpty { failures.append("feed shrinks during a turn (moves back): " + backAndForth.joined(separator: "; ")) }
        view.endTurn(worked: 3)
        view.setStatus(nil, running: false)
        window.close()
    }

    private func chipsView(_ view: TranscriptView) -> ChipsView? {
        guard let storage = view.debugTextView.textStorage else { return nil }
        var found: ChipsView?
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
            if let v = (value as? ChipsAttachment)?.loadedView as? ChipsView, v.window != nil { found = v }
        }
        return found
    }

    private func chipsViewInWindow(_ view: TranscriptView) -> Bool {
        guard let storage = view.debugTextView.textStorage else { return false }
        var found = false
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
            if let chips = value as? ChipsAttachment, chips.loadedView?.window != nil { found = true }
        }
        return found
    }

    // MARK: - Show the work

    let workShots = "/tmp/ambo-night/b-work-shots"

    func step(_ verb: String, _ detail: String, _ symbol: String, input: String = "", output: String? = nil,
              failed: Bool = false) -> ToolStep {
        ToolStep(id: UUID().uuidString, verb: verb, detail: detail, symbol: symbol, failed: failed, input: input, output: output)
    }

    func work(_ kind: MessageKind, _ text: String = "", tool: ToolStep? = nil, at t: Double, base: Date) -> Message {
        Message(id: UUID(), role: .assistant, text: text, attachments: [], quote: nil, date: base.addingTimeInterval(t),
                kind: kind, tool: tool)
    }

    /// One finished turn: the user's question with a quote, thinking, five tools, interim text, more work, the answer.
    func workTurn() -> [Message] {
        let base = Date().addingTimeInterval(-600)
        var user = msg(.user, "> ~/.local/bin добавляется только в ~/.zshrc\n\nПочему aiusage не находится внутри чата?")
        user.date = base
        var interim = msg(.assistant, "Сначала посмотрю, как приложение собирает окружение для Claude Code.")
        interim.date = base.addingTimeInterval(9)
        var answer = msg(.assistant, "Причина нашлась: `~/.local/bin` добавляется только в `~/.zshrc`, а приложение читало окружение без него. Теперь оно читает его так же, как Терминал, и aiusage находится.")
        answer.date = base.addingTimeInterval(60)
        answer.worked = 63
        return [
            user,
            work(.thinking, "**Checking the environment**\n\nThe app spawns claude with an environment read from a login shell; `~/.local/bin` may come only from `.zshrc`.", at: 1, base: base),
            interim,
            work(.tool, tool: step("Read", "Sources/Engine.swift", "doc.text", input: "/Users/me/.local/share/ambo/app/Sources/Engine.swift",
                                   output: "     1\timport Darwin\n     2\timport Foundation\n     3\t// The engines drive the official CLIs"), at: 10, base: base),
            work(.tool, tool: step("Ran", "zsh -l -c 'echo $PATH'", "terminal", input: "# Print PATH of a login shell\nzsh -l -c 'echo $PATH'",
                                   output: "/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin"), at: 14, base: base),
            work(.tool, tool: step("Searched", "\"local/bin\" in ~/.zprofile ~/.zshrc", "magnifyingglass", input: "pattern: local/bin",
                                   output: "/Users/me/.zshrc:12:export PATH=$HOME/.local/bin:$PATH"), at: 20, base: base),
            work(.tool, tool: step("Ran", "grep -n PATH ~/.zprofile", "terminal", input: "grep -n PATH ~/.zprofile", output: "", failed: true), at: 24, base: base),
            work(.tool, tool: step("Edited", "Sources/Engine.swift", "pencil",
                                   input: "/Users/me/.local/share/ambo/app/Sources/Engine.swift\n@@\n-        let shell = \"zsh -l\"\n+        let shell = \"zsh -l -i\"",
                                   output: "The file has been updated."), at: 30, base: base),
            work(.thinking, "**Verifying**\n\nRebuild and check that aiusage resolves.", at: 40, base: base),
            work(.tool, tool: step("Ran", "./build", "terminal", input: "./build", output: "Built Ambo.app 0.1"), at: 45, base: base),
            answer,
        ]
    }

    /// Red and green in the work: a failed step's glyph, and only it, in the system red; an open edit
    /// shows removed lines on a faint red with red text and added lines on a faint green (Claude's Edit as a hunk,
    /// Write as all added, agy's edit as the ACP diff in its output).
    func checkWorkColors() {
        func expect(_ ok: Bool, _ what: String) { if !ok { failures.append(what) } }
        let base = Date().addingTimeInterval(-600)
        var turn = workTurn()
        let write = work(.tool, tool: ToolSummary.claude(id: "w1", name: "Write", input: [
            "file_path": "/tmp/notes.txt", "content": "первая строка\nвторая строка"]), at: 31, base: base)
        var acpStep = ToolSummary.acp(id: "a1", title: "Engine.swift", kind: "edit", name: "replace_file_content",
                                   paths: ["/tmp/Engine.swift"], rawInput: ["TargetFile": "/tmp/Engine.swift"])
        acpStep.output = ToolSummary.acpOutput(content: [["type": "diff", "path": "/tmp/Engine.swift",
                                                       "oldText": "let a = 1", "newText": "let a = 2"]], rawOutput: nil)
        let acp = work(.tool, tool: acpStep, at: 32, base: base)
        turn.insert(contentsOf: [write, acp], at: 8)
        let failedID = turn[6].id, okID = turn[4].id, editID = turn[7].id
        try? FileManager.default.createDirectory(atPath: "/tmp/ambo-night/b-fix-shots", withIntermediateDirectories: true)
        for dark in [false, true] {
            let name = dark ? "dark" : "light"
            let (window, view) = makeWindow(width: 900, height: 1100, dark: dark)
            view.load(turn)
            view.debugToggle("r:" + turn[3].id.uuidString)
            for id in [failedID, editID, write.id, acp.id] { view.debugToggle("s:" + id.uuidString) }
            settle(window, view)
            capture(view, to: "/tmp/ambo-night/b-fix-shots/harness-work-colors-\(name).png")
            let storage = view.debugTextView.textStorage!
            let text = storage.string as NSString

            // The glyph of a row: the first attachment in the row's paragraph, its image drawn and its ink averaged.
            func glyphInk(_ id: UUID) -> (r: CGFloat, g: CGFloat, b: CGFloat)? {
                var found: NSImage?
                storage.enumerateAttribute(.amboWorkToggle, in: NSRange(location: 0, length: storage.length)) { v, r, stop in
                    guard v as? String == "s:" + id.uuidString else { return }
                    storage.enumerateAttribute(.attachment, in: r) { a, _, stop2 in
                        if let img = (a as? NSTextAttachment)?.image { found = img; stop2.pointee = true }
                    }
                    stop.pointee = true
                }
                guard let image = found else { return nil }
                let w = 48, h = 48
                guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
                window.appearance!.performAsCurrentDrawingAppearance {
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
                    image.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
                    NSGraphicsContext.restoreGraphicsState()
                }
                let px = ctx.data!.assumingMemoryBound(to: UInt8.self)
                var r = 0.0, g = 0.0, b = 0.0, n = 0.0
                for i in 0..<(w * h) where px[i * 4 + 3] > 40 {   // secondaryLabelColor is half transparent
                    let a = Double(px[i * 4 + 3])
                    r += Double(px[i * 4]) / a; g += Double(px[i * 4 + 1]) / a; b += Double(px[i * 4 + 2]) / a; n += 1
                }
                return n > 0 ? (CGFloat(r / n), CGFloat(g / n), CGFloat(b / n)) : nil
            }
            func isRed(_ c: (r: CGFloat, g: CGFloat, b: CGFloat)?) -> Bool { c.map { $0.r > 0.75 && $0.g < 0.45 && $0.b < 0.45 } ?? false }
            let failedInk = glyphInk(failedID), okInk = glyphInk(okID)
            print("work colors \(name): failed glyph \(failedInk.map { String(format: "%.2f %.2f %.2f", $0.r, $0.g, $0.b) } ?? "none"), ok glyph \(okInk.map { String(format: "%.2f %.2f %.2f", $0.r, $0.g, $0.b) } ?? "none")")
            expect(isRed(failedInk), "\(name): a failed step's glyph is not red")
            expect(okInk != nil && !isRed(okInk), "\(name): a step that did not fail has a red glyph")
            // Only the glyph: the failed row's words keep their own colours.
            let failedWord = text.range(of: "grep -n PATH ~/.zprofile  failed")
            expect(failedWord.location != NSNotFound
                   && storage.attribute(.foregroundColor, at: failedWord.location, effectiveRange: nil) as? NSColor != NSColor.systemRed,
                   "\(name): the failed row's text turned red")

            func resolved(_ c: Any?) -> NSColor? {
                guard let c = c as? NSColor else { return nil }
                var out: NSColor?
                window.appearance!.performAsCurrentDrawingAppearance { out = c.usingColorSpace(.sRGB) }
                return out
            }
            func line(_ s: String) -> (bg: NSColor?, fg: NSColor?, raw: Any?) {
                let r = text.range(of: s)
                guard r.location != NSNotFound else { return (nil, nil, nil) }
                let mid = r.location + r.length / 2
                return (resolved(storage.attribute(.backgroundColor, at: mid, effectiveRange: nil)),
                        resolved(storage.attribute(.foregroundColor, at: mid, effectiveRange: nil)),
                        storage.attribute(.foregroundColor, at: mid, effectiveRange: nil))
            }
            func soft(_ c: NSColor?, red: Bool) -> Bool {
                guard let c else { return false }
                let hue = red ? c.redComponent > c.greenComponent : c.greenComponent > c.redComponent
                return hue && c.alphaComponent > 0.05 && c.alphaComponent < 0.25
            }
            let cases: [(String, String, Bool)] = [
                ("Edit removed", "-        let shell = \"zsh -l\"", true), ("Edit added", "+        let shell = \"zsh -l -i\"", false),
                ("Write content", "вторая строка", false),
                ("agy removed", "-let a = 1", true), ("agy added", "+let a = 2", false),
            ]
            for (what, s, removed) in cases {
                let l = line(s)
                print("work colors \(name): \(what): background \(l.bg.map { String(format: "%.2f %.2f %.2f a%.2f", $0.redComponent, $0.greenComponent, $0.blueComponent, $0.alphaComponent) } ?? "none")")
                expect(soft(l.bg, red: removed), "\(name): \(what) line lacks its soft \(removed ? "red" : "green") background")
                if removed { expect(l.raw as? NSColor == NSColor.systemRed, "\(name): \(what) text is not system red") }
                else { expect(l.raw as? NSColor != NSColor.systemRed, "\(name): \(what) text is red") }
            }
            // The path and the «@@» line stay plain; so does a step that is not an edit.
            expect(line("@@").bg == nil, "\(name): the hunk line is coloured")
            window.close()
        }
    }

    func storageString(_ view: TranscriptView) -> String { view.debugTextView.textStorage?.string ?? "" }

    func checkWork() {
        try? FileManager.default.createDirectory(atPath: workShots, withIntermediateDirectories: true)
        let turn = workTurn()
        let (window, view) = makeWindow(width: 900, height: 900, dark: true)
        view.load(turn)
        settle(window, view)
        capture(view, to: "\(workShots)/1-finished-collapsed-dark.png")
        var text = storageString(view)
        print("collapsed turn:\n---\n\(text)\n---")
        func expect(_ ok: Bool, _ what: String) { if !ok { failures.append(what) } }
        expect(text.contains("Thought for 8s"), "thinking-only run reads «Thought for 8s»")
        expect(text.contains("Edited 1 file, ran 3 commands, read 1 file, searched once"), "work summary line")
        expect(text.contains("Worked for 1m 3s"), "«Worked for» closes the turn")
        expect(!text.contains("> ~/.local"), "his quote shows as a bar, not «>»")
        expect(!text.contains("zsh -l -c"), "collapsed run hides its rows")
        let copied = view.plainText(in: [NSRange(location: 0, length: (text as NSString).length)])
        expect(copied.hasPrefix("> ~/.local/bin добавляется только в ~/.zshrc\n\nПочему"), "his quote copies back as «> »: \(copied.prefix(80).debugDescription)")

        // Expand the tool run.
        let runKey = turn[3].id
        view.debugToggle("r:" + runKey.uuidString)
        settle(window, view)
        capture(view, to: "\(workShots)/2-finished-expanded-dark.png")
        text = storageString(view)
        expect(text.contains("zsh -l -c 'echo $PATH'"), "expanded run shows its rows")
        expect(text.contains("failed"), "failed step marked")
        expect(!text.contains("/opt/homebrew/sbin"), "rows do not show output until opened")

        // Open one step whole.
        view.debugToggle("s:" + turn[4].id.uuidString)
        settle(window, view)
        capture(view, to: "\(workShots)/3-step-open-dark.png")
        text = storageString(view)
        expect(text.contains("/opt/homebrew/sbin"), "an open step shows its output")
        expect(text.contains("# Print PATH of a login shell"), "an open step shows its input")
        let range = (text as NSString).range(of: "/opt/homebrew/bin:/opt/homebrew/sbin")
        expect(view.plainText(in: [range]) == "/opt/homebrew/bin:/opt/homebrew/sbin", "output text copies as is")

        // Light versions of the same, for comparison.
        let (lw, lv) = makeWindow(width: 900, height: 900, dark: false)
        lv.load(turn)
        lv.debugToggle("r:" + runKey.uuidString)
        lv.debugToggle("s:" + turn[7].id.uuidString)
        settle(lw, lv)
        capture(lv, to: "\(workShots)/3-step-open-light.png")
        lw.close()

        // Collapse again: the text returns to the collapsed form.
        view.debugToggle("s:" + turn[4].id.uuidString)
        view.debugToggle("r:" + runKey.uuidString)
        settle(window, view)
        expect(!storageString(view).contains("zsh -l -c"), "collapse hides the rows again")

        // View ▸ Expand All: everything open, thinking included; and back.
        TranscriptView.toggleShowWork()
        settle(window, view)
        capture(view, to: "\(workShots)/4-show-work-dark.png")
        text = storageString(view)
        expect(text.contains("Rebuild and check that aiusage resolves."), "Show Work opens the thinking")
        expect(text.contains("The app spawns claude with an environment"), "an open thinking shows its own text")
        expect(text.components(separatedBy: "Причина нашлась").count == 2, "prose is not pulled into an open thinking")
        expect(text.contains("./build"), "Show Work opens every run")
        TranscriptView.toggleShowWork()
        settle(window, view)
        expect(!storageString(view).contains("Rebuild and check"), "Show Work off folds again")

        // ⌘-click on a run: all of this chat's work, and the app's own switch untouched; the same click on any of it folds all.
        view.debugToggleAll("r:" + runKey.uuidString)
        settle(window, view)
        expect(storageString(view).contains("Rebuild and check") && storageString(view).contains("./build") && !TranscriptView.showAllWork,
               "⌘-click opens all the work of this chat only")
        view.debugToggleAll("s:" + turn[4].id.uuidString)
        settle(window, view)
        expect(!storageString(view).contains("Rebuild and check") && !TranscriptView.anyWorkOpen, "⌘-click on a step closes all of it")

        // A selection lives inside one message: ⌘A takes the message clicked last, a range past its edge stops at the edge.
        let whole = storageString(view) as NSString
        let word = whole.range(of: "Причина нашлась")
        let tv = view.debugTextView
        tv.setSelectedRange(NSRange(location: word.location, length: 0))
        tv.selectAll(nil)
        let one = tv.selectedRange()
        expect(one.length >= word.length && one.length < whole.length && NSIntersectionRange(one, word).length == word.length,
               "select all takes the message, not the chat")
        tv.setSelectedRange(NSRange(location: word.location, length: whole.length - word.location))
        expect(NSMaxRange(tv.selectedRange()) <= NSMaxRange(one), "a selection stops at its message's end")
        tv.setSelectedRange(NSRange(location: word.location, length: 8))
        expect(view.copyText(in: [tv.selectedRange()]).count == 8, "a selection copies as plain text")
        tv.setSelectedRange(NSRange(location: 0, length: 0))

        // Expand All with a run opened by a click folds it (Collapse All), and only then opens everything (Expand All).
        view.debugToggle("r:" + runKey.uuidString)
        settle(window, view)
        expect(TranscriptView.anyWorkOpen, "a run opened by a click counts as open work")
        TranscriptView.toggleShowWork()
        settle(window, view)
        expect(!TranscriptView.showAllWork && !TranscriptView.anyWorkOpen && !storageString(view).contains("zsh -l -c"),
               "Expand All with a step open collapses all")
        TranscriptView.toggleShowWork()
        settle(window, view)
        expect(TranscriptView.showAllWork, "Expand All with nothing open expands all")
        let shownAll = storageString(view).contains("Rebuild and check")
        view.debugToggle("r:" + runKey.uuidString)
        settle(window, view)
        expect(shownAll && !storageString(view).contains("Rebuild and check"), "under Expand All a click on a run folds it")
        view.debugToggle("r:" + runKey.uuidString)
        settle(window, view)
        expect(storageString(view).contains("Rebuild and check"), "and another opens it")
        TranscriptView.toggleShowWork()
        settle(window, view)
        checkLayoutInvariants(view)
        window.close()
    }

    func checkLiveTurn() {
        let (window, view) = makeWindow(width: 900, height: 700, dark: true)
        func expect(_ ok: Bool, _ what: String) { if !ok { failures.append(what) } }
        let base = Date()
        view.load([msg(.user, "Почему aiusage не находится внутри чата?")])
        view.setStatus("Working 0:00", running: true)
        expect(storageString(view).hasSuffix("Working 0:00"), "«Working» right under his message")
        var thinking = work(.thinking, "**Checking", at: 0, base: base)
        view.appendWork(thinking)
        thinking.text += " the environment**\n\nLooking at how the app spawns claude."
        view.updateWork(thinking)
        view.beginAssistant()
        view.appendAssistant("Сначала посмотрю, как приложение собирает окружение.")
        view.endAssistant()
        let t1 = work(.tool, tool: step("Read", "Sources/Engine.swift", "doc.text"), at: 5, base: base)
        view.appendWork(t1)
        var t2 = work(.tool, tool: step("Ran", "zsh -l -c 'echo $PATH'", "terminal", input: "zsh -l -c 'echo $PATH'"), at: 6, base: base)
        view.appendWork(t2)
        view.setStatus("Working 0:12 · Ran zsh -l -c 'echo $PATH'", running: true)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        settle(window, view)
        capture(view, to: "\(workShots)/5-live-midway-dark.png")
        var text = storageString(view)
        print("live turn:\n---\n\(text)\n---")
        expect(text.hasSuffix("Working 0:12 · Ran zsh -l -c 'echo $PATH'"), "status line stays last")
        expect(text.contains("Ran 1 command, read 1 file"), "the live run's summary counts both steps (one run)")
        expect(text.contains("Сначала посмотрю"), "interim text stays")
        t2.tool?.output = "/opt/homebrew/bin"
        view.updateWork(t2)
        view.beginAssistant()
        view.appendAssistant("Готово.")
        view.endAssistant()
        view.endTurn(worked: 63)
        view.setStatus(nil, running: false)
        settle(window, view)
        capture(view, to: "\(workShots)/6-live-ended-dark.png")
        text = storageString(view)
        // The answer's time packed after it (MessageTimes); with no message of the user's in this chat, none.
        expect(text.range(of: #"Worked for 1m 3s( · [0-9:\x{00A0}\x{202F}APM]+)?  \x{FFFC}\x{FFFC}$"#, options: .regularExpression) != nil,
               "a finished turn ends with «Worked for», its time, Copy and Share (\(text.suffix(30).debugDescription))")
        // The Copy beside it (its glyph alone) takes the turn's prose, both paragraphs, without the work
        // (Share after it shares the same).
        if let s = view.debugTextView.textStorage, s.length > 1,
           let c = s.attribute(.attachment, at: s.length - 2, effectiveRange: nil) as? CodeCopyAttachment,
           let sh = s.attribute(.attachment, at: s.length - 1, effectiveRange: nil) as? ShareAttachment {
            print("answer copy: \(c.code.debugDescription)")
            let want = "Сначала посмотрю, как приложение собирает окружение.\n\nГотово."
            expect(c.code == want && c.iconOnly, "Copy (its glyph) takes the turn's prose: \(c.code.debugDescription)")
            expect(sh.text == want, "Share shares the same")
        } else {
            expect(false, "Copy and Share close the turn")
        }
        expect(!text.contains("Working"), "no «Working» after the turn ended")
        expect(text.contains("Thought for 3s") || text.contains("Thought for"), "thinking settles to «Thought»")
        // A turn whose session keeps background tasks: the engine ends the turn at its result; nothing reopens it.
        view.setStatus(nil, running: false)
        expect(!storageString(view).contains("Working"), "background turn stays finished")
        // The same messages loaded fresh give the same text.
        window.close()
    }

    func checkDecoding() {
        func expect(_ ok: Bool, _ what: String) { if !ok { failures.append(what) } }
        let old = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","role":"assistant","text":"hi","attachments":[],"date":786000000}"#
        let m = try? JSONDecoder().decode(Message.self, from: Data(old.utf8))
        expect(m != nil && m?.kind == nil && m?.tool == nil && m?.worked == nil, "old message decodes")
        var w = msg(.assistant, "")
        w.kind = .tool
        w.tool = step("Ran", "ls", "terminal", input: "ls", output: "a\nb")
        w.worked = 12.5
        let data = try! JSONEncoder().encode(w)
        let back = try? JSONDecoder().decode(Message.self, from: data)
        expect(back?.tool == w.tool && back?.kind == .tool && back?.worked == 12.5, "work message round-trips")
        let plain = try! JSONEncoder().encode(msg(.user, "x"))
        let json = String(decoding: plain, as: UTF8.self)
        expect(!json.contains("kind") && !json.contains("worked"), "a plain message writes no new keys")
        // Every chat file of the user's decodes as messages (read only).
        let dir = NSHomeDirectory() + "/.local/share/ambo/chats"
        var files = 0, decoded = 0
        for name in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where name.hasSuffix(".json") {
            files += 1
            guard let data = FileManager.default.contents(atPath: dir + "/" + name),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let list = object["messages"],
                  let raw = try? JSONSerialization.data(withJSONObject: list) else { continue }
            let dec = JSONDecoder()
            dec.dateDecodingStrategy = .iso8601
            if (try? dec.decode([Message].self, from: raw)) != nil { decoded += 1 }
        }
        print("chat files decoded as messages: \(decoded)/\(files)")
        expect(decoded == files, "every chat file decodes (\(decoded)/\(files))")
    }

    func renderStreamingResult() {
        // A code fence left open mid-stream renders as a code block already.
        let (window, view) = makeWindow(width: 900, height: 700, dark: true)
        view.load([msg(.user, "Покажи код")])
        view.beginAssistant()
        view.appendAssistant("Вот он:\n\n```swift\nlet x = 1\nlet y = 2\nfunc half")
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        settle(window, view)
        capture(view, to: "\(outDir)/streaming-open-fence-dark.png")
        view.endAssistant()
        window.close()
    }
}
