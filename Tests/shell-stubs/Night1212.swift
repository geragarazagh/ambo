// AMBO_SELFTEST=night1212: what an offscreen copy cannot show, for a TEST copy run ON a test machine's screen (no
// AMBO_OFFSCREEN): the jump-to-bottom button's Liquid Glass as the window server draws it, and Quick Look showing a
// picture anew when the file is overwritten while the panel is open (Finder's behaviour).
// It only arranges each state and logs «STEP name»; the script beside it takes the machine's screen (`vm … shot`).
// Needs a chat titled «Long build chat» and a picture at $AMBO_QL_PICTURE.
import AppKit
import CoreImage

#if STUB_TRANSCRIPT
@MainActor enum Night1212 { static func run() async { SelfTest.log("night1212 needs the real transcript") } }
#else
@MainActor enum Night1212 {
    private static let env = ProcessInfo.processInfo.environment
    private static func pause(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }

    /// A picture of one flat colour with a big label, PNG, written in place (same inode) or atomically (a new file).
    static func draw(_ path: String, _ color: NSColor, _ label: String, atomic: Bool) {
        let size = NSSize(width: 640, height: 400)
        let img = NSImage(size: size, flipped: false) { r in
            color.setFill(); r.fill()
            let a: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 96), .foregroundColor: NSColor.white]
            (label as NSString).draw(at: NSPoint(x: 40, y: 140), withAttributes: a)
            return true
        }
        guard let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return }
        if atomic {
            try? png.write(to: URL(fileURLWithPath: path), options: .atomic)
        } else if let h = FileHandle(forWritingAtPath: path) {
            h.truncateFile(atOffset: 0); h.write(png); try? h.close()
        }
    }

    /// The night's builds as the window server draws them: unread dots in the list, queued pills over the composer
    /// (the data folder carries `unread` and `queued`), light and dark; Settings ▸ General with the new rows.
    static func feat(_ w: NSWindow) async {
        SelfTest.log("STEP feat-light"); await pause(6)
        NSApp.appearance = NSAppearance(named: .darkAqua); await pause(1.5)
        SelfTest.log("STEP feat-dark"); await pause(6)
        NSApp.appearance = nil; await pause(1)
        SettingsWindowController.shared.show(pane: 0); await pause(2)
        SelfTest.log("STEP feat-settings"); await pause(6)
        SelfTest.log("DONE")
    }

    /// AMBO_NIGHT_PART=tryagain, offscreen: a turn that ends on an error offers Try Again, and Try Again sends Claude
    /// Code's nudge as the app's own message and the turn runs. Logs ok/FAIL lines and ALL OK.
    static func tryAgain() async {
        var fails = 0
        func check(_ name: String, _ ok: Bool, _ got: String = "") { if !ok { fails += 1 }; SelfTest.log((ok ? "ok   " : "FAIL ") + name + (ok ? "" : "  got: " + got)) }
        let ctl = Chats.shared.controller(Store.shared.newDraft(model: Catalog.lastUsed.model, effort: Catalog.lastUsed.effort).id)
        ctl.send(text: "FAIL-TURN please", attachments: [], quote: nil)
        for _ in 0..<100 where ctl.busy || ctl.lastError == nil { await pause(0.1) }
        let line = ctl.statusLine ?? ""
        check("an error ends the turn", ctl.lastError == "API Error: Connection error.", ctl.lastError ?? "nil")
        check("the status line offers Try Again", line.hasSuffix("\u{1}Try Again"), line.debugDescription)
        let before = ctl.chat?.messages.count ?? 0
        ctl.statusAction()
        await pause(0.3)
        let last = ctl.chat?.messages.last(where: { $0.role == .user })
        check("Try Again sends the nudge as the app's own", last?.text == AutoResumeText.message && last?.auto == true, "\(last?.text ?? "nil") auto \(String(describing: last?.auto))")
        check("a new turn runs", ctl.busy || (ctl.chat?.messages.count ?? 0) > before + 1, "busy \(ctl.busy)")
        for _ in 0..<100 where ctl.busy { await pause(0.1) }
        check("after a good turn no Try Again", !(ctl.statusLine ?? "").contains("Try Again"), (ctl.statusLine ?? "nil").debugDescription)
        SelfTest.log(fails == 0 ? "ALL OK" : "\(fails) FAILED")
    }

    /// AMBO_NIGHT_PART=reveal, offscreen: a chat found by a search opens at the words, not at its end.
    static func reveal() async {
        var fails = 0
        func check(_ name: String, _ ok: Bool, _ got: String = "") { if !ok { fails += 1 }; SelfTest.log((ok ? "ok   " : "FAIL ") + name + (ok ? "" : "  got: " + got)) }
        guard let m = (NSApp.delegate as? AppDelegate)?.main, let w = m.window,
              let long = Store.shared.chats.values.first(where: { $0.title == "Long build chat" })?.id else { SelfTest.log("FAIL setup"); return }
        w.setFrame(NSRect(x: 0, y: 0, width: 1100, height: 760), display: true)
        m.sidebar.search.stringValue = "step 3 of the build"
        m.sidebar.reload()
        await pause(0.5)
        if env["AMBO_OFFSCREEN"] == nil { NSApp.activate(); w.makeKeyAndOrderFront(nil); SelfTest.log("STEP search-rows"); await pause(12) }
        check("the search lists the chat", m.sidebar.rows.contains(.chat(long)), "\(m.sidebar.rows.count) rows")
        m.sidebar.onSelect?(long, false)
        await pause(1.5)
        let t = m.pane.transcript
        if env["AMBO_OFFSCREEN"] == nil { SelfTest.log("STEP search-opened"); await pause(12) }
        check("opened away from the end", t.distanceFromBottom > 200, "\(Int(t.distanceFromBottom)) pt")
        if let r = t.revealed, let tlm = t.debugTextView.textLayoutManager {
            let s = t.debugTextView.string as NSString
            check("at the found words", s.substring(with: r).lowercased() == "step 3 of the build", s.substring(with: r))
            _ = tlm
            let rect = t.debugTextView.firstRect(forCharacterRange: r, actualRange: nil)
            let visible = t.debugTextView.window.map { $0.convertToScreen(t.debugTextView.convert(t.debugTextView.visibleRect, to: nil)) } ?? .zero
            check("the words on screen", visible.intersects(rect), "\(rect) in \(visible)")
        } else { check("revealed", false, "nil") }
        m.sidebar.search.stringValue = "no such words anywhere 7781"
        m.sidebar.reload()
        await pause(0.3)
        check("nothing found: an empty list", m.sidebar.rows.isEmpty, "\(m.sidebar.rows.count)")
        if env["AMBO_OFFSCREEN"] == nil { SelfTest.log("STEP search-none"); await pause(12) }
        SelfTest.log(fails == 0 ? "ALL OK" : "\(fails) FAILED")
    }

    /// AMBO_NIGHT_PART=pairing, offscreen: Settings ▸ iPhone & iPad shows a QR code that reads back as the one-time
    /// ambo://pair link, and the pane lists a paired device.
    static func pairing() async {
        var fails = 0
        func check(_ name: String, _ ok: Bool, _ got: String = "") { if !ok { fails += 1 }; SelfTest.log((ok ? "ok   " : "FAIL ") + name + (ok ? "" : "  got: " + got)) }
        // Nothing paired yet: no listener (and no local-network prompt) until the first Pair.
        check("not listening at launch while nothing is paired", !RemoteServer.shared.listening || !RemoteDevices.shared.all.isEmpty)
        RemoteServer.shared.start()
        for _ in 0..<50 where RemoteServer.shared.port == 0 { await pause(0.2) }
        if let p = RemoteServer.shared.pairingPayload() { _ = RemoteDevices.shared.pair(secret: p.secret, name: "Test iPhone") }
        SettingsWindowController.shared.show(pane: 4)
        await pause(1)
        guard let pane = (SettingsWindowController.shared.window?.contentViewController as? NSTabViewController)?.tabViewItems[3].viewController as? DevicesSettings else {
            SelfTest.log("FAIL no pane"); return
        }
        pane.reload()
        if env["AMBO_OFFSCREEN"] == nil { SelfTest.log("STEP pair-pane"); await pause(12) }
        check("the pane lists the paired device", RemoteDevices.shared.all.contains { $0.name == "Test iPhone" })
        pane.debugPair()
        await pause(1)
        if env["AMBO_OFFSCREEN"] == nil { SelfTest.log("STEP pair-qr"); await pause(12) }
        if let img = pane.lastQR, let tiff = img.tiffRepresentation, let ci = CIImage(data: tiff),
           let det = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: nil),
           let f = det.features(in: ci).first as? CIQRCodeFeature, let text = f.messageString {
            check("the QR code reads back as an ambo://pair link", text.hasPrefix("ambo://pair?d="), text)
            if let u = URL(string: text), let d = URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems?.first?.value {
                var b = d.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
                while b.count % 4 != 0 { b += "=" }
                let dec = JSONDecoder(); dec.dateDecodingStrategy = .millisecondsSince1970
                let p = Data(base64Encoded: b).flatMap { try? dec.decode(PairingPayload.self, from: $0) }
                check("the link holds a pairing (pin, port, a secret)", p != nil && !(p?.pin.isEmpty ?? true), String(describing: p))
            }
        } else { check("a QR code was drawn and read", false, "nil") }
        if let w = SettingsWindowController.shared.window, let v = w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) { v.cacheDisplay(in: v.bounds, to: rep); try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "/tmp/ambo-night/pairing-pane.png")) }
        SelfTest.log(fails == 0 ? "ALL OK" : "\(fails) FAILED")
    }

    /// AMBO_NIGHT_PART=a11y, offscreen: each chat row is one VoiceOver element with the title, time and last words,
    /// and «Unread» as its value when it is.
    static func a11y() async {
        var fails = 0
        func check(_ name: String, _ ok: Bool, _ got: String = "") { if !ok { fails += 1 }; SelfTest.log((ok ? "ok   " : "FAIL ") + name + (ok ? "" : "  got: " + got)) }
        guard let m = (NSApp.delegate as? AppDelegate)?.main else { SelfTest.log("FAIL setup"); return }
        m.window?.setFrame(NSRect(x: 0, y: 0, width: 1100, height: 900), display: true)
        await pause(1)
        let table = m.sidebar.table
        var rows: [ChatRowView] = []
        for i in 0..<table.numberOfRows { if let v = table.view(atColumn: 0, row: i, makeIfNecessary: true) as? ChatRowView { rows.append(v) } }
        check("rows found", rows.count >= 3, "\(rows.count)")
        for v in rows {
            let label = v.accessibilityLabel() ?? ""
            let c = v.chatID.flatMap { Store.shared.chat($0) }
            SelfTest.log("     row: \(label.prefix(80)) | value \(String(describing: v.accessibilityValue()))")
            check("one element: \(c?.title ?? "?")", v.isAccessibilityElement() && label.hasPrefix(c?.title ?? "§"), label)
            check("unread said: \(c?.title ?? "?")", (v.accessibilityValue() as? String == "Unread") == (c?.unread == true), String(describing: v.accessibilityValue()))
        }
        SelfTest.log(fails == 0 ? "ALL OK" : "\(fails) FAILED")
    }

    static func run() async {
        if env["AMBO_NIGHT_PART"] == "a11y" { await a11y(); return }
        if env["AMBO_NIGHT_PART"] == "tryagain" { await tryAgain(); return }
        if env["AMBO_NIGHT_PART"] == "pairing" { await pairing(); return }
        if env["AMBO_NIGHT_PART"] == "reveal" { await reveal(); return }
        guard let m = (NSApp.delegate as? AppDelegate)?.main, let w = m.window else { SelfTest.log("FAIL no main window"); return }
        NSApp.activate()
        w.setFrame(NSRect(x: 60, y: 60, width: 1100, height: 760), display: true)
        w.makeKeyAndOrderFront(nil)
        guard let long = Store.shared.chats.values.first(where: { $0.title == "Long build chat" })?.id else {
            SelfTest.log("FAIL «Long build chat» missing"); return
        }
        m.open(long)
        await pause(1.5)
        if env["AMBO_NIGHT_PART"] == "feat" { await feat(w); return }
        let t = m.pane.transcript, b = m.pane.jump
        for _ in 0..<5 { t.debugReadBack(400); await pause(0.05) }
        await pause(1)
        SelfTest.log("jump shown \(b.shown) hidden \(b.isHidden) frame \(NSStringFromRect(b.frame))")
        SelfTest.log("STEP jump-light")
        await pause(6)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        await pause(1.5)
        SelfTest.log("STEP jump-dark")
        await pause(6)
        NSApp.appearance = nil
        await pause(1)

        let pic = env["AMBO_QL_PICTURE"] ?? "/tmp/ql-night.png"
        draw(pic, .systemRed, "OLD", atomic: true)
        QuickLook.shared.show([pic], at: 0)
        await pause(3)
        SelfTest.log("ql open \(QuickLook.shared.isOpen)")
        SelfTest.log("STEP ql-1-old")
        await pause(6)
        draw(pic, .systemBlue, "NEW in place", atomic: false)
        await pause(3)
        SelfTest.log("STEP ql-2-in-place")
        await pause(6)
        draw(pic, .systemGreen, "NEW atomic", atomic: true)
        await pause(3)
        SelfTest.log("STEP ql-3-atomic")
        await pause(6)
        SelfTest.log("DONE")
    }
}
#endif
