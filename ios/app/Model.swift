// The phone's whole state, read from the Mac each time and kept nowhere (RemoteWire.swift, top): the chat list, the
// open chat with its streaming answer and live line, the models in the user's order, and what the user is writing (a draft per
// chat, kept on disk until the Mac has it: Outbox.swift). Talks to the Mac through MacSession; reconnects on its own while the app is in front.
// What the user changes here (rename, pin, model) is shown at once and sent; the Mac's next list confirms it. Each
// change goes on the window's UndoManager, so shake, three-finger swipe and ⌘Z take it back, as in Apple's apps.
import Foundation
import Network
import Observation
import UIKit

/// A file's copy in the app's outbox, deleted once sent. Kept by its place in that folder: the app's container moves with
/// an update, and a whole path then names nothing.
struct Attachment: Identifiable, Equatable, Codable {
    var id = UUID()
    let slot: String
    let name: String
    var url: URL { Outbox.folder.appendingPathComponent(slot, isDirectory: true).appendingPathComponent(name) }

    init(url: URL) {
        slot = url.deletingLastPathComponent().lastPathComponent
        name = url.lastPathComponent
    }
}

struct Draft: Equatable, Codable {
    var text = ""
    /// The quotes already placed, each with what was typed before it; `text` is what follows the last one. Any number, as on the Mac.
    var quotes: [Quoted] = []
    var attachments: [Attachment] = []

    init(text: String = "") { self.text = text }

    private enum Keys: String, CodingKey { case text, quotes, attachments, quote }
    /// A draft kept by the build before several quotes has its one under `quote`; read by hand, or one missing key threw
    /// away every unsent message with its files (Outbox.load).
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: Keys.self)
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        attachments = try c.decodeIfPresent([Attachment].self, forKey: .attachments) ?? []
        quotes = try c.decodeIfPresent([Quoted].self, forKey: .quotes)
            ?? (try c.decodeIfPresent(String.self, forKey: .quote)).map { [Quoted(above: "", quote: $0)] } ?? []
    }
    func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: Keys.self)
        try c.encode(text, forKey: .text); try c.encode(quotes, forKey: .quotes); try c.encode(attachments, forKey: .attachments)
    }

    struct Quoted: Equatable, Codable, Identifiable {
        var id = UUID()
        var above: String
        var quote: String
    }

    /// What is sent: every quote a Markdown block quote where the user placed it.
    var whole: String {
        QuoteText.markdown(quotes.flatMap { [QuoteText.Piece.text($0.above), .quote($0.quote)] } + [.text(text)])
    }

    /// A quote taken off: what was typed around it joins.
    mutating func remove(quote id: UUID) {
        guard let i = quotes.firstIndex(where: { $0.id == id }) else { return }
        let above = quotes.remove(at: i).above
        func join(_ b: String) -> String { [above, b].filter { !$0.isEmpty }.joined(separator: "\n") }
        if i < quotes.count { quotes[i].above = join(quotes[i].above) } else { text = join(text) }
    }
    /// For the chat's row; nil when there is nothing.
    var line: String? {
        guard !isEmpty else { return nil }
        let words = ([text] + quotes.map(\.above)).map { $0.prefix(300).split(whereSeparator: \.isWhitespace).joined(separator: " ") }.first { !$0.isEmpty }
        return words ?? quotes.first.map { String($0.quote.prefix(300)) } ?? attachments.map(\.name).joined(separator: ", ")
    }
    var isEmpty: Bool { quotes.isEmpty && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachments.isEmpty }
}

/// The chat shown now, as the Mac's last `chat` frame and the live frames after it say.
struct OpenChat: Equatable {
    var id: UUID
    var title: String
    var model: String
    var effort: String
    var modelName = ""
    var provider = ""
    var pinned = false
    var messages: [RemoteMessage] = []
    /// The model's work between the messages (the Mac's runs), each after the message it follows.
    var runs: [RemoteRun] = []
    var streaming: String?
    var line: String?
    var busy = false
    var limits: String?
    var loaded = false
    /// The live line's action words (Turn Off, Continue), pressed as the Mac's links (`statusAction`).
    var actions: [String] = []
    /// Another provider's model may be chosen: only in a chat with nothing sent yet (ChatController.setModel).
    var switchable = true
    /// Its provider's own skills and commands as the Mac's «/» list offers them (Slash.swift); empty from an older Mac.
    var commands: [SlashEntry] = []
    /// Restart Session applies: the chat has a CLI process on the Mac (ChatController.restartSession); `tasks` are its
    /// background tasks that would end with it. An older Mac sends neither: no Restart Session.
    var restartable = false
    var tasks = 0
    /// His messages that wait on the Mac for the running reply to end (Follow-up behavior: Queue).
    var queued: [String] = []
    /// Their ids; empty from an older Mac, which takes no Send Now.
    var queuedIDs: [UUID] = []
    /// A session of an agent that a search found: read and copied, nothing is sent into it.
    var reads = false
}

enum Route: Hashable, Codable {
    case chat(UUID)
    case new
}

@MainActor @Observable
final class AmboModel {
    private nonisolated enum Text {
        static let notConnected = "Not connected to the Mac."
        static let copied = "Copied"
        static let shareWaits = "A shared item could not be saved on this device."
        static let changeLost = "A change did not reach the Mac."
        static let lostFile = "A file is gone. Attach it again."
        static let pastedText = "Pasted Text"
        static let pasteLost = "The text could not be saved on this device."
        static func tooBig(_ limit: Int) -> String { limit > RemoteWire.maxUpload ? "The file is larger than 2 GB." : "The file is larger than 200 MB." }
        static let cameAnyway = "The message had already reached the Mac."
        static let setAside = "Unsent messages from before could not be read."
        static let shareGone = "A shared file is gone."
        static let rename = "Rename"
        // nosemgrep (interface text, not a secret)
        static let pin = "Pin"
        static let markUnread = "Mark as Unread"
        static let markRead = "Mark as Read"
        // nosemgrep (interface text, not a secret)
        static let unpin = "Unpin"
        static let delete = "Delete Chat"
        static let recover = "Recover Chat"
        static let wordsMoved = "That chat is not on the Mac any more. What you wrote is in New Chat."
        static let notKept = "What you wrote could not be saved on this device. Keep Ambo open until it is sent."
        static let badLink = "This pairing code can’t be used: it is damaged or points outside your network."
        static let expiredLink = "This pairing code has expired. Make a new one in Ambo on your Mac."
        static func noAnswer(_ new: String, back: String) -> String { "“\(new)” did not answer. Still paired with “\(back)”." }
    }

    var selection: Route? {
        didSet { if selection != oldValue { selectionChanged() } }
    }
    /// What a Quick Action asked of the new chat (QuickActions.swift): the provider whose first model it starts on (nil:
    /// New Chat's own model), counted so the same action twice still reaches an open New Chat. ChatScreen takes it.
    struct NewChatAsk: Equatable {
        /// An ask not taken yet. Apart from `provider`, since New Chat's own ask has none and must still be taken: it puts
        /// an open New Chat back on the user's default model (New Chat over a New Antigravity Chat otherwise kept Gemini).
        var pending = false
        var provider: String?
        var count = 0
    }
    private(set) var newChatAsk = NewChatAsk()
    private(set) var phase: MacSession.Phase = .idle
    private(set) var paired = Vault.payload != nil
    /// Why the Mac does not let this device in, in its own words (the pairing revoked, the token gone, another version);
    /// nil once it does. The screen then says so with the way to pair: it stood on «Connecting…» for ever (2026-12-17).
    private(set) var refusal: String?
    /// The refusal is the two versions, not the pairing.
    private(set) var otherVersion = false
    /// There is something to read without the Mac.
    var hasSomething: Bool { !chats.isEmpty || !outgoing.isEmpty || drafts.contains { !$0.value.isEmpty } }
    /// Counts ⌘F.
    var finds = 0
    /// The certificate pin of the Mac paired now: whose an unsent message is (Outgoing.mac).
    private(set) var macPin = Vault.payload?.pin
    /// Attempts a new pairing has made with no answer.
    @ObservationIgnored private var unanswered = 0
    private(set) var macName = Vault.payload?.mac ?? ""
    private(set) var models: [RemoteModel] = []
    private(set) var defaultModel = ""
    private(set) var defaultEffort = ""
    /// The Mac's picker layout (RemoteWire: «provider» grouped, «list» one list); nil from an older Mac,
    /// read as grouped in the order the models come.
    private(set) var pickerLayout: String?
    /// The Mac's folders for New Chat, its working folder first.
    private(set) var folders: [RemoteFolder] = []
    private(set) var chats: [RemoteChat] = []
    /// Recently Deleted on the Mac, the last deleted first, and the Mac's line on how long it keeps a chat there.
    private(set) var deleted: [RemoteChat] = []
    private(set) var keepNote = ""
    /// The list shows Recently Deleted, not the chats.
    var showsDeleted = false { didSet { if showsDeleted != oldValue { hits = []; hitsQuery = "" } } }
    /// What runs under the open chat (the Mac's list behind its live line, Helpers.swift): its helpers and background
    /// commands, live; empty while it has none. `helpersChat` says whose list it is.
    private(set) var helpers: [RemoteAgent] = []
    private(set) var helpersChat: UUID?
    private(set) var current: OpenChat?
    private(set) var notice: String?
    /// Every chat's unsent text and files, kept on disk (Outbox.swift).
    var drafts: [Route: Draft] = [:] { didSet { if drafts != oldValue { keep() } } }
    /// Messages the Mac has not said it has, oldest first: shown over their chat's field until it does.
    private(set) var outgoing: [Outgoing] = [] { didSet { if outgoing != oldValue { keep() } } }
    /// Files being read out of the photo library or a drop, by chat: Send waits for them, or the message went without its photo.
    var loadingFiles: [Route: Int] = [:]
    /// One such reading. New Chat may become a chat while it lasts: what it brings goes where the draft went, not into the next New Chat.
    final class Loading {
        fileprivate(set) var route: Route
        fileprivate let moment: PhoneDictation.Moment?
        fileprivate init(_ r: Route, _ m: PhoneDictation.Moment?) { route = r; moment = m }
    }
    @ObservationIgnored private var loads: [Loading] = []
    /// A dictation sent while a photo was still loading: the message goes once it is here.
    @ObservationIgnored private var sendLoaded: [Route: Spoken] = [:]
    func beginLoading(_ route: Route) -> Loading {
        let l = Loading(route, dictation.moment)
        loads.append(l)
        loadingFiles[route, default: 0] += 1
        return l
    }
    /// `lost`: some of it could not be read. A dictated message that waited for it stays in the field.
    func endLoading(_ l: Loading, lost: Bool = false) {
        loads.removeAll { $0 === l }
        if lost { hold(l.route) }
        loadingFiles[l.route, default: 1] -= 1
        if (loadingFiles[l.route] ?? 0) <= 0, let s = sendLoaded.removeValue(forKey: l.route) { send(l.route, model: s.model, effort: s.effort, folder: s.folder, id: s.id) }
    }
    /// Something meant for the message is not in it: its words come into the field, or stay there, and Send is pressed again.
    private func hold(_ route: Route) {
        sendLoaded[route] = nil
        dictation.unsend(route)
    }
    /// Both providers' limits as the Mac's usage detail has them; sent at once when asked and on every change after.
    private(set) var usage: [RemoteLimits] = []
    /// Tokens and dollars per period; nil until the Mac has read its logs.
    private(set) var spend: [RemotePeriod]?
    /// The query whose answer `hits` holds, and that answer; an answer to an older query is dropped.
    private(set) var hitsQuery = ""
    private(set) var hits: [RemoteHit] = []

    /// The place a search found in the chat now open: the feed goes to it, and the words stay marked until the chat is left or
    /// written to.
    struct Found: Equatable {
        let chat: UUID
        let query: String
        /// Tells one opening from the next.
        let count: Int
        /// As the Mac named it (nil from an older Mac, or when only the title has the words), then as the chat itself has it.
        var message: UUID?
        /// The run of work whose step it is.
        var run: UUID?
        var settled = false
    }
    private(set) var found: Found?
    @ObservationIgnored private var founds = 0

    @ObservationIgnored private let session = MacSession()
    let dictation = PhoneDictation()
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var retryDelay: Double = 1
    @ObservationIgnored private var active = false
    @ObservationIgnored private let path = NWPathMonitor()
    @ObservationIgnored private var noticeClear: Task<Void, Never>?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var searchQuery = ""
    /// The list as last written for the Share sheet.
    @ObservationIgnored private var keptChats: [Vault.CachedChat]?
    /// Titles the user gave that the Mac has not echoed yet: shown over the list's older ones.
    @ObservationIgnored private var renames: [UUID: String] = [:]
    /// The Mac's files fetched for the chats' pictures and chips, by variant, version and path; the same file asked twice
    /// at once is fetched once.
    @ObservationIgnored private var fileTasks: [String: Task<URL, Error>] = [:]
    /// The version of each variant and path last fetched, so an older one is deleted once a newer is here.
    @ObservationIgnored private var fileVersions: [String: (stamp: String, url: URL)] = [:]
    /// The phone's diagnostics on their way to the Mac (DiagUplink.swift).
    @ObservationIgnored private let uplink = DiagUplink()
    /// The chat asked for last (`open`) and when, until it is on screen: the diagnostics log times the way (open.sent,
    /// open.frame, open.shown; then open.end from the feed, ChatScreen), so a slow chat on a phone leaves its figures
    /// on the Mac.
    @ObservationIgnored private var opening: (id: UUID, sent: Date, why: String)?
    /// Steps and runs of work the user opened on this phone (the Mac keeps its own): kept while the app runs.
    var openRuns: Set<UUID> = []
    var openSteps: Set<UUID> = []

    init() {
        (drafts, outgoing) = Outbox.load()
        // The list as last seen, until the Mac sends its own: a blank screen said nothing while it was out of reach.
        chats = paired ? Vault.chats.map { RemoteChat(id: $0.id, title: $0.title, provider: "", model: "", modelName: "", effort: "", updated: $0.updated ?? .distantPast,
                                                      preview: "", status: nil, pinned: false, draft: false, archived: false) } : []
        Outbox.trouble = { [weak self] in self?.show(Text.notKept) }
        session.onPhase = { [weak self] p in self?.phaseChanged(p) }
        session.onFile = { [weak self] req, name, part in
            guard let self else { return }
            // A preview or a small file is here before it could be read.
            if let part, part.all >= Self.long { self.receiving[req] = Receiving(id: req, name: name, got: part.got, all: part.all) } else { self.receiving[req] = nil }
            ScreenAwake.set(.receiving, !self.receiving.isEmpty)
        }
        session.onFrame = { [weak self] f in self?.handle(f) }
        // The agents' debugging commands (DebugTree.swift) are answered by this app.
        session.caps = ["dictation", "long"]
        #if DEBUG || PHONE_DEBUG
        session.caps = ["dictation", "long", "debug"]
        #endif
        dictation.model = self
        dictation.send = { [weak self] in self?.session.send($0) }
        dictation.confirm = { [weak self] in self?.session.confirm($0) }
        path.pathUpdateHandler = { [weak self] p in
            let satisfied = p.status == .satisfied
            Task { @MainActor in self?.networkChanged(satisfied: satisfied) }
        }
        path.start(queue: .main)
        // Files fetched in an earlier run are not kept: the Mac has them, and a version on disk may be old.
        try? FileManager.default.removeItem(at: Self.filesDir)
    }

    // MARK: - The Mac's files

    /// From this size on a transfer shows its megabytes.
    static let long = 5_000_000
    struct Receiving: Identifiable, Equatable { let id: UUID, name: String, got: Int, all: Int }
    /// Long files on their way from the Mac.
    private(set) var receiving: [UUID: Receiving] = [:]
    func stopReceiving(_ id: UUID) { session.stopFetch(id) }

    nonisolated static var filesDir: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Mac Files", isDirectory: true)
    }

    /// One of a chat's files here: its preview (a picture's, RemoteWire.previewPixels at most) or the file itself. A
    /// file changed on the Mac has a new stamp, so it is fetched anew and the older copy deleted.
    func file(_ f: RemoteFile, chat: UUID, preview: Bool) async throws -> URL {
        let variant = (preview ? "p|" : "o|") + f.path
        let key = variant + "|" + (f.stamp ?? "")
        if let t = fileTasks[key] { return try await t.value }
        // Fetched before and still on disk. Checked on disk, not taken from a finished task: iOS purges Caches while the
        // app lives, and a kept task gave the deleted copy for the rest of the run (a broken picture and an
        // empty Quick Look until a relaunch).
        if let v = fileVersions[variant], v.stamp == (f.stamp ?? ""), FileManager.default.fileExists(atPath: v.url.path) {
            return v.url
        }
        let dir = Self.filesDir
        let session = session
        let t = Task { @MainActor in
            try await session.fetch(chat: chat, path: f.path, px: preview ? RemoteWire.previewPixels : nil, into: dir).url
        }
        fileTasks[key] = t
        // Only while it runs: what it fetched is in fileVersions, checked on disk above.
        defer { fileTasks[key] = nil }
        let url = try await t.value
        if let old = fileVersions[variant], old.stamp != (f.stamp ?? ""), old.url != url {
            try? FileManager.default.removeItem(at: old.url.deletingLastPathComponent())
        }
        fileVersions[variant] = (f.stamp ?? "", url)
        return url
    }

    /// The copy of that file and version fetched earlier in this run, when it is still on disk: what a picture is drawn
    /// from while the Mac is not reached.
    func fetched(_ f: RemoteFile, preview: Bool) -> URL? {
        guard let stamp = f.stamp, let v = fileVersions[(preview ? "p|" : "o|") + f.path], v.stamp == stamp,
              FileManager.default.fileExists(atPath: v.url.path) else { return nil }
        return v.url
    }

    // MARK: - Life

    func becameActive() {
        active = true
        unreached = false
        if let kept = Outbox.again() {
            for (r, d) in kept.drafts where drafts[r]?.isEmpty ?? true { drafts[r] = d }
            outgoing = kept.outgoing + outgoing
        }
        if Outbox.setAside { Outbox.setAside = false; show(Text.setAside) }   // after again()
        takePairingFile()
        takeShared()
        if phase == .idle { retryDelay = 1; session.connect() }
    }

    func wentToBackground() {
        active = false
        retry?.cancel()
        // The buffer to the file now: iOS may end a suspended app without a word, and the lines would be lost.
        Diag.flush()
        Outbox.save(drafts: drafts, outgoing: outgoing)
        // iOS suspends the socket anyway; closed cleanly now, it is opened fresh on return. A message still going out is given
        // the half minute iOS allows first; what does not make it goes on the next connection.
        // So is a Stop or a Delete the Mac has not been seen to receive.
        guard next != nil || !actions.isEmpty, phase == .live else { session.disconnect(); return }
        var task = UIBackgroundTaskIdentifier.invalid
        let end = { @MainActor [weak self] in
            guard task != .invalid else { return }
            if self?.active == false { self?.session.disconnect() }
            UIApplication.shared.endBackgroundTask(task)
            task = .invalid
        }
        task = UIApplication.shared.beginBackgroundTask { MainActor.assumeIsolated { end() } }
        Task { [weak self] in
            while let self, !self.active, self.phase == .live, self.next != nil || !self.actions.isEmpty { try? await Task.sleep(for: .milliseconds(300)) }
            end()
        }
    }

    func keepNow() -> Bool { Outbox.save(drafts: drafts, outgoing: outgoing) }
    @ObservationIgnored private var keeping: Task<Void, Never>?
    /// The drafts and outgoing messages to disk, half a second after the last change.
    private func keep() {
        keeping?.cancel()
        keeping = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let self else { return }
            Outbox.save(drafts: self.drafts, outgoing: self.outgoing)
        }
    }

    /// A home screen Quick Action: a new chat, on the item's provider. Nothing while no Mac is paired.
    func quickAction(_ type: String) -> Bool {
        guard paired, NewChatActions.isNewChat(type) else { return false }
        newChatAsk = NewChatAsk(pending: true, provider: NewChatActions.provider(ofType: type), count: newChatAsk.count + 1)
        newChat()
        return true
    }

    /// New Chat pressed: a chat of its own, also when New Chat is on the screen already. The selection unchanged, the first
    /// message's chat still being made was not let go, and the next message joined it and took the user there.
    func newChat() {
        newAsked = nil
        showsDeleted = false   // the new chat stands in the other list
        selection = .new
    }

    /// The new chat took the provider asked (or the Mac offers none of its models any more).
    func newChatAskTaken() { newChatAsk.pending = false; newChatAsk.provider = nil }

    /// A pairing link waiting for the user's Pair: any web page or app can open an ambo:// link, so a link never pairs by itself
    /// and only names the Mac it would pair with (a page could pair the phone with a stranger's
    /// Mac). The QR code from the user's own Mac and pairing.json from the agent go through the same question or none.
    var pairingAsk: PairingPayload?

    func pair(link: URL) {
        // Refused when damaged or when it names an address outside the person's networks (PairingPayload.nearby).
        guard let p = PairingPayload(link: link) else { if link.host == "pair" { show(Text.badLink) }; return }
        // The same code opened again: nothing to ask (pair(with:) keeps the token).
        if Vault.token != nil, Vault.payload?.secret == p.secret { return }
        // Asked and confirmed, an old code would drop the working Mac's link only to be refused by the Mac.
        guard p.expires > Date() else { show(Text.expiredLink); return }
        pairingAsk = p
    }

    func confirmPairing() {
        guard let p = pairingAsk else { return }
        pairingAsk = nil
        pair(with: p)
    }

    private func pair(with p: PairingPayload) {
        // The same code opened again (its QR scanned or its link tapped a second time): the Mac spent its secret on the
        // token this phone already holds, so pairing anew would drop that token for a certain refusal, unpaired.
        if Vault.token != nil, Vault.payload?.secret == p.secret { return }
        // pairing.json comes this way without a link: the same rule for where the Mac may be.
        guard p.nearby else { show(Text.badLink); return }
        Vault.pair(with: p)
        paired = true
        refusal = nil
        macPin = p.pin
        actions = []
        // Another Mac's: its figures and lists are not this one's.
        if p.mac != macName { usage = []; spend = nil; Vault.chats = [] }
        macName = p.mac
        keptChats = nil
        chats = []
        seen = []
        deleted = []
        showsDeleted = false
        current = nil
        selection = nil
        // Before the link is closed: its end counts as one try without an answer, the third undoes the pairing.
        unanswered = 0
        session.disconnect()
        retryDelay = 1
        unanswered = 0
        session.connect()
    }

    /// The new code came to nothing: the pairing before it is back, if there was one.
    private func backToFormerMac(_ why: (String) -> String) -> Bool {
        guard Vault.restore() else { return false }
        macName = Vault.payload?.mac ?? ""
        macPin = Vault.payload?.pin
        show(why(macName))
        return true
    }

    /// Forget This Mac: the device is as before its first pairing. What was not sent stays, for that Mac when it is paired again.
    func forgetMac() {
        unanswered = 0
        session.disconnect()
        Vault.forget()
        paired = false
        macPin = nil
        actions = []
        macName = ""
        chats = []
        seen = []
        deleted = []
        showsDeleted = false
        current = nil
        selection = nil
        usage = []
        spend = nil
        try? FileManager.default.removeItem(at: Self.filesDir)
        QuickActions.publish([])   // a new chat with a Mac that is not there: the tap did nothing
    }

    /// pairing.json in Documents: put there by the agent (devicectl or simctl), read once and deleted.
    private func takePairingFile() {
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let file = docs.appendingPathComponent("pairing.json")
        guard let d = try? Data(contentsOf: file) else { return }
        try? FileManager.default.removeItem(at: file)
        if let p = try? Frame.decoder.decode(PairingPayload.self, from: d) { pair(with: p) }
    }

    /// A try has failed since the app came to the front: «Not Connected» stands until one gets through.
    private(set) var unreached = false

    private func phaseChanged(_ p: MacSession.Phase) {
        if phase == .connecting, p == .idle { unreached = true }
        if p == .live { unreached = false }
        phase = p
        dictation.linkChanged(live: p == .live)
        if p == .live { refusal = nil; otherVersion = false; Vault.settle() }
        Diag.log("mac.phase", ["phase": "\(p)"])
        switch p {
        case .live:
            links += 1
            retryDelay = 1
            let session = session
            uplink.live { session.send($0) }
            // Opening it reads it on both sides: not one left for New Chat.
            if let c = current, selection == .chat(c.id) {
                open(c.id, why: "reconnect")
                // Opening it reads it: the user's own mark stands.
                if heldUnread == c.id { mark(c.id, unread: true) }
            } else {
                // Left for New Chat, it was not opened on this link: tapped again it stood as it was, with no live words.
                current = nil
            }
            repeatActions()
            // One that waits for a message no longer on its way would wait for ever.
            for i in outgoing.indices { if let a = outgoing[i].follows, !outgoing.contains(where: { $0.id == a }) { outgoing[i].follows = nil } }
            if !searchQuery.isEmpty { sendSearch(searchQuery) }
            // New Chat's line asks for its limits when it appears; asked before the Mac was reached (a Quick Action at a
            // cold launch, Compose during a reconnect) the ask went nowhere, so it goes now.
            if selection == .new { requestUsage(limitsOnly: true) }
            pump()
        case .idle:
            uplink.lost()
            pumping?.cancel()
            pumping = nil
            // The live line was the Mac's; with the Mac gone it says nothing true any more.
            current?.busy = false
            current?.line = nil
            helpers = []
            // A status seen before the link went is not known now.
            for i in chats.indices where chats[i].status != nil { chats[i].status = nil }
            // A new pairing whose Mac never answers (about half a minute): the one before it, or the phone stood between two Macs.
            if active, paired, Vault.token == nil {
                unanswered += 1
                let new = macName
                if unanswered >= 3 { _ = backToFormerMac { Text.noAnswer(new, back: $0) } }
            }
            scheduleRetry()
        case .connecting:
            break
        }
    }

    private func scheduleRetry() {
        retry?.cancel()
        guard active, paired else { return }
        let delay = retryDelay
        retryDelay = min(retryDelay * 2, 15)
        retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, self.active, self.phase == .idle else { return }
            self.session.connect()
        }
    }

    private func networkChanged(satisfied: Bool) {
        guard active, paired, satisfied, phase == .idle else { return }
        retry?.cancel()
        retryDelay = 1
        session.connect()
    }

    // MARK: - Frames

    private func handle(_ f: Frame) {
        if dictation.take(f) { return }
        switch f.t {
        case .welcome:
            if let m = f.mac { macName = m }
            models = f.models ?? []
            defaultModel = f.model ?? models.first?.id ?? ""
            defaultEffort = f.effort ?? ""
            QuickActions.publish(models)
            pickerLayout = f.pickerLayout
            folders = f.folders ?? []
        case .chats:
            var list = f.chats ?? []
            for (id, t) in renames {
                guard let i = list.firstIndex(where: { $0.id == id }) else { renames[id] = nil; continue }
                if list[i].title == t { renames[id] = nil } else { list[i].title = t }
            }
            chats = list
            deleted = f.deleted ?? []
            draftsOfErased()
            keepNote = f.keepNote ?? ""
            let cached = chats.filter { !$0.draft }.map { Vault.CachedChat(id: $0.id, title: $0.title, updated: $0.updated) }
            if cached != keptChats { Vault.chats = cached; keptChats = cached }
            // A turn that ends while its chat is on this screen is read here: the Mac cannot know what the screen shows.
            if active, case .chat(let id)? = selection, id != heldUnread, let i = chats.firstIndex(where: { $0.id == id }), chats[i].unread == true {
                chats[i].unread = nil
                mark(id, unread: false)
            }
            // The open chat's title and pin follow the list (a rename on the Mac shows here at once).
            if let c = current, let row = chat(c.id) {
                current?.title = row.title
                current?.pinned = row.pinned
            }
        case .helpers:
            guard let id = f.chat, id == current?.id else { return }
            helpersChat = id
            helpers = f.agents ?? []
        case .chat:
            guard let id = f.chat, id == current?.id else { return }
            var c = OpenChat(id: id, title: renames[id] ?? f.title ?? current?.title ?? "", model: f.model ?? "", effort: f.effort ?? "")
            c.modelName = f.modelName ?? ""
            c.provider = f.provider ?? ""
            c.pinned = f.pinned ?? false
            c.messages = f.messages ?? []
            c.runs = f.runs ?? []
            c.streaming = f.streaming
            c.line = f.line
            c.busy = f.busy ?? false
            c.limits = f.limits
            c.actions = f.actions ?? []
            c.switchable = f.switchable ?? (f.messages ?? []).isEmpty
            c.restartable = f.restartable ?? false
            c.tasks = f.tasks ?? 0
            c.queued = f.queued ?? []
            c.queuedIDs = f.queuedIDs ?? []
            c.commands = f.commands ?? []
            c.reads = f.reads ?? false
            c.loaded = true
            seen.removeAll { $0.id == id }
            seen.append(c)
            if seen.count > 20 { seen.removeFirst() }
            if let f = found, f.chat == id, !f.settled { found = settled(f, in: c) }
            if c.busy { working = id } else if working == id { working = nil; sayAnswer(c) }
            current = c
            if let o = opening, o.id == id {
                opening = nil
                Diag.log("open.frame", ["chat": id.uuidString, "why": o.why, "ms": Diag.ms(Date().timeIntervalSince(o.sent)),
                                        "messages": c.messages.count, "runs": c.runs.count])
                // The frame SwiftUI draws from this change is committed before the run loop next waits.
                Diag.afterCommit {
                    Diag.log("open.shown", ["chat": id.uuidString, "why": o.why, "ms": Diag.ms(Date().timeIntervalSince(o.sent))])
                }
            }
        case .commands:
            newCommands = (f.model ?? "", f.folder, f.commands ?? [])
        case .delta:
            guard let id = f.chat, id == current?.id, let t = f.text else { return }
            let soFar = current?.streaming ?? ""   // read apart: reading inside the write is an exclusivity trap
            current?.streaming = soFar + t
        case .line:
            guard let id = f.chat, id == current?.id else { return }
            current?.line = f.line
            current?.busy = f.busy ?? false
            if f.busy == true { working = id }
            if let l = f.limits { current?.limits = l }
            current?.actions = f.actions ?? []
            if let s = f.switchable { current?.switchable = s }
            current?.restartable = f.restartable ?? false
            current?.tasks = f.tasks ?? 0
        case .created:
            guard let id = f.chat else { return }
            // What was sent after its first message belongs to this chat: a second message made a chat of its own.
            guard let asked = f.req ?? newAsked else { return }
            for i in outgoing.indices where outgoing[i].follows == asked { outgoing[i].route = .chat(id); outgoing[i].follows = nil }
            pump()
            // Only a user still on that New Chat is taken there, with the words in its field: one who went on to another chat stays.
            guard selection == .new, asked == newAsked else { return }
            if let d = drafts.removeValue(forKey: .new) { drafts[.chat(id)] = d }
            dictation.created(id)
            for l in loads where l.route == .new { l.route = .chat(id) }
            if let n = loadingFiles.removeValue(forKey: .new) { loadingFiles[.chat(id), default: 0] += n }
            if let s = sendLoaded.removeValue(forKey: .new) { sendLoaded[.chat(id)] = s }
            newAsked = nil
            current = OpenChat(id: id, title: "", model: "", effort: "")
            selection = .chat(id)
            send(open: id, why: "created")
        case .error:
            // An upload's error is its sender's to show (MacSession hands it to the waiting upload).
            if phase != .live, f.upload == nil, f.req == nil, let why = f.text {
                Diag.log("mac.refused", ["why": why, "keychain": Int(Vault.tokenStatus)])
                // A code that did not work leaves the pairing there was: back to it, the reason shown as any notice.
                if Vault.token == nil, backToFormerMac({ _ in why }) {
                    session.disconnect()
                    session.connect()
                } else {
                    refusal = why
                    otherVersion = f.v != nil
                }
                return
            }
            if let r = f.req, refused(r, f.text) {
                // A refusal that names the chat: it is gone, and a draft of it could not be reached.
                if let id = f.chat { chatGone(id, f.text) }
                return
            }
            if f.req == nil, let id = f.chat, id == current?.id, chat(id) == nil { chatGone(id, f.text); return }
            if f.upload == nil { show(f.text ?? "") }
        case .sent:
            if let r = f.req {
                if outgoing.first(where: { $0.id == r })?.cancel == true { show(Text.cameAnyway) }
                arrived(r)
            }
        case .takenBack:
            if let r = f.req { refused(r, nil) }
        case .copied:
            if let t = f.text { UIPasteboard.general.string = t; Haptic.done(); show(Text.copied) }
        case .limits:
            usage = f.usage ?? []
        case .spend:
            spend = f.periods
        case .found:
            guard f.text == searchQuery else { return }
            hitsQuery = searchQuery
            hits = f.hits ?? []
        case .debug:
            // An agent on the Mac asks for this app's interface tree or window picture (DebugTree.swift).
            #if DEBUG || PHONE_DEBUG
            session.send(PhoneDebug.answer(f))
            #endif
        case .diagged:
            let session = session
            if let r = f.req { uplink.answered(r) { session.send($0) } }
        default:
            break
        }
    }

    /// The chats opened last, as they stood then; in memory alone, as everything of the chats here.
    @ObservationIgnored private var seen: [OpenChat] = []

    /// The open chat whose turn was seen running.
    @ObservationIgnored private var working: UUID?
    /// VoiceOver hears the answer when it has ended, as on the Mac: nothing else said that it had.
    private func sayAnswer(_ c: OpenChat) {
        guard active, UIAccessibility.isVoiceOverRunning, case .chat(c.id)? = selection else { return }
        // A turn that ended without an answer has the user's message last.
        let said = c.messages.last.flatMap { $0.role == "assistant" ? String($0.text.prefix(300)) : nil } ?? c.line ?? ""
        if !said.isEmpty { AccessibilityNotification.Announcement(said).post() }
    }

    /// A short word under the composer (a saved picture, a file the Mac could not send).
    func say(_ text: String) { show(text) }

    private func show(_ text: String) {
        guard !text.isEmpty else { return }
        notice = text
        AccessibilityNotification.Announcement(text).post()
        noticeClear?.cancel()
        noticeClear = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }

    // MARK: - Commands

    /// New Chat's «/» list, for the model and folder it was asked for (`folder` nil: the Mac's working one).
    private(set) var newCommands: (model: String, folder: String?, list: [SlashEntry]) = ("", nil, [])
    func askCommands(model: String, folder: String?) {
        guard phase == .live, !model.isEmpty else { return }
        var f = Frame(.commands)
        f.model = model
        f.folder = folder
        session.send(f)
    }

    private func selectionChanged() {
        dictation.moved(to: selection)
        // A Quick Action's ask belongs to the New Chat it opened: once the user leaves it untaken (the Mac's models not in
        // yet), it must not take over a New Chat the user opens later by hand.
        if selection != .new, newChatAsk.pending { newChatAskTaken() }
        if selection != .new { newAsked = nil }
        heldUnread = nil
        working = nil
        // A sound of the chat left behind stops, as on leaving the app (Audio.swift).
        let shown: UUID? = if case .chat(let id)? = selection { id } else { nil }
        PhoneAudio.shared.left(for: shown)
        found = nil
        guard case .chat(let id)? = selection else {
            if selection == nil { current = nil }
            return
        }
        if !searchQuery.isEmpty, hitsQuery == searchQuery, let h = hits.first(where: { $0.id == id }) {
            founds += 1
            found = Found(chat: id, query: searchQuery, count: founds, message: h.message)
        }
        guard current?.id != id else {
            if let c = current, c.loaded, let f = found { found = settled(f, in: c) }
            return
        }
        let row = chat(id)
        var c = OpenChat(id: id, title: row?.title ?? "", model: row?.model ?? "", effort: row?.effort ?? "")
        c.modelName = row?.modelName ?? ""
        c.provider = row?.provider ?? ""
        c.pinned = row?.pinned ?? false
        // Known from the search before the Mac's own word: no field that then goes with what was typed in it.
        c.reads = row == nil && hits.contains { $0.id == id && $0.place == "session" }
        // Read earlier in this run, it is there to read while the Mac is not reached.
        if phase != .live, let k = seen.last(where: { $0.id == id }) { c = k; c.busy = false; c.line = nil; c.actions = []; c.restartable = false }
        // Now, not when the Mac is back: the feed would jump from under the reader.
        if c.loaded, let f = found { found = settled(f, in: c) }
        current = c
        open(id, why: "select")
    }

    /// A result tapped again, or that of the chat open beside the list: the selection does not change, the feed goes there all the same.
    func showAgain(_ h: RemoteHit) {
        guard selection == .chat(h.id), let c = current, c.id == h.id, c.loaded, found == nil || found?.settled == true else { return }
        founds += 1
        found = settled(Found(chat: h.id, query: hitsQuery, count: founds, message: h.message), in: c)
    }

    /// Where the words stand in the chat as it came: the message the Mac named, else the newest that holds them, what was said before
    /// what was thought or done (the Mac's ChatSearch.hit). A step's run is opened, or its words would stay hidden.
    private func settled(_ f: Found, in c: OpenChat) -> Found {
        var f = f
        f.settled = true
        let all = SearchWords(f.query), left = all.missing(from: c.title), wanted = left.isEmpty ? all.words : left
        func has(_ t: String) -> Bool { wanted.allSatisfy { t.range(of: $0, options: SearchWords.options) != nil } }
        // Named by the Mac and not here (a session read anew has new ids): looked for by its words.
        if let m = f.message, !c.messages.contains(where: { $0.id == m }), !c.runs.contains(where: { $0.steps.contains { $0.id == m } }) { f.message = nil }
        if f.message == nil || !c.messages.contains(where: { $0.id == f.message }) {
            func step(_ s: RemoteStep) -> Bool { f.message.map { $0 == s.id } ?? has([s.detail, s.input ?? "", s.output ?? ""].joined(separator: "\n")) }
            if f.message == nil { f.message = c.messages.last { has(([$0.text, $0.quote ?? ""] + $0.files).joined(separator: "\n")) }?.id }
            if f.message == nil || !c.messages.contains(where: { $0.id == f.message }), let r = c.runs.last(where: { $0.steps.contains(where: step) }),
               let s = r.steps.last(where: step) {
                (f.run, f.message) = (r.id, s.id)
                openRuns.insert(r.id)
                openSteps.insert(s.id)
            }
        }
        return f
    }

    private func open(_ id: UUID, why: String) { send(open: id, why: why) }

    private func send(open id: UUID, why: String) {
        var f = Frame(.open)
        f.chat = id
        session.send(f)
        // And its helpers, live, for as long as it is open (an older Mac drops the request: no list then).
        if helpersChat != id { helpers = []; helpersChat = nil }
        var h = Frame(.helpers)
        h.chat = id
        session.send(h)
        guard phase == .live else { return }   // not sent: the reconnect opens it again
        opening = (id, Date(), why)
        Diag.log("open.sent", ["chat": id.uuidString, "why": why])
    }

    // MARK: - Chat actions (the Mac's sidebar menu and the chat's title menu)

    /// The screen shows a session of an agent, only read.
    func reads(_ route: Route) -> Bool { if case .chat(let id) = route, let c = current, c.id == id { c.reads } else { false } }

    func chat(_ id: UUID) -> RemoteChat? { chats.first { $0.id == id } ?? deleted.first { $0.id == id } }

    /// The Mac answers now; else the word that it does not. Nothing of the chats changes without it: a change made on the phone
    /// alone looked done and went back on the next connection, a confirmed Delete among them.
    @discardableResult private func reached() -> Bool {
        if phase == .live { return true }
        show(Text.notConnected)
        return false
    }

    /// What was changed on the Mac from here and it has not been seen to receive: a link that had died unnoticed (up to half a
    /// minute) took a Stop or a Delete with it, and the chat came back. Sent again on the next connection, each safe to hear twice.
    private struct Action { let id = UUID(); let frame: Frame; let made: Date }
    @ObservationIgnored private var actions: [Action] = []

    /// `made`: when the person did it. Sent again it keeps its age, or a Delete repeated at each new link never grew old.
    private func act(_ f: Frame, made: Date = Date()) {
        let a = Action(frame: f, made: made)
        actions.append(a)
        session.send(f)
        session.confirm { [weak self] in self?.actions.removeAll { $0.id == a.id } }
    }

    private func repeatActions() {
        let lost = actions
        actions = []
        for a in lost {
            // Meant for what ran then: later it would stop another turn, or press another line.
            // Anything else is good for ten minutes: a Delete repeated in the evening took a chat worked in since morning.
            if Date().timeIntervalSince(a.made) > ([.stop, .statusAction, .sendNow].contains(a.frame.t) ? 45 : 600) {
                if a.frame.t == .rename, let id = a.frame.chat { renames[id] = nil }
                show(Text.changeLost)
                continue
            }
            act(a.frame, made: a.made)
        }
    }

    /// The chat the user marked unread while it is on the screen: it stays so until the user leaves it (the Mac's Unread.heldByHand).
    @ObservationIgnored private var heldUnread: UUID?

    private func mark(_ id: UUID, unread: Bool) {
        var f = Frame(.unread)
        f.chat = id
        f.on = unread
        act(f)
    }

    /// Chats that stood in this Mac's Recently Deleted when it last sent its list and are in neither list now, so erased: what was
    /// written in them here goes to New Chat, as no screen leads to it. Not every chat unknown to the Mac: it may be another Mac's, or
    /// one whose file the Mac could not read at this start.
    private func draftsOfErased() {
        guard let mac = macPin, !(chats.isEmpty && deleted.isEmpty) else { return }
        let gone = Set(deleted.map(\.id.uuidString)), here = Set(chats.map(\.id.uuidString))
        let was = UserDefaults.standard.stringArray(forKey: "wereDeleted") ?? []
        if was.first == mac {
            for id in was.dropFirst() where !gone.contains(id) && !here.contains(id) {
                if let u = UUID(uuidString: id), let d = drafts[.chat(u)], !d.isEmpty { chatGone(u, nil) }
            }
        }
        if Set(was) != gone.union([mac]) { UserDefaults.standard.set([mac] + gone, forKey: "wereDeleted") }
    }

    /// Not on the Mac any more: its screen would wait for ever, and what was written there goes where it can be found.
    private func chatGone(_ id: UUID, _ why: String?) {
        let d = drafts.removeValue(forKey: .chat(id)) ?? Draft()
        if !d.isEmpty { putBack(d, into: .new) }
        if selection == .chat(id) { selection = d.isEmpty ? nil : .new }
        show(d.isEmpty ? why ?? "" : Text.wordsMoved)
    }

    func rename(_ id: UUID, to title: String, undo: UndoManager?) {
        guard reached() else { return }
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let old = chat(id)?.title ?? (current?.id == id ? current?.title : nil) ?? ""
        guard !t.isEmpty, t != old else { return }
        renames[id] = t
        if let i = chats.firstIndex(where: { $0.id == id }) { chats[i].title = t }
        if current?.id == id { current?.title = t }
        var f = Frame(.rename)
        f.chat = id
        f.title = t
        act(f)
        undo?.registerUndo(withTarget: self) { m in MainActor.assumeIsolated { m.rename(id, to: old, undo: undo) } }
        undo?.setActionName(Text.rename)
    }

    func setPinned(_ id: UUID, _ on: Bool, undo: UndoManager?) {
        guard reached() else { return }
        if let i = chats.firstIndex(where: { $0.id == id }) { chats[i].pinned = on }
        if current?.id == id { current?.pinned = on }
        var f = Frame(.pin)
        f.chat = id
        f.on = on
        act(f)
        undo?.registerUndo(withTarget: self) { m in MainActor.assumeIsolated { m.setPinned(id, !on, undo: undo) } }
        undo?.setActionName(on ? Text.pin : Text.unpin)
    }

    /// Mail's Mark as Unread / Mark as Read: the dot in the list at once, the Mac told (it keeps the mark for both).
    func setUnread(_ id: UUID, _ on: Bool, undo: UndoManager?) {
        guard reached() else { return }
        if let i = chats.firstIndex(where: { $0.id == id }) { chats[i].unread = on ? true : nil }
        if selection == .chat(id) { heldUnread = on ? id : nil }
        mark(id, unread: on)
        undo?.registerUndo(withTarget: self) { m in MainActor.assumeIsolated { m.setUnread(id, !on, undo: undo) } }
        undo?.setActionName(on ? Text.markUnread : Text.markRead)
    }

    /// Into Recently Deleted on the Mac, at once (the list asks first only when the chat works); undone by a shake.
    func delete(_ id: UUID, undo: UndoManager?) {
        guard reached(), let i = chats.firstIndex(where: { $0.id == id }) else { return }
        // Still on its way there, a message would bring the chat back with the agent at work: it waits in the chat's field. Also one
        // the Mac may have: the chat it would double in is deleted.
        for o in outgoing where o.route == .chat(id) { refused(o.id, nil) }
        var c = chats.remove(at: i)
        c.deleted = ""; c.status = nil; c.unread = nil
        deleted.insert(c, at: 0)
        if selection == .chat(id) { selection = nil }
        tell(.delete, id)
        undo?.registerUndo(withTarget: self) { m in MainActor.assumeIsolated { m.recover(id, undo: undo) } }
        undo?.setActionName(undo?.isUndoing == true ? Text.recover : Text.delete)
    }

    /// Back in the list; an open chat stays open.
    func recover(_ id: UUID, undo: UndoManager?) {
        guard reached() else { return }
        restoreShown(id)
        tell(.recover, id)
        undo?.registerUndo(withTarget: self) { m in MainActor.assumeIsolated { if m.chat(id)?.status == nil { m.delete(id, undo: undo) } } }   // written to since, it works: not cut
        undo?.setActionName(undo?.isUndoing == true ? Text.delete : Text.recover)
    }

    /// The chat shown among the chats at once, not when the Mac's list comes; the list goes with it when it is open.
    private func restoreShown(_ id: UUID) {
        guard let i = deleted.firstIndex(where: { $0.id == id }) else { return }
        var c = deleted.remove(at: i)
        c.deleted = nil
        chats.insert(c, at: chats.firstIndex { !$0.pinned && $0.updated < c.updated } ?? chats.endIndex)
        if selection == .chat(id) { showsDeleted = false }
    }

    /// For good, after the user's answer to the question.
    func erase(_ ids: [UUID]) {
        guard reached() else { return }
        deleted.removeAll { ids.contains($0.id) }
        if case .chat(let open) = selection, ids.contains(open) { selection = nil }
        for id in ids {
            tell(.erase, id)
            // What was typed there and not sent goes too: nothing could reach it any more.
            for a in drafts.removeValue(forKey: .chat(id))?.attachments ?? [] { try? FileManager.default.removeItem(at: a.url.deletingLastPathComponent()) }
        }
    }

    private func tell(_ kind: Frame.Kind, _ id: UUID) {
        var f = Frame(kind)
        f.chat = id
        act(f)
    }

    /// Another model or effort for a chat; another provider only while it has no message (the Mac refuses otherwise).
    /// The live line's action at `index`, as a click on the Mac's link does (Turn Off, Continue).
    func statusAction(_ id: UUID, index: Int, words: String? = nil) {
        guard reached() else { return }
        var f = Frame(.statusAction)
        f.chat = id
        f.index = index
        // Its words too: a Mac that reads them presses that action even if the line changed since (RemoteServer).
        f.text = words
        act(f)
    }

    func setModel(_ id: UUID, model m: String? = nil, effort e: String? = nil) {
        guard reached() else { return }
        var f = Frame(.setModel)
        f.chat = id
        f.model = m
        f.effort = e
        // Changed on a copy and put back whole: reading `current` on the right of an assignment to one of its fields
        // is a second access to it during the first (an exclusivity crash).
        if var c = current, c.id == id {
            if let m {
                let info = model(m)
                c.model = m
                if let p = info?.provider { c.provider = p }
                c.modelName = info?.name ?? c.modelName
                c.effort = Self.effort(c.effort, for: info, fallback: defaultEffort)
            }
            if let e { c.effort = e }
            current = c
        }
        act(f)
    }

    /// Copy Chat with Steps (`work`) or Copy Chat: the Mac makes the Markdown, the phone's pasteboard gets it.
    func copy(_ id: UUID, work: Bool) {
        guard reached() else { return }
        var f = Frame(.copy)
        f.chat = id
        f.work = work
        session.send(f)
    }

    /// `limitsOnly`: the limits without the periods' tokens and dollars (a new chat's line under its title).
    func requestUsage(limitsOnly: Bool = false) {
        var f = Frame(.usage)
        if limitsOnly { f.text = "limits" }
        session.send(f)
    }

    /// The full text of every chat, on the Mac; asked a moment after the user stops typing.
    func search(_ query: String) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        searchTask?.cancel()
        searchQuery = q
        guard !q.isEmpty else { hits = []; hitsQuery = ""; return }
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            self?.sendSearch(q)
        }
    }

    private func sendSearch(_ q: String) {
        var f = Frame(.search)
        f.text = q
        f.on = showsDeleted ? true : nil
        session.send(f)
    }

    func stop() {
        guard let c = current, reached() else { return }
        var f = Frame(.stop)
        f.chat = c.id
        f.req = UUID()   // said again after a reconnect it is the same press, not a second one, which ends the helpers too
        act(f)
    }

    /// Send Now on a message queued on the Mac.
    func sendNow(_ queued: UUID) {
        guard let c = current, reached() else { return }
        var f = Frame(.sendNow)
        f.chat = c.id
        f.req = queued
        act(f)
    }

    /// Counts the user's sends, so the transcript goes to its end the moment the user sends (ChatScreen), not when the Mac's echo of
    /// the user's message arrives, which can come after the user has already scrolled up to read.
    private(set) var sends = 0

    /// Sends the route's draft: it leaves the field at once and stands over it until the Mac says it has it (Outbox.swift).
    /// `id`: a dictation's. Should its sound outlive the message on a full disk, it is heard again at the next launch, and the Mac
    /// takes an id once.
    func send(_ route: Route, model: String = "", effort: String = "", folder: String? = nil, id: UUID = UUID()) {
        guard let d = drafts[route], !d.isEmpty, (loadingFiles[route] ?? 0) == 0 else { return }
        drafts[route] = nil
        post(d, route, model: model, effort: effort, folder: folder, id: id)
    }

    private func post(_ d: Draft, _ route: Route, model: String, effort: String, folder: String?, id: UUID) {
        let o = Outgoing(id: id, route: route, draft: d, model: model, effort: effort, folder: folder, mac: macPin, follows: route == .new ? newAsked : nil)
        outgoing.append(o)
        if route == .new, newAsked == nil { newAsked = o.id }
        sends += 1
        found = nil
        // Written to, a chat in Recently Deleted is back: the Mac does it as the message comes, shown here at once.
        if case .chat(let id) = route { restoreShown(id) }
        pump()
    }

    /// The first message of the New Chat on the screen: the chat the Mac makes of it takes the user there (`created`). nil again when
    /// the user leaves the screen.
    @ObservationIgnored private var newAsked: UUID?

    /// New Chat's model, effort and folder («»: the Mac's working folder), chosen with a text not sent yet: they lived on the
    /// screen alone, so the text came back after a look at another chat and went to the default folder's agent.
    @ObservationIgnored var newPick: [String]? = UserDefaults.standard.stringArray(forKey: "newPick").flatMap { $0.count == 3 ? $0 : nil } {
        didSet { if newPick != oldValue { UserDefaults.standard.set(newPick, forKey: "newPick") } }
    }

    func outgoing(in route: Route) -> [Outgoing] { outgoing.filter { $0.route == route } }

    func isForThisMac(_ o: Outgoing) -> Bool { o.mac == nil || o.mac == macPin }

    /// Edit. One the Mac may have goes back to the field only when the Mac says that it never came, or the agent acted on both the
    /// first and the edited one; an older Mac cannot be asked.
    func canTakeBack(_ o: Outgoing) -> Bool { !isForThisMac(o) || o.cancel != true && (o.transmitted != true || session.macTakes.contains("takeBack")) }

    /// The one to go now: this Mac's, and not waiting for its chat to be made.
    private var next: Outgoing? { outgoing.first { isForThisMac($0) && $0.follows == nil } }

    /// The message whose files are going now, and how much of them the Mac has, in bytes.
    private(set) var uploaded: (id: UUID, done: Int, all: Int)? { didSet { ScreenAwake.set(.sending, uploaded != nil) } }
    @ObservationIgnored private var pumping: Task<Void, Never>?
    @ObservationIgnored private var answers: [UUID: CheckedContinuation<Void, Never>] = [:]

    /// One message at a time, in the order they were sent: its files, then itself, then the Mac's word that it has it.
    private func pump() {
        guard pumping == nil, phase == .live, next != nil else { return }
        pumping = Task { [weak self] in
            while let self, !Task.isCancelled, self.phase == .live, let next = self.next {
                await self.deliver(next)
            }
            if !Task.isCancelled { self?.pumping = nil }
        }
    }

    /// Counts the links that went live: an upload lives on the Mac as long as its link (RemoteServer.arrived).
    @ObservationIgnored private var links = 0
    /// The files the Mac has of the message asked again, on this link: asked again after 20 s without an answer, it went
    /// with every file uploaded anew each time, and the Mac kept each copy.
    @ObservationIgnored private var uploadedOnLink: (id: UUID, link: Int, ids: [UUID])?

    private func deliver(_ o: Outgoing) async {
        if o.cancel == true { await askBack(o); return }
        let d = o.draft
        var ids: [UUID] = []
        let sizes = d.attachments.map { ((try? FileManager.default.attributesOfItem(atPath: $0.url.path))?[.size] as? Int) ?? 0 }, all = sizes.reduce(0, +)
        uploaded = d.attachments.isEmpty ? nil : (o.id, 0, all)
        defer { uploaded = nil }
        if let u = uploadedOnLink, u.id == o.id, u.link == links, u.ids.count == d.attachments.count { ids = u.ids }
        for a in d.attachments where ids.count < d.attachments.count {
            guard FileManager.default.fileExists(atPath: a.url.path) else { _ = refused(o.id, Text.lostFile); return }
            let before = sizes.prefix(ids.count).reduce(0, +)
            do {
                ids.append(try await session.upload(a.url, name: a.name, file: a.id) { sent in
                    // Taken back meanwhile: no further piece goes.
                    guard !Task.isCancelled, let now = outgoing.first(where: { $0.id == o.id }), now.cancel != true else { return false }
                    uploaded = (o.id, before + sent, all)
                    return true
                })
            } catch {
                // Taken back while its files went again after a lost link: the Mac is asked whether it had it before.
                if outgoing.first(where: { $0.id == o.id })?.cancel == true { return }
                // The link went: it stays, and goes on the next one. The Mac could not take the file: back to the field.
                if phase == .live, !Task.isCancelled { _ = refused(o.id, error.localizedDescription) }
                return
            }
            uploaded = (o.id, before + sizes[ids.count - 1], all)
            guard outgoing.contains(where: { $0.id == o.id }) else { return }   // taken back meanwhile
        }
        guard phase == .live, !Task.isCancelled, outgoing.first(where: { $0.id == o.id })?.cancel != true else { return }
        var f: Frame
        switch o.route {
        case .chat(let id):
            f = Frame(.send)
            f.chat = id
        case .new:
            f = Frame(.new)
            // One gone from the Mac is the Mac's to refuse: one only taken out of its picker still works.
            f.model = o.model.isEmpty ? defaultModel : o.model
            f.effort = o.model.isEmpty ? defaultEffort : o.effort   // none from the Share sheet
            f.folder = o.folder
        }
        f.text = d.whole.trimmingCharacters(in: .whitespacesAndNewlines)
        f.uploads = ids
        f.req = o.id
        uploadedOnLink = (o.id, links, ids)
        guard let i = outgoing.firstIndex(where: { $0.id == o.id }) else { return }
        outgoing[i].transmitted = true
        session.send(f)
        Outbox.save(drafts: drafts, outgoing: outgoing)
        await answer(to: o)
    }

    /// Whether the Mac ever had a message whose `sent` never came: `takenBack` puts it into its field, `sent` says that it is there.
    private func askBack(_ o: Outgoing) async {
        guard phase == .live, !Task.isCancelled else { return }
        // Paired since with a Mac that cannot be asked: it goes on as before.
        guard session.macTakes.contains("takeBack") else {
            if let i = outgoing.firstIndex(where: { $0.id == o.id }) { outgoing[i].cancel = nil }
            return
        }
        var f = Frame(.takeBack)
        f.req = o.id
        session.send(f)
        await answer(to: o)
    }

    /// The answer, or the link's end; a Mac that says nothing for 20 s is asked again (it takes an id once).
    private func answer(to o: Outgoing) async {
        let waiting = Task { try? await Task.sleep(for: .seconds(20)); if !Task.isCancelled { self.answered(o.id) } }
        await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                if Task.isCancelled { c.resume() } else { answers[o.id] = c }
            }
        } onCancel: { Task { @MainActor in self.answered(o.id) } }
        waiting.cancel()
    }

    private func answered(_ id: UUID) { answers.removeValue(forKey: id)?.resume() }

    /// The Mac has it: its files here go.
    private func arrived(_ id: UUID) {
        if let i = outgoing.firstIndex(where: { $0.id == id }) {
            let had = outgoing.remove(at: i)
            // On disk before its files go, not in half a second: iOS ending the app between the two brought it back as unsent.
            Outbox.save(drafts: drafts, outgoing: outgoing)
            for a in had.draft.attachments { try? FileManager.default.removeItem(at: a.url.deletingLastPathComponent()) }
        }
        answered(id)
    }

    /// The Mac refused it, or its × took it back: into its field again, before anything typed since. False when it is not one of these.
    @discardableResult private func refused(_ id: UUID, _ why: String?) -> Bool {
        guard let i = outgoing.firstIndex(where: { $0.id == id }) else { return false }
        let o = outgoing.remove(at: i)
        if let why, !why.isEmpty { show(why) }
        // The next message of that New Chat is its first one now.
        let after = outgoing.indices.filter { outgoing[$0].follows == id }
        for j in after { outgoing[j].follows = j == after[0] ? nil : outgoing[after[0]].id }
        if newAsked == id { newAsked = after.first.map { outgoing[$0].id } }
        answered(id)
        if o.route == .new, !o.model.isEmpty { newPick = [o.model, o.effort, o.folder ?? ""] }
        putBack(o.draft, into: o.route)
        return true
    }

    /// Words into a field again, before anything typed since.
    func putBack(_ d: Draft, into route: Route) {
        guard !d.isEmpty else { return }
        guard var now = drafts[route], !now.isEmpty else { drafts[route] = d; return }
        // In front of what is there now: its last words go before the first quote typed since, or before the text.
        func join(_ b: String) -> String { [d.text, b].filter { !$0.isEmpty }.joined(separator: "\n\n") }
        if now.quotes.isEmpty { now.text = join(now.text) } else { now.quotes[0].above = join(now.quotes[0].above) }
        now.quotes = d.quotes + now.quotes
        now.attachments = d.attachments + now.attachments
        drafts[route] = now
    }

    /// What is in the field, taken out of it.
    func takeField(_ route: Route) -> Draft? { drafts.removeValue(forKey: route) }

    /// A dictation's words: after all that is in the field of the chat it was ended in, and with Send pressed, sent.
    func dictated(_ text: String, _ s: Spoken) {
        var route = s.route
        // Its chat went meanwhile: the words are not left where nobody comes.
        if case .chat(let id) = route, phase == .live, id != current?.id, chat(id) == nil { route = .new }
        // Not to New Chat's agent. And heard again after a launch, with something in the field that may not have been meant for it, its
        // words wait there for Send.
        let send = s.send && route == s.route && !(s.away && s.draft == nil && !(drafts[route]?.isEmpty ?? true))
        func said(_ d: Draft) -> Draft {
            var d = d
            if !text.isEmpty { d.text += (d.text.isEmpty || d.text.last?.isWhitespace == true ? "" : " ") + text }
            return d
        }
        if let d = s.draft {
            // It took the field with it when Send was pressed, all of it loaded (Send waits for that): what is typed or loading there
            // now is the next message's.
            if send, !said(d).isEmpty { post(said(d), route, model: s.model, effort: s.effort, folder: s.folder, id: s.id) } else { putBack(said(d), into: route) }
            return
        }
        if !text.isEmpty { drafts[route] = said(drafts[route] ?? Draft()) }
        if send, (loadingFiles[route] ?? 0) > 0 { sendLoaded[route] = s; return }
        if send { self.send(route, model: s.model, effort: s.effort, folder: s.folder, id: s.id) }
    }

    func takeBack(_ o: Outgoing) {
        guard let i = outgoing.firstIndex(where: { $0.id == o.id }), canTakeBack(outgoing[i]) else { return }
        guard outgoing[i].transmitted == true, isForThisMac(o) else { refused(o.id, nil); return }
        outgoing[i].cancel = true
        // Waiting for its answer now: asked at once.
        answered(o.id)
        pump()
    }

    /// A key in the field takes back the Send that waits for a photo.
    func typed(_ new: String, in route: Route) {
        if new != drafts[route]?.text ?? "" { sendLoaded[route] = nil }
        setText(new, in: route)
    }

    /// What the user types. A long text is a file before it comes here (ComposerField.swift, attachText).
    func setText(_ new: String, in route: Route) {
        let kept = filed(new, over: drafts[route]?.text ?? "", in: route)
        drafts[route, default: Draft()].text = kept
    }

    /// A text too long for the field, as a file beside the others: «Pasted Text <date>.txt», as on the Mac.
    func attachText(_ d: Data, to route: Route) {
        let load = beginLoading(route)
        Task {
            let url = await Task.detached(priority: .userInitiated) { () -> URL? in
                let url = Self.outboxSlot().appendingPathComponent(Self.pastedName())
                return (try? d.write(to: url, options: .atomic)) != nil ? url : nil
            }.value
            if let url { attach([url], load) } else { say(Text.pasteLost) }
            endLoading(load, lost: url == nil)
        }
    }

    private nonisolated static func pastedName() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "\(Text.pastedText) \(f.string(from: Date())).txt"
    }

    /// The text before a quote already placed.
    func setAbove(_ new: String, quote id: UUID, in route: Route) {
        func at() -> Int? { drafts[route]?.quotes.firstIndex { $0.id == id } }
        guard let i = at() else { return }
        let kept = filed(new, over: drafts[route]?.quotes[i].above ?? "", in: route)
        drafts[route]?.quotes[i].above = kept
    }

    /// `new` as it stays in the field. What reaches it long all the same (a keyboard's own clipboard, a share) goes to a file.
    private func filed(_ new: String, over old: String, in route: Route) -> String {
        guard new.utf8.count > old.utf8.count + LongText.limit, new.count > old.count + LongText.limit else { return new }
        let prefix = zip(old, new).prefix { $0 == $1 }.count
        let suffix = zip(old.dropFirst(prefix).reversed(), new.dropFirst(prefix).reversed()).prefix { $0 == $1 }.count
        let start = new.index(new.startIndex, offsetBy: prefix)
        let end = new.index(new.endIndex, offsetBy: -suffix)
        attachText(Data(new[start..<end].utf8), to: route)
        return String(new[..<start]) + String(new[end...])
    }

    /// A quote after what is typed so far; the field is then empty for the answer to it.
    func quote(_ text: String, in route: Route) {
        if reads(route) { return }   // no field to put it into
        let t = QuoteText.clean(text)
        guard !t.isEmpty else { return }
        var d = drafts[route] ?? Draft()
        d.quotes.append(Draft.Quoted(above: d.text.trimmingCharacters(in: .whitespacesAndNewlines), quote: t))
        d.text = ""
        drafts[route] = d
    }

    // MARK: - Attachments

    /// A new folder in the outbox for one file, so two files of the same name never meet.
    nonisolated static func outboxSlot() -> URL {
        let dir = Outbox.folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// What a loading brought, at the moment it was chosen.
    func attach(_ urls: [URL], _ l: Loading) { attach(urls, to: l.route, at: l.moment) }
    func attach(_ urls: [URL], to route: Route, at moment: PhoneDictation.Moment? = nil) {
        for u in urls {
            // Here, not after everything beside it was sent to the Mac.
            if ((try? u.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) > session.largest {
                try? FileManager.default.removeItem(at: u.deletingLastPathComponent())
                show(Text.tooBig(session.largest))
                hold(route)
                continue
            }
            // The same file again (a second press of Paste, a photo chosen twice) adds nothing, as on the Mac.
            // Two files of other names with the same bytes («en.json», «ru.json») are two; only a pasted text has a new name each time.
            // So does a pasted picture (DropIntake.name).
            let named = u.lastPathComponent, made = [Text.pastedText + " ", "Image 20"].contains(where: named.hasPrefix)
            if drafts[route]?.attachments.contains(where: { ($0.name == named || made) && SameFile.are($0.url, u) }) == true {
                try? FileManager.default.removeItem(at: u.deletingLastPathComponent())
                continue
            }
            drafts[route, default: Draft()].attachments.append(Attachment(url: u))
            if let m = moment ?? dictation.moment { dictation.added(u.lastPathComponent, at: m) }
        }
    }

    func remove(_ a: Attachment, from route: Route) {
        drafts[route]?.attachments.removeAll { $0.id == a.id }
        try? FileManager.default.removeItem(at: a.url.deletingLastPathComponent())
    }

    /// Shares in the app's list that could not be written to disk yet: their own copies stay until it is.
    @ObservationIgnored private var unfinished: [(record: URL, item: SharedItem)] = []

    /// What the Share extension left for the app: not sent, its files and text land in that chat's field, and the chat opens;
    /// sent out with no answer, it goes on as any message the Mac has not confirmed, under the same id.
    private func takeShared() {
        let waiting = ShareInbox.waiting().filter { w in !unfinished.contains { $0.record == w.record } }
        var taken: [(record: URL, item: SharedItem)] = []
        for (record, item) in waiting {
            var files: [Attachment] = []
            for f in item.files {
                let slot = Self.outboxSlot().appendingPathComponent(f.lastPathComponent)
                if (try? FileManager.default.copyItem(at: f, to: slot)) != nil { files.append(Attachment(url: slot)) }
            }
            // Not all of them (a full disk): the share waits whole for the next time.
            let there = item.files.filter { FileManager.default.fileExists(atPath: $0.path) }.count
            if there < item.files.count { show(Text.shareGone) }
            guard files.count == there else {
                for a in files { try? FileManager.default.removeItem(at: a.url.deletingLastPathComponent()) }
                show(Text.shareWaits)
                continue
            }
            taken.append((record, item))
            let here = item.mac == nil || item.mac == macPin
            if item.transmitted == true, let req = item.req {
                guard !outgoing.contains(where: { $0.id == req }) else { continue }
                var d = Draft(text: item.text)
                d.attachments = files
                let route: Route = item.chat.map { .chat($0) } ?? .new
                outgoing.append(Outgoing(id: req, route: route, draft: d, model: "", effort: "", folder: nil, mac: item.mac, transmitted: true))
                if here, route != .new { selection = route }
                continue
            }
            // A chat of a Mac no longer paired is not here.
            let route: Route = here ? item.chat.map { .chat($0) } ?? .new : .new
            var d = drafts[route, default: Draft()]
            d.attachments += files
            drafts[route] = d
            // Through the field's own way: a long text becomes a file, as a long paste does.
            // On the disk before the share's record goes, so not in the time of a task.
            let long = Data(item.text.utf8)
            let file = LongText.isLong(long) ? Self.outboxSlot().appendingPathComponent(Self.pastedName()) : nil
            if let file, (try? long.write(to: file, options: .atomic)) != nil { attach([file], to: route) }
            else if !item.text.isEmpty { setText(d.text.isEmpty ? item.text : d.text + "\n" + item.text, in: route) }
            selection = route
        }
        // Now, not in half a second: the share's own record goes after it.
        let saved = Outbox.save(drafts: drafts, outgoing: outgoing)
        for t in taken {
            // Held in memory now, so not taken twice in this run; on disk both ways until the list is written.
            if saved { ShareInbox.finish(t) } else { unfinished.append(t) }
        }
        if saved { unfinished.forEach(ShareInbox.finish); unfinished = [] }
        ShareInbox.sweep()
        pump()
    }

    // MARK: - Models

    func model(_ id: String) -> RemoteModel? { models.first { $0.id == id } }

    /// An effort the model takes: the same one, else the highest it has below it; "" for a model that takes none
    /// (the Mac's Catalog.effort, so the two pickers agree).
    static func effort(_ e: String, for m: RemoteModel?, fallback: String) -> String {
        guard let m, let lowest = m.efforts.first else { return "" }
        if m.efforts.contains(e) { return e }
        let all = ["low", "medium", "high", "xhigh", "max", "ultra"]
        guard let rank = all.firstIndex(of: e) else { return m.efforts.contains(fallback) ? fallback : lowest }
        return m.efforts.last { (all.firstIndex(of: $0) ?? 0) <= rank } ?? lowest
    }

    /// A provider as the Mac names it (UsageColors.swift, ProviderColors.name).
    static func providerName(_ p: String) -> String {
        switch p {
        case "claude": "Claude"
        case "gemini": "Antigravity"
        case "codex": "Codex"
        default: p.capitalized
        }
    }

    static func effortName(_ e: String) -> String {
        ["low": "Low", "medium": "Medium", "high": "High", "xhigh": "Extra High", "max": "Max"][e] ?? e.capitalized
    }
}
