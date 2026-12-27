// The chat side of a window: the transcript, the composer floating over its foot at the column's width (the transcript
// scrolls under the glass; a bottom safe-area inset keeps its last line clear of it, and the scroll view's automatic
// insets keep the toolbar's top inset with it). The live status («Working 0:42») is the transcript's own last line, as
// «typing…» in a messenger, and the context used is the window's subtitle (no readout under the
// composer; the main window's bar shows it under the chat's title). Files dropped anywhere on it become chips. The same pane serves the main window and a chat opened in a window of its own.
// A click on the live line lists what runs under the chat (its helpers, its background commands: HelperList).
import AppKit

@MainActor final class ChatPane: NSViewController, ChatObserver, NSMenuItemValidation {
    let transcript = TranscriptView(frame: .zero)
    let composer = Composer(frame: .zero)
    /// Hides what scrolls under the composer in the strip below it (BottomPocket).
    private let pocket = BottomPocket()
    /// Over the transcript's foot, above the composer, while the user reads back (JumpButton).
    let jump = JumpButton()
    /// The user's messages waiting for the running reply to end, right above the composer (FollowUp.swift).
    let queue = QueueStrip()
    /// The chat's title with its tokens and Claude's limits under it, for the window's bar (TitleBar.swift).
    let titleView = ChatTitleView(frame: .zero)
    private var helpersPopover: NSPopover?
    private var helpersToken: NSObjectProtocol?
    private(set) var controller: ChatController?
    var chatID: UUID? { controller?.id }

    private var lineupObserver: NSObjectProtocol?
    private var storeObserver: NSObjectProtocol?

    /// The transcript's own side margin, so the composer is exactly the column's width at every window width.
    static let gutter: CGFloat = TranscriptView.sideMargin

    override func loadView() {
        let v = DropView()
        v.onFiles = { [weak self] in
            self?.composer.addFiles($0)
        }
        v.target = { [weak self] in self?.chatID }
        v.accepts = { [weak self] in self?.reads != true }
        let late: ([String], UUID?) -> Void = { [weak self] paths, chat in
            guard let self, let chat, chat != self.chatID else { self?.composer.addFiles(paths); return }
            // Another chat was opened while the source wrote the file: it joins the draft it was dropped on. Through that
            // chat's controller, which owns the draft: written into the store alone, the file was gone as soon as the
            // chat was opened again and its controller saved the draft it still held.
            guard Store.shared.chat(chat) != nil else { return }
            let c = Chats.shared.controller(chat)
            var d = c.draft
            d.attachments += paths.filter { !d.attachments.contains($0) }
            c.draftEdited(d, by: nil)
            c.saveDraft(d)
        }
        v.onLateFiles = late
        composer.onChosenFiles = late
        view = v
        transcript.translatesAutoresizingMaskIntoConstraints = false
        pocket.translatesAutoresizingMaskIntoConstraints = false
        for s in [transcript, pocket, composer, queue, jump] as [NSView] { v.addSubview(s) }
        queue.isHidden = true
        queue.onRemove = { [weak self] qid in self?.removeQueued(qid) }
        queue.onEdit = { [weak self] qid in self?.editQueued(qid) }
        queue.canSendNow = { [weak self] in self?.controller?.canSendNow ?? true }
        queue.onSendNow = { [weak self] qid in self?.controller?.sendQueuedNow(qid) }
        composer.folder = { [weak self] in
            guard let c = self?.controller, let chat = c.chat else { return nil }
            return (chat.runFolder, !c.working)
        }
        composer.onFolder = { folder, chat in
            guard let chat, Store.shared.chat(chat) != nil else { return }
            Chats.shared.controller(chat).moveTo(folder: folder)
        }
        jump.target = self
        jump.action = #selector(jumpToBottom(_:))
        transcript.onAwayChange = { [weak self] away in self?.jump.show(away) }

        transcript.onQuote = { [weak self] q in
            self?.composer.insertQuote(q)
        }
        transcript.onPreview = { paths, i in QuickLook.shared.show(paths, at: i) }
        transcript.folder = { [weak self] in self?.controller?.chat?.runFolder ?? WorkingFolder.current }
        transcript.onStatusAction = { [weak self] index in self?.controller?.statusAction(index) }
        transcript.modelName = { Catalog.info($0, provider: .claude).name }
        transcript.onStatusLine = { [weak self] view, rect in self?.showHelpers(relativeTo: rect, of: view) }
        // An open «Started a helper» step says what the helper does now while it runs (Helpers.swift).
        transcript.helperNow = { [weak self] step in
            guard let id = self?.chatID else { return nil }
            return Helpers.shared.stepNow(step, in: id)
        }
        helpersToken = NotificationCenter.default.addObserver(forName: Helpers.changed, object: nil, queue: nil) { [weak self] n in
            let chat = n.userInfo?["chat"] as? UUID
            MainActor.assumeIsolated {
                guard let self, let id = self.chatID, chat == id else { return }
                self.transcript.refreshHelperSteps()
            }
        }
        // The user's message sent from anywhere in the chat takes the user to the end, as Messages and Telegram do, and the answer is
        // followed from there (sent while reading back, the view stayed where it was).
        composer.onSend = { [weak self] text, files, quote in
            guard let self, let c = self.controller else { return }
            c.send(text: text, attachments: files, quote: quote)
            self.transcript.scrollToEnd()
        }
        composer.onSendWithWords = { [weak self] in self?.transcript.scrollToEnd() }
        composer.onStop = { [weak self] in self?.controller?.stop() }
        composer.chatID = { [weak self] in self?.chatID }
        composer.onModel = { [weak self] in self?.controller?.setModel($0) }
        composer.onEffort = { [weak self] in self?.controller?.setEffort($0) }
        composer.onDraftChange = { [weak self] in self?.draftChanged() }
        // Settings ▸ Models changed which models the user sees or their order: the picker follows at once, in every window.
        lineupObserver = NotificationCenter.default.addObserver(forName: Catalog.lineupChanged, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.chatModelChanged() }
        }
        // A title written later (Rename, the model's title after the first answer) reaches the bar at once.
        storeObserver = NotificationCenter.default.addObserver(forName: Store.didChange, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateTitleView()
                self?.unreadChanged()
                self?.sessionChanged()
            }
        }

        let g = Self.gutter
        // The column's width wherever the pane has room for it; below the window's own resize priority, so a narrower
        // window takes the composer down with it instead of being held wide.
        let preferred = composer.widthAnchor.constraint(equalToConstant: TranscriptView.columnWidth)
        preferred.priority = .init(400)
        let widest = composer.widthAnchor.constraint(lessThanOrEqualToConstant: TranscriptView.columnWidth)
        columnWidths = [preferred, widest]
        NSLayoutConstraint.activate([
            transcript.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            transcript.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            transcript.topAnchor.constraint(equalTo: v.topAnchor),
            transcript.bottomAnchor.constraint(equalTo: v.bottomAnchor),
            composer.centerXAnchor.constraint(equalTo: v.centerXAnchor),
            widest,
            composer.widthAnchor.constraint(lessThanOrEqualTo: v.widthAnchor, constant: -2 * g),
            preferred,
            composer.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -Self.composerBottom),
            pocket.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            pocket.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            pocket.bottomAnchor.constraint(equalTo: v.bottomAnchor),
            pocket.heightAnchor.constraint(equalToConstant: Self.composerBottom + BottomPocket.fade),
            queue.leadingAnchor.constraint(equalTo: composer.leadingAnchor),
            queue.trailingAnchor.constraint(equalTo: composer.trailingAnchor),
            queue.bottomAnchor.constraint(equalTo: composer.topAnchor),
            jump.centerXAnchor.constraint(equalTo: composer.centerXAnchor),
            jump.bottomAnchor.constraint(equalTo: queue.topAnchor, constant: -JumpButton.gap),
        ])
        followZoom()
        zoomToken = NotificationCenter.default.addObserver(forName: TranscriptView.zoomDidChange, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.followZoom() }
        }
    }

    /// A dictation's words for a chat that is no longer in front, or (`sending`) with what stood in the field when Send was pressed:
    /// one message; what was typed since stays (Dictation.deliver).
    static func dictated(in chat: UUID, _ text: String, files: [String] = [], sending: ComposerDraft? = nil) {
        func said(_ d: ComposerDraft) -> ComposerDraft {
            var d = d
            if !text.isEmpty { d.text += (d.text.isEmpty || d.text.last?.isWhitespace == true ? "" : " ") + text }
            d.attachments += files.filter { !d.attachments.contains($0) }
            return d
        }
        let d = said(sending ?? ComposerDraft())
        guard !(d.text.isEmpty && d.attachments.isEmpty) else { return }
        guard Store.shared.chat(chat) != nil else { putBack(d, in: chat); return }
        let c = Chats.shared.controller(chat)
        guard sending != nil else {
            let all = said(c.draft)
            c.draftEdited(all, by: nil)
            c.saveDraft(all)
            return
        }
        // A file gone from the disk stops the message, as in the composer: it stays a draft.
        // Deleted meanwhile, a chat is not brought back by a Send pressed before.
        let gone = d.attachments.filter { !FarDisk.mayExist($0) }
        guard Store.shared.deleted[chat] == nil, gone.isEmpty else {
            putBack(d, in: chat)
            if !gone.isEmpty { (NSApp.delegate as? AppDelegate)?.main?.pane.composer.tellGone(gone) }
            return
        }
        let rest = c.draft
        // The draft's quotes stand in marks of the field's own; sent, they are Markdown.
        c.send(text: QuoteText.markdown(QuoteText.decode(d.text)).trimmingCharacters(in: .whitespacesAndNewlines), attachments: d.attachments, quote: d.quote)
        if !(rest.text.isEmpty && rest.attachments.isEmpty) { c.saveDraft(rest) }   // sending let the kept one go
    }

    /// Into a chat's field again, before anything typed since.
    static func putBack(_ d: ComposerDraft, in chat: UUID) {
        guard !(d.text.isEmpty && d.attachments.isEmpty) else { return }
        // A new chat with nothing in it is let go when it is left, or it was deleted: the words are not.
        guard Store.shared.chat(chat) != nil else {
            let last = Catalog.lastUsed
            let new = Store.shared.newDraft(model: last.model, effort: last.effort).id
            Store.shared.setDraft(new, ChatDraft(text: d.text, attachments: d.attachments, quote: d.quote))
            Dictation.shared.moved(from: chat, to: new)
            return
        }
        let c = Chats.shared.controller(chat)
        var all = c.draft
        all.text = [d.text, all.text].filter { !$0.isEmpty }.joined(separator: "\n\n")
        all.attachments = d.attachments + all.attachments.filter { !d.attachments.contains($0) }
        c.draftEdited(all, by: nil)
        c.saveDraft(all)
    }

    /// The composer a dictation started by STT's key goes to: the key window's, unless the keyboard is in another text (the
    /// search field, a chat's name) or a sheet is up; there STT pastes, as in any app.
    static var dictationField: DictationField? {
        guard NSApp.isActive, let w = NSApp.keyWindow, w.attachedSheet == nil, let root = w.contentViewController else { return nil }
        func pane(_ c: NSViewController) -> ChatPane? { c as? ChatPane ?? c.children.lazy.compactMap(pane).first }
        guard let p = pane(root), !p.composer.isHiddenOrHasHiddenAncestor else { return nil }
        if let t = w.firstResponder as? NSTextView, t !== p.composer.textView, t.isEditable { return nil }
        return p.composer
    }

    static var typingElsewhere: Bool {
        guard let t = NSApp.keyWindow?.firstResponder as? NSTextView, t.isEditable else { return false }
        return !(t is ComposerTextView)
    }

    /// The composer's width constraints that hold it to the reading column.
    private var columnWidths: [NSLayoutConstraint] = []
    private var zoomToken: NSObjectProtocol?
    isolated deinit {
        zoomToken.map(NotificationCenter.default.removeObserver)
        lineupObserver.map(NotificationCenter.default.removeObserver)
        storeObserver.map(NotificationCenter.default.removeObserver)
        helpersToken.map(NotificationCenter.default.removeObserver)
    }


    /// The composer keeps the reading column's width and the text's zoom (⌘+ / ⌘− / ⌘0), as the transcript does.
    private func followZoom() {
        for c in columnWidths where c.constant != TranscriptView.columnWidth { c.constant = TranscriptView.columnWidth }
        composer.setTextScale(TranscriptView.zoomPercents[TranscriptView.zoomStep])
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        // The text grows to a third of the pane, then scrolls.
        composer.maxTextHeight = max(48, (view.bounds.height / 3).rounded())
        // The last message ends a little above the composer's top, however tall the composer has grown.
        let foot = reads ? 0 : max(composer.frame.maxY, queue.isHidden ? 0 : queue.frame.maxY)
        let inset = (foot + 12).rounded()
        if transcript.additionalSafeAreaInsets.bottom != inset {
            transcript.additionalSafeAreaInsets = NSEdgeInsets(top: 0, left: 0, bottom: inset, right: 0)
        }
        // A chat chosen before the pane had its size is loaded now, so it opens at its end.
        if pendingLoad, view.bounds.width > 0, view.window != nil {
            pendingLoad = false
            loadTranscript()
        }
    }

    private var pendingLoad = false

    /// A session read here went on in its terminal: shown as it is now, the reader where they were.
    private func sessionChanged() {
        guard reads, !pendingLoad, let now = controller?.chat?.messages.count, now != sessionCount else { return }
        let place = transcript.place()
        if let id = controller?.id { places[id] = place }   // an older place would take a reader at the end back up
        loadTranscript()
        if let place { transcript.restore(place) }
    }
    private var sessionCount = 0

    private func loadTranscript() {
        guard let c = controller else { transcript.load([], notDelivered: []); return }
        sessionCount = c.chat?.messages.count ?? 0
        let snap = c.snapshot()
        transcript.load(snap.closed, notDelivered: c.notDelivered)
        if let s = snap.streaming {
            let m = c.chat?.messages.last
            transcript.beginAssistant(id: m?.id ?? UUID(), date: m?.date ?? Date())
            transcript.appendAssistant(s)
        }
        // Left scrolled up, it opens there whatever was answered since: the reader was reading, and the end is a click away
        // (the owner's word 2026-12-26, on both devices). Left at its end: at the beginning of the answer that came.
        if let p = places[c.id], transcript.restore(p) { return }
        if waits, !c.busy { transcript.showAnswerStart() }
    }

    /// The chat shown has an answer the user has not read: as it was when the pane took the chat, since showing it reads
    /// it, sometimes before the pane has its size and its text (`pendingLoad`).
    private var waits = false
    /// The answer ended in this pane while the user could not see it (another app over the window, another space, the
    /// window minimised): the text was followed to its end, and the user comes back to where it begins, as on opening the
    /// chat. A window in sight is left alone, even behind the active app: someone may be reading along in it.
    private func unreadChanged() {
        guard !pendingLoad else { return }   // the load still to come reads `waits`
        let now = controller?.chat?.isUnread ?? false
        guard now != waits else { return }
        waits = now
        // An offscreen test window is never in sight; its harnesses follow answers to the end.
        if now, !TestShot.offscreen, let w = view.window, !w.occlusionState.contains(.visible) { transcript.showAnswerStart() }
    }

    /// Each chat's reading place for this run of the app (TranscriptView.Place): taken when the pane leaves a chat,
    /// given back when it shows the chat again; a chat left at its end has none and opens at its end, or at the beginning
    /// of the answer that came meanwhile (`waits`).
    private var places: [UUID: TranscriptView.Place] = [:]

    /// The narrowest pane that shows the composer whole.
    static var minimumWidth: CGFloat { Composer.minimumWidth() + 2 * gutter }
    /// The composer's distance from the window's bottom edge.
    static let composerBottom: CGFloat = 14
    /// The lowest pane: a few lines of transcript over the fullest ordinary composer.
    static var minimumHeight: CGFloat { 120 + 12 + Composer.tallestChrome + composerBottom }

    // MARK: showing a chat

    /// The list behind the live line: what runs under the chat (HelperList), live; it closes when the list empties.
    private func showHelpers(relativeTo rect: NSRect, of view: NSView) {
        guard let id = chatID else { return }
        let source = HelperList(chat: id)
        guard !source.isEmpty else { return }
        let p = NSPopover()
        p.behavior = .transient
        p.animates = true
        let list = AgentListController(source: source)
        list.onEmpty = { [weak p] in p?.performClose(nil) }
        p.contentViewController = list
        helpersPopover = p
        p.show(relativeTo: rect, of: view, preferredEdge: view.isFlipped ? .minY : .maxY)
    }

    /// The live line's list, when it is open (tests).
    var helpersList: AgentListController? {
        helpersPopover?.isShown == true ? helpersPopover?.contentViewController as? AgentListController : nil
    }

    func show(_ id: UUID?) {
        Diag.mark("chat.show"); transcript.diagChat = id?.uuidString ?? ""
        guard controller?.id != id || id == nil else { return }
        // The list of what runs belongs to the chat it was opened on.
        helpersPopover?.close()
        helpersPopover = nil
        if let c = controller {
            draftTimer?.invalidate()
            c.saveDraft(composer.draft)
            places[c.id] = transcript.place()
            controller = nil
            c.detach(self)
        }
        guard let id, Store.shared.chat(id) != nil else {
            transcript.load([], notDelivered: [])
            // No chat behind the field: what stood there is in its own chat's draft, and Send here led nowhere.
            composer.draft = ComposerDraft()
            composer.isHidden = false
            transcript.quotes = true
            pocket.isHidden = false
            queue.show([])
            transcript.setStatus(nil, running: false)
            setTokens("")
            updateTitleView()
            return
        }
        let c = Chats.shared.controller(id)
        controller = c
        wasBusy = false
        waits = c.chat?.isUnread ?? false
        c.attach(self)
        if view.window != nil, view.bounds.width > 0 { loadTranscript() } else { pendingLoad = true }
        composer.isHidden = reads
        transcript.quotes = !reads
        pocket.isHidden = reads
        view.needsLayout = true
        composer.draft = c.draft
        chatQueueChanged()
        chatModelChanged()
        chatStatusChanged()
        composer.dictationChanged()   // a recording goes on in the chat now shown
        updateTitleView()
        // Opened where the user sees it: read (Unread.swift).
        Unread.shared.readShown()
    }

    func focusComposer() { if !reads { composer.focus() } }

    /// A session a search found (PastSessions.swift): what was said in it, to be read and copied. It is not a chat of Ambo's, so
    /// there is nowhere to write.
    private var reads: Bool { chatID.map(Store.shared.isSession) ?? false }

    // MARK: the unsent text

    private var draftTimer: Timer?
    /// Set while another pane's edit is put into this composer, so it is not sent back.
    private var applyingSharedDraft = false

    func chatDraftChanged(_ d: ComposerDraft) {
        let now = composer.draft
        guard now.text != d.text || now.attachments != d.attachments else { return }
        applyingSharedDraft = true
        composer.draft = d
        applyingSharedDraft = false
        // The other pane saves it; a timer of this pane's own would write the same text again.
        draftTimer?.invalidate()
        draftTimer = nil
    }

    /// Typing keeps the chat's draft a second after the last key (a new chat with text then shows in the list as a
    /// draft and survives a quit or a crash).
    private func draftChanged() {
        guard !applyingSharedDraft else { return }
        controller?.draftEdited(composer.draft, by: self)
        draftTimer?.invalidate()
        let t = Timer(timeInterval: 1, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.saveDraftNow() } }
        RunLoop.main.add(t, forMode: .common)
        draftTimer = t
    }

    /// Before a quit, or when the pane moves to another chat.
    func saveDraftNow() {
        draftTimer?.invalidate()
        draftTimer = nil
        controller?.saveDraft(composer.draft)
    }

    // MARK: ChatObserver

    func chatQueueChanged() {
        queue.show(controller?.queued ?? [])
        view.needsLayout = true
    }

    /// The × on a queued message: gone at once, and one step of the window's Edit ▸ Undo, as a chip's × is: the words
    /// were typed by hand and nothing else keeps them.
    private func removeQueued(_ qid: UUID) {
        guard let c = controller, let i = c.queued.firstIndex(where: { $0.id == qid }), let q = c.unqueue(qid) else { return }
        ChatUndo.breakTyping(in: view.window)
        Self.registerQueueStep(view.window?.undoManager, chat: c.id, q, at: i, removed: true)
    }

    /// `removed`: the message is off the queue, so the step puts it back; performing a step registers the other one (redo).
    private static func registerQueueStep(_ um: UndoManager?, chat: UUID, _ q: QueuedMessage, at i: Int, removed: Bool) {
        guard let um else { return }
        um.registerUndo(withTarget: ChatUndo.shared) { _ in
            MainActor.assumeIsolated {
                guard let c = Chats.shared.existing(chat) else { return }
                if removed { c.requeue(q, at: i) } else { c.unqueue(q.id) }
                registerQueueStep(um, chat: chat, q, at: i, removed: !removed)
            }
        }
        um.setActionName("Remove Message")   // beside the chips' «Remove Attachment»
    }

    /// A queued message clicked: off the queue and into the composer to edit, after whatever is typed there.
    private func editQueued(_ qid: UUID) {
        guard let q = controller?.unqueue(qid) else { return }
        var d = composer.draft
        let typed = d.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = (q.quote.map { QuoteText.encode([.quote(QuoteText.clean($0))]) } ?? "") + q.text
        d.text = typed.isEmpty ? text : d.text + "\n\n" + text
        d.attachments += q.attachments.filter { !d.attachments.contains($0) }
        composer.draft = d
        composer.focus()
        draftChanged()
        // At once, not a second later: off the queue, its words stood nowhere on the disk until then.
        saveDraftNow()
    }

    func chatAppendedUser(_ m: Message) { transcript.append(user: m) }
    func chatBeganAssistant(_ m: Message) { transcript.beginAssistant(id: m.id, date: m.date) }
    func chatAppendedMark(_ m: Message) { transcript.append(mark: m) }
    func chatAppendedAssistant(_ delta: String) { transcript.appendAssistant(delta) }
    func chatEndedAssistant() { transcript.endAssistant() }
    func chatAppendedWork(_ m: Message) { transcript.appendWork(m) }
    func chatUpdatedWork(_ m: Message) { transcript.updateWork(m) }
    func chatRemovedWork(_ id: UUID) { transcript.removeWork(id) }
    func chatEndedTurn(worked: Double?) { transcript.endTurn(worked: worked) }

    func chatStatusChanged() {
        guard let c = controller else { return }
        if wasBusy, !c.busy, view.window?.isKeyWindow == true, NSWorkspace.shared.isVoiceOverEnabled {
            let said = c.lastError ?? c.chat.map { PlainText.from(markdown: Commands.answer($0), limit: 300) } ?? ""
            if !said.isEmpty { NSAccessibility.post(element: view.window as Any, notification: .announcementRequested,
                                 userInfo: [.announcement: said, .priority: NSAccessibilityPriorityLevel.medium.rawValue]) }
        }
        wasBusy = c.busy
        composer.setBusy(c.busy)
        transcript.setStatus(c.statusLine, running: c.busy)
        transcript.setNotDelivered(c.notDelivered)
        setTokens([c.folderLine, c.tokensLine].filter { !$0.isEmpty }.joined(separator: " · "))
    }

    private var wasBusy = false

    /// The chat's tokens under its title in the bar; empty when there is no chat or no count.
    private func setTokens(_ tokens: String) {
        titleView.set(tokens: tokens)
    }

    private func updateTitleView() {
        titleView.set(title: controller?.chat?.listTitle ?? "")
        if let c = controller?.chat { titleView.set(provider: c.provider, modelName: Catalog.model(c.model)?.name) }
    }

    func chatModelChanged() {
        if let c = controller, let chat = c.chat { composer.configure(chat: chat, oneProvider: !c.canSwitchProvider) }
        updateTitleView()
    }

    // MARK: menu actions (Chat, View, Find)

    @objc func attachFile(_ sender: Any?) { composer.attach() }
    @objc func jumpToBottom(_ sender: Any?) { transcript.scrollToEnd() }
    @objc func sendMessage(_ sender: Any?) { composer.send() }
    @objc func stopChat(_ sender: Any?) { controller?.stop() }
    @objc func makeTextBigger(_ sender: Any?) { transcript.zoomIn() }
    @objc func makeTextSmaller(_ sender: Any?) { transcript.zoomOut() }
    @objc func makeTextNormalSize(_ sender: Any?) { transcript.zoomReset() }
    @objc func toggleShowWork(_ sender: Any?) { TranscriptView.toggleShowWork() }
    @objc func copyChat(_ sender: Any?) { if let ids = several(sender) { ChatOps.copy(ids, work: true) } else { copyMarkdown(work: true) } }
    @objc func copyChatWithoutWork(_ sender: Any?) { if let ids = several(sender) { ChatOps.copy(ids, work: false) } else { copyMarkdown(work: false) } }

    /// The chats selected in the window's list (the sidebar's, given by the window).
    var selection: (() -> [UUID])?

    /// The menu bar's command with several chats selected in the list acts on them, as the list's own menu does and as
    /// Mail's menus do on selected messages. The bar's «…» menu is the open chat's and always means that one.
    private func several(_ sender: Any?) -> [UUID]? {
        guard let item = sender as? NSMenuItem, item.menu?.supermenu === NSApp.mainMenu, let ids = selection?(), ids.count > 1 else { return nil }
        return ids
    }
    private func sent(_ ids: [UUID]) -> [Chat] { ids.compactMap { Store.shared.chat($0) }.filter { !$0.messages.isEmpty } }
    /// What may be pinned or marked: a search's selection may hold chats in Recently Deleted and sessions beside the list's own.
    private func listed(_ ids: [UUID]) -> [Chat] { ids.compactMap { Store.shared.chats[$0] }.filter { !$0.messages.isEmpty } }
    private func allDeleted(_ ids: [UUID]) -> Bool { !ids.isEmpty && ids.allSatisfy { Store.shared.deleted[$0] != nil } }

    /// The chat as Markdown on the clipboard (ChatMarkdown.swift), as plain text: what another model or an editor reads.
    private func copyMarkdown(work: Bool) {
        guard let c = controller?.chat else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(ChatMarkdown.markdown(c, work: work), forType: .string)
    }
    @objc func toggleReadChat(_ sender: Any?) {
        if let ids = several(sender) {
            let chats = listed(ids)
            Unread.shared.set(chats.map(\.id), unread: !chats.contains(where: \.isUnread), in: view.window)
            return
        }
        if let id = chatID, let c = Store.shared.chat(id) { Unread.shared.set([id], unread: !c.isUnread, in: view.window) }
    }
    @objc func togglePinChat(_ sender: Any?) {
        if let ids = several(sender) {
            let chats = listed(ids)
            ChatOps.setPinned(chats.map(\.id), chats.contains { !$0.pinned }, in: view.window)
            return
        }
        if let id = chatID { ChatOps.togglePin(id, in: view.window) }
    }
    @objc func recoverChat(_ sender: Any?) { ChatUndo.recover(several(sender) ?? chatID.map { [$0] } ?? [], in: view.window) }
    @objc func deleteChat(_ sender: Any?) {
        if let ids = several(sender), let w = view.window { ChatOps.delete(ids, in: w); return }
        if let id = chatID, let w = view.window { ChatOps.delete(id, in: w) }
    }

    /// Find… anywhere in the window finds in the transcript (its text view's own find bar).
    @objc func performFindPanelAction(_ sender: Any?) {
        guard let t = Self.textView(in: transcript) else { return }
        view.window?.makeFirstResponder(t)
        t.performFindPanelAction(sender)
    }

    private static func textView(in v: NSView) -> NSTextView? {
        if let t = v as? NSTextView { return t }
        for s in v.subviews { if let t = textView(in: s) { return t } }
        return nil
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let chat = controller?.chat
        let saved = chat.map { !$0.messages.isEmpty } ?? false
        // A chat in Recently Deleted is read, copied, recovered or deleted for good; nothing else is done to it there.
        let deleted = allDeleted(several(item) ?? chatID.map { [$0] } ?? [])
        // Of several, the ones it is about: a session is only read, and Delete means one thing in the list and another in Recently Deleted.
        let ids = several(item) ?? chatID.map { [$0] } ?? [], reads = !ids.isEmpty && ids.allSatisfy(Store.shared.isSession)
        let mixed = Set(ids.map { Store.shared.isSession($0) ? 2 : Store.shared.deleted[$0] != nil ? 1 : 0 }).count > 1
        switch item.action {
        case #selector(recoverChat(_:)):
            item.isHidden = !deleted
            return deleted
        case #selector(toggleReadChat(_:)) where deleted || reads, #selector(togglePinChat(_:)) where deleted || reads: return false
        case #selector(deleteChat(_:)) where reads || mixed, #selector(attachFile(_:)) where self.reads: return false
        case #selector(deleteChat(_:)): item.title = deleted ? Menus.erase : Menus.delete
        default: break
        }
        if let ids = several(item) {
            let chats = sent(ids), listed = listed(ids)
            switch item.action {
            case #selector(copyChat(_:)), #selector(copyChatWithoutWork(_:)): return !chats.isEmpty
            case #selector(toggleReadChat(_:)): item.title = Unread.menuTitle(anyUnread: listed.contains(where: \.isUnread)); return !listed.isEmpty
            case #selector(togglePinChat(_:)): item.title = Menus.pinTitle(!listed.contains { !$0.pinned }); return !listed.isEmpty
            default: break
            }
        }
        switch item.action {
        case #selector(sendMessage(_:)):
            // The menu looks in the main window too when Settings or a sheet has the keyboard: a draft must not go from there,
            // nor from the search field, a chat's name or Find.
            return !self.reads && !composer.isHidden && view.window?.isKeyWindow == true && !Self.typingElsewhere && composer.canSend
        case #selector(stopChat(_:)): return controller?.working ?? false
        case #selector(toggleShowWork(_:)):
            item.title = Menus.showWorkTitle(open: TranscriptView.anyWorkOpen)
            return true
        case #selector(copyChat(_:)), #selector(copyChatWithoutWork(_:)):
            return saved
        case #selector(toggleReadChat(_:)):
            item.title = Unread.menuTitle(anyUnread: chat?.isUnread ?? false)
            return saved
        case #selector(togglePinChat(_:)):
            item.title = Menus.pinTitle(chat?.pinned ?? false)
            return saved
        case #selector(deleteChat(_:)):
            // ⌘⌫ in a text field deletes to the line's start: there the menu item steps aside.
            // (Only the menu bar's item has that key; the bar's «…» menu deletes wherever the focus is.)
            if !item.keyEquivalent.isEmpty, let t = view.window?.firstResponder as? NSTextView, t.isEditable { return false }
            return chat != nil
        case #selector(performFindPanelAction(_:)):
            return Self.textView(in: transcript) != nil
        default: return true
        }
    }
}

/// The jump-to-bottom button, as Messages, Telegram, ChatGPT and Claude have one over the feed: shown only while the user has
/// scrolled back from the end, centred over the composer, a round Liquid Glass button of the system's own (bezel style
/// .glass, a circle) with a down arrow; a click glides to the end, and the feed follows new text from there. New text
/// that comes while the user reads back never moves the user (TranscriptView keeps following the bottom only while the user is there).
/// It fades in and out (at once with Reduce Motion), takes no room and no click while hidden.
final class JumpButton: NSButton {
    static let gap: CGFloat = 10
    static let side: CGFloat = 36
    private static let name = "Scroll to Bottom"

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side))
        translatesAutoresizingMaskIntoConstraints = false
        bezelStyle = .glass
        borderShape = .circle
        controlSize = .large
        title = ""
        image = NSImage(systemSymbolName: "arrow.down", accessibilityDescription: Self.name)?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .semibold))
        imagePosition = .imageOnly
        contentTintColor = .secondaryLabelColor
        toolTip = Self.name
        setAccessibilityLabel(Self.name)
        widthAnchor.constraint(equalToConstant: Self.side).isActive = true
        heightAnchor.constraint(equalToConstant: Self.side).isActive = true
        alphaValue = 0
        isHidden = true
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    private(set) var shown = false

    func show(_ on: Bool) {
        guard on != shown else { return }
        shown = on
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || window == nil {
            alphaValue = on ? 1 : 0
            isHidden = !on
            return
        }
        if on { isHidden = false }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.2
            animator().alphaValue = on ? 1 : 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.shown else { return }
                self.isHidden = true
            }
        })
    }
}

/// Takes files and images dropped anywhere on the pane (the composer's text takes only text).
final class DropView: NSView {
    var onFiles: (([String]) -> Void)?
    /// The chat a drop lands on, and what a source writes only later (a promised file) with the chat it was dropped on.
    var target: (() -> UUID?)?
    var onLateFiles: (([String], UUID?) -> Void)?
    /// A read-only session takes nothing, and its pointer says so.
    var accepts: () -> Bool = { true }
    private static let promises = NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
    private let queue = OperationQueue()
    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL, .png, .tiff] + Self.promises)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        accepts() && sender.draggingPasteboard.availableType(from: [.fileURL, .png, .tiff] + Self.promises) != nil ? .copy : []
    }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        Diag.mark("drop")
        guard accepts() else { return false }
        let pb = sender.draggingPasteboard
        // A file not written yet, only promised (an attachment out of Mail, a photo out of Photos): the source writes it into
        // a folder of its own among the pasted files. A real file on the pasteboard goes first.
        if pb.availableType(from: [.fileURL]) == nil,
           let promised = pb.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver], !promised.isEmpty {
            let dir = Intake.dir.appendingPathComponent(UUID().uuidString, isDirectory: true)
            guard (try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)) != nil else {
                Intake.tellUnsaved(in: window)
                return false
            }
            let chat = target?()
            for r in promised {
                r.receivePromisedFiles(atDestination: dir, options: [:], operationQueue: queue) { [weak self] url, error in
                    let came = error == nil
                    DispatchQueue.main.async { MainActor.assumeIsolated {
                        if came, let path = Intake.adopt(url) { self?.onLateFiles?([path], chat) } else { Intake.tellUnsaved(in: self?.window) }
                    } }
                }
            }
            return true
        }
        switch Intake.read(pb, textAllowed: false) {
        case .files(let paths): onFiles?(paths); return true
        case .unsaved: Intake.tellUnsaved(in: window); return false
        case .text, .none: return false
        }
    }
}

/// The transcript runs to the window's foot and the composer floats 14 pt above it, so what scrolled under the composer
/// showed in the strip below it (a white picture's edge with «@@» under the composer).
/// This strip is painted in the transcript's background and fades up into the composer's lower rounded part, so
/// content passes under the glass and ends there, as under the bar at the top. It takes no clicks or scrolls.
final class BottomPocket: NSView {
    /// How far above the composer's bottom edge the fade reaches: its corner radius, where its sides curve in.
    static let fade: CGFloat = Composer.cornerRadius
    private let gradient = CAGradientLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(gradient)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override var wantsUpdateLayer: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateLayer() {
        var color = NSColor.textBackgroundColor.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance { color = NSColor.textBackgroundColor.cgColor }
        let solid = ChatPane.composerBottom / max(1, bounds.height)
        gradient.colors = [color, color, color.copy(alpha: 0) ?? color]
        gradient.locations = [0, NSNumber(value: Double(solid)), 1]
        gradient.startPoint = CGPoint(x: 0.5, y: 0)   // a layer-backed view's layer is unflipped: y 0 is the bottom
        gradient.endPoint = CGPoint(x: 0.5, y: 1)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = bounds
        CATransaction.commit()
        needsDisplay = true
    }
}
