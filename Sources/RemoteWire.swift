// What Ambo on the Mac and Ambo on the iPhone or iPad say to each other (the phone is the Mac app in
// another form factor, on the same local network). One file, Foundation only, compiled into
// both apps (the Mac's ./build takes Sources/*.swift; the iOS project lists this file by path), so the two sides can
// never disagree on a field.
//
// Transport (RemoteServer.swift): WebSocket over TLS 1.3 to the Mac, found by Bonjour (`_ambo._tcp`) or at the
// addresses it last had; the Mac's certificate is self-signed and the phone pins its SHA-256, given at pairing. Every
// text frame is one `Frame` as JSON; a binary frame is the bytes of the file announced by the `upload` frame just
// before it.
//
// The phone holds no settings and no chat files: what it shows is read from the Mac each time (models in the user's order,
// the chat list, a chat's text), so the two never diverge. It sees the chat as the Mac shows
// it: the prose, each run of work as the Mac's summary line with its steps, the files and pictures (fetched on demand);
// what runs now comes as the Mac's own live line («Running 0:42 · git status»). What needs the whole chat (Copy Chat with Steps with its work, search over every chat) runs on the Mac and comes
// back as its result.
//
// Recently Deleted (within version 2): its chats in a field of their own on `chats` (an older phone shows the list without them), `delete`
// puts a chat there, `recover` and `erase` take it out.
//
// Version 2: rename, pin, a chat's model and effort,
// Copy Chat with Steps and Copy Chat, search, the usage detail; an `error` about an upload names it (`upload`).
// Later the same day, still version 2 (only optional fields and a new kind a Mac answers): `unread` on each chat and the
// `unread` frame, `queued` on a chat frame. A side of version 1
// and a side of 2 say «update both» rather than misread each other.
// Still version 2 (optional fields, and new kinds only a new phone asks for: an older phone never
// sends `fetch`, so it never gets a `file`): the files a chat shows (`media` on a message: the user's attachments and the
// pictures the model puts in its Markdown), served on request in chunks (`fetch` → `file` + binary frames), only paths
// the chat itself references; and the model's work between its words (`runs` on a chat frame: the Mac's summary line
// per run of work and its steps, the phone's transcript the same as the Mac's).
// The lists of agents' sessions and of every session on disk (`agents`, `clearAgents`, `sessions`, `resumeSession`) went
// on 2026-12-19 with the lists themselves: a side that still sends one is dropped unanswered.
// Still version 2 (a field and kinds only a new side sends): the phone's diagnostics go to the Mac
// (`diag` with `lines` and `req` → `diagged` with `req`; Diag.swift, top). A Mac before it cannot decode the kind and
// drops the frame without an answer, so the phone keeps its lines; an older phone never sends one, so never gets
// `diagged`.
// Still version 2: a chat's helpers (the Mac's Helpers.swift). A phone that knows them asks with
// `helpers` (chat) and from then on gets `helpers` frames for the chat it shows (its helpers and background commands as
// RemoteAgent rows, `plain` for a command, `indent` for a helper's helper), on every change and every two seconds while
// one runs. An older
// phone never asks, so it never gets one; an older Mac drops the request (an unknown kind), and the phone shows no list.
// Still version 2 (optional fields and a kind only a new phone sends): a chat moves between providers
// `switchable` on chat and line frames (another provider's model may be chosen now),
// `actions` on them (the live line's action words: Turn Off, Continue on …), `statusAction` with `index` to press one,
// and `modelLine` on a message of the user's that went to another model than the turn before. An older phone ignores them and
// never sends `statusAction`; an older Mac drops that frame unanswered.
// Still version 2: Restart Session (ChatController.restartSession). `restartable` on chat and line
// frames says the chat has a CLI process to end, `tasks` how many of its background tasks would end with it (the
// phone asks first then, as the Mac does); `restart` (chat) ends it. Only a Mac that sends `restartable` gets
// `restart`, so an older Mac never sees the kind; an older phone ignores the field. A turn cut by Ambo's end shows on
// the phone through the line and its `actions` (Interrupted.swift: Turn Off, Continue), nothing new.
// Still version 2 (optional fields only): the «/» list (Slash.swift, compiled into the phone too):
// `commands` on a chat frame (its provider's skills and commands for its folder), sent again whenever it changes; and `compacted` on the message
// the quiet «Conversation compacted» mark follows. An older phone ignores them and shows what it showed before.
// Still version 2 (a field and kinds only a new side sends): the agents' debugging commands reach the phone
// (`ambo-cli tree --device`, `shot --device`). A phone that has them says so in `hello`
// (`caps` with «debug»); the Mac then asks with `debug` (req, text: what) and the phone answers `debugged` (req, and
// `text` for its interface tree or `bytes` for the picture of its window) or an `error` with the req. The phone answers
// only its paired Mac over this pinned link, only while the app is in front, and keeps nothing. The picture shows the user's
// chats; it goes from the user's phone to the user's Mac on the user's local network and nowhere else, which is where the chats come from
// anyway. A phone without `caps` is an older build: the Mac does not ask it, and the command says so.
// Still version 2 (kinds only a side that knows them gets): dictation on the phone. A phone that has it says «dictation» in
// `caps`; the Mac answers it with `dictates` (whether STT is there to recognise), at once and on every change. The phone records,
// sends the sound as it is said (`sound`: `upload` the dictation's id, `index` its first sample, `bytes` 16 kHz mono 16-bit little
// endian) and keeps the whole of it until the Mac answers `heard`; `soundEnd` says how many samples there are (`size`) and
// which files were added to the message while it was said (`added`; an older Mac passes over it). The Mac asks
// for what it lacks with `soundMore` (`index`: from which sample). Everything may be said twice: the Mac recognises an id once.
// Still version 2 (kinds only a side that knows them gets): what the Mac can do is in `caps` of its `welcome` («parts», «takeBack»; an
// older phone passes over it, an older Mac sends none and gets none of these kinds). «parts»: a file goes in pieces: `upload` with
// `index` asks how much of that id the Mac has; it answers `uploadMore` (`index`: from which byte) and gets the rest in binary
// frames of fileChunk, nothing announced between them, then answers `uploaded`; the id is the file's own, so after a lost link it goes
// on where it stopped. `uploadDrop` ends one; `fetchStop` ends a file on its way to the phone. «takeBack»: a message sent into a link
// that broke is taken back by its id (`takeBack`): `takenBack` when the Mac never had it (and takes it no more), else `sent` as ever.
import Foundation

enum RemoteWire {
    static let serviceType = "_ambo._tcp"
    /// Version of this file's shape; a phone and a Mac of different versions say so instead of misreading each other.
    static let version = 2
    /// The port Ambo listens on (Cinemac's MCP has 47615; nothing else of the user's uses this one). A test copy takes any free
    /// port and announces it by Bonjour and in its pairing payload.
    static let defaultPort: UInt16 = 47631
    /// A photo or file from the phone may be this big at most (a long screen recording is not what the composer is for).
    static let maxUpload = 200 * 1024 * 1024
    /// In parts nothing of it stands in memory: two gigabytes, a long film.
    static let maxInParts = 2 * 1024 * 1024 * 1024
    /// A file the Mac sends the phone may be this big at most (a phone that says «long» in its `caps` shows the megabytes and can stop it; another gets maxUpload); larger ones are refused
    /// with an `error` naming the request.
    static let maxFile = 2 * 1024 * 1024 * 1024
    /// A file comes in binary frames of this size (the last one shorter): the Mac reads and sends one at a time, so a
    /// big video never sits whole in either side's memory.
    static let fileChunk = 1024 * 1024
    /// The longest side of a picture's preview (`fetch` with `px`), in pixels: a phone column at 3× is about this wide.
    static let previewPixels = 1280
    /// A step's input, output or thinking is cut to this many characters on the wire (the whole of it stays on the
    /// Mac: Copy Chat with Steps); a long chat's frame would otherwise be megabytes.
    static let stepText = 3_000
}

/// A file a chat shows: one of the user's attachments, or a file the model put in its answer (Markdown `![…](/path)`).
struct RemoteFile: Codable, Sendable, Equatable, Hashable {
    var path: String         // absolute, on the Mac: what `fetch` asks for
    var name: String
    var size: Int?           // bytes; nil when the file is gone
    var stamp: String?       // changes whenever the file changes on disk (FileStamp); nil when gone
    var width: Double?       // a picture's size in points, for its proportions before any pixel arrives
    var height: Double?
    var src: String?         // a file in the answer: the link as its Markdown has it (where it stands in the text)
    var kind: String? = nil  // "audio" or "video": a sound plays in the text, a film shows its frame; nil otherwise
}

/// One step of the model's work as the Mac's transcript lists it (WorkSteps.swift, TranscriptWork.swift): a tool call
/// or a piece of thinking.
struct RemoteStep: Codable, Sendable, Equatable, Identifiable {
    var id: UUID
    var thinking: Bool
    var symbol: String       // SF Symbol name
    var verb: String         // «Ran», «Edited», «Thought»
    var detail: String       // one line: the command, the path, «for 6s» and the thinking's heading
    var failed: Bool
    var input: String?       // the whole call (or the thinking's text), cut at RemoteWire.stepText
    var output: String?
    // Added within version 2.
}

/// A run of work between two pieces of prose: the Mac's quiet summary line («Edited 1 file, ran 3 commands», «Thought
/// for 8s») and its steps. `after` is the shown message it follows (nil: at the top).
struct RemoteRun: Codable, Sendable, Equatable, Identifiable {
    var id: UUID             // its first step's
    var after: UUID?
    var summary: String
    var live: Bool           // the turn still runs and this is its last run
    var steps: [RemoteStep]
    var worked: Double?      // «Worked for …» when the turn ended on this run
}

/// Given once by the Mac (`ambo-cli devices pair`) and read by the phone (a file put in its container, or an
/// `ambo://pair?d=<base64url JSON>` link opened from a QR code): how to find and trust this Mac, and a one-time secret
/// that buys the phone its own lasting token.
struct PairingPayload: Codable, Sendable, Equatable {
    var v: Int = RemoteWire.version
    var mac: String          // the Mac's name as Sharing shows it («Jane's MacBook Pro»)
    var service: String      // the Bonjour service name this Mac's Ambo advertises
    var port: UInt16
    var hosts: [String]      // the Mac's local addresses when the payload was made, tried after Bonjour
    var pin: String          // SHA-256 of the Mac's certificate (DER), lowercase hex
    var secret: String       // one-time, valid for `expires`
    var expires: Date
}

/// A chat as the phone's list shows it.
struct RemoteChat: Codable, Sendable, Equatable, Identifiable {
    var id: UUID
    var title: String
    var provider: String     // "claude" | "gemini"
    var model: String        // model id
    var modelName: String    // as the Mac's picker names it
    var effort: String
    var updated: Date
    var preview: String      // the last message as one line
    var status: String?      // Thinking, Running, Writing, Working, Waiting, Paused till …; nil when idle
    var pinned: Bool
    var draft: Bool          // a kept draft, no message yet
    var archived: Bool       // always false since 2026-12-19 (no archive); a phone of an older build needs the field
    // Added within version 2: optional, so a phone built before it decodes the list unchanged and code that
    // makes a RemoteChat without it still compiles.
    var deleted: String? = nil // in Recently Deleted: what stands where the time does («29 days»; empty when it is kept for ever: the phone shows the time)
    var unread: Bool? = nil  // a turn ended unseen and the user has not opened the chat since (the Mac's Unread.swift)
}

/// A chat's helper or background command, as the list behind its live line shows it (the Mac's AgentList.swift).
struct RemoteAgent: Codable, Sendable, Equatable, Identifiable {
    var id: UUID
    var title: String
    var via: String          // how it was started: "ambo-cli new", "claude -p", "agy -p"
    var modelName: String
    var running: Bool
    var now: String          // what it does now («Running · git status»), or «Done · » and its last words
    var started: Date
    var ended: Date?
    // Added within version 2, for a chat's helpers (`helpers` frame).
    var plain: Bool? = nil   // a background command: no session to open
    var indent: Int? = nil   // a helper's helper stands under it
}

/// One message as the phone shows it: what was said (the work between messages comes apart, as `runs`).
struct RemoteMessage: Codable, Sendable, Equatable, Identifiable {
    var id: UUID
    var role: String         // "user" | "assistant"
    var text: String         // Markdown for the assistant
    var files: [String]      // attachments' file names (user messages)
    var quote: String?
    var date: Date
    var auto: Bool           // sent by the app itself (the resume after a limit)
    // Added within version 2.
    var media: [RemoteFile]? = nil   // the attachments (in `files` order) and the answer's pictures
    var worked: Double? = nil        // the turn ended here: «Worked for …»
    // Added within version 2.
    var modelLine: String? = nil     // the user's message went to another model than the turn before: its name (ModelLine)
    var compacted: Bool? = nil       // the provider compacted the conversation right after this message (the Mac's mark)
    var notDelivered: Bool? = nil    // the user's message the agent has not had, with nothing running to take it (ChatController.notDelivered): «Not Delivered» under it
}

/// A model the Mac's picker offers, in the user's order (Settings ▸ Models), with its efforts.
struct RemoteModel: Codable, Sendable, Equatable, Identifiable {
    var id: String
    var name: String
    var provider: String
    var efforts: [String]    // empty: the model takes no effort
    /// Marked «New» in the picker (Settings ▸ Models, NewModelRule.addAsNew); nil when not, and from an older Mac.
    var fresh: Bool? = nil
}

/// One window of a plan's limit, as the Mac's usage detail shows it (Usage.swift, LimitWindow).
struct RemoteLimitWindow: Codable, Sendable, Equatable, LimitFigures {
    var used: Double         // percent used, 0...100
    var resets: Date?
    var length: Double       // the window's length in seconds, for how much of it has passed
    var note: String?        // the provider's own sentence about it
}

/// What the Mac's and the phone's limits show of a window, in one place (Usage.swift's LimitWindow, RemoteLimitWindow).
protocol LimitFigures {
    var used: Double { get }
    var resets: Date? { get }
}

extension LimitFigures {
    /// A window no message has opened yet: no reset time to count down to and nothing used (agy's 1970 or floating
    /// reset, Claude Code's «0% used» with no «resets»). It starts with the first message (measured).
    var started: Bool { resets != nil || used > 0 }

    /// «46%»; a little use reads «<1%», not «0%», which looked like a figure not refreshed after a message
    /// («0 %» right after the first message of the window).
    var percent: String {
        let n = Int(used.rounded())
        return n == 0 && used > 0 ? "<1%" : "\(n)%"
    }
}

/// A share of a plan whose models draw on the same limits (Claude's plan, a week of one model family, Antigravity's
/// pools), named as the provider names it.
struct RemoteLimitPool: Codable, Sendable, Equatable {
    var name: String
    var models: [String]
    var fiveHour: RemoteLimitWindow?
    var week: RemoteLimitWindow?
    var fiveHourOff: Bool    // the provider says the 5-hour limit does not apply now
    var offNote: String?
}

/// One provider's limits; `pools` empty when nothing is known yet.
struct RemoteLimits: Codable, Sendable, Equatable {
    var provider: String     // "claude" | "gemini"
    var name: String         // Claude, Antigravity
    var pools: [RemoteLimitPool]
    var plan: String?        // what else the usage command says, verbatim
    var notes: String?
}

/// Claude's limits name a family («Fable»), its models a version too («Fable 5.2»).
enum ModelFamily {
    static func holds(_ family: String, _ model: String) -> Bool {
        let f = family.lowercased(), n = model.lowercased()
        return n == f || (n.hasPrefix(f + " ") && n.dropFirst(f.count + 1).allSatisfy { $0.isNumber || $0 == "." })
    }
}

extension RemoteLimits {
    /// The line under a chat's title for `model` (a display name), as the Mac makes it (Usage.swift, PlanLimits.pool and
    /// LimitPool.line): the pool whose list names the model, else the first; a week of the model's family beside the plan's own windows; a window past its reset left out. The
    /// phone's new chat shows it before its first message, so the limits are known before it is sent.
    func line(model: String?, at now: Date = Date()) -> String {
        let n = model?.lowercased()
        guard let main = pools.first else { return "" }
        var pool = pools.first(where: { p in n.map { m in p.models.contains { $0.lowercased() == m } } ?? false }) ?? main
        if main.models.isEmpty, let n, var p = pools.dropFirst().first(where: { $0.models.contains { ModelFamily.holds($0, n) } }) {
            p.fiveHour = p.fiveHour ?? main.fiveHour
            p.fiveHourOff = p.fiveHourOff || main.fiveHourOff
            if let all = main.week, all.used > (p.week?.used ?? -1) { p.week = all }
            pool = p
        }
        func live(_ w: RemoteLimitWindow?) -> RemoteLimitWindow? { w.flatMap { w in (w.resets.map { $0 > now } ?? true) ? w : nil } }
        let five: String? = pool.fiveHourOff ? nil : live(pool.fiveHour).map { "5h " + $0.percent }
        let week: String? = live(pool.week).map { "week " + $0.percent }
        return [five, week].compactMap { $0 }.joined(separator: " · ")
    }
}

/// Tokens and what they would cost at API prices; `priced` false when no request had an official price (tokens only).
struct RemoteTally: Codable, Sendable, Equatable {
    var tokens: Int
    var cost: Double
    var priced: Bool
}

/// One provider's spending in a period, in all and by model (largest first).
struct RemoteSpend: Codable, Sendable, Equatable {
    var provider: String
    var name: String
    var total: RemoteTally
    var models: [String]
    var byModel: [RemoteTally]
}

/// A period of the usage detail (24 Hours, 7 Days, 30 Days, All Time) with each provider's part.
struct RemotePeriod: Codable, Sendable, Equatable, Identifiable {
    var title: String
    var since: Date
    var providers: [RemoteSpend]
    var id: String { title }
}

/// A folder a new chat may work in (WorkingFolder.choices).
struct RemoteFolder: Codable, Sendable, Equatable, Hashable { var path: String; var name: String }

/// A chat that holds the searched words, with the words in their place.
struct RemoteHit: Codable, Sendable, Equatable, Identifiable {
    var id: UUID             // the chat
    var title: String
    var snippet: String      // one line around the first match (or the chat's last message when only the title matched)
    var archived: Bool       // always false, as RemoteChat's
    var updated: Date
    var place: String? = nil // added within version 2. Not a chat of the list: "deleted" (in Recently Deleted), "session" (on the disk, only read)
    // Added within version 2.
    var message: UUID? = nil // the message (or the step of work) that holds the words: the phone opens the chat there; nil: the title or a draft
}

/// A file added to the message while a dictation was being said, and the second of it.
struct AddedFile: Codable, Sendable, Equatable { var at: Double, name: String }

/// Everything either side sends, as one JSON object with `t` naming the kind and only that kind's fields set.
struct Frame: Codable, Sendable, Equatable {
    var t: Kind

    enum Kind: String, Codable, Sendable {
        // phone → Mac
        case pair        // secret, device → paired | error
        case hello       // token, device, v → welcome + chats | error (then the Mac closes)
        case open        // chat → chat (then live frames for it until another open) | error (chat: it is not on the Mac any more)
        case send        // chat, text, quote, uploads → sent (the chat's frames follow when it is the open one)
        case new         // model, effort, text, uploads → created, sent (the phone then opens it)
        case stop        // chat
        case upload      // upload (id), name, size; the next binary frame is the file → uploaded | error (upload)
        case uploadDrop  // upload: not wanted any more
        case fetchStop   // req: the file asked for is not wanted any more
        case takeBack    // req: a message whose `sent` never came → takenBack | sent (and created)
        case rename      // chat, title → chats (and chat for the open one)
        case pin         // chat, on
        case unread      // chat, on: true Mark as Unread, false Mark as Read (opening a chat with `open` reads it)
        case delete      // chat: into Recently Deleted (the phone asked first if the chat works)
        case recover     // chat: back from there
        case erase       // chat, in Recently Deleted: for good (the phone asked first)
        case setModel    // chat, model and/or effort (another provider only while nothing of the chat runs) → chat
        case statusAction // chat, index: the live line's action at that index, as a click on the Mac's link
        case sendNow     // chat, req (one of `queuedIDs`): Send Now on a queued message; only to a Mac that sent `queuedIDs`
        case restart     // chat: Restart Session, sent only while the Mac said `restartable`
        case copy        // chat, work: true everything (thinking, steps, paths), false the user's messages and the final answers
                         // → copied
        case usage       // → limits at once, spend once the logs are read
        case search      // text (`on`, the list shown, counts no more: every past chat is searched) → found (text echoed, so an answer to an older query is dropped)
        case commands    // model, folder: New Chat's «/» list → commands (the same two, commands), again when it changes; an older
                         // Mac or phone drops the frame
        case helpers     // chat → helpers for that chat (the open one) on every change; Mac → phone: chat, agents
        case fetch       // chat, path, req, px (a picture's preview of at most px pixels; none: the file itself)
                         // → file, then its bytes in binary frames | error (req)
        case diag        // lines, req: the phone's own diagnostics, JSON Lines as its Diag wrote them → diagged (req)
        case sound       // upload, index, bytes: a piece of a dictation
        case soundEnd    // upload, size, added: all of it was said → heard | soundMore
        case soundDrop   // upload: thrown away
        case debugged    // req, text or bytes: the answer to the Mac's `debug`
        // Mac → phone
        case sent        // req: the Mac has the message (send, new) and it is in its chat's file; a request already taken
                         // is answered again and not done again, so the phone may repeat one whose answer it never got
        case paired      // token
        case welcome     // mac, models, model, effort, v
        case chats       // chats, deleted, keepNote: the whole list and Recently Deleted, sent again on every change
        case chat        // chat, title, model, modelName, provider, effort, pinned, messages, streaming, line, busy, limits
        case delta       // chat, text: more of the streaming answer
        case line        // chat, line, busy, limits: the live line («Running 0:42 · git status») and the limits line
        case created     // chat
        case uploaded    // upload (id), name
        case uploadMore  // upload, index: the file's bytes from there on are wanted
        case takenBack   // req: the Mac never had it and will not take it now
        case copied      // chat, work, text: the Markdown, for the phone's pasteboard
        case limits      // usage: both providers' limits (also sent by itself whenever they change)
        case spend       // periods: tokens and dollars per period and provider
        case found       // text (the query), hits
        case file        // req, path, name, size (bytes that follow), stamp; then binary frames of RemoteWire.fileChunk
                         // until `size` bytes came (none for an empty file)
        case diagged     // req: the `diag` frame's lines are in the Mac's log; the phone may forget them
        case debug       // req, text: «tree», «tree-full», «tree-json» (the interface as text) or «shot» (the window
                         // as PNG) → debugged (req) | error (req); only to a phone whose hello had «debug» in `caps`
        case dictates    // on: STT is on the Mac and has a model; only to a phone whose hello had «dictation» in `caps`
        case soundMore   // upload, index: the sound from that sample on is wanted
        case heard       // upload, text: what was said; on = false: not recognised, `text` is empty
        case error       // text; upload, chat or req when it is about one; v when the two versions do not match
    }

    var v: Int?
    var token: String?
    var secret: String?
    var device: String?
    var mac: String?
    var chat: UUID?
    var text: String?
    var quote: String?
    var uploads: [UUID]?
    var upload: UUID?
    var name: String?
    var size: Int?
    var model: String?
    var effort: String?
    var title: String?
    var models: [RemoteModel]?
    /// How the picker is laid out (PickerLayout raw value: «provider», «list»); the models come in the picker's order.
    /// nil from an older Mac: grouped by provider in the order the models come.
    var pickerLayout: String?
    var folders: [RemoteFolder]?  // welcome: what New Chat may work in, the working folder first (absent from an older Mac)
    var folder: String?      // new: the chosen one's path; nil: the working folder
    var chats: [RemoteChat]?
    var messages: [RemoteMessage]?
    var streaming: String?
    var line: String?
    var busy: Bool?
    var limits: String?
    // version 2
    var on: Bool?
    var work: Bool?
    var provider: String?
    var modelName: String?
    var pinned: Bool?
    var usage: [RemoteLimits]?
    var periods: [RemotePeriod]?
    var hits: [RemoteHit]?
    var deleted: [RemoteChat]?
    var keepNote: String?    // the line over Recently Deleted: how long it keeps a chat
    // added within version 2; a phone that does not know them ignores them
    var queued: [String]?    // chat: the user's messages waiting for the running reply to end (Follow-up behavior: Queue)
    var queuedIDs: [UUID]?   // chat: the same messages' ids, from a Mac that takes `sendNow`
    var runs: [RemoteRun]?   // chat: the model's work, run by run
    var req: UUID?           // fetch, file, error: which request
    var path: String?        // fetch, file
    var px: Int?             // fetch: a preview's longest side
    var stamp: String?       // file: the version sent
    // added within version 2
    var agents: [RemoteAgent]?  // helpers
    var lines: [String]?     // diag: one JSON object per line, as the phone's Diag wrote them
    // added within version 2
    var actions: [String]?   // chat, line: the live line's action words, in order; nil or empty: none
    var switchable: Bool?    // chat, line: another provider's model may be chosen now
    var reads: Bool?         // chat: a session a search found, to be read and copied; nothing is sent into it (PastSessions.swift)
    var restartable: Bool?   // chat, line: the chat has a CLI process Restart Session would end
    var tasks: Int?          // chat, line: its background tasks running now, which a restart ends (the phone asks first)
    var index: Int?          // statusAction: which of `actions`
    // added within version 2 (later, the «/» list)
    var commands: [SlashEntry]? // chat, commands: its provider's own skills and commands as the «/» list offers them
    var bytes: Data?         // debugged (not `data`: Frame.data() is the encoded frame)
    // added within version 2 (the agents' debugging commands)
    var caps: [String]?      // hello: what this phone answers beyond the version («debug»); welcome: what this Mac takes («parts», «takeBack»)

    var added: [AddedFile]?  // soundEnd

    init(_ t: Kind) { self.t = t }

    static func error(_ text: String, upload: UUID? = nil, chat: UUID? = nil, req: UUID? = nil) -> Frame {
        var f = Frame(.error); f.text = text; f.upload = upload; f.chat = chat; f.req = req; return f
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .millisecondsSince1970
        return e
    }()
    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .millisecondsSince1970
        return d
    }()

    func data() -> Data { (try? Frame.encoder.encode(self)) ?? Data() }
    static func from(_ data: Data) -> Frame? { try? decoder.decode(Frame.self, from: data) }
}

extension PairingPayload {
    /// `ambo://pair?d=…`: the payload as base64url JSON, for a QR code or a link.
    var link: URL? {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .millisecondsSince1970
        guard let d = try? enc.encode(self) else { return nil }
        let b = d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return URL(string: "ambo://pair?d=" + b)
    }

    init?(link: URL) {
        guard link.scheme == "ambo", link.host == "pair",
              let item = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "d" }),
              var b = item.value else { return nil }
        b = b.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b.count % 4 != 0 { b += "=" }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .millisecondsSince1970
        guard let d = Data(base64Encoded: b), let p = try? dec.decode(PairingPayload.self, from: d), p.nearby else { return nil }
        self = p
    }

    /// Every address names a place on the person's own networks. Any page or app can open a pairing link, and the pin it
    /// carries is its own, so a link naming a server on the internet would have the phone send every message there.
    /// A loopback address is passed over, not refused: a test copy's payload names 127.0.0.1 for the simulator, and a
    /// real device dials only nearby hosts (MacLink), so it never reaches a program on the phone itself.
    var nearby: Bool { hosts.allSatisfy { Self.nearby($0) || Self.loopback($0) } }

    /// 127.0.0.0/8 or ::1.
    static func loopback(_ host: String) -> Bool {
        var h = host.lowercased()
        if h.hasPrefix("["), h.hasSuffix("]") { h = String(h.dropFirst().dropLast()) }
        var v4 = in_addr()
        if inet_pton(AF_INET, h, &v4) == 1 { return UInt32(bigEndian: v4.s_addr) >> 24 == 127 }
        var v6 = in6_addr()
        return inet_pton(AF_INET6, h, &v6) == 1 && h == "::1"
    }

    /// The Mac is reached on the local network or over Tailscale: private IPv4 (10/8, 172.16/12, 192.168/16), link-local
    /// (169.254/16, fe80::/10), Tailscale's 100.64/10 and its fd7a:115c:a1e0::/48 within the unique local fc00::/7, or a
    /// name under .local (Bonjour) or .ts.net (Tailscale). Loopback only in the simulator, where the test copy is on the
    /// same Mac.
    static func nearby(_ host: String) -> Bool {
        var h = host.lowercased()
        if h.hasPrefix("["), h.hasSuffix("]") { h = String(h.dropFirst().dropLast()) }
        if let zone = h.firstIndex(of: "%") { h = String(h[..<zone]) }   // fe80::1%en0
        var v4 = in_addr()
        if inet_pton(AF_INET, h, &v4) == 1 {
            let a = UInt32(bigEndian: v4.s_addr)
            let b0 = a >> 24, b1 = (a >> 16) & 0xff
            #if targetEnvironment(simulator)
            if b0 == 127 { return true }
            #endif
            return b0 == 10 || (b0 == 172 && (16...31).contains(b1)) || (b0 == 192 && b1 == 168)
                || (b0 == 169 && b1 == 254) || (b0 == 100 && (64...127).contains(b1))
        }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, h, &v6) == 1 {
            let b0 = v6.__u6_addr.__u6_addr8.0, b1 = v6.__u6_addr.__u6_addr8.1
            #if targetEnvironment(simulator)
            if h == "::1" { return true }
            #endif
            return (b0 & 0xfe) == 0xfc || (b0 == 0xfe && (b1 & 0xc0) == 0x80)
        }
        if h.hasSuffix(".") { h.removeLast() }
        // A name of letters, digits, hyphens and dots only: anything else is not a host this Mac would give.
        guard !h.isEmpty, h.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == ".") }) else { return false }
        return h.hasSuffix(".local") || h.hasSuffix(".ts.net")
    }
}
