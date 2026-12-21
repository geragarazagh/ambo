import AppKit

// File chips in the composer: what each kind of file shows (Quick Look's picture asked for every file, as Finder does), the right-click menu, Copy putting the file itself on the pasteboard, and the overlay scroller kept in its
// own band under the chips with 1 or 20 files. Sample files: CHIPS_FILES (a folder), else /tmp/ambo-night/b-att-data/files.
extension Harness {
    var chipsBar: ChipsBar? { Self.find(ChipsBar.self, in: composer) }

    static func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let v = view as? T { return v }
        for s in view.subviews { if let hit = find(type, in: s) { return hit } }
        return nil
    }

    static var sampleDir: String {
        ProcessInfo.processInfo.environment["CHIPS_FILES"] ?? "/tmp/ambo-night/b-att-data/files"
    }

    /// The five sample kinds; the folder must hold them (they are not made here).
    static func samples() -> [String] {
        let d = sampleDir
        let names = ["Window screenshot.png", "Screen recording.mp4", "Report.pdf", "Voice memo.m4a", "notes.txt"]
        return names.map { "\(d)/\($0)" }
    }

    func waitThumbnails() {
        let deadline = Date().addingTimeInterval(8)
        repeat { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) } while FileThumbnails.shared.busy && Date() < deadline
        window.displayIfNeeded()
    }

    func checkChips() {
        let files = Self.samples()
        guard files.allSatisfy({ FileManager.default.fileExists(atPath: $0) }) else {
            failures += 1
            print("FAIL chips: sample files missing in \(Self.sampleDir)")
            return
        }
        composer.addFiles(files)
        guard let bar = chipsBar else { failures += 1; print("FAIL chips bar not found"); return }
        window.contentView?.layoutSubtreeIfNeeded()
        waitThumbnails()
        let asked = Set(FileThumbnails.shared.requested.map { ($0 as NSString).pathExtension })
        check("picture asked for every file", ["png", "mp4", "pdf", "m4a", "txt"].allSatisfy(asked.contains), true)
        check("chips", bar.chips.count, 5)
        let titles = bar.chips[0].menu(for: NSEvent())?.items.map { $0.isSeparatorItem ? "-" : $0.title } ?? []
        check("chip menu", titles, ["Quick Look", "Open", "Show in Finder", "-", "Copy", "-", "Remove"])

        // Copy puts the file itself on the pasteboard, as Finder's Copy does.
        if let real = class_getClassMethod(NSPasteboard.self, #selector(getter: NSPasteboard.general)),
           let mine = class_getClassMethod(NSPasteboard.self, #selector(NSPasteboard.harnessGeneral)) {
            method_exchangeImplementations(real, mine)
            let menu = bar.chips[2].menu(for: NSEvent())
            if let item = menu?.items.first(where: { $0.title == "Copy" }), let action = item.action {
                NSApp.sendAction(action, to: item.target, from: item)
            }
            let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self]) as? [URL] ?? []
            check("copy puts the file on the pasteboard", urls.map(\.path), [files[2]])
            NSPasteboard.general.releaseGlobally()
            method_exchangeImplementations(real, mine)
        }

        // Remove from the menu takes the chip away.
        let removeMenu = bar.chips[4].menu(for: NSEvent())
        if let item = removeMenu?.items.last, let action = item.action { NSApp.sendAction(action, to: item.target, from: item) }
        check("menu Remove", bar.paths.count, 4)
        composer.addFiles([files[4]])
        render("composer-chips")

        // 20 files: the row keeps its height and the scroller runs below every chip, never across one.
        let oneHeight = bar.frame.height
        let many = (1...15).map { "\(Self.sampleDir)/missing-\($0).txt" }
        composer.addFiles(many)
        window.contentView?.layoutSubtreeIfNeeded()
        bar.layoutSubtreeIfNeeded()
        check("row height with 20 files", bar.frame.height, oneHeight)
        if let scroller = bar.scroller, let win = bar.window {
            scroller.isHidden = false
            let s = scroller.convert(scroller.bounds, to: nil)
            let lowestChip = bar.chips.map { $0.convert($0.bounds, to: nil).minY }.min() ?? 0
            print("scroller window rect \(s), lowest chip bottom \(lowestChip), window \(win.frame.size)")
            check("scroller below the chips", s.maxY <= lowestChip + 0.5, true)
        } else {
            failures += 1
            print("FAIL no horizontal scroller")
        }
        render("composer-chips-20")
        composer.draft = ComposerDraft()
        checkGoneFile(files)
    }

    /// A chip whose file was deleted after it was added: faded, its name kept, a click opens nothing; the files
    /// beside it still open without it (2026-12-09).
    func checkGoneFile(_ files: [String]) {
        let dir = NSTemporaryDirectory() + "ambo-composer-gone-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let copies = files.prefix(3).map { "\(dir)/\(($0 as NSString).lastPathComponent)" }
        for (a, b) in zip(files, copies) { try? FileManager.default.copyItem(atPath: a, toPath: b) }
        composer.addFiles(copies)
        window.contentView?.layoutSubtreeIfNeeded()
        waitThumbnails()
        try? FileManager.default.removeItem(atPath: copies[1])
        composer.draft = ComposerDraft(text: "", attachments: copies, quote: nil)   // shown again: re-checked
        window.contentView?.layoutSubtreeIfNeeded()
        guard let bar = chipsBar, bar.chips.count == 3 else { failures += 1; print("FAIL gone file: chips"); return }
        check("gone file faded", bar.chips.map(\.isMissing), [false, true, false])
        check("gone file thumbnail kept", bar.chips[1].thumb.hasThumbnail, true)
        let chip = bar.chips[1]
        let p = chip.convert(NSPoint(x: chip.bounds.midX, y: chip.bounds.midY), to: nil)
        if let up = NSEvent.mouseEvent(with: .leftMouseUp, location: p, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                       context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { chip.mouseUp(with: up) }
        check("click on a gone file opens nothing", QuickLook.shared.isOpen, false)
        render("composer-chips-gone")
        composer.draft = ComposerDraft()
    }
}
