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
        checkCodeTabsAndStreamingSelection()
        checkChipsOnlyAppend()
        checkBigVideoWhileWorking()
        checkTurnSteadiness()
        checkChipsZoom()
        checkZoomKeepsPlace()
        checkSelectionAfterAppend()
        checkDecoding()
        checkReaderScrollUp()
        checkStreamSplit()
        checkFileChange()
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

    // MARK: - Context menu and copy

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

    func step(_ verb: String, _ detail: String, _ symbol: String, input: String = "", output: String? = nil,
              failed: Bool = false) -> ToolStep {
        ToolStep(id: UUID().uuidString, verb: verb, detail: detail, symbol: symbol, failed: failed, input: input, output: output)
    }

    func work(_ kind: MessageKind, _ text: String = "", tool: ToolStep? = nil, at t: Double, base: Date) -> Message {
        Message(id: UUID(), role: .assistant, text: text, attachments: [], quote: nil, date: base.addingTimeInterval(t),
                kind: kind, tool: tool)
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
}
