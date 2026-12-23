// A scripted run of the shell, built only with the stand-ins (STUBS=1) and started only when AMBO_SELFTEST is set:
// it drives the real windows, composer, store and menus in-process and logs facts and «STEP name window=N» lines to
// $AMBO_SELFTEST_LOG, so a script beside it can take a screenshot of each state with `screencapture -l`.
import AppKit
import Quartz

/// Made by AppDelegate after launch when this file is in the build (NSClassFromString); starts nothing without
/// AMBO_SELFTEST.
@objc(AmboSelfTest) final class SelfTestHook: NSObject {
    override init() {
        super.init()
        MainActor.assumeIsolated { SelfTest.startOnce() }
    }
}

@MainActor enum SelfTest {
    private static var started = false
    private static let env = ProcessInfo.processInfo.environment
    private static var logURL: URL { URL(fileURLWithPath: env["AMBO_SELFTEST_LOG"] ?? "/tmp/ambo-selftest.log") }

    static func startOnce() {
        guard !started, let mode = env["AMBO_SELFTEST"] else { return }
        started = true
        try? Data().write(to: logURL)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            switch mode {
            case "reload": await reload()
            case "hold": log("HOLD"); try? await Task.sleep(for: .seconds(10))
            case "repro": await Stress.repro()
            case "stress": await Stress.stress(kill: false)
            case "stress-kill": await Stress.stress(kill: true)
            case "verify": await Stress.verify()
            case "open": await openCheck()
            case "title": await titleCheck()
            case "drafts": await draftsCheck()
            case "drafts-check": await draftsAfterRelaunch()
            case "resume": await resumeCheck()
            case "attach": await attachCheck()
            case "zoom": await zoomCheck()
            case "perf": await Perf.run()
            case "perf-switch": await Perf.runSwitch()
            case "sidebar": await sidebarCheck()
            case "list": await listCheck()
            case "options-close": await optionsCloseCheck()
            case "titleline": await titleLineCheck()
            case "fresh": await freshCheck()
            case "sidebar-shot": await sidebarShot()
            case "status": await statusCheck()
            case "basics1212": await Basics1212.run()
            case "night1212": await Night1212.run()
            case "night1213": await Night1213.run()
            case "feat1212": await Feat1212.run()
            case "filter1213": await Filter1213.run()
            case "times1213": await Times1213.run()
            case "dock1213": await Dock1213.run()
            case "cliupdates1216": await CLIUpdates1216.run()
            case "caret1216": await Caret1216.run()
            case "review1213": await Review1213.run()
            case "review2": await Review2.run()
            case "updates1213": await Updates1213.run()
            case "helpers1213": await Helpers1213.run()
            case "compact1213": await Compact1213.run()
            case "review1217": await Review1217.run()
            case "roast1220": await Roast1220.run()
            case "answers1223": await Answers1223.run()
            case "slash1213": await Slash1213.run()
            case "debug1213": await Debug1213.run()
            case "restart1214": await Restart1214.run()
            case "jump1215": await Jump1215.run()
            default: await run()
            }
            log("DONE")
            try? await Task.sleep(for: .seconds(0.5))
            NSApp.terminate(nil)
        }
    }

    static func log(_ s: String) {
        guard let h = try? FileHandle(forWritingTo: logURL) else { return }
        h.seekToEndOfFile()
        h.write(Data((s + "\n").utf8))
        try? h.close()
    }

    private static func step(_ name: String, _ windows: [NSWindow?]) async {
        log("STEP \(name) window=" + windows.compactMap { $0.map { "\($0.windowNumber)" } }.joined(separator: ","))
        try? await Task.sleep(for: .seconds(1.6))
    }

    private static func wait(_ seconds: Double, until: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if until() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return until()
    }

    private static var main: MainWindowController? { (NSApp.delegate as? AppDelegate)?.main }

    private static func dump(_ m: NSMenu, _ indent: String = "") -> [String] {
        m.items.flatMap { it -> [String] in
            let key = it.keyEquivalent.isEmpty ? "" : " [\(it.keyEquivalentModifierMask.rawValue >> 16):\(it.keyEquivalent.unicodeScalars.map { String($0.value, radix: 16) }.joined())]"
            let line = indent + (it.isSeparatorItem ? "---" : it.title + key + (it.isHidden ? " (hidden)" : ""))
            return [line] + (it.submenu.map { dump($0, indent + "  ") } ?? [])
        }
    }

    /// AMBO_SELFTEST=sidebar: the sidebar's widths, the magnet through the split controller's own delegate method, the
    /// bounds AppKit keeps, and the cut of the maximum in a narrow window; a STEP at the narrowest, ideal and widest.
    private static func sidebarCheck() async {
        guard let m = main, let w = m.window else { log("FAIL no main window"); return }
        let s = m.split.widths, sv = m.split.splitView
        let side = m.split.splitViewItems[0]
        func width() -> Int { Int(side.viewController.view.frame.width) }
        log("widths min=\(Int(s.min)) ideal=\(Int(s.ideal)) max=\(Int(s.max)) item=\(Int(side.minimumThickness))-\(Int(side.maximumThickness)) window=\(Int(w.frame.width)) minSize=\(Int(w.minSize.width)) sidebar=\(width())")
        // A window as wide as a MacBook screen (1728), so every width fits.
        w.setFrame(NSRect(x: w.frame.minX, y: w.frame.minY, width: 1728, height: w.frame.height), display: true)
        try? await Task.sleep(for: .seconds(0.4))
        log("wide window=\(Int(w.frame.width)) item max=\(Int(side.maximumThickness))")
        for p in [s.ideal - 11, s.ideal - 10, s.ideal - 3, s.ideal + 7, s.ideal + 10, s.ideal + 11, s.min + 5, s.max - 5] {
            log("drag \(Int(p)) -> \(Int(m.split.splitView(sv, constrainSplitPosition: p, ofSubviewAt: 0)))")
        }
        for (name, p) in [("narrowest", s.min - 40), ("ideal", s.ideal), ("widest", s.max + 80)] {
            sv.setPosition(p, ofDividerAt: 0)
            try? await Task.sleep(for: .seconds(0.5))
            log("\(name) asked \(Int(p)) sidebar=\(width())")
            await step(name, [w])
        }
        // The first window's width (a third of it holds the ideal): the widest the sidebar goes there.
        w.setFrame(NSRect(x: w.frame.minX, y: w.frame.minY, width: 1084, height: w.frame.height), display: true)
        try? await Task.sleep(for: .seconds(0.4))
        sv.setPosition(s.max, ofDividerAt: 0)
        try? await Task.sleep(for: .seconds(0.5))
        log("first window=\(Int(w.frame.width)) max=\(Int(side.maximumThickness)) sidebar=\(width())")
        await step("widest-in-first-window", [w])
        // The narrowest window: the sidebar's maximum falls to what the whole chat leaves, the magnet goes quiet.
        w.setFrame(NSRect(x: w.frame.minX, y: w.frame.minY, width: w.minSize.width + 30, height: w.frame.height), display: true)
        try? await Task.sleep(for: .seconds(0.4))
        sv.setPosition(s.max, ofDividerAt: 0)
        try? await Task.sleep(for: .seconds(0.4))
        log("narrow window=\(Int(w.frame.width)) max=\(Int(side.maximumThickness)) sidebar=\(width()) drag \(Int(s.ideal - 2)) -> \(Int(m.split.splitView(sv, constrainSplitPosition: s.ideal - 2, ofSubviewAt: 0)))")
    }

    private static func frames() {
        guard let w = main?.window else { return }
        let v = w.screen?.visibleFrame ?? .zero
        log("screen visible=\(v) window=\(w.frame) min=\(w.minSize) paneMin=\(ChatPane.minimumWidth)x\(ChatPane.minimumHeight)")
        // Visible frames of other Macs at their default scaling (menu bar 33-37 pt; Dock hidden or at the side).
        let screens: [(String, NSRect)] = [("13in Air 1470x956", NSRect(x: 0, y: 0, width: 1470, height: 919)),
                                           ("14in Pro 1512x982", NSRect(x: 0, y: 0, width: 1512, height: 944)),
                                           ("16in Pro 1728x1117", NSRect(x: 0, y: 0, width: 1728, height: 1079)),
                                           ("24in iMac 2240x1260", NSRect(x: 0, y: 0, width: 2240, height: 1235))]
        for (n, vf) in screens {
            let paneW = WindowGeometry.paneMinimumWidth(column: TranscriptView.baseColumnWidth, margin: TranscriptView.sideMargin,
                                                        pane: ChatPane.minimumWidth)
            let minimum = WindowGeometry.minimum(paneWidth: paneW, paneHeight: ChatPane.minimumHeight, sidebar: main?.split.widths.min, divider: 1,
                                                 visible: vf.size)
            let f = WindowGeometry.firstFrame(visible: vf, minimum: minimum)
            log("geometry \(n): first=\(Int(f.width))x\(Int(f.height)) at \(Int(f.minX)),\(Int(f.minY)) min=\(Int(minimum.width))x\(Int(minimum.height)) share=\(Int(f.width * 100 / vf.width))%x\(Int(f.height * 100 / vf.height))%")
        }
    }

    /// A big video sent alone (AMBO_SELFTEST_FILE; AMBO_STUB_DELAY holds the fake model silent first, as a real one
    /// thinks): its row must be on screen at once and stay through the silent «Working» seconds.
#if !STUB_TRANSCRIPT
    private static func attachCheck() async {
        guard let m = main, let w = m.window else { log("FAIL no main window"); return }
        let pane = m.pane, composer = pane.composer
        composer.addFiles([env["AMBO_SELFTEST_FILE"] ?? ""])
        try? await Task.sleep(for: .seconds(Double(env["AMBO_SELFTEST_WAIT"] ?? "1") ?? 1))
        composer.textView.string = env["AMBO_SELFTEST_TEXT"] ?? ""
        composer.textView.didChangeText()
        log("STEP before window=\(w.windowNumber)")
        let t0 = Date()
        composer.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        func row() -> NSView? {
            guard let storage = pane.transcript.debugTextView.textStorage else { return nil }
            var found: NSView?
            storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
                if let v = (value as? ChipsAttachment)?.loadedView, v.window != nil { found = v }
            }
            return found
        }
        _ = await wait(3) { row() != nil }
        log("row on screen after \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
        var gone = 0, samples = 0
        while Date().timeIntervalSince(t0) < 3 {
            samples += 1
            if row() == nil { gone += 1 }
            try? await Task.sleep(for: .milliseconds(20))
        }
        log("row missing in \(gone) of \(samples) samples over 3 s of «Working»\(gone > 0 ? " FAIL" : "")")
    }

    /// Thumbnails at every zoom step, in the transcript and in the composer (AMBO_SELFTEST_FILES, colon-separated).
    private static func zoomCheck() async {
        guard let m = main, let w = m.window else { log("FAIL no main window"); return }
        let pane = m.pane, composer = pane.composer
        let files = (env["AMBO_SELFTEST_FILES"] ?? "").split(separator: ":").map(String.init)
        composer.addFiles(files)
        composer.textView.string = "Files"
        composer.textView.didChangeText()
        composer.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try? await Task.sleep(for: .seconds(1))
        composer.addFiles(files)
        let base = TranscriptView.defaultZoomStep
        for step in [base, base + 1, base + 2, base + 3, base - 1, base - 2, base] {
            TranscriptView.setZoomStep(step)
            try? await Task.sleep(for: .seconds(1.5))
            log("STEP zoom-\(Int(TranscriptView.zoomPercents[TranscriptView.zoomStep])) window=\(w.windowNumber)")
            try? await Task.sleep(for: .seconds(1))
        }
    }

#else
    private static func attachCheck() async { log("attach needs the real transcript") }
    private static func zoomCheck() async { log("zoom needs the real transcript") }
#endif
    private static func run() async {
        guard let m = main, let w = m.window else { log("FAIL no main window"); return }
        let pane = m.pane, composer = pane.composer
        frames()
        await step("launch", [w])

        // Sidebar toggle keeps the frame.
        let before = w.frame
        m.split.toggleSidebar(nil)
        try? await Task.sleep(for: .seconds(0.8))
        log("sidebar hidden: frame \(w.frame == before ? "unchanged" : "CHANGED \(before) -> \(w.frame)")")
        await step("sidebar-hidden", [w])
        m.split.toggleSidebar(nil)
        try? await Task.sleep(for: .seconds(0.8))
        log("sidebar shown: frame \(w.frame == before ? "unchanged" : "CHANGED \(before) -> \(w.frame)")")

        // A message through the composer (Return), then steering while it streams.
        composer.textView.string = "Hello from the self-test. Explain the plan in a few words, please."
        composer.textView.didChangeText()
        composer.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        guard let ctl = pane.controller else { log("FAIL no controller"); return }
        _ = await wait(2) { ctl.busy }
        try? await Task.sleep(for: .seconds(0.6))
        await step("streaming", [w])
        composer.textView.string = "And one more thing while you work."
        composer.textView.didChangeText()
        composer.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        let finished = await wait(20) { !ctl.busy }
        log("turn finished=\(finished) status=«\(ctl.statusLine ?? "")»")
        await step("answered", [w])
        if let c = ctl.chat {
            let file = Store.shared.dir.appendingPathComponent(c.id.uuidString.lowercased() + ".json")
            try? await Task.sleep(for: .seconds(0.3))
            let d = JSONDecoder()
            d.dateDecodingStrategy = .iso8601
            if let data = try? Data(contentsOf: file), let back = try? d.decode(Chat.self, from: data) {
                log("json: \(file.lastPathComponent) messages=\(back.messages.count) roles=\(back.messages.map(\.role.rawValue)) title=«\(back.title)» session=\(back.sessionId ?? "nil") model=\(back.model)/\(back.effort) equalToMemory=\(back.messages.map(\.text) == c.messages.map(\.text))")
            } else {
                log("FAIL json not readable at \(file.path)")
            }
        }

        // Esc stops a working model.
        composer.textView.string = "Stop test"
        composer.textView.didChangeText()
        composer.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        _ = await wait(2) { ctl.busy }
        composer.textView.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        let stopped = await wait(1) { !ctl.busy }
        log("esc stops: \(stopped)")

        // 50 files at once.
        let dir = env["AMBO_SELFTEST_DIR"] ?? NSTemporaryDirectory()
        let paths = (1...50).map { "\(dir)/photo-\(String(format: "%02d", $0)).jpg" }
        for p in paths where !FileManager.default.fileExists(atPath: p) { FileManager.default.createFile(atPath: p, contents: Data(count: 1024)) }
        let t0 = Date()
        composer.addFiles(paths)
        composer.layoutSubtreeIfNeeded()
        log("50 chips: \(composer.draft.attachments.count) in \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
        await step("chips", [w])

        // Long text and a bare image from a pasteboard (a private one: the real clipboard stays untouched).
        let pb = NSPasteboard(name: .init("ambo.selftest"))
        pb.clearContents()
        pb.setString(String(repeating: "Lorem ipsum dolor sit amet. ", count: 400), forType: .string)
        if case .files(let f) = Intake.read(pb) { log("long paste (\(400 * 28) chars) -> chip \(f)"); composer.addFiles(f) } else { log("FAIL long paste stayed text") }
        pb.clearContents()
        pb.setString("short text", forType: .string)
        if case .text(let s) = Intake.read(pb) { log("short paste -> text «\(s)»") } else { log("FAIL short paste") }
        pb.clearContents()
        let img = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { r in NSColor.systemTeal.setFill(); r.fill(); return true }
        pb.writeObjects([img])
        if case .files(let f) = Intake.read(pb) { log("image paste -> chip \(f)"); composer.addFiles(f) } else { log("FAIL image paste") }
        pb.clearContents()
        pb.writeObjects([URL(fileURLWithPath: paths[0]) as NSURL, URL(fileURLWithPath: paths[1]) as NSURL])
        if case .files(let f) = Intake.read(pb) { log("finder copy -> \(f.count) files") } else { log("FAIL finder copy") }
        pb.releaseGlobally()

        // A quote over the text.
        composer.insertQuote("Liquid Glass sidebar with the chat list, the chat beside it, and a toolbar of the sidebar button over the list and New Chat right of the divider, nothing else.")
        composer.textView.string = "What did you mean by this?"
        composer.textView.didChangeText()
        await step("quote-chips", [w])

        // Context menus of editable text.
        composer.textView.setSelectedRange(NSRange(location: 0, length: 4))
        log("composer menu (selection): \(TextMenu.minimal(for: composer.textView, canPaste: true)?.items.map(\.title) ?? [])")
        composer.textView.setSelectedRange(NSRange(location: 0, length: 0))
        log("composer menu (no selection, empty clipboard): \(TextMenu.minimal(for: composer.textView, canPaste: false)?.items.map(\.title) ?? [])")

        // Quick Look on the chips: the app comes forward for it (a panel of an inactive app hides).
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
        try? await Task.sleep(for: .seconds(0.5))
        let ql = composer.draft.attachments.filter { $0.hasSuffix(".png") || $0.hasSuffix(".txt") }
        QuickLook.shared.show(ql, at: 0)
        let qlOpen = await wait(3) { QuickLook.shared.isOpen }
        log("quick look open=\(qlOpen) item=\((QLPreviewPanel.shared()?.currentPreviewItem as? NSURL)?.lastPathComponent ?? "nil")")
        await step("quicklook", [QLPreviewPanel.shared(), w])
        if let panel = QLPreviewPanel.shared(), let ev = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                                       windowNumber: panel.windowNumber, context: nil, characters: " ",
                                                                       charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49) {
            _ = QuickLook.shared.previewPanel(panel, handle: ev)
        }
        let qlClosed = await wait(2) { !QuickLook.shared.isOpen }
        log("quick look closed by Space=\(qlClosed)")

        composer.draft = ComposerDraft()

        // Menus: as built, then as the Edit menu shows after AppKit's additions and the cleaning.
        if let edit = NSApp.mainMenu?.item(withTitle: "Edit")?.submenu {
            edit.update()
            edit.delegate?.menuNeedsUpdate?(edit)
        }
        for line in dump(NSApp.mainMenu ?? NSMenu()) { log("menu " + line) }

        // Delete for good asks first.
        if let id = pane.chatID {
            Chats.shared.delete(id)
            ChatOps.delete(id, in: w)
            _ = await wait(2) { w.attachedSheet != nil }
            await step("delete-confirm", [w])
            if let s = w.attachedSheet { w.endSheet(s, returnCode: .alertSecondButtonReturn) }
            try? await Task.sleep(for: .seconds(0.4))
            log("delete cancelled: chat kept=\(Store.shared.chat(id) != nil)")
            Chats.shared.recover(id)
            m.open(id)
        }

        // The same chat in a second window follows the stream.
        if let id = pane.chatID {
            ChatOps.openInNewWindow(id)
            try? await Task.sleep(for: .seconds(0.5))
            let other = NSApp.windows.compactMap { $0.windowController as? StandaloneWindowController }.first
            composer.textView.string = "Both windows should show this."
            composer.textView.didChangeText()
            composer.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            _ = await wait(20) { !ctl.busy }
            try? await Task.sleep(for: .seconds(0.3))
            #if STUB_TRANSCRIPT
            let a = pane.transcript.debugText, b = other?.pane.transcript.debugText ?? ""
            log("second window: shown=\(other != nil) same transcript=\(a == b) (\(a.count) chars)")
            #else
            log("second window: shown=\(other != nil) (compare the screenshots)")
            #endif
            await step("two-windows", [other?.window, w])
            other?.close()
        }

        // Pin a second chat, delete a third; the list.
        let first = pane.chatID
        m.newChat(nil)
        log("newChat: open=\(String(describing: pane.chatID)) draft=\(pane.chatID.map { Store.shared.isDraft($0) } ?? false) first=\(String(describing: first)) sel=\(String(describing: m.sidebar.selectedID))")
        composer.textView.string = "A second chat to pin."
        composer.textView.didChangeText()
        composer.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        log("sent: open=\(String(describing: pane.chatID)) messages=\(pane.controller?.chat?.messages.count ?? -1)")
        if let c2 = pane.controller { _ = await wait(20) { !c2.busy } }
        if let second = pane.chatID { ChatOps.togglePin(second, in: w) }
        m.newChat(nil)
        composer.textView.string = "A third chat, to delete."
        composer.textView.didChangeText()
        composer.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        if let c3 = pane.controller { _ = await wait(20) { !c3.busy } }
        if let third = pane.chatID { ChatUndo.delete([third], in: w) }
        try? await Task.sleep(for: .seconds(0.4))
        log("after delete: open chat=\(pane.chatID == first ? "first" : String(describing: pane.chatID)) rows=\(m.sidebar.rows)")
        await step("list", [w])

        // Rename in place, search, the family lock and effort clamping.
        if let id = pane.chatID {
            m.sidebar.beginRename(id)
            try? await Task.sleep(for: .seconds(0.3))
            if let row = m.sidebar.table.view(atColumn: 0, row: m.sidebar.rows.firstIndex(of: .chat(id)) ?? 0, makeIfNecessary: false) as? ChatRowView {
                row.title.currentEditor()?.string = "Renamed in place"
                w.makeFirstResponder(m.sidebar.table)
            }
            try? await Task.sleep(for: .seconds(0.3))
            log("rename: title=«\(Store.shared.chat(id)?.title ?? "nil")»")
            FakeEngine.all.forEach { $0.emit(.title("Provider title after rename")) }
            log("provider title after rename kept=\(Store.shared.chat(id)?.title == "Renamed in place")")
        }
        m.sidebar.search.stringValue = "pin"
        m.sidebar.reload()
        log("search «pin»: \(m.sidebar.rows.count) rows")
        await step("search", [w])
        m.sidebar.clearSearch()
        if let chat = pane.controller?.chat {
            composer.configure(chat: chat)
            log("locked family: gemini items enabled=\(Catalog.models(of: .gemini).count) disabled? -> \(composerItems(composer))")
        }
        m.newChat(nil)
        pane.controller?.setEffort("max")
        pane.controller?.setModel("gemini-4-carbon")
        log("draft to Carbon from max: provider=\(pane.controller?.chat?.provider.rawValue ?? "") effort=\(pane.controller?.chat?.effort ?? "")")
        pane.controller?.setModel("opus")
        pane.controller?.setEffort("medium")

        // The smallest window shows everything.
        w.setFrame(NSRect(origin: w.frame.origin, size: w.minSize), display: true)
        try? await Task.sleep(for: .seconds(0.5))
        log("minimum frame=\(w.frame) composer=\(composer.frame.size)")
        await step("minimum", [w])
        w.setFrame(before, display: true)
        try? await Task.sleep(for: .seconds(0.3))
        log("final frame=\(w.frame) chats=\(Store.shared.chats.count)")
    }

    private static func composerItems(_ c: Composer) -> String {
        guard let p = c.subviewsDeep.compactMap({ $0 as? NSPopUpButton }).first else { return "no popup" }
        return p.itemArray.map { ($0.isSectionHeader ? "[" + $0.title + "]" : $0.title) + ($0.isEnabled ? "" : " (off)") }.joined(separator: ", ")
    }

    /// The chat that opens at launch: at its end, the toolbar's top inset kept, the composer clear of the last line.
    // MARK: titles and drafts

    /// A new chat's first message: Haiku (the real CLI) names it from that message alone, while the turn runs; the
    /// stand-in engine gives no title of its own here (AMBO_STUB_NO_TITLE). Logs «TITLE <title>», seconds after the send,
    /// and whether the turn was still running.
    private static func titleCheck() async {
        guard let m = main, let w = m.window else { log("FAIL no window"); return }
        m.newChat(nil)
        let pane = m.pane, composer = pane.composer
        let text = env["AMBO_SELFTEST_TEXT"] ?? "Почему под полем ввода внизу окна видна белая полоска с «@@»? Посмотри скриншот."
        composer.textView.string = text
        composer.textView.didChangeText()
        let t0 = Date()
        composer.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        guard let ctl = pane.controller, let id = pane.chatID else { log("FAIL no controller"); return }
        let auto = Chat.autoTitle(text: text, attachments: [])
        log("FIRST-MESSAGE TITLE \(auto)")
        let named = await wait(60) { (Store.shared.chat(id)?.title ?? auto) != auto }
        let title = Store.shared.chat(id)?.title ?? ""
        log(named ? String(format: "TITLE %@ (%d chars, %.1f s after the send, turn %@)", title, title.count,
                           Date().timeIntervalSince(t0), ctl.busy ? "still running" : "over")
                  : "FAIL no title from Haiku (still «\(title)»)")
        _ = await wait(20) { !ctl.busy }
        await step("titled", [w])
        // A second turn does not rename.
        composer.textView.string = "И ещё вопрос."
        composer.textView.didChangeText()
        composer.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        _ = await wait(3) { ctl.busy }
        _ = await wait(20) { !ctl.busy }
        try? await Task.sleep(for: .seconds(8))
        log(Store.shared.chat(id)?.title == title ? "second turn kept the title" : "FAIL second turn renamed the chat")
    }

    // MARK: sections, several chats selected

    /// The list's sections (Pinned, Drafts, Chats), a send bringing a chat up and never above the
    /// drafts, ⌘- and Shift-clicks selecting several, their context menu and copy in selection order, deleting several after one question. Run only where the clipboard is not the user's (a test Mac),
    /// and launched through LaunchServices so the copy is the active app: an inactive window's table takes a ⌘- or
    /// Shift-click as a plain click (AppKit's own behaviour, measured on mac-27 the executable started
    /// bare over ssh cannot activate and every multi-select step failed; started with `open` all pass):
    ///   open -n -a "/Applications/Ambo Test.app" --env AMBO_SELFTEST=list --env AMBO_DATA_DIR=/tmp/ad \
    ///     --env AMBO_SELFTEST_LOG=/tmp/list.log
    private static func listCheck() async {
        guard let m = main, let w = m.window else { log("FAIL no window"); return }
        guard await wait(5, until: { NSApp.isActive && w.isKeyWindow }) else {
            log("FAIL not the active app: launch with `open` on a test Mac (an inactive window takes ⌘- and Shift-clicks as plain clicks)")
            return
        }
        let sb = m.sidebar, t = sb.table
        let model = Catalog.model(Catalog.defaultModel) ?? Catalog.models[0]
        func chat(_ title: String, ago: Double, pinned: Bool = false, work: Bool = false) -> UUID {
            let c = Store.shared.newDraft(model: model, effort: Catalog.defaultEffort)
            let d = Date().addingTimeInterval(-ago * 60)
            Store.shared.update(c.id) {
                $0.title = title
                $0.messages.append(Message(id: UUID(), role: .user, text: "Вопрос в чате «\(title)»", attachments: [], quote: nil, date: d))
                if work {
                    $0.messages.append(Message(id: UUID(), role: .assistant, text: "Думаю о «\(title)»", attachments: [], quote: nil, date: d, kind: .thinking))
                    $0.messages.append(Message(id: UUID(), role: .assistant, text: "", attachments: [], quote: nil, date: d, kind: .tool,
                                               tool: ToolStep(id: "t-\(title)", verb: "Ran", detail: "ls", symbol: "terminal", input: "ls", output: "a.txt")))
                }
                $0.messages.append(Message(id: UUID(), role: .assistant, text: "Ответ в чате «\(title)»", attachments: [], quote: nil, date: d))
                $0.pinned = pinned; $0.updated = d
            }
            return c.id
        }
        func names() -> String {
            sb.rows.map { r -> String in
                switch r {
                case .header(let h): return "[\(h)]"
                case .note: return "[note]"
                case .chat(let id): return Store.shared.chat(id)?.listTitle ?? "?"
                }
            }.joined(separator: " ")
        }
        func row(_ id: UUID) -> Int { sb.rows.firstIndex(of: .chat(id)) ?? -1 }
        func settle() async { sb.reload(); try? await Task.sleep(for: .seconds(0.4)) }
        let p = chat("Закреплённый", ago: 300, pinned: true)
        let c1 = chat("Первый", ago: 5, work: true), c2 = chat("Второй", ago: 10), c3 = chat("Третий", ago: 20), c4 = chat("Четвёртый", ago: 40, work: true)
        let a1 = chat("Архив один", ago: 60, work: true), a2 = chat("Архив два", ago: 70), a3 = chat("Архив три", ago: 80)
        // Two drafts: new chats with text, not sent.
        var drafts: [UUID] = []
        for text in ["Черновик на потом", "Ещё черновик"] {
            let d = Store.shared.newDraft(model: model, effort: Catalog.defaultEffort)
            Store.shared.setDraft(d.id, ChatDraft(text: text, attachments: []))
            drafts.append(d.id)
        }
        m.show(c2); sb.select(c2)
        await settle()
        log("rows: " + names())
        let order = [p] + drafts.reversed() + [c1, c2, c3, c4]
        log(sb.rows.compactMap { if case .chat(let id) = $0 { return id }; return nil }.prefix(order.count).elementsEqual(order)
            ? "sections: Pinned, Drafts, Chats in order" : "FAIL sections order")
        await step("sections", [w])

        // A send in the oldest chat: top of Chats, still under the drafts.
        m.show(c4); sb.select(c4)
        Chats.shared.controller(c4).send(text: "Новый вопрос", attachments: [], quote: nil)
        _ = await wait(20) { !Chats.shared.isBusy(c4) }
        await settle()
        log(row(c4) > row(drafts[0]) && row(c4) < row(c1) ? "send: the chat rose to the top of Chats, under the drafts" : "FAIL send order: " + names())
        m.show(a2); sb.select(a2)
        Chats.shared.controller(a2).send(text: "Снова в деле", attachments: [], quote: nil)
        _ = await wait(20) { !Chats.shared.isBusy(a2) }
        await settle()
        log(row(a2) < row(c4) ? "send: the oldest chat at the top of Chats" : "FAIL send order 2: " + names())
        log("rows: " + names())

        // ⌘-clicks in the order c3, c4, c1 (the open chat a2 first, then deselected with ⌘), then a Shift run.
        func click(_ r: Int, _ flags: NSEvent.ModifierFlags) {
            let rect = t.rect(ofRow: r)
            let pt = t.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
            func ev(_ type: NSEvent.EventType) -> NSEvent? {
                NSEvent.mouseEvent(with: type, location: pt, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            }
            guard let down = ev(.leftMouseDown), let up = ev(.leftMouseUp) else { return }
            NSApp.postEvent(up, atStart: false)
            t.mouseDown(with: down)
        }
        let open = m.pane.chatID
        for id in [c3, c4, c1] { click(row(id), .command); try? await Task.sleep(for: .seconds(0.2)) }
        click(row(a2), .command); try? await Task.sleep(for: .seconds(0.3))
        let want = [c3, c4, c1]
        log(sb.selectionOrder == want ? "select: ⌘-clicks kept their order (Третий, Четвёртый, Первый)" :
            "FAIL select: \(sb.selectionOrder.compactMap { Store.shared.chat($0)?.title })")
        log(m.pane.chatID == open ? "select: the open chat stayed while several were selected" : "FAIL select: the open chat changed")
        await step("multi-select", [w])

        // The context menu on one of them acts on all three.
        func menu(at r: Int) -> NSMenu? {
            let rect = t.rect(ofRow: r)
            let pt = t.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
            guard let e = NSEvent.mouseEvent(with: .rightMouseDown, location: pt, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1),
                  let menu = t.menu(for: e) else { return nil }
            menu.delegate?.menuNeedsUpdate?(menu)
            return menu
        }
        func show(_ menu: NSMenu, at r: Int, _ name: String) async {
            log("STEP \(name) window=\(w.windowNumber)")
            let box = TestMenuBox(menu: menu)
            let timer = Timer(timeInterval: 1.8, repeats: false) { _ in MainActor.assumeIsolated { box.menu.cancelTracking() } }
            RunLoop.main.add(timer, forMode: .common)
            let rect = t.rect(ofRow: r)
            menu.popUp(positioning: nil, at: NSPoint(x: rect.midX, y: rect.midY), in: t)
            try? await Task.sleep(for: .seconds(0.5))
        }
        func perform(_ menu: NSMenu, _ prefix: String) {
            if let i = menu.items.firstIndex(where: { $0.title.hasPrefix(prefix) }) { menu.performActionForItem(at: i) } else { log("FAIL no item «\(prefix)»") }
        }
        guard let multi = menu(at: row(c4)) else { log("FAIL no menu"); return }
        log("multi menu: " + multi.items.map { $0.isSeparatorItem ? "---" : $0.title }.joined(separator: " | "))
        await show(multi, at: row(c4), "multi-menu")
        guard let multi2 = menu(at: row(c4)) else { return }
        perform(multi2, "Copy 3 Chats with")
        let copied = NSPasteboard.general.string(forType: .string) ?? ""
        let heads = copied.components(separatedBy: "\n").filter { $0.hasPrefix("# ") }
        log(heads == ["# Третий", "# Четвёртый", "# Первый"] ? "copy: three chats, each under its title, in selection order" : "FAIL copy heads \(heads)")
        log(copied.contains("**Thinking**") && copied.contains("Output:") ? "copy: thinking and steps with their output included" : "FAIL copy: work missing")
        // ⌘C in the list copies the same.
        w.makeFirstResponder(t)
        NSPasteboard.general.clearContents()
        NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil)
        log((NSPasteboard.general.string(forType: .string) ?? "") == copied ? "⌘C: the same copy" : "FAIL ⌘C copy differs")
        // Pin all three, then unpin all.
        guard let m3 = menu(at: row(c1)) else { return }
        perform(m3, "Pin 3")
        await settle()
        log([c3, c1].allSatisfy { Store.shared.chat($0)?.pinned == true } ? "pin: the selected chats pinned" : "FAIL pin")
        guard let m4 = menu(at: row(c1)) else { return }
        perform(m4, "Unpin 3")
        await settle()
        log(want.allSatisfy { Store.shared.chat($0)?.pinned == false } ? "unpin: the three" : "FAIL unpin three")
        log("rows: " + names())
        _ = (a1, a3)

        // A Shift run, then Delete on it: both into Recently Deleted, no question.
        m.show(c2); sb.select(c2)
        await settle()
        click(row(c3), .shift)
        try? await Task.sleep(for: .seconds(0.3))
        let run = sb.selectionOrder
        log("shift run: \(run.compactMap { Store.shared.chat($0)?.title })")
        guard run.count >= 2, let dm = menu(at: row(run[0])) else { log("FAIL shift run"); return }
        log("run menu: " + dm.items.map { $0.isSeparatorItem ? "---" : $0.title }.joined(separator: " | "))
        perform(dm, "Delete")
        try? await Task.sleep(for: .seconds(0.8))
        await settle()
        log(run.allSatisfy { Store.shared.deleted[$0] != nil } && w.attachedSheet == nil ? "delete run: \(run.count) chats into Recently Deleted; open now «\(m.pane.chatID.flatMap { Store.shared.chat($0)?.listTitle } ?? "nil")»" : "FAIL delete run")
        log("rows: " + names())
        await step("after", [w])
    }

    /// The bar's «…» menu opened by its own button and closed without a choice, three times, 2 s apart (a screen
    /// recording beside it looks for anything left where the menu was).
    private static func optionsCloseCheck() async {
        guard let m = main, let w = m.window, let frame = w.contentView?.superview else { log("FAIL no window"); return }
        m.newChat(nil)
        let composer = m.pane.composer
        composer.textView.string = "Длинный ответ, чтобы под меню был текст"
        composer.textView.didChangeText()
        composer.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        _ = await wait(20) { !(m.pane.controller?.busy ?? true) }
        TestMenuTracker.install()
        let buttons = views(NSButton.self, in: frame).filter { $0.accessibilityLabel() == "Chat Options" || $0.toolTip == "Chat Options" }
        log("options buttons: \(buttons.count) \(buttons.map { String(describing: type(of: $0)) })")
        guard let b = buttons.first else { log("FAIL no options button"); return }
        for i in 1...3 {
            log("OPEN \(i) \(Date().timeIntervalSince1970)")
            let t = Timer(timeInterval: 1.0, repeats: false) { _ in
                MainActor.assumeIsolated {
                    // The menu now tracking is the one the button opened.
                    log("CLOSE \(i) \(Date().timeIntervalSince1970)")
                    // Closed as the user closes it: a second click on the button (AMBO_CLOSE_BY=click), else as a click outside.
                    if env["AMBO_CLOSE_BY"] == "click" {
                        let pt = b.convert(NSPoint(x: b.bounds.midX, y: b.bounds.midY), to: nil)
                        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                            if let e = NSEvent.mouseEvent(with: type, location: pt, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                          windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                                NSApp.postEvent(e, atStart: false)
                            }
                        }
                    } else {
                        TestMenuTracker.close()
                    }
                }
            }
            RunLoop.main.add(t, forMode: .common)
            b.performClick(nil)
            try? await Task.sleep(for: .seconds(2))
        }
    }

    /// The grey line: a click on its first character (the tokens) opens the usage popover.
    private static func titleLineCheck() async {
        guard let m = main, let w = m.window else { log("FAIL no window"); return }
        m.newChat(nil)
        let composer = m.pane.composer
        composer.textView.string = "Сколько токенов?"
        composer.textView.didChangeText()
        composer.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        _ = await wait(20) { !(m.pane.controller?.busy ?? true) }
        try? await Task.sleep(for: .seconds(0.5))
        guard let sub = views(SubtitleField.self, in: m.pane.titleView).first else { log("FAIL no subtitle"); return }
        log("line: «\(sub.stringValue)»")
        let pt = sub.convert(NSPoint(x: 6, y: sub.bounds.midY), to: nil)
        if let e = NSEvent.mouseEvent(with: .leftMouseDown, location: pt, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
            sub.mouseDown(with: e)
        }
        try? await Task.sleep(for: .seconds(1.2))
        let shown = NSApp.windows.contains { $0.isVisible && String(describing: type(of: $0)).contains("Popover") }
        log(shown ? "click on the tokens opened the usage popover" : "FAIL no popover after a click on the tokens")
        await step("tokens-click-popover", [w])
    }

    private static func views<T: NSView>(_ type: T.Type, in v: NSView) -> [T] {
        ((v as? T).map { [$0] } ?? []) + v.subviews.flatMap { views(type, in: $0) }
    }

    private static func press(_ title: String, in w: NSWindow) {
        guard let sheet = w.attachedSheet, let b = views(NSButton.self, in: sheet.contentView!).first(where: { $0.title == title }) else {
            log("FAIL no «\(title)» button"); return
        }
        b.performClick(nil)
    }

    /// A turn that ends on the limit notice continues by itself after the reset, once, as an automatic message; the user's
    /// own message in another chat cancels that chat's resume (AMBO_STUB_LIMIT, AMBO_RESUME_DELAY=2).
    private static func resumeCheck() async {
        guard let m = main else { log("FAIL no window"); return }
        let pane = m.pane, composer = pane.composer
        func send(_ text: String) async -> UUID? {
            composer.textView.string = text
            composer.textView.didChangeText()
            composer.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            guard let ctl = pane.controller else { return nil }
            _ = await wait(3) { ctl.busy }
            _ = await wait(20) { !ctl.busy }
            return pane.chatID
        }
        m.newChat(nil)
        guard let a = await send("Первая задача, упрётся в лимит") else { log("FAIL no chat A"); return }
        try? await Task.sleep(for: .seconds(0.5))
        let at = Store.shared.chat(a)?.autoResume
        log(at != nil ? "A: resume pending at \(at!)" : "FAIL A: no pending resume after the limit notice (error: \(Store.shared.chat(a)?.lastError ?? "none"))")
        let line = pane.controller?.statusLine ?? ""
        // One time, in the app's own format, no second «resets 7:20pm (Europe/Kiev)».
        log(line.hasPrefix("Paused till") && line.contains("Turn Off") && !line.contains("resets") && !line.contains("(")
            ? "A: «Paused till … · notice · Turn Off», the time once" : "FAIL A: status line «\(line)»")
        // The switch: off, then on again at the same time.
        pane.controller?.toggleAutoResume()
        let offLine = pane.controller?.statusLine ?? ""
        log(Store.shared.chat(a)?.autoResume == nil && offLine.contains("Auto-continue off") && offLine.contains("Turn On")
            ? "A: Turn Off → «Auto-continue off · Turn On»" : "FAIL A: after Turn Off «\(offLine)»")
        await step("resume-off", [m.window])
        pane.controller?.toggleAutoResume()
        log(Store.shared.chat(a)?.autoResume == at ? "A: Turn On → pending again at the same time" : "FAIL A: Turn On gave \(String(describing: Store.shared.chat(a)?.autoResume))")
        try? await Task.sleep(for: .seconds(1.5))
        let file = Store.root.appendingPathComponent("chats/\(a.uuidString.lowercased()).json")
        log(((try? String(contentsOf: file, encoding: .utf8)) ?? "").contains("autoResume") ? "A: pending resume on disk" : "FAIL A: pending resume not on disk")
        await step("resume-pending", [m.window])

        m.newChat(nil)
        guard let b = await send("Вторая задача, тоже в лимит") else { log("FAIL no chat B"); return }
        _ = await send("Нет, я сам продолжу")
        log(Store.shared.chat(b)?.autoResume == nil ? "B: his own message cancelled the resume" : "FAIL B: resume still pending after his message")

        // E: the same notice with its resume turned off: it leaves at the reset by itself, with nothing sent.
        let e = Store.shared.newDraft(model: Catalog.model(Catalog.defaultModel) ?? Catalog.models[0], effort: Catalog.defaultEffort)
        Store.shared.update(e.id) {
            $0.messages.append(Message(id: UUID(), role: .user, text: "Третья задача", attachments: [], quote: nil, date: Date()))
            $0.lastError = Store.shared.chat(a)?.lastError
        }
        let ec = Chats.shared.controller(e.id)
        log(ec.statusLine?.contains("Turn On") == true ? "E: notice offers Turn On" : "FAIL E: «\(ec.statusLine ?? "")»")
        let fired = await wait(75) { Store.shared.chat(a)?.messages.contains { $0.auto == true } ?? false }
        let autos = Store.shared.chat(a)?.messages.filter { $0.auto == true } ?? []
        log(fired ? "A: resumed by itself: «\(autos.first?.text ?? "")» at \(autos.first?.date ?? Date())" : "FAIL A: no resume")
        try? await Task.sleep(for: .seconds(6))
        let count = Store.shared.chat(a)?.messages.filter { $0.auto == true }.count ?? 0
        log(count == 1 ? "A: sent once" : "FAIL A: sent \(count) times")
        log((Store.shared.chat(b)?.messages.contains { $0.auto == true } ?? false) ? "FAIL B: resumed although cancelled" : "B: no resume")
        log(ec.statusLine == nil && Store.shared.chat(e.id)?.lastError == nil && Store.shared.chat(e.id)?.messages.count == 1
            ? "E: notice gone at the reset, nothing sent" : "FAIL E: after the reset «\(ec.statusLine ?? "")»")
        log(Store.shared.chat(b)?.lastError == nil ? "B: notice gone after his message" : "FAIL B: notice still «\(Store.shared.chat(b)?.lastError ?? "")»")
        m.show(a); m.sidebar.select(a)
        try? await Task.sleep(for: .seconds(0.8))
        await step("resume-fired", [m.window])

        // C: yesterday's notice, its reset long past, read as a launch reads it: gone, not shown as news.
        let c = Store.shared.newDraft(model: Catalog.model(Catalog.defaultModel) ?? Catalog.models[0], effort: Catalog.defaultEffort)
        let old = Date().addingTimeInterval(-26 * 3600)
        Store.shared.update(c.id) {
            $0.messages.append(Message(id: UUID(), role: .user, text: "Вчерашняя задача", attachments: [], quote: nil, date: old))
            $0.title = "Вчерашняя задача"
            $0.lastError = "You've hit your 5-hour limit · resets 6am (Europe/Kiev)"
            $0.updated = old
        }
        let cl = Chats.shared.controller(c.id).statusLine
        log(cl == nil && Store.shared.chat(c.id)?.lastError == nil ? "C: past-reset notice cleared at load" : "FAIL C: still «\(cl ?? "")»")
        // D: a notice that names no time, with no limits fetched: kept (nothing says it has reset).
        let d = Store.shared.newDraft(model: Catalog.model(Catalog.defaultModel) ?? Catalog.models[0], effort: Catalog.defaultEffort)
        Store.shared.update(d.id) {
            $0.messages.append(Message(id: UUID(), role: .user, text: "Задача", attachments: [], quote: nil, date: old))
            $0.lastError = "You've hit your weekly limit"
            $0.updated = old
        }
        log(Chats.shared.controller(d.id).statusLine != nil ? "D: notice without a time kept" : "FAIL D: cleared without evidence")
    }

    /// Text typed into two new chats survives switching away and coming back; an empty new chat still goes.
    private static func draftsCheck() async {
        guard let m = main else { log("FAIL no window"); return }
        let pane = m.pane, composer = pane.composer
        m.newChat(nil)
        guard let a = pane.chatID else { log("FAIL no chat"); return }
        composer.textView.string = "Задача на потом: проверить лимиты"
        composer.textView.didChangeText()
        m.newChat(nil)
        guard let b = pane.chatID, b != a else { log("FAIL New Chat with text did not open a second chat"); return }
        composer.textView.string = "Вторая задача"
        composer.textView.didChangeText()
        try? await Task.sleep(for: .seconds(1.5))
        m.newChat(nil)
        guard let c = pane.chatID else { log("FAIL third"); return }
        // Leave the empty third chat for the first one.
        m.show(a)
        m.sidebar.select(a)
        try? await Task.sleep(for: .seconds(0.5))
        log(Store.shared.chat(c) == nil ? "empty new chat went" : "FAIL empty new chat stayed")
        log(composer.draft.text == "Задача на потом: проверить лимиты" ? "draft A back in the composer" : "FAIL draft A: «\(composer.draft.text)»")
        let rowsA = Store.shared.chat(a).map { "\($0.listTitle) | draft=\($0.isDraftWithText)" } ?? "gone"
        log("A: \(rowsA)")
        let file = Store.root.appendingPathComponent("chats/\(b.uuidString.lowercased()).json")
        try? await Task.sleep(for: .seconds(1.5))
        let onDisk = (try? String(contentsOf: file, encoding: .utf8))?.contains("Вторая задача") ?? false
        log(onDisk ? "draft B on disk" : "FAIL draft B not on disk")
        try? "\(a.uuidString)\n\(b.uuidString)".write(toFile: (env["AMBO_SELFTEST_LOG"] ?? "/tmp/ambo-selftest.log") + ".ids", atomically: true, encoding: .utf8)
        await step("drafts", [m.window])
    }

    /// After a relaunch: both drafts are listed with their text.
    private static func draftsAfterRelaunch() async {
        let path = (env["AMBO_SELFTEST_LOG"] ?? "/tmp/ambo-selftest.log") + ".ids"
        let ids = ((try? String(contentsOfFile: path, encoding: .utf8)) ?? "").split(separator: "\n").compactMap { UUID(uuidString: String($0)) }
        for id in ids {
            let c = Store.shared.chat(id)
            log(c?.isDraftWithText == true ? "after relaunch: «\(c?.listTitle ?? "")» kept as a draft" : "FAIL after relaunch: draft \(id) lost")
        }
        if let first = ids.first, let m = main {
            m.show(first)
            m.sidebar.select(first)
            try? await Task.sleep(for: .seconds(0.5))
            log(m.pane.composer.draft.text.isEmpty ? "FAIL composer empty after relaunch" : "composer holds the draft after relaunch")
        }
        await step("drafts-relaunch", [main?.window])
    }

    private static func openCheck() async {
        guard let m = main, let w = m.window else { return }
        try? await Task.sleep(for: .seconds(1))
        let sv = m.pane.transcript.subviewsDeep.compactMap { $0 as? NSScrollView }.first
        if let sv, let doc = sv.documentView {
            let clip = sv.contentView.bounds
            log("open: insets top=\(sv.contentInsets.top) bottom=\(sv.contentInsets.bottom) clipMaxY=\(Int(clip.maxY)) docHeight=\(Int(doc.frame.height)) atEnd=\(abs(clip.maxY - (doc.frame.height + sv.contentInsets.bottom)) < 2)")
        }
        await step("open", [w])
    }

    /// Second launch: the chats come back from disk and the window where it was.
    private static func reload() async {
        guard let m = main, let w = m.window else { log("FAIL no main window"); return }
        log("reload: chats=\(Store.shared.chats.count) pinned=\(Store.shared.chats.values.filter(\.pinned).count) frame=\(w.frame) open=\(m.pane.chatID.flatMap { Store.shared.chat($0)?.title } ?? "nil")")
        await step("reload", [w])
    }
}


// MARK: the new chat and «Drafts»; the sidebar at a typical window size

/// What the list looks like on screen at each moment, sampled at 240 Hz while a check runs: the headings drawn in the
/// table's views (a row being removed still counts while its view is there), the headings the list holds, and where a
/// watched row's view stands (its layer's presentation, so a moving row shows its path).
@MainActor final class ListProbe {
    private var timer: Timer?
    private(set) var signatures: [String] = []
    private(set) var positions: [CGFloat] = []
    var watch: UUID?
    private weak var sidebar: SidebarController?

    func start(_ sb: SidebarController) {
        sidebar = sb
        let t = Timer(timeInterval: 1.0 / 240, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.sample() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
    func stop() { timer?.invalidate(); timer = nil }
    func reset() { signatures = []; positions = [] }

    private func sample() {
        guard let sb = sidebar else { return }
        let drawn = sb.table.subviewsDeep.compactMap { $0 as? HeaderRowView }
            .filter { $0.window != nil && !$0.isHiddenOrHasHiddenAncestor && $0.alphaValue > 0 }
            .map(\.label.stringValue).sorted()
        let held = sb.rows.compactMap { r -> String? in if case .header(let t) = r { return t }; return nil }
        let sig = "drawn=[\(drawn.joined(separator: ","))] rows=[\(held.joined(separator: ","))]"
        if signatures.last != sig { signatures.append(sig) }
        if let id = watch, let i = sb.rows.firstIndex(of: .chat(id)), let v = sb.table.rowView(atRow: i, makeIfNecessary: false) {
            let y = v.layer?.presentation()?.frame.minY ?? v.frame.minY
            if positions.last != y { positions.append(y) }
        }
    }

    /// How many times «Drafts» came onto the screen and how many times it left.
    var draftsShownAndGone: (shown: Int, gone: Int) {
        var shown = 0, gone = 0, was = false
        for s in signatures {
            let now = s.split(separator: "]")[0].contains("Drafts")
            if now && !was { shown += 1 }
            if !now && was { gone += 1 }
            was = now
        }
        return (shown, gone)
    }
}

extension SelfTest {
    /// AMBO_SELFTEST=fresh, against a data copy with no drafts: New Chat puts «New Chat» at the top of «Chats» with no
    /// «Drafts» section; leaving it empty removes it with no section ever drawn; typing and leaving turns it into a
    /// draft under «Drafts», the section drawn once and kept; going back to that draft keeps it in its place; its text
    /// erased and left, the section goes once. The probe samples the table's views at 240 Hz through every step.
    fileprivate static func freshCheck() async {
        guard let m = main, let w = m.window else { log("FAIL no main window"); return }
        let sb = m.sidebar, pane = m.pane, composer = pane.composer
        func chats() -> [UUID] { sb.rows.compactMap { if case .chat(let id) = $0 { return id }; return nil } }
        func click(_ id: UUID) {
            guard let i = sb.rows.firstIndex(of: .chat(id)) else { log("FAIL no row to click"); return }
            sb.table.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false)
        }
        func type(_ text: String) { composer.textView.string = text; composer.textView.didChangeText() }
        func headers() -> [String] { sb.rows.compactMap { if case .header(let t) = $0 { return t }; return nil } }
        guard !Store.shared.chats.values.contains(where: \.isDraftWithText) else { log("FAIL the data copy holds drafts"); return }
        guard let other = chats().first else { log("FAIL no saved chat in the data copy"); return }
        let probe = ListProbe()
        probe.start(sb)
        defer { probe.stop() }

        // 1. New Chat, left empty.
        m.newChat(nil)
        guard let a = pane.chatID else { log("FAIL no new chat"); return }
        try? await Task.sleep(for: .seconds(0.6))
        let firstRow = sb.rows.first(where: { if case .chat = $0 { return true }; return false })
        log(firstRow == .chat(a) ? "new chat is the first row" : "FAIL new chat not first: \(sb.rows.prefix(3))")
        log(headers().contains("Drafts") ? "FAIL «Drafts» for an empty new chat" : "no «Drafts» for an empty new chat")
        if let i = sb.rows.firstIndex(of: .chat(a)), let v = sb.table.view(atColumn: 0, row: i, makeIfNecessary: false) as? ChatRowView {
            log("new chat row title «\(v.title.stringValue)» selected=\(sb.table.selectedRow == i)")
        }
        await shotStep("fresh-open", w)
        click(other)
        try? await Task.sleep(for: .seconds(1))
        log(Store.shared.chat(a) == nil ? "empty new chat gone from the store" : "FAIL empty new chat kept")
        log(sb.rows.contains(.chat(a)) ? "FAIL empty new chat still listed" : "empty new chat gone from the list")
        let s1 = probe.draftsShownAndGone
        log(s1.shown == 0 ? "frames: «Drafts» never drawn for the empty chat (\(probe.signatures.count) states)" :
            "FAIL frames: «Drafts» drawn \(s1.shown)× and gone \(s1.gone)× for an empty chat: \(probe.signatures)")
        await shotStep("fresh-left-empty", w)

        // 2. New Chat, text typed, left.
        probe.reset()
        m.newChat(nil)
        guard let b = pane.chatID else { log("FAIL no second new chat"); return }
        type("Задача на потом: проверить лимиты")
        try? await Task.sleep(for: .seconds(0.6))
        log(headers().contains("Drafts") ? "FAIL «Drafts» while the new chat is still open" : "typing keeps the new chat at the top of «Chats»")
        probe.watch = b
        click(other)
        try? await Task.sleep(for: .seconds(1))
        let bi = sb.rows.firstIndex(of: .chat(b)), di = sb.rows.firstIndex(of: .header("Drafts"))
        log(bi != nil && di != nil && bi! == di! + 1 ? "typed chat left: under «Drafts»" : "FAIL typed chat not under «Drafts»: \(sb.rows.prefix(4))")
        let s2 = probe.draftsShownAndGone
        log(s2 == (1, 0) ? "frames: «Drafts» drawn once and kept" : "FAIL frames: «Drafts» shown \(s2.shown)× gone \(s2.gone)×: \(probe.signatures)")
        log("moving row's positions sampled: \(probe.positions.map { Int($0) }) (\(probe.positions.count > 2 ? "animated" : "FAIL jumped"))")
        if let bi, let v = sb.table.view(atColumn: 0, row: bi, makeIfNecessary: false) as? ChatRowView {
            log("draft row title «\(v.title.stringValue)»")
        }
        await shotStep("fresh-left-typed", w)

        // 3. Back to the draft: it stays where it is.
        probe.reset()
        let before = sb.rows.firstIndex(of: .chat(b))
        click(b)
        try? await Task.sleep(for: .seconds(0.8))
        log(sb.rows.firstIndex(of: .chat(b)) == before ? "draft opened in its place" : "FAIL draft jumped on opening")
        // 4. Its text erased and left: the section goes, once.
        type("")
        try? await Task.sleep(for: .seconds(0.6))
        log(sb.rows.firstIndex(of: .chat(b)) == before ? "erased draft stays put while open" : "FAIL erased draft moved while open")
        click(other)
        try? await Task.sleep(for: .seconds(1))
        let s4 = probe.draftsShownAndGone
        log(Store.shared.chat(b) == nil && !headers().contains("Drafts") ? "erased draft gone with its section" : "FAIL erased draft or section kept")
        log(s4.shown == 1 && s4.gone == 1 ? "frames: «Drafts» (there from the start) left once, never back" : "FAIL frames: \(probe.signatures)")
        await shotStep("fresh-erased-left", w)
    }

    /// One PNG of the copy's windows to $AMBO_SELFTEST_SHOTS/<name>.png when set.
    fileprivate static func shotStep(_ name: String, _ w: NSWindow) async {
        if let dir = env["AMBO_SELFTEST_SHOTS"] {
            let path = dir + "/" + name + ".png"
            if let e = TestShot.shot(to: path) { log("FAIL shot \(name): \(e)") } else { log("SHOT \(path)") }
        }
        await step(name, [w])
    }

    /// AMBO_SELFTEST=sidebar-shot: the window at a typical size (1728 × AMBO_WINDOW_HEIGHT, a full-height window 1085 by
    /// default), the sidebar at its default width, the newest chat open; logs the style, how many chat rows fit whole,
    /// and what a double click on the divider does; a shot to $AMBO_SELFTEST_SHOTS/sidebar.png.
    fileprivate static func sidebarShot() async {
        guard let m = main, let w = m.window else { log("FAIL no main window"); return }
        let height = Double(env["AMBO_WINDOW_HEIGHT"] ?? "") ?? 1085
        w.setFrame(NSRect(x: 0, y: 0, width: 1728, height: height), display: true)
        try? await Task.sleep(for: .seconds(0.4))
        let s = m.split.widths, sv = m.split.splitView
        // AMBO_SIDEBAR_WIDTH: another width than the default (the width of a typical window).
        sv.setPosition(Double(env["AMBO_SIDEBAR_WIDTH"] ?? "").map { CGFloat($0) } ?? s.ideal, ofDividerAt: 0)
        try? await Task.sleep(for: .seconds(0.4))
        let sb = m.sidebar
        if let id = sb.rows.compactMap({ r -> UUID? in if case .chat(let id) = r { return id }; return nil }).first {
            m.show(id)
            sb.select(id)
        }
        try? await Task.sleep(for: .seconds(1.5))
        let t = sb.table
        let st = SidebarStyle.self
        let shown = t.enclosingScrollView?.contentView.documentVisibleRect ?? t.visibleRect
        var whole = 0, partial = 0, total = 0
        for (i, r) in sb.rows.enumerated() {
            guard case .chat = r else { continue }
            total += 1
            let rr = t.rect(ofRow: i)
            if shown.contains(rr) { whole += 1 } else if shown.intersects(rr) { partial += 1 }
        }
        log("style width=\(Int(side(m))) widths=\(Int(s.min))/\(Int(s.ideal))/\(Int(s.max)) pitch=\(Int(st.rowHeight)) title=\(st.titleSize) preview=\(st.previewSize) top=\(st.top) side=\(st.side)")
        log("fit window=\(Int(w.frame.width))x\(Int(w.frame.height)) listHeight=\(Int(shown.height)) chats whole=\(whole) partial=\(partial) of \(total)")
        // No row chosen in the picture: the copy is never the active app, and an inactive selection's material draws
        // black in a view's own drawing, which on a real screen is the accent.
        sb.select(nil)
        try? await Task.sleep(for: .seconds(0.3))
        await shotStep("sidebar", w)
        // A double click on the divider, as the user's hand gives it: where the sidebar goes from a dragged width.
        sv.setPosition(s.ideal + 90, ofDividerAt: 0)
        try? await Task.sleep(for: .seconds(0.4))
        let dragged = Int(side(m))
        let at = sv.convert(NSPoint(x: side(m) + sv.dividerThickness / 2, y: sv.bounds.midY), to: nil)
        for click in [1, 2] {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let e = NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: click, pressure: 1) {
                    NSApp.postEvent(e, atStart: false)
                }
            }
        }
        try? await Task.sleep(for: .seconds(1.2))
        log("double click on the divider: from \(dragged) to \(Int(side(m))) (ideal \(Int(s.ideal)))")
    }

    private static func side(_ m: MainWindowController) -> CGFloat { m.split.splitViewItems[0].viewController.view.frame.width }
}


extension NSView {
    var subviewsDeep: [NSView] { subviews + subviews.flatMap(\.subviewsDeep) }
}

/// A menu handed to a main-run-loop timer (unchecked: only touched inside MainActor.assumeIsolated).
struct TestMenuBox: @unchecked Sendable { let menu: NSMenu }   // only touched on the main thread, by the timer that closes it

/// The menu being tracked, closed as a click outside would (NSMenu.didBeginTrackingNotification).
@MainActor enum TestMenuTracker {
    private static var open: NSMenu?
    private static var token: NSObjectProtocol?
    static func close() {
        if token == nil { install() }
        open?.cancelTracking()
    }
    static func install() {
        token = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { n in
            let box = TestMenuBox(menu: n.object as! NSMenu)
            MainActor.assumeIsolated { open = box.menu }
        }
    }
}

// MARK: chat statuses (AMBO_SELFTEST=status)

/// Every status of a chat from the engine's own events, as the stand-in engine sends them as if from a provider: the
/// word the sidebar row shows, the line under the turn, `ambo-cli list`'s mark, and «Worked for» counting the turns only.
/// With AMBO_STATUS_SHOTS=DIR a picture of each state is drawn there (a test copy off every screen).
extension SelfTest {
    fileprivate static func statusCheck() async {
        guard let m = main, let w = m.window else { log("FAIL no main window"); return }
        let pane = m.pane, composer = pane.composer
        let shots = env["AMBO_STATUS_SHOTS"]
        composer.textView.string = "Status check: answer in a few words."
        composer.textView.didChangeText()
        composer.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        guard let ctl = pane.controller, let id = pane.chatID else { log("FAIL no controller"); return }
        _ = await wait(3) { ctl.busy }
        guard await wait(20, until: { !ctl.busy && !ctl.working }) else { log("FAIL the stand-in turn did not end"); return }
        guard let engine = FakeEngine.all.last else { log("FAIL no engine"); return }

        func row() -> String {
            func find(_ v: NSView) -> ChatRowView? {
                if let r = v as? ChatRowView, r.chatID == id { return r }
                for s in v.subviews { if let r = find(s) { return r } }
                return nil
            }
            guard let r = w.contentView.flatMap(find) else { return "(no row)" }
            func label(_ v: NSView) -> NSTextField? {
                if let t = v as? NSTextField, t.alignment == .right { return t }
                for s in v.subviews { if let t = label(s) { return t } }
                return nil
            }
            return label(r)?.stringValue ?? "(no time)"
        }
        func cliMark() -> String {
            let s = CLIState.live
            guard let c = s.chats.first(where: { $0.id == id }) else { return "(no chat)" }
            return Commands.marks(c, s).joined(separator: ",")
        }
        // The line as it reads: the click mark off, the switch after a space.
        func line() -> String {
            (ctl.statusLine ?? "").replacingOccurrences(of: "\u{2}", with: "").replacingOccurrences(of: "\u{1}", with: " ")
        }
        var n = 0
        func expect(_ name: String, word: String?, line prefix: String, mark: String) async {
            // The sidebar reloads a moment later (its reload is coalesced).
            let wantRow = word ?? ChatRowView.when(Store.shared.chat(id)?.updated ?? Date())
            _ = await wait(2) { row() == wantRow }
            let got = (ctl.status?.word, row(), line(), cliMark())
            let marks = got.3.split(separator: ",").map(String.init)
            let ok = got.0 == word && got.1 == wantRow && got.2.hasPrefix(prefix)
                && (mark.isEmpty ? !marks.contains { ChatStatus.Words.all.map { $0.lowercased() }.contains($0) || $0.hasPrefix("paused") }
                                 : marks.contains(mark))
            log("\(ok ? "PASS" : "FAIL") \(name): status=\(got.0 ?? "nil") row=«\(got.1)» line=«\(got.2)» list=«\(got.3)»")
            if let shots {
                n += 1
                let path = shots + String(format: "/%02d-%@.png", n, name)
                if let e = TestShot.shot(to: path) { log("shot \(name) failed: \(e)") } else { log("shot \(path)") }
            }
        }
        let step = ToolStep(id: "t1", verb: "Ran", detail: "sleep 3 && git status", symbol: "terminal")
        let tasks = [BackgroundTask(id: "b1", kind: "local_bash", title: "sleep 30", parent: nil, since: Date()),
                     BackgroundTask(id: "b2", kind: "local_agent", title: "Research official clients", parent: nil, since: Date())]

        // One stretch: a turn (working, thinking, a tool, writing), a wait on tasks, a wait on a wake-up, a second turn.
        var turns: TimeInterval = 0
        var t0 = Date()
        engine.emit(.busy(true))
        await expect("working", word: "Working", line: "Working 0:0", mark: "working")
        engine.emit(.thinking("Weighing what to check first. "))
        await expect("thinking", word: "Thinking", line: "Thinking 0:0", mark: "thinking")
        engine.emit(.toolStarted(step))
        await expect("running", word: "Running", line: "Running 0:0", mark: "running")
        log(line().hasSuffix(" · sleep 3 && git status") ? "PASS running names the command" : "FAIL running line «\(line())»")
        engine.emit(.toolFinished(id: "t1", failed: false, output: "clean"))
        await expect("after-tool", word: "Working", line: "Working 0:0", mark: "working")
        engine.emit(.assistantText("Started two helpers; I'll wait for them."))
        await expect("writing", word: "Writing", line: "Writing 0:0", mark: "writing")
        engine.emit(.background(tasks))
        turns += Date().timeIntervalSince(t0)
        engine.emit(.busy(false))
        let since = ChatStatus.clock(Date())
        await expect("waiting-tasks", word: "Waiting", line: "Waiting · 2 tasks · since " + since, mark: "waiting")
        // A wait does not count: three seconds of it, then the line must not have moved.
        let before = line()
        try? await Task.sleep(for: .seconds(3))  // a span of time on purpose, not a wait for a state
        log(line() == before ? "PASS the wait line stands still" : "FAIL the wait line moved: «\(before)» → «\(line())»")
        let wake = Date().addingTimeInterval(270)
        engine.emit(.wakeup(wake))
        engine.emit(.background([]))
        try? await Task.sleep(for: .seconds(3))  // past the 2.5 s margin: a wake-up keeps the chat waiting
        await expect("waiting-wakeup", word: "Waiting", line: "Waiting · wakes at " + ChatStatus.clock(wake), mark: "waiting")
        // The wake-up's turn (the CLI starts it at the time; here at once, so it is called off first, as `stop` does).
        engine.emit(.wakeup(nil))
        t0 = Date()
        engine.emit(.busy(true))
        engine.emit(.assistantText("Both helpers are back."))
        await expect("writing-2", word: "Writing", line: "Writing 0:0", mark: "writing")
        let counted = ctl.workedSoFar
        log(counted >= turns && counted < turns + 2 ? String(format: "PASS the second turn counts on from the first: %.1f s", counted)
            : String(format: "FAIL counted %.1f s after turns of %.1f s", counted, turns))
        turns += Date().timeIntervalSince(t0)
        engine.emit(.busy(false))
        await expect("idle", word: nil, line: "", mark: "")
        let worked = Store.shared.chat(id)?.messages.last?.worked ?? -1
        log(abs(worked - turns) < 0.5 ? String(format: "PASS worked %.1f s = the turns' %.1f s, the 6 s of waiting left out", worked, turns)
            : String(format: "FAIL worked %.1f s, turns %.1f s", worked, turns))

        // Paused: Claude's limit notice with the automatic continue armed (the reset an hour from now).
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Europe/Kiev")
        f.dateFormat = "h:mma"
        let reset = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / 3600).rounded(.up) * 3600 + 3600)
        engine.emit(.busy(true))
        engine.emit(.error("You've hit your 5-hour limit · resets \(f.string(from: reset).lowercased()) (Europe/Kiev)"))
        engine.emit(.busy(false))
        let at = Store.shared.chat(id)?.autoResume
        let word = at.map { "Paused till " + ChatStatus.clock($0) }
        await expect("paused", word: word, line: word ?? "Paused", mark: word?.lowercased() ?? "paused")
        // Turned off: no status, the time again.
        ctl.toggleAutoResume()
        await expect("paused-off", word: nil, line: "You've hit", mark: "")
    }
}
