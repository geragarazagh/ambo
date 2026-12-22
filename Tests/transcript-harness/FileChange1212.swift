import AppKit

// A picture or chip file overwritten at the same path is shown changed (FileWatch.swift: a session
// redrew a /tmp picture and the feed kept the old one). Overwritten in place, by an atomic rename, and with other
// dimensions; the inline picture's frame must follow the new proportions (no stretched old pixels) and its pixels the
// new colour, the chip's size text the new size, all within a second, through FSEvents, with no reload.
extension Harness {
    func checkFileChange() {
        func expect(_ ok: Bool, _ what: String) { if !ok { failures.append("file change: " + what) } }
        let dir = "/tmp/ambo-1212-harness-\(getpid())"
        try? FileManager.default.removeItem(atPath: dir)
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let picture = dir + "/pic.png", chip = dir + "/chip.png"
        func png(_ w: Int, _ h: Int, _ color: NSColor, noise: Bool = false) -> Data {
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
                                       hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            color.setFill()
            NSRect(x: 0, y: 0, width: w, height: h).fill()
            NSGraphicsContext.restoreGraphicsState()
            if noise, let data = rep.bitmapData {   // bigger on disk: the size text must change
                for i in stride(from: 0, to: rep.bytesPerRow * h, by: 4) { data[i] = UInt8.random(in: 0...255) }
            }
            return rep.representation(using: .png, properties: [:])!
        }
        func writeInPlace(_ data: Data, _ path: String) {
            let h = FileHandle(forWritingAtPath: path)!
            h.truncateFile(atOffset: 0)
            h.write(data)
            try? h.close()
        }
        func writeAtomic(_ data: Data, _ path: String) { try? data.write(to: URL(fileURLWithPath: path), options: .atomic) }

        try? png(600, 400, .red).write(to: URL(fileURLWithPath: picture))
        try? png(400, 300, .gray).write(to: URL(fileURLWithPath: chip))
        let (window, view) = makeWindow(width: 900, height: 900, dark: false)
        let long = (1...150).map { "Абзац \($0) длинного ответа, чтобы картинка могла уйти из виду." }.joined(separator: "\n\n")
        view.load([msg(.user, "Файл", attachments: [chip]), msg(.assistant, "Картинка:\n\n![](\(picture))\n\nКонец."),
                   msg(.user, "Ещё"), msg(.assistant, long)])
        settle(window, view)
        scroll(view, to: 0)
        settle(window, view)

        func inline() -> (ImageAttachment, NSView)? {
            guard let storage = view.debugTextView.textStorage else { return nil }
            var found: (ImageAttachment, NSView)?
            storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
                if let a = value as? ImageAttachment, let v = a.loadedView, v.window != nil { found = (a, v) }
            }
            return found
        }
        func centreColour() -> NSColor? {
            guard let (_, v) = inline(), let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return nil }
            v.cacheDisplay(in: v.bounds, to: rep)
            return rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2)?.usingColorSpace(.deviceRGB)
        }
        /// The dominant channel (colour management shifts the exact values: pure red is drawn as 0.94, 0.29, 0.18).
        func isColour(_ c: NSColor?, _ want: NSColor) -> Bool {
            guard let c else { return false }
            let ch = [c.redComponent, c.greenComponent, c.blueComponent]
            let i = want == .red ? 0 : want == .green ? 1 : 2
            return ch.indices.allSatisfy { $0 == i || ch[i] > ch[$0] + 0.3 }
        }
        /// Waits up to `limit` seconds, the run loop turning (FSEvents is delivered on it), until `done`.
        func wait(_ limit: TimeInterval, _ done: () -> Bool) -> TimeInterval? {
            let start = Date()
            while Date().timeIntervalSince(start) < limit {
                settle(window, view, timeout: 0.2)
                if done() { return Date().timeIntervalSince(start) }
            }
            return nil
        }
        func aspect() -> CGFloat { inline().map { $0.1.bounds.width / max($0.1.bounds.height, 1) } ?? 0 }

        expect(isColour(centreColour(), .red), "the first picture is not drawn (\(centreColour().map { "\($0)" } ?? "none"))")
        expect(abs(aspect() - 1.5) < 0.02, "first aspect \(aspect())")

        writeInPlace(png(600, 400, .blue), picture)
        let t1 = wait(2) { isColour(centreColour(), .blue) }
        print("file change: in place, same size: new picture after \(t1.map { "\(Int($0 * 1000)) ms" } ?? "never")")
        expect((t1 ?? 9) < 1, "in-place overwrite not shown within 1 s")

        writeAtomic(png(300, 600, .green), picture)
        let t2 = wait(2) { isColour(centreColour(), .green) && abs(aspect() - 0.5) < 0.02 }
        print("file change: atomic, 300×600: new picture and frame after \(t2.map { "\(Int($0 * 1000)) ms" } ?? "never"), aspect \(aspect())")
        expect((t2 ?? 9) < 1, "atomic overwrite with other dimensions not shown within 1 s (aspect \(aspect()))")

        let chipsBefore = chipsAttachment(view)?.0.sizes.first ?? nil
        writeAtomic(png(800, 600, .gray, noise: true), chip)
        let t3 = wait(2) { (chipsAttachment(view)?.0.sizes.first ?? nil) != chipsBefore }
        let chipsAfter = chipsAttachment(view)?.0.sizes.first ?? nil
        print("file change: chip size text \(chipsBefore ?? "-") → \(chipsAfter ?? "-") after \(t3.map { "\(Int($0 * 1000)) ms" } ?? "never")")
        expect((t3 ?? 9) < 1, "chip size text not updated within 1 s")
        // Without FSEvents (a network volume): the re-check a key window or an active app runs finds the change at once.
        writeInPlace(png(300, 600, .red), picture)
        let before = inline()?.0.stamp
        FileWatch.shared.recheckAll(reason: "key")
        // Read off the main thread since 2026-12-22 (a dead network share held the window): a moment later, not in the same call.
        _ = wait(1) { inline()?.0.stamp != before }
        expect(inline()?.0.stamp != before && inline()?.0.stamp == FileStamp.of(picture), "re-check on key did not see the change")
        let t4 = wait(2) { isColour(centreColour(), .red) }
        print("file change: re-check on key: new picture after \(t4.map { "\(Int($0 * 1000)) ms" } ?? "never")")
        expect(t4 != nil, "re-check on key: picture not redrawn")
        // Changed while scrolled out of view (its view off the window, not watched): right when it comes back.
        let bottom = view.debugTextView.frame.height
        scroll(view, to: bottom)
        settle(window, view)
        let away = inline() == nil
        writeAtomic(png(600, 200, .blue), picture)
        settle(window, view, timeout: 0.6)
        scroll(view, to: 0)
        let t5 = wait(2) { isColour(centreColour(), .blue) && abs(aspect() - 3) < 0.05 }
        print("file change: changed off screen (view away: \(away)): new picture and frame \(t5.map { "\(Int($0 * 1000)) ms" } ?? "never") after coming back, aspect \(aspect())")
        expect(away, "the picture's view stayed on the window while scrolled away")
        expect(t5 != nil, "changed off screen: not shown after coming back (aspect \(aspect()))")
        print("file change: paths watched \(FileWatch.shared.watchedPaths)")
        window.close()
    }
}
