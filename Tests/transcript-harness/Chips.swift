import AppKit

// The file chips above a sent message: thumbnails for images, videos and PDFs and type icons for the rest, equal
// tiles in evenly filled rows, Finder's menu on right-click, a click opening Quick Look on the clicked item of the
// message's set, and the selection highlight never showing through the row (2026-12-08: a blue block after sending).
// Sample files: CHIPS_FILES (a folder), else /tmp/ambo-night/b-att-data/files.
extension Harness {
    func checkFileChips() {
        let dir = ProcessInfo.processInfo.environment["CHIPS_FILES"] ?? "/tmp/ambo-night/b-att-data/files"
        let files = ["Window screenshot.png", "Screen recording.mp4", "Report.pdf", "Voice memo.m4a", "notes.txt"]
            .map { "\(dir)/\($0)" }
        guard files.allSatisfy({ FileManager.default.fileExists(atPath: $0) }) else {
            failures.append("chips: sample files missing in \(dir)")
            return
        }
        for (width, dark) in [(CGFloat(900), false), (CGFloat(900), true), (CGFloat(560), false)] {
            let (window, view) = makeWindow(width: width, height: 520, dark: dark)
            view.load([msg(.assistant, "Готово."), msg(.user, "Вот файлы за вечер.", attachments: files)])
            settle(window, view)
            let deadline = Date().addingTimeInterval(8)
            while FileThumbnails.shared.busy && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            settle(window, view)
            guard let (chips, chipsView) = chipsAttachment(view) else {
                failures.append("chips: no chips view on screen")
                window.close()
                continue
            }
            let label = "\(Int(width))\(dark ? "-dark" : "")"
            let thumbs = files.indices.map { chipsView.hasThumbnail($0) }
            print("chips \(label): thumbnails \(thumbs)")
            // Finder's pictures: the screenshot, the recording's frame, the page and the text's first lines; a voice memo
            // without a cover may keep its icon, as in Finder.
            if [0, 1, 2, 4].contains(where: { !thumbs[$0] }) { failures.append("chips \(label): thumbnails \(thumbs), want png/mp4/pdf/txt") }
            let frames = chips.chipFrames(forWidth: chipsView.bounds.width)
            let rows = Dictionary(grouping: frames, by: \.minY).sorted { $0.key < $1.key }.map(\.value.count)
            print("chips \(label): rows \(rows), tile \(frames.first.map { "\($0.size)" } ?? "-")")
            if Set(frames.map(\.width)).count != 1 { failures.append("chips \(label): tiles of different widths") }
            if let lo = rows.min(), let hi = rows.max(), hi - lo > 1 { failures.append("chips \(label): uneven rows \(rows)") }
            if frames.contains(where: { $0.height < 40 }) { failures.append("chips \(label): tiles under 40 pt") }

            // Right-click on a chip: Finder's menu; between chips: the transcript's own.
            let center = chipsView.convert(NSPoint(x: frames[1].midX, y: frames[1].midY), to: nil)
            let event = NSEvent.mouseEvent(with: .rightMouseDown, location: center, modifierFlags: [], timestamp: 0,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            let titles = event.flatMap { chipsView.menu(for: $0) }?.items.map { $0.isSeparatorItem ? "-" : $0.title } ?? []
            if titles != ["Quick Look", "Open", "Show in Finder", "-", "Save to “Downloads”", "Save As…", "Copy"] { failures.append("chips \(label): menu \(titles)") }
            if width == 900, !dark { print("chip menu: \(titles)") }

            capture(view, to: "\(outDir)/chips-\(label).png")
            // Select all: the chips row must stay the transcript's colour, not the selection's.
            if chipsView.layer?.backgroundColor != nil { failures.append("chips \(label): row opaque with no selection") }
            view.debugTextView.selectAll(nil)
            settle(window, view)
            if !chipsView.selectionCoversRow { failures.append("chips \(label): select all does not reach the row") }
            capture(view, to: "\(outDir)/chips-\(label)-selected.png")
            // The row's left end is empty (the tiles are right-aligned): under the selection it must match the empty
            // page below the last message, not the selection's colour.
            if let shot = NSImage(contentsOfFile: "\(outDir)/chips-\(label)-selected.png"),
               let rep = shot.representations.first as? NSBitmapImageRep {
                let rowPoint = chipsView.convert(NSPoint(x: 3, y: 3), to: view)
                let flippedY = view.isFlipped ? rowPoint.y : view.bounds.height - rowPoint.y
                let row = rep.colorAt(x: Int(rowPoint.x * 2), y: Int(flippedY * 2))
                let page = rep.colorAt(x: 6, y: rep.pixelsHigh - 6)
                let same = zip([row?.redComponent, row?.greenComponent, row?.blueComponent],
                               [page?.redComponent, page?.greenComponent, page?.blueComponent])
                    .allSatisfy { a, b in abs((a ?? -1) - (b ?? 1)) < 0.02 }
                if !same { failures.append("chips \(label): row \(String(describing: row)) under a selection, page \(String(describing: page))") }
            }
            view.debugTextView.setSelectedRange(NSRange(location: 0, length: 0))
            if chipsView.layer?.backgroundColor != nil { failures.append("chips \(label): row stays opaque after the selection is gone") }
            window.close()
        }
    }

    /// Thumbnails at every zoom step (2026-12-09: any step but 100 % showed type icons only, everywhere).
    func checkChipsZoom() {
        let dir = ProcessInfo.processInfo.environment["CHIPS_FILES"] ?? "/tmp/ambo-night/b-att-data/files"
        let files = ["Window screenshot.png", "Screen recording.mp4", "Report.pdf"].map { "\(dir)/\($0)" }
        guard files.allSatisfy({ FileManager.default.fileExists(atPath: $0) }) else { return }
        let (window, view) = makeWindow(width: 900, height: 520, dark: false)
        view.load([msg(.assistant, "Готово."), msg(.user, "Вот файлы.", attachments: files)])
        let base = TranscriptView.defaultZoomStep
        for step in [base, base + 1, base + 2, base + 3, base - 1, base - 2, base] {
            TranscriptView.setZoomStep(step)
            settle(window, view)
            let deadline = Date().addingTimeInterval(8)
            while FileThumbnails.shared.busy && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            settle(window, view)
            let thumbs = chipsAttachment(view).map { _, v in files.indices.map { v.hasThumbnail($0) } } ?? []
            let pct = Int(TranscriptView.zoomPercents[TranscriptView.zoomStep])
            print("chips zoom \(pct) %: thumbnails \(thumbs)")
            if thumbs != [true, true, true] { failures.append("chips zoom \(pct) %: thumbnails \(thumbs)") }
        }
        window.close()

        // A file deleted after it was shown (agents delete the user's screen recordings once read): its last thumbnail stays
        // at every zoom step, the chip is drawn faded, and a click opens nothing.
        let gone = NSTemporaryDirectory() + "ambo-harness-gone-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: gone, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: gone) }
        let copies = files.map { "\(gone)/\(($0 as NSString).lastPathComponent)" }
        for (a, b) in zip(files, copies) { try? FileManager.default.copyItem(atPath: a, toPath: b) }
        let (w2, v2) = makeWindow(width: 900, height: 520, dark: false)
        var previews: [[String]] = []
        v2.onPreview = { paths, _ in previews.append(paths) }
        v2.load([msg(.assistant, "Готово."), msg(.user, "Вот файлы.", attachments: copies)])
        settle(w2, v2)
        var deadline = Date().addingTimeInterval(8)
        while FileThumbnails.shared.busy && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        try? FileManager.default.removeItem(atPath: copies[1])
        for step in [base + 1, base + 3, base - 2, base] {
            TranscriptView.setZoomStep(step)
            settle(w2, v2)
            deadline = Date().addingTimeInterval(8)
            while FileThumbnails.shared.busy && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            settle(w2, v2)
            let pct = Int(TranscriptView.zoomPercents[TranscriptView.zoomStep])
            guard let (chips, cv) = chipsAttachment(v2) else { failures.append("gone file \(pct) %: no chips view"); continue }
            let thumbs = copies.indices.map { cv.hasThumbnail($0) }
            let faded = copies.indices.map { cv.isMissing($0) }
            print("gone file at \(pct) %: thumbnails \(thumbs), faded \(faded)")
            if thumbs != [true, true, true] { failures.append("gone file \(pct) %: thumbnails \(thumbs)") }
            if faded != [false, true, false] { failures.append("gone file \(pct) %: faded \(faded)") }
            if step == base {
                capture(v2, to: "\(outDir)/chips-gone-file.png")
                let frames = chips.chipFrames(forWidth: cv.bounds.width)
                func click(_ i: Int) {
                    let p = cv.convert(NSPoint(x: frames[i].midX, y: frames[i].midY), to: nil)
                    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                        if let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: 0, windowNumber: w2.windowNumber,
                                                      context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                            type == .leftMouseDown ? cv.mouseDown(with: e) : cv.mouseUp(with: e)
                        }
                    }
                }
                click(1)
                print("click on the gone file: previews \(previews.count)")
                if !previews.isEmpty { failures.append("a click on a gone file asked for a preview") }
                click(2)
                print("click on a file beside it: preview of \(previews.last?.count ?? 0) files")
                if previews.last != [copies[0], copies[2]] { failures.append("preview beside a gone file: \(previews)") }

                // The gone file's menu: nothing to open, save or copy.
                func menu(_ i: Int) -> NSMenu? {
                    let p = cv.convert(NSPoint(x: frames[i].midX, y: frames[i].midY), to: nil)
                    return NSEvent.mouseEvent(with: .rightMouseDown, location: p, modifierFlags: [], timestamp: 0, windowNumber: w2.windowNumber,
                                              context: nil, eventNumber: 0, clickCount: 1, pressure: 1).flatMap { cv.menu(for: $0) }
                }
                let enabled = menu(1)?.items.filter { $0.isEnabled }.map(\.title) ?? ["?"]
                print("gone file menu, enabled: \(enabled)")
                if !enabled.isEmpty { failures.append("gone file menu enables \(enabled)") }

                // Save to the chosen folder, twice: the second copy takes « (2)», as Finder names a taken one.
                let saveDir = "\(gone)/saved"
                try? FileManager.default.createDirectory(atPath: saveDir, withIntermediateDirectories: true)
                defer { UserDefaults.standard.removeObject(forKey: SaveFolder.defaultsKey) }
                func saveItems() -> [String] { menu(0)?.items.map(\.title).filter { $0.hasPrefix("Save") } ?? [] }
                UserDefaults.standard.removeObject(forKey: SaveFolder.defaultsKey)
                if saveItems() != ["Save to “Downloads”", "Save As…"] { failures.append("save items by default: \(saveItems())") }
                SaveFolder.current = nil
                if saveItems() != ["Save As…"] { failures.append("save items when asking: \(saveItems())") }
                SaveFolder.current = "\(gone)/no-such-folder"
                if saveItems() != ["Save As…"] { failures.append("save items with the folder gone: \(saveItems())") }
                // Save As over a taken name (the panel has asked): the new bytes, and nothing left beside it.
                let asDir = "\(gone)/saved-as", taken = "\(asDir)/taken.png"
                try? FileManager.default.createDirectory(atPath: asDir, withIntermediateDirectories: true)
                try? Data("old".utf8).write(to: URL(fileURLWithPath: taken))
                SaveFolder.replace(URL(fileURLWithPath: taken), with: copies[0])
                let asDeadline = Date().addingTimeInterval(3)
                while !FileManager.default.contentsEqual(atPath: copies[0], andPath: taken), Date() < asDeadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
                let asLeft = (try? FileManager.default.contentsOfDirectory(atPath: asDir)) ?? []
                if !FileManager.default.contentsEqual(atPath: copies[0], andPath: taken) || asLeft != ["taken.png"] { failures.append("save as over a taken name: \(asLeft)") }
                SaveFolder.current = saveDir
                for _ in 0..<2 {
                    if let item = menu(0)?.items.first(where: { $0.title == SaveFolder.title(saveDir) }), let action = item.action {
                        NSApp.sendAction(action, to: item.target, from: item)
                    }
                    let deadline = Date().addingTimeInterval(3)
                    let before = (try? FileManager.default.contentsOfDirectory(atPath: saveDir).count) ?? 0
                    while ((try? FileManager.default.contentsOfDirectory(atPath: saveDir).count) ?? 0) == before, Date() < deadline {
                        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                    }
                }
                let saved = ((try? FileManager.default.contentsOfDirectory(atPath: saveDir)) ?? []).sorted()
                let sameBytes = FileManager.default.contentsEqual(atPath: copies[0], andPath: "\(saveDir)/Window screenshot (2).png")
                print("save to the folder twice: \(saved), the copy equal to the file: \(sameBytes)")
                if saved != ["Window screenshot (2).png", "Window screenshot.png"] || !sameBytes { failures.append("save to the folder: \(saved)") }

                // A drag carries the file itself.
                let item = FileDrag.item(copies[0], frame: frames[0], image: cv.snapshot(frames[0]))
                let dragged = (item.item as? NSURL)?.path
                print("drag item: \(dragged ?? "nil"), outside the app \(FileDrag.operation(.outsideApplication) == .copy ? "copy" : "?")")
                if dragged != copies[0] || FileDrag.operation(.outsideApplication) != .copy { failures.append("drag item \(String(describing: dragged))") }
            }
        }
        w2.close()
    }

    func chipsAttachment(_ view: TranscriptView) -> (ChipsAttachment, ChipsView)? {
        guard let storage = view.debugTextView.textStorage else { return nil }
        var found: (ChipsAttachment, ChipsView)?
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
            if let a = value as? ChipsAttachment, let v = a.loadedView as? ChipsView, v.window != nil { found = (a, v) }
        }
        return found
    }
}
