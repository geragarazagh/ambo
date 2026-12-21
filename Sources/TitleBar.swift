// The chat's title in the window's bar with one grey line under it: the chat's exact tokens and the plan limits of the
// chat's own provider, % used («83,886 tokens · 5h 46% · week 12%»; the provider's own limits show always,
// in an empty chat too). A Gemini chat shows
// Antigravity's pool its model draws on. The system's own
// title and subtitle cannot take a click on part of a line, so the bar carries this view instead, drawn as the system
// draws them (the title bar font, 13 pt bold; the subtitle 11 pt in the secondary colour, measured against the
// system's rendering). The whole line is one button: a click anywhere on it, tokens or limits, opens the
// detail (UsagePopover.swift; a click on «N tokens» did nothing). The window's own title stays set
// (the Window menu lists it) and hidden.
import AppKit

private enum Text {
    static let newChat = "New Chat"
    static let usageHelp = "Tokens and usage limits"
}

extension NSToolbarItem.Identifier {
    static let chatTitle = NSToolbarItem.Identifier("chatTitle")
}

@MainActor final class ChatTitleView: NSView {
    private let title = NSTextField(labelWithString: "")
    private let subtitle = SubtitleField(labelWithString: "")
    private var popover: NSPopover?
    // nosemgrep (an empty text buffer, not a secret)
    private var tokens = ""
    private var provider: Provider = .claude
    private var modelName: String?
    private var limitsToken: NSObjectProtocol?

    /// The widest the title grows before it is cut with «…», as the system's title in Notes and Mail.
    static let maxWidth: CGFloat = 420
    static let inset: CGFloat = 8

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        title.font = .titleBarFont(ofSize: 0)
        title.textColor = .labelColor
        subtitle.font = .systemFont(ofSize: 11)
        subtitle.textColor = .secondaryLabelColor
        for f in [title, subtitle] {
            f.lineBreakMode = .byTruncatingTail
            f.cell?.isScrollable = false
            f.maximumNumberOfLines = 1
            f.translatesAutoresizingMaskIntoConstraints = false
            f.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            addSubview(f)
        }
        subtitle.onClick = { [weak self] in self?.showDetail() }
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: topAnchor),
            // The system's title stands 8 pt right of the item before it; measured against its rendering.
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.inset),
            title.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            subtitle.topAnchor.constraint(equalTo: title.bottomAnchor),
            subtitle.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.inset),
            subtitle.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            subtitle.bottomAnchor.constraint(equalTo: bottomAnchor),
            widthAnchor.constraint(lessThanOrEqualToConstant: Self.maxWidth),
        ])
        limitsToken = NotificationCenter.default.addObserver(forName: UsageLimits.didChange, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateSubtitle() }
        }
        updateSubtitle()
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    isolated deinit { limitsToken.map(NotificationCenter.default.removeObserver) }

    func set(title t: String) {
        let s = TestBuild.mark(t.isEmpty ? Text.newChat : String(t.prefix(300)))
        if title.stringValue != s { title.stringValue = s; invalidateIntrinsicContentSize() }
    }

    /// The chat's tokens («83,886 tokens»), empty when it has no count yet.
    func set(tokens t: String) {
        guard tokens != t else { return }
        tokens = t
        updateSubtitle()
    }

    /// The chat's provider and model (the composer's pick in an empty chat): whose limits the line shows.
    func set(provider p: Provider, modelName m: String?) {
        guard p != provider || m != modelName else { return }
        provider = p
        modelName = m
        updateSubtitle()
    }

    private func updateSubtitle() {
        subtitle.set([tokens, UsageLimits.of(provider).line(model: modelName)].filter { !$0.isEmpty }.joined(separator: " · "))
        subtitle.toolTip = Text.usageHelp
    }

    /// The bar's item holding the view, leading, after New Chat where there is one.
    static func item(_ v: ChatTitleView) -> NSToolbarItem {
        let it = NSToolbarItem(itemIdentifier: .chatTitle)
        it.view = v
        it.isBordered = false
        it.isNavigational = true
        it.visibilityPriority = .high
        return it
    }

    /// The detail under the limits, as a popover from the line (Calendar's and Weather's detail popovers).
    func showDetail() {
        if let p = popover, p.isShown { p.performClose(nil); return }
        let p = NSPopover()
        p.behavior = .transient
        p.animates = true
        p.contentViewController = UsagePopover.make()
        popover = p
        p.show(relativeTo: subtitle.textRect, of: subtitle, preferredEdge: .minY)
        for provider in ProviderColors.shown { UsageLimits.of(provider).refresh(ifOlderThan: 30) }
    }
}

/// The grey line, one button: a click anywhere on its text calls `onClick`.
@MainActor final class SubtitleField: NSTextField {
    var onClick: (() -> Void)?

    func set(_ s: String) {
        if stringValue != s { stringValue = s }
        setAccessibilityLabel(s)
    }

    /// Where the text is drawn, for the popover's arrow.
    var textRect: NSRect {
        let full = (stringValue as NSString).size(withAttributes: [.font: font ?? NSFont.systemFont(ofSize: 11)]).width
        return NSRect(x: 0, y: 0, width: max(10, min(bounds.width, full + 4)), height: bounds.height)
    }

    override func mouseDown(with event: NSEvent) {
        if stringValue.isEmpty { super.mouseDown(with: event) } else { onClick?() }
    }

    /// In the window's bar a press would start dragging the window; this line takes its clicks.
    override var mouseDownCanMoveWindow: Bool { false }

    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityPerformPress() -> Bool { onClick?(); return true }
}
