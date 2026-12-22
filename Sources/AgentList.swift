// A chat's helpers and background commands as rows: live (a running one shows the system's spinner, its time counting, what
// it does now; a finished one a check mark and when it ended), in the popover behind the chat's live line (Helpers.swift),
// a statement with nothing to open, which closes itself when nothing is left.
import AppKit

/// The model's name as the lists show it: the picker's name when the CLI lists that model, else the transcript's id
/// read as Anthropic names it («claude-opus-5-5» → «Opus 5.5»), so one the picker hides still reads well.
enum ModelNames {
    @MainActor static func shown(_ id: String) -> String {
        if let m = Catalog.model(id) { return m.name }
        var parts = id.split(separator: "-").map(String.init)
        if parts.first == "claude" { parts.removeFirst() }
        if let last = parts.last, last.count == 8, last.allSatisfy(\.isNumber) { parts.removeLast() }   // a dated id
        guard let family = parts.first, parts.count > 1, parts.dropFirst().allSatisfy({ $0.allSatisfy(\.isNumber) }) else { return id }
        return family.capitalized + " " + parts.dropFirst().joined(separator: ".")
    }
}

private enum Text {
    static let done = "Done"
}

/// One row as the list draws it.
struct AgentRowData: Equatable {
    var running: Bool
    var title: String
    /// Counting while it runs (4:07), when it ended once done.
    var time: String
    /// What it does now, or «Done» and its last words.
    var now: String
    /// How it was started, or its kind, and its model; empty for a plain row.
    var kind: String
    /// A helper's helper stands under it, indented.
    var indent: Int = 0
    /// A background command: no session to open.
    var plain: Bool = false
}

/// What a list shows: its rows by key, in order.
@MainActor protocol AgentListSource: AnyObject {
    var ids: [String] { get }
    func row(_ id: String) -> AgentRowData?
    /// Posted when the list or a row changed.
    var changed: [Notification.Name] { get }
    /// The list closes itself once this is true (a chat's list when its stretch of work ends).
    var isEmpty: Bool { get }
}

@MainActor final class AgentListController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    let source: AgentListSource
    /// Called when the source has nothing left (the popover closes): the chat's stretch of work ended.
    var onEmpty: (() -> Void)?
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private(set) var ids: [String] = []
    private var timer: Timer?
    private var tokens: [NSObjectProtocol] = []
    private var height: NSLayoutConstraint?

    static let width: CGFloat = 380
    static let rowHeight: CGFloat = 58
    /// Rows shown before the list scrolls.
    static let visibleRows = 6

    init(source: AgentListSource) {
        self.source = source
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func loadView() {
        let v = NSView()
        let column = NSTableColumn(identifier: .init("session"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = Self.rowHeight
        table.intercellSpacing = .zero
        table.style = .inset
        table.backgroundColor = .clear
        table.usesAlternatingRowBackgroundColors = false
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.selectionHighlightStyle = .none
        table.setAccessibilityLabel("Agents")
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(scroll)
        let h = scroll.heightAnchor.constraint(equalToConstant: Self.rowHeight)
        height = h
        NSLayoutConstraint.activate([
            v.widthAnchor.constraint(equalToConstant: Self.width),
            scroll.topAnchor.constraint(equalTo: v.topAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            // No foot: the inset style's own margin under the last row is the list's edge, as above the first.
            scroll.bottomAnchor.constraint(equalTo: v.bottomAnchor),
            h,
        ])
        view = v
        reload()
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        reload()
        for name in source.changed {
            tokens.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.reload() }
            })
        }
        // The times count and the «now» line follows the work, as Safari's progress does while the list is open.
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refreshRows() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// The list takes the keys at once, as Safari's does: arrows move the selection, Return opens.
    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(table)
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        timer?.invalidate()
        timer = nil
        tokens.forEach(NotificationCenter.default.removeObserver)
        tokens = []
    }

    private func reload() {
        if source.isEmpty, view.window != nil { onEmpty?(); return }
        let selected = table.selectedRow >= 0 && table.selectedRow < ids.count ? ids[table.selectedRow] : nil
        let new = source.ids
        if new != ids {
            ids = new
            table.reloadData()
            if let selected, let i = ids.firstIndex(of: selected) { table.selectRowIndexes([i], byExtendingSelection: false) }
        } else {
            refreshRows()
        }
        // The rows with the inset style's margin above and below them (the first row's offset), up to six rows; more scroll.
        let shown = max(1, min(ids.count, Self.visibleRows))
        let margin = ids.isEmpty ? 0 : table.rect(ofRow: 0).minY
        height?.constant = Self.rowHeight * CGFloat(shown) + 2 * margin
    }

    private func refreshRows() {
        for row in 0..<ids.count {
            if let d = source.row(ids[row]) { (table.view(atColumn: 0, row: row, makeIfNecessary: false) as? AgentRowView)?.show(d) }
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { ids.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = AgentRowView.id
        let v = tableView.makeView(withIdentifier: id, owner: nil) as? AgentRowView ?? {
            let r = AgentRowView()
            r.identifier = id
            return r
        }()
        if let d = source.row(ids[row]) { v.show(d) }
        return v
    }

}

/// One session: the spinner while it works (a check mark once done), the title and its time, what it does now, how it
/// was started (or its kind) and on which model.
@MainActor final class AgentRowView: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("agentRow")
    private let spinner = NSProgressIndicator()
    private let check = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let time = NSTextField(labelWithString: "")
    private let line = NSTextField(labelWithString: "")
    private let kind = NSTextField(labelWithString: "")
    private var lead: [NSLayoutConstraint] = []
    /// A helper's helper is set in by this much per level.
    static let indentStep: CGFloat = 16

    init() {
        super.init(frame: .zero)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        check.image = NSImage(systemSymbolName: "checkmark.circle", accessibilityDescription: Text.done)
        check.contentTintColor = .secondaryLabelColor
        title.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        title.lineBreakMode = .byTruncatingTail
        time.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        time.textColor = .secondaryLabelColor
        line.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        line.textColor = .secondaryLabelColor
        line.lineBreakMode = .byTruncatingTail
        kind.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        kind.textColor = .secondaryLabelColor
        kind.lineBreakMode = .byTruncatingTail
        for v in [spinner, check, title, time, line, kind] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        line.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        kind.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        time.setContentCompressionResistancePriority(.required, for: .horizontal)
        lead = [spinner.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
                title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 30)]
        NSLayoutConstraint.activate(lead + [
            spinner.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            spinner.widthAnchor.constraint(equalToConstant: 16), spinner.heightAnchor.constraint(equalToConstant: 16),
            check.centerXAnchor.constraint(equalTo: spinner.centerXAnchor),
            check.centerYAnchor.constraint(equalTo: spinner.centerYAnchor),
            title.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            time.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 8),
            time.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            time.firstBaselineAnchor.constraint(equalTo: title.firstBaselineAnchor),
            line.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            line.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6),
            line.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 2),
            kind.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            kind.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6),
            kind.topAnchor.constraint(equalTo: line.bottomAnchor, constant: 1),
        ])
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    private(set) var shown: AgentRowData?

    /// On the sidebar's emphasized selection every part is the system's white, as a chat's row (ChatRowView).
    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            let on = backgroundStyle == .emphasized, white = NSColor.alternateSelectedControlTextColor
            title.textColor = on ? white : .labelColor
            for f in [time, line] { f.textColor = on ? white.withAlphaComponent(0.85) : .secondaryLabelColor }
            kind.textColor = on ? white.withAlphaComponent(0.7) : .secondaryLabelColor
            check.contentTintColor = on ? white : .secondaryLabelColor
            spinner.appearance = on ? NSAppearance(named: .darkAqua) : nil
        }
    }

    func show(_ d: AgentRowData) {
        guard d != shown else { return }
        shown = d
        if d.running { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        check.isHidden = d.running
        let x = CGFloat(d.indent) * Self.indentStep
        lead[0].constant = 6 + x
        lead[1].constant = 30 + x
        title.stringValue = d.title
        time.stringValue = d.time
        line.stringValue = d.now
        kind.stringValue = d.kind
        kind.isHidden = d.kind.isEmpty
        setAccessibilityLabel([d.title, d.now, d.kind, d.time].filter { !$0.isEmpty }.joined(separator: ", "))
    }

    /// 4:07, or 1:02:09 past an hour: the live line's own form (ChatController.elapsed).
    static func elapsed(_ t: TimeInterval) -> String { ChatController.elapsed(t) }
}
