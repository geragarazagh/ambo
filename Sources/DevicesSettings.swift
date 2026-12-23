// Settings ▸ iPhone & iPad: the phones and tablets that reach this Mac's chats, paired from
// here with the iPhone's own camera, without a terminal. Pair shows a QR code of the one-time ambo://pair link (valid 10
// minutes, works once; RemoteDevices.secretLife); the Camera app opens Ambo with it and the phone pairs itself
// (AmboApp's onOpenURL). Revoke disconnects a device at once and its token stops working, as `ambo-cli devices
// revoke` does. Codex pairs its phone the same way (Settings > Connections > «Control this Mac» shows a QR code).
import AppKit
import CoreImage.CIFilterBuiltins

private enum Text {
    static let title = "iPhone & iPad"
    static let device = "Device"
    static let seen = "Last Connected"
    static let connected = "Connected"
    static let never = "Never"
    static let pair = "Pair iPhone or iPad…"
    // nosemgrep (a label, not a code)
    static let code = "Pairing code"
    static let revoke = "Revoke"
    static let note = "Your iPhone and iPad reach this Mac's chats over the local network."
    static let scan = "Scan with the camera on your iPhone or iPad"
    static let scanNote = "The code works once, for 10 minutes. Both devices must be on the same network."
    static let notListening = "Ambo is not listening on the network yet."
    static let done = "Done"
    static let cancel = "Cancel"
    static let revokeQuestion = "Revoke “%@”?"
    static let revokeNote = "It disconnects at once and can reach this Mac again only after pairing anew."
}

@MainActor final class DevicesSettings: NSViewController, NSTableViewDataSource, NSTableViewDelegate, SettingsPane {
    private let table = NSTableView()
    private let revokeButton = NSButton(title: Text.revoke, target: nil, action: nil)
    private var rows: [RemoteDevice] = []
    private var timer: Timer?

    override func loadView() {
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 520, height: 330))
        for (id, title, w) in [("name", Text.device, 260.0), ("seen", Text.seen, 200.0)] {
            let c = NSTableColumn(identifier: .init(id)); c.title = title; c.width = w; table.addTableColumn(c)
        }
        table.style = .inset
        table.usesAlternatingRowBackgroundColors = true
        table.dataSource = self
        table.delegate = self
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let pair = NSButton(title: Text.pair, target: self, action: #selector(pairClicked))
        revokeButton.target = self
        revokeButton.action = #selector(revokeClicked)
        let note = NSTextField(wrappingLabelWithString: Text.note)
        note.textColor = .secondaryLabelColor
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        for x in [scroll, pair, revokeButton, note] as [NSView] { x.translatesAutoresizingMaskIntoConstraints = false; v.addSubview(x) }
        NSLayoutConstraint.activate([
            v.widthAnchor.constraint(equalToConstant: 520), v.heightAnchor.constraint(equalToConstant: 330),
            scroll.topAnchor.constraint(equalTo: v.topAnchor, constant: 20),
            scroll.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 20),
            scroll.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -20),
            scroll.bottomAnchor.constraint(equalTo: pair.topAnchor, constant: -12),
            pair.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            revokeButton.leadingAnchor.constraint(equalTo: pair.trailingAnchor, constant: 8),
            revokeButton.centerYAnchor.constraint(equalTo: pair.centerYAnchor),
            pair.bottomAnchor.constraint(equalTo: note.topAnchor, constant: -10),
            note.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            note.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            note.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -16),
        ])
        view = v
        preferredContentSize = v.frame.size
        reload()
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        // «Connected» follows the phones coming and going while the pane is open.
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.reload() } }
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        timer?.invalidate()
        timer = nil
    }

    func reload() {
        let chosen = table.selectedRow >= 0 && table.selectedRow < rows.count ? rows[table.selectedRow].id : nil
        rows = RemoteDevices.shared.all.sorted { ($0.seen ?? $0.paired) > ($1.seen ?? $1.paired) }
        // Asked every two seconds: rebuilt each time, the list took VoiceOver's place in it away.
        let now = rows.map { [$0.id.uuidString, $0.name, seen($0)] }
        guard now != drawn else { return }
        drawn = now
        // By the device, not the row: the list sorts itself by last seen, and Revoke met another one in its place.
        let selected = chosen.flatMap { id in rows.firstIndex { $0.id == id } } ?? -1
        table.reloadData()
        if selected >= 0 { table.selectRowIndexes([selected], byExtendingSelection: false) }
        revokeButton.isEnabled = table.selectedRow >= 0
    }

    private var drawn: [[String]]?
    private func seen(_ d: RemoteDevice) -> String {
        RemoteServer.shared.connectedDevices.contains(d.id) ? Text.connected
            : d.seen.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? Text.never
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let d = rows[row]
        let s = tableColumn?.identifier.rawValue == "seen" ? seen(d) : d.name
        let f = NSTextField(labelWithString: s)
        f.lineBreakMode = .byTruncatingTail
        if tableColumn?.identifier.rawValue == "seen" { f.textColor = .secondaryLabelColor }
        return f
    }

    func tableViewSelectionDidChange(_ notification: Notification) { revokeButton.isEnabled = table.selectedRow >= 0 }

    /// Asks first, as the system does before it forgets a Bluetooth device: pairing again takes the phone in hand.
    @objc private func revokeClicked() {
        guard table.selectedRow >= 0, table.selectedRow < rows.count, let window = view.window else { return }
        let d = rows[table.selectedRow]
        let a = NSAlert()
        a.messageText = String(format: Text.revokeQuestion, d.name)
        a.informativeText = Text.revokeNote
        a.addButton(withTitle: Text.revoke).hasDestructiveAction = true
        a.addButton(withTitle: Text.cancel)
        a.beginSheetModal(for: window) { [weak self] r in
            MainActor.assumeIsolated {
                guard r == .alertFirstButtonReturn else { return }
                _ = RemoteDevices.shared.revoke(d.id.uuidString)
                self?.reload()
            }
        }
    }

    @objc private func pairClicked() {
        guard let window = view.window, window.attachedSheet == nil, !starting else { return }
        // The first Pair starts the listener (RemoteServer.wantedAtLaunch): its port comes a moment later.
        if RemoteServer.shared.port == 0 {
            RemoteServer.shared.start()
            starting = true
            Task { @MainActor [weak self] in
                defer { self?.starting = false }
                for _ in 0..<30 where RemoteServer.shared.port == 0 { try? await Task.sleep(for: .milliseconds(100)) }
                self?.showPairing(in: window)
            }
            return
        }
        showPairing(in: window)
    }

    private var starting = false
    private func showPairing(in window: NSWindow) {
        guard window.isVisible, window.attachedSheet == nil else { return }
        guard let link = RemoteServer.shared.pairingPayload()?.link, let qr = Self.qr(link.absoluteString, size: 220) else {
            let a = NSAlert()
            a.messageText = Text.notListening
            a.beginSheetModal(for: window)
            return
        }
        let a = NSAlert()
        a.messageText = Text.scan
        a.informativeText = Text.scanNote
        a.icon = nil
        let image = NSImageView(image: qr)
        image.frame = NSRect(x: 0, y: 0, width: 220, height: 220)
        image.setAccessibilityLabel(Text.code)
        a.accessoryView = image
        lastQR = qr
        a.addButton(withTitle: Text.done)
        a.beginSheetModal(for: window) { [weak self] _ in MainActor.assumeIsolated { self?.reload() } }
        // The sheet goes when the device is in, or when its code is spent.
        let before = Set(RemoteDevices.shared.all.map(\.id)), until = Date().addingTimeInterval(RemoteDevices.secretLife)
        let sheet = a.window
        Task { @MainActor in
            while sheet.sheetParent != nil {
                if Date() > until || RemoteDevices.shared.all.contains(where: { !before.contains($0.id) }) { window.endSheet(sheet); return }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    /// A QR code of the text, drawn sharp at `size` points (Core Image's generator, scaled without smoothing).
    static func qr(_ text: String, size: CGFloat) -> NSImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "L"   // the lowest: a long link stays coarse enough for a phone camera at 220 pt
        guard let out = f.outputImage else { return nil }
        let scale = (size * 2 / out.extent.width).rounded(.down)
        let scaled = out.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let rep = NSCIImageRep(ciImage: scaled)
        let img = NSImage(size: NSSize(width: size, height: size))
        img.addRepresentation(rep)
        return img
    }

    static let paneTitle = Text.title
    /// The code the last Pair showed (self-tests read it back).
    private(set) var lastQR: NSImage?
    func debugPair() { pairClicked() }
}
