// Settings (Ambo ▸ Settings…, ⌘): the system's settings window with a toolbar of panes, General, Accounts, Chats, Models, iPhone & iPad, the
// window titled by the pane shown, as the system's own apps do. Chats: ChatsSettings.swift. Models
// (ModelsSettings.swift): which models the composer's picker shows, in what order, grouped how, and what a newer model
// does. Every change is saved at once and takes effect at once (Catalog.lineup, Catalog.prefs, SendKey, KeepAwake);
// there is no Apply or Cancel, as in the system's own.
import AppKit
import ServiceManagement

private enum Text {
    static let general = "General"
    static let models = "Models"
    // Safari says «File download location:»; nothing is downloaded here.
    static let saveTo = "Save files to:"
    static let keepAwake = "Keep Mac awake:"
    static let awakeOff = "Off"
    static let awakeOn = "On"
    static let awakeLid = "On with Lid Closed"
    static let awakeOffNote = "The Mac sleeps as set in System Settings, but not while a chat is working."
    static let awakeOnNote = "While Ambo is open, the Mac doesn’t sleep on its own. Closing the lid still puts it to sleep."
    static let awakeLidNote = "While Ambo is open, the Mac doesn’t sleep, even with the lid closed."
    static let awakeApproval = "Turn on Ambo in System Settings > General > Login Items & Extensions to keep the Mac awake with the lid closed."
    static let awakeStarting = "Starting…"
    static let awakeFailed = "Can’t keep the Mac awake with the lid closed: "
    static let openLoginItems = "Open Login Items…"
    // Mail's rule action says «Bounce Icon in Dock» (RulesPreferences.loctable); here a checkbox in sentence case under
    // a «Dock:» label, as Mail's General pane labels its «Dock unread count:».
    static let dock = "Dock:"
    static let bounce = "Bounce icon while a chat is unread"
    static let bounceNote = "Only while Ambo is in the background, until you switch to it."
    // System Settings' own words for a login item («Open at Login», Login Items & Extensions).
    static let login = "Login:"
    static let openAtLogin = "Open at login"
    static let loginNote = "Ambo opens when you log in, so your iPhone connects after a restart."
    static let loginApproval = "Turn on Ambo in System Settings > General > Login Items & Extensions."
}

@MainActor final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    static let shared = SettingsWindowController()
    private let tabs = SettingsTabs()

    private init() {
        // Each pane's title is the window's title while it is shown (the tab controller passes it on), as in the
        // system's own settings windows.
        let generalPane = GeneralSettings()
        generalPane.title = Text.general
        let modelsPane = ModelsSettings()
        modelsPane.title = Text.models
        let general = NSTabViewItem(viewController: generalPane)
        general.label = Text.general
        general.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: Text.general)
        let chatsPane = ChatsSettings()
        chatsPane.title = ChatsSettings.paneTitle
        let chats = NSTabViewItem(viewController: chatsPane)
        chats.label = ChatsSettings.paneTitle
        chats.image = NSImage(systemSymbolName: "bubble.left.and.bubble.right", accessibilityDescription: ChatsSettings.paneTitle)
        let models = NSTabViewItem(viewController: modelsPane)
        models.label = Text.models
        models.image = NSImage(systemSymbolName: "square.stack.3d.up", accessibilityDescription: Text.models)
        // Accounts second, as Mail and Messages order their panes.
        let accountsPane = AccountsSettings()
        accountsPane.title = AccountsSettings.paneTitle
        let accounts = NSTabViewItem(viewController: accountsPane)
        accounts.label = AccountsSettings.paneTitle
        accounts.image = NSImage(systemSymbolName: "at", accessibilityDescription: AccountsSettings.paneTitle)
        tabs.tabStyle = .toolbar
        tabs.addTabViewItem(general)
        tabs.addTabViewItem(accounts)
        tabs.addTabViewItem(chats)
        tabs.addTabViewItem(models)
        let devicesPane = DevicesSettings()
        devicesPane.title = DevicesSettings.paneTitle
        let devices = NSTabViewItem(viewController: devicesPane)
        devices.label = DevicesSettings.paneTitle
        devices.image = NSImage(systemSymbolName: "iphone", accessibilityDescription: DevicesSettings.paneTitle)
        tabs.addTabViewItem(devices)
        // AppWindow: a test copy keeps it off every screen too.
        let w = AppWindow(contentViewController: tabs)
        w.styleMask = [.titled, .closable]
        w.toolbarStyle = .preference
        w.isRestorable = false
        super.init(window: w)
        // The panes' toolbar is the tab view's own: no display-mode right-click either.
        w.toolbar?.allowsUserCustomization = false
        w.toolbar?.allowsDisplayModeCustomization = false
        tabs.fitWindow()
        w.center()
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    /// `pane`: 0 General, 1 Accounts, 2 Chats, 3 Models, 4 iPhone & iPad; nil keeps the pane last shown.
    func show(pane: Int? = nil) {
        if let pane { tabs.selectedTabViewItemIndex = pane }
        // Opening Settings asks both CLIs for their models again (at most once a minute); the kept list shows meanwhile.
        ModelDiscovery.shared.refresh()
        for item in tabs.tabViewItems { (item.viewController as? SettingsPane)?.reload() }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }
}

@MainActor protocol SettingsPane { func reload() }

/// The panes' controller: the window takes each pane's own size, top edge kept, as the system's settings windows do.
@MainActor final class SettingsTabs: NSTabViewController {
    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        fitWindow()
    }

    func fitWindow() {
        guard let w = view.window, let pane = tabViewItems[selectedTabViewItemIndex].viewController?.view else { return }
        pane.layoutSubtreeIfNeeded()
        let size = pane.fittingSize
        guard size.width > 0, size.height > 0 else { return }
        var frame = w.frameRect(forContentRect: NSRect(origin: .zero, size: size))
        frame.origin = NSPoint(x: w.frame.minX, y: w.frame.maxY - frame.height)
        w.setFrame(frame, display: true, animate: w.isVisible)
    }
}

/// The General pane: where a file is saved (SaveFolder.swift), whether the Dock icon bounces while a chat is unread (Unread.swift), and whether
/// the Mac sleeps while Ambo is open (KeepAwake.swift); each a labelled control with a line under it saying what it does.
@MainActor final class GeneralSettings: NSViewController, SettingsPane {
    private let folder = FolderPopup()
    private let folderNote = NSTextField(wrappingLabelWithString: FolderPopup.note)
    private let savePopup = SaveFolderPopup()
    private let saveNote = NSTextField(wrappingLabelWithString: "")
    private let awakePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let awakeNote = NSTextField(wrappingLabelWithString: "")
    private let approve = NSButton(title: Text.openLoginItems, target: nil, action: nil)
    private let bounce = NSButton(checkboxWithTitle: Text.bounce, target: nil, action: nil)
    private let bounceNote = NSTextField(wrappingLabelWithString: Text.bounceNote)
    private let login = NSButton(checkboxWithTitle: Text.openAtLogin, target: nil, action: nil)
    private let loginNote = NSTextField(wrappingLabelWithString: Text.loginNote)
    private var loginAsk: Task<Void, Never>?
    private var endUnderNote: NSLayoutConstraint?
    private var endUnderButton: NSLayoutConstraint?
    /// Set elsewhere (`ambo-cli save-to`, `dock-bounce`, `keep-awake`) or the helper's state changed: the open pane follows.
    /// On the main queue: defaults written on another thread post there.
    private var observers: [NSObjectProtocol] = []
    isolated deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    override func loadView() {
        let v = NSView()
        let folderLabel = NSTextField(labelWithString: "Working folder:")
        folderLabel.alignment = .right
        let saveLabel = NSTextField(labelWithString: Text.saveTo)
        saveLabel.alignment = .right
        let awakeLabel = NSTextField(labelWithString: Text.keepAwake)
        awakeLabel.alignment = .right
        for (title, mode) in [(Text.awakeOff, KeepAwakeMode.off), (Text.awakeOn, .on), (Text.awakeLid, .lid)] {
            awakePopup.addItem(withTitle: title)
            awakePopup.lastItem?.representedObject = mode.rawValue
        }
        awakePopup.target = self
        awakePopup.action = #selector(awakeChosen)
        approve.target = self
        approve.action = #selector(openApproval)
        let dockLabel = NSTextField(labelWithString: Text.dock)
        dockLabel.alignment = .right
        bounce.target = self
        bounce.action = #selector(bounceChosen)
        let loginLabel = NSTextField(labelWithString: Text.login)
        loginLabel.alignment = .right
        login.target = self
        login.action = #selector(loginChosen)
        approve.bezelStyle = .push
        approve.controlSize = .small
        approve.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        for n in [folderNote, saveNote, awakeNote, bounceNote, loginNote] {
            n.textColor = .secondaryLabelColor
            n.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        }
        folder.setAccessibilityTitleUIElement(folderLabel)
        savePopup.setAccessibilityTitleUIElement(saveLabel)
        awakePopup.setAccessibilityTitleUIElement(awakeLabel)
        for s in [folderLabel, folder, folderNote, saveLabel, savePopup, saveNote, dockLabel, bounce, bounceNote, loginLabel, login, loginNote, awakeLabel, awakePopup, awakeNote, approve] as [NSView] {
            s.translatesAutoresizingMaskIntoConstraints = false; v.addSubview(s)
        }
        NSLayoutConstraint.activate([
            // 460: the longest label, «Remove agent list items:», keeps the 20 pt margin the system's panes keep.
            v.widthAnchor.constraint(equalToConstant: 460),
            folder.topAnchor.constraint(equalTo: v.topAnchor, constant: 20),
            folder.leadingAnchor.constraint(equalTo: v.centerXAnchor, constant: -50),
            folder.widthAnchor.constraint(greaterThanOrEqualToConstant: 160),
            folderLabel.trailingAnchor.constraint(equalTo: folder.leadingAnchor, constant: -8),
            folderLabel.firstBaselineAnchor.constraint(equalTo: folder.firstBaselineAnchor),
            folderNote.topAnchor.constraint(equalTo: folder.bottomAnchor, constant: 6),
            folderNote.leadingAnchor.constraint(equalTo: folder.leadingAnchor, constant: 3),
            folderNote.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -20),
            savePopup.topAnchor.constraint(equalTo: folderNote.bottomAnchor, constant: 18),
            savePopup.leadingAnchor.constraint(equalTo: folder.leadingAnchor),
            savePopup.widthAnchor.constraint(greaterThanOrEqualToConstant: 160),
            saveLabel.trailingAnchor.constraint(equalTo: savePopup.leadingAnchor, constant: -8),
            saveLabel.firstBaselineAnchor.constraint(equalTo: savePopup.firstBaselineAnchor),
            saveNote.topAnchor.constraint(equalTo: savePopup.bottomAnchor, constant: 6),
            saveNote.leadingAnchor.constraint(equalTo: folderNote.leadingAnchor),
            saveNote.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -20),
            bounce.topAnchor.constraint(equalTo: saveNote.bottomAnchor, constant: 18),
            bounce.leadingAnchor.constraint(equalTo: folder.leadingAnchor, constant: 2),
            dockLabel.trailingAnchor.constraint(equalTo: folder.leadingAnchor, constant: -8),
            dockLabel.firstBaselineAnchor.constraint(equalTo: bounce.firstBaselineAnchor),
            bounceNote.topAnchor.constraint(equalTo: bounce.bottomAnchor, constant: 6),
            bounceNote.leadingAnchor.constraint(equalTo: folderNote.leadingAnchor),
            bounceNote.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -20),
            login.topAnchor.constraint(equalTo: bounceNote.bottomAnchor, constant: 18),
            login.leadingAnchor.constraint(equalTo: folder.leadingAnchor, constant: 2),
            loginLabel.trailingAnchor.constraint(equalTo: folder.leadingAnchor, constant: -8),
            loginLabel.firstBaselineAnchor.constraint(equalTo: login.firstBaselineAnchor),
            loginNote.topAnchor.constraint(equalTo: login.bottomAnchor, constant: 6),
            loginNote.leadingAnchor.constraint(equalTo: folderNote.leadingAnchor),
            loginNote.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -20),
            awakePopup.topAnchor.constraint(equalTo: loginNote.bottomAnchor, constant: 18),
            awakePopup.leadingAnchor.constraint(equalTo: folder.leadingAnchor),
            awakeLabel.trailingAnchor.constraint(equalTo: awakePopup.leadingAnchor, constant: -8),
            awakeLabel.firstBaselineAnchor.constraint(equalTo: awakePopup.firstBaselineAnchor),
            awakeNote.topAnchor.constraint(equalTo: awakePopup.bottomAnchor, constant: 6),
            awakeNote.leadingAnchor.constraint(equalTo: folderNote.leadingAnchor),
            awakeNote.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -20),
            approve.topAnchor.constraint(equalTo: awakeNote.bottomAnchor, constant: 8),
            approve.leadingAnchor.constraint(equalTo: folder.leadingAnchor),
        ])
        // The pane ends under the approval button only while it shows.
        endUnderNote = awakeNote.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -20)
        endUnderButton = approve.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -20)
        view = v
        reload()
        let nc = NotificationCenter.default
        observers = [
            nc.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
                // Closed or behind another pane, it is read again when it shows: any default of the app changing rebuilt it.
                MainActor.assumeIsolated { if self?.view.window?.isVisible == true { self?.reload() } }
            },
            nc.addObserver(forName: KeepAwake.changed, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reload() }
            },
        ]
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        reload()
    }

    func reload() {
        folder.reload()
        savePopup.reload()
        saveNote.stringValue = SaveFolder.current == nil ? SaveFolderPopup.askNote : SaveFolderPopup.note
        bounce.state = Unread.bounces ? .on : .off
        // Read from the system each time: the user may change it in System Settings' Login Items.
        reloadLogin()
        let mode = KeepAwakeMode.current
        awakePopup.selectItem(at: awakePopup.indexOfItem(withRepresentedObject: mode.rawValue))
        var needsApproval = false
        switch mode {
        case .off: awakeNote.stringValue = Text.awakeOffNote
        case .on: awakeNote.stringValue = Text.awakeOnNote
        case .lid:
            switch KeepAwake.shared.lid {
            case .needsApproval: awakeNote.stringValue = Text.awakeApproval; needsApproval = true
            case .starting: awakeNote.stringValue = Text.awakeStarting
            case .failed(let why): awakeNote.stringValue = Text.awakeFailed + why + "."
            case .active, .notAsked: awakeNote.stringValue = Text.awakeLidNote
            }
        }
        approve.isHidden = !needsApproval
        endUnderButton?.isActive = false
        endUnderNote?.isActive = false
        (needsApproval ? endUnderButton : endUnderNote)?.isActive = true
        (parent as? SettingsTabs)?.fitWindow()
    }

    @objc private func awakeChosen() {
        guard let raw = awakePopup.selectedItem?.representedObject as? String, let mode = KeepAwakeMode(rawValue: raw) else { return }
        KeepAwakeMode.current = mode
        KeepAwake.shared.apply()
        reload()
    }

    @objc private func bounceChosen() { Unread.bounces = bounce.state == .on }

    /// Apple's way for a windowed app to open at login (SMAppService.mainApp, macOS 13); off until the user turns it on, as
    /// Apple asks of a login item. A failure is said in the note and the box shows the system's state again.
    @objc private func loginChosen() {
        do {
            if login.state == .on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            reloadLogin()
        } catch {
            reloadLogin(failure: error.localizedDescription)
        }
    }

    /// The state is read off the main thread: the answer comes from another process, and waiting for it held the window
    /// for 0.3-0.5 s (three stalls in the log, 2026-12-16 and 17). Only the newest question's answer is shown.
    private func reloadLogin(failure: String? = nil) {
        loginAsk?.cancel()
        loginAsk = Task { [weak self] in
            let ls = await Task.detached { SMAppService.mainApp.status }.value
            guard let self, !Task.isCancelled else { return }
            self.login.state = ls == .enabled || ls == .requiresApproval ? .on : .off
            self.loginNote.stringValue = failure ?? (ls == .requiresApproval ? Text.loginApproval : Text.loginNote)
            (self.parent as? SettingsTabs)?.fitWindow()
        }
    }

    @objc private func openApproval() { KeepAwake.shared.openApproval() }
}

/// Settings ▸ Accounts: the providers' CLIs, installed and signed in or not, each with its next step (Accounts.swift).
@MainActor final class AccountsSettings: NSViewController, SettingsPane {
    static let paneTitle = "Accounts"
    static let note = "Ambo talks to each model through its maker’s own command-line tool, signed in with your own account. Installing and signing in run the tool’s own steps in Terminal."
    static let automaticNote = "New versions are installed while none of the tool’s chats are working."
    static let manualNote = "Nothing is installed until you click Update. In Terminal, each tool follows its own settings."
    private let automatic = NSButton(checkboxWithTitle: "Update automatically", target: nil, action: nil)
    private let updatesNote = NSTextField(wrappingLabelWithString: "")
    private var observer: NSObjectProtocol?

    override func loadView() {
        let v = NSView()
        let list = AccountsView()
        let note = NSTextField(wrappingLabelWithString: Self.note)
        automatic.target = self
        automatic.action = #selector(automaticChosen)
        for n in [note, updatesNote] {
            n.textColor = .secondaryLabelColor
            n.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        }
        for s in [list, note, automatic, updatesNote] as [NSView] { s.translatesAutoresizingMaskIntoConstraints = false; v.addSubview(s) }
        NSLayoutConstraint.activate([
            v.widthAnchor.constraint(equalToConstant: 440),
            list.topAnchor.constraint(equalTo: v.topAnchor, constant: 20),
            list.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 20),
            list.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -20),
            note.topAnchor.constraint(equalTo: list.bottomAnchor, constant: 18),
            note.leadingAnchor.constraint(equalTo: list.leadingAnchor),
            note.trailingAnchor.constraint(equalTo: list.trailingAnchor),
            automatic.topAnchor.constraint(equalTo: note.bottomAnchor, constant: 18),
            automatic.leadingAnchor.constraint(equalTo: list.leadingAnchor),
            // Under the checkbox's title, past its box, as the system's panes set such a note.
            updatesNote.topAnchor.constraint(equalTo: automatic.bottomAnchor, constant: 4),
            updatesNote.leadingAnchor.constraint(equalTo: list.leadingAnchor, constant: 20),
            updatesNote.trailingAnchor.constraint(equalTo: list.trailingAnchor),
            updatesNote.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -20),
        ])
        view = v
        // `ambo-cli tools auto` changes it too.
        observer = NotificationCenter.default.addObserver(forName: Accounts.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.showAutomatic() }
        }
        showAutomatic()
    }
    isolated deinit { observer.map(NotificationCenter.default.removeObserver) }

    private func showAutomatic() {
        let on = CLIUpdates.automatic
        automatic.state = on ? .on : .off
        let words = on ? Self.automaticNote : Self.manualNote
        guard updatesNote.stringValue != words else { return }
        updatesNote.stringValue = words
        (parent as? SettingsTabs)?.fitWindow()
    }

    @objc private func automaticChosen() { CLIUpdates.shared.setAutomatic(automatic.state == .on) }

    func reload() { Accounts.shared.refresh() }
}
