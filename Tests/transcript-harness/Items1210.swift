import AppKit

// Checks for the fixes of the feed: the feed
// does not pull a reader who scrolls up back to the bottom, code blocks copy from everywhere, selection is the
// system's (word, paragraph, drag), quotes in the user's pill.
extension Harness {
    func runOnly(_ names: String) {
        let checks: [String: () -> Void] = ["scroll": checkReaderScrollUp, "shots": renderShots, "code": checkCodeCopy, "select": checkSelection, "quote": checkBubbleQuotes, "narration": checkNarration, "stream": checkStreamSplit, "filechange": checkFileChange, "files": checkFiles, "tabs": checkCodeTabsAndStreamingSelection, "night": checkNight, "load": measureLoad]
        for name in names.split(separator: ",").map(String.init) { checks[name]?() }
        print(failures.isEmpty ? "RESULT: all checks passed" : "RESULT: FAILED\n - " + failures.joined(separator: "\n - "))
        exit(failures.isEmpty ? 0 : 1)
    }

    func pump(_ window: NSWindow, _ view: TranscriptView, _ seconds: Double = 0.05) {
        view.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        view.layoutSubtreeIfNeeded()
    }

    func wheel(_ view: TranscriptView, up: Bool, points: Int32) {
        guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: up ? points : -points,
                               wheel2: 0, wheel3: 0), let event = NSEvent(cgEvent: cg) else { return }
        view.debugScrollView.scrollWheel(with: event)
        // The wheel's scroll may be animated: wait until the clip stands still.
        let clip = view.debugScrollView.contentView
        var last = CGFloat.nan
        for _ in 0..<60 where last != clip.bounds.minY {
            last = clip.bounds.minY
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
    }

    /// Item 4: during a turn, a move up of a few points stays where the reader put it while text streams in; a move
    /// back down to the bottom follows again.
    func checkReaderScrollUp() {
        func expect(_ ok: Bool, _ what: String) { if !ok { failures.append(what) } }
        let (window, view) = makeWindow(width: 900, height: 600, dark: false)
        view.load([msg(.user, "привет"), msg(.assistant, longAnswer)])
        settle(window, view)
        view.append(user: msg(.user, "Ещё"))
        view.setStatus("Working 0:01", running: true)
        view.beginAssistant()
        view.appendAssistant("Первая строка ответа.\n\n")
        pump(window, view)
        let clip = view.debugScrollView.contentView
        let bottom = clip.bounds.minY
        for (label, points) in [("6 pt", Int32(6)), ("40 pt", Int32(40))] {
            wheel(view, up: true, points: points)
            // Offscreen the wheel may not move the clip itself: the reader's move is made by hand, as a gesture would.
            if clip.bounds.minY > bottom - CGFloat(points) + 1 { scroll(view, to: bottom - CGFloat(points)) }
            let readerY = clip.bounds.minY
            for i in 1...8 { view.appendAssistant("Строка \(i) \(label): ещё немного текста, чтобы лента росла.\n\n"); pump(window, view) }
            print(String(format: "reader scroll up %@: stayed at %.0f → %.0f (document %.0f)", label, readerY,
                         clip.bounds.minY, view.debugTextView.frame.height))
            expect(abs(clip.bounds.minY - readerY) < 1, "feed pulled the reader back down after a \(label) move up during a turn")
        }
        // Down to the end without the wheel (the knob, Page Down, Space): the feed follows again too.
        let end = view.debugTextView.frame.height + view.debugScrollView.contentInsets.bottom - clip.bounds.height
        scroll(view, to: end)
        for i in 1...4 { view.appendAssistant("Кноб \(i).\n\n"); pump(window, view) }
        let knobGap = view.debugTextView.frame.height + view.debugScrollView.contentInsets.bottom - clip.bounds.maxY
        print(String(format: "reader back at bottom by the knob: gap %.0f, pinned %@", knobGap, view.debugPinned ? "yes" : "no"))
        expect(knobGap < 13 && view.debugPinned, "back at the bottom by the knob, the feed does not follow new text (gap \(knobGap))")
        wheel(view, up: true, points: 40)
        scroll(view, to: clip.bounds.minY - 40)
        // Back down to the bottom: the feed follows again.
        wheel(view, up: false, points: 4000)
        let maxY = view.debugTextView.frame.height + view.debugScrollView.contentInsets.bottom - clip.bounds.height
        scroll(view, to: maxY)
        for i in 1...4 { view.appendAssistant("Хвост \(i).\n\n"); pump(window, view) }
        let gap = view.debugTextView.frame.height + view.debugScrollView.contentInsets.bottom - clip.bounds.maxY
        print(String(format: "reader back at bottom: gap %.0f, pinned %@", gap, view.debugPinned ? "yes" : "no"))
        expect(gap < 13 && view.debugPinned, "back at the bottom, the feed does not follow new text (gap \(gap))")
        view.endAssistant()
        view.endTurn(worked: 2)
        view.setStatus(nil, running: false)
        window.close()
    }

    /// Clicks in the text view at a point of the text container, as a real click (down, then up from the queue).
    func click(_ window: NSWindow, _ view: TranscriptView, at point: NSPoint, count: Int = 1, dragTo: NSPoint? = nil) {
        let tv = view.debugTextView
        let o = tv.textContainerOrigin
        let p = tv.convert(NSPoint(x: o.x + point.x, y: o.y + point.y), to: nil)
        let q = dragTo.map { tv.convert(NSPoint(x: o.x + $0.x, y: o.y + $0.y), to: nil) } ?? p
        func ev(_ t: NSEvent.EventType, _ at: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(with: t, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1)!
        }
        if dragTo != nil { NSApp.postEvent(ev(.leftMouseDragged, q), atStart: false) }
        NSApp.postEvent(ev(.leftMouseUp, q), atStart: false)
        tv.mouseDown(with: ev(.leftMouseDown, p))
    }

    /// The layout frame (container terms) of the paragraph holding a storage location.
    func paragraphFrame(_ view: TranscriptView, _ location: Int) -> CGRect? {
        let tv = view.debugTextView
        guard let tlm = tv.textLayoutManager, let loc = tlm.location(tlm.documentRange.location, offsetBy: location),
              let f = tlm.textLayoutFragment(for: loc) else { return nil }
        return f.layoutFragmentFrame
    }

    /// Items 2 and 10: every code block, in an answer and in open steps, has its Copy; a click on the
    /// code itself copies nothing (only Copy does, 2026-12-20); a selection of a block copies its lines and nothing of the
    /// control.
    func checkCodeCopy() {
        func expect(_ ok: Bool, _ what: String) { if !ok { failures.append(what) } }
        let pb = TranscriptView.pasteboard
        let (window, view) = makeWindow(width: 900, height: 1400, dark: false)
        view.load(shotsChat())
        settle(window, view)
        let tv = view.debugTextView
        guard let storage = tv.textStorage else { return }
        var blocks: [(range: NSRange, copy: CodeCopyAttachment)] = []
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { v, r, _ in
            if let c = v as? CodeCopyAttachment { blocks.append(((storage.string as NSString).paragraphRange(for: r), c)) }
        }
        expect(blocks.count == 3, "answer: \(blocks.count) code blocks with Copy, expected 3")
        for (i, b) in blocks.enumerated() {
            pb.clearContents()
            guard let frame = paragraphFrame(view, b.range.location) else { continue }
            click(window, view, at: NSPoint(x: frame.minX + 30, y: frame.maxY - 14))
            let got = pb.string(forType: .string) ?? ""
            print("code block \(i): click copied \(got.count) chars, \(got == b.copy.code ? "the block" : "OTHER: " + got.prefix(40))")
            expect(got.isEmpty, "a click on code block \(i) copied over the clipboard")
            let body = NSRange(location: b.range.location, length: b.range.length - (NSMaxRange(b.range) < storage.length ? 1 : 0))
            let selected = view.plainText(in: [body])
            expect(selected == b.copy.code, "selection of code block \(i) copies «\(selected)», not the code")
        }
        // Inline code: the click selects it and copies it.
        var inline = NSRange(location: NSNotFound, length: 0)
        storage.enumerateAttribute(.amboInlineCode, in: NSRange(location: 0, length: storage.length)) { v, r, stop in
            if v as? Bool == true { inline = r; stop.pointee = true }
        }
        if inline.location != NSNotFound {
            pb.clearContents()
            var actual = NSRange()
            let screen = tv.firstRect(forCharacterRange: inline, actualRange: &actual)
            let local = tv.convert(window.convertFromScreen(screen), from: nil)
            let o = tv.textContainerOrigin
            click(window, view, at: NSPoint(x: local.midX - o.x, y: local.midY - o.y))
            let got = pb.string(forType: .string) ?? ""
            print("inline code click: copied «\(got)», selection \(tv.selectedRange())")
            expect(got.isEmpty, "a click on inline code copied over the clipboard")
        }
        // A click on ordinary prose copies nothing.
        pb.clearContents()
        click(window, view, at: NSPoint(x: 40, y: 10))
        expect(pb.string(forType: .string) == nil, "a click on prose wrote the pasteboard")
        window.close()

        // Open steps: input and output each with a Copy holding exactly that text.
        let ran = Message(id: UUID(), role: .assistant, text: "", attachments: [], quote: nil, date: Date(), kind: .tool,
                          tool: step("Ran", "date", "terminal", input: "date\n", output: "Thu Dec 10\n"))
        let (w2, v2) = makeWindow(width: 900, height: 600, dark: false)
        v2.load([msg(.user, "?"), ran, msg(.assistant, "Готово.")])
        v2.debugToggle("r:" + ran.id.uuidString)
        v2.debugToggle("s:" + ran.id.uuidString)
        settle(w2, v2)
        var codes: [String] = []
        if let st = v2.debugTextView.textStorage {
            st.enumerateAttribute(.attachment, in: NSRange(location: 0, length: st.length)) { v, _, _ in
                if let c = v as? CodeCopyAttachment { codes.append(c.code) }
            }
        }
        print("open step copies: \(codes)")
        expect(codes == ["date", "Thu Dec 10"], "open step: Copy controls hold \(codes)")
        w2.close()
    }

    /// Selection is macOS's own (replacing the custom double click of
    /// 317d262): a double click takes the word, a triple click the paragraph, both exactly the ranges a plain
    /// NSTextView proposes for the same text (the reference), nothing is copied by a click alone, and a drag takes
    /// the characters between its ends; prose, a code block, the user's pill, a list item.
    func checkSelection() {
        func expect(_ ok: Bool, _ what: String) { if !ok { failures.append(what) } }
        let pb = TranscriptView.pasteboard
        let (window, view) = makeWindow(width: 900, height: 1400, dark: false)
        view.load(shotsChat() + [msg(.user, "Вот мой вопрос\nво две строки."), msg(.assistant, "- пункт один\n- пункт два")])
        settle(window, view)
        let tv = view.debugTextView
        guard let storage = tv.textStorage else { return }
        let text = storage.string as NSString
        // The system's answer for the same characters: a plain TextKit 2 text view, nothing overridden.
        let reference = NSTextView(usingTextLayoutManager: true)
        reference.textStorage?.setAttributedString(storage)
        let o = tv.textContainerOrigin
        func point(_ location: Int) -> NSPoint {
            var actual = NSRange()
            let screen = tv.firstRect(forCharacterRange: NSRange(location: location, length: 1), actualRange: &actual)
            let local = tv.convert(window.convertFromScreen(screen), from: nil)
            return NSPoint(x: local.midX - o.x, y: local.midY - o.y)
        }
        let sentinel = "pasteboard untouched"
        let cases: [(needle: String, offset: Int, word: String)] = [
            ("идёт отдельным", 7, "отдельным"),
            ("window.title", 2, ""),
            ("gubwox", 2, ""),
            ("во две", 1, "во"),
            ("пункт два", 7, "два"),
        ]
        for c in cases {
            let r = text.range(of: c.needle)
            guard r.location != NSNotFound else { failures.append("select: «\(c.needle)» not in the text"); continue }
            let at = r.location + c.offset
            for (clicks, granularity) in [(2, NSSelectionGranularity.selectByWord), (3, .selectByParagraph)] {
                pb.clearContents()
                pb.setString(sentinel, forType: .string)
                tv.setSelectedRange(NSRange(location: 0, length: 0))
                click(window, view, at: point(at), count: clicks)
                let sel = tv.selectedRanges.map(\.rangeValue)
                let want = reference.selectionRange(forProposedRange: NSRange(location: at, length: 0), granularity: granularity)
                print("\(clicks) clicks on «\(c.needle)»: selection \(sel) «\(sel.first.map { text.substring(with: $0) } ?? "")», system \(want)")
                expect(sel == [want], "\(clicks) clicks on «\(c.needle)» selected \(sel), the system takes \(want)")
                if clicks == 2, !c.word.isEmpty {
                    expect(sel.first.map { text.substring(with: $0) } == c.word, "double click on «\(c.needle)» did not take the word «\(c.word)»")
                }
                expect(pb.string(forType: .string) == sentinel, "\(clicks) clicks on «\(c.needle)» wrote the pasteboard")
                if clicks == 3 {
                    // ⌘C after it (the copy path the app had before 317d262) gives the visible text alone.
                    tv.copy(nil)
                    let got = pb.string(forType: .string) ?? ""
                    print("  ⌘C: «\(got)»")
                    expect(!got.isEmpty && !got.unicodeScalars.contains { [0xFFFC, 0x2028, 0x2029].contains($0.value) },
                           "⌘C after 3 clicks on «\(c.needle)» gave «\(got)»")
                }
            }
        }
        // A drag inside one paragraph of prose takes exactly the characters between its ends.
        let r = text.range(of: "идёт отдельным")
        if r.location != NSNotFound {
            tv.setSelectedRange(NSRange(location: 0, length: 0))
            click(window, view, at: point(r.location), dragTo: point(r.location + 9))
            let sel = tv.selectedRanges.map(\.rangeValue)
            print("drag over «идёт отде»: selection \(sel) «\(sel.first.map { text.substring(with: $0) } ?? "")»")
            expect(sel.count == 1 && sel[0].length >= 8 && sel[0].length <= 10 && abs(sel[0].location - r.location) <= 1,
                   "drag over «идёт отде» selected \(sel)")
        }
        window.close()
    }

    /// Item 1: the user's message with quotes is one pill of parts (quote blocks and the user's words); copied whole it gives back
    /// the user's text with the «> » lines and the blank lines around them; after the column narrows every part keeps the
    /// pill's one left edge.
    func checkBubbleQuotes() {
        func expect(_ ok: Bool, _ what: String) { if !ok { failures.append(what) } }
        let source = "> Первая строка цитаты\n> вторая строка\n\nМой ответ\nв две строки\n\n> ещё цитата\n\nИ конец."
        let (window, view) = makeWindow(width: 900, height: 600, dark: false)
        view.load([msg(.assistant, "Вопрос."), msg(.user, source)])
        settle(window, view)
        let tv = view.debugTextView
        guard let storage = tv.textStorage else { return }
        var parts: [(NSRange, BlockInfo)] = []
        storage.enumerateAttribute(.amboBlock, in: NSRange(location: 0, length: storage.length)) { v, r, _ in
            if let b = v as? BlockInfo, b.kind == .userBubble { parts.append((r, b)) }
        }
        print("pill parts: " + parts.map { "\($0.1.isBubbleQuote ? "quote" : "text")\($0.1.opensBubble ? "^" : "")\($0.1.closesBubble ? "$" : "")" }.joined(separator: " "))
        expect(parts.map(\.1.isBubbleQuote) == [true, false, true, false], "pill parts are not quote, text, quote, text")
        expect(parts.first?.1.opensBubble == true && parts.last?.1.closesBubble == true
               && parts.dropFirst().allSatisfy { !$0.1.opensBubble } && parts.dropLast().allSatisfy { !$0.1.closesBubble },
               "pill parts do not open and close it once")
        if let first = parts.first, let last = parts.last {
            let whole = NSRange(location: first.0.location, length: NSMaxRange(last.0) - first.0.location)
            let copied = view.plainText(in: [whole]).trimmingCharacters(in: .whitespacesAndNewlines)
            expect(copied == source, "pill copies «\(copied)», not his text")
        }
        // Narrower: the parts move together.
        window.setContentSize(NSSize(width: 560, height: 600))
        view.frame = NSRect(x: 0, y: 0, width: 560, height: 600)
        settle(window, view)
        var lefts: [CGFloat] = []
        storage.enumerateAttribute(.amboBlock, in: NSRange(location: 0, length: storage.length)) { v, r, _ in
            guard let b = v as? BlockInfo, b.kind == .userBubble,
                  let p = storage.attribute(.paragraphStyle, at: r.location, effectiveRange: nil) as? NSParagraphStyle else { return }
            lefts.append(p.headIndent - (b.isBubbleQuote ? TranscriptMetrics.bubbleQuoteTextInset * b.scale : 0))
        }
        print("pill parts' left edges after narrowing: \(lefts)")
        expect(Set(lefts).count == 1, "pill parts disagree on the left edge after the column narrowed: \(lefts)")
        capture(view, to: (ProcessInfo.processInfo.environment["SHOTS"] ?? "/tmp/ambo-shots") + "/quote-narrow-light.png")
        window.close()
    }

    /// Item 5: the model's words that streamed as thinking (narration) leave the run of work and stand as prose, in
    /// the three shapes ChatController produces: after reasoning in the same piece, alone after a step, alone at the
    /// start of a run.
    func checkNarration() {
        func expect(_ ok: Bool, _ what: String) { if !ok { failures.append(what) } }
        func work(_ kind: MessageKind, _ text: String = "", tool: ToolStep? = nil) -> Message {
            Message(id: UUID(), role: .assistant, text: text, attachments: [], quote: nil, date: Date(), kind: kind, tool: tool)
        }
        let words = "Ватага переоткрыта; проверь шесть пунктов: 1. алерты, 2. значки."
        func visibleOutsideWork(_ view: TranscriptView, _ text: String) -> Bool {
            guard let storage = view.debugTextView.textStorage else { return false }
            let r = (storage.string as NSString).range(of: text)
            guard r.location != NSNotFound else { return false }
            return storage.attribute(.amboWork, at: r.location, effectiveRange: nil) == nil
        }
        for shape in ["after reasoning", "alone after a step", "alone opening a run"] {
            let (window, view) = makeWindow(width: 900, height: 700, dark: false)
            view.load([msg(.user, "Почини алерты")])
            view.setStatus("Working 0:01", running: true)
            if shape == "alone opening a run" {
                view.beginAssistant(); view.appendAssistant("Начинаю."); view.endAssistant()
            } else {
                view.appendWork(work(.tool, tool: step("Ran", "make", "terminal", input: "make", output: "ok")))
            }
            var think = work(.thinking, shape == "after reasoning" ? "Checking the hook.\n\n" : "")
            view.appendWork(think)
            think.text += words
            view.updateWork(think)
            pump(window, view, 0.12)
            // What ChatController does on `narration`.
            if shape == "after reasoning" {
                think.text = "Checking the hook.\n\n"
                view.updateWork(think)
            } else {
                view.removeWork(think.id)
            }
            view.beginAssistant(); view.appendAssistant(words); view.endAssistant()
            view.appendWork(work(.tool, tool: step("Ran", "make test", "terminal", input: "make test", output: "ok")))
            pump(window, view, 0.12)
            view.endTurn(worked: 5)
            view.setStatus(nil, running: false)
            pump(window, view, 0.12)
            let text = view.debugTextView.textStorage?.string ?? ""
            print("narration, \(shape):\n---\n\(text)\n---")
            expect(visibleOutsideWork(view, words), "narration \(shape): the words are not shown as prose")
            expect((text as NSString).range(of: words).location == (text as NSString).range(of: words, options: .backwards).location,
                   "narration \(shape): the words are shown twice")
            expect(!text.contains("\n\n"), "narration \(shape): an empty paragraph is left behind")
            window.close()
        }
    }
}
