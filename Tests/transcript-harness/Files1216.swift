import AppKit
import Network
import Synchronization
import WebKit

// Files of every kind in an answer (TranscriptFiles.swift, TranscriptAudio.swift): what each becomes, the frames steady
// while the content arrives, a file changed and gone, one sound at a time, no way out of a web page to the network, and
// a chat of fifty files loaded and scrolled. SAMPLES names a folder of sample files (Tests/make-file-samples).
extension Harness {
    private func rows(_ view: TranscriptView) -> [TranscriptAttachment] {
        guard let s = view.debugTextView.textStorage else { return [] }
        var out: [TranscriptAttachment] = []
        s.enumerateAttribute(.attachment, in: NSRange(location: 0, length: s.length)) { v, _, _ in
            if let a = v as? TranscriptAttachment, !(a is CodeCopyAttachment), !(a is ShareAttachment) { out.append(a) }
        }
        return out
    }

    private func wait(_ window: NSWindow, _ view: TranscriptView, _ seconds: Double, until done: () -> Bool = { false }) {
        let end = Date().addingTimeInterval(seconds)
        repeat { settle(window, view, timeout: 0.1) } while Date() < end && !done()
    }

    func checkFiles() {
        func expect(_ ok: Bool, _ what: String) { if !ok { failures.append("files: " + what) } }
        guard let samples = ProcessInfo.processInfo.environment["SAMPLES"] else { failures.append("files: SAMPLES not set"); return }
        let dir = "/tmp/ambo-files-harness-\(getpid())"
        let fm = FileManager.default
        try? fm.removeItem(atPath: dir)
        try? fm.copyItem(atPath: samples, toPath: dir)
        defer { try? fm.removeItem(atPath: dir) }
        mkfifo(dir + "/pipe.mp3", 0o600)
        func shown(_ n: String) -> ShownFile.Kind? { ShownFile.of(dir + "/" + n, FileStamp.of(dir + "/" + n))?.kind }

        let kinds: [(String, ShownFile.Kind?)] = [
            ("clip1.mp3", .audio), ("sound only.mp4", .audio), ("Screen recording.mp4", .video), ("tall.mov", .video), ("pages.pdf", .pdf),
            ("page.html", .html), ("lines.txt", .text), ("code.swift", .text), ("module.ts", .text), ("data.csv", .text), ("d.json", .text),
            ("doc.docx", .document), ("data.xlsx", .document), ("slides.pptx", .document), ("font.ttf", .document), ("cube.obj", .document),
            ("server.key", .other), ("a.zip", .other), ("folder", .other), ("binary.txt", .other), ("pipe.mp3", nil), ("no such.pdf", nil)]
        for (n, k) in kinds { expect(shown(n) == k, "\(n) is \(shown(n).map { "\($0)" } ?? "nil"), want \(k.map { "\($0)" } ?? "nil")") }

        let text = """
        Пять голосов одной сцены:

        1. **Алексей Борзунов**, ровный, без игры.
           ![Борзунов](\(dir)/clip1.mp3)
        2. **Максим Суханов**, самый мрачный.
           ![Суханов](\(dir)/clip2.mp3)
        3. ![Без слов перед ним](\(dir)/clip3.mp3)

        Запись экрана:

        ![](<\(dir)/Screen recording.mp4>)

        Документ на четыре страницы:

        ![](\(dir)/pages.pdf)

        Страница:

        ![](\(dir)/page.html)

        Код, таблица и короткая заметка:

        ![](\(dir)/code.swift)

        ![](\(dir)/data.csv)

        ![](\(dir)/d.json)

        Презентация, документ и лист:

        ![](\(dir)/slides.pptx)

        ![](\(dir)/doc.docx)

        ![](\(dir)/data.xlsx)

        Архив, папка, удалённый файл:

        ![](\(dir)/a.zip) ![](\(dir)/folder) ![](\(dir)/no-such.mp3)

        Труба остаётся словом: ![труба](\(dir)/pipe.mp3)
        """
        for (width, label) in [(CGFloat(1100), "wide"), (CGFloat(520), "narrow")] { for dark in [false, true] {
            let (w, v) = makeWindow(width: width, height: 1500, dark: dark)
            v.load([msg(.user, "Покажи всё"), msg(.assistant, text)])
            settle(w, v)
            scroll(v, to: 0)
            let before = rows(v).map { $0.size(forWidth: 480) }
            var y: CGFloat = 0, n = 1
            while y < v.debugTextView.frame.height {
                scroll(v, to: y)
                wait(w, v, 0.6)
                wait(w, v, 6) { FilePictures.inFlight == 0 }
                settle(w, v)
                capture(v, to: "\(outDir)/files-\(label)-\(dark ? "dark" : "light")-\(n).png")
                y += 1400; n += 1
            }
            expect(rows(v).map { $0.size(forWidth: 480) } == before, "\(label): a frame changed when its content came")
            if label == "wide", !dark {
                let names = rows(v).map { a -> String in
                    if let f = a as? FileAttachment { return "\(f.shown.kind)" }
                    return a is AudioAttachment ? "audio" : a is ChipsAttachment ? "chip" : "\(type(of: a))"
                }
                print("files: rows \(names.joined(separator: " "))")
                expect(names == ["audio", "audio", "audio", "video", "pdf", "html", "text", "text", "text", "document", "document", "document",
                                 "chip", "chip", "chip"], "rows \(names)")
                let s = storageString(v)
                expect(s.contains("3.\t"), "a numbered item that begins with a file lost its number")
                expect(s.contains("труба"), "the pipe's words are gone")
            }
            w.close()
        } }

        relative(dir, expect)
        playback(dir, expect)
        changes(dir, expect)
        network(dir, expect)
        fifty(dir, expect)
    }

    /// A relative path is a file of the chat's folder; one with no file behind it stays the words it was (2026-12-21).
    private func relative(_ dir: String, _ expect: (Bool, String) -> Void) {
        let (w, v) = makeWindow(width: 900, height: 800, dark: false)
        v.folder = { dir }
        v.load([msg(.assistant, "![a](clip1.mp3)\n\n![nothing named so](no-such-picture.png)")])
        settle(w, v)
        let r = rows(v)
        expect(r.count == 1 && r.first is AudioAttachment, "a relative path: rows \(r.map { "\(type(of: $0))" })")
        expect(storageString(v).contains("nothing named so"), "a relative path to no file did not stay text")
        w.close()
    }

    private func playback(_ dir: String, _ expect: (Bool, String) -> Void) {
        let (w, v) = makeWindow(width: 900, height: 2200, dark: false)
        v.load([msg(.assistant, "![a](\(dir)/clip1.mp3)\n\n![b](\(dir)/clip2.mp3)\n\n![c](<\(dir)/Screen recording.mp4>)\n\n![d](\(dir)/pages.pdf)")])
        wait(w, v, 1)
        let p = AudioPlayback.shared
        p.volume = 0
        let a = rows(v).compactMap { $0 as? AudioAttachment }.compactMap { $0.loadedView as? AudioRowView }
        guard a.count == 2, let film = rows(v)[2].loadedView as? FilmView, let pdf = rows(v)[3].loadedView as? PDFPageView else { expect(false, "rows not made"); return }
        a[0].button.performClick(nil)
        wait(w, v, 1.2)
        let t1 = p.position(of: a[0].path)
        expect(p.playing && p.path == a[0].path && t1 > 0.3, "the first sound does not play (\(t1) s)")
        a[1].button.performClick(nil)
        wait(w, v, 0.8)
        expect(p.path == a[1].path && p.playing, "the second sound did not take over")
        expect(abs(p.position(of: a[0].path) - t1) < 1.2, "the first sound lost its place")
        p.rate = 2
        let t2 = p.position(of: a[1].path)
        wait(w, v, 1)
        let went = p.position(of: a[1].path) - t2
        print("files: at 2× a second of listening is \(went) s of sound; time «\(a[1].time.stringValue)», speed «\(a[0].speed.titleOfSelectedItem ?? "")»")
        expect(went > 1.5, "2× gives \(went)")
        expect(a[0].speed.titleOfSelectedItem == "2×", "the speed is not shared")
        film.start()
        film.playerView?.player?.volume = 0
        wait(w, v, 1.5)
        expect(!p.playing, "the sound goes on under the film")
        expect((film.playerView?.player?.currentTime().seconds ?? 0) > 0.2, "the film does not play")
        a[0].button.performClick(nil)
        wait(w, v, 0.6)
        expect(film.playerView?.player?.rate == 0, "the film goes on under the sound")
        p.pause()
        expect(pdf.pages == 4 && pdf.page == 0, "pages \(pdf.pages)")
        let first = pdf.image
        pdf.goForth()
        wait(w, v, 3) { pdf.image !== first }
        expect(pdf.page == 1 && pdf.image !== first, "the page did not turn")
        for _ in 0..<5 { pdf.goForth() }
        expect(pdf.page == 3, "turned past the last page")
        p.rate = 1
        w.close()
        wait(w, v, 0.1)
    }

    private func changes(_ dir: String, _ expect: (Bool, String) -> Void) {
        let (w, v) = makeWindow(width: 900, height: 2600, dark: false)
        v.load([msg(.assistant, "![](\(dir)/d.json)\n\n![](\(dir)/pages.pdf)\n\n![Голос](\(dir)/clip3.mp3)\n\n![](\(dir)/slides.pptx)")])
        wait(w, v, 2)
        let r = rows(v)
        guard let json = r[0] as? FileAttachment, let tile = r[3].loadedView as? DocumentView, let sound = r[2].loadedView as? AudioRowView,
              let pdf = r[1].loadedView as? PDFPageView else { expect(false, "rows for changes not made"); return }
        let h = json.size(forWidth: 700).height
        try? (1...12).map { "line \($0)" }.joined(separator: "\n").write(toFile: dir + "/d.json", atomically: true, encoding: .utf8)
        try? Data(contentsOf: URL(fileURLWithPath: dir + "/Report.pdf")).write(to: URL(fileURLWithPath: dir + "/pages.pdf"), options: .atomic)
        wait(w, v, 2) { json.text.hasPrefix("line 1") && pdf.pages == 1 }
        expect(json.text.hasPrefix("line 1") && json.size(forWidth: 700).height > h + 40, "a text changed on disk is not shown changed")
        expect(pdf.pages == 1 && pdf.bounds.height < pdf.bounds.width, "a PDF changed on disk is not shown changed (\(pdf.pages) pages, \(pdf.bounds.size))")
        for n in ["slides.pptx", "clip3.mp3", "d.json"] { try? FileManager.default.removeItem(atPath: dir + "/" + n) }
        wait(w, v, 2) { tile.alphaValue < 1 }
        expect(tile.alphaValue < 1 && tile.image != nil, "a document gone is not faded, its picture kept")
        expect(!sound.name.isHidden && sound.name.stringValue == "Голос" && sound.slider.isHidden, "a sound gone does not show its name")
        capture(v, to: "\(outDir)/files-gone.png")
        w.close()
    }

    /// A page that tries every way out, against a listener on this Mac. First without the guard, so that a silent
    /// listener means something.
    private func network(_ dir: String, _ expect: (Bool, String) -> Void) {
        final class Hits: Sendable { let n = Mutex(0) }
        let hits = Hits()
        guard let l = try? NWListener(using: .tcp, on: .any) else { expect(false, "no listener"); return }
        l.newConnectionHandler = { c in
            // Only what carries something: an empty connection ahead of a click goes to this Mac alone (WebPageGuard).
            c.start(queue: .global())
            c.receive(minimumIncompleteLength: 1, maximumLength: 64) { d, _, _, _ in
                if d?.isEmpty == false { hits.n.withLock { $0 += 1 } }
                c.cancel()
            }
        }
        l.start(queue: .global())
        while l.port == nil || l.port?.rawValue == 0 { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        let u = "http://127.0.0.1:\(l.port!.rawValue)"
        let page = dir + "/out.html"
        try? """
        <!doctype html><link rel=stylesheet href="\(u)/a.css"><link rel=preconnect href="\(u)"><link rel=prefetch href="\(u)/p"><img src="\(u)/a.png"><iframe src="\(u)/f"></iframe>
        <form id=f action="\(u)/form"></form><a id=a href="\(u)/link">x</a><p id=local></p><img src="Window screenshot.png" onload="local.textContent='read'">
        <script>
        fetch('\(u)/fetch').catch(()=>{}); navigator.sendBeacon('\(u)/beacon','x'); new WebSocket('\(u.replacingOccurrences(of: "http", with: "ws"))/ws'); new EventSource('\(u)/es');
        new Audio('\(u)/s.mp3').play().catch(()=>{});
        try { const p = new RTCPeerConnection({iceServers:[{urls:'turn:127.0.0.1:\(l.port!.rawValue)?transport=tcp',username:'a',credential:'b'}]}); p.createDataChannel('x'); p.createOffer().then(o=>p.setLocalDescription(o)) } catch (e) {}
        try { new WebTransport("https://127.0.0.1:\(l.port!.rawValue)/") } catch (e) {}
        try { new Worker(URL.createObjectURL(new Blob(["fetch('\(u)/worker')"]))) } catch (e) {}
        setTimeout(()=>window.open('\(u)/open'),200); setTimeout(()=>a.click(),400); setTimeout(()=>f.submit(),600); setTimeout(()=>{location='\(u)/location'},900);
        </script>
        """.write(toFile: page, atomically: true, encoding: .utf8)
        let url = URL(fileURLWithPath: page)

        let open = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        open.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        RunLoop.main.run(until: Date().addingTimeInterval(3))
        let unguarded = hits.n.withLock { $0 }
        open.stopLoading()
        open.loadHTMLString("", baseURL: nil)
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        hits.n.withLock { $0 = 0 }

        let (w, v) = makeWindow(width: 900, height: 700, dark: false)
        v.load([msg(.assistant, "![](\(page))")])
        wait(w, v, 4)
        let guarded = hits.n.withLock { $0 }
        var local = ""
        if let web = (rows(v).first?.loadedView as? WebPageView)?.web {
            web.evaluateJavaScript("document.getElementById('local').textContent") { r, _ in MainActor.assumeIsolated { local = r as? String ?? "" } }
            wait(w, v, 2) { !local.isEmpty }
        }
        print("files: a page's connections out: \(unguarded) without the guard, \(guarded) with it; a picture beside it: «\(local)»")
        expect(unguarded >= 5, "the test page reaches nothing even without the guard (\(unguarded))")
        expect(guarded == 0, "a page reached the network \(guarded) times")
        expect(local == "read", "the page was not shown, or not with the picture beside it")
        l.cancel()
        w.close()
    }

    private func fifty(_ dir: String, _ expect: (Bool, String) -> Void) {
        let kinds = ["clip1.mp3", "Screen recording.mp4", "Report.pdf", "page.html", "lines.txt", "data.csv", "doc.docx", "data.xlsx", "Window screenshot.png", "tall.mov"]
        var chat: [Message] = []
        for i in 0..<50 {   // each its own file, so that no cache answers for another
            let from = kinds[i % kinds.count], to = "\(i)-" + from
            try? FileManager.default.copyItem(atPath: dir + "/" + from, toPath: dir + "/" + to)
            chat.append(msg(.user, "Файл \(i)"))
            chat.append(msg(.assistant, "Вот он, номер \(i):\n\n![](<\(dir)/\(to)>)\n\nИ слова после него."))
        }
        let (w, v) = makeWindow(width: 1000, height: 900, dark: false)
        let t = Date()
        v.load(chat)
        let load = Date().timeIntervalSince(t) * 1000
        settle(w, v)
        let end = v.debugTextView.frame.height
        var worst = 0.0, slow = 0, steps = 0, y = end
        while y > 0 {
            let s = Date()
            autoreleasepool {
                scroll(v, to: y)
                v.layoutSubtreeIfNeeded()
                w.displayIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.001))
            }
            let ms = Date().timeIntervalSince(s) * 1000
            worst = max(worst, ms); steps += 1; if ms > 50 { slow += 1 }
            y -= 60
        }
        wait(w, v, 1)
        let pages = rows(v).compactMap { ($0 as? FileAttachment)?.loadedView as? WebPageView }.filter { $0.web != nil }.count
        print(String(format: "files: fifty in a chat: load %.0f ms, %d scroll steps, worst %.0f ms, over 50 ms: %d; web pages alive %d; %.0f MB",
                     load, steps, worst, slow, pages, residentMB()))
        expect(worst < 250, "a scroll step of \(Int(worst)) ms")
        expect(load < 1000, "load \(Int(load)) ms")
        expect(pages <= WebPageView.spare + 2, "\(pages) web pages alive")
        w.close()
    }
}
