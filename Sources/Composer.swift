// The composer: one Liquid Glass pill as wide as the transcript's column. Top to bottom: file chips, the text with its inline quote tokens (grows to a limit, then scrolls), and one row
// of controls: + (a menu, as Messages' Apps button: Attach Files…, Folder; it used to be the Open panel at once),
// the model and its effort, the microphone (Dictation.swift; only with STT on the Mac) and Send (Stop while the model works
// and the field is empty). Each stands in its own place whatever happens; while the person dictates the wave stands in
// the text's place (ComposerDictation.swift). No folder, no toggles. A sent message carries its quotes inside the text as Markdown block quotes, where the user placed them.
import AppKit

private enum Text {
    static let placeholder = "Anything"
    static let message = "Message"
    static let attach = "Attach Files"
    static let attachFiles = "Attach Files…"   // Mail's File ▸ Attach Files…
    static let folder = "Folder"
    static let send = "Send"
    static let stop = "Stop"
    static let model = "Model"
    static let effort = "Effort"
    static let dictate = "Dictate"
    static let stopDictation = "Stop Dictation"
    static let sttBusy = "STT is busy with another dictation."
    static let cancelDictation = "Cancel Dictation"
    static let notHeard = "The dictation was not recognised."
    static let inHistory = "The recording is in STT’s history."
    // Undo step names, as Mail names its own (Edit ▸ Undo Paste, File ▸ Attach Files…, Remove Attachments).
    static let pasteStep = "Paste"
    static let attachStep = "Attach File"
    static let removeStep = "Remove Attachment"
    static func fileGone(_ name: String) -> String { "“\(name)” can’t be found." }
    static func filesGone(_ n: Int) -> String { "\(n) attached files can’t be found." }
    static let notSent = "The message was not sent."
}

@MainActor final class Composer: NSView {
    var onSend: ((_ text: String, _ attachments: [String], _ quote: String?) -> Void)?
    /// The chat's folder, and whether it can be changed now (nothing of the chat runs); the choice goes to `onFolder`.
    var folder: (() -> (path: String, free: Bool)?)?
    var onFolder: ((String, UUID?) -> Void)?
    /// Files chosen in the Open panel, with the chat it was opened for.
    var onChosenFiles: (([String], UUID?) -> Void)?
    var onStop: (() -> Void)?
    var chatID: (() -> UUID?)?
    var onModel: ((String) -> Void)?
    var onEffort: ((String) -> Void)?
    var onResize: (() -> Void)?
    /// The text or the attachments changed (the pane keeps them as the chat's draft).
    var onDraftChange: (() -> Void)?

    let textView = ComposerTextView.make()
    private let glass = NSGlassEffectView()
    private let chips = ChipsBar()
    private let textScroll = NSScrollView()
    private let plus = NSButton()
    private let modelPopup = UpwardPopUpButton(frame: .zero, pullsDown: false)
    private let effortPopup = UpwardPopUpButton(frame: .zero, pullsDown: false)
    private let sendButton = NSButton()
    private let mic = NSButton()
    private let wave = DictationWave()
    private let stopMark = StopMark()
    /// Throws the dictation away, as Esc does; at the far end from «stop» and Send.
    private let cancelButton = NSButton()
    private let spoken = NSTextField(labelWithString: "0:00")
    /// A dictation has the composer (it is being said, or its last words are read).
    private var dictating = false
    private var turn = 0
    /// The text's row is one line high, whatever the text (it is out of sight).
    private var compact = false
    /// The text's height is on its way to another; the layout's own passes leave it alone.
    private var resizing = false
    private let spacer = NSView()
    private let controls = NSStackView()
    private var textHeight: NSLayoutConstraint!
    private var busy = false
    /// The «/» list (SlashMenu.swift) and what it lists for: the chat's provider and working folder.
    let slash = SlashMenu()
    private var slashSource: (provider: Provider, folder: String)?
    /// The text when Esc closed the list: it stays closed until the text changes.
    private var slashDismissed: String?
    private var slashToken: NSObjectProtocol?
    private var resignToken: NSObjectProtocol?
    /// Set by the pane: the tallest the text grows before it scrolls.
    var maxTextHeight: CGFloat = 220 { didSet { fitText() } }

    /// The text's size at 100 %; it follows the app's zoom with the transcript (`setTextScale`).
    static let baseTextSize: CGFloat = 14
    static let padding: CGFloat = 10
    static let cornerRadius: CGFloat = 22

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        glass.cornerRadius = Self.cornerRadius
        if TestBuild.on {
            // An orange outline: the glass's own tint does not show on an inactive window.
            wantsLayer = true
            layer?.cornerRadius = Self.cornerRadius
            layer?.borderWidth = 2
            layer?.borderColor = NSColor.systemOrange.cgColor
        }
        glass.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glass)
        let content = NSView()
        content.translatesAutoresizingMaskIntoConstraints = false
        glass.contentView = content

        textView.placeholder = Text.placeholder
        textView.setAccessibilityLabel(Text.message)
        textView.setAccessibilityPlaceholderValue(Text.placeholder)
        textView.delegate = self
        textView.onReturn = { [weak self] in self?.sendOrStop(fromReturn: true) }
        textView.onEscape = { [weak self] in
            guard let self else { return }
            if self.busy { self.onStop?() }
        }
        textView.onFiles = { [weak self] in self?.addFiles($0, pasted: true) }
        textView.onSlashKey = { [weak self] in self?.slashKey($0) ?? false }
        slash.onTake = { [weak self] in self?.take($0) }
        slashToken = NotificationCenter.default.addObserver(forName: SlashCatalog.changed, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { if self?.slash.isShown == true { self?.updateSlash() } }
        }
        // Another window or app takes the keyboard: the list goes, as a completion list does.
        resignToken = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: nil, queue: nil) { [weak self] n in
            let w = (n.object as? NSWindow).map(ObjectIdentifier.init)
            MainActor.assumeIsolated { if let self, let win = self.window, w == ObjectIdentifier(win) { self.slash.hide() } }
        }
        textScroll.documentView = textView
        textScroll.drawsBackground = false
        textScroll.hasVerticalScroller = true
        textScroll.autohidesScrollers = true
        textScroll.scrollerStyle = .overlay
        textScroll.translatesAutoresizingMaskIntoConstraints = false
        textView.frame = NSRect(x: 0, y: 0, width: 400, height: 24)
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)

        chips.onChange = { [weak self] in self?.refreshSend(); self?.onResize?(); self?.onDraftChange?() }
        chips.onUserRemove = { [weak self] path in
            guard let self else { return }
            self.setChips(self.chips.paths.filter { $0 != path }, action: Text.removeStep)
        }

        plus.image = NSImage(systemSymbolName: "plus", accessibilityDescription: Text.attach)
        plus.symbolConfiguration = .init(pointSize: 15, weight: .regular)
        plus.isBordered = false
        plus.contentTintColor = .secondaryLabelColor
        plus.toolTip = Text.attach
        plus.target = self
        plus.action = #selector(plusClicked)

        for p in [modelPopup, effortPopup] {
            p.isBordered = false
            p.font = .systemFont(ofSize: 12, weight: .medium)
            p.controlSize = .small
            p.setContentCompressionResistancePriority(.required, for: .horizontal)
            p.setContentHuggingPriority(.required, for: .horizontal)
        }
        modelPopup.toolTip = Text.model
        effortPopup.toolTip = Text.effort
        modelPopup.setAccessibilityLabel(Text.model)
        effortPopup.setAccessibilityLabel(Text.effort)
        modelPopup.target = self
        modelPopup.action = #selector(modelChosen)
        effortPopup.target = self
        effortPopup.action = #selector(effortChosen)

        sendButton.isBordered = false
        sendButton.target = self
        sendButton.action = #selector(sendClicked)
        sendButton.imageScaling = .scaleNone

        mic.image = Self.micImage
        mic.symbolConfiguration = .init(pointSize: 15, weight: .regular)
        mic.isBordered = false
        mic.contentTintColor = .secondaryLabelColor
        mic.toolTip = Text.dictate
        mic.imageScaling = .scaleNone
        mic.target = self
        mic.action = #selector(micClicked)
        cancelButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: Text.cancelDictation)
        cancelButton.symbolConfiguration = .init(pointSize: 12, weight: .medium)
        cancelButton.isBordered = false
        cancelButton.contentTintColor = .secondaryLabelColor
        cancelButton.toolTip = Text.cancelDictation
        cancelButton.imageScaling = .scaleNone
        cancelButton.target = self
        cancelButton.action = #selector(cancelClicked)
        cancelButton.translatesAutoresizingMaskIntoConstraints = false
        spoken.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        spoken.textColor = .secondaryLabelColor
        spoken.translatesAutoresizingMaskIntoConstraints = false
        stopMark.translatesAutoresizingMaskIntoConstraints = false
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        spacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        controls.orientation = .horizontal
        controls.alignment = .centerY
        controls.spacing = 4
        controls.setViews([plus, spacer, modelPopup, effortPopup, mic, sendButton], in: .leading)
        controls.setCustomSpacing(10, after: effortPopup)
        controls.detachesHiddenViews = true
        controls.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [chips, textScroll, controls])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.detachesHiddenViews = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        for v in [wave, spoken, stopMark, cancelButton] as [NSView] { v.alphaValue = 0; v.isHidden = true; content.addSubview(v) }

        textHeight = textScroll.heightAnchor.constraint(equalToConstant: 24)
        let p = Self.padding
        NSLayoutConstraint.activate([
            glass.leadingAnchor.constraint(equalTo: leadingAnchor), glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            glass.topAnchor.constraint(equalTo: topAnchor), glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: p),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -p),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: p),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -8),
            chips.widthAnchor.constraint(equalTo: stack.widthAnchor),
            textScroll.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: 4),
            textScroll.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -4),
            controls.widthAnchor.constraint(equalTo: stack.widthAnchor),
            textHeight,
            plus.widthAnchor.constraint(equalToConstant: 26), plus.heightAnchor.constraint(equalToConstant: 26),
            sendButton.widthAnchor.constraint(equalToConstant: 28), sendButton.heightAnchor.constraint(equalToConstant: 28),
            mic.widthAnchor.constraint(equalToConstant: 28), mic.heightAnchor.constraint(equalToConstant: 28),
            stopMark.centerXAnchor.constraint(equalTo: mic.centerXAnchor), stopMark.centerYAnchor.constraint(equalTo: mic.centerYAnchor),
            stopMark.widthAnchor.constraint(equalToConstant: 26), stopMark.heightAnchor.constraint(equalToConstant: 26),
            // In the text's row and nowhere else: the row of controls stays as it is.
            spoken.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16), spoken.centerYAnchor.constraint(equalTo: textScroll.centerYAnchor),
            // The time's widest ordinary form is left room for, so the wave's edge does not move at ten minutes.
            cancelButton.centerXAnchor.constraint(equalTo: plus.centerXAnchor), cancelButton.centerYAnchor.constraint(equalTo: textScroll.centerYAnchor),
            cancelButton.widthAnchor.constraint(equalToConstant: 24), cancelButton.heightAnchor.constraint(equalToConstant: 24),
            wave.leadingAnchor.constraint(equalTo: cancelButton.trailingAnchor, constant: 4), wave.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -62),
            wave.centerYAnchor.constraint(equalTo: textScroll.centerYAnchor), wave.heightAnchor.constraint(equalToConstant: DictationWave.height),
        ])
        Dictation.shared.add(self)
        refreshSend()
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    /// Its two observers go with it: each window's pane makes a composer, and a closed window's stayed registered.
    isolated deinit {
        slashToken.map(NotificationCenter.default.removeObserver)
        resignToken.map(NotificationCenter.default.removeObserver)
    }

    /// The narrowest the pill can be with every control whole (the widest model and effort names).
    static func minimumWidth() -> CGFloat {
        let p = NSPopUpButton(frame: .zero, pullsDown: false)
        p.isBordered = false
        p.font = .systemFont(ofSize: 12, weight: .medium)
        p.controlSize = .small
        func widest(_ titles: [String]) -> CGFloat {
            titles.map { t -> CGFloat in p.removeAllItems(); p.addItem(withTitle: t); return p.fittingSize.width }.max() ?? 0
        }
        let model = widest(Catalog.visible.map(\.name))
        let effort = widest(["Low", "Medium", "High", Catalog.effortName("xhigh"), "Max"])
        // + 26, gaps, a little room for typing beside nothing (the text has its own row), Send 28, padding.
        return (2 * padding + 26 + 4 + 40 + 4 + model + 4 + effort + 10 + 28 + 4 + 28).rounded(.up)
    }

    /// Chips, one line and the controls: the composer's height at its fullest ordinary state, for the window's minimum.
    static let tallestChrome: CGFloat = 10 + 30 + 6 + 24 + 6 + 28 + 8

    // MARK: state

    /// `oneProvider`: the chat has begun, so only its own provider's models are offered.
    func configure(chat: Chat, oneProvider: Bool = false) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        var selected: NSMenuItem?
        // The user's models in their order (Settings ▸ Models), the chat's own model among them even when hidden.
        let prefs = Catalog.prefs
        let current = Catalog.info(chat.model, provider: chat.provider)
        for (i, section) in Catalog.sections(current: current.id).enumerated() {
            let models = section.models.filter { !oneProvider || $0.provider == chat.provider }
            if models.isEmpty { continue }
            // One list (Settings ▸ Models, Group by: None) has no headers.
            if let prov = section.provider {
                if i > 0, !menu.items.isEmpty { menu.addItem(.separator()) }
                menu.addItem(.sectionHeader(title: Catalog.name(of: prov)))
            }
            for m in models {
                let it = NSMenuItem(title: m.name, action: nil, keyEquivalent: "")
                it.representedObject = m.id
                // A newer model brought in beside the older one (NewModelRule.addAsNew): the system's menu badge.
                if prefs.isFresh(m.id) { it.badge = NSMenuItemBadge(string: ModelsText.new) }
                menu.addItem(it)
                if m.id == current.id { selected = it }
            }
        }
        // A model the CLI no longer lists is in no section: without its own item the pop-up showed the first model, and
        // choosing that switched the chat to it. Shown first, under its stored id, as the effort pop-up below shows it.
        if selected == nil {
            let it = NSMenuItem(title: current.name, action: nil, keyEquivalent: "")
            it.representedObject = chat.model
            if !menu.items.isEmpty { menu.insertItem(.separator(), at: 0) }
            menu.insertItem(it, at: 0)
            selected = it
        }
        modelPopup.menu = menu
        if let selected { modelPopup.select(selected) }

        // The «/» list follows the chat's provider and its folder; a Claude folder never seen is read.
        slashSource = (chat.provider, chat.runFolder)
        SlashCatalog.shared.ensure(chat.provider, folder: chat.runFolder)
        if slash.isShown { updateSlash() }

        let m = current
        // A model with no levels has no pop-up, and one the CLI no longer lists keeps the level it has: nothing chosen there was taken.
        let listed = Catalog.model(chat.model, provider: chat.provider) != nil
        effortPopup.isHidden = m.efforts.isEmpty || !listed && chat.effort.isEmpty
        effortPopup.isEnabled = listed
        effortPopup.removeAllItems()
        for e in m.efforts {
            effortPopup.addItem(withTitle: Catalog.effortName(e))
            effortPopup.lastItem?.representedObject = e
        }
        if let i = effortPopup.itemArray.firstIndex(where: { $0.representedObject as? String == Catalog.effort(chat.effort, for: m) }) {
            effortPopup.selectItem(at: i)
        }
        refreshSend()
    }

    func setBusy(_ b: Bool) {
        guard busy != b else { return }
        busy = b
        refreshSend()
    }

    var draft: ComposerDraft {
        get { ComposerDraft(text: textView.draftText, attachments: chips.paths, quote: nil) }
        set {
            textView.setDraft(newValue.text, quote: newValue.quote)
            // Another chat's draft: the old text's steps go, the window's chat steps stay (ChatUndo.swift).
            textView.forgetTextUndo(alsoFor: self)
            chips.set(newValue.attachments)
            showQuotes()
            fitText()
            refreshSend()
            slashDismissed = nil
            slash.hide()
        }
    }

    /// Files from a paste, a drop or the Open panel: one undo step that takes them off again, named for how they came.
    func addFiles(_ paths: [String], pasted: Bool = false) {
        let have = chips.paths
        var fresh: [String] = []
        for p in paths where !have.contains(p) {
            // A text or a picture pasted again is written anew each time, under a name of its own: the same bytes are the same file.
            // The spare copy goes with the weekly sweep, not here: a file dragged from a chat lies in the same folder and is that chat's.
            let own = p.hasPrefix(Intake.dir.path + "/")
            if !own || !(have + fresh).contains(where: { SameFile.are(URL(fileURLWithPath: $0), URL(fileURLWithPath: p)) }) { fresh.append(p) }
        }
        if !fresh.isEmpty { setChips(have + fresh, action: pasted ? Text.pasteStep : Text.attachStep) }
        window?.makeFirstResponder(textView)
    }

    /// The chips changed by the user's hand, as one step of the window's Edit ▸ Undo; undoing it registers the redo.
    private func setChips(_ new: [String], action: String) {
        let old = chips.paths
        guard old != new else { return }
        if speaking { Dictation.shared.added(new.filter { !old.contains($0) }) }
        textView.breakUndoCoalescing()
        if new.count > old.count, Array(new.prefix(old.count)) == old { chips.add(Array(new.dropFirst(old.count))) }
        else if new == old.filter(new.contains) { chips.keep(only: new) } else { chips.set(new) }
        guard let um = textView.undoManager else { return }
        um.registerUndo(withTarget: self) { c in MainActor.assumeIsolated { c.setChips(old, action: action) } }
        um.setActionName(action)
    }

    /// A quote from the transcript: a token at the caret, and the caret ready after it.
    func insertQuote(_ q: String) {
        textView.insertQuote(q)
        showQuotes()
        focus()
    }

    func focus() { window?.makeFirstResponder(textView) }

    /// The text at the app's zoom, in percent of its 100 % size.
    func setTextScale(_ percent: CGFloat) {
        textView.setTextSize((Self.baseTextSize * percent / 100).rounded())
        fitText()
    }

    /// The + menu, opening upward as the composer's pop-ups do (UpwardPopUpButton): Attach Files….
    @objc private func plusClicked() {
        guard let w = window else { return }
        let menu = plusMenu()
        let onScreen = w.convertToScreen(plus.convert(plus.bounds, to: nil))
        menu.popUp(positioning: nil, at: NSPoint(x: onScreen.minX, y: onScreen.maxY + 4 + menu.size.height), in: nil)
    }

    /// The + menu's items (Mail's File menu says Attach Files…).
    func plusMenu() -> NSMenu {
        let menu = NSMenu()
        let attach = NSMenuItem(title: Text.attachFiles, action: #selector(attach), keyEquivalent: "")
        attach.image = NSImage(systemSymbolName: "paperclip", accessibilityDescription: nil)
        attach.target = self
        menu.addItem(attach)
        if let f = folder?() {
            let item = NSMenuItem(title: Text.folder, action: nil, keyEquivalent: "")
            item.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
            item.submenu = folderMenu(f.path)
            // Greyed while the chat works: its CLI's process stands in the folder it started in.
            item.isEnabled = f.free
            menu.autoenablesItems = false
            menu.addItem(.separator())
            menu.addItem(item)
        }
        return menu
    }

    /// The working folder and the recent ones, the chat's own checked, then Other….
    private func folderMenu(_ own: String) -> NSMenu {
        let m = NSMenu()
        for c in WorkingFolder.choices(with: own) {
            let i = NSMenuItem(title: c.name, action: #selector(folderChosen(_:)), keyEquivalent: "")
            i.target = self
            i.representedObject = c.path
            i.state = c.path == own ? .on : .off
            i.toolTip = WorkingFolder.display(c.path)
            let icon = FinderPictures.shared.icon(for: c.path).copy() as! NSImage   // sized here, and the system's is one for all
            icon.size = NSSize(width: 16, height: 16)
            i.image = icon
            m.addItem(i)
        }
        m.addItem(.separator())
        let other = NSMenuItem(title: "Other…", action: #selector(otherFolder), keyEquivalent: "")
        other.target = self
        m.addItem(other)
        return m
    }

    @objc private func folderChosen(_ i: NSMenuItem) { if let p = i.representedObject as? String { onFolder?(p, chatID?()) } }

    @objc private func otherFolder() {
        guard let w = window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.directoryURL = (folder?()?.path).map { URL(fileURLWithPath: $0) }
        let chat = chatID?()   // another may stand in the window by the time a folder is chosen
        panel.beginSheetModal(for: w) { [weak self] r in
            MainActor.assumeIsolated { if r == .OK, let u = panel.url { self?.onFolder?(u.path, chat) } }
        }
    }

    @objc func attach() {
        guard let w = window else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.resolvesAliases = true
        let chat = chatID?()
        panel.beginSheetModal(for: w) { [weak self] r in
            MainActor.assumeIsolated {
                guard r == .OK, let self else { return }
                let paths = panel.urls.map(\.path)
                if let f = self.onChosenFiles { f(paths, chat) } else { self.addFiles(paths) }
            }
        }
    }

    // MARK: sending

    private var hasContent: Bool {
        if !chips.paths.isEmpty { return true }
        guard !textView.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        // What would be sent, not what is in the field: a lone U+FFFC left of a pasted picture went as an empty message,
        // and that chat's Copy and Quote were one message off from then on. Asked only when the field holds one.
        return !textView.string.contains("\u{FFFC}") || !textView.expandedText.isEmpty
    }

    /// This composer's own dictation runs.
    private var speaking: Bool {
        if case .recording = Dictation.shared.state { return Dictation.shared.isFor(self) }
        return false
    }
    private var reading: Bool { Dictation.shared.state == .reading && Dictation.shared.isFor(self) }

    private static let micImage = NSImage(systemSymbolName: "microphone", accessibilityDescription: Text.dictate)

    private func refreshSend() {
        let speaking = self.speaking, reading = self.reading
        dictate(speaking || reading)
        mic.isHidden = Dictation.shared.state == .off
        // Another window's dictation, or the last words of one being read: nothing to press here.
        mic.isEnabled = speaking || Dictation.shared.state == .ready
        mic.toolTip = speaking ? Text.stopDictation : Text.dictate
        mic.setAccessibilityLabel(mic.toolTip)
        let stop = busy && !hasContent && !speaking && !reading
        let name = stop ? "stop.circle.fill" : "arrow.up.circle.fill"
        let title = stop ? Text.stop : Text.send
        sendButton.isEnabled = stop || speaking || (reading ? !Dictation.shared.sendAfter : hasContent)
        sendButton.image = NSImage(systemSymbolName: name, accessibilityDescription: title)?.withSymbolConfiguration(
            .init(pointSize: 24, weight: .regular).applying(.init(paletteColors: sendButton.isEnabled ? [.white, .controlAccentColor] : [.labelColor, .tertiaryLabelColor])))
        sendButton.toolTip = title
    }

    /// Gives the text's place to a dictation and back. One thing goes, then the other comes: never two over each other.
    private func dictate(_ on: Bool) {
        guard on != dictating else {
            if on, stopMark.alphaValue > 0 {   // ended: nothing to stop or throw away any more
                stopMark.animator().alphaValue = reading ? 0.35 : 1
                cancelButton.animator().alphaValue = reading ? 0 : 1
            }
            cancelButton.isEnabled = speaking
            return
        }
        dictating = on
        // Another chat came into the composer before the words did: put into the draft now, the letters stood before them, and
        // those typed after Send went with that message.
        if !on, Dictation.shared.state == .reading, typed.chat != dictationChat { Dictation.shared.takeTyped() }
        cancelButton.isEnabled = speaking
        turn += 1
        let own = [textScroll] as [NSView], its = [wave, spoken, stopMark, cancelButton] as [NSView], now = turn
        textView.isEditable = !on
        textView.onDictationKey = on ? { [weak self] in self?.dictationKey($0) } : nil
        for v in own { v.setAccessibilityHidden(on) }
        if on { slash.hide(); for v in its { v.isHidden = false } }
        let leave = on ? own : its, come = on ? its : own
        let done: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self else { return }
            let its = [self.wave, self.spoken, self.stopMark, self.cancelButton] as [NSView]
            self.resizing = false
            self.fitText()
            guard !on else { return }
            for v in its { v.isHidden = true }
            // After the words, which come in this same turn of the main queue.
            DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { if let self, !self.dictating { self.putTyped() } } }
            self.wave.show(since: nil, stopped: nil, levels: [])
        }
        guard animates else {
            for v in leave { v.alphaValue = 0 }
            for v in come { v.alphaValue = shown(v) }
            mic.image = on ? nil : Self.micImage
            compact = on
            showQuotes()
            done()
            return
        }
        NSAnimationContext.runAnimationGroup { c in
            c.duration = 0.12
            for v in leave { v.animator().alphaValue = 0 }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self, self.turn == now else { return }
            self.resizing = true
            self.compact = on
            // The quotes' row comes or goes in one step: the text's row gives or takes its height, so the pill does not jump, and
            // then goes evenly to its own.
            let row = self.chips.isHidden
            self.showQuotes()
            if self.chips.isHidden != row { self.textHeight.constant += (row ? -1 : 1) * (FileChip.height + ChipsBar.scrollerBand + 6) }
            NSAnimationContext.runAnimationGroup { c in
                c.duration = 0.2
                for v in come { v.animator().alphaValue = self.shown(v) }
                // The picture under «stop»; the button itself stays.
                self.mic.image = on ? nil : Self.micImage
                self.textHeight.animator().constant = self.fitting
            } completionHandler: {
                MainActor.assumeIsolated { if self.turn == now { done() } }
            }
        }
    }
    /// How much of a view of the dictation's is seen: while the last words are read there is nothing to stop or to throw away.
    private func shown(_ v: NSView) -> CGFloat { !reading ? 1 : v === stopMark ? 0.35 : v === cancelButton ? 0 : 1 }
    private func showQuotes() { chips.quotes = compact ? textView.quotes : [] }
    private var animates: Bool { window?.isVisible == true }

    /// Return is Send, Esc cancels (the sound stays in STT's Recently Deleted) or, once the words are read, takes the Send
    /// back. A Return that makes a new line in the field (Send with) only ends the recording. Typed while the last words are
    /// read, letters wait and go after them, those typed after Send into the empty field; while he speaks no other key does anything.
    private func dictationKey(_ e: NSEvent) {
        if ComposerTextView.isReturn(e), SendKey.current.sends(e.modifierFlags) || !reading {
            if !e.isARepeat { Dictation.shared.finish(send: SendKey.current.sends(e.modifierFlags)) }
        } else if e.keyCode == 53 {
            if !e.isARepeat { if speaking { Dictation.shared.cancel() } else { Dictation.shared.unsend(); typed.text += next; next = "" } }
        } else if reading, e.modifierFlags.isDisjoint(with: [.command, .control]), let s = e.characters {
            if typed.chat != dictationChat { typed = ("", dictationChat); next = "" }
            func add(_ t: inout String) {
                if e.keyCode == 51 { t = String(t.dropLast()) } else if ComposerTextView.isReturn(e) { t += "\n" }
                else { t += s.filter { c in c.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value != 0x7F && !(0xF700...0xF8FF).contains($0.value) } } }
            }
            if Dictation.shared.sendAfter { add(&next) } else { add(&typed.text) }
        }
    }
    private var typed: (text: String, chat: UUID?) = ("", nil)
    /// Typed after Send was pressed: the next message's.
    private var next = ""
    private func putTyped() {
        let t = (text: typed.text + next, chat: typed.chat)
        typed = ("", nil)
        next = ""
        guard !t.text.isEmpty else { return }
        if t.chat == dictationChat { append(t.text) } else if let c = t.chat { Dictation.shared.deliver(c, t.text, false) }
    }

    /// While dictating what lies under the wave cannot be pressed.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let v = super.hitTest(point)
        guard dictating, let v else { return v }
        return v.isDescendant(of: textScroll) ? self : v
    }

    @objc private func cancelClicked() {
        window?.makeFirstResponder(textView)
        Dictation.shared.cancel()
    }
    @objc private func sendClicked() { sendOrStop(fromReturn: false) }
    @objc private func micClicked() {
        // Return and Esc end a dictation from the field.
        window?.makeFirstResponder(textView)
        if speaking { if !Dictation.shared.justBegun { Dictation.shared.finish(send: false) } } else { Dictation.shared.start(self) }
    }

    /// On the screen and without a sound ; the words and the attachments stay in the field.
    func tellGone(_ paths: [String]) {
        guard let w = window, w.attachedSheet == nil else { return }
        let a = NSAlert()
        a.messageText = paths.count == 1 ? Text.fileGone((paths[0] as NSString).lastPathComponent) : Text.filesGone(paths.count)
        a.informativeText = Text.notSent
        a.beginSheetModal(for: w)
    }

    private var sentAt = Date.distantPast
    private func sendOrStop(fromReturn: Bool) {
        if textView.hasMarkedText() {
            guard !fromReturn else { return }   // Return belongs to the input method
            textView.unmarkText()
            textView.inputContext?.discardMarkedText()
            return   // seen in the field first: a click must not send letters not yet turned into words
        }
        // Return and Send while speaking: the words not yet said to the field go with what is in it.
        if speaking || reading {
            Dictation.shared.finish(send: true)
            return
        }
        if hasContent {
            let text = textView.expandedText
            let files = chips.paths
            // A file that left the disk since it was attached (its chip is the faded one): nothing goes, or the model
            // was told of a file it cannot open and the person of nothing. `ambo-cli send` refuses the same.
            let gone = files.filter { !FarDisk.mayExist($0) }
            if !gone.isEmpty { tellGone(gone); return }
            sentAt = Date()
            slash.hide()
            textView.argHint = nil
            textView.string = ""
            textView.forgetTextUndo(alsoFor: self)
            chips.set([])
            fitText()
            refreshSend()
            onSend?(text, files, nil)
        } else if busy, !fromReturn, abs(Date().timeIntervalSince(sentAt)) > 0.8 {
            // The second click of a double click on Send lands on the Stop it has just become.
            onStop?()
        }
    }

    @objc private func modelChosen() {
        guard let id = modelPopup.selectedItem?.representedObject as? String else { return }
        onModel?(id)
    }

    @objc private func effortChosen() {
        guard let e = effortPopup.selectedItem?.representedObject as? String else { return }
        onEffort?(e)
    }

    // MARK: height

    /// The height the text's row should have.
    private var fitting: CGFloat {
        let line = (textView.font.map { textView.layoutManager?.defaultLineHeight(for: $0) ?? 17 } ?? 17) + 2 * textView.textContainerInset.height
        return min(max(compact ? 0 : used, line), maxTextHeight).rounded(.up)
    }
    private var used: CGFloat {
        guard let lm = textView.layoutManager, let tc = textView.textContainer else { return 0 }
        lm.ensureLayout(for: tc)
        return lm.usedRect(for: tc).height + 2 * textView.textContainerInset.height
    }

    private func fitText() {
        guard !resizing else { return }
        let h = fitting
        if textHeight.constant != h {
            textHeight.constant = h
            onResize?()
        }
        textScroll.hasVerticalScroller = !compact && used > maxTextHeight
    }

    override func layout() {
        super.layout()
        fitText()
    }
}

extension Composer: DictationField {
    var dictationChat: UUID? { chatID?() }

    func typedMeanwhile() -> (chat: UUID, now: String, next: String)? {
        guard let c = typed.chat, !(typed.text + next).isEmpty else { return nil }
        defer { typed = ("", nil); next = "" }
        return (c, typed.text, next)
    }

    func dictationFailed(busy: Bool, kept: Bool) {
        guard let w = window, w.isVisible, w.attachedSheet == nil else { return }
        let a = NSAlert()
        a.messageText = busy ? Text.sttBusy : Text.notHeard
        if kept { a.informativeText = Text.inHistory }
        a.beginSheetModal(for: w)
    }

    func dictationChanged() {
        let d = Dictation.shared
        // At every level it would be too much; a second one begun over the first finds the buttons as the reading left them.
        if !(speaking && dictating && cancelButton.isEnabled) { refreshSend() }
        guard speaking || reading, let since = d.since else { return }
        layoutSubtreeIfNeeded()   // its first bars are placed by its width
        wave.show(since: since, stopped: d.stopped, levels: d.levels)
        let s = Int(max(0, (d.stopped ?? Date()).timeIntervalSince(since))), t = "\(s / 60):" + String(format: "%02d", s % 60)
        if spoken.stringValue != t { spoken.stringValue = t }
    }

    /// After all that is there, wherever the caret stands (put into the middle of a sentence being edited, a dictation broke it);
    /// one step of Undo.
    func dictated(_ text: String, send: Bool) {
        append(text)
        let after = next
        next = ""
        putTyped()
        if send { sendOrStop(fromReturn: true) }
        append(after)
    }
    private func append(_ text: String) {
        guard !text.isEmpty else { return }
        let all = textView.string as NSString, r = NSRange(location: all.length, length: 0)
        let gap = r.location > 0 && UnicodeScalar(all.character(at: r.location - 1)).map { !CharacterSet.whitespacesAndNewlines.contains($0) } ?? true
        textView.breakUndoCoalescing()
        textView.insertText((gap && text.first?.isWhitespace != true ? " " : "") + text, replacementRange: r)
        textView.scrollRangeToVisible(textView.selectedRange())
        textView.breakUndoCoalescing()
    }
}

extension Composer: NSTextViewDelegate {
    func textDidChange(_ notification: Notification) {
        fitText()
        refreshSend()
        textView.scrollRangeToVisible(textView.selectedRange())
        if slashDismissed != textView.string { slashDismissed = nil }
        updateSlash()
        onDraftChange?()
    }

    func textViewDidChangeSelection(_ notification: Notification) { updateSlash() }
    func textDidEndEditing(_ notification: Notification) { slash.hide() }
}

// MARK: the «/» list

extension Composer {
    /// Opens, narrows or closes the list for the text and caret as they are now (synchronously: a key typed next sees
    /// the list this one left).
    func updateSlash() {
        let sel = textView.selectedRange()
        guard let w = window, let src = slashSource, !textView.hasMarkedText(), sel.length == 0, slashDismissed == nil,
              let q = SlashMenuLogic.query(textView.string, caret: sel.location), let r = SlashMenuLogic.word(textView.string) else {
            slash.hide()
            return
        }
        let list = SlashMenuLogic.filter(SlashCatalog.shared.menu(src.provider, folder: src.folder), q)
        // At the slash's left edge, over the composer's pill (not over its own text: the list never covers what is typed).
        var anchor = textView.firstRect(forCharacterRange: NSRange(location: r.location, length: 1), actualRange: nil)
        let pill = w.convertToScreen(convert(bounds, to: nil))
        anchor.origin.y = pill.maxY - anchor.height
        slash.show(list, over: anchor, in: w, typed: q)
    }

    /// The list's keys while it is open; false lets the text view do its own.
    private func slashKey(_ selector: Selector) -> Bool {
        guard slash.isShown else { return false }
        switch selector {
        case #selector(NSResponder.moveUp(_:)): slash.move(-1)
        case #selector(NSResponder.moveDown(_:)): slash.move(1)
        case #selector(NSResponder.insertTab(_:)): if let e = slash.selectedEntry { take(e) }
        case #selector(NSResponder.insertNewline(_:)):
            // Shift-Return is a new line under either Send with, the list open or not.
            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true { slash.hide(); return false }
            let q = SlashMenuLogic.query(textView.string, caret: textView.selectedRange().location) ?? ""
            // The whole name typed: Return does what it does without the list (sends, by Send with).
            if SlashMenuLogic.returnSends(typed: q, selected: slash.selectedEntry) { slash.hide(); return false }
            if let e = slash.selectedEntry { take(e) }
        case #selector(NSResponder.cancelOperation(_:)), #selector(NSTextView.complete(_:)):
            slashDismissed = textView.string
            slash.hide()
        default:
            return false
        }
        return true
    }

    /// A row taken: a command or skill becomes «/name » with its hint after it; nothing is sent.
    func take(_ e: SlashEntry) {
        guard let r = SlashMenuLogic.word(textView.string) else { return }
        slash.hide()
        textView.insertText(e.insertion, replacementRange: r)
        // Drawn at the text's end, so only when the command is the text's end: before other words it stood after them.
        textView.argHint = NSMaxRange(r) >= (textView.string as NSString).length - e.insertion.utf16.count + r.length ? e.hint.map { (textView.string, $0) } : nil
        window?.makeFirstResponder(textView)
    }
}

/// A pop-up whose menu opens upward from it, whole: a pop-up button puts its menu over the button
/// with the chosen item on it, and the composer sits at the window's foot, so most of the list hung below the window
/// and had to be scrolled. The menu is shown above the button instead, its bottom at the button's top, left edges
/// aligned, as the composer's own pieces grow upward. Choosing an item works as before: the items stay the button's.
@MainActor final class UpwardPopUpButton: NSPopUpButton {
    override func mouseDown(with event: NSEvent) { popUpAbove() }
    override func performClick(_ sender: Any?) { popUpAbove() }

    private func popUpAbove() {
        guard isEnabled, let menu, let window else { return }
        menu.minimumWidth = 0
        menu.font = font
        // Each item chooses itself on this button and sends the button's action, as the button's own menu would.
        for it in menu.items where !it.isSeparatorItem && !it.isSectionHeader {
            it.target = self
            it.action = #selector(chose(_:))
        }
        menu.update()
        // The menu's own top-left goes `height` above the button's top (screen points; a menu is drawn down from it).
        let inWindow = convert(bounds, to: nil)
        let onScreen = window.convertToScreen(inWindow)
        let gap: CGFloat = 4
        let origin = NSPoint(x: onScreen.minX, y: onScreen.maxY + gap + menu.size.height)
        highlight(true)
        menu.popUp(positioning: nil, at: origin, in: nil)
        highlight(false)
    }

    @objc private func chose(_ item: NSMenuItem) {
        // The list may have been made anew while its menu was open (a model's name came, a reply ended): the same row of the new one.
        let now = itemArray.contains(item) ? item : itemArray.first { ($0.representedObject as? String) == (item.representedObject as? String) }
        guard let now else { return }
        select(now)
        if let action { sendAction(action, to: target) }
    }
}
