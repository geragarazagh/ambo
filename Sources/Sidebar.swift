// The chat list in sections, top to bottom: Pinned, Drafts (new chats left with something typed, at most 9), Chats by
// last activity (a chat with a new answer never rises above the drafts); each heading in
// the secondary colour, as Notes draws «Pinned». A chat New Chat just opened stands at the top of «Chats» as «New
// Chat», as Messages puts «New Message» at the top of its list; it turns into a draft only when the user leaves it with
// something typed, and left empty it simply goes (a «Drafts» section that opened for an empty new
// chat and closed when the user clicked away made the list jump). Every change of the rows (a section or a row coming or
// going, a chat moving) is animated by the table, as a pin moves a chat. Rows as in Messages (title and time, or
// the chat's status word while it has one, ChatStatus; two lines of the last message; Mail's unread dot in the leading
// gutter, Unread.swift). Its search field (titles and every
// message's text) lives in the window's toolbar, as Notes and Mail keep theirs on macOS 26 and later (Window.swift).
// Two lists (ChatFilter, the button over the list, as Messages has it; View ▸ Recently Deleted): the chats, and Recently Deleted,
// where a deleted chat sleeps for 30 days or as Settings ▸ Chats says (Store.swift, RecentlyDeleted.swift): no status, no unread dot, the days it has left where the time stands. It opens
// to be read; a message to it, or Recover, brings it back. No archive beside them (his word 2026-12-19 and 2026-12-20: seen,
// hidden but recoverable, gone for good; a second hidden list would only ask where a chat is).
// A search looks through every past chat, whichever list is shown: the chats, Recently Deleted and the sessions on this Mac that no
// chat holds (PastSessions.swift), each under its heading (his word 2026-12-24; until then through the list shown). A trackpad swipe on a row, as in Messages: right to left deletes, at once, since it can be
// taken back; left to right pins. In Recently Deleted: left to right recovers, right to left deletes for good, after a question.
// Several chats are selected as in Finder and Mail (⌘-click adds or removes one, Shift-click a run, ⌘A all), and the
// context menu then acts on all of them: Mark as Read or Unread, Pin, Copy (each chat whole with its work, in the order
// they were selected), Delete with one question; ⌘C copies them the same way. The open chat stays the one last chosen
// alone.
import AppKit

private enum Text {
    static let search = "Search"
    static let newChat = "New Chat"
    static let yesterday = "Yesterday"
    static let rename = "Rename"
    static let openInNewWindow = "Open in New Window"
    static let delete = "Delete"
    // nosemgrep (interface text, not a secret)
    static let pinned = "Pinned"
    // nosemgrep (interface text, not a secret)
    static let pin = "Pin"
    // nosemgrep (interface text, not a secret)
    static let unpin = "Unpin"
    static let draft = "Draft"
    static let chatsSection = "Chats"
    static let recentlyDeleted = "Recently Deleted"
    static let sessions = "Sessions"     // the CLIs' own word for what they keep
    static let copyWithSteps = CopyWords.copyWithSteps
    static let copyChat = CopyWords.copyChat
    static let copyChatsWithSteps = "Copy %d Chats with Steps"
    static let copyChats = "Copy %d Chats"
    // nosemgrep (interface text, not a secret)
    static let pinChats = "Pin %d Chats"
    // nosemgrep (interface text, not a secret)
    static let unpinChats = "Unpin %d Chats"
    static let deleteChats = "Delete %d Chats"
    static let draftsSection = "Drafts"
    static let recover = "Recover", recoverChats = "Recover %d Chats", recoverAll = "Recover All"
    static let erase = "Delete…", eraseChats = "Delete %d Chats…", eraseAll = "Delete All…"
    static let noDeleted = "No Recently Deleted Chats"
    static let unread = "Unread"     // Mail's word (UnreadFilterName), read out by VoiceOver for an unread row
}

/// The list the sidebar shows (Messages' filter). Not kept across launches: a window always opens on the chats.
enum ChatFilter: String, CaseIterable {
    case chats, deleted
    var title: String { self == .chats ? "Chats" : "Recently Deleted" }
    func admits(_ c: Chat) -> Bool { c.isDeleted == (self == .deleted) }
}

@MainActor final class SidebarController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate,
                                          NSMenuDelegate, NSTextFieldDelegate {
    enum Row: Equatable { case chat(UUID), header(String), note }

    /// A chat chosen in the list; `byKeyboard` keeps the focus in the list for the next ↑↓.
    var onSelect: ((_ id: UUID, _ byKeyboard: Bool) -> Void)?
    /// The list lost the open chat (deleted) and has none to offer.
    var onEmpty: (() -> Void)?
    /// A search began in the toolbar's field: the window shows the list if it is hidden.
    var onSearchStart: (() -> Void)?
    /// The filter changed (the toolbar's button draws it).
    var onFilterChange: ((ChatFilter) -> Void)?
    /// Which list is shown. A change swaps the whole list at once and goes to its top, as Messages swaps its lists; the
    /// open chat stays open, chosen in the new list if it is there.
    var filter: ChatFilter = .chats {
        didSet {
            guard filter != oldValue else { return }
            reload()
            if !rows.isEmpty { table.scrollRowToVisible(0) }
            onFilterChange?(filter)
        }
    }
    /// The filter the rows were last built for: a change of filter swaps the list at once, not row by row.
    private var shownFilter = ChatFilter.chats

    let search = NSSearchField()
    let table = NSTableView()
    private let scroll = NSScrollView()
    private(set) var rows: [Row] = []
    private(set) var selectedID: UUID? {
        didSet {
            if selectedID != freshID { freshID = nil }
            guard selectedID != oldValue else { return }
            // The row left behind may say «Draft: …» now, the opened one no longer.
            for (i, r) in rows.enumerated() {
                guard case .chat(let id) = r, id == oldValue || id == selectedID, table.numberOfRows == rows.count else { continue }
                (table.view(atColumn: 0, row: i, makeIfNecessary: false) as? ChatRowView).map { configure($0, row: i) }
            }
        }
    }
    /// The chat New Chat opened in this window, while the user stays in it and it has no message: drawn at the top of «Chats»
    /// as «New Chat», never under «Drafts». Leaving it ends this (selectedID's didSet).
    private(set) var freshID: UUID?
    /// The search the rows were last built for: a search's filtering is shown at once, not animated, as Mail filters.
    private var shownQuery = ""
    /// The chats selected in the list, in the order the user selected them (a Shift run in list order); the open chat alone
    /// when nothing more is selected.
    private(set) var selectionOrder: [UUID] = []
    private var programmatic = false
    private var reloadScheduled = false
    private var menuOpen = false
    private var renaming: UUID?
    private var tokens: [NSObjectProtocol] = []
    /// The search runs aside (ChatFinder): the rows stay as they are until its answer, then again at every change of a chat.
    private let finder = ChatFinder()
    private var found: (query: String, chats: ChatsFound)?
    private var finding = false, findAgain = false
    /// Return was pressed before the answer to these words came: it opens what they find.
    private var openWhenFound: String?
    private var query: String { search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// The words being searched for, empty when the list is not filtered (the window opens a found chat at them).
    var activeQuery: String { query }
    /// A search that found nothing says so, in the system's words (Siri's and Spotlight's «No Results»).
    private let noResults: NSTextField = {
        let f = NSTextField(labelWithString: "")
        let a = NSMutableAttributedString(string: "No Results\n", attributes: [.font: NSFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor])
        a.append(NSAttributedString(string: "Check the spelling or try a new search.", attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.tertiaryLabelColor]))
        let p = NSMutableParagraphStyle(); p.alignment = .center
        a.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: a.length))
        f.attributedStringValue = a
        f.maximumNumberOfLines = 0
        f.isHidden = true
        f.translatesAutoresizingMaskIntoConstraints = false
        return f
    }()
    /// Recently Deleted with nothing in it says so, as Messages' does.
    private let emptyList: NSTextField = {
        let f = NSTextField(labelWithString: Text.noDeleted)
        f.font = .systemFont(ofSize: 15, weight: .semibold)
        f.textColor = .secondaryLabelColor
        f.alignment = .center
        f.isHidden = true
        f.translatesAutoresizingMaskIntoConstraints = false
        return f
    }()
    override func loadView() {
        let v = NSView()
        view = v
        // The field itself is placed by the window's NSSearchToolbarItem; the list owns what it means.
        search.placeholderString = Text.search
        search.delegate = self
        search.sendsSearchStringImmediately = true

        let col = NSTableColumn(identifier: .init("chat"))
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)
        table.headerView = nil
        table.style = .sourceList
        table.backgroundColor = .clear
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.allowsEmptySelection = true
        table.allowsMultipleSelection = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(rowClicked)
        let menu = NSMenu()
        menu.delegate = self
        menu.automaticallyInsertsWritingToolsItems = false
        table.menu = menu

        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(scroll)
        v.addSubview(noResults)
        v.addSubview(emptyList)
        NSLayoutConstraint.activate([
            emptyList.centerXAnchor.constraint(equalTo: v.centerXAnchor),
            emptyList.centerYAnchor.constraint(equalTo: v.centerYAnchor, constant: -40),
            emptyList.widthAnchor.constraint(lessThanOrEqualTo: v.widthAnchor, constant: -32),
            noResults.centerXAnchor.constraint(equalTo: v.centerXAnchor),
            noResults.centerYAnchor.constraint(equalTo: v.centerYAnchor, constant: -40),
            noResults.widthAnchor.constraint(lessThanOrEqualTo: v.widthAnchor, constant: -32),
        ])
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: v.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: v.bottomAnchor),
        ])
        // The days left change with the day; the system may post that on any thread, so on the main queue.
        tokens.append(NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleReload() }
        })
        for name in [NSLocale.currentLocaleDidChangeNotification, .NSSystemTimeZoneDidChange] {
            tokens.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { ChatRowView.clockChanged(); self?.scheduleReload() }
            })
        }
        for name in [Store.didChange, ChatController.statusChanged, KeepDeleted.changed] {
            tokens.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] n in
                MainActor.assumeIsolated { self?.scheduleReload() }
            })
        }
    }

    isolated deinit { tokens.forEach(NotificationCenter.default.removeObserver) }

    // MARK: rows

    private func buildRows() -> [Row] {
        if !query.isEmpty {
            guard let found else { return rows }
            var r: [Row] = []
            for (title, part) in [(Text.chatsSection, found.chats.chats), (Text.recentlyDeleted, found.chats.deleted), (Text.sessions, found.chats.sessions)] {
                let there = part.filter { Store.shared.chat($0) != nil }
                if !there.isEmpty { r.append(.header(title)); r += there.map { .chat($0) } }
            }
            // As the list itself: the chats alone need no heading.
            return r.first == .header(Text.chatsSection) && !r.dropFirst().contains(where: { if case .header = $0 { true } else { false } }) ? Array(r.dropFirst()) : r
        }
        let active = Chat.sidebarOrder(Array((filter == .deleted ? Store.shared.deleted : Store.shared.chats).values))
        if filter == .deleted { return active.isEmpty ? [] : [.note] + active.map { .chat($0.id) } }
        // Pinned chats in a section of their own on top, as Notes keeps pinned notes (a pin glyph in
        // the row's corner looked odd); new chats not sent yet under «Drafts» below them; the rest under «Chats», a
        // heading shown only when a section stands above it.
        // A new chat with nothing typed is listed only while open: the fresh one at the top of «Chats», a draft the user
        // emptied in its own place until the user leaves it (then the store lets it go).
        let pinned = active.filter(\.pinned)
        let fresh = freshID.flatMap { id in active.first { $0.id == id && $0.messages.isEmpty && !$0.pinned } }
        let drafts = active.filter { c in
            !c.pinned && c.messages.isEmpty && c.id != fresh?.id && (c.isKeptDraft || c.id == selectedID)
        }
        let rest = (fresh.map { [$0] } ?? []) + active.filter { !$0.pinned && !$0.messages.isEmpty }
        var r: [Row] = []
        for (title, part) in [(Text.pinned, pinned), (Text.draftsSection, drafts)] where !part.isEmpty {
            r.append(.header(title))
            r += part.map { .chat($0.id) }
        }
        if !r.isEmpty, !rest.isEmpty { r.append(.header(Text.chatsSection)) }
        r += rest.map { Row.chat($0.id) }
        return r
    }

    func scheduleReload() {
        guard !reloadScheduled else { return }
        reloadScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.reloadScheduled = false
                // An open context menu or a rename in progress keeps its row; the list catches up after.
                if self.menuOpen || self.renaming != nil { return }
                self.reload()
            }
        }
    }

    /// Rows rebuilt; the same rows only refresh their contents in place (a streaming chat changes its preview many
    /// times a second). The open chat gone from the list (deleted) passes the selection to its neighbour.
    func reload() {
        if query.isEmpty { found = nil; openWhenFound = nil } else { find() }
        rebuild()
    }

    /// Looks for the words in the field, one search at a time; what changed meanwhile is looked at after it.
    private func find() {
        guard !finding else { findAgain = true; return }
        finding = true
        let q = query, pool = Store.shared.pool
        Task { [weak self, finder] in
            let hits = await finder.find(SearchWords(q), in: pool)
            guard let self else { return }
            self.finding = false
            let again = self.findAgain
            self.findAgain = false
            guard !self.query.isEmpty else { return }
            if q == self.query {
                self.found = (q, hits)
                if self.menuOpen || self.renaming != nil { self.scheduleReload(); return }   // the list catches up after, as at any change
                self.rebuild()
                // Nothing yet, and the first look at the sessions still to come: Return waits for it.
                if self.openWhenFound == q, !self.rows.isEmpty || Store.shared.lookedAtSessions { self.openWhenFound = nil; self.openFound() }
            }
            if again || q != self.query { self.find() }
        }
    }

    private func rebuild() {
        // Rows for other words say nothing about these: left alone until the answer.
        if !query.isEmpty, found?.query != query { noResults.isHidden = true; return }
        let new = buildRows()
        // Not before the sessions were looked at once: they may hold the words.
        noResults.isHidden = !(new.isEmpty && !query.isEmpty && Store.shared.lookedAtSessions)
        emptyList.isHidden = !(new.isEmpty && query.isEmpty && filter == .deleted)
        // The open chat gone for good is a change though no row is: deleted out of the other list, from a phone or by
        // ambo-cli, it stayed on the screen and took messages that nobody kept.
        let ghost = selectedID.map { Store.shared.chat($0) == nil } ?? false
        if new == rows, !ghost {
            refreshVisible()
            return
        }
        let oldIndex = selectedID.flatMap { rows.firstIndex(of: .chat($0)) }
        let old = rows
        let searchEnded = query.isEmpty && !shownQuery.isEmpty
        let filterChanged = filter != shownFilter
        rows = new
        programmatic = true
        if query.isEmpty, shownQuery.isEmpty, !filterChanged, !old.isEmpty, view.window != nil {
            animate(from: old, to: new)
            refreshVisible()
        } else {
            table.reloadData()
        }
        shownQuery = query
        shownFilter = filter
        programmatic = false
        guard let sel = selectedID else { return }
        if let i = rows.firstIndex(of: .chat(sel)) {
            // A selection of several survives the list moving (a chat answering reorders it); gone chats leave it.
            let kept = selectionOrder.compactMap { id in rows.firstIndex(of: .chat(id)) }
            if kept.count > 1 {
                programmatic = true
                table.selectRowIndexes(IndexSet(kept), byExtendingSelection: false)
                programmatic = false
                selectionOrder = selectionOrder.filter { rows.contains(.chat($0)) }
            } else {
                // Scrolled to only when the list became another one: each move of any chat pulled the list back to the open chat.
                selectRow(i, reveal: searchEnded || filterChanged || oldIndex.map { i < $0 } ?? true)
            }
        } else if query.isEmpty, Store.shared.chat(sel) != nil, oldIndex == nil || searchEnded || filterChanged {
            // The open chat is not in this list, though it was not taken from it here (the other list, a search ended): it stays
            // open, chosen nowhere.
            programmatic = true
            table.deselectAll(nil)
            programmatic = false
            selectionOrder = []
        } else if query.isEmpty || ghost {
            // The open chat left the list: the one now in its place, else the one before.
            let chats = rows.enumerated().compactMap { (i, r) -> (Int, UUID)? in if case .chat(let id) = r { return (i, id) }; return nil }
            let start = oldIndex ?? 0
            if let next = chats.first(where: { $0.0 >= start }) ?? chats.last {
                selectedID = next.1
                selectRow(next.0)
                onSelect?(next.1, false)
                // What was being typed went with its chat: the next keys and Return must not go to the neighbour.
                if let w = view.window, w.firstResponder is NSTextView { w.makeFirstResponder(table) }
            } else {
                selectedID = nil
                onEmpty?()
            }
        } else {
            programmatic = true
            table.deselectAll(nil)
            programmatic = false
        }
    }

    /// The contents of every row that has a view brought up to date in place: the table keeps some just out of sight too, and
    /// those came into view with an old status, time or dot.
    private func refreshVisible() {
        table.enumerateAvailableRowViews { [weak self] _, i in
            guard let self, i >= 0, i < self.rows.count else { return }
            let v = self.table.view(atColumn: 0, row: i, makeIfNecessary: false)
            (v as? ChatRowView).map { self.configure($0, row: i) }
            if self.rows[i] == .note { (v as? HeaderRowView)?.label.stringValue = KeepDeleted.current.note }
        }
    }

    /// The reload under way takes a row swiped to Delete.
    private var swipedAway = false

    /// The table's own row animations from the old rows to the new: rows gone fade and close up, new ones open in
    /// place, a chat that changed place slides there («Drafts» should come and go the way a pinned
    /// chat moves). Each operation is given against the rows as the ones before it left them, as NSTableView applies
    /// them in order inside one update; a row is the same row while its chat or heading is.
    private func animate(from old: [Row], to new: [Row]) {
        func key(_ r: Row) -> String {
            switch r {
            case .chat(let id): "c" + id.uuidString
            case .header(let t): "h" + t
            case .note: "n"
            }
        }
        var cur = old.map(key)
        let target = new.map(key), keep = Set(target)
        table.beginUpdates()
        let gone = IndexSet(cur.indices.filter { !keep.contains(cur[$0]) })
        if !gone.isEmpty {
            // A row swiped away fades where it lies, the red over it, as Notes': slid up as well, the red ran under its neighbour.
            table.removeRows(at: gone, withAnimation: swipedAway ? .effectFade : [.effectFade, .slideUp])
            for i in gone.reversed() { cur.remove(at: i) }
        }
        for (i, k) in target.enumerated() where i >= cur.count || cur[i] != k {
            if let j = cur.firstIndex(of: k) {
                table.moveRow(at: j, to: i)
                cur.insert(cur.remove(at: j), at: i)
            } else {
                table.insertRows(at: IndexSet(integer: i), withAnimation: [.effectFade, .slideDown])
                cur.insert(k, at: i)
            }
        }
        table.endUpdates()
    }

    /// New Chat's chat: listed at the top of «Chats», chosen, until the user leaves it. Recently Deleted gives way to the
    /// chats, where the new one stands.
    func showFresh(_ id: UUID) {
        freshID = id
        selectedID = id
        filter = .chats
        reload()
        if let i = rows.firstIndex(of: .chat(id)) { selectRow(i) }
    }

    /// Selects a chat without telling anyone (the window already shows it), in the list it is in.
    func select(_ id: UUID?) {
        selectedID = id
        if let id, let c = Store.shared.chat(id), !filter.admits(c) { clearSearch(); filter = c.isDeleted ? .deleted : .chats }
        if let id, !rows.contains(.chat(id)) { reload() }
        if let id, let i = rows.firstIndex(of: .chat(id)) { selectRow(i) } else {
            selectionOrder = []
            programmatic = true
            table.deselectAll(nil)
            programmatic = false
        }
    }

    private func selectRow(_ i: Int, reveal: Bool = true) {
        if case .chat(let id) = rows[i] { selectionOrder = [id] }
        programmatic = true
        table.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false)
        if reveal { table.scrollRowToVisible(i) }
        programmatic = false
    }

    func clearSearch() {
        guard !search.stringValue.isEmpty else { return }
        search.stringValue = ""
        reload()
    }

    func focusList() { view.window?.makeFirstResponder(table) }

    /// The chat row `by` rows of chats away from the open one (headings skipped), if any.
    func neighbour(_ by: Int) -> (row: Int, id: UUID)? {
        let chats = rows.enumerated().compactMap { (i, r) -> (Int, UUID)? in if case .chat(let id) = r { return (i, id) }; return nil }
        guard !chats.isEmpty else { return nil }
        guard let cur = selectedID.flatMap({ id in chats.firstIndex { $0.1 == id } }) else { return by > 0 ? chats.first : chats.last }
        let j = cur + by
        return chats.indices.contains(j) ? chats[j] : nil
    }

    /// Opens the neighbouring chat (Go to Previous / Next Chat); the focus stays in the list if it was there, else
    /// the composer takes it, as after a click.
    func step(by: Int) {
        guard let n = neighbour(by) else { return }
        let inList = view.window?.firstResponder === table
        selectedID = n.id
        selectRow(n.row)
        onSelect?(n.id, inList)
    }

    func controlTextDidChange(_ obj: Notification) {
        guard (obj.object as? NSSearchField) === search else { return }
        // Sessions come and go without a word to Ambo: looked at when they are asked about.
        if !query.isEmpty {
            let first = !Store.shared.lookedAtSessions
            Store.shared.lookAtSessions(after: 10)
            if first { Task { [weak self] in await Store.shared.sessionsLooked(); self?.scheduleReload() } }
        }
        reload()
    }

    func searchFieldDidStartSearching(_ sender: NSSearchField) { onSearchStart?() }

    /// Up and down from the search field walk the list, Return opens the chosen chat, as in Mail.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if control === search {
            switch sel {
            case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveUp(_:)):
                let chats = rows.indices.filter {
                    if case .chat = rows[$0] { return true } else { return false }
                }
                guard !chats.isEmpty else { return true }
                let cur = table.selectedRow
                let down = sel == #selector(NSResponder.moveDown(_:))
                let next = down ? chats.first(where: { $0 > cur }) ?? chats.last! : chats.last(where: { $0 < cur }) ?? chats.first!
                table.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
                table.scrollRowToVisible(next)
                return true
            case #selector(NSResponder.insertNewline(_:)):
                guard !query.isEmpty else { return false }
                if found?.query == query, !rows.isEmpty || Store.shared.lookedAtSessions { openFound() } else { openWhenFound = query }
                return true
            default: return false
            }
        }
        return renameCommand(control, textView: textView, doCommandBy: sel)
    }

    /// The chat chosen with the arrows, else the first found, with the keyboard in its composer.
    private func openFound() {
        func chat(_ r: Int) -> UUID? { if rows.indices.contains(r), case .chat(let id) = rows[r] { return id } else { return nil } }
        guard let row = chat(table.selectedRow) != nil ? table.selectedRow : rows.indices.first(where: { chat($0) != nil }), let id = chat(row) else { return }
        selectedID = id
        selectRow(row)
        table.scrollRowToVisible(row)
        onSelect?(id, false)
    }

    // MARK: table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        switch rows[row] { case .header, .note: return HeaderRowView.height; case .chat: break }
        return ChatRowView.height
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case .chat:
            let v = (tableView.makeView(withIdentifier: ChatRowView.id, owner: nil) as? ChatRowView) ?? ChatRowView()
            v.title.delegate = self
            configure(v, row: row)
            return v
        case .header(let title):
            let v = (tableView.makeView(withIdentifier: HeaderRowView.id, owner: nil) as? HeaderRowView) ?? HeaderRowView()
            v.label.stringValue = title
            return v
        case .note:
            let v = (tableView.makeView(withIdentifier: HeaderRowView.id, owner: nil) as? HeaderRowView) ?? HeaderRowView()
            v.label.stringValue = KeepDeleted.current.note
            return v
        }
    }

    private func configure(_ v: ChatRowView, row: Int) {
        guard case .chat(let id) = rows[row], let c = Store.shared.chat(id) else { return }
        v.chatID = id
        v.show(c, status: Chats.shared.status(id)?.word, searching: !query.isEmpty, query: query, fresh: id == freshID && c.messages.isEmpty, open: id == selectedID)
    }

    /// Only chats are selected, also by a Shift run or ⌘A across the headings.
    func tableView(_ tableView: NSTableView, selectionIndexesForProposedSelection proposed: IndexSet) -> IndexSet {
        let chats = IndexSet(proposed.filter { i in
            guard i < rows.count, case .chat = rows[i] else { return false }
            return true
        })
        // A click on a heading chooses nothing and takes nothing off either.
        return chats.isEmpty && !proposed.isEmpty ? tableView.selectedRowIndexes : chats
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let selected = table.selectedRowIndexes.compactMap { i -> UUID? in
            if i < rows.count, case .chat(let id) = rows[i] { return id }
            return nil
        }
        // The order the user chose them in: those still selected keep their place, the new ones follow in list order.
        selectionOrder = selectionOrder.filter(selected.contains) + selected.filter { !selectionOrder.contains($0) }
        // One chat chosen opens it; a selection of several leaves the open chat as it is.
        guard !programmatic, selected.count == 1, let id = selected.first, id != selectedID else { return }
        selectedID = id
        let byKeyboard = NSApp.currentEvent?.type == .keyDown
        if !byKeyboard { openedByClick = id }
        onSelect?(id, byKeyboard)
    }

    /// The chat this very click has just opened (the table's action comes after the selection).
    private var openedByClick: UUID?
    /// A search's result that is the open chat already: no selection changes, yet the click asks for the words found.
    @objc private func rowClicked() {
        defer { openedByClick = nil }
        let r = table.clickedRow
        guard !query.isEmpty, r >= 0, r < rows.count, rows[r] == selectedID.map(Row.chat), openedByClick == nil, selectionOrder.count < 2 else { return }
        selectedID.map { onSelect?($0, false) }
    }

    /// The chats a command from the list acts on: the selection when it holds several, else the open chat.
    var selectedChats: [UUID] { selectionOrder.count > 1 ? selectionOrder : selectedID.map { [$0] } ?? [] }

    /// ⌘C in the list: the selected chats, as Copy Chat with Steps makes them.
    @objc func copy(_ sender: Any?) { ChatOps.copy(selectedChats) }

    // MARK: context menu

    func menuWillOpen(_ menu: NSMenu) { menuOpen = true }
    func menuDidClose(_ menu: NSMenu) {
        menuOpen = false
        // Actions run after the menu closes; let them land, then catch up.
        DispatchQueue.main.async { MainActor.assumeIsolated { self.scheduleReload() } }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let r = table.clickedRow
        guard r >= 0, r < rows.count else { return }
        func add(_ title: String, _ action: Selector, _ ids: [UUID]) {
            let it = NSMenuItem(title: title, action: action, keyEquivalent: "")
            it.target = self
            it.representedObject = ids
            menu.addItem(it)
        }
        if rows[r] == .note {
            // The whole list at once, from its note (Messages' Recover All and Delete All).
            let ids = rows.compactMap { if case .chat(let id) = $0 { return id }; return nil }
            add(Text.recoverAll, #selector(recoverClicked(_:)), ids)
            menu.addItem(.separator())
            add(Text.eraseAll, #selector(deleteClicked(_:)), ids)
            return
        }
        guard case .chat(let id) = rows[r], let c = Store.shared.chat(id) else { return }
        // A session is no chat of the list: it is read and copied. Among several selected a search's rows may be of every kind, and
        // only copying is meant for them all.
        let several = selectionOrder.count > 1 && selectionOrder.contains(id) ? selectionOrder : []
        let kinds = Set((several.isEmpty ? [id] : several).map { Store.shared.isSession($0) ? 2 : Store.shared.deleted[$0] != nil ? 1 : 0 })
        if kinds == [2] || kinds.count > 1 {
            let ids = several.isEmpty ? [id] : several, many = ids.count > 1
            add(many ? String(format: Text.copyChats, ids.count) : Text.copyChat, #selector(copyConversationClicked(_:)), ids)
            return
        }
        if c.isDeleted {
            let ids = selectionOrder.count > 1 && selectionOrder.contains(id) ? selectionOrder : [id], many = ids.count > 1
            add(many ? String(format: Text.recoverChats, ids.count) : Text.recover, #selector(recoverClicked(_:)), ids)
            add(many ? String(format: Text.copyChats, ids.count) : Text.copyChat, #selector(copyConversationClicked(_:)), ids)
            add(many ? String(format: Text.copyChatsWithSteps, ids.count) : Text.copyWithSteps, #selector(copyClicked(_:)), ids)
            menu.addItem(.separator())
            add(many ? String(format: Text.eraseChats, ids.count) : Text.erase, #selector(deleteClicked(_:)), ids)
            return
        }
        // A right click inside a selection of several acts on all of it (Finder, Mail); elsewhere on that row alone.
        if selectionOrder.count > 1, selectionOrder.contains(id) {
            let ids = selectionOrder, chats = ids.compactMap { Store.shared.chat($0) }
            let saved = chats.filter { !$0.messages.isEmpty }.map(\.id)
            if !saved.isEmpty {
                let pin = chats.contains { !$0.messages.isEmpty && !$0.pinned }
                let anyUnread = chats.contains { !$0.messages.isEmpty && $0.isUnread }
                add(Unread.menuTitle(anyUnread: anyUnread), anyUnread ? #selector(readClicked(_:)) : #selector(unreadClicked(_:)), saved)
                add(String(format: pin ? Text.pinChats : Text.unpinChats, saved.count),
                    pin ? #selector(pinClicked(_:)) : #selector(unpinClicked(_:)), saved)
                add(String(format: Text.copyChats, saved.count), #selector(copyConversationClicked(_:)), saved)
                add(String(format: Text.copyChatsWithSteps, saved.count), #selector(copyClicked(_:)), saved)
                menu.addItem(.separator())
            }
            add(String(format: Text.deleteChats, ids.count), #selector(deleteClicked(_:)), ids)
            return
        }
        if !c.messages.isEmpty {
            add(Text.rename, #selector(renameClicked(_:)), [id])
            add(Text.openInNewWindow, #selector(openClicked(_:)), [id])
            add(Text.copyChat, #selector(copyConversationClicked(_:)), [id])
            add(Text.copyWithSteps, #selector(copyClicked(_:)), [id])
            menu.addItem(.separator())
            add(Unread.menuTitle(anyUnread: c.isUnread), c.isUnread ? #selector(readClicked(_:)) : #selector(unreadClicked(_:)), [id])
            add(Menus.pinTitle(c.pinned), c.pinned ? #selector(unpinClicked(_:)) : #selector(pinClicked(_:)), [id])
            menu.addItem(.separator())
        }
        add(Text.delete, #selector(deleteClicked(_:)), [id])
    }

    private func ids(_ s: NSMenuItem) -> [UUID] { s.representedObject as? [UUID] ?? [] }
    @objc private func renameClicked(_ s: NSMenuItem) { ids(s).first.map(beginRename) }
    @objc private func openClicked(_ s: NSMenuItem) { ids(s).first.map(ChatOps.openInNewWindow) }
    @objc private func copyClicked(_ s: NSMenuItem) { ChatOps.copy(ids(s)) }
    @objc private func copyConversationClicked(_ s: NSMenuItem) { ChatOps.copy(ids(s), work: false) }
    @objc private func readClicked(_ s: NSMenuItem) { Unread.shared.set(ids(s), unread: false, in: view.window) }
    @objc private func unreadClicked(_ s: NSMenuItem) { Unread.shared.set(ids(s), unread: true, in: view.window) }
    @objc private func pinClicked(_ s: NSMenuItem) { ChatOps.setPinned(ids(s), true, in: view.window) }
    @objc private func unpinClicked(_ s: NSMenuItem) { ChatOps.setPinned(ids(s), false, in: view.window) }
    @objc private func recoverClicked(_ s: NSMenuItem) { ChatUndo.recover(ids(s), in: view.window) }
    @objc private func deleteClicked(_ s: NSMenuItem) {
        if let w = view.window { ChatOps.delete(ids(s), in: w) }
    }

    // MARK: swipe actions

    /// The table's own row actions, as Messages has them: the trailing edge (a swipe right to left) deletes; the leading
    /// edge pins or unpins, in Recently Deleted recovers. A draft (no messages yet) there and a heading have none.
    func tableView(_ tableView: NSTableView, rowActionsForRow row: Int, edge: NSTableView.RowActionEdge) -> [NSTableViewRowAction] {
        guard row >= 0, row < rows.count, case .chat(let id) = rows[row], let c = Store.shared.chat(id), !c.messages.isEmpty || c.isDeleted,
              !Store.shared.isSession(id) else { return [] }
        if edge == .trailing {
            return [.delete(CopyWords.delete, in: table) { [weak self] in
                guard let self, let w = self.view.window, ChatOps.delete(id, in: w) else { return false }
                self.swipedAway = true
                self.reload()   // at once: AppKit holds the row until it is removed
                self.swipedAway = false
                return true
            }]
        }
        if c.isDeleted {
            return [.act("arrow.uturn.backward", Text.recover, .systemBlue, in: table) { [weak self] in ChatUndo.recover([id], in: self?.view.window) }]
        }
        return [.act(c.pinned ? "pin.slash.fill" : "pin.fill", c.pinned ? Text.unpin : Text.pin, NSTableViewRowAction.pinColor, in: table) { [weak self] in
            ChatOps.togglePin(id, in: self?.view.window)
        }]
    }

    // MARK: rename in place

    func beginRename(_ id: UUID) {
        if let other = renaming, other != id { view.window?.makeFirstResponder(table) }   // ends that one with what was typed
        if !rows.contains(.chat(id)) { clearSearch(); filter = .chats }
        guard let i = rows.firstIndex(of: .chat(id)) else { return }
        table.scrollRowToVisible(i)
        guard let v = table.view(atColumn: 0, row: i, makeIfNecessary: true) as? ChatRowView else { return }
        renaming = id
        v.beginEditing()
    }

    private func renameCommand(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        guard let v = control.superview as? ChatRowView, renaming == v.chatID else { return false }
        if sel == #selector(NSResponder.cancelOperation(_:)) {
            v.endEditing(commit: false)
            renaming = nil
            reload()
            view.window?.makeFirstResponder(table)
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let f = obj.object as? NSTextField, let v = f.superview as? ChatRowView, let id = renaming, v.chatID == id else { return }
        let name = f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        v.endEditing(commit: true)
        renaming = nil
        if !name.isEmpty, name != Store.shared.chat(id)?.listTitle { ChatUndo.rename(id, to: name, in: view.window) }
        // Not at once: the click that ended the name is still finding its row (a list that caught up under it opened another
        // chat), or this comes out of a reload that took the row away.
        scheduleReload()
    }
}

// MARK: rows

/// The chat rows' measures and the sidebar's default width, chosen from three drawn variants (the rows
/// had looked cramped and narrow beside Messages' 80 pt rows; Siri's 335 pt sidebar too wide) and derived, not guessed:
/// - Row pitch 84: a full-height window on a 1728 × 1085 screen (under the menu bar) leaves the list 1033 pt under
///   the toolbar; 12 rows take 1008 and the 13th shows its top 25 pt (30 %), clearly a next row to scroll to, never a
///   row cut by a few points that looks like a mistake. 80 would show 12 rows and 91 % of a 13th; 88 only 11. A
///   «Chats» heading (30) comes only with a Pinned or Drafts section above it, whose rows also count: with one draft,
///   11 chats + the draft are whole.
/// - Inside, Apple's 4-pt grid and its type scale: 16 above, the title in Headline (13 semibold, 16 pt line), 4, two
///   preview lines in Body (13, 2 × 16), 16 below (15 + the text system's extra point); the date in Callout (12). The
///   text 12 pt from the row's sides.
/// - Default width 300: measured on 21 real chat titles beside a time or «Yesterday», 16 show whole at 300 (about 25
///   characters) against 8 at 280 and 18 at 320; 300 is the knee. A 15 pt title would show 7 at 300, so the title stays
///   at Headline.
enum SidebarStyle {
    static let idealWidth: CGFloat = 300
    static let rowHeight: CGFloat = 84
    static let titleSize: CGFloat = 13
    static let previewSize: CGFloat = 13
    static let timeSize: CGFloat = 12
    static let side: CGFloat = 12
    static let gap: CGFloat = 4
    /// The unread dot: 9 pt across, Mail's own (its «unread» image is a 9 pt disc in a 16 pt square, measured
    /// 2026-12-12 from Mail.app's Assets.car); its centre this far from the cell's leading edge, which puts it in the
    /// middle of the gutter between the selection's rounded edge and the title: measured on a test copy (Feat1212
    /// shot, 2026-12-12) the selection starts 6 pt before the cell and the title's first stroke 12.5 pt into it, so the
    /// dot keeps 4.5 pt from the selection's edge and 5 pt from the title.
    static let dot: CGFloat = 9
    static let dotCenterX: CGFloat = 3

    /// The text system's own line height for a size (a frame a point short of two lines shows one).
    static func line(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> CGFloat {
        NSLayoutManager().defaultLineHeight(for: .systemFont(ofSize: size, weight: weight))
    }
    /// The title line and two preview lines, centred in the row (16 at these sizes).
    static var top: CGFloat {
        let content = line(titleSize, .semibold) + gap + (2 * line(previewSize)).rounded(.up) + 1
        return max(4, ((rowHeight - content) / 2).rounded())
    }
}

/// Title and time (or the status: «Running», «Waiting», «Paused till 15:01») on the first line, two lines of the last message below.
final class ChatRowView: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("ChatRow")
    static let height = SidebarStyle.rowHeight
    var chatID: UUID?
    let title = NSTextField(labelWithString: "")
    private let time = NSTextField(labelWithString: "")
    private let preview = NSTextField(wrappingLabelWithString: "")
    /// Unread: a dot in the accent colour in the leading gutter, level with the title, as Mail and Messages mark an
    /// unread conversation (Unread.swift).
    let dot = UnreadDot()
    private var oldTitle = ""

    init() {
        super.init(frame: .zero)
        identifier = Self.id
        let st = SidebarStyle.self
        title.font = .systemFont(ofSize: st.titleSize, weight: .semibold)
        title.lineBreakMode = .byTruncatingTail
        title.cell?.isScrollable = false
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        time.font = .systemFont(ofSize: st.timeSize)
        time.alignment = .right
        time.setContentCompressionResistancePriority(.required, for: .horizontal)
        time.setContentHuggingPriority(.required, for: .horizontal)
        preview.font = .systemFont(ofSize: st.previewSize)
        preview.maximumNumberOfLines = 2
        preview.lineBreakMode = .byWordWrapping
        preview.cell?.truncatesLastVisibleLine = true
        preview.isSelectable = false
        preview.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for v in [title, time, preview, dot] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        // Two lines always: a wrapping label in a layout without a preferred width keeps to one line otherwise.
        let previewHeight = preview.heightAnchor.constraint(equalToConstant: (2 * SidebarStyle.line(st.previewSize)).rounded(.up) + 1)
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: topAnchor, constant: st.top),
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: st.side),
            time.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 6),
            time.firstBaselineAnchor.constraint(equalTo: title.firstBaselineAnchor),
            time.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -st.side),
            preview.topAnchor.constraint(equalTo: title.bottomAnchor, constant: st.gap),
            preview.leadingAnchor.constraint(equalTo: leadingAnchor, constant: st.side),
            preview.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -st.side),
            previewHeight,
            dot.widthAnchor.constraint(equalToConstant: st.dot),
            dot.heightAnchor.constraint(equalToConstant: st.dot),
            dot.centerXAnchor.constraint(equalTo: leadingAnchor, constant: st.dotCenterX),
            dot.centerYAnchor.constraint(equalTo: title.centerYAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    /// `fresh`: the chat New Chat opened, still open and unsent: «New Chat» and nothing more, as Messages draws «New
    /// Message» while it is written; what the user types shows in the composer, the row stays still.
    /// A search's words and the line it found them in; the preview shows that line with the words in bold.
    private var found: (line: String, query: String)?

    func show(_ c: Chat, status: String?, searching: Bool, query: String = "", fresh: Bool = false, open: Bool = false) {
        if title.currentEditor() == nil {
            title.stringValue = fresh || c.listTitle.isEmpty ? Text.newChat : String(c.listTitle.prefix(300))
        }
        // A new chat left with text in it says «Draft» where a chat says when it last spoke, as Mail marks a draft.
        time.stringValue = (c.isDeleted ? KeepDeleted.current.left(c) ?? Self.when(c.updated) : nil) ?? status ?? (fresh ? "" : c.isDraftWithText ? Text.draft : (c.messages.isEmpty ? "" : Self.when(c.updated)))
        found = searching && !query.isEmpty ? c.snippet(query).map { ($0, query) } : nil
        // Words left unsent in a chat that is not open: «Draft: …» in place of the last answer, or they were forgotten there.
        let unsent = open || c.isDeleted || c.messages.isEmpty ? nil : c.unsent.map { Text.draft + ": " + $0 }
        preview.stringValue = fresh ? "" : (found?.line ?? unsent ?? Store.shared.preview(c))
        dot.isHidden = fresh || !c.isUnread
        setAccessibilityValue(c.isUnread ? Text.unread : nil)
        // VoiceOver reads a row as one thing, as Mail reads a message in its list: the title, when, what was said last;
        // the parts inside are not stops of their own.
        setAccessibilityElement(true)
        setAccessibilityRole(.cell)
        let said = found?.line ?? preview.stringValue
        setAccessibilityLabel([title.stringValue, time.stringValue, said]
            .filter { !$0.isEmpty }.joined(separator: ", "))
        for v in [title, time, preview] as [NSView] where v !== title || !title.isEditable { v.setAccessibilityElement(false) }
        recolor()
    }

    override var backgroundStyle: NSView.BackgroundStyle { didSet { recolor() } }

    private func recolor() {
        let selected = backgroundStyle == .emphasized
        title.textColor = selected ? .alternateSelectedControlTextColor : .labelColor
        time.textColor = selected ? .alternateSelectedControlTextColor.withAlphaComponent(0.85) : .secondaryLabelColor
        preview.textColor = selected ? .alternateSelectedControlTextColor.withAlphaComponent(0.85) : .secondaryLabelColor
        if let f = found, let font = preview.font {
            // The words in bold and in the label colour (Messages' and Mail's search results), the rest as the row has it.
            let a = NSMutableAttributedString(string: f.line, attributes: [.font: font, .foregroundColor: preview.textColor ?? .secondaryLabelColor])
            let bold = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
            let strong: NSColor = selected ? .alternateSelectedControlTextColor : .labelColor
            for r in SearchWords(f.query).ranges(in: f.line) {
                a.addAttributes([.font: bold, .foregroundColor: strong], range: NSRange(r, in: f.line))
            }
            preview.attributedStringValue = a
        }
        dot.selected = selected
    }

    func beginEditing() {
        oldTitle = title.stringValue
        title.isEditable = true
        title.isSelectable = true
        title.textColor = .labelColor
        title.setAccessibilityElement(true)
        title.setAccessibilityLabel(Text.rename)
        window?.makeFirstResponder(title)
        title.currentEditor()?.selectAll(nil)
    }

    func endEditing(commit: Bool) {
        if !commit { title.stringValue = oldTitle }
        title.isEditable = false
        title.isSelectable = false
        title.setAccessibilityElement(false)
        recolor()
    }

    /// As Messages: today the time, yesterday «Yesterday», this week the weekday, else the date.
    /// What the sidebar's widths are counted from (WindowGeometry.sidebarWidths): the title font's average character
    /// over a Russian and an English title (chats are titled in both), and the rest of a row: the source list's own insets
    /// (15 pt left, 16 right of the cell on macOS 27, measured 2026-12-09), the text's 12 from each side and 6 before
    /// the time, and the widest word the time can be (a weekday or «Yesterday»), so the widths hold in any language the
    /// dates come in.
    static func widthMetrics() -> (charWidth: CGFloat, chrome: CGFloat) {
        let font = NSFont.systemFont(ofSize: SidebarStyle.titleSize, weight: .semibold)
        let sample = "Ширина боковой панели и магниты Sidebar width and snap points"
        let charWidth = (sample as NSString).size(withAttributes: [.font: font]).width / CGFloat(sample.count)
        let timeFont = NSFont.systemFont(ofSize: SidebarStyle.timeSize)
        let words = [Text.yesterday] + ChatStatus.Words.all + (weekdayFormat.calendar ?? .current).standaloneWeekdaySymbols
        let time = words.map { ($0 as NSString).size(withAttributes: [.font: timeFont]).width }.max() ?? 0
        return (charWidth, 15 + 16 + 2 * SidebarStyle.side + 6 + time.rounded(.up))
    }

    static func when(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return timeFormat.string(from: d) }
        if cal.isDateInYesterday(d) { return Text.yesterday }
        if let days = cal.dateComponents([.day], from: cal.startOfDay(for: d), to: cal.startOfDay(for: Date())).day, days < 7 {
            return weekdayFormat.string(from: d)
        }
        return dateFormat.string(from: d)
    }
    private static var timeFormat: DateFormatter { formats.time }
    private static var weekdayFormat: DateFormatter { formats.weekday }
    private static var dateFormat: DateFormatter { formats.date }
    /// Made again when the person changes the time zone, the region or the 24-hour clock: a formatter keeps those it was made with.
    private static var formats = makeFormats()
    private static func makeFormats() -> (time: DateFormatter, weekday: DateFormatter, date: DateFormatter) {
        let t = DateFormatter(), w = DateFormatter(), d = DateFormatter()
        t.dateStyle = .none; t.timeStyle = .short
        w.setLocalizedDateFormatFromTemplate("EEEE")
        d.dateStyle = .short; d.timeStyle = .none
        return (t, w, d)
    }
    static func clockChanged() { NSTimeZone.resetSystemTimeZone(); formats = makeFormats() }
}

/// A section's heading in the list («Pinned», «Drafts», «Chats»), as Notes draws its «Pinned»: semibold, the secondary
/// colour (the bright white heading stood out over the chats), not selectable.
final class HeaderRowView: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("HeaderRow")
    static let height: CGFloat = 30
    let label = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        identifier = Self.id
        label.font = .systemFont(ofSize: 12, weight: .semibold)
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
        ])
    }
    required init?(coder: NSCoder) { fatalError("not used") }
}

/// The unread dot: a disc in the system accent colour, white on a selected row in a key window, as Mail draws its own
/// («unread» and «unread-selected» in Mail.app's Assets.car). Drawn, not an image, so the accent the person picked in
/// System Settings shows at once.
final class UnreadDot: NSView {
    var selected = false { didSet { if selected != oldValue { needsDisplay = true } } }
    private var token: NSObjectProtocol?

    override init(frame: NSRect) {
        super.init(frame: frame)
        // The accent changed in System Settings: drawn again in the new one.
        token = NotificationCenter.default.addObserver(forName: NSColor.systemColorsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.needsDisplay = true }
        }
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    isolated deinit { token.map(NotificationCenter.default.removeObserver) }

    override func draw(_ dirtyRect: NSRect) {
        (selected ? NSColor.alternateSelectedControlTextColor : NSColor.controlAccentColor).setFill()
        NSBezierPath(ovalIn: bounds).fill()
    }
}

/// A swipe's buttons, built as Apple Notes builds its own (read in its code and filmed 2026-12-23): the icon alone, its name
/// for VoiceOver.
extension NSTableViewRowAction {
    private static func icon(_ style: Style, _ symbol: String, _ name: String, _ handler: @escaping @MainActor () -> Void) -> NSTableViewRowAction {
        let a = NSTableViewRowAction(style: style, title: "") { _, _ in MainActor.assumeIsolated(handler) }
        a.image = NSImage(systemSymbolName: symbol, accessibilityDescription: name)
        return a
    }

    /// Destructive: AppKit's own red and its own way out for the row: it holds the row where the fingers left it until the app
    /// removes it, or closes it (`act` false: nothing was deleted, or a question comes first). Closed before the removal, the
    /// row sprang back and then faded.
    static func delete(_ name: String, in table: NSTableView, _ act: @escaping @MainActor () -> Bool) -> NSTableViewRowAction {
        icon(.destructive, "trash.fill", name) { [weak table] in if !act() { table?.rowActionsVisible = false } }
    }

    /// Any other: the row closes, and the list changes after it (`scheduleReload`, 0.1 s; Notes' own takes 67 ms): at the same
    /// moment the button would ride along with the row that moves away.
    static func act(_ symbol: String, _ name: String, _ color: NSColor, in table: NSTableView,
                    _ act: @escaping @MainActor () -> Void) -> NSTableViewRowAction {
        let a = icon(.regular, symbol, name) { [weak table] in table?.rowActionsVisible = false; act() }
        a.backgroundColor = color
        return a
    }

    /// Notes' pin, the same in light and dark. Not systemOrange: a sidebar draws its content vibrant, and there the system's
    /// orange turns yellow (243, 173, 65 on a dark one against 240, 151, 72).
    static let pinColor = NSColor(red: 1, green: 0.58, blue: 0, alpha: 1)
}
