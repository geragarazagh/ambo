// The chat list, as the Mac's sidebar has it: Pinned, then the rest, newest first, each row the title, the last
// message and its time (or what the chat is doing now). Two lists, as on the Mac (Sources/Sidebar.swift): the chats, and
// Recently Deleted under «…», where a row shows the days it has left. A long press gives
// the Mac's row menu (Rename, the two copies, Pin, Delete), a swipe pins (from the left) or deletes (from the right, at once; a
// question only when the chat works); in Recently Deleted they recover and delete for good, the latter after a question. Rename, pin,
// delete and recover are undone by shake, three fingers or ⌘Z. Search in the bottom bar with the compose button
// beside it, as Mail, Notes and Messages have them on iOS 26: the whole text of every chat, searched on the Mac.
import SwiftUI

struct ChatList: View {
    private enum Text {
        static let notConnected = "Not Connected"
        static let connecting = "Connecting…"
        // nosemgrep (interface text, not a secret)
        static let pinned = "Pinned"
        static let chats = "Chats"
        static let unread = "Unread"
        static let newChat = "New Chat"
        static let noChats = "No Chats"
        static let more = "More"
        static let delete = "Delete"
        static let deleteOne = "Delete Chat"
        static let workingNote = "This chat’s work isn’t finished. It stops; you can go on from Recently Deleted."
        static let eraseNote = "This chat will be permanently deleted. This action cannot be undone."
        static let eraseAll = "Delete All", eraseAllTitle = "Delete All Chats"
        static let eraseAllNote = "All chats in Recently Deleted will be permanently deleted. This action cannot be undone."
        static let recentlyDeleted = "Recently Deleted"
        static let noDeleted = "No Recently Deleted Chats"
        static let draft = "Draft"
        static let yesterday = "Yesterday"
        static let search = "Search", sessions = "Sessions"
        static let forget = "Forget “%@”…"
        static let thisMac = "This Mac"
        static let forgetTitle = "Forget This Mac?"
        static let forgetNote = "This device sees its chats again only after a new pairing. Nothing on the Mac changes."
        static let forgetIt = "Forget"
        static let privacy = "Privacy Policy"
        static let lookingFor = "Looking for “%@”"
        static let notReached = "Ambo must be open on the Mac, and both devices on the same network. If iOS asked about devices on your local network, allow it in Settings > Apps > Ambo."
        static let renameChat = "Rename Chat"
        static let rename = "Rename"
        static let cancel = "Cancel"
        static let name = "Name"
    }

    /// The list stands beside the chat (iPad), not under it (iPhone, a narrow iPad window).
    let beside: Bool
    @Environment(AmboModel.self) private var model
    @Environment(\.undoManager) private var undo
    @State private var query = ""
    @FocusState private var searching: Bool
    @State private var renaming: UUID?
    @State private var newName = ""
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorSchemeContrast) private var contrast
    /// The time and the last words. SwiftUI's secondary grey stays as pale as it was under Increase Contrast.
    private var grey: AnyShapeStyle { contrast == .increased ? AnyShapeStyle(.primary.opacity(0.8)) : AnyShapeStyle(.secondary) }
    /// The unread dot: 10 pt and 6 pt down at the default size, level with the headline's first line.
    @ScaledMetric(relativeTo: .headline) private var dot: CGFloat = 10
    @ScaledMetric(relativeTo: .headline) private var dotDrop: CGFloat = 6

    @State private var forgetting = false
    /// The chat whose Delete was chosen on the long press.
    @State private var dooming: UUID?
    /// The chat in Recently Deleted to go for good, and the question about all of them.
    @State private var erasing: UUID?
    @State private var erasingAll = false

    private var q: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        @Bindable var model = model
        List(selection: $model.selection) { content }
        // Messages' list: rows the screen's width, no card around them.
        .listStyle(.plain)
        .background(UndoAnchor().frame(width: 0, height: 0))
        // The iPad's selected row in the system's accent; set on the list alone, so the column's chrome (outside
        // it) keeps the label colour.
        .tint(Color.systemAccent)
        .overlay {
            if model.phase != .live, model.chats.isEmpty {
                // A first pairing that does not get through stood on a blank list, with no word of what to look at.
                ContentUnavailableView(String(format: Text.lookingFor, model.macName.isEmpty ? Text.thisMac : model.macName),
                                       systemImage: "laptopcomputer.and.iphone", description: SwiftUI.Text(Text.notReached))
            } else if !q.isEmpty, model.hitsQuery != q, model.phase != .live {
                ContentUnavailableView(Text.notConnected, systemImage: "wifi.slash")
            } else if q.isEmpty, model.showsDeleted {
                if model.deleted.isEmpty {
                    if model.phase == .live { ContentUnavailableView(Text.noDeleted, systemImage: "trash") }
                    else { ContentUnavailableView(Text.notConnected, systemImage: "wifi.slash") }
                }
            } else if q.isEmpty, model.chats.isEmpty, model.phase == .live {
                ContentUnavailableView(Text.noChats, systemImage: "bubble.left.and.bubble.right")
            } else if !q.isEmpty, model.hitsQuery == q, model.hits.isEmpty {
                ContentUnavailableView.search(text: q)
            }
        }
        .searchable(text: $query, prompt: Text.search)
        .searchFocused($searching)
        .onChange(of: model.finds) { _, _ in
            if !beside { model.selection = nil }
            searching = true
        }
        .onChange(of: query) { _, new in model.search(new) }
        .onChange(of: model.showsDeleted) { _, _ in query = "" }
        .onChange(of: model.selection) { _, new in if new == .new { model.showsDeleted = false } }   // a new chat stands among the chats
        .navigationTitle(model.showsDeleted ? Text.recentlyDeleted : Text.chats)
        .navigationBarTitleDisplayMode(.large)
        .navigationSubtitle(subtitle)
        .toolbar { bar }
        .alert(Text.deleteOne, isPresented: Binding(get: { dooming != nil }, set: { if !$0 { dooming = nil } })) {
            Button(Text.delete, role: .destructive) { if let id = dooming { model.delete(id, undo: undo) }; dooming = nil }
            Button(Text.cancel, role: .cancel) { dooming = nil }
        } message: { SwiftUI.Text(Text.workingNote) }
        .alert(Text.deleteOne, isPresented: Binding(get: { erasing != nil }, set: { if !$0 { erasing = nil } })) {
            Button(Text.delete, role: .destructive) { if let id = erasing { model.erase([id]) }; erasing = nil }
            Button(Text.cancel, role: .cancel) { erasing = nil }
        } message: { SwiftUI.Text(Text.eraseNote) }
        .alert(Text.eraseAllTitle, isPresented: $erasingAll) {
            Button(Text.delete, role: .destructive) { model.erase(model.deleted.map(\.id)) }
            Button(Text.cancel, role: .cancel) {}
        } message: { SwiftUI.Text(Text.eraseAllNote) }
        .alert(Text.forgetTitle, isPresented: $forgetting) {
            Button(Text.forgetIt, role: .destructive) { model.forgetMac() }
            Button(Text.cancel, role: .cancel) {}
        } message: { SwiftUI.Text(Text.forgetNote) }
        // Forum reports (Apple Developer Forums 828655) of bottom-bar items gone after a rotation in a split
        // view: the bar is asked for explicitly.
        .toolbar(beside ? .hidden : .visible, for: .bottomBar)
        .safeAreaInset(edge: .bottom) {
            // The notices the composer shows, here too: on the list a refusal or «Not connected» was said to nobody.
            VStack(spacing: 6) {
            if model.selection == nil, model.dictation.recording { RecordingBar(voice: model.dictation) }
            if model.selection == nil, let n = model.notice {
                SwiftUI.Text(n).font(.footnote).multilineTextAlignment(.center)
                    .padding(.horizontal, 16).padding(.vertical, 9)
                    .glassEffect(.regular, in: Capsule())
                    .padding(.bottom, 6)
                    .accessibilityIdentifier("listNotice")
            }
            }
        }
        .alert(Text.renameChat, isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField(Text.name, text: $newName)
                .writingToolsBehavior(.disabled)
                .accessibilityIdentifier("renameField")
            Button(Text.cancel, role: .cancel) { renaming = nil }
            Button(Text.rename) {
                if let id = renaming { model.rename(id, to: newName, undo: undo) }
                renaming = nil
            }
            .keyboardShortcut(.defaultAction)
        }
    }

    @ViewBuilder private var content: some View {
        if let why = model.refusal {
            SwiftUI.Text([why, model.otherVersion ? nil : RootView.Text.howToPair].compactMap { $0 }.joined(separator: "\n\n"))
                .font(.footnote).foregroundStyle(grey)
                .selectionDisabled()
                .accessibilityIdentifier("listRefusal")
        }
        if q.isEmpty { sections } else { results(q) }
    }

    @ToolbarContentBuilder private var bar: some ToolbarContent {
        if model.showsDeleted {
            ToolbarItem(placement: .topBarLeading) {
                Button(Text.chats, systemImage: "chevron.backward") { model.showsDeleted = false }
                    .tint(.primary)
                    .accessibilityIdentifier("backToChats")
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            moreMenu.tint(.primary)
        }
        // Mail's, Notes' and Messages' bar on iOS 26: the search field, then compose at the bottom right.
        // With the list beside the chat (iPad) compose stands at the head of the chat's side (RootView) and the field over the list, as there.
        if !beside {
            DefaultToolbarItem(kind: .search, placement: .bottomBar)
            ToolbarSpacer(.fixed, placement: .bottomBar)
            ToolbarItem(placement: .bottomBar) { NewChatButton() }
        }
    }

    private var moreMenu: some View {
        Menu {
            if model.showsDeleted {
                Button(Text.eraseAll, systemImage: "trash", role: .destructive) { erasingAll = true }
                    .disabled(model.deleted.isEmpty)
            } else {
                Button(Text.recentlyDeleted, systemImage: "trash") { model.showsDeleted = true }
            }
            // The app has no settings of its own (they are the Mac's): the pairing and the policy stand here.
            Section {
                Button(String(format: Text.forget, model.macName.isEmpty ? Text.thisMac : model.macName), systemImage: "laptopcomputer.slash", role: .destructive) { forgetting = true }
                Link(destination: URL(string: "https://geragaraza.com/apps/ambo/privacy/")!) { Label(Text.privacy, systemImage: "hand.raised") }
            }
        } label: {
            Label(Text.more, systemImage: "ellipsis")
        }
        .accessibilityIdentifier("more")
    }

    @ViewBuilder private var sections: some View {
        let pinned = model.chats.filter(\.pinned)
        let rest = model.chats.filter { !$0.pinned }
        if model.showsDeleted {
            if !model.deleted.isEmpty {
                // Messages' note over its Recently Deleted, centred and quiet.
                Section {
                    ForEach(model.deleted) { row($0) }
                } header: {
                    SwiftUI.Text(model.keepNote)
                        .font(.subheadline)
                        .foregroundStyle(grey)
                        .textCase(nil)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .accessibilityIdentifier("keepNote")
                }
            }
        } else if !pinned.isEmpty {
            Section(Text.pinned) { ForEach(pinned) { row($0) } }
            Section(Text.chats) { ForEach(rest) { row($0) } }
        } else {
            Section { ForEach(rest) { row($0) } }
        }
    }

    @ViewBuilder private func results(_ q: String) -> some View {
        if model.hitsQuery == q {
            // Under their headings when there is more than the list's own chats, as on the Mac.
            let chats = model.hits.filter { $0.place == nil }, deleted = model.hits.filter { $0.place == "deleted" }, sessions = model.hits.filter { $0.place == "session" }
            if deleted.isEmpty, sessions.isEmpty { hits(chats, q) } else {
                if !chats.isEmpty { Section(Text.chats) { hits(chats, q) } }
                if !deleted.isEmpty { Section(Text.recentlyDeleted) { hits(deleted, q) } }
                if !sessions.isEmpty { Section(Text.sessions) { hits(sessions, q) } }
            }
        }
    }

    private func hits(_ hits: [RemoteHit], _ q: String) -> some View {
            ForEach(hits) { hit in
                VStack(alignment: .leading, spacing: 3) {
                    // Laid out as the list's own rows are at the accessibility sizes.
                    let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
                    layout {
                        SwiftUI.Text(Self.marked(hit.title, q))
                            .font(.headline)
                            .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                        if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
                        SwiftUI.Text(Self.when(hit.updated))
                            .font(.subheadline)
                            .foregroundStyle(grey)
                            .lineLimit(1)
                    }
                    SwiftUI.Text(Self.marked(hit.snippet, q))
                        .font(.subheadline)
                        .foregroundStyle(grey)
                        .lineLimit(2)
                }
                .padding(.vertical, 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .modifier(TapAgain(on: beside && model.selection == .chat(hit.id)) { model.showAgain(hit) })
                .tag(Route.chat(hit.id))
                .accessibilityIdentifier("hit-\(hit.title)")
            }
    }

    private var subtitle: String {
        switch model.phase {
        case .live: model.macName
        case .connecting: model.unreached || model.refusal != nil ? Text.notConnected : Text.connecting
        case .idle: Text.notConnected
        }
    }

    private func row(_ c: RemoteChat) -> some View {
        let title = c.title.isEmpty ? Text.newChat : c.title
        // Words left unsent here in a chat that is not open: «Draft: …» in place of the last answer, as on the Mac.
        let unsent = c.deleted == nil && model.selection != .chat(c.id) ? model.drafts[.chat(c.id)].flatMap(\.line) : nil
        let preview = unsent.map { Text.draft + ": " + $0 } ?? c.preview
        // What it does now, or «Draft», stands where the time stands (the Mac's sidebar, Mail's way).
        let when = c.deleted.map { $0.isEmpty ? Self.when(c.updated) : $0 } ?? (c.status ?? (c.draft ? Text.draft : Self.when(c.updated)))
        return VStack(alignment: .leading, spacing: 3) {
            // At the accessibility text sizes the time goes under the title and the title may wrap, as Messages and
            // Mail lay out their rows there; side by side each cut the other to «Route… 1:30…» (SE, AX5).
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
            layout {
                SwiftUI.Text(title)
                    .font(.headline)
                    .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
                SwiftUI.Text(when)
                    .font(.subheadline)
                    .foregroundStyle(grey)
                    .lineLimit(1)
            }
            SwiftUI.Text(preview)
                .font(.subheadline)
                .foregroundStyle(grey)
                .lineLimit(2)
        }
        .padding(.vertical, 2)
        // Mail's unread dot on iOS: a disc in the accent colour in the row's leading margin, level with the first
        // line (the title); the Mac draws its own in the sidebar (Unread.swift). Size and drop scale with the title's
        // text style, so the dot stays level with it at every text size, its right edge 6 pt before the text.
        .overlay(alignment: .topLeading) {
            if c.unread == true {
                // Grows with the text only up to 12 pt: the row's leading margin stays about 20 pt at every size, and
                // a larger dot spilled past the list's rounded edge (SE, largest size). Kept level with the
                // title's first line by the half of what was cut.
                let d = min(dot, 12)
                Circle()
                    .fill(Color.systemAccent)
                    .frame(width: d, height: d)
                    .offset(x: -(d + 6), y: dotDrop + (dot - d) / 2)
            }
        }
        // VoiceOver reads a row as one element, as Mail's list and the Mac's sidebar do (Sidebar.swift): the title,
        // the time or what it does, the last words; Unread as its value. Four stops per row before.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([title, when, preview].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityValue(c.unread == true ? Text.unread : "")
        .tag(Route.chat(c.id))
        .accessibilityIdentifier("chat-\(c.title)")
        // The menu's icons in label colour, as in Mail and Notes (the list's accent is for the iPad's selected row).
        .tint(.primary)
        // A draft (no message yet) has none of these, as on the Mac.
        .contextMenu {
            if !c.draft {
                ChatActions(chat: c, onRename: { startRename(c) }, onDelete: { delete(c) }, onErase: { erasing = c.id })
            }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            // Pin alone: reading marks itself, and the mark by hand is on the long press (his word 2026-12-19).
            if c.deleted != nil {
                Button(ChatActions.Text.recover, systemImage: "arrow.uturn.backward") { model.recover(c.id, undo: undo) }
                    .tint(.blue)
            } else if !c.draft {
                Button(c.pinned ? ChatActions.Text.unpin : ChatActions.Text.pin,
                       systemImage: c.pinned ? "pin.slash.fill" : "pin.fill") {
                    model.setPinned(c.id, !c.pinned, undo: undo)
                }
                .tint(.orange)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            if c.deleted != nil || !c.draft {
                // The destructive role only where the row goes at once: before a question it would fly off and come back.
                Button(ChatActions.Text.delete, systemImage: "trash.fill", role: c.deleted != nil || works(c) ? nil : .destructive) {
                    if c.deleted != nil { erasing = c.id } else { delete(c) }
                }
                .tint(.red)
            }
        }
    }

    /// At work now, or paused till a limit's reset with its continue armed: Delete ends both.
    private func works(_ c: RemoteChat) -> Bool { c.status != nil }
    private func delete(_ c: RemoteChat) { if works(c) { dooming = c.id } else { model.delete(c.id, undo: undo) } }

    private func startRename(_ c: RemoteChat) {
        newName = c.title
        renaming = c.id
    }

    /// The searched words in the label colour, the rest as the row has it (Mail's search results).
    static func marked(_ s: String, _ q: String) -> AttributedString {
        var a = AttributedString(s)
        for r in SearchWords(q).ranges(in: s) {
            guard let r = Range(r, in: a) else { continue }
            a[r].foregroundColor = .primary
            a[r].inlinePresentationIntent = .stronglyEmphasized
        }
        return a
    }

    /// As Messages dates a row: the time today, «Yesterday», the weekday within a week, else the date.
    static func when(_ d: Date, now: Date = Date()) -> String {
        // Not known (the list kept from before, the Mac out of reach): nothing, not «1/1/1».
        if d == .distantPast { return "" }
        let cal = Calendar.current
        if cal.isDateInToday(d) { return d.formatted(date: .omitted, time: .shortened) }
        if cal.isDateInYesterday(d) { return Text.yesterday }
        if let days = cal.dateComponents([.day], from: cal.startOfDay(for: d), to: cal.startOfDay(for: now)).day, (0..<7).contains(days) {   // a date ahead (another clock) is no weekday
            return d.formatted(.dateTime.weekday(.wide))
        }
        return d.formatted(date: .numeric, time: .omitted)
    }
}

/// A tap on a row that is chosen already. Only there: on a row still to be chosen the gesture took the tap from the list.
private struct TapAgain: ViewModifier {
    let on: Bool
    let action: () -> Void
    @ViewBuilder func body(content: Content) -> some View {
        if on { content.onTapGesture(perform: action) } else { content }
    }
}

/// A chat's actions, the same in the list's long press and the chat's title menu (everything in
/// the title menu is also on the long press): Rename, the two copies, Pin.
struct ChatActions: View {
    enum Text {
        static let rename = "Rename"
        // The Mac's words (ChatOptions.swift).
        static let copyWithSteps = "Copy Chat with Steps"
        static let copyChat = "Copy Chat"
        static let copy = "Copy"
        // nosemgrep (interface text, not a secret)
        static let pin = "Pin"
        // nosemgrep (interface text, not a secret)
        static let unpin = "Unpin"
        static let delete = "Delete", recover = "Recover"
        static let unread = "Unread", read = "Read"
        static let markUnread = "Mark as Unread", markRead = "Mark as Read"
    }

    let chat: RemoteChat
    /// The list renames in an alert; the chat's own screen has RenameButton (the title becomes editable) instead.
    var onRename: (() -> Void)?
    /// The list alone offers Delete.
    var onDelete: (() -> Void)?
    /// Delete for good, offered for a chat in Recently Deleted; the caller asks first.
    var onErase: (() -> Void)?
    /// The title menu's shape: under the model, effort and Usage the plain list ran past the screen (seen on an iPhone:
    /// Pin half visible, the rest only after scrolling inside the menu), so the copies go into one
    /// «Copy» submenu and Unread and Pin into a row, as Mail's menus put their first actions.
    var compact = false
    @Environment(AmboModel.self) private var model
    @Environment(\.undoManager) private var undo

    var body: some View {
        // The icons in label colour, as in Mail and Notes. iOS 26.0 takes a menu's tint from the List (the system
        // accent, for the iPad's selected row), not from the row's own .tint(.primary); 27.2 takes the row's. Set here,
        // on the menu's own content, both draw them alike (blue icons seen on an SE-size iPhone, iOS 26.0).
        Group { items }.tint(.primary)
    }

    @ViewBuilder private var items: some View {
        if chat.deleted != nil { deletedItems } else if compact { compactItems } else { listItems }
    }

    /// In Recently Deleted: read, copied, brought back or deleted for good.
    @ViewBuilder private var deletedItems: some View {
        Section { Button(Text.recover, systemImage: "arrow.uturn.backward") { model.recover(chat.id, undo: undo) } }
        Section {
            Button(Text.copyChat, systemImage: "text.bubble") { model.copy(chat.id, work: false) }
            Button(Text.copyWithSteps, systemImage: "doc.on.doc") { model.copy(chat.id, work: true) }
        }
        if let onErase { Section { Button(Text.delete, systemImage: "trash", role: .destructive, action: onErase) } }
    }

    private var unreadButton: some View {
        Button(chat.unread == true ? Text.markRead : Text.markUnread,
               systemImage: chat.unread == true ? "envelope.open" : "envelope.badge") {
            model.setUnread(chat.id, chat.unread != true, undo: undo)
        }
    }

    private var pinButton: some View {
        Button(chat.pinned ? Text.unpin : Text.pin, systemImage: chat.pinned ? "pin.slash" : "pin") {
            model.setPinned(chat.id, !chat.pinned, undo: undo)
        }
    }

    @ViewBuilder private var compactItems: some View {
        Section {
            RenameButton()
            Menu {
                Button(Text.copyChat, systemImage: "text.bubble") { model.copy(chat.id, work: false) }
                Button(Text.copyWithSteps, systemImage: "doc.on.doc") { model.copy(chat.id, work: true) }
            } label: {
                Label(Text.copy, systemImage: "doc.on.doc")
            }
        }
        ControlGroup {
            unreadButton
            pinButton
        }
        .controlGroupStyle(.compactMenu)
    }

    @ViewBuilder private var listItems: some View {
        Section {
            if let onRename {
                Button(Text.rename, systemImage: "pencil", action: onRename)
            } else {
                // The system's own: it turns the title binding into a field in place. It draws no icon in a title menu
                // (26.0 and 27.2, .titleAndIcon too), and a Button calling the environment's rename action does not edit
                // the title (no action is set there; testRenameFromTitleAndList), so the row stays bare.
                RenameButton()
            }
            Button(Text.copyChat, systemImage: "text.bubble") { model.copy(chat.id, work: false) }
            Button(Text.copyWithSteps, systemImage: "doc.on.doc") { model.copy(chat.id, work: true) }
        }
        Section { unreadButton }
        Section {
            pinButton
            if let onDelete { Button(Text.delete, systemImage: "trash", role: .destructive, action: onDelete) }
        }
    }
}

/// Shake to undo, the three-finger swipe and ⌘Z go to the first responder's UndoManager (UIKit; Apple's «Undo and redo»
/// guide: the view controller that owns the undoable actions becomes first responder when it appears). A SwiftUI list
/// has no first responder of its own, so this invisible view becomes it, holding the window's UndoManager that the
/// views register on (@Environment(\.undoManager)); it gives way to any text field and takes the role back after.
struct UndoAnchor: UIViewRepresentable {
    @Environment(\.undoManager) private var undo

    func makeUIView(context: Context) -> AnchorView { AnchorView() }
    func updateUIView(_ v: AnchorView, context: Context) { v.manager = undo }

    final class AnchorView: UIView {
        weak var manager: UndoManager?
        private var token: NSObjectProtocol?
        /// Something to take back was just registered with no field in use: a shake must find this view.
        static let wanted = Notification.Name("ambo.undo.wanted")
        private var asked: NSObjectProtocol?
        override var canBecomeFirstResponder: Bool { true }
        override var undoManager: UndoManager? { manager ?? super.undoManager }
        /// No keyboard for this responder: an empty input view of no height. Without it, opening any menu of the list
        /// brought up the keyboard for the anchor with no field in focus (iOS 27.2, iPhone 15 Pro
        /// simulator; gone with the anchor disabled, so it was the anchor).
        override var inputView: UIView? { emptyInput }
        private let emptyInput = UIView(frame: .zero)

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let t = token { NotificationCenter.default.removeObserver(t); token = nil }
            if let t = asked { NotificationCenter.default.removeObserver(t); asked = nil }
            guard window != nil else { return }
            claim()
            asked = NotificationCenter.default.addObserver(forName: Self.wanted, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.claim() }
            }
            token = NotificationCenter.default.addObserver(forName: UIResponder.keyboardDidHideNotification, object: nil,
                                                           queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.claim() }
            }
        }

        /// First responder unless something else (a text field) is.
        func claim() {
            guard let w = window, !(w.firstResponderView?.isFirstResponder ?? false) else { return }
            becomeFirstResponder()
        }
    }
}

private extension UIView {
    /// The view of this window that is first responder now, if any.
    var firstResponderView: UIView? {
        if isFirstResponder { return self }
        for v in subviews { if let r = v.firstResponderView { return r } }
        return nil
    }
}

/// New Chat: at the bottom right of the list on the iPhone, at the head of the chat's side on the iPad, as Notes, Mail and Messages have it
/// (alone in the list's bottom bar there, the system set it in the bar's middle: 2026-12-20).
struct NewChatButton: View {
    @Environment(AmboModel.self) private var model
    var body: some View {
        Button("New Chat", systemImage: "square.and.pencil") { model.newChat() }
            // On also while the Mac is away: what is written there stays a draft, only Send waits (his word 2026-12-20).
            .tint(.primary)   // toolbar items in label colour, as on the Mac
            .accessibilityIdentifier("newChat")
    }
}
