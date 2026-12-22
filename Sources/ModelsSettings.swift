// Settings ▸ Models (the user chooses which models the user sees and in what order; the list read
// from the CLIs, not fixed; the providers ordered too, or one mixed list, and what a newer model does;
// one of three designs). Every model the providers' CLIs offer now (ModelDiscovery.swift) in
// one inset list with a section per provider, as Finder ▸ Settings ▸ Sidebar groups its rows: a provider moves by
// dragging its header, a model inside its own section; «Group by: None» makes it one list in which a model goes
// anywhere. A row: the box (shown in the composer's picker or not), the name, «Latest» on a row that follows its
// family's newest model or «New» on one the Newer models rule brought in, and a drag handle (a
// visible handle, not a sentence saying rows can be dragged). What it edits lives in Catalog.lineup and Catalog.prefs
// (ComposerPicker.swift), so the picker, the iPhone and `ambo-cli models` follow.
import AppKit

private enum Text {
    static let groupBy = "Group by:"
    static let byProvider = "Provider"
    static let none = "None"
    static let note = "The composer’s picker shows the checked models, in this order. The list comes from Antigravity, Claude Code and Codex and keeps itself current."
    /// The quiet sentence after the note when Codex cannot be offered (its install and sign-in are the welcome window's).
    // nosemgrep (interface text, not a secret)
    static let codexMissing = "Codex isn’t installed."
    // nosemgrep (interface text, not a secret)
    static let codexSignedOut = "Codex isn’t signed in."
    static let newer = "Newer models:"
    static let replace = "Replace the Older One"
    static let addNew = "Add as New"
    static let addUnchecked = "Add Unchecked"
    static let replaceNote = "A newer version takes the older one’s place in the picker. The older one stays in this list."
    static let addNewNote = "A newer version joins the picker beside the older one, marked New until it’s used."
    static let addUncheckedNote = "A newer version joins this list unchecked. The picker stays as it is."
    static let latest = "Latest"
    static let reorder = "Reorder"
    static let up = "Move Up", down = "Move Down"
    static let lastShown = "At least one model stays in the picker."
}

@MainActor final class ModelsSettings: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate, SettingsPane {
    private static let rowType = NSPasteboard.PasteboardType("com.geragaraza.ambo.models-row")
    private enum Row {
        case provider(Provider)
        case model(ModelInfo)
    }

    private let table = NSTableView()
    private let note = NSTextField(wrappingLabelWithString: "")
    private let groupPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let rulePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let ruleNote = NSTextField(wrappingLabelWithString: "")
    private var rows: [Row] = []
    private var prefs = PickerPrefs()
    /// The lineup or the list changed elsewhere (ambo-cli models, a fresh list from a CLI): the open pane follows.
    private var observer: NSObjectProtocol?
    isolated deinit { observer.map(NotificationCenter.default.removeObserver) }

    /// Up to 22 model rows without scrolling, fewer on a short screen: the window keeps about 300 pt for its toolbar,
    /// the popups and the notes, so it fits a 13-inch Air as a 16-inch Pro (sizes come from the
    /// screen). 27: a model row and the table's spacing; 20: the inset style's own top and bottom padding.
    private var listHeight: CGFloat {
        let screen = NSScreen.main?.visibleFrame.height ?? 800
        return CGFloat(max(8, min(22, Int((screen - 300) / 27)))) * 27 + 20
    }

    override func loadView() {
        let v = NSView()
        for n in [note, ruleNote] {
            n.textColor = .secondaryLabelColor
            n.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        }
        let groupLabel = NSTextField(labelWithString: Text.groupBy)
        for (t, l) in [(Text.byProvider, PickerLayout.byProvider), (Text.none, .oneList)] {
            groupPopup.addItem(withTitle: t)
            groupPopup.lastItem?.representedObject = l.rawValue
        }
        groupPopup.target = self
        groupPopup.action = #selector(groupChosen)
        groupPopup.setAccessibilityTitleUIElement(groupLabel)
        let ruleLabel = NSTextField(labelWithString: Text.newer)
        for (t, r) in [(Text.replace, NewModelRule.replace), (Text.addNew, .addAsNew), (Text.addUnchecked, .addUnchecked)] {
            rulePopup.addItem(withTitle: t)
            rulePopup.lastItem?.representedObject = r.rawValue
        }
        rulePopup.target = self
        rulePopup.action = #selector(ruleChosen)
        rulePopup.setAccessibilityTitleUIElement(ruleLabel)

        table.addTableColumn(NSTableColumn(identifier: .init("model")))
        table.headerView = nil
        table.style = .inset
        table.selectionHighlightStyle = .none
        table.focusRingType = .none
        // A provider's header scrolls with its rows: a floating one would hide the row a model is dragged over.
        table.floatsGroupRows = false
        table.dataSource = self
        table.delegate = self
        table.registerForDraggedTypes([Self.rowType])
        table.setDraggingSourceOperationMask(.move, forLocal: true)
        table.draggingDestinationFeedbackStyle = .gap
        let menu = NSMenu()
        menu.delegate = self
        table.menu = menu
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false

        for s in [groupLabel, groupPopup, note, scroll, ruleLabel, rulePopup, ruleNote] as [NSView] {
            s.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(s)
        }
        NSLayoutConstraint.activate([
            v.widthAnchor.constraint(equalToConstant: 480),
            groupPopup.topAnchor.constraint(equalTo: v.topAnchor, constant: 20),
            groupLabel.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 20),
            groupPopup.leadingAnchor.constraint(equalTo: groupLabel.trailingAnchor, constant: 8),
            groupLabel.firstBaselineAnchor.constraint(equalTo: groupPopup.firstBaselineAnchor),
            note.topAnchor.constraint(equalTo: groupPopup.bottomAnchor, constant: 12),
            note.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 20),
            note.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -20),
            scroll.topAnchor.constraint(equalTo: note.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 10),
            scroll.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -10),
            scroll.heightAnchor.constraint(equalToConstant: listHeight),
            rulePopup.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 14),
            ruleLabel.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 20),
            rulePopup.leadingAnchor.constraint(equalTo: ruleLabel.trailingAnchor, constant: 8),
            ruleLabel.firstBaselineAnchor.constraint(equalTo: rulePopup.firstBaselineAnchor),
            ruleNote.topAnchor.constraint(equalTo: rulePopup.bottomAnchor, constant: 6),
            ruleNote.leadingAnchor.constraint(equalTo: rulePopup.leadingAnchor, constant: 3),
            ruleNote.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -20),
            ruleNote.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -20),
        ])
        view = v
        reload()
        observer = NotificationCenter.default.addObserver(forName: Catalog.lineupChanged, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    func reload() {
        prefs = Catalog.prefs
        groupPopup.selectItem(at: groupPopup.indexOfItem(withRepresentedObject: prefs.layout.rawValue))
        rulePopup.selectItem(at: rulePopup.indexOfItem(withRepresentedObject: prefs.rule.rawValue))
        ruleNote.stringValue = switch prefs.rule {
        case .replace: Text.replaceNote
        case .addAsNew: Text.addNewNote
        case .addUnchecked: Text.addUncheckedNote
        }
        // A quiet sentence after the note while Codex cannot be offered; nothing while it is, or before it was asked.
        let codex = !CodexCLI.installed ? Text.codexMissing : CodexCLI.signedIn == false ? Text.codexSignedOut : nil
        note.stringValue = Text.note + (codex.map { " " + $0 } ?? "")
        let listed = Catalog.listed
        let old = rows.map(key)
        switch prefs.layout {
        case .byProvider:
            rows = prefs.orderedProviders.flatMap { p -> [Row] in
                let ms = listed.filter { $0.provider == p }
                return ms.isEmpty ? [] : [.provider(p)] + ms.map { .model($0) }
            }
        case .oneList:
            rows = listed.map { .model($0) }
        }
        // The same rows are brought up to date in place: rebuilt at every tick of a box, the list threw the focus out.
        guard old == rows.map(key) else { table.reloadData(); return }
        table.enumerateAvailableRowViews { [weak self] _, i in
            guard let self, self.rows.indices.contains(i), case .model(let m) = self.rows[i],
                  let cell = self.table.view(atColumn: 0, row: i, makeIfNecessary: false) as? ModelRow else { return }
            self.fill(cell, m)
        }
    }
    private func key(_ r: Row) -> String { switch r { case .provider(let p): "p:" + p.rawValue; case .model(let m): "m:" + m.id } }

    /// Up or down by one place without the mouse: what a drag of the row does (VoiceOver's actions, the row's menu).
    private func shift(_ key: String, by step: Int) {
        guard let i = rows.firstIndex(where: { self.key($0) == key }) else { return }
        switch rows[i] {
        case .provider(let p):
            var order = prefs.orderedProviders
            let listed = rows.compactMap { r -> Provider? in if case .provider(let q) = r { return q }; return nil }
            guard let at = listed.firstIndex(of: p), listed.indices.contains(at + step), let a = order.firstIndex(of: p), let b = order.firstIndex(of: listed[at + step]) else { return }
            order.swapAt(a, b)
            var next = Catalog.prefs
            next.providers = order
            Catalog.prefs = next
        case .model(let m):
            guard rows.indices.contains(i + step), case .model(let other) = rows[i + step] else { return }
            var l = Catalog.lineup
            if step < 0 { l.move(m.id, before: other.id, in: Catalog.models) } else { l.move(m.id, after: other.id, in: Catalog.models) }
            Catalog.lineup = l
        }
    }
    private func moves(_ key: String) -> [NSAccessibilityCustomAction] {
        [(Text.up, -1), (Text.down, 1)].map { name, step in
            NSAccessibilityCustomAction(name: name) { [weak self] in MainActor.assumeIsolated { self?.shift(key, by: step) }; return true }
        }
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard rows.indices.contains(table.clickedRow) else { return }
        for (name, step) in [(Text.up, -1), (Text.down, 1)] {
            let it = NSMenuItem(title: name, action: #selector(moveClicked(_:)), keyEquivalent: "")
            it.target = self
            it.tag = step
            it.representedObject = key(rows[table.clickedRow])
            menu.addItem(it)
        }
    }
    @objc private func moveClicked(_ s: NSMenuItem) { if let k = s.representedObject as? String { shift(k, by: s.tag) } }

    @objc private func groupChosen() {
        guard let raw = groupPopup.selectedItem?.representedObject as? String, let l = PickerLayout(rawValue: raw) else { return }
        var p = Catalog.prefs
        p.layout = l
        Catalog.prefs = p
    }

    @objc private func ruleChosen() {
        guard let raw = rulePopup.selectedItem?.representedObject as? String, let r = NewModelRule(rawValue: raw) else { return }
        var p = Catalog.prefs
        p.rule = r
        Catalog.prefs = p
    }

    // MARK: rows

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        if case .provider = rows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if case .provider = rows[row] { return 30 }
        return 26
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case .provider(let p):
            let header = ProviderHeader(title: Catalog.name(of: p))
            header.setAccessibilityCustomActions(moves(key(rows[row])))
            return header
        case .model(let m):
            let id = NSUserInterfaceItemIdentifier("modelRow")
            let cell = tableView.makeView(withIdentifier: id, owner: nil) as? ModelRow ?? ModelRow(identifier: id)
            fill(cell, m)
            return cell
        }
    }

    private func fill(_ cell: ModelRow, _ m: ModelInfo) {
        let lineup = Catalog.lineup
        let all = Catalog.models
        let shown = lineup.isShown(m.id)
        cell.box.title = m.name
        cell.box.state = shown ? .on : .off
        // The last checked box is greyed out instead of refusing a click: the rule shows before the user tries.
        let canChange = lineup.canSet(m.id, shown: !shown, in: all)
        cell.box.isEnabled = canChange
        cell.box.setAccessibilityCustomActions(moves("m:" + m.id))
        cell.toolTip = canChange ? Self.ids(m) : Text.lastShown
        let fresh = prefs.isFresh(m.id)
        cell.detail.stringValue = fresh ? ModelsText.new : Self.detail(m, among: all)
        cell.detail.textColor = fresh ? .controlAccentColor : .secondaryLabelColor
        // One list has no headers, so each row names its provider.
        cell.provider.stringValue = prefs.layout == .oneList ? Catalog.name(of: m.provider) : ""
        cell.onToggle = { on in
            var l = Catalog.lineup
            l.setShown(m.id, on, in: Catalog.models)
            Catalog.lineup = l
        }
    }

    /// «Latest» on a family's newest; the CLI's «default» says which model it is today.
    private static func detail(_ m: ModelInfo, among all: [ModelInfo]) -> String {
        if m.latest { return Text.latest }
        guard let r = m.resolved else { return "" }
        return all.first { $0.latest && $0.resolved == r }?.name ?? r
    }

    /// The id the CLI is given and, for an alias, the model it stands for today: «opus → claude-opus-5-5».
    private static func ids(_ m: ModelInfo) -> String {
        guard let r = m.resolved, r != m.id else { return m.id }
        return "\(m.id) → \(r)"
    }

    // MARK: dragging a provider by its header, a model by its row

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        let item = NSPasteboardItem()
        switch rows[row] {
        case .provider(let p): item.setString("p:" + p.rawValue, forType: Self.rowType)
        case .model(let m): item.setString("m:" + m.id, forType: Self.rowType)
        }
        return item
    }

    /// The rows of provider `p`'s section: its header and the row after its last model.
    private func section(of p: Provider) -> (header: Int, end: Int)? {
        guard let h = rows.firstIndex(where: { if case .provider(p) = $0 { return true }; return false }) else { return nil }
        let end = rows[(h + 1)...].firstIndex { if case .provider = $0 { return true }; return false } ?? rows.count
        return (h, end)
    }

    /// Where a drop proposed above `row` lands (always «above» a row): a provider at the nearer edge of the section the
    /// pointer is in, so it is never put inside another provider's models; a model, in the grouped list, kept among its
    /// own provider's rows; in one list, where proposed. nil: the payload is not this table's.
    private func target(_ payload: String, proposed row: Int) -> Int? {
        let kind = payload.prefix(2), value = String(payload.dropFirst(2))
        if kind == "p:" {
            // Section edges: each header's row and the end of the list.
            let edges = rows.indices.filter { if case .provider = rows[$0] { return true }; return false } + [rows.count]
            return edges.min { abs($0 - row) < abs($1 - row) }
        }
        guard kind == "m:", let m = Catalog.models.first(where: { $0.id == value }) else { return nil }
        guard prefs.layout == .byProvider, let s = section(of: m.provider) else { return row }
        return min(max(row, s.header + 1), s.end)
    }

    func tableView(_ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
        guard (info.draggingSource as? NSTableView) === table,
              let s = info.draggingPasteboard.pasteboardItems?.first?.string(forType: Self.rowType),
              let to = target(s, proposed: row) else { return [] }
        tableView.setDropRow(to, dropOperation: .above)
        return .move
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        guard let s = info.draggingPasteboard.pasteboardItems?.first?.string(forType: Self.rowType),
              let to = target(s, proposed: row) else { return false }
        let value = String(s.dropFirst(2))
        if s.hasPrefix("p:"), let p = Provider(rawValue: value) {
            // Before the provider whose header is at `to`, or last.
            var before: Provider?
            if to < rows.count, case .provider(let q) = rows[to] { before = q }
            guard before != p else { return false }
            var order = prefs.orderedProviders
            order.removeAll { $0 == p }
            order.insert(p, at: before.flatMap { order.firstIndex(of: $0) } ?? order.endIndex)
            var next = Catalog.prefs
            next.providers = order
            Catalog.prefs = next
            return true
        }
        // A model: before the model now at `to`, else after the one above it (the end of its section or of the list).
        var before: String?, after: String?
        if to < rows.count, case .model(let b) = rows[to] { before = b.id }
        else if to > 0, case .model(let a) = rows[to - 1] { after = a.id }
        guard before != value, after != value else { return false }
        var l = Catalog.lineup
        l.move(value, before: before, after: after, in: Catalog.models)
        Catalog.lineup = l
        return true
    }
}

/// A provider's header, bold as Finder ▸ Settings ▸ Sidebar titles its sections, with the drag handle the model rows
/// have (only the grouped list has headers, and there every provider can be moved).
@MainActor private final class ProviderHeader: NSTableCellView {
    init(title: String) {
        super.init(frame: .zero)
        let label = NSTextField(labelWithString: title)
        label.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        let grip = NSImageView()
        grip.image = NSImage(systemSymbolName: "line.3.horizontal", accessibilityDescription: Text.reorder)
        grip.contentTintColor = .tertiaryLabelColor
        for s in [label, grip] as [NSView] { s.translatesAutoresizingMaskIntoConstraints = false; addSubview(s) }
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            // 1 pt lower than centred: the bold title then sits on the same optical line as the rows' boxes below it.
            label.centerYAnchor.constraint(equalTo: centerYAnchor, constant: 1),
            grip.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            grip.centerYAnchor.constraint(equalTo: label.centerYAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError("not used") }
}

/// One model row: the box with the model's name, «Latest» or «New» after it, the provider in one list, the drag handle
/// at the end (the system's line.3.horizontal, as reorderable lists draw it).
@MainActor private final class ModelRow: NSTableCellView {
    let box = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    let detail = NSTextField(labelWithString: "")
    let provider = NSTextField(labelWithString: "")
    let handle = NSImageView()
    var onToggle: ((Bool) -> Void)?

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        box.target = self
        box.action = #selector(toggled)
        box.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        detail.lineBreakMode = .byTruncatingTail
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        provider.textColor = .secondaryLabelColor
        provider.setContentCompressionResistancePriority(.required, for: .horizontal)
        handle.image = NSImage(systemSymbolName: "line.3.horizontal", accessibilityDescription: Text.reorder)
        handle.contentTintColor = .tertiaryLabelColor
        handle.setContentHuggingPriority(.required, for: .horizontal)
        handle.setContentCompressionResistancePriority(.required, for: .horizontal)
        for s in [box, detail, provider, handle] as [NSView] { s.translatesAutoresizingMaskIntoConstraints = false; addSubview(s) }
        NSLayoutConstraint.activate([
            box.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            box.centerYAnchor.constraint(equalTo: centerYAnchor),
            detail.leadingAnchor.constraint(equalTo: box.trailingAnchor, constant: 6),
            detail.firstBaselineAnchor.constraint(equalTo: box.firstBaselineAnchor),
            provider.leadingAnchor.constraint(greaterThanOrEqualTo: detail.trailingAnchor, constant: 8),
            provider.trailingAnchor.constraint(equalTo: handle.leadingAnchor, constant: -12),
            provider.firstBaselineAnchor.constraint(equalTo: box.firstBaselineAnchor),
            handle.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            handle.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func toggled() { onToggle?(box.state == .on) }
}
