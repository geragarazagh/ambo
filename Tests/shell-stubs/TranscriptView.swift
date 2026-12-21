// Stand-in for Sources/TranscriptView.swift while the transcript helper writes it: the contract's API over a plain
// NSTextView (user lines right-aligned, assistant text left), enough to run the shell end to end.
import AppKit

@MainActor final class TranscriptView: NSView {
    static let baseColumnWidth: CGFloat = 740
    static var columnWidth: CGFloat { (baseColumnWidth * zoomPercents[zoomStep] / 100).rounded() }
    static let sideMargin: CGFloat = 28
    static let zoomPercents: [CGFloat] = [75, 85, 100, 115, 125, 150, 175, 200]
    static let zoomSizes: [CGFloat] = zoomPercents.map { 15 * $0 / 100 }
    static let defaultZoomStep = 2
    private(set) static var zoomStep = defaultZoomStep
    static let zoomDidChange = Notification.Name("ambo.zoomDidChange")
    static func restoreZoom() {
        let p = UserDefaults.standard.double(forKey: "zoomPercent")
        if let i = zoomPercents.firstIndex(of: CGFloat(p)) { zoomStep = i }
    }
    static func setZoomStep(_ step: Int) {
        let c = min(max(step, 0), zoomPercents.count - 1)
        guard c != zoomStep else { return }
        zoomStep = c
        UserDefaults.standard.set(Double(zoomPercents[c]), forKey: "zoomPercent")
        NotificationCenter.default.post(name: zoomDidChange, object: nil)
    }
    var bottomInset: CGFloat = 0 {
        didSet {
            scroll.automaticallyAdjustsContentInsets = false
            scroll.contentInsets = NSEdgeInsets(top: 52, left: 0, bottom: bottomInset, right: 0)
        }
    }
    var onQuote: ((String) -> Void)?
    var onPreview: ((_ paths: [String], _ index: Int) -> Void)?
    var diagChat = ""

    private let scroll = NSScrollView()
    private let text = StubTextView(usingTextLayoutManager: true)
    private var size: CGFloat = 15
    private var assistantStart: Int?

    override init(frame: NSRect) {
        super.init(frame: frame)
        size = Self.zoomSizes[Self.zoomStep]
        NotificationCenter.default.addObserver(self, selector: #selector(zoomChanged), name: Self.zoomDidChange, object: nil)
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        text.isEditable = false
        text.drawsBackground = false
        text.textContainerInset = NSSize(width: 0, height: 20)
        text.autoresizingMask = [.width]
        text.isVerticallyResizable = true
        text.usesFindBar = true
        text.isIncrementalSearchingEnabled = true
        text.owner = self
        scroll.documentView = text
        addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor), scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor), scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        let inset = max(Self.sideMargin, (bounds.width - Self.columnWidth) / 2)
        if text.textContainerInset.width != inset { text.textContainerInset = NSSize(width: inset, height: 20) }
    }

    func load(_ messages: [Message]) {
        text.textStorage?.setAttributedString(NSAttributedString())
        assistantStart = nil
        for m in messages {
            if m.role == .user { append(user: m) } else { beginAssistant(); appendAssistant(m.text); endAssistant() }
        }
    }
    func append(user message: Message) {
        let p = NSMutableParagraphStyle()
        p.alignment = .right
        p.paragraphSpacing = 14
        var s = message.text
        if let q = message.quote { s = "› " + q + "\n" + s }
        if !message.attachments.isEmpty { s += "\n" + message.attachments.map { "📎 " + ($0 as NSString).lastPathComponent }.joined(separator: "\n") }
        add(s + "\n", [.font: NSFont.systemFont(ofSize: size), .foregroundColor: NSColor.labelColor, .paragraphStyle: p])
    }
    func beginAssistant() { assistantStart = text.textStorage?.length }
    func appendAssistant(_ delta: String) {
        let p = NSMutableParagraphStyle()
        p.paragraphSpacing = 6
        add(delta, [.font: NSFont.systemFont(ofSize: size), .foregroundColor: NSColor.labelColor, .paragraphStyle: p])
    }
    func endAssistant() { add("\n\n", [.font: NSFont.systemFont(ofSize: size)]); assistantStart = nil }
    var debugText: String { text.string }
    static private(set) var showAllWork = false
    static func toggleShowWork() { showAllWork.toggle() }
    static var anyWorkOpen: Bool { showAllWork }
    var chatTitle = ""
    var onStatusAction: ((Int) -> Void)?
    var modelName: (String) -> String = { $0 }
    static func status(_ line: String, actions: [String]) -> String { ([line] + actions).joined(separator: " · ") }
    static func status(_ line: String, action: String?) -> String { status(line, actions: action.map { [$0] } ?? []) }
    var onStatusLine: ((NSView, NSRect) -> Void)?
    static func clickable(_ line: String) -> String { line }
    func openStatusLine() {}
    var debugScrollView: NSScrollView { scroll }
    var onAwayChange: ((Bool) -> Void)?
    func scrollToEnd(animated: Bool = true) { text.scrollToEndOfDocument(nil) }
    func copyText(in ranges: [NSRange]) -> String { (text.string as NSString).substring(with: ranges.first ?? NSRange()) }
    func appendWork(_ m: Message) { add((m.tool.map { $0.verb + " " + $0.detail } ?? m.text) + "\n", [.font: NSFont.systemFont(ofSize: size)]) }
    func updateWork(_ m: Message) {}
    func removeWork(_ id: UUID) {}
    func endTurn(worked: Double?) {}
    func setStatus(_ line: String?, running: Bool) {}

    func zoomIn() { Self.setZoomStep(Self.zoomStep + 1) }
    func zoomOut() { Self.setZoomStep(Self.zoomStep - 1) }
    func zoomReset() { Self.setZoomStep(Self.defaultZoomStep) }
    @objc private func zoomChanged() { size = Self.zoomSizes[Self.zoomStep]; refont() }

    private func refont() {
        guard let s = text.textStorage else { return }
        s.addAttribute(.font, value: NSFont.systemFont(ofSize: size), range: NSRange(location: 0, length: s.length))
    }
    private func add(_ s: String, _ a: [NSAttributedString.Key: Any]) {
        text.textStorage?.append(NSAttributedString(string: s, attributes: a))
        text.scrollToEndOfDocument(nil)
    }

    fileprivate func quoteSelection() {
        let r = text.selectedRange()
        guard r.length > 0, let s = text.textStorage?.attributedSubstring(from: r).string else { return }
        onQuote?(s)
    }
}

private final class StubTextView: NSTextView {
    weak var owner: TranscriptView?
    override func menu(for event: NSEvent) -> NSMenu? {
        let m = NSMenu()
        if selectedRange().length > 0 {
            m.addItem(NSMenuItem(title: "Quote", action: #selector(quote(_:)), keyEquivalent: ""))
            m.addItem(NSMenuItem(title: "Copy", action: #selector(copy(_:)), keyEquivalent: ""))
        }
        m.addItem(NSMenuItem(title: "Select All", action: #selector(selectAll(_:)), keyEquivalent: ""))
        return m
    }
    @objc func quote(_ sender: Any?) { owner?.quoteSelection() }
}
