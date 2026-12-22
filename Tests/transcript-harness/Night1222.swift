import AppKit

// The repairs of the night of 2026-12-22 in the transcript: tables' links and VoiceOver, quotes, lists, background turns,
// the window made lower, Return on a run of work.
extension Harness {
    func checkNight() {
        func expect(_ ok: Bool, _ what: String) { print(ok ? "ok   night: \(what)" : "FAIL night: \(what)"); if !ok { failures.append("night: " + what) } }
        func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
        let (window, view) = makeWindow(width: 1000, height: 700, dark: false)
        let tv = view.debugTextView

        // A table: a link in a cell, an empty last heading, <br>.
        view.load([msg(.assistant, "| Name | Link | |\n|---|---|---|\n| a<br>b | [Docs](https://example.com/x) | z |")])
        settle(window, view)
        if let grid = all(view).compactMap({ $0 as? TableGridView }).first {
            var hit: Any?
            for x in stride(from: CGFloat(2), to: grid.bounds.width, by: 4) { for y in stride(from: CGFloat(2), to: grid.bounds.height, by: 4) where hit == nil { hit = grid.link(at: NSPoint(x: x, y: y)) } }
            expect((hit as? URL)?.absoluteString == "https://example.com/x", "a link in a table's cell is found under the pointer")
            let words = (grid.accessibilityChildren() as? [NSAccessibilityElement])?.compactMap { $0.accessibilityLabel() } ?? []
            expect(words.contains("Link: Docs") && words.contains("Name"), "VoiceOver reads the cells with their headings (\(words))")
        } else { expect(false, "the table is drawn") }
        let copied = view.plainText(in: [NSRange(location: 0, length: tv.textStorage?.length ?? 0)])
        expect(copied == "| Name | Link |  |\n| --- | --- | --- |\n| a<br>b | Docs | z |", "a table is copied with all its columns (\(copied.debugDescription))")

        // Two quotes in a row; a word of one.
        view.load([msg(.user, "> first words\n\n> second\n\nmine")])
        settle(window, view)
        expect(MarkdownRenderer.userSegments("> a\n\n> b\n\nc", font: .systemFont(ofSize: 13)).count == 3, "two quotes in a row stay two")
        expect(MarkdownRenderer.userSegments("> a\n> b", font: .systemFont(ofSize: 13)).count == 1, "two lines of one quote stay one")
        let word = ((tv.textStorage?.string ?? "") as NSString).range(of: "words")
        expect(view.copyText(in: [word]) == "words", "a word of a quote is copied as the word (\(view.copyText(in: [word])))")
        let line = ((tv.textStorage?.string ?? "") as NSString).range(of: "first words")
        expect(view.copyText(in: [line]) == "> first words", "its whole line with its mark")

        // A list item that begins with code keeps its number.
        view.load([msg(.assistant, "1. ```sh\n   ls\n   ```\n2. two")])
        settle(window, view)
        expect((tv.textStorage?.string ?? "").contains("1."), "an item that begins with code keeps its number")

        // A reference link whose address comes at the end, streamed.
        view.load([])
        view.beginAssistant()
        view.appendAssistant("See [Docs][1].\n\nMore.\n\n[1]: https://example.com/ref\n")
        view.endAssistant()
        settle(window, view)
        var linked = false
        tv.textStorage?.enumerateAttribute(.link, in: NSRange(location: 0, length: tv.textStorage?.length ?? 0)) { v, _, _ in if (v as? URL)?.path == "/ref" { linked = true } }
        expect(linked, "a reference link is a link after the answer ends")

        // Two background turns that end on work: one run, drawn once.
        func step(_ n: Int) -> Message {
            var m = msg(.assistant, "")
            m.kind = .tool
            m.tool = ToolStep(id: "t\(n)", verb: "Ran", detail: "cmd\(n)", symbol: "terminal")
            return m
        }
        view.load([msg(.user, "go")])
        view.setStatus("Working", running: true)
        view.appendWork(step(1))
        view.endTurn(worked: nil)
        view.setStatus("Working", running: true)
        let second = step(2)
        view.appendWork(second)
        view.updateWork(second)
        pump(window, view, 0.2)
        let drawn = view.plainTextForTests
        expect(drawn.contains("Ran 2 commands") && !drawn.contains("Ran 1 command"), "two background turns draw their work once (\(drawn.debugDescription.suffix(120)))")
        // Three reads of one file.
        let reads = [1, 2, 3].map { n in ToolSummary.claude(id: "r\(n)", name: "Read", input: ["file_path": "/tmp/a.swift", "offset": n * 10, "limit": 10], cwd: "/tmp") }
        let run = WorkRun(items: reads.map { t in var m = msg(.assistant, ""); m.kind = .tool; m.tool = t; return m }, thinkingSeconds: [:], live: false, expanded: false, open: [])
        expect(WorkText.summary(run) == "Read 1 file", "one file read in three parts is one (\(WorkText.summary(run)))")

        // The window made lower at the end keeps the end.
        view.setStatus(nil, running: false)
        view.load((0..<30).map { msg($0 % 2 == 0 ? .user : .assistant, String(repeating: "Line of an answer. ", count: 20)) })
        settle(window, view)
        window.setContentSize(NSSize(width: 1000, height: 420))
        pump(window, view, 0.1)
        expect(view.debugPinned && view.distanceFromBottom < 1, "the window made lower keeps the end in sight (\(view.distanceFromBottom))")
        window.close()
    }
}
