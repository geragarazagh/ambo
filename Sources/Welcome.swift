// The first launch on a Mac (no folder chosen and no chat yet): a sheet over the main window that asks where chats run
// and connects the providers' CLIs (Accounts.swift), the way Mail's first launch asks for an account before anything
// else. Continue keeps the folder shown and closes it; everything in it stays in Settings (General, Accounts).
// On first launch Ambo asks for the working folder and connects Antigravity, Claude Code and Codex
// in a couple of clear clicks.
import AppKit

@MainActor enum Welcome {
    static let title = "Welcome to Ambo"
    static let subtitle = "Ambo talks to the models through their makers’ own command-line tools, signed in with your own accounts."

    /// A first launch: nothing chosen, nothing written yet. A Mac that had Ambo before (chats with something in them)
    /// never sees it. The window's own empty New Chat does not count (it exists before this is asked, so the
    /// sheet never came on a clean machine). Nor do helpers.
    static var due: Bool {
        // Not over a self-test, which nobody would answer it in.
        !WorkingFolder.chosen && ProcessInfo.processInfo.environment["AMBO_SELFTEST"] == nil && Array(Store.shared.chats.values).allSatisfy { $0.messages.isEmpty && !$0.isDraftWithText }
    }

    private static var sheet: NSWindow?

    static func show(over window: NSWindow) {
        guard sheet == nil else { return }
        let vc = WelcomeController()
        let s = NSWindow(contentViewController: vc)
        s.styleMask = [.titled]
        s.preventsApplicationTerminationWhenModal = false   // ⌘Q over it did nothing
        sheet = s
        window.beginSheet(s) { _ in sheet = nil }
    }

    static func close() {
        guard let s = sheet else { return }
        s.sheetParent?.endSheet(s)
    }
}

@MainActor private final class WelcomeController: NSViewController {
    override func loadView() {
        let v = NSView()
        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        let title = NSTextField(labelWithString: Welcome.title)
        title.font = .systemFont(ofSize: 22, weight: .bold)
        let subtitle = NSTextField(wrappingLabelWithString: Welcome.subtitle)
        subtitle.textColor = .secondaryLabelColor
        subtitle.alignment = .center

        let folderHead = Self.heading("Working Folder")
        let folder = FolderPopup()
        let folderNote = NSTextField(wrappingLabelWithString: FolderPopup.note)
        folderNote.textColor = .secondaryLabelColor
        folderNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)

        let accountsHead = Self.heading("Accounts")
        let accounts = AccountsView()
        let accountsNote = NSTextField(wrappingLabelWithString: "Connect at least one. Each button runs the tool’s own steps in Terminal, or opens its maker’s page; Ambo notices when they are done.")
        accountsNote.textColor = .secondaryLabelColor
        accountsNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)

        let go = NSButton(title: "Continue", target: self, action: #selector(done))
        // nosemgrep (the Return key as a key equivalent, not a secret)
        go.keyEquivalent = "\r"
        go.bezelStyle = .push

        for s in [icon, title, subtitle, folderHead, folder, folderNote, accountsHead, accounts, accountsNote, go] as [NSView] {
            s.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(s)
        }
        let m: CGFloat = 28
        NSLayoutConstraint.activate([
            v.widthAnchor.constraint(equalToConstant: 480),
            icon.topAnchor.constraint(equalTo: v.topAnchor, constant: 24),
            icon.centerXAnchor.constraint(equalTo: v.centerXAnchor),
            icon.widthAnchor.constraint(equalToConstant: 72),
            icon.heightAnchor.constraint(equalToConstant: 72),
            title.topAnchor.constraint(equalTo: icon.bottomAnchor, constant: 10),
            title.centerXAnchor.constraint(equalTo: v.centerXAnchor),
            subtitle.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 6),
            subtitle.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: m + 12),
            subtitle.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -m - 12),

            folderHead.topAnchor.constraint(equalTo: subtitle.bottomAnchor, constant: 24),
            folderHead.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: m),
            folder.topAnchor.constraint(equalTo: folderHead.bottomAnchor, constant: 8),
            folder.leadingAnchor.constraint(equalTo: folderHead.leadingAnchor),
            folder.widthAnchor.constraint(greaterThanOrEqualToConstant: 200),
            folderNote.topAnchor.constraint(equalTo: folder.bottomAnchor, constant: 6),
            folderNote.leadingAnchor.constraint(equalTo: folderHead.leadingAnchor, constant: 3),
            folderNote.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -m),

            accountsHead.topAnchor.constraint(equalTo: folderNote.bottomAnchor, constant: 22),
            accountsHead.leadingAnchor.constraint(equalTo: folderHead.leadingAnchor),
            accounts.topAnchor.constraint(equalTo: accountsHead.bottomAnchor, constant: 10),
            accounts.leadingAnchor.constraint(equalTo: folderHead.leadingAnchor),
            accounts.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -m),
            accountsNote.topAnchor.constraint(equalTo: accounts.bottomAnchor, constant: 12),
            accountsNote.leadingAnchor.constraint(equalTo: folderHead.leadingAnchor),
            accountsNote.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -m),

            go.topAnchor.constraint(equalTo: accountsNote.bottomAnchor, constant: 22),
            go.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -m + 6),
            go.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -20),
            go.widthAnchor.constraint(greaterThanOrEqualToConstant: 90),
        ])
        view = v
    }

    private static func heading(_ s: String) -> NSTextField {
        let t = NSTextField(labelWithString: s)
        t.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        return t
    }

    @objc private func done() {
        // The folder shown is the one chosen, even untouched: the sheet does not come again.
        WorkingFolder.current = WorkingFolder.current
        // The first chat on a tool that is connected: with Antigravity alone signed in it opened on Claude and failed.
        let ready = Accounts.shared.states.filter(\.value.ready).keys
        if !ready.isEmpty, !ready.contains(Catalog.lastUsed.model.provider), let m = Catalog.visible.first(where: { ready.contains($0.provider) }) {
            Catalog.remember(model: m.id, effort: Catalog.effort(Catalog.defaultEffort, for: m))
            if let open = (NSApp.delegate as? AppDelegate)?.main?.pane.chatID, let c = Store.shared.chat(open), c.messages.isEmpty, !ready.contains(c.provider) {
                Chats.shared.controller(open).setModel(m.id)
            }
        }
        Welcome.close()
    }
}
