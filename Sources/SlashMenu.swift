// The «/» list over the composer (Slash.swift, SlashCatalog.swift).
// A «/» that begins the field opens it at the slash, as Messages offers names after «@» and the CLIs' terminals complete
// a slash: one row per entry, the name with its slash and the description in the secondary colour, small section
// headings as a menu has; typing narrows it, ↑ ↓ move, Return or Tab takes the row, Esc closes it and leaves the text,
// a click takes a row. It opens upward: the composer sits at the window's foot (the model menu opens upward for the
// same reason, Composer.swift).
//
// Why a panel of a table and not the system's completion: NSTextView's completion list (complete:, rangeForUserCompletion)
// takes plain strings only, with no second line, no sections and no way to keep Return for sending; the text input's
// candidate bar is the input method's, not the app's. So it is the way such lists are made on the Mac: a borderless
// panel that never becomes key, so the composer keeps the keyboard and every key a fast typist presses lands in the
// field in order (the list only follows the text, synchronously, in the same turn of the run loop). The look is the
// system menu's: its material, rounded, the person's accent on the selected row with white text.
import AppKit

private final class SlashPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// A table that takes a click without ever becoming first responder or making its window key.
private final class SlashTable: NSTableView {
    var onClick: ((Int) -> Void)?
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        let r = row(at: convert(event.locationInWindow, from: nil))
        if r >= 0 { onClick?(r) }
    }
}

/// One row, drawn as a menu draws its item: the title, the description after it in the secondary colour, cut at the
/// end; selected, white on the accent in a rounded rectangle inset from the edges. A heading is small and secondary.
private final class SlashRowView: NSTableRowView {
    var title = "", detail = "", heading = false
    var chosen = false { didSet { needsDisplay = true } }

    override func drawSelection(in dirtyRect: NSRect) {}
    override func drawBackground(in dirtyRect: NSRect) {}

    override func draw(_ dirtyRect: NSRect) {
        let inset = SlashMenu.inset
        if heading {
            let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor]
            let s = NSAttributedString(string: title, attributes: a)
            s.draw(at: NSPoint(x: inset + SlashMenu.textInset, y: (bounds.height - s.size().height) / 2 - 1))
            return
        }
        if chosen {
            NSColor.controlAccentColor.setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: inset, dy: 0), xRadius: 5, yRadius: 5).fill()
        }
        let font = NSFont.menuFont(ofSize: 13)
        let main: NSColor = chosen ? .white : .labelColor
        let second: NSColor = chosen ? NSColor.white.withAlphaComponent(0.8) : .secondaryLabelColor
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let line = NSMutableAttributedString(string: title, attributes: [.font: font, .foregroundColor: main, .paragraphStyle: style])
        if !detail.isEmpty {
            line.append(NSAttributedString(string: "   " + detail, attributes: [.font: font, .foregroundColor: second, .paragraphStyle: style]))
        }
        let x = inset + SlashMenu.textInset
        let h = line.size().height
        line.draw(with: NSRect(x: x, y: (bounds.height - h) / 2, width: bounds.width - x - inset - SlashMenu.textInset, height: h),
                  options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
    override var isFlipped: Bool { true }
}

@MainActor final class SlashMenu: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private enum Row { case heading(String), entry(SlashEntry) }

    static let inset: CGFloat = 5
    static let textInset: CGFloat = 9
    static let rowHeight: CGFloat = 24
    static let headingHeight: CGFloat = 22
    static let maxVisible = 10
    static let width: CGFloat = 460

    private let panel = SlashPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100),
                                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    private let table = SlashTable()
    private let scroll = NSScrollView()
    private var rows: [Row] = []
    private(set) var selected: Int?
    /// Taking a row, by Return, Tab or a click.
    var onTake: ((SlashEntry) -> Void)?

    override init() {
        super.init()
        panel.isFloatingPanel = true
        // Not hidden by the app's deactivation: the composer closes it when its window stops being key (Composer).
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.animationBehavior = .utilityWindow
        let fx = NSVisualEffectView()
        fx.material = .menu
        fx.state = .active
        fx.blendingMode = .behindWindow
        fx.wantsLayer = true
        fx.layer?.cornerRadius = 10
        fx.layer?.cornerCurve = .continuous
        fx.layer?.masksToBounds = true
        panel.contentView = fx

        let col = NSTableColumn(identifier: .init("e"))
        table.addTableColumn(col)
        table.headerView = nil
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.style = .plain
        table.selectionHighlightStyle = .none
        table.refusesFirstResponder = true
        table.dataSource = self
        table.delegate = self
        table.onClick = { [weak self] r in
            guard let self, case .entry(let e) = self.rows[r] else { return }
            self.onTake?(e)
        }
        table.setAccessibilityIdentifier("slashMenu")
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.contentInsets = NSEdgeInsets(top: Self.inset, left: 0, bottom: Self.inset, right: 0)
        scroll.automaticallyAdjustsContentInsets = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        fx.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: fx.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: fx.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: fx.topAnchor), scroll.bottomAnchor.constraint(equalTo: fx.bottomAnchor),
        ])
    }

    var isShown: Bool { panel.isVisible }

    /// The rows' titles as shown, headings in brackets («[Skills]»): for checks and `ambo-cli tree`.
    var shownTitles: [String] {
        rows.map { r in
            switch r {
            case .heading(let t): return "[" + t + "]"
            case .entry(let e): return e.title
            }
        }
    }

    /// A click on the row with this title, as the mouse would (checks: an offscreen window gets no real click).
    func click(_ title: String) {
        guard let i = rows.firstIndex(where: { if case .entry(let e) = $0 { return e.title == title } else { return false } }),
              case .entry(let e) = rows[i] else { return }
        onTake?(e)
    }

    var selectedEntry: SlashEntry? {
        guard let s = selected, rows.indices.contains(s), case .entry(let e) = rows[s] else { return nil }
        return e
    }

    /// Shows the filtered entries over `anchor` (the slash's rect in screen points, in the composer's window); with none,
    /// hides. The first row is selected, as a completion list selects its best match.
    func show(_ entries: [SlashEntry], over anchor: NSRect, in window: NSWindow, typed: String = "") {
        guard !entries.isEmpty else { hide(); return }
        var built: [Row] = []
        var last: SlashEntry.Kind?
        for e in entries {
            if e.kind != last { built.append(.heading(SlashMenuLogic.sectionTitle(e.kind))); last = e.kind }
            built.append(.entry(e))
        }
        let keep = selectedEntry
        rows = built
        // The entry whose whole name is typed first (Return then sends it as typed: SlashMenuLogic.returnSends), else
        // the row the user moved to while it still matches, else the first.
        func index(_ f: (SlashEntry) -> Bool) -> Int? { rows.firstIndex { if case .entry(let e) = $0 { return f(e) } else { return false } } }
        selected = index { !typed.isEmpty && ($0.name == typed || ($0.aliases ?? []).contains(typed)) }
            ?? (moved ? index { $0 == keep } : nil) ?? index { !typed.isEmpty && $0.name.hasPrefix(typed) } ?? index { _ in true }
        table.reloadData()
        let content = rows.reduce(CGFloat(0)) { $0 + height($1) }
        let visible = rows.prefix(Self.maxVisible + 1).reduce(CGFloat(0)) { $0 + height($1) }
        var h = min(content, visible) + 2 * Self.inset
        let w = min(Self.width, max(window.frame.width - 40, 240))
        // Above the slash's line, its left edge under the slash with the row's text lined up on it.
        // Whole on the screen: no higher than its top (the rest scrolls), no further right than its edge.
        var origin = NSPoint(x: anchor.minX - Self.inset - Self.textInset, y: anchor.maxY + 6)
        if let v = window.screen?.visibleFrame {
            h = max(Self.rowHeight + Self.headingHeight + 2 * Self.inset, min(h, v.maxY - origin.y - 4))
            origin.x = max(v.minX, min(origin.x, v.maxX - w))
        }
        panel.setFrame(NSRect(origin: origin, size: NSSize(width: w, height: h)), display: true)
        if panel.parent !== window {
            panel.parent?.removeChildWindow(panel)
            window.addChildWindow(panel, ordered: .above)
        }
        panel.orderFront(nil)
        if let s = selected { table.scrollRowToVisible(s) }
        refreshChosen()
    }

    /// The arrows chose the row: it stays while it matches.
    private var moved = false

    func hide() {
        moved = false
        spoken = nil
        guard panel.isVisible else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        rows = []
        selected = nil
        // The table asks for its rows again at its next layout: it must know there are none (it asked out of range,
        // and the copy trapped).
        table.reloadData()
    }

    /// ↑ ↓: the next entry row, skipping headings, stopping at the ends as a menu does.
    func move(_ delta: Int) {
        guard var i = selected else { return }
        repeat { i += delta } while rows.indices.contains(i) && !isEntry(i)
        guard rows.indices.contains(i) else { return }
        selected = i
        moved = true
        table.scrollRowToVisible(i)
        refreshChosen()
    }

    private func isEntry(_ i: Int) -> Bool { if case .entry = rows[i] { return true } else { return false } }
    private func height(_ r: Row) -> CGFloat { if case .heading = r { return Self.headingHeight } else { return Self.rowHeight } }

    /// The panel never has the keyboard, so VoiceOver is told the row the arrows or the typing chose.
    private var spoken: SlashEntry?
    private func refreshChosen() {
        if NSWorkspace.shared.isVoiceOverEnabled, let e = selectedEntry, e != spoken, let w = panel.parent {
            spoken = e
            NSAccessibility.post(element: w, notification: .announcementRequested,
                                 userInfo: [.announcement: e.detail.isEmpty ? e.title : e.title + ", " + e.detail, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
        for i in rows.indices { (table.rowView(atRow: i, makeIfNecessary: false) as? SlashRowView)?.chosen = i == selected }
    }

    // MARK: table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { rows.indices.contains(row) ? height(rows[row]) : Self.rowHeight }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? { nil }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        guard rows.indices.contains(row) else { return nil }
        let v = SlashRowView()
        switch rows[row] {
        case .heading(let t): v.title = t; v.heading = true
        case .entry(let e): v.title = e.title; v.detail = e.detail
        }
        v.chosen = row == selected
        v.setAccessibilityLabel(v.detail.isEmpty ? v.title : v.title + ", " + v.detail)
        return v
    }
}
