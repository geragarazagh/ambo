// The main window, as Messages and Notes on macOS 27: a Liquid Glass sidebar with the chat list, the chat beside it,
// and a toolbar of the sidebar button and the list's filter (Messages' filter; Sidebar.swift, ChatFilter), New Chat right of the divider and the chat search at the far end
// (Notes' place for it; the field shrinks to a magnifying glass when the window is narrow). Showing or hiding the
// sidebar never moves or resizes the window while the window has room for both. Its size and place are kept by AppKit
// across launches; the first time it opens at the settled 1080×740 (wider if the ideal sidebar beside the whole chat needs
// it), cut to the screen (WindowGeometry).
import AppKit

private enum Text {
    static let newChat = "New Chat"
    static let search = "Search"
    static let filter = "Filter"   // Mail's and Messages' name for the button
    static let eraseTitle = "Are you sure you want to permanently delete “%@”?"
    static let eraseNote = "Its session is deleted from this Mac too. You can’t undo this action."
    static let erasesNote = "Their sessions are deleted from this Mac too. You can’t undo this action."
    static let workingTitle = "“%@” is still working. Are you sure you want to delete it?"
    static let workingMany = "%d of these chats are still working. Are you sure you want to delete them all?"
    static let workingOneOfMany = "One of these chats is still working. Are you sure you want to delete them all?"
    static let workingNote = "The work stops. You can go on from Recently Deleted."
    static let eraseManyTitle = "Are you sure you want to permanently delete these %d chats?"
    static let delete = "Delete"
    static let cancel = "Cancel"
}

extension NSToolbarItem.Identifier {
    static let newChat = NSToolbarItem.Identifier("newChat")
    static let searchChats = NSToolbarItem.Identifier("searchChats")
    static let filterChats = NSToolbarItem.Identifier("filterChats")
}

@MainActor final class MainWindowController: QuickLookWindowController, NSWindowDelegate, NSToolbarDelegate, NSMenuItemValidation {
    /// The chat's menu commands (Stop, Pin, Delete, Attach…) act on the open chat wherever the keyboard is: with the chat
    /// list or the search field in focus the pane is not in the responder chain, and they were all grey.
    override func supplementalTarget(forAction action: Selector, sender: Any?) -> Any? {
        pane.responds(to: action) ? pane : super.supplementalTarget(forAction: action, sender: sender)
    }

    let split = SidebarSplitController()
    let sidebar = SidebarController()
    let pane = ChatPane()
    private let sidebarItem: NSSplitViewItem
    private let fieldEditor = PlainFieldEditor.make()
    private var paneMinimum = NSSize(width: 400, height: 300)
    private var searchItem: NSSearchToolbarItem?
    private var filterItem: NSMenuToolbarItem?
    static let autosave = "Ambo Main Window"
    private var tokens: [NSObjectProtocol] = []

    init() {
        sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        let w = AppWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        super.init(window: w)

        sidebarItem.minimumThickness = split.widths.min
        sidebarItem.maximumThickness = split.widths.max
        sidebarItem.canCollapse = true
        sidebarItem.collapseBehavior = .preferResizingSiblingsWithFixedSplitView
        let main = NSSplitViewItem(viewController: pane)
        split.addSplitViewItem(sidebarItem)
        split.addSplitViewItem(main)
        Self.carrySplitAutosave()
        split.splitView.autosaveName = "Ambo Sidebar"

        // Frame set after the content: a split view controller clamps the window to its minimum otherwise.
        w.contentViewController = split
        w.delegate = self
        w.isReleasedWhenClosed = false
        w.isRestorable = false
        w.tabbingMode = .disallowed
        // The bar shows the chat's title through the pane's title view (with its tokens and the limits under it).
        w.titleVisibility = .hidden
        w.collectionBehavior = [.fullScreenPrimary]
        let tb = NSToolbar(identifier: "Ambo Main")
        tb.delegate = self
        tb.displayMode = .iconOnly
        // One fixed set (a deliberate choice): no Customize Toolbar…, and no Icon and Text /
        // Icon Only / Text Only on a right-click (on by default for apps linked on macOS 15 and later).
        tb.allowsUserCustomization = false
        tb.allowsDisplayModeCustomization = false
        w.toolbar = tb
        w.toolbarStyle = .unified

        paneMinimum = NSSize(width: WindowGeometry.paneMinimumWidth(column: TranscriptView.baseColumnWidth,
                                                                    margin: TranscriptView.sideMargin, pane: ChatPane.minimumWidth),
                             height: ChatPane.minimumHeight)
        main.minimumThickness = paneMinimum.width
        applyMinimum()
        if !w.setFrameUsingName(Self.autosave) {
            let v = (w.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let width = WindowGeometry.firstWidth(pane: paneMinimum.width, divider: split.splitView.dividerThickness, widths: split.widths)
            w.setFrame(WindowGeometry.firstFrame(visible: v, minimum: w.minSize, width: width), display: false)
            split.splitView.setPosition(split.widths.ideal, ofDividerAt: 0)
        }
        w.setFrameAutosaveName(Self.autosave)
        fitSidebar()

        sidebar.onSelect = { [weak self] id, byKeyboard in
            // A closed window holds no chat, and its list moving on must not load one or bring it back.
            guard let self, self.pane.chatID != nil || self.window?.isVisible == true else { return }
            self.show(id)
            // Not when the list moved on by itself (the open chat deleted from elsewhere): what is being typed would
            // go to the neighbour.
            if !byKeyboard, NSApp.currentEvent.map({ [.leftMouseDown, .leftMouseUp, .keyDown].contains($0.type) }) ?? false { self.pane.focusComposer() }
            // A chat found by a search opens where the words are, once its transcript is laid out.
            let q = self.sidebar.activeQuery
            if !q.isEmpty {
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated { _ = self?.pane.transcript.reveal(q, in: Store.shared.chat(id)?.hit(q)?.message) }
                }
            }
        }
        sidebar.onEmpty = { [weak self] in if let self, self.pane.chatID != nil { self.newChat(nil) } }
        // Chats selected in a hidden list are out of sight: a command then means the open chat alone.
        pane.selection = { [weak self] in self.map { $0.sidebarShown ? $0.sidebar.selectedChats : [] } ?? [] }
        // The open chat came back from Recently Deleted (written to, recovered here, on the phone or by ambo-cli): the list goes with it.
        tokens.append(NotificationCenter.default.addObserver(forName: Chats.recovered, object: nil, queue: nil) { [weak self] n in
            let id = n.userInfo?["id"] as? UUID
            MainActor.assumeIsolated { if let id, self?.pane.chatID == id { self?.sidebar.select(id) } }
        })
        sidebar.onFilterChange = { [weak self] f in self?.drawFilter(f) }
        sidebar.onSearchStart = { [weak self] in
            guard let self, self.sidebarItem.isCollapsed else { return }
            self.sidebarItem.animator().isCollapsed = false
        }
        tokens.append(NotificationCenter.default.addObserver(forName: Store.didChange, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateTitle() }
        })
        // The sidebar shown or hidden changes what the window's smallest size is.
        tokens.append(NotificationCenter.default.addObserver(forName: NSSplitView.didResizeSubviewsNotification,
                                                             object: split.splitView, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyMinimum() }
        })
        _ = sidebar.view
        sidebar.reload()
        let last = UserDefaults.standard.string(forKey: "lastChat").flatMap(UUID.init(uuidString:))
        let first = last.flatMap { Store.shared.chats[$0] }.map(\.id) ?? firstChat()
        if let first { show(first); sidebar.select(first) } else { beginNewChat() }
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    isolated deinit {
        tokens.forEach(NotificationCenter.default.removeObserver)
    }

    private func firstChat() -> UUID? {
        for r in sidebar.rows { if case .chat(let id) = r { return id } }
        return nil
    }

    func show(_ id: UUID) {
        pane.show(id)
        UserDefaults.standard.set(id.uuidString, forKey: "lastChat")
        updateTitle()
    }

    /// The window's title is the chat's (listed in the Window menu; in the bar only with the chat's tokens under it).
    private func updateTitle() {
        let t = pane.chatID.flatMap { Store.shared.chat($0) }.map { $0.listTitle.isEmpty ? Text.newChat : String($0.listTitle.prefix(300)) } ?? Text.newChat
        if window?.title != TestBuild.mark(t) { window?.title = TestBuild.mark(t) }
    }

    /// ambo-cli open: the window shown on that chat, as a click in the list (a search that hides it is cleared).
    func open(_ id: UUID) {
        sidebar.clearSearch()
        if !(window?.isVisible ?? false) { showWindow(nil) }
        window?.makeKeyAndOrderFront(nil)
        show(id)
        sidebar.select(id)
        pane.focusComposer()
    }

    /// View > Hide Sidebar / Show Sidebar.
    var sidebarShown: Bool { !sidebarItem.isCollapsed }
    func setSidebar(shown: Bool) {
        guard sidebarShown != shown else { return }
        sidebarItem.animator().isCollapsed = !shown
    }

    /// Until 2026-12-19 the split had a third pane (a terminal): its saved frame goes, so the sidebar's width the person left
    /// is kept (AppKit takes a saved list only when it fits the panes).
    private static func carrySplitAutosave() {
        // nosemgrep (the name of a settings key, not a secret)
        let key = "NSSplitView Subview Frames Ambo Sidebar"
        guard let frames = UserDefaults.standard.stringArray(forKey: key), frames.count == 3 else { return }
        // nosemgrep (a setting of the app, not sensitive data)
        UserDefaults.standard.set(Array(frames.prefix(2)), forKey: key)
    }

    // MARK: size

    /// The whole reading column at 100 % (and the sidebar beside it when shown) always fits: the window never gets
    /// narrower than the chat.
    private func applyMinimum() {
        guard let w = window else { return }
        let v = (w.screen ?? NSScreen.main)?.visibleFrame.size ?? NSSize(width: 1440, height: 900)
        let m = WindowGeometry.minimum(paneWidth: paneMinimum.width, paneHeight: paneMinimum.height,
                                       sidebar: sidebarItem.isCollapsed ? nil : split.widths.min, divider: split.splitView.dividerThickness, visible: v)
        if w.minSize != m { w.minSize = m }
    }

    /// The sidebar never wider than the window leaves beside the narrowest whole chat, so showing it again never grows
    /// the window (AppKit grows it otherwise).
    /// A double click on the divider puts the sidebar back at AppKit's preferred share of the window (0.15 unless set:
    /// 259 pt in a 1728 pt window), so that share is kept at the ideal width for this window.
    private func fitSidebar() {
        guard let w = window else { return }
        sidebarItem.maximumThickness = WindowGeometry.sidebarMaximum(window: w.frame.width, pane: paneMinimum.width,
                                                                     divider: split.splitView.dividerThickness, widths: split.widths)
        if w.frame.width > 0 { sidebarItem.preferredThicknessFraction = min(1, split.widths.ideal / w.frame.width) }
    }

    func windowDidResize(_ notification: Notification) { fitSidebar() }
    func windowDidChangeScreen(_ notification: Notification) { applyMinimum() }
    func windowWillReturnFieldEditor(_ sender: NSWindow, to client: Any?) -> Any? { fieldEditor }

    func windowWillClose(_ notification: Notification) {
        if let id = pane.chatID { UserDefaults.standard.set(id.uuidString, forKey: "lastChat") }
        Dictation.shared.closing(pane.composer)
        pane.show(nil)
    }

    /// Shown again after ⌘W (the Dock icon, File > New Chat): the chat it had.
    func reopen() {
        if pane.chatID == nil {
            let last = UserDefaults.standard.string(forKey: "lastChat").flatMap(UUID.init(uuidString:))
            if let id = last.flatMap({ Store.shared.chats[$0]?.id }) ?? firstChat() { show(id); sidebar.select(id) } else { newChat(nil) }
        }
        showWindow(nil)
        pane.focusComposer()
        // A first launch started in the background by the command line had no window to ask over.
        if Welcome.due, let w = window { Welcome.show(over: w) }
    }

    // MARK: toolbar

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .flexibleSpace, .filterChats, .sidebarTrackingSeparator, .newChat, .chatTitle, .flexibleSpace, .chatOptions, .searchChats]
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) }
    func toolbarImmovableItemIdentifiers(_ toolbar: NSToolbar) -> Set<NSToolbarItem.Identifier> {
        [.toggleSidebar, .sidebarTrackingSeparator]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        if id == .searchChats {
            // The list's own field, placed here: the sidebar keeps what a search means (titles and message text).
            let it = NSSearchToolbarItem(itemIdentifier: id)
            it.searchField = sidebar.search
            it.label = Text.search
            it.toolTip = Text.search
            searchItem = it
            return it
        }
        if id == .chatTitle { return ChatTitleView.item(pane.titleView) }
        if id == .filterChats {
            let it = NSMenuToolbarItem(itemIdentifier: id)
            it.label = Text.filter
            it.toolTip = Text.filter
            it.showsIndicator = false
            let menu = NSMenu()
            for f in ChatFilter.allCases {
                let m = NSMenuItem(title: f.title, action: #selector(chooseFilter(_:)), keyEquivalent: "")
                m.target = self
                m.representedObject = f.rawValue
                menu.addItem(m)
            }
            it.menu = menu
            filterItem = it
            drawFilter(sidebar.filter)
            return it
        }
        if id == .chatOptions { return ChatOptions.item(pane) }
        guard id == .newChat else { return nil }
        let it = NSToolbarItem(itemIdentifier: id)
        it.label = Text.newChat
        it.toolTip = Text.newChat
        it.image = NSImage(systemSymbolName: "square.and.pencil", accessibilityDescription: Text.newChat)
        it.isBordered = true
        // Before the chat's title and its tokens, right of the divider.
        it.isNavigational = true
        it.target = self
        it.action = #selector(newChat(_:))
        return it
    }

    /// The filter's button as Mail draws its own: the outlined symbol on the chats, filled in the accent colour over
    /// Recently Deleted, so the other list is never taken for the chats; the menu's check on the list shown.
    private func drawFilter(_ f: ChatFilter) {
        guard let it = filterItem else { return }
        let on = f != .chats
        var image = NSImage(systemSymbolName: on ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle",
                            accessibilityDescription: Text.filter)
        if on { image = image?.withSymbolConfiguration(.init(paletteColors: [.white, .controlAccentColor])) }
        it.image = image
        for m in it.menu.items { m.state = (m.representedObject as? String) == f.rawValue ? .on : .off }
    }

    @objc private func chooseFilter(_ sender: NSMenuItem) {
        guard let f = (sender.representedObject as? String).flatMap(ChatFilter.init(rawValue:)) else { return }
        show(list: f)
    }

    func show(list f: ChatFilter) {
        sidebar.clearSearch()
        sidebar.filter = f
    }

    /// View ▸ Recently Deleted: there, and back to the chats.
    @objc func toggleRecentlyDeleted(_ sender: Any?) {
        if sidebarItem.isCollapsed { sidebarItem.animator().isCollapsed = false }
        show(list: sidebar.filter == .deleted ? .chats : .deleted)
    }

    // MARK: commands

    /// A new chat, at the top of the list as «New Chat» until its first message (Sidebar.swift). The open chat already a
    /// new one with nothing typed keeps the place; one with text becomes a draft and another new chat opens (tasks for later are often dictated into new chats).
    @objc func newChat(_ sender: Any?) {
        if !(window?.isVisible ?? false) { showWindow(nil) }
        beginNewChat()
    }

    /// New Chat's work without showing the window (the window's first chat when there is none, at launch).
    private func beginNewChat() {
        if let id = pane.chatID, Store.shared.isDraft(id), ChatDraft(text: pane.composer.draft.text, attachments: pane.composer.draft.attachments).isEmpty {
            pane.focusComposer()
            return
        }
        sidebar.clearSearch()
        pane.saveDraftNow()
        let kept = Store.shared.chats.values.filter(\.isDraftWithText)
        if kept.count >= Store.maxDrafts, let oldest = kept.min(by: { $0.created < $1.created }) {
            sidebar.select(oldest.id)
            show(oldest.id)
            pane.focusComposer()
            return
        }
        let last = Catalog.lastUsed
        let c = Store.shared.newDraft(model: last.model, effort: last.effort)
        sidebar.showFresh(c.id)
        show(c.id)
        pane.focusComposer()
    }

    /// Edit > Find > Search Chats (⌥⌘F, Notes' and Mail's key for their list search; ⌘F stays the find bar over the
    /// open chat): the toolbar's field, opened if the window has folded it to a button.
    @objc func searchChats(_ sender: Any?) {
        if sidebarItem.isCollapsed { sidebarItem.animator().isCollapsed = false }
        searchItem?.beginSearchInteraction()
    }

    /// Window ▸ Go to Previous / Next Chat (⌃⇧⇥, ⌃⇥): the chat above or below in the list, as Messages steps through
    /// its conversations; the focus stays where it was (the composer, or the list).
    @objc func selectPreviousChat(_ sender: Any?) { sidebar.step(by: -1) }
    @objc func selectNextChat(_ sender: Any?) { sidebar.step(by: 1) }

    @objc func openChatInNewWindow(_ sender: Any?) { if let id = pane.chatID { ChatOps.openInNewWindow(id) } }

    @objc func renameChat(_ sender: Any?) {
        guard let id = pane.chatID else { return }
        if sidebarItem.isCollapsed { sidebarItem.isCollapsed = false }
        sidebar.beginRename(id)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        var saved = pane.chatID.flatMap { Store.shared.chats[$0] }.map { !$0.messages.isEmpty } ?? false
        // Several chats selected: these two are for one, as Mail and Finder grey theirs.
        if item.menu?.supermenu === NSApp.mainMenu, sidebarShown, sidebar.selectedChats.count > 1 { saved = false }
        switch item.action {
        case #selector(openChatInNewWindow(_:)): return saved
        case #selector(renameChat(_:)): return saved
        case #selector(toggleRecentlyDeleted(_:)): item.state = sidebar.filter == .deleted ? .on : .off; return true
        case #selector(selectPreviousChat(_:)): return sidebar.neighbour(-1) != nil
        case #selector(selectNextChat(_:)): return sidebar.neighbour(1) != nil
        default: return true
        }
    }
}

/// The split of the main window, with the sidebar's widths counted in title characters (WindowGeometry.sidebarWidths)
/// and the one magnet at the ideal width. NSSplitViewController leaves this delegate method unimplemented (its bounds
/// are the items' thicknesses, kept by constraints), so there is no super to call: NSSplitView asks it during a drag
/// and the constraints still hold the bounds and the fold.
@MainActor final class SidebarSplitController: NSSplitViewController {
    let widths: WindowGeometry.SidebarWidths = {
        let m = ChatRowView.widthMetrics()
        let counted = WindowGeometry.sidebarWidths(charWidth: m.charWidth, chrome: m.chrome)
        // The default width is the rows' own (SidebarStyle: 300, where most chat titles read whole); the narrowest
        // and the widest move with it.
        return WindowGeometry.sidebarWidths(counted, ideal: SidebarStyle.idealWidth)
    }()

    override func splitView(_ splitView: NSSplitView, constrainSplitPosition proposedPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        guard dividerIndex == 0, let side = splitViewItems.first, !side.isCollapsed else { return proposedPosition }
        return WindowGeometry.sidebarSnap(proposedPosition, widths: widths, maximum: side.maximumThickness)
    }
}

/// What a chat's menu items do, from the menu bar or a row's context menu (one chat, or every chat selected in the
/// list).
@MainActor enum ChatOps {
    /// Each change is one step of Edit ▸ Undo in the window it was made in (ChatUndo.swift).
    static func setPinned(_ ids: [UUID], _ pinned: Bool, in window: NSWindow?) {
        ChatUndo.change(ids, name: ChatUndo.pinName(pinned, count: ids.count), in: window) { $0.pinned = pinned }
    }

    /// Copy Chat with Steps for one or several: each chat whole, with its work (thinking, every step with input and output),
    /// under its title, in the order given (the order they were selected in; one copy, everything
    /// expanded). `work: false` is Copy Chat: the user's messages and the final answers (ChatMarkdown.swift).
    static func copy(_ ids: [UUID], work: Bool = true) {
        let parts = ids.compactMap { Store.shared.chat($0) }.map { c -> String in
            var c = c
            if c.title.isEmpty { c.title = c.listTitle.isEmpty ? Text.newChat : c.listTitle }
            return ChatMarkdown.markdown(c, work: work)
        }
        guard !parts.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(parts.joined(separator: "\n"), forType: .string)
    }

    /// Delete, for one chat or several. Into Recently Deleted at once, since it can be taken back; only work that would be cut
    /// is asked about. In Recently Deleted: for good, after a question.
    /// True when they went at once; false when a question stands first or there was nothing to delete.
    @discardableResult static func delete(_ ids: [UUID], in window: NSWindow) -> Bool {
        var chats = ids.compactMap { Store.shared.isSession($0) ? nil : Store.shared.chat($0) }
        guard let one = chats.first else { return false }
        // A search's rows may be of both lists: what the question would say holds for one kind, the first one's.
        chats = chats.filter { $0.isDeleted == one.isDeleted }
        let ids = chats.map(\.id)
        let name = one.listTitle.isEmpty ? Text.newChat : one.listTitle
        let shown = name.count > 60 ? name.prefix(60).trimmingCharacters(in: .whitespaces) + "…" : name
        if one.isDeleted {
            ask(chats.count == 1 ? String(format: Text.eraseTitle, shown) : String(format: Text.eraseManyTitle, chats.count),
                chats.count == 1 ? Text.eraseNote : Text.erasesNote, in: window) {
                    // Brought back meanwhile (the phone, ambo-cli), a chat is not what was asked about.
                    ids.filter { Store.shared.deleted[$0] != nil }.forEach(Chats.shared.erase)
                }
            return false
        }
        let working = ids.filter(Chats.shared.isWorking).count
        guard working > 0 else { ChatUndo.delete(ids, in: window); return true }
        ask(chats.count == 1 ? String(format: Text.workingTitle, shown) : working == 1 ? Text.workingOneOfMany : String(format: Text.workingMany, working),
            Text.workingNote, in: window) { [weak window] in ChatUndo.delete(ids, in: window) }
        return false
    }

    @discardableResult static func delete(_ id: UUID, in window: NSWindow) -> Bool { delete([id], in: window) }

    static func ask(_ title: String, _ note: String, in window: NSWindow, _ yes: @escaping @MainActor () -> Void) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = note
        a.addButton(withTitle: Text.delete).hasDestructiveAction = true
        a.addButton(withTitle: Text.cancel)
        a.beginSheetModal(for: window) { r in
            MainActor.assumeIsolated { if r == .alertFirstButtonReturn { yes() } }
        }
    }

    static func togglePin(_ id: UUID, in window: NSWindow?) {
        guard let c = Store.shared.chat(id) else { return }
        setPinned([id], !c.pinned, in: window)
    }

    static func openInNewWindow(_ id: UUID) { (NSApp.delegate as? AppDelegate)?.openStandalone(id) }
}
