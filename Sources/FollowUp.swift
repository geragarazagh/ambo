// Follow-up behavior («steer», the default, or «queue» for those who want it):
// what a message sent while a reply runs does. Steer sends it into the running turn at once (the CLIs take it
// between steps). Queue keeps it with the chat (`queued` in its file, so it survives a relaunch), shows it above the
// composer as a dimmed pill, and sends it as the next turn when the running one ends: one message per turn, in the
// order they were written, as the Codex app's Queue sends «your message as the next turn» (several are not joined: each
// pill is one turn to follow). A turn the user stops, or one that ends in an error (a usage limit), sends
// nothing: the queue waits until a turn ends normally again (the next message, the automatic continue) or the user takes
// the pills off, or Send Now (its right click) sends one: into the running turn, or as a turn of its own. A click on a pill puts it back into the composer to edit; its × removes it. The words are the Codex
// app's (Settings ▸ Chats ▸ Follow-up behavior: Steer / Queue); Claude Code queues by default, but Ambo defaults to steer.
// The phone's sends go through the same ChatController.send, so they obey the same setting.
import AppKit

enum FollowUp: String, CaseIterable, Sendable {
    case steer, queue
    // nosemgrep (the name of a settings key, not a secret)
    static let defaultsKey = "followUp"
    static var current: FollowUp {
        get { UserDefaults.standard.string(forKey: defaultsKey).flatMap(FollowUp.init(rawValue:)) ?? .steer }
        // nosemgrep (a setting of the app, not sensitive data)
        set { UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey) }
    }
}

/// The queued messages over the composer: one pill each, oldest at the top, as they will go.
final class QueueStrip: NSStackView {
    /// A click on a pill's text: back into the composer. Its ×: gone.
    var onEdit: ((UUID) -> Void)?
    var onRemove: ((UUID) -> Void)?
    /// Send Now in its right click.
    var onSendNow: ((UUID) -> Void)?
    var canSendNow: (() -> Bool)?
    private(set) var shown: [QueuedMessage] = []
    /// The room under the last pill, before the composer's glass; none while nothing waits.
    static let gap: CGFloat = 8

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 6
        distribution = .fill
        translatesAutoresizingMaskIntoConstraints = false
        setHuggingPriority(.required, for: .vertical)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ items: [QueuedMessage]) {
        guard items != shown else { return }
        shown = items
        arrangedSubviews.forEach { removeArrangedSubview($0); $0.removeFromSuperview() }
        for q in items {
            let p = QueuePill(q)
            p.onEdit = { [weak self] in self?.onEdit?(q.id) }
            p.onRemove = { [weak self] in self?.onRemove?(q.id) }
            p.onSendNow = { [weak self] in self?.onSendNow?(q.id) }
            p.canSendNow = { [weak self] in self?.canSendNow?() ?? true }
            addArrangedSubview(p)
            p.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        }
        let empty = items.isEmpty
        edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: empty ? 0 : Self.gap, right: 0)
        isHidden = empty
    }

    var pills: [QueuePill] { arrangedSubviews.compactMap { $0 as? QueuePill } }
}

/// One queued message: its first line in the secondary colour on a glass capsule, a clock before it (it waits), an ×
/// after it.
final class QueuePill: KeyTile, NSMenuItemValidation {
    override func keyOpen() { onEdit?() }
    override func keyRemove() { onRemove?() }
    override var keyRadius: CGFloat { 14 }
    private static let removeName = "Remove"   // the system's word for taking an item off a list
    private static let queued = "Queued"
    private static let sendNow = "Send Now"
    private static let edit = "Edit"
    var onEdit: (() -> Void)?
    var onRemove: (() -> Void)?
    var onSendNow: (() -> Void)?
    /// Not over a compaction: grey in the menu then.
    var canSendNow: (() -> Bool)?
    let label = NSTextField(labelWithString: "")
    let remove = NSButton()
    private let glass = NSGlassEffectView()

    init(_ q: QueuedMessage) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let inner = NSView()
        glass.cornerRadius = 14
        glass.contentView = inner
        glass.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glass)
        let clock = NSImageView(image: NSImage(systemSymbolName: "clock", accessibilityDescription: nil) ?? NSImage())
        clock.symbolConfiguration = .init(pointSize: 11, weight: .regular)
        clock.contentTintColor = .tertiaryLabelColor
        let first = q.text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let files = q.attachments.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")
        let line = first.isEmpty ? files : first
        label.stringValue = line
        label.textColor = .secondaryLabelColor
        label.font = .systemFont(ofSize: 13)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        remove.isBordered = false
        remove.bezelStyle = .regularSquare
        remove.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: Self.removeName)
        remove.symbolConfiguration = .init(pointSize: 13, weight: .regular)
        remove.contentTintColor = .tertiaryLabelColor
        remove.toolTip = Self.removeName
        remove.target = self
        remove.action = #selector(removeClicked)
        for v in [clock, label, remove] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; inner.addSubview(v) }
        NSLayoutConstraint.activate([
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightAnchor.constraint(equalToConstant: 28),
            clock.leadingAnchor.constraint(equalTo: inner.leadingAnchor, constant: 12),
            clock.centerYAnchor.constraint(equalTo: inner.centerYAnchor),
            label.leadingAnchor.constraint(equalTo: clock.trailingAnchor, constant: 6),
            label.centerYAnchor.constraint(equalTo: inner.centerYAnchor),
            remove.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 6),
            remove.trailingAnchor.constraint(equalTo: inner.trailingAnchor, constant: -8),
            remove.centerYAnchor.constraint(equalTo: inner.centerYAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(Self.queued + ": " + label.stringValue)
        let m = NSMenu()
        for (title, action) in [(Self.sendNow, #selector(sendClicked)), (Self.edit, #selector(editClicked)), (Self.removeName, #selector(removeClicked))] {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
            i.target = self
            m.addItem(i)
        }
        menu = m
        setAccessibilityCustomActions([NSAccessibilityCustomAction(name: Self.sendNow) { [weak self] in MainActor.assumeIsolated { self?.onSendNow?() }; return true },
                                       NSAccessibilityCustomAction(name: Self.removeName) { [weak self] in MainActor.assumeIsolated { self?.onRemove?() }; return true }])
        toolTip = q.text.count > 400 ? String(q.text.prefix(400)) + "…" : q.text
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    // Taken, so the release comes here too (the label and the glass pass their clicks up the chain).
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onEdit?() }
    }
    override func accessibilityPerformPress() -> Bool { onEdit?(); return true }
    @objc private func removeClicked() { onRemove?() }
    func validateMenuItem(_ i: NSMenuItem) -> Bool { i.action != #selector(sendClicked) || canSendNow?() ?? true }
    @objc private func sendClicked() { onSendNow?() }
    @objc private func editClicked() { onEdit?() }
}
