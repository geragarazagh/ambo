// ambo-cli: the chats, the window and every setting from a terminal or a language model (full command-line control
// beside the window, nothing beyond what the app does). Run as ambo-cli (a symlink to Ambo.app/Contents/MacOS/Ambo, wherever it
// lies) or as Ambo with a command; `ambo-cli --help` lists the commands.
//
// Reads (list, search, cat, wait, status, a setting asked without a value) go to the running app, so they see what it
// holds in memory (a new chat not yet written, a turn running); with the app not running they read the chat files and
// its defaults, writing nothing. Everything that changes a chat, a setting or a window is done by the app itself,
// started in the background when it does not run: the app holds every chat in memory and writes them whole, so a chat
// file changed behind its back would be overwritten by its next save.
import AppKit

let cliName = "ambo-cli"

/// The app bundle this binary belongs to, found through the real executable path: run by name from PATH (a symlink)
/// argv[0] is the bare name.
let appBundle: Bundle = {
    let real = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).resolvingSymlinksInPath()
    let appURL = real.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return Bundle(url: appURL) ?? .main
}()

/// A test copy by its Info.plist, or by its name alone: a bundle a failed build left without Info.plist had no id and
/// no AmboTestBuild, so its CLI took the real Ambo's port, and a test's `new` and `stop --force` reached the real app
/// (a chat made in it, Ambo quit under the user).
private let isTestCopy = appBundle.object(forInfoDictionaryKey: "AmboTestBuild") as? Bool == true
    || appBundle.bundleURL.lastPathComponent == "Ambo Test.app"
private let bundleID = appBundle.bundleIdentifier ?? (isTestCopy ? "com.geragaraza.ambo.test" : "com.geragaraza.ambo")
/// Per bundle id, so a test copy (TEST=1 ./build, com.geragaraza.ambo.test) answers its own CLI, never the real app; a test
/// copy also per data folder, so builders testing side by side each reach their own copy (one builder's CLI
/// sent a chat into another's running self-test, as every copy shared one port).
private let portName: String = {
    guard isTestCopy else { return bundleID + ".cli" }
    let dir = ProcessInfo.processInfo.environment["AMBO_DATA_DIR"] ?? ""
    // FNV-1a of the folder's path: stable across processes (Swift's hashValue is seeded per process).
    let h = dir.utf8.reduce(UInt64(0xcbf29ce484222325)) { ($0 ^ UInt64($1)) &* 0x100000001b3 }
    return bundleID + ".cli." + String(h, radix: 36)
}()

/// The process macOS holds responsible for `pid` (the one its privacy grants and prompts are keyed to), or nil where
/// the system does not say. A private call, looked up at run time: there is no public one.
func responsibleProcess(_ pid: pid_t) -> pid_t? {
    typealias Lookup = @convention(c) (pid_t) -> pid_t
    guard let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
    let r = unsafeBitCast(f, to: Lookup.self)(pid)
    return r > 0 ? r : nil
}

/// Launched as its own app (Finder, the Dock, `open`), not by a terminal or script: launchd is the parent. Not asked
/// of the responsible process: Terminal.app starts its shells disclaimed, so there every command it runs is held
/// responsible for itself and a plain `ambo-cli list` was refused. Who may ask what is the server's check
/// (CommandServer.insideApp, refusal), not this one.
private func answersForItself() -> Bool {
    getppid() == 1
}

private func fail(_ s: String) -> Never {
    FileHandle.standardError.write(Data((s.hasSuffix("\n") ? s : s + "\n").utf8))
    exit(1)
}

private func emit(_ data: Data) -> Never {
    FileHandle.standardOutput.write(data)
    exit(0)
}

private let usage = """
Usage: \(cliName) list [--unread] [--deleted] [--json]   chats in the sidebar's order: number, id, title, model/effort,
                                                last activity, marks (the status: thinking, running, writing, working,
                                                waiting or paused till HH:MM; unread, draft, pinned, resumes,
                                                interrupted: a turn cut by Ambo's end, waiting for Continue);
                                                --unread only the unread ones; --deleted: Recently Deleted
                                                instead (numbered after the chats)
                                                (--json also gives the question the last answer ends with)
       \(cliName) search TEXT [--deleted] [--json]   every past chat where one message, with the title, holds every word of TEXT,
                                                in any order, in what it says or in the names of its files, as the
                                                window's search; words in quotes are one piece. First the chats, then
                                                Recently Deleted, then what was said in the sessions on this Mac that no chat holds
                                                (Claude Code, Antigravity, Codex; marked «session», number 0: cat, copy
                                                and open take their id), each with the line found under it.
                                                --deleted: in Recently Deleted alone
       \(cliName) cat CHAT [--conversation]     the chat as Markdown, as Copy Chat with Steps (with --conversation as
                                                Copy Chat: your messages and each turn's final answer only)
       \(cliName) copy CHAT [--conversation]    puts that Markdown on the clipboard
       \(cliName) new [--model M] [--effort E] [--folder PATH] [TEXT | -]   a new chat with TEXT (- reads standard input) as its
                                                first message: prints its id; it stands in the list as any chat. No
                                                TEXT: File > New Chat in the window, a chat of yours
       \(cliName) helpers CHAT [--json]         the helpers (subagents) the chat's turns started, from their transcripts on
                                                disk, oldest first: number, id, status (running, done, stopped; open when
                                                Ambo is not running and it did not finish), type, model, title, started
       \(cliName) helpers CHAT HELPER [--conversation]   that helper (its number, id or a start of it, or its
                                                title) as Markdown, as cat
       \(cliName) send CHAT TEXT|- [--attach FILE]... [--quote TEXT] [--wait [--timeout SECONDS]]   sends a message; during a
                                                turn it steers it, or waits in the chat's queue with follow-up at queue;
                                                --wait waits for the turn's end and prints the answer, as wait does
       \(cliName) queue CHAT [--clear | --send]  the messages waiting for the chat's running reply, one per line (newlines as
                                                \\n); --clear takes them all off; --send sends the oldest now, as its
                                                agent's own Send Now does
       \(cliName) wait CHAT [--timeout SECONDS]  waits until the chat's turn ends; prints the answer to its last message
                                                (the error, if the turn ended in one or was cut or stopped, to
                                                standard error, exit 1)
       \(cliName) interrupt CHAT                stops the running turn (Chat > Stop)
       \(cliName) restart CHAT [--force]       ends the chat's CLI process, for one that ignores Stop (the
                                                composer's second Stop); the running turn ends as stopped, the next message resumes the
                                                session. While its background tasks run it refuses and says so, --force
                                                stops them
       \(cliName) continue CHAT                the line's Continue: after a turn cut by Ambo's end, sends the app's own
                                                «Continue from where you left off.» now
       \(cliName) open CHAT [--new-window]      shows the chat in the main window, or in a window of its own
       \(cliName) rename CHAT NAME              renames a chat
       \(cliName) chat-folder CHAT [PATH]        prints or sets the folder the chat's models work in (a new chat takes the
                                                working folder at its first message)
       \(cliName) pin|unpin CHAT...
       \(cliName) read|unread CHAT...          Mark as Read / Mark as Unread (a chat turns unread by itself when a turn
                                                ends while it is not on screen, read when it is opened)
       \(cliName) delete [--permanently] CHAT...   moves chats to Recently Deleted (their work stops; it asks nothing), where
                                                they stay as long as keep-deleted says. --permanently: for good, from the
                                                list or from there, with the session its CLI keeps on this Mac
       \(cliName) recover CHAT...               brings chats back from Recently Deleted (a message sent to one does too)
       \(cliName) keep-deleted [1|7|30|forever] [--force]   prints or sets the days Recently Deleted keeps a chat (Settings >
                                                Chats); refuses a time that would delete chats for good at once, unless
                                                --force
       \(cliName) filter [chats|deleted]       prints or sets which list the main window's sidebar shows
       \(cliName) model CHAT [MODEL]            prints or sets the chat's model; another provider's
                                                only before its first message
       \(cliName) compact CHAT                  asks the chat's provider to compact its conversation, as the line's Compact does
                                                (Claude: «/compact»; the transcript keeps every message); refused while it
                                                works, before its first answer, or on a provider with no compaction to ask for
       \(cliName) commands CHAT|--provider P [--json]   what the composer's / list offers: the provider's own skills
                                                and commands (name, description, argument hint) as its CLI last reported
                                                them for the chat's folder (P: antigravity, claude, codex)
       \(cliName) effort CHAT [EFFORT]          prints or sets its effort: low medium high xhigh max (Codex also ultra), as far as the model takes
       \(cliName) cancel-resume CHAT            cancels the automatic continue after a usage limit
       \(cliName) models [--json]               every model in the order Settings > Models lists it: id, name, shown or
                                                hidden, efforts
       \(cliName) models show|hide MODEL...     shows or hides models in the composer's picker (Settings > Models)
       \(cliName) models order MODEL...         puts these models first, in this order; the rest keep theirs after them
       \(cliName) models group [provider|none]  prints or sets the picker's grouping: a section per provider, or one list
       \(cliName) models providers [PROVIDER...]   prints the providers' order in the grouped picker, or puts these
                                                first, in this order: antigravity claude codex
       \(cliName) models newer [replace|new|unchecked]   prints or sets what a newer model does: takes the older one's
                                                place, joins the picker marked New, or joins the list unchecked
       \(cliName) text-size [PERCENT]           prints or sets the text size: 75 85 100 115 125 150 175 200
       \(cliName) work [expand|collapse]        prints or sets whether every turn's work shows open (View > Expand All)
       \(cliName) sidebar [on|off]              prints or sets whether the main window shows the chat list
       \(cliName) send-with [return|command-return]   prints or sets which Return sends (Settings > Chats); the other
                                                makes a new line, as Shift-Return always does
       \(cliName) keep-awake [off|on|lid]       prints or sets Keep Mac awake (Settings > General): on keeps it from
                                                sleeping while Ambo is open, lid also with the lid closed
       \(cliName) follow-up [steer|queue]        prints or sets Follow-up behavior (Settings > Chats): what a message
                                                sent while a reply runs does: steer goes into it at once, queue waits for
                                                its end and is sent as the next turn
       \(cliName) tools [auto on|off | check | update claude|codex|gemini]   the providers' command-line tools
                                                (Settings > Accounts): version, the maker's newest, state; auto prints
                                                or sets Update automatically; check asks the makers now; update
                                                installs the newest
       \(cliName) idle-compact [expire|come-back|never]   what happens to a Claude chat left idle with a large context:
                                                expire compacts it just before the prompt cache ends, as Claude Code
                                                does in a terminal (the default); come-back compacts before the next
                                                message once you are back; never leaves it (Settings > Chats)
       \(cliName) compact-long [automatic|ask|never]   what happens to a long chat (Settings > Chats): automatic, its
                                                provider compacts it when nearly full; ask (the default) also offers
                                                Compact before that; never neither, and Claude Code's own is off
       \(cliName) auto-continue [on|off]         prints or sets whether a chat a usage limit stopped goes on by itself
                                                at the reset (Settings > Chats; on by default)
       \(cliName) folder [PATH]                 prints or sets the working folder new chats run in (Settings > General);
                                                a chat keeps the folder of its first turn
       \(cliName) save-to [PATH|ask]            prints or sets where Save in a file's menu puts the copy (Settings > General;
                                                Downloads by default); ask: a save panel for each file
       \(cliName) dock-bounce [on|off]          prints or sets whether the Dock icon bounces while a chat is unread and
                                                Ambo is in the background (Settings > General; off by default)
       \(cliName) show | hide                   shows the main window / hides the app
       \(cliName) start | stop [--force]        starts Ambo in the background / quits it; while chats work (a turn or
                                             background tasks) stop refuses and says
                                             so, --force quits and stops them
       \(cliName) devices [--json]              the iPhones and iPads paired with Ambo on this Mac: id, name, paired, last seen, connected
       \(cliName) devices pair [--link]         a one-time pairing payload (JSON) for Ambo on an iPhone or iPad, valid 10 minutes;
                                                --link prints it as an ambo://pair link (for a QR code)
       \(cliName) devices revoke DEVICE         takes a device off (its id, a start of it, or its name); it is disconnected at once
       \(cliName) devices name DEVICE NAME      names a device («Anna's iPhone»)
       \(cliName) update                       Check for Updates…, answered by the command: installs what it finds and Ambo
                                                opens again; while chats work it only downloads, and the update goes in by
                                                itself once none does
       \(cliName) tree [--json] [--full]          the interface as text, for agents: each shown window and what a person could
                                                name in it (roles, labels, values cut to a line, frames in the window's
                                                points, focused / disabled / selected), a text view with the text in sight;
                                                --full gives values whole. Read when asked, nothing kept
       \(cliName) shot PNG                       the app's shown windows drawn into a picture from the views themselves
                                                (nothing appears on a screen, no Screen Recording permission)
       \(cliName) tree|shot --device DEVICE …    the same from a paired iPhone or iPad (its name or id) over its link,
                                                while Ambo is open in front there; the tree is empty
                                                unless VoiceOver or a UI test runs on it: use shot
       \(cliName) rewind on|off|status          the main window's last minute kept as pictures for a bug report (off by
                                                default; kept across launches): a frame only when the window drew, at most
                                                4 a second, at 1 pixel a point; status says since when and how much it holds
       \(cliName) rewind save DIR               writes the last minute to DIR (one with no index.json in it): 0001.jpg … and index.json (each frame's
                                                time, the app's last marked operation, how long it took to draw)
       \(cliName) diag tail [N] [--json] [--full]   the last N lines (20) of the diagnostics log (stalls, launches, the
                                                phone's lines), one a line; --json as written, --full values whole
       \(cliName) diag path                      the folder of the log (a file a day, kept seven days)
       \(cliName) diag mark TEXT                 a line of your own in the log («it just glitched»); with rewind on, the
                                                minute before it is saved beside the log too (its folder is printed)
       \(cliName) status [--json]               version, running, windows, every setting, chats, the plans' limits
       \(cliName) --version | --help

CHAT is a number from list, an id (or its first 8 or more characters),
or a title (exact, then any case). Numbers follow the list's order, which changes as chats get new messages: scripts
use ids. MODEL is an id or a name from models (opus, «Gemini 4 Neon»).

What runs with Ambo's privacy permissions or shows its window is taken only from inside Ambo, its chats'
agents: send, new TEXT, continue, shot, tree, rewind on|save, folder PATH, chat-folder CHAT
PATH, tools update, devices pair.
"""

/// The usage lines of one command, for a wrong call of it; an unknown command gets a pointer to --help.
private func usage(of cmd: String) -> String {
    let lines = usage.components(separatedBy: "\n")
    var out: [String] = [], inside = false
    for l in lines {
        let t = l.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("Usage: ") || t.hasPrefix(cliName + " ") {
            let words = t.replacingOccurrences(of: "Usage: ", with: "").split(separator: " ")
            // «show | hide», «start | stop»: the names after a spaced bar are the command's too.
            var names = words.count > 1 ? words[1].split(separator: "|") : []
            var i = 1
            while i + 2 < words.count, words[i + 1] == "|" { names.append(words[i + 2]); i += 2 }
            inside = names.contains { $0 == cmd }
        } else if t.isEmpty || !l.hasPrefix(" ") { inside = false }
        if inside { out.append(t.hasPrefix("Usage: ") ? String(t.dropFirst(7)) : t) }
    }
    return out.isEmpty ? "\(cliName): unknown command \(cmd) (\(cliName) --help)." : "Usage: " + out.joined(separator: "\n       ")
}

/// Flags the app itself takes; anything else that starts with -- is refused without a window.
private let guiFlags: Set<String> = ["--background"]

// MARK: arguments

/// A command with its arguments checked: positional words, flags, options with values.
struct CLICall {
    var cmd: String
    var words: [String] = []
    var flags: Set<String> = []
    var values: [String: [String]] = [:]
    func value(_ k: String) -> String? { values[k]?.last }

    /// A path as the caller of the command means it, from its own folder.
    private static func fromHere(_ path: String) -> String {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.path
    }

    /// What each command takes: how many words (min, max; nil = any), its flags and its options with a value.
    private static let shapes: [String: (min: Int, max: Int?, flags: Set<String>, options: Set<String>)] = [
        "list": (0, 0, ["--json", "--unread", "--deleted"], []),
        "helpers": (1, 2, ["--json", "--conversation"], []),
        "search": (1, 1, ["--json", "--deleted"], []),
        "cat": (1, 1, ["--conversation", "--without-work"], []),     // --without-work: its former name
        "copy": (1, 1, ["--conversation", "--without-work"], []),
        "new": (0, 1, [], ["--model", "--effort", "--folder"]),
        "send": (2, 2, ["--wait"], ["--attach", "--quote", "--timeout"]),
        "wait": (1, 1, [], ["--timeout"]),
        "interrupt": (1, 1, [], []),
        "restart": (1, 1, ["--force"], []),
        "continue": (1, 1, [], []),
        "open": (1, 1, ["--new-window"], []),
        "rename": (2, 2, [], []),
        "chat-folder": (1, 2, [], []),
        "read": (1, nil, [], []), "unread": (1, nil, [], []),
        "pin": (1, nil, [], []), "unpin": (1, nil, [], []),
        "delete": (1, nil, ["--permanently"], []), "recover": (1, nil, [], []),
        "keep-deleted": (0, 1, ["--force"], []), "filter": (0, 1, [], []),
        "model": (1, 2, [], []),
        "effort": (1, 2, [], []),
        "cancel-resume": (1, 1, [], []),
        "compact": (1, 1, [], []),
        "commands": (0, 1, ["--json"], ["--provider"]),
        "models": (0, nil, ["--json"], []),
        "text-size": (0, 1, [], []),
        "work": (0, 1, [], []),
        "sidebar": (0, 1, [], []),
        "send-with": (0, 1, [], []),
        "keep-awake": (0, 1, [], []),
        "dock-bounce": (0, 1, [], []),
        "folder": (0, 1, [], []),
        "save-to": (0, 1, [], []),
        "follow-up": (0, 1, [], []),
        "idle-compact": (0, 1, [], []),
        "compact-long": (0, 1, [], []),
        "auto-continue": (0, 1, [], []),
        "tools": (0, 2, [], []),
        "queue": (1, 1, ["--clear", "--send"], []),
        "show": (0, 0, [], []), "hide": (0, 0, [], []), "start": (0, 0, [], []), "stop": (0, 0, ["--force"], []),
        "status": (0, 0, ["--json"], []),
        "update": (0, 0, ["--poll"], []),   // --poll: the command's own follow-up call for the check's next lines
        "devices": (0, 3, ["--json", "--link"], []),
        "shot": (1, 1, ["--tasks"], ["--device"]),
        "tree": (0, 0, ["--json", "--full"], ["--device"]),
        "rewind": (1, 2, [], []),
        "diag": (1, 2, ["--json", "--full"], []),
    ]
    static var commands: Set<String> { Set(shapes.keys) }

    /// nil when the call is not one the command takes. A word «--» ends the flags (a title that starts with «--»).
    static func parse(_ args: [String]) -> CLICall? {
        guard let cmd = args.first, let shape = shapes[cmd] else { return nil }
        var c = CLICall(cmd: cmd)
        var i = 1, plain = false
        while i < args.count {
            let a = args[i]
            if !plain, a == "--" { plain = true; i += 1; continue }
            if !plain, a.hasPrefix("--") {
                if shape.flags.contains(a) { c.flags.insert(a) } else if shape.options.contains(a), i + 1 < args.count {
                    var v = args[i + 1]
                    // A file is named from the caller's folder; the app runs elsewhere.
                    if a == "--attach" || a == "--folder", !v.isEmpty { v = Self.fromHere(v) }
                    c.values[a, default: []].append(v)
                    i += 1
                } else { return nil }
            } else { c.words.append(a) }
            i += 1
        }
        guard c.words.count >= shape.min, shape.max.map({ c.words.count <= $0 }) ?? true else { return nil }
        if cmd == "helpers", c.words.count < 2, c.flags.contains("--conversation") { return nil }
        // Folders too are the caller's. An empty one («"$DIR"» unset) is not the folder the caller stands in.
        if ["folder", "save-to", "chat-folder"].contains(cmd), c.words.last == "" { return nil }
        if c.values.contains(where: { ["--attach", "--folder"].contains($0.key) && $0.value.contains("") }) { return nil }
        switch cmd {
        case "folder" where !c.words.isEmpty, "save-to" where !c.words.isEmpty && c.words[0] != "ask": c.words[0] = fromHere(c.words[0])
        case "chat-folder" where c.words.count == 2: c.words[1] = fromHere(c.words[1])
        default: break
        }
        if let t = c.value("--timeout"), Double(t).map({ $0 > 0 }) != true { return nil }
        // send's --timeout bounds its --wait; alone it would be taken and do nothing.
        if cmd == "send", c.value("--timeout") != nil, !c.flags.contains("--wait") { return nil }
        let onOff: Set<String> = ["on", "off"]
        switch cmd {
        case "sidebar", "dock-bounce", "auto-continue": if let w = c.words.first, !onOff.contains(w) { return nil }
        case "send-with": if let w = c.words.first, SendKey(rawValue: w) == nil { return nil }
        case "keep-deleted": if let w = c.words.first, KeepDeleted(word: w) == nil { return nil }
        case "filter": if let w = c.words.first, ChatFilter(rawValue: w) == nil { return nil }
        case "follow-up": if let w = c.words.first, FollowUp(rawValue: w) == nil { return nil }
        case "tools":
            switch c.words.first {
            case nil: break
            case "check": if c.words.count > 1 { return nil }
            case "auto": if c.words.count > 1, !onOff.contains(c.words[1]) { return nil }
            case "update": if c.words.count < 2 || Provider(rawValue: c.words[1]) == nil { return nil }
            default: return nil
            }
        case "idle-compact": if let w = c.words.first, Compaction.IdleMode(rawValue: w) == nil { return nil }
        case "compact-long": if let w = c.words.first, Compaction.LongMode(rawValue: w) == nil { return nil }
        case "keep-awake": if let w = c.words.first, KeepAwakeMode(rawValue: w) == nil { return nil }
        case "work": if let w = c.words.first, !["expand", "collapse"].contains(w) { return nil }
        case "devices":
            switch c.words.first {
            case nil: break
            case "pair": if c.words.count != 1 { return nil }
            case "revoke": if c.words.count != 2 { return nil }
            case "name": if c.words.count != 3 || c.words[1].isEmpty || c.words[2].isEmpty { return nil }
            default: return nil
            }
        case "rewind":
            switch c.words.first {
            case "on", "off", "status": if c.words.count != 1 { return nil }
            case "save": if c.words.count != 2 { return nil }
            default: return nil
            }
        case "diag":
            let w = c.words
            switch w.first {
            case "tail": if w.count == 2, Int(w[1]).map({ $0 > 0 }) != true { return nil }
            case "path": if w.count != 1 || !c.flags.isEmpty { return nil }
            case "mark": if w.count != 2 || !c.flags.isEmpty { return nil }
            default: return nil
            }
        case "shot": if c.value("--device") != nil, c.flags.contains("--tasks") { return nil }
        case "commands":
            // A chat or a provider, not both.
            guard (c.words.count == 1) != (c.value("--provider") != nil) else { return nil }
            if let p = c.value("--provider"), Commands.provider(p) == nil { return nil }
        case "models":
            let w = c.words, rest = w.dropFirst()
            switch w.first {
            case nil: break
            case "show", "hide", "order": if w.count < 2 { return nil }
            case "group": if w.count > 2 || !rest.allSatisfy({ ["provider", "none"].contains($0) }) { return nil }
            case "providers": if !rest.allSatisfy({ Commands.provider($0) != nil }) { return nil }
            case "newer": if w.count > 2 || !rest.allSatisfy({ NewModelRule(rawValue: $0) != nil }) { return nil }
            default: return nil
            }
            if !w.isEmpty, c.flags.contains("--json") { return nil }
        default: break
        }
        return c
    }

    /// Whether the call changes anything (then it goes to the app, started if need be).
    var changes: Bool {
        switch cmd {
        case "list", "search", "cat", "copy", "wait", "status", "diag": return false
        case "rewind": return words.first != "status"
        case "model", "effort", "chat-folder": return words.count == 2
        // `models group`, `providers` and `newer` with no value print.
        case "models": return words.count >= 2
        case "text-size", "work", "sidebar", "send-with", "keep-awake", "dock-bounce", "follow-up", "keep-deleted", "filter", "idle-compact", "compact-long", "auto-continue", "devices", "folder", "save-to": return !words.isEmpty
        case "queue": return !flags.isEmpty
        case "commands": return false
        case "tools": return !(words.isEmpty || words == ["auto"])
        case "helpers": return false
        case "stop", "hide": return true
        default: return true
        }
    }
}

// MARK: the commands, the same in the app and in the CLI

/// A command's outcome: what goes to standard output, or the message for standard error.
enum Outcome {
    case ok(Data)
    case error(String)
    static let none = Outcome.ok(Data())
    static func line(_ s: String) -> Outcome { .ok(Data((s + "\n").utf8)) }
}

/// The chats and settings a command reads: the app's own when it runs, the files and defaults otherwise.
@MainActor struct CLIState {
    var sessions: [Chat] = []          // the sessions on the disk that no chat holds (PastSessions.swift), the newest first
    var chats: [Chat]                  // every chat in the sidebar's order, Recently Deleted after the rest
    var busy: Set<UUID> = []           // a turn runs (what `wait` waits for)
    var working: Set<UUID> = []        // a turn, background tasks or a wake-up run
    var status: [UUID: String] = [:]   // the status word, as the sidebar shows it (ChatStatus)
    var tasks: [UUID: Int] = [:]       // background tasks per chat
    var lineup: ModelLineup
    var prefs: PickerPrefs
    var lastModel: String
    var lastEffort: String

    static func ordered(_ all: [Chat]) -> [Chat] { Chat.sidebarOrder(all) }

    /// In the app.
    static var live: CLIState {
        let d = UserDefaults.standard
        return CLIState(sessions: Store.shared.pool.sessions, chats: ordered(Store.shared.all),
                        busy: Set(Store.shared.chats.keys.filter { Chats.shared.isBusy($0) }),
                        working: Set(Store.shared.chats.keys.filter { Chats.shared.isWorking($0) }),
                        status: Store.shared.chats.keys.reduce(into: [:]) { d, id in d[id] = Chats.shared.status(id)?.word },
                        tasks: Store.shared.chats.keys.reduce(into: [:]) { d, id in
                            if let n = Chats.shared.existing(id)?.backgroundTasks.count, n > 0 { d[id] = n }
                        },
                        lineup: Catalog.lineup, prefs: Catalog.prefs, lastModel: d.string(forKey: "lastModel") ?? Catalog.defaultModel,
                        lastEffort: d.string(forKey: "lastEffort") ?? Catalog.defaultEffort)
    }

    /// Outside the app: the chat files as the app would load them, nothing written (a draft file the app would
    /// remove at launch is skipped).
    static var offline: CLIState {
        let dir = Store.root.appendingPathComponent("chats", isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil))?
            .filter { $0.pathExtension == "json" } ?? []
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        let chats = files.compactMap { f -> Chat? in
            guard let data = try? Data(contentsOf: f), let c = try? d.decode(Chat.self, from: data) else { return nil }
            return c.messages.isEmpty && !c.isKeptDraft ? nil : c
        }
        // Outside the app nothing runs; a chat can still be paused till its limit resets.
        let status = chats.reduce(into: [UUID: String]()) { d, c in d[c.id] = ChatStatus.paused(c)?.word }
        let lineup = ModelLineup.read(Pref.value, canonical: Catalog.canonical)
        return CLIState(chats: ordered(chats), status: status, lineup: lineup,
                        prefs: PickerPrefs.read(Pref.value),
                        lastModel: Pref.string("lastModel") ?? Catalog.defaultModel,
                        lastEffort: Pref.string("lastEffort") ?? Catalog.defaultEffort)
    }

    /// A chat by its number in the list, its id or a unique start of it, or its title.
    func find(_ sel: String) -> Result<Chat, CLIError> {
        guard !sel.trimmingCharacters(in: .whitespaces).isEmpty else { return .failure(CLIError("No chat named.")) }
        // Eight digits are the start of an id (about one id in 43), not a place in the list.
        if !sel.isEmpty, sel.count < 8, sel.allSatisfy(\.isASCII), sel.allSatisfy(\.isNumber), let i = Int(sel) {
            return i >= 1 && i <= chats.count ? .success(chats[i - 1]) : .failure(CLIError("No chat \(sel): the list has \(chats.count)."))
        }
        let low = sel.lowercased()
        let chats = self.chats
        if sel.count >= 8, low.allSatisfy({ $0.isHexDigit || $0 == "-" }) {
            let hits = chats.filter { $0.id.uuidString.lowercased().hasPrefix(low) }
            if hits.count == 1 { return .success(hits[0]) }
            if hits.count > 1 { return .failure(CLIError("\(sel) starts \(hits.count) chat ids: give more of it.")) }
        }
        // A title shared by several chats names none of them: a send, rename or delete must not land on whichever comes
        // first. A chat in the list wins over one in Recently Deleted of the same title (`recover` looks there itself).
        func byTitle(_ same: (Chat) -> Bool) -> Result<Chat, CLIError>? {
            let hits = chats.filter(same), live = hits.filter { !$0.isDeleted }, pool = live.isEmpty ? hits : live
            if pool.count == 1 { return .success(pool[0]) }
            return pool.isEmpty ? nil : .failure(CLIError("\(sel) is the title of \(pool.count) chats: give its number or id (\(cliName) list)."))
        }
        return byTitle { $0.listTitle == sel } ?? byTitle { $0.listTitle.caseInsensitiveCompare(sel) == .orderedSame }
            ?? .failure(CLIError("No chat \(sel)."))
    }

    /// The same, and a session by its id: for what only reads.
    func findToRead(_ sel: String) -> Result<Chat, CLIError> {
        let low = sel.lowercased(), hits = sel.count >= 8 ? sessions.filter { $0.id.uuidString.lowercased().hasPrefix(low) } : []
        let chat = find(sel)
        guard case .failure = chat, let one = hits.first else { return chat }
        return hits.count == 1 ? .success(one) : .failure(CLIError("\(sel) starts \(hits.count) session ids: give more of it."))
    }

    func number(_ id: UUID) -> Int { (chats.firstIndex { $0.id == id } ?? -1) + 1 }
}

extension Chat {
    /// The sidebar's order (Sidebar.swift, buildRows, and the CLI's numbers): pinned, then new chats not sent yet (drafts),
    /// then the rest by last activity (a chat with a new answer never rises above the drafts), then Recently Deleted, the last deleted first.
    static func sidebarOrder(_ all: [Chat]) -> [Chat] {
        func rank(_ c: Chat) -> Int { c.isDeleted ? 3 : c.pinned ? 0 : c.messages.isEmpty ? 1 : 2 }
        return all.sorted { a, b in rank(a) != rank(b) ? rank(a) < rank(b) : (a.deletedAt ?? a.updated) > (b.deletedAt ?? b.updated) }
    }
}

struct CLIError: Error { let message: String; init(_ m: String) { message = m } }

/// The app's defaults read from outside it (the CLI may run through a symlink, so the domain is named).
@MainActor enum Pref {
    static func value(_ key: String) -> Any? { CFPreferencesCopyAppValue(key as CFString, bundleID as CFString) }
    static func string(_ key: String) -> String? { value(key) as? String }
    static func strings(_ key: String) -> [String] { value(key) as? [String] ?? [] }
    static var zoomPercent: Int {
        let p = (value("zoomPercent") as? NSNumber)?.doubleValue ?? 0
        return TranscriptView.zoomPercents.contains(CGFloat(p)) ? Int(p) : Int(TranscriptView.zoomPercents[TranscriptView.defaultZoomStep])
    }
    /// NSSplitView's autosave of the main window: the sidebar's frame carries «YES» as its collapsed flag (5th field).
    static var sidebarShown: Bool {
        guard let frames = value("NSSplitView Subview Frames Ambo Sidebar") as? [String], let first = frames.first else { return true }
        let parts = first.components(separatedBy: ", ")
        return parts.count < 5 || parts[4] != "YES"
    }
}

@MainActor enum Commands {
    /// A command answered after `work` ran off the main thread (a rewind set written: hundreds of files).
    static func later(_ work: @escaping @Sendable () -> Outcome) -> Outcome {
        CommandServer.answerLater { send in
            DispatchQueue.global(qos: .utility).async {
                let o = work()
                DispatchQueue.main.async { MainActor.assumeIsolated { send(o) } }
            }
        }
        return .none
    }

    /// A paired phone's answer to an agent's debugging command (RemoteServer.debug), made into the command's output.
    static func fromDevice(_ device: String, _ what: String, _ map: @escaping @MainActor (Frame) -> Outcome) -> Outcome {
        CommandServer.answerLater { send in
            RemoteServer.shared.debug(device: device, what) { r in
                switch r {
                case .success(let f): send(map(f))
                case .failure(let e): send(.error(e.message))
                }
            }
        }
        return .none
    }

    static func json(_ o: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }
    private static let iso = ISO8601DateFormatter()
    private static let local: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    static func title(_ c: Chat) -> String { c.listTitle.isEmpty ? "New Chat" : c.listTitle }
    private static func oneLine(_ s: String) -> String {
        s.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ")
    }

    static func marks(_ c: Chat, _ s: CLIState) -> [String] {
        var m: [String] = []
        if let w = s.status[c.id] { m.append(w.lowercased()) }
        if c.isUnread { m.append("unread") }
        if let n = c.queued?.count, n > 0 { m.append("queued \(n)") }
        if c.messages.isEmpty { m.append("draft") }
        if c.pinned { m.append("pinned") }
        if c.isDeleted { m.append("deleted") }
        if s.number(c.id) == 0 { m.append("session") }
        if c.autoResume != nil { m.append("resumes") }
        if c.interrupted == true { m.append("interrupted") }
        return m
    }

    static func item(_ c: Chat, _ s: CLIState) -> [String: Any] {
        var o: [String: Any] = [
            "number": s.number(c.id), "id": c.id.uuidString.lowercased(), "title": title(c), "provider": c.provider.rawValue,
            "model": c.model, "effort": c.effort, "pinned": c.pinned, "draft": c.messages.isEmpty,
            "unread": c.isUnread, "queued": c.queued?.count ?? 0,
            "working": s.working.contains(c.id), "created": iso.string(from: c.created), "updated": iso.string(from: c.updated),
            "messages": c.messages.filter { $0.kind == nil }.count,
        ]
        if let n = s.tasks[c.id] { o["backgroundTasks"] = n }
        if let w = s.status[c.id] { o["status"] = w }
        if let t = c.contextTokens { o["contextTokens"] = t }
        if let p = c.contextPercent { o["contextPercent"] = p }
        if let e = c.lastError { o["lastError"] = e }
        // What the chat waits to be told: the question its last answer ends with (AskedQuestion.swift).
        if let q = c.question { o["question"] = q }
        if s.number(c.id) == 0 { o["session"] = true; o["folder"] = c.folder ?? "" }
        if let d = c.deletedAt { o["deletedAt"] = iso.string(from: d) }
        if let r = c.autoResume { o["autoResume"] = iso.string(from: r) }
        // Cut by Ambo's end (Interrupted.swift): with autoResume it continues by itself then, without it it waits.
        if c.interrupted == true { o["interrupted"] = true }
        return o
    }

    /// `found`: the line a search found in each.
    static func table(_ list: [Chat], _ s: CLIState, json asJSON: Bool, found lines: [UUID: String] = [:]) -> Outcome {
        if asJSON {
            return .ok(json(list.map { c in
                var o = item(c, s)
                if let line = lines[c.id] { o["found"] = line }
                return o
            }) + Data("\n".utf8))
        }
        var out = ""
        for c in list {
            let m = marks(c, s)
            out += "\(s.number(c.id))\t\(c.id.uuidString.lowercased().prefix(8))\t\(oneLine(title(c)))\t\(c.model)/\(c.effort)\t\(local.string(from: c.updated))"
            out += m.isEmpty ? "\n" : "\t" + m.joined(separator: ",") + "\n"
            if let line = lines[c.id] { out += "\t\t" + oneLine(line) + "\n" }
        }
        return .ok(Data(out.utf8))
    }

    static func list(_ s: CLIState, _ call: CLICall) -> Outcome {
        let list = s.chats.filter { $0.isDeleted == call.flags.contains("--deleted") }
        let pick = call.flags.contains("--unread") ? list.filter(\.isUnread) : list
        return table(pick, s, json: call.flags.contains("--json"))
    }

    /// A chat's helpers, as rows: from the app (`live`: running as the window shows it) or from the files alone.
    static func helperRows(_ s: CLIState, _ sel: String, live: Bool) -> Result<[[String: Any]], CLIError> {
        let c: Chat
        switch s.find(sel) { case .success(let x): c = x; case .failure(let e): return .failure(e) }
        let root = c.id
        var folder: String?, cwd = c.runFolder
        if live, let p = Helpers.shared.place(c.id) {
            folder = p.folder; cwd = p.cwd
        } else if c.provider == .claude, let sid = c.sessionId {
            folder = ClaudeSubagents.folder(sessionId: sid, cwd: cwd)
        }
        guard let folder else { return .success([]) }
        let working = live && (Chats.shared.existing(root)?.working ?? false)
        let files = HelperIndex.shared.files(folder, fresh: 0)
        var rows: [[String: Any]] = []
        for f in files {
            let t = HelperIndex.shared.tail(f.transcript, cwd: cwd)
            let running = working && !f.finished && !f.stopped && !(t?.ended ?? false)
            let status = running ? "running" : f.finished || t?.ended == true ? "done" : f.stopped || live ? "stopped" : "open"
            var o: [String: Any] = ["id": Helpers.id(folder: folder, agentId: f.agentId).uuidString.lowercased(), "agent": f.agentId,
                                    "status": status, "running": running, "type": f.agentType, "model": t?.model ?? f.model ?? "",
                                    "title": f.title, "started": iso.string(from: f.created), "background": f.background,
                                    "transcript": f.transcript, "cwd": cwd]
            if let step = f.toolUseId { o["step"] = step }
            if let pa = f.parentAgentId { o["parentAgent"] = pa }
            if !running, let m = t?.modified { o["ended"] = iso.string(from: m) }
            rows.append(o)
        }
        return .success(rows)
    }

    static func helpers(_ s: CLIState, _ call: CLICall, live: Bool) -> Outcome {
        let rows: [[String: Any]]
        switch helperRows(s, call.words[0], live: live) { case .success(let r): rows = r; case .failure(let e): return .error(e.message) }
        if call.flags.contains("--json") { return .ok(json(rows) + Data("\n".utf8)) }
        var out = ""
        for (i, r) in rows.enumerated() {
            let started = (r["started"] as? String).flatMap { iso.date(from: $0) }.map { local.string(from: $0) } ?? ""
            out += "\(i + 1)\t\(r["agent"] ?? "")\t\(r["status"] ?? "")\t\(r["type"] ?? "")\t\(r["model"] ?? "")\t"
            out += "\(oneLine(r["title"] as? String ?? ""))\t\(started)\n"
        }
        return .ok(Data(out.utf8))
    }

    /// One helper of a chat's rows by its number, its agent or chat id (or a unique start), or its title.
    static func pickHelper(_ rows: [[String: Any]], _ sel: String) -> Result<[String: Any], CLIError> {
        if let n = Int(sel), sel.allSatisfy(\.isNumber) {
            return n >= 1 && n <= rows.count ? .success(rows[n - 1]) : .failure(CLIError("No helper \(sel): the chat has \(rows.count)."))
        }
        let low = sel.lowercased()
        let byId = rows.filter { ($0["agent"] as? String ?? "").hasPrefix(low) || ($0["id"] as? String ?? "").hasPrefix(low) }
        if byId.count == 1 { return .success(byId[0]) }
        let byTitle = rows.filter { ($0["title"] as? String ?? "").lowercased() == low }
        if byTitle.count == 1 { return .success(byTitle[0]) }
        return .failure(CLIError(byId.count + byTitle.count > 1 ? "\(sel) names \(byId.count + byTitle.count) helpers: give more of it."
                                                                 : "No helper \(sel)."))
    }

    /// A helper's transcript as Markdown, as Copy Chat with Steps gives a chat (read here, in the command's own process).
    static func helperMarkdown(_ row: [String: Any], conversation: Bool) -> Result<String, CLIError> {
        guard let path = row["transcript"] as? String, let cwd = row["cwd"] as? String,
              let h = ClaudeTranscript.read(path: path, cwd: cwd, sidechain: true) else { return .failure(CLIError("That helper's transcript is gone.")) }
        let started = (row["started"] as? String).flatMap { iso.date(from: $0) } ?? Date()
        var c = Chat(id: UUID(), title: row["title"] as? String ?? "", provider: .claude, model: h.model ?? "", effort: "", sessionId: nil,
                     pinned: false, created: started, updated: h.messages.last?.date ?? started, messages: h.messages,
                     contextPercent: nil)
        c.folder = cwd
        return .success(ChatMarkdown.markdown(c, work: !conversation))
    }

    static func search(_ s: CLIState, _ call: CLICall) -> Outcome {
        let q = call.words[0].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return .error("Nothing to search for.") }
        let hits = look(q, in: within(s, call))
        return table(hits.chats, s, json: call.flags.contains("--json"), found: hits.lines)
    }
    nonisolated private static func look(_ q: String, in all: [Chat]) -> (chats: [Chat], lines: [UUID: String]) {
        let found = all.filter { $0.matches(q) }
        return (found, found.reduce(into: [:]) { d, c in d[c.id] = c.snippet(q) })
    }
    private static func within(_ s: CLIState, _ call: CLICall) -> [Chat] {
        call.flags.contains("--deleted") ? s.chats.filter(\.isDeleted) : s.chats + s.sessions
    }
    /// In the app: every chat read off the main thread, where an agent's search held the window up to 1.3 s (his log, 2026-12-24).
    static func searchAside(_ s: CLIState, _ call: CLICall) -> Outcome {
        let q = call.words[0].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return search(s, call) }
        CommandServer.answerLater { send in
            Task { @MainActor in
                // A session that ended a moment ago is asked about too, and the first look after the launch may still be to come.
                await Store.shared.freshSessions()
                var s = s
                s.sessions = Store.shared.pool.sessions
                let all = within(s, call)
                let hits = await Task.detached(priority: .userInitiated) { look(q, in: all) }.value
                send(table(hits.chats, s, json: call.flags.contains("--json"), found: hits.lines))
            }
        }
        return .none
    }

    static func markdown(_ s: CLIState, _ call: CLICall) -> Result<String, CLIError> {
        s.findToRead(call.words[0]).map { ChatMarkdown.markdown($0, work: call.flags.isDisjoint(with: ["--conversation", "--without-work"])) + "\n" }
    }

    /// The prose of the answer to the chat's last message of the user (or the app's), as the transcript shows it.
    static func answer(_ c: Chat) -> String {
        let last = c.messages.lastIndex { $0.role == .user } ?? -1
        return c.messages[(last + 1)...].filter { $0.role == .assistant && $0.kind == nil && !$0.isQuietReply }
            .map { $0.text.trimmingCharacters(in: .newlines) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// One poll of `wait`: busy, the answer so far, the turn's error.
    static func turn(_ s: CLIState, _ c: Chat) -> Data {
        var o: [String: Any] = ["id": c.id.uuidString.lowercased(), "busy": s.busy.contains(c.id), "answer": answer(c)]
        if let e = c.lastError { o["error"] = e }
        return json(o)
    }

    /// The queued messages, one per line, a newline inside one written as \\n.
    static func queued(_ c: Chat) -> Data {
        Data((c.queued ?? []).map { $0.text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\n", with: "\\n") + "\n" }.joined().utf8)
    }

    /// The paired iPhones and iPads.
    static func devices(_ all: [RemoteDevice], connected: Set<UUID>, json asJSON: Bool) -> Outcome {
        let iso = ISO8601DateFormatter()
        if asJSON {
            return .ok(json(all.map { d -> [String: Any] in
                var o: [String: Any] = ["id": d.id.uuidString.lowercased(), "name": d.name, "paired": iso.string(from: d.paired),
                                        "connected": connected.contains(d.id)]
                if let s = d.seen { o["seen"] = iso.string(from: s) }
                return o
            }) + Data("\n".utf8))
        }
        let out = all.map { d in
            let seen = d.seen.map { ChatStatus.when($0) } ?? "never"
            return "\(d.id.uuidString.lowercased().prefix(8))\t\(d.name)\tpaired \(d.paired.formatted(date: .abbreviated, time: .shortened))\tseen \(seen)\(connected.contains(d.id) ? "\tconnected" : "")\n"
        }.joined()
        return .ok(Data(out.utf8))
    }

    /// `models`, and `models group|providers|newer` with nothing to set: what Settings ▸ Models shows. nil: a change.
    static func models(_ s: CLIState, _ call: CLICall) -> Outcome? {
        switch (call.words.first, call.words.count) {
        case (nil, _): return models(s, json: call.flags.contains("--json"))
        case ("group", 1): return .line(s.prefs.layout == .byProvider ? "provider" : "none")
        case ("providers", 1): return .line(s.prefs.orderedProviders.map(providerWord).joined(separator: " "))
        case ("newer", 1): return .line(s.prefs.rule.rawValue)
        default: return nil
        }
    }

    /// What the «/» list offers for a provider in a folder (Slash.swift): its skills and commands.
    static func slash(_ p: Provider, folder: String, json asJSON: Bool) -> Outcome {
        let list = SlashCatalog.shared.entries(p, folder: folder)
        if asJSON {
            return .ok(json(list.map { e -> [String: Any] in
                var o: [String: Any] = ["kind": e.kind.rawValue, "name": e.name, "description": e.detail]
                if let h = e.hint { o["hint"] = h }
                if let a = e.aliases { o["aliases"] = a }
                return o
            }) + Data("\n".utf8))
        }
        var out = ""
        var last: SlashEntry.Kind?
        for e in list {
            if e.kind != last { out += (last == nil ? "" : "\n") + SlashMenuLogic.sectionTitle(e.kind) + "\n"; last = e.kind }
            out += e.title + (e.hint.map { " " + $0 } ?? "") + (e.detail.isEmpty ? "" : "\t" + e.detail) + "\n"
        }
        return .ok(Data(out.utf8))
    }


    /// A provider by its raw value or its name, any case: claude, gemini or antigravity, codex.
    /// Off the main actor: the call's shape is checked before it reaches the app (CLICall.parse).
    nonisolated static func provider(_ w: String) -> Provider? {
        Provider.allCases.first { p in [p.rawValue, providerWord(p)].contains { $0.caseInsensitiveCompare(w) == .orderedSame } }
    }
    nonisolated static func providerWord(_ p: Provider) -> String { NewChatActions.providerName(p.rawValue).lowercased() }

    static func models(_ s: CLIState, json asJSON: Bool) -> Outcome {
        let shown = Set(s.lineup.visible(Catalog.models).map(\.id))
        let all = s.lineup.listed(Catalog.models, prefs: s.prefs)
        if asJSON {
            return .ok(json(all.map { m -> [String: Any] in
                var o: [String: Any] = ["id": m.id, "name": m.name, "provider": m.provider.rawValue, "shown": shown.contains(m.id),
                                        "efforts": m.efforts, "latest": m.latest]
                if let r = m.resolved { o["resolved"] = r }
                if s.prefs.isFresh(m.id) { o["new"] = true }
                return o
            }) + Data("\n".utf8))
        }
        let out = all.map { "\($0.id)\t\($0.name)\t\(shown.contains($0.id) ? "shown" : "hidden")\t\($0.efforts.joined(separator: " "))\n" }.joined()
        return .ok(Data(out.utf8))
    }

    /// A model by id or name, any case.
    static func model(_ w: String) -> ModelInfo? {
        Catalog.models.first { $0.id.caseInsensitiveCompare(w) == .orderedSame || $0.name.caseInsensitiveCompare(w) == .orderedSame }
    }

    static func status(_ s: CLIState, app: AppDelegate?) -> [String: Any] {
        var o: [String: Any] = [
            "version": appBundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0",
            // Outside the app: a copy may run that does not answer (an older build): it still runs.
            "running": app != nil || !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty,
            "dataFolder": Store.root.path,
            "chats": s.chats.filter { !$0.isDeleted && !$0.messages.isEmpty }.count,
            "recentlyDeleted": s.chats.filter(\.isDeleted).count,
            "drafts": s.chats.filter { !$0.isDeleted && $0.messages.isEmpty }.count,
            "unread": s.chats.filter(\.isUnread).count,
            "newChatModel": s.lastModel + "/" + s.lastEffort,
            "pickerModels": s.lineup.sections(Catalog.models, current: nil, prefs: s.prefs).flatMap(\.models).map(\.id),
            "hiddenModels": s.lineup.listed(Catalog.models, prefs: s.prefs).map(\.id).filter { !s.lineup.isShown($0) },
            "pickerGroup": s.prefs.layout == .byProvider ? "provider" : "none",
            "providerOrder": s.prefs.orderedProviders.map(Commands.providerWord),
            "newerModels": s.prefs.rule.rawValue,
            // Whether Codex can be offered: «not installed», «not signed in», «signed in (chatgpt plus)», «not checked yet».
            "codex": !CodexCLI.installed ? "not installed" : CodexCLI.signedIn == true
                ? "signed in" + (CodexCLI.account.map { " (\($0))" } ?? "") : CodexCLI.signedIn == false ? "not signed in" : "not checked yet",
        ]
        if isTestCopy { o["testCopy"] = true }
        // A second launch waits for the answer to this copy's quit question (App.swift).
        if let app, app.quitAsking || app.quitAnswered { o["quitting"] = true }
        o["compactLong"] = Pref.string(Compaction.LongMode.key) ?? Compaction.LongMode.ask.rawValue
        o["idleCompact"] = Pref.string(Compaction.IdleMode.key) ?? Compaction.IdleMode.current.rawValue
        o["folder"] = Pref.string(WorkingFolder.defaultsKey) ?? NSHomeDirectory()
        o["saveTo"] = SaveFolder.resolve(Pref.string(SaveFolder.defaultsKey)) ?? SaveFolder.ask
        o["autoContinue"] = (Pref.value(AutoResume.key) as? Bool) ?? true
        if let app {
            let m = app.main
            // The user's chats only, as `chats` counts them; the sessions agents started apart.
            let his = Set(s.chats.map(\.id))
            o["working"] = s.working.filter(his.contains).count
            // How many chats show each word now («Running 1, Waiting 2»).
            let words = s.status.filter { his.contains($0.key) }.values.reduce(into: [String: Int]()) { $0[$1, default: 0] += 1 }
            if !words.isEmpty { o["statuses"] = words }
            o["backgroundTasks"] = s.tasks.filter { his.contains($0.key) }.values.reduce(0, +)
            o["textSize"] = Int(TranscriptView.zoomPercents[TranscriptView.zoomStep])
            o["work"] = workState
            o["sidebar"] = m?.sidebarShown ?? true
            o["sendWith"] = SendKey.current.rawValue
            o["keepAwake"] = KeepAwakeMode.current.rawValue
            if KeepAwakeMode.current == .lid { o["keepAwakeLid"] = KeepAwake.shared.lid.word }
            o["dockBounce"] = Unread.bounces
            o["followUp"] = FollowUp.current.rawValue
            o["keepDeleted"] = KeepDeleted.current.word
            o["windowShown"] = m?.window?.isVisible ?? false
            if let id = m?.pane.chatID, let c = Store.shared.chat(id) { o["openChat"] = title(c); o["openChatId"] = id.uuidString.lowercased() }
            o["chatWindows"] = app.standaloneChats.compactMap { Store.shared.chat($0).map { title($0) } }
            if let l = UsageLimits.claude.current {
                var lim: [String: Any] = [:]
                if let f = l.fiveHour { lim["fiveHourUsed"] = Int(f.used.rounded()); f.resets.map { lim["fiveHourResets"] = iso.string(from: $0) } }
                if let w = l.week { lim["weekUsed"] = Int(w.used.rounded()); w.resets.map { lim["weekResets"] = iso.string(from: $0) } }
                o["claudeLimits"] = lim
            }
            // Antigravity's pools, as agy names them: each its line as the title shows it («5h 3% · week 54%»).
            if let l = UsageLimits.gemini.current {
                o["antigravityLimits"] = Dictionary(l.pools.map { ($0.name, $0.line) }, uniquingKeysWith: { a, _ in a })
            }
            // Codex's limits as Codex names them, the same way; nothing while it is not signed in.
            if CodexCLI.signedIn == true, let l = UsageLimits.codex.current {
                o["codexLimits"] = Dictionary(l.pools.map { ($0.name, $0.line) }, uniquingKeysWith: { a, _ in a })
            }
        } else {
            o["textSize"] = Pref.zoomPercent
            o["work"] = "collapse"
            o["sidebar"] = Pref.sidebarShown
            o["sendWith"] = (Pref.string(SendKey.defaultsKey).flatMap(SendKey.init(rawValue:)) ?? .returnKey).rawValue
            o["keepAwake"] = (Pref.string(KeepAwakeMode.defaultsKey).flatMap(KeepAwakeMode.init(rawValue:)) ?? .off).rawValue
            o["dockBounce"] = (Pref.value(Unread.bounceKey) as? Bool) ?? false
            o["keepDeleted"] = ((Pref.value(KeepDeleted.defaultsKey) as? Int).flatMap(KeepDeleted.init(rawValue:)) ?? .month).word
            o["followUp"] = (Pref.string(FollowUp.defaultsKey).flatMap(FollowUp.init(rawValue:)) ?? .steer).rawValue
        }
        return o
    }

    /// expand: every turn's work shown open; collapse: all folded; some: runs opened one by one.
    static var workState: String { TranscriptView.showAllWork ? "expand" : TranscriptView.anyWorkOpen ? "some" : "collapse" }
}

// MARK: the app's side

/// Where the app answers ambo-cli: a Unix socket in the person's own temporary folder (DARWIN_USER_TEMP_DIR, open to
/// this user alone), one per app and data folder as the port name says. A socket rather than a Mach port because the
/// kernel tells the app who is asking (LOCAL_PEERPID), which a CFMessagePort never does.
enum CommandSocket {
    static let path: String = {
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
        let n = confstr(_CS_DARWIN_USER_TEMP_DIR, &buf, buf.count)
        let dir = n > 0 ? String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self) : NSTemporaryDirectory()
        // FNV-1a of the port's name, short: a socket's path has room for 103 bytes only.
        let h = portName.utf8.reduce(UInt64(0xcbf29ce484222325)) { ($0 ^ UInt64($1)) &* 0x100000001b3 }
        return (dir.hasSuffix("/") ? dir : dir + "/") + "ambo-" + String(h, radix: 36) + ".sock"
    }()

    static func address() -> sockaddr_un? {
        var a = sockaddr_un()
        a.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: a.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &a.sun_path) { raw in
            for (i, b) in bytes.enumerated() { raw[i] = b }
            raw[bytes.count] = 0
        }
        a.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return a
    }

    /// A socket connected to the app, or -1.
    static func connect() -> Int32 {
        guard var a = address() else { return -1 }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return -1 }
        let ok = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard ok == 0 else { close(fd); return -1 }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        return fd
    }

    static func timeout(_ fd: Int32, _ option: Int32, seconds: Int) {
        var t = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, option, &t, socklen_t(MemoryLayout<timeval>.size))
    }

    /// One message: its length (8 bytes, big-endian), then its bytes.
    static func write(_ fd: Int32, _ data: Data) -> Bool {
        var n = UInt64(data.count).bigEndian
        let head = Data(bytes: &n, count: 8)
        for part in [head, data] {
            var sent = 0
            let ok = part.withUnsafeBytes { raw -> Bool in
                guard let base = raw.baseAddress else { return true }
                while sent < part.count {
                    let w = Darwin.write(fd, base.advanced(by: sent), part.count - sent)
                    if w <= 0 { if w < 0 && errno == EINTR { continue }; return false }
                    sent += w
                }
                return true
            }
            if !ok { return false }
        }
        return true
    }

    static func read(_ fd: Int32, limit: Int) -> Data? {
        func exactly(_ count: Int) -> Data? {
            var d = Data(count: count)
            var got = 0
            let ok = d.withUnsafeMutableBytes { raw -> Bool in
                guard let base = raw.baseAddress else { return count == 0 }
                while got < count {
                    let r = Darwin.read(fd, base.advanced(by: got), count - got)
                    if r <= 0 { if r < 0 && errno == EINTR { continue }; return false }
                    got += r
                }
                return true
            }
            return ok ? d : nil
        }
        guard let head = exactly(8) else { return nil }
        let n = head.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        guard n <= UInt64(limit) else { return nil }
        // Piece by piece as it comes: a length alone makes no room (a stray client naming 1 GB and sending nothing).
        var all = Data()
        while all.count < Int(n) {
            guard let d = exactly(min(1 << 20, Int(n) - all.count)) else { return nil }
            all.append(d)
        }
        return all
    }
}

/// In the app: answers ambo-cli on its socket. Every request is served on a queue of its own and handled on the main
/// thread, as the Mach port's were.
@MainActor final class CommandServer {
    private var source: DispatchSourceRead?
    /// Run once the reply to the current request has gone (quitting on `stop`: the CLI gets its answer first).
    static var afterReply: (@MainActor () -> Void)?
    /// One request's after-reply work, carried with its answer off the main thread.
    struct Then: @unchecked Sendable { let run: @MainActor () -> Void }   // run only on the main actor

    init() {
        // Another copy answering on this name keeps it, as a Mach port's second owner was refused.
        guard !CommandServer.answering, var a = CommandSocket.address() else { return }
        unlink(CommandSocket.path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        let bound = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard bound == 0, listen(fd, 32) == 0 else { close(fd); return }
        chmod(CommandSocket.path, 0o600)
        let s = DispatchSource.makeReadSource(fileDescriptor: fd, queue: DispatchQueue(label: "ambo.cli.accept"))
        s.setEventHandler(handler: Self.acceptor(fd))
        s.resume()
        source = s
    }

    /// The socket's file goes with the app (a test copy's would pile up in the temporary folder otherwise).
    func stop() {
        source?.cancel()
        source = nil
        unlink(CommandSocket.path)
    }

    /// Made outside the main actor: a closure written in init would be the main actor's, and the runtime traps when
    /// the accept queue calls it.
    nonisolated private static func acceptor(_ fd: Int32) -> @Sendable () -> Void {
        {
            let c = accept(fd, nil, nil)
            guard c >= 0 else { return }
            DispatchQueue.global(qos: .userInitiated).async { CommandServer.serve(c) }
        }
    }

    /// One request: who asks and what, read here; handled on the main thread; the answer written back here, and only
    /// then what waits for it (no wait on the main thread from here, nor the other way round).
    nonisolated private static func serve(_ c: Int32) {
        var on: Int32 = 1
        setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        // Who asks, from the kernel, while it waits for the answer.
        var pid: pid_t = 0
        var len = socklen_t(MemoryLayout<pid_t>.size)
        let inside = getsockopt(c, SOL_LOCAL, LOCAL_PEERPID, &pid, &len) == 0 && pid > 0 && insideApp(pid)
        CommandSocket.timeout(c, SO_RCVTIMEO, seconds: 10)
        CommandSocket.timeout(c, SO_SNDTIMEO, seconds: 120)
        // The request comes at once; 64 MB is far past any brief or attachment list, and keeps a stray client's length
        // from allocating without end.
        guard let input = CommandSocket.read(c, limit: 1 << 26) else { close(c); return }
        // What runs after this request's own reply (stop's quit) is taken in the same main-thread turn that set it:
        // a shared slot read when any reply went out let another client's answer quit the app before this one was
        // written.
        @Sendable func answer(_ out: Data, then: Then?) {
            DispatchQueue.global(qos: .userInitiated).async {
                _ = CommandSocket.write(c, out)
                close(c)
                guard let then else { return }
                DispatchQueue.main.async { MainActor.assumeIsolated { then.run() } }
            }
        }
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                let out = CommandServer.handle(input, inside: inside)
                let then = CommandServer.afterReply.map(Then.init)
                CommandServer.afterReply = nil
                // A command whose answer needs a read off the main thread first (a session's transcript) answers later.
                guard let later = CommandServer.later else { answer(out, then: then); return }
                CommandServer.later = nil
                later { answer($0, then: then) }
            }
        }
    }

    /// Set by a command that answers once work off the main thread is done (resume, open of a session): called with the
    /// function that sends the answer (0 and the output, or 1 and the error).
    static var later: ((@escaping @Sendable (Data) -> Void) -> Void)?
    static func answerLater(_ body: @escaping (@escaping @MainActor (Outcome) -> Void) -> Void) {
        later = { send in
            body { o in
                switch o {
                case .ok(let d): send(Data([0]) + d)
                case .error(let s): send(Data([1]) + Data(s.utf8))
                }
            }
        }
    }

    /// The asker already runs as part of this app: one of its descendants (its terminal's shells, its chats' engines
    /// and whatever they start), or a process macOS holds this app responsible for. Either way it has this app's
    /// privacy grants already, so nothing it asks gives it more.
    nonisolated static func insideApp(_ pid: pid_t) -> Bool {
        let me = getpid()
        var p = pid
        for _ in 0..<64 {
            guard let pp = Processes.parent(p), pp > 1 else { break }
            if pp == me { return true }
            p = pp
        }
        return responsibleProcess(pid) == me
    }

    /// What a process outside the app may not ask: whatever would make the app run something with its privacy
    /// permissions (Full Disk Access, Accessibility, Screen Recording, Automation, all of them Ambo's for what it
    /// starts). A message to a model whose tools run without asking, a brief for an agent
    /// session, a pairing code for a new phone. Reading the chats and the settings is open to any local process, as the
    /// chat files are (any app of the same user could run commands under Ambo's grants with no
    /// prompt). A test copy holds no grants of its own and is driven from scripts outside it: free, unless
    /// AMBO_CLI_GUARD is set (the self-test that checks this).
    static func refusal(_ call: CLICall, text: Data) -> String? {
        // By what the build was signed with, not the folder's name: Ambo copied to «Ambo Test.app» kept its privacy grants and lost this.
        if TestBuild.on, ProcessInfo.processInfo.environment["AMBO_CLI_GUARD"] == nil { return nil }
        let w = call.words
        let what: String
        switch call.cmd {
        case "send": what = "send"
        // A continue is a message to the model as a send is (Interrupted.swift).
        case "continue": what = "continue"
        // It starts the chat's CLI and spends the plan.
        case "compact": what = "compact"
        case "queue":
            guard call.flags.contains("--send") else { return nil }
            what = "queue --send"
        case "new":
            if call.value("--folder") != nil { what = "new --folder"; break }
            guard let first = w.first else { return nil }
            let brief = first == "-" ? String(decoding: text, as: UTF8.self) : first
            guard !brief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            what = "new with a brief"
        case "shot", "tree": what = call.cmd
        // Pictures of the window, the folder every new agent works in, and a run of the makers' updaters.
        case "rewind" where w.first.map { ["on", "save"].contains($0) } ?? false: what = "rewind " + w[0]
        case "folder" where !w.isEmpty: what = "folder PATH"
        case "chat-folder" where w.count == 2: what = "chat-folder CHAT PATH"
        case "tools" where w.first == "update": what = "tools update"
        case "devices":
            guard w.first == "pair" else { return nil }
            what = "devices pair"
        default: return nil
        }
        return "\(cliName) \(what) runs with Ambo's privacy permissions, so it is taken only from inside Ambo: its chats' agents."
    }

    /// The request: the arguments as a JSON array, a 0 byte, standard input. The reply: 0 and the output, or 1 and the
    /// error message.
    private static func handle(_ input: Data, inside: Bool) -> Data {
        let split = input.firstIndex(of: 0) ?? input.endIndex
        // Checked again here, since any local process can write to the socket.
        guard let app = NSApp.delegate as? AppDelegate,
              let args = (try? JSONSerialization.jsonObject(with: input[..<split])) as? [String], let call = CLICall.parse(args) else {
            return Data([1]) + Data("Not a call \(cliName) makes.".utf8)
        }
        let text = split < input.endIndex ? Data(input[input.index(after: split)...]) : Data()
        if !inside, let no = refusal(call, text: text) {
            Diag.log("cli.refused", ["command": call.cmd])
            return Data([1]) + Data(no.utf8)
        }
        switch run(app, call, text) {
        case .ok(let d): return Data([0]) + d
        case .error(let s): return Data([1]) + Data(s.utf8)
        }
    }

    private static func run(_ app: AppDelegate, _ call: CLICall, _ input: Data, looked: Bool = false) -> Outcome {
        let s = CLIState.live
        let w = call.words
        // A session goes on without Ambo, and one may be new since the last look, or named before the first (`open` starting the app).
        if !looked, ["cat", "copy", "open"].contains(call.cmd), (try? s.findToRead(w[0]).get()).map({ s.number($0.id) == 0 }) ?? true {
            answerLater { send in Task { @MainActor in await Store.shared.freshSessions(); send(run(app, call, input, looked: true)) } }
            return .none
        }
        // `recover` looks in Recently Deleted alone; for good, a title that is both there and in the list is no answer.
        func chat(_ sel: String) -> Result<Chat, CLIError> {
            // A title two chats in the list share is no answer from find either, yet one chat of it in Recently Deleted is.
            let found = s.find(sel)
            if call.cmd == "recover", (try? found.get()).map({ !$0.isDeleted }) ?? true {
                let gone = s.chats.filter { $0.isDeleted && $0.listTitle.caseInsensitiveCompare(sel) == .orderedSame }
                if gone.count == 1 { return .success(gone[0]) }
                if gone.count > 1 { return .failure(CLIError("\(sel) is the title of \(gone.count) chats in Recently Deleted: give its number or id.")) }
            }
            if call.flags.contains("--permanently"), s.chats.filter({ $0.listTitle.caseInsensitiveCompare(sel) == .orderedSame }).count > 1 {
                return .failure(CLIError("\(sel) is the title of more than one chat: give its id."))
            }
            return found
        }
        func each(_ body: (Chat) -> String?) -> Outcome {
            var picked: [Chat] = []
            for sel in w {
                switch chat(sel) {
                case .failure(let e): return .error(e.message)
                case .success(let c): if !picked.contains(where: { $0.id == c.id }) { picked.append(c) }
                }
            }
            // Every chat is tried, and every failure said: stopping at the first left the ones before it changed, those
            // after it untouched, and the output naming only one.
            let failed = picked.compactMap(body)
            return failed.isEmpty ? .none : .error(failed.joined(separator: "\n"))
        }
        func text(_ word: String) -> String { word == "-" ? String(decoding: input, as: UTF8.self) : word }

        switch call.cmd {
        case "list": return Commands.list(s, call)
        case "search": return Commands.searchAside(s, call)
        case "helpers":
            guard call.words.count == 2 else { return Commands.helpers(s, call, live: true) }
            let rows: [[String: Any]]
            switch Commands.helperRows(s, call.words[0], live: true) { case .success(let r): rows = r; case .failure(let e): return .error(e.message) }
            let row: [String: Any]
            switch Commands.pickHelper(rows, call.words[1]) { case .success(let r): row = r; case .failure(let e): return .error(e.message) }
            // Read in the app only when asked so; the command line reads it in its own process (below).
            switch Commands.helperMarkdown(row, conversation: call.flags.contains("--conversation")) {
            case .success(let m): return .ok(Data(m.utf8))
            case .failure(let e): return .error(e.message)
            }
        case "cat":
            switch Commands.markdown(s, call) { case .success(let m): return .ok(Data(m.utf8)); case .failure(let e): return .error(e.message) }
        case "copy":
            switch Commands.markdown(s, call) {
            case .failure(let e): return .error(e.message)
            case .success(let m):
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(String(m.dropLast()), forType: .string)
                return .none
            }
        case "wait":
            switch chat(w[0]) { case .success(let c): return .ok(Commands.turn(s, c)); case .failure(let e): return .error(e.message) }
        case "status": return .ok(Commands.json(Commands.status(s, app: app)))

        case "new":
            var model = Catalog.lastUsed.model, effort: String?
            if let m = call.value("--model") {
                guard let found = Commands.model(m) else { return .error("No model \(m) (\(cliName) models).") }
                model = found
            }
            if let e = call.value("--effort") {
                guard model.efforts.contains(e) else { return .error("\(model.name) takes \(model.efforts.joined(separator: " ")).") }
                effort = e
            }
            var folder: String?
            if let v = call.value("--folder") {
                let path = ((v as NSString).expandingTildeInPath as NSString).standardizingPath
                guard WorkingFolder.isFolder(path) else { return .error("No such folder: \(v)") }
                folder = path
            }
            let first = w.first.map(text) ?? ""
            if w.first == "-", first.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .error("Nothing to send.") }
            if first.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                // File > New Chat: a chat exists without a message only in the window's composer.
                guard app.main != nil else { return .error("Ambo is still starting.") }
                // At the drafts' limit New Chat is the person's oldest draft: no chat for a script to write into.
                guard Store.shared.chats.values.filter(\.isDraftWithText).count < Store.maxDrafts else { return .error("There are \(Store.maxDrafts) drafts: send or delete one first.") }
                if !TestShot.offscreen { NSApp.activate() }   // a test copy off every screen never takes the user's focus
                guard let id = app.startNewChat(model: model, effort: effort) else { return .none }
                if let folder { Chats.shared.controller(id).moveTo(folder: folder) }
                return .line(id.uuidString.lowercased())
            }
            let c = Store.shared.newDraft(model: model, effort: effort ?? Catalog.effort(Catalog.lastUsed.effort, for: model))
            if let folder { Chats.shared.controller(c.id).moveTo(folder: folder) }
            Chats.shared.controller(c.id).send(text: first, attachments: [], quote: nil)
            return .line(c.id.uuidString.lowercased())
        case "send":
            switch chat(w[0]) {
            case .failure(let e): return .error(e.message)
            case .success(let c):
                let body = text(w[1])
                let files = call.values["--attach"] ?? []
                for f in files where !FileManager.default.fileExists(atPath: f) { return .error("No file \(f).") }
                guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !files.isEmpty else { return .error("Nothing to send.") }
                Chats.shared.controller(c.id).send(text: body, attachments: files, quote: call.value("--quote"), elsewhere: true)
                return .none
            }
        case "interrupt":
            switch chat(w[0]) {
            case .failure(let e): return .error(e.message)
            case .success(let c):
                guard let ctl = Chats.shared.existing(c.id), ctl.busy else { return .error("\(Commands.title(c)) is not working.") }
                ctl.stop()
                return .none
            }
        case "restart":
            switch chat(w[0]) {
            case .failure(let e): return .error(e.message)
            case .success(let c):
                guard let ctl = Chats.shared.existing(c.id), ctl.canRestart else { return .error("\(Commands.title(c)) has no session running.") }
                // As `stop`: the window asks before its background tasks end; the command refuses unless told.
                let tasks = ctl.backgroundTasks.count
                if tasks > 0, !call.flags.contains("--force") {
                    return .error((tasks == 1 ? "1 background task is running" : "\(tasks) background tasks are running")
                                  + " in \(Commands.title(c)). Not restarted (\(cliName) restart --force stops them).")
                }
                ctl.restartSession()
                return .none
            }
        case "continue":
            switch chat(w[0]) {
            case .failure(let e): return .error(e.message)
            case .success(let c):
                let ctl = Chats.shared.controller(c.id)
                guard ctl.statusActions.contains(.continueCut) else { return .error("\(Commands.title(c)) has no interrupted turn to continue.") }
                ctl.autoContinue()
                return .none
            }
        case "open":
            switch s.findToRead(w[0]) {
            case .failure(let e):
                return .error(e.message)
            case .success(let c):
                if !TestShot.offscreen { NSApp.activate() }   // a test copy off every screen never takes the user's focus
                if s.number(c.id) == 0, call.flags.contains("--new-window") { return .error("\(Commands.title(c)) is a session, not a chat: it opens in the main window.") }
                if c.isDeleted, call.flags.contains("--new-window") { return .error("\(Commands.title(c)) is in Recently Deleted.") }
                if call.flags.contains("--new-window") { app.openStandalone(c.id) } else { app.main?.open(c.id) }
                return .none
            }
        case "chat-folder":
            switch chat(w[0]) {
            case .failure(let e): return .error(e.message)
            case .success(let c):
                guard w.count == 2 else { return .line(c.runFolder) }
                let path = ((w[1] as NSString).expandingTildeInPath as NSString).standardizingPath
                guard WorkingFolder.isFolder(path) else { return .error("No such folder: \(w[1])") }
                guard Chats.shared.controller(c.id).moveTo(folder: path) else { return .error("\(Commands.title(c)) is working: its folder can be changed once it has finished.") }
                return .none
            }
        case "rename":
            switch chat(w[0]) {
            case .failure(let e): return .error(e.message)
            case .success(let c):
                let name = w[1].trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { return .error("A name can’t be empty.") }
                guard !c.messages.isEmpty else { return .error("A chat is renamed after its first message.") }
                Store.shared.update(c.id) { $0.title = name; $0.autoTitle = "" }
                return .none
            }
        case "read", "unread":
            // Not one of the user's clicks: no undo step, as the other list commands (ChatUndo.swift).
            return each { c in
                guard !c.isDeleted else { return "\(Commands.title(c)) is in Recently Deleted (\(cliName) recover brings it back)." }
                guard !c.messages.isEmpty else { return "\(Commands.title(c)) is a draft: it has no message yet." }
                Store.shared.update(c.id) { $0.unread = call.cmd == "unread" ? true : nil }
                return nil
            }
        case "pin", "unpin":
            return each { c in
                guard !c.isDeleted else { return "\(Commands.title(c)) is in Recently Deleted (\(cliName) recover brings it back)." }
                guard !c.messages.isEmpty else { return "\(Commands.title(c)) is a draft: it has no message yet." }
                Store.shared.update(c.id) { $0.pinned = call.cmd == "pin" }
                return nil
            }
        case "delete":
            return each { c in
                if call.flags.contains("--permanently") { Chats.shared.erase(c.id); return nil }
                guard !c.isDeleted else { return "\(Commands.title(c)) is in Recently Deleted already (--permanently deletes it for good)." }
                Chats.shared.delete(c.id)
                return nil
            }
        case "recover":
            return each { c in
                guard c.isDeleted else { return "\(Commands.title(c)) is not in Recently Deleted." }
                Chats.shared.recover(c.id)
                return nil
            }
        case "model", "effort":
            switch chat(w[0]) {
            case .failure(let e): return .error(e.message)
            case .success(let c):
                guard w.count == 2 else { return .line(call.cmd == "model" ? c.model : c.effort) }
                let ctl = Chats.shared.controller(c.id)
                if call.cmd == "model" {
                    guard let m = Commands.model(w[1]) else { return .error("No model \(w[1]) (\(cliName) models).") }
                    // The picker's rule (ChatController.setModel): another provider only before the first message.
                    if m.provider != c.provider, !ctl.canSwitchProvider {
                        return .error("\(Commands.title(c)) has begun with \(ProviderColors.name(c.provider)): start a new chat for \(m.name).")
                    }
                    ctl.setModel(m.id)
                } else {
                    let known = Catalog.model(c.model, provider: c.provider)
                    guard let m = known, m.efforts.contains(w[1]) else {
                        return .error("\(known?.name ?? c.model) takes \(known?.efforts.joined(separator: " ") ?? "").")
                    }
                    ctl.setEffort(w[1])
                }
                return .none
            }
        case "commands":
            if let p = call.value("--provider").flatMap(Commands.provider) {
                return Commands.slash(p, folder: WorkingFolder.current, json: call.flags.contains("--json"))
            }
            switch chat(w[0]) {
            case .failure(let e): return .error(e.message)
            case .success(let c): return Commands.slash(c.provider, folder: c.runFolder, json: call.flags.contains("--json"))
            }
        case "compact":
            switch chat(w[0]) {
            case .failure(let e): return .error(e.message)
            case .success(let c):
                let ctl = Chats.shared.controller(c.id)
                guard Compaction.command(c.provider) != nil else {
                    return .error("\(ProviderColors.name(c.provider)) has no compaction Ambo can ask for.")
                }
                if ctl.working { return .error("\(Commands.title(c)) is working.") }
                return ctl.compact() ? .none : .error("\(Commands.title(c)) has no conversation to compact yet.")
            }
        case "cancel-resume":
            switch chat(w[0]) {
            case .failure(let e): return .error(e.message)
            case .success(let c):
                guard c.autoResume != nil else { return .error("\(Commands.title(c)) has no continue waiting.") }
                Chats.shared.controller(c.id).toggleAutoResume()
                return .none
            }
        case "models":
            if let out = Commands.models(s, call) { return out }
            let verb = w[0]
            var p = Catalog.prefs
            switch verb {
            case "group":
                p.layout = w[1] == "none" ? .oneList : .byProvider
                Catalog.prefs = p
                return .none
            case "providers":
                let first = w.dropFirst().compactMap(Commands.provider).reduce(into: [Provider]()) { if !$0.contains($1) { $0.append($1) } }
                p.providers = first + p.orderedProviders.filter { !first.contains($0) }
                Catalog.prefs = p
                return .none
            case "newer":
                if let r = NewModelRule(rawValue: w[1]) { p.rule = r }
                Catalog.prefs = p
                return .none
            default: break
            }
            var found: [ModelInfo] = []
            for name in w.dropFirst() {
                guard let m = Commands.model(name) else { return .error("No model \(name) (\(cliName) models).") }
                found.append(m)
            }
            var l = Catalog.lineup
            switch verb {
            case "order":
                let ids = found.map(\.id)
                l.order = ids + l.arranged(Catalog.models).map(\.id).filter { !ids.contains($0) }
            default:
                for m in found where !l.setShown(m.id, verb == "show", in: Catalog.models) {
                    return .error("At least one model stays in the picker.")
                }
            }
            Catalog.lineup = l
            return .none
        case "text-size":
            guard let v = w.first else { return .line("\(Int(TranscriptView.zoomPercents[TranscriptView.zoomStep]))") }
            guard let p = Double(v.trimmingCharacters(in: CharacterSet(charactersIn: "%"))),
                  let i = TranscriptView.zoomPercents.firstIndex(of: CGFloat(p)) else {
                return .error("Text size is one of \(TranscriptView.zoomPercents.map { String(Int($0)) }.joined(separator: " ")).")
            }
            TranscriptView.setZoomStep(i)
            return .none
        case "work":
            guard let v = w.first else { return .line(Commands.workState) }
            if v == "collapse" { if TranscriptView.anyWorkOpen { TranscriptView.toggleShowWork() } } else if !TranscriptView.showAllWork {
                // Runs opened one by one fold first: the toggle collapses whatever is open.
                if TranscriptView.anyWorkOpen { TranscriptView.toggleShowWork() }
                TranscriptView.toggleShowWork()
            }
            return .none
        case "sidebar":
            guard let m = app.main else { return .error("Ambo is still starting.") }
            guard let v = w.first else { return .line(m.sidebarShown ? "on" : "off") }
            m.setSidebar(shown: v == "on")
            return .none
        case "send-with":
            guard let v = w.first, let key = SendKey(rawValue: v) else { return .line(SendKey.current.rawValue) }
            SendKey.current = key
            return .none
        case "keep-awake":
            guard let v = w.first, let mode = KeepAwakeMode(rawValue: v) else { return .line(KeepAwakeMode.current.rawValue) }
            KeepAwakeMode.current = mode
            KeepAwake.shared.apply()
            return .none
        case "keep-deleted":
            guard let v = w.first, let k = KeepDeleted(word: v) else { return .line(KeepDeleted.current.word) }
            let over = Chats.shared.due(k).count
            if over > 0, !call.flags.contains("--force") {
                return .error("\(over == 1 ? "1 chat has" : "\(over) chats have") been in Recently Deleted for longer and would be deleted for good. Not set (\(cliName) keep-deleted \(v) --force).")
            }
            KeepDeleted.set(k)
            return .none
        case "filter":
            guard let m = app.main else { return .error("Ambo is still starting.") }
            guard let v = w.first, let f = ChatFilter(rawValue: v) else { return .line(m.sidebar.filter.rawValue) }
            m.show(list: f)
            return .none
        case "follow-up":
            guard let v = w.first, let mode = FollowUp(rawValue: v) else { return .line(FollowUp.current.rawValue) }
            FollowUp.current = mode
            return .none
        case "tools":
            let u = CLIUpdates.shared
            switch w.first {
            case "auto":
                guard w.count > 1 else { return .line(CLIUpdates.automatic ? "on" : "off") }
                u.setAutomatic(w[1] == "on")
                return .none
            case "check":
                u.check()
                return .line("Asking the makers; «tools» shows the answer in a moment.")
            case "update":
                let p = Provider(rawValue: w[1])!
                return u.update(p) ? .none : .error("Nothing newer to install for \(w[1]).")
            default:
                if ProviderSetup.all.allSatisfy({ $0.binary() == nil }) { return .line("No tool is installed.") }
                if u.states.isEmpty { u.check(); return .line("Looking; run it again in a moment.") }
                return .ok(Data(ProviderSetup.all.compactMap { s in
                    guard let t = u.states[s.provider] else { return nil }
                    let state = switch t.step {
                    case .waiting: "waits for its chats"
                    case .updating: "updating"
                    case .failed(let said): "failed: " + said.replacingOccurrences(of: "\n", with: " ")
                    case nil: t.available != nil ? "update available" : t.offered == nil ? "newest unknown" : "up to date"
                    }
                    return "\(s.provider.rawValue)\t\(s.name)\t\(t.installed)\t\(t.offered ?? "-")\t\(state)\n"
                }.joined().utf8))
            }
        case "idle-compact":
            guard let v = w.first, let mode = Compaction.IdleMode(rawValue: v) else { return .line(Compaction.IdleMode.current.rawValue) }
            Compaction.set(mode)
            return .none
        case "compact-long":
            guard let v = w.first, let mode = Compaction.LongMode(rawValue: v) else { return .line(Compaction.LongMode.current.rawValue) }
            Compaction.set(mode)
            return .none
        case "auto-continue":
            guard let v = w.first else { return .line(AutoResume.on ? "on" : "off") }
            AutoResume.on = v == "on"
            return .none
        case "queue":
            switch chat(w[0]) {
            case .failure(let e): return .error(e.message)
            case .success(let c):
                if call.flags.contains("--clear") { Chats.shared.controller(c.id).clearQueue(); return .none }
                if call.flags.contains("--send") {
                    guard let q = c.queued?.first else { return .error("No message waits in this chat.") }
                    guard Chats.shared.controller(c.id).canSendNow else { return .error("The conversation is being compacted; the message goes right after.") }
                    Chats.shared.controller(c.id).sendQueuedNow(q.id)
                    return .none
                }
                return .ok(Commands.queued(c))
            }
        case "folder":
            guard let v = w.first else { return .line(WorkingFolder.current) }
            let path = ((v as NSString).expandingTildeInPath as NSString).standardizingPath
            guard WorkingFolder.isFolder(path) else { return .error("No such folder: \(v)") }
            WorkingFolder.current = path
            return .none
        case "save-to":
            guard let v = w.first else { return .line(SaveFolder.current ?? SaveFolder.ask) }
            if v == SaveFolder.ask { SaveFolder.current = nil; return .none }
            let path = ((v as NSString).expandingTildeInPath as NSString).standardizingPath
            guard WorkingFolder.isFolder(path) else { return .error("No such folder: \(v)") }
            SaveFolder.current = path
            return .none
        case "dock-bounce":
            guard let v = w.first else { return .line(Unread.bounces ? "on" : "off") }
            Unread.bounces = v == "on"
            return .none
        case "show":
            if !TestShot.offscreen { NSApp.activate() }   // a test copy off every screen never takes the user's focus
            app.main?.reopen()
            app.main?.window?.makeKeyAndOrderFront(nil)
            return .none
        case "hide": NSApp.hide(nil); return .none
        case "devices":
            switch w.first {
            case "pair":
                if !RemoteServer.shared.listening { RemoteServer.shared.start() }
                guard let p = RemoteServer.shared.pairingPayload() else { return .error("Ambo is starting to listen on the network: run it again in a moment.") }
                if call.flags.contains("--link") { return .line(p.link?.absoluteString ?? "") }
                let enc = JSONEncoder()
                enc.dateEncodingStrategy = .millisecondsSince1970
                enc.outputFormatting = [.sortedKeys]
                return .ok((try? enc.encode(p)).map { $0 + Data("\n".utf8) } ?? Data())
            case "name":
                let d = RemoteDevices.shared.all.filter { $0.name.lowercased() == w[1].lowercased() || $0.id.uuidString.lowercased().hasPrefix(w[1].lowercased()) }
                guard d.count == 1 else { return .error("No device \(w[1]) (\(cliName) devices).") }
                RemoteDevices.shared.update(d[0].id) { $0.name = String(w[2].prefix(80)); $0.named = true }
                return .line("Named: \(w[2])")
            case "revoke":
                let gone = RemoteDevices.shared.revoke(w[1])
                return gone.isEmpty ? .error("No single device \(w[1]): give its name or its id (\(cliName) devices).") : .line("Revoked: " + gone.joined(separator: ", "))
            default:
                return Commands.devices(RemoteDevices.shared.all, connected: RemoteServer.shared.connectedDevices, json: call.flags.contains("--json"))
            }
        case "tree":
            // The interface as text (DebugTree.swift), for agents: what each window shows, read when asked.
            let full = call.flags.contains("--full")
            if let dev = call.value("--device") {
                let what = call.flags.contains("--json") ? "tree-json" : full ? "tree-full" : "tree"
                return Commands.fromDevice(dev, what) { f in
                    guard let t = f.text else { return .error("The device sent no tree.") }
                    return .ok(Data((t.hasSuffix("\n") ? t : t + "\n").utf8))
                }
            }
            return call.flags.contains("--json") ? .ok(DebugTree.json(full: full) + Data("\n".utf8)) : .ok(Data(DebugTree.text(full: full).utf8))
        case "shot":
            if let dev = call.value("--device") {
                // The phone's window, drawn by its app: the bytes go to the command, which writes the file.
                return Commands.fromDevice(dev, "shot") { f in
                    guard let b = f.bytes, !b.isEmpty else { return .error("The device sent no picture.") }
                    return .ok(b)
                }
            }
            // The app's windows drawn into a PNG from the views themselves (TestShot.swift): a test copy's, kept off
            // every screen, and the app's own too (an agent sees the window without taking the user's
            // screen or the Screen Recording permission; the picture goes only where the command says, as `read` gives
            // the chat's text to the same caller).
            guard TestBuild.on, ProcessInfo.processInfo.environment["AMBO_SHOT_REPLY"] == nil else {
                // His own app (and a test copy told to take this way, AMBO_SHOT_REPLY, for its check): the picture goes back to the command, which writes the file with its caller's own rights
                // (written here it would be a file put anywhere Ambo's Full Disk Access reaches, for any caller). No
                // --tasks: that opens a popover on the user's screen.
                if call.flags.contains("--tasks") { return .error("--tasks is for test copies only.") }
                switch TestShot.png() {
                case .failure(let e): return .error(e.message)
                case .success(let d): return .ok(d)
                }
            }
            let path = (w[0] as NSString).expandingTildeInPath
            if call.flags.contains("--tasks") {
                // The background tasks' list, as a click on the status line opens it, given a moment to appear.
                app.main?.pane.transcript.openStatusLine()
                RunLoop.current.run(until: Date().addingTimeInterval(0.8))
            }
            return TestShot.shot(to: path).map { .error($0) } ?? .line(path)
        case "rewind":
            // The main window's last minute (Rewind.swift); a set is written by the app under Diag's folder, off the
            // main thread, and copied to DIR by the command with its caller's rights.
            switch w[0] {
            case "on": Rewind.shared.set(true); return .line(Rewind.shared.status)
            case "off": Rewind.shared.set(false); return .line("off")
            case "status": return .line(Rewind.shared.status)
            default:
                guard Rewind.shared.since != nil else { return .error("Rewind is off: \(cliName) rewind on first.") }
                return Commands.later {
                    Rewind.save(why: "save").map { .line($0.path) } ?? .error("Nothing is held yet: the window has not drawn since rewind went on.")
                }
            }
        case "diag":
            switch w[0] {
            case "mark":
                Diag.log("agent.mark", ["text": w[1]])
                Diag.flush()
                guard Rewind.shared.since != nil else { return .none }
                let note = w[1]
                return Commands.later { Rewind.save(why: "mark", note: note).map { .line($0.path) } ?? .none }
            default:
                // `path` and `tail`: the buffer written first, so the command reads every line logged until now.
                Diag.flush()
                return Diag.dir.map { .line($0.path) } ?? .error("The log is not started.")
            }
        case "update":
            // Updates.swift: the check runs in the app (the install replaces the bundle it runs from); its steps are
            // fetched by the command with --poll until the last.
            if call.flags.contains("--poll") {
                let p = Updates.shared.pollAsked()
                return .ok(Commands.json(["lines": p.lines.map { [$0.state, $0.text] }, "done": p.done]))
            }
            // Answered at once (busy, waiting, off): its own lines, not those of a check another command started.
            let r = Updates.shared.checkAsked()
            if r.done {
                let lines = r.lines
                r.lines.removeAll()
                return .ok(Commands.json(["lines": lines.map { [$0.state, $0.text] }, "done": true]))
            }
            let p = Updates.shared.pollAsked()
            return .ok(Commands.json(["lines": p.lines.map { [$0.state, $0.text] }, "done": p.done]))
        case "stop":
            // An agent's stop (installing a build) must not end the user's work unseen: with chats working it refuses, and
            // --force quits without the window's question.
            let now = Chats.shared.workingNow
            if now.chats > 0, !call.flags.contains("--force") {
                return .error(QuitQuestion.sentence(chats: now.chats, tasks: now.tasks) + " Not quit (\(cliName) stop --force quits anyway).")
            }
            // After the reply has gone: quitting before it would leave the CLI without an answer. Back from `terminate` means
            // that a sheet refused the quit: the next ⌘Q asks again.
            CommandServer.afterReply = { app.quitAnswered = true; NSApp.terminate(nil); app.quitAnswered = false }
            return .none
        default:
            return .error(usage(of: call.cmd))
        }
    }

    /// From the CLI: the running app's answer, or nil when no app answers.
    nonisolated static func send(_ args: [String], _ text: Data = Data(), within seconds: Int = 120) -> Data? {
        let fd = CommandSocket.connect()
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        let head = (try? JSONSerialization.data(withJSONObject: args)) ?? Data("[]".utf8)
        CommandSocket.timeout(fd, SO_SNDTIMEO, seconds: 10)
        // A long chat's Markdown takes the app a moment; two minutes is the outer limit of a hung app.
        CommandSocket.timeout(fd, SO_RCVTIMEO, seconds: seconds)
        guard CommandSocket.write(fd, head + Data([0]) + text) else { return nil }
        return CommandSocket.read(fd, limit: Int.max)
    }

    /// The running copy is quitting: its quit question is up, or answered Quit and not gone yet (`status`, «quitting»).
    nonisolated static var quitting: Bool {
        guard let r = send(["status", "--json"], within: 5), r.first == 0,
              let o = (try? JSONSerialization.jsonObject(with: Data(r.dropFirst()))) as? [String: Any] else { return false }
        return o["quitting"] as? Bool ?? false
    }

    nonisolated static var answering: Bool {
        let fd = CommandSocket.connect()
        guard fd >= 0 else { return false }
        close(fd)
        return true
    }
}

// MARK: the CLI's side

/// Handles a CLI invocation and exits; returns when the app should open: true when in the background (`start`, a
/// command that needs the app).
@MainActor func runCLI(_ raw: [String]) -> Bool {
    let exe = appBundle.object(forInfoDictionaryKey: "CFBundleExecutable") as? String ?? "Ambo"
    let named = URL(fileURLWithPath: raw[0]).lastPathComponent != exe
    // macOS and Xcode pass their own single-dash arguments (-psn_…, -NSDocumentRevisionsDebugMode YES): not ours.
    var rest: [String] = []
    var i = 1
    while i < raw.count {
        let a = raw[i]
        if a.hasPrefix("-NS") || a.hasPrefix("-Apple") { i += 2; continue }
        if a.hasPrefix("-psn_") { i += 1; continue }
        rest.append(a); i += 1
    }
    guard let cmd = rest.first else {
        if named { print(usage); exit(0) }
        return false
    }
    switch cmd {
    case "--help", "-h", "help": print(usage); exit(0)
    case "--version", "-v", "-V":
        let v = appBundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        print("Ambo \(v)"); exit(0)
    case _ where CLICall.commands.contains(cmd): break
    default:
        if named || !guiFlags.contains(cmd) || rest.count > 1 { fail(cmd.hasPrefix("-") ? "\(cliName): unknown option \(cmd) (\(cliName) --help)." : usage(of: cmd)) }
        return true
    }
    if answersForItself() { fail("\(cliName) runs from a terminal or script, not launched as an app.") }
    guard let call = CLICall.parse(rest) else { fail(usage(of: cmd)) }
    // A test copy never reads or changes the user's chats (TestBuild, Models.swift).
    if isTestCopy, (ProcessInfo.processInfo.environment["AMBO_DATA_DIR"] ?? "").isEmpty {
        fail("This is a test copy of Ambo: set AMBO_DATA_DIR to its own data folder.")
    }
    // The real app never takes another data folder (Store.root says why), nor does its socket depend on one: a script
    // that set AMBO_DATA_DIR for a scratch folder and ran the real Ambo's command line changed the person's own chats.
    if !isTestCopy, let d = ProcessInfo.processInfo.environment["AMBO_DATA_DIR"], !d.isEmpty,
       URL(fileURLWithPath: d).standardizedFileURL.path != Store.root.standardizedFileURL.path {
        fail("AMBO_DATA_DIR is for a test copy of Ambo (TEST=1 ./build); this Ambo always uses \(Store.root.path). Unset it to work on those chats.")
    }

    func reply(_ r: Data) -> Data {
        let payload = Data(r.dropFirst())
        if r.first != 0 { fail(String(decoding: payload, as: UTF8.self)) }
        return payload
    }
    func finish(_ o: Outcome) -> Never {
        switch o {
        case .ok(let d): emit(d)
        case .error(let s): fail(s)
        }
    }

    if call.cmd == "diag" { runDiag(call) }

    // The sessions on disk are read here, never in the app: a listing reads hundreds of files.

    // Reads: from the app when it runs, else from the files.
    if !call.changes {
        if call.cmd == "wait" { waitTurn(call) }
        // One helper's transcript is read here, not in the app (a transcript of megabytes would hold its main thread): its
        // place from the app's list when it runs, else from the files.
        if call.cmd == "helpers", call.words.count == 2 {
            let listed: Result<[[String: Any]], CLIError>
            if let r = CommandServer.send(["helpers", call.words[0], "--json"]) {
                listed = .success((try? JSONSerialization.jsonObject(with: reply(r))) as? [[String: Any]] ?? [])
            } else {
                listed = Commands.helperRows(CLIState.offline, call.words[0], live: false)
            }
            switch listed.flatMap({ Commands.pickHelper($0, call.words[1]) })
                .flatMap({ Commands.helperMarkdown($0, conversation: call.flags.contains("--conversation")) }) {
            case .success(let m): emit(Data(m.utf8))
            case .failure(let e): fail(e.message)
            }
        }
        if let r = CommandServer.send(rest) {
            let d = reply(r)
            if call.cmd != "status" { emit(d) }
            printStatus((try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:], json: call.flags.contains("--json"))
        }
        var s = CLIState.offline
        if ["search", "cat", "copy"].contains(call.cmd) {
            s.sessions = PastSessions.shared.look(held: Set((s.chats.compactMap(\.sessionId) + SessionFiles.known(outside: true)).map { $0.lowercased() }))
        }
        switch call.cmd {
        case "list": finish(Commands.list(s, call))
        case "helpers": finish(Commands.helpers(s, call, live: false))
        case "search": finish(Commands.search(s, call))
        case "cat":
            switch Commands.markdown(s, call) { case .success(let m): emit(Data(m.utf8)); case .failure(let e): fail(e.message) }
        case "copy":
            switch Commands.markdown(s, call) {
            case .failure(let e): fail(e.message)
            case .success(let m):
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(String(m.dropLast()), forType: .string)
                exit(0)
            }
        case "status": printStatus(Commands.status(s, app: nil), json: call.flags.contains("--json"))
        case "devices": finish(Commands.devices(RemoteDevices.read(RemoteDevices.fileURL), connected: [], json: call.flags.contains("--json")))
        case "chat-folder":
            switch s.find(call.words[0]) { case .success(let c): finish(.line(c.runFolder)); case .failure(let e): fail(e.message) }
        case "model", "effort":
            switch s.find(call.words[0]) { case .success(let c): finish(.line(call.cmd == "model" ? c.model : c.effort)); case .failure(let e): fail(e.message) }
        case "models":
            // A read is all that runs here: a change goes to the app (CLICall.changes).
            if let out = Commands.models(s, call) { finish(out) } else { fail(usage(of: call.cmd)) }
        case "commands":
            if let p = call.value("--provider").flatMap(Commands.provider) {
                finish(Commands.slash(p, folder: Pref.string(WorkingFolder.defaultsKey) ?? NSHomeDirectory(), json: call.flags.contains("--json")))
            } else {
                switch s.find(call.words[0]) {
                case .success(let c): finish(Commands.slash(c.provider, folder: c.runFolder, json: call.flags.contains("--json")))
                case .failure(let e): fail(e.message)
                }
            }
        case "text-size": finish(.line("\(Pref.zoomPercent)"))
        case "work": finish(.line("collapse"))
        case "sidebar": finish(.line(Pref.sidebarShown ? "on" : "off"))
        case "send-with": finish(.line((Pref.string(SendKey.defaultsKey).flatMap(SendKey.init(rawValue:)) ?? .returnKey).rawValue))
        case "keep-awake": finish(.line((Pref.string(KeepAwakeMode.defaultsKey).flatMap(KeepAwakeMode.init(rawValue:)) ?? .off).rawValue))
        case "keep-deleted": finish(.line(((Pref.value(KeepDeleted.defaultsKey) as? Int).flatMap(KeepDeleted.init(rawValue:)) ?? .month).word))
        case "filter": finish(.line(ChatFilter.chats.rawValue))
        case "follow-up": finish(.line((Pref.string(FollowUp.defaultsKey).flatMap(FollowUp.init(rawValue:)) ?? .steer).rawValue))
        case "tools":
            if call.words.isEmpty { fail("Ambo is not open: the versions are read while it runs.") }
            finish(.line((Pref.value(CLIUpdates.defaultsKey) as? NSNumber)?.boolValue == false ? "off" : "on"))
        case "compact-long": finish(.line(Pref.string(Compaction.LongMode.key) ?? Compaction.LongMode.ask.rawValue))
        case "auto-continue": finish(.line((Pref.value(AutoResume.key) as? Bool) ?? true ? "on" : "off"))
        case "idle-compact": finish(.line(Pref.string(Compaction.IdleMode.key) ?? Compaction.IdleMode.current.rawValue))
        case "queue":
            switch s.find(call.words[0]) { case .success(let c): finish(.ok(Commands.queued(c))); case .failure(let e): fail(e.message) }
        case "dock-bounce": finish(.line((Pref.value(Unread.bounceKey) as? Bool) ?? false ? "on" : "off"))
        case "folder": finish(.line(Pref.string(WorkingFolder.defaultsKey) ?? NSHomeDirectory()))
        case "save-to": finish(.line(SaveFolder.resolve(Pref.string(SaveFolder.defaultsKey)) ?? SaveFolder.ask))
        case "rewind":
            // On is kept across launches; while the app does not run nothing is held.
            guard let d = Rewind.savedSince else { finish(.line("off")) }
            finish(.line("on since \(d.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false).timeSeparator(.colon).dateSeparator(.dash))): Ambo is not running, nothing is held"))
        default: fail(usage(of: call.cmd))
        }
    }

    // Quitting or hiding an app that does not run: nothing to do.
    if (call.cmd == "stop" || call.cmd == "hide") && !CommandServer.answering { exit(0) }
    // Refused before the app is started for it: with Ambo closed nobody asks from inside it.
    if call.cmd != "start", !CommandServer.answering, let no = CommandServer.refusal(call, text: Data("-".utf8)) { fail(no) }
    if call.cmd == "start" || !CommandServer.answering { startApp() }
    if call.cmd == "start" { exit(0) }

    if call.cmd == "rewind", call.words.first == "save", case let dir = (call.words[1] as NSString).expandingTildeInPath,
       FileManager.default.fileExists(atPath: dir + "/index.json") { fail("\(dir) already holds an index.json.") }
    var input = Data()
    if (call.cmd == "new" && call.words.first == "-") || (call.cmd == "send" && call.words[1] == "-") {
        input = FileHandle.standardInput.readDataToEndOfFile()
        guard String(data: input, encoding: .utf8) != nil else { fail("The text is not UTF-8.") }
    }
    // The parsed words, with --attach paths made absolute from the caller's folder.
    var sent = [call.cmd]
    for (k, vs) in call.values { for v in vs { sent += [k, v] } }
    sent += call.flags.sorted() + ["--"] + call.words
    if call.cmd == "update" { runUpdate(sent) }
    // `send N --wait`: the send moves the chat to the top of the list, so N is settled before it.
    var waited = call.words.first ?? ""
    if call.cmd == "send", call.flags.contains("--wait"), let r = CommandServer.send(["wait", "--", waited]), r.first == 0,
       let o = (try? JSONSerialization.jsonObject(with: Data(r.dropFirst()))) as? [String: Any], let id = o["id"] as? String { waited = id }
    guard let r = CommandServer.send(sent, input) else { fail("Ambo did not answer.") }
    let out = reply(r)
    if call.cmd == "stop" {
        // Until the app has gone, so a start right after finds none.
        let until = Date().addingTimeInterval(15)
        while CommandServer.answering && Date() < until { usleep(50_000) }
        if CommandServer.answering { fail("Ambo did not quit: a sheet or a question is open in it.") }
    }
    if call.cmd == "send", call.flags.contains("--wait") { waitTurn(CLICall(cmd: "wait", words: [waited], values: call.values.filter { $0.key == "--timeout" })) }
    if call.cmd == "rewind", call.words.first == "save" {
        // The set the app wrote under its log's folder, copied here with the caller's rights.
        let from = URL(fileURLWithPath: String(decoding: out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        let to = URL(fileURLWithPath: (call.words[1] as NSString).expandingTildeInPath)
        do {
            try FileManager.default.createDirectory(at: to, withIntermediateDirectories: true)
            let names = try FileManager.default.contentsOfDirectory(atPath: from.path).sorted()
            if let taken = names.first(where: { FileManager.default.fileExists(atPath: to.appendingPathComponent($0).path) }) {
                fail("\(to.path) already holds \(taken).")
            }
            for n in names {
                let target = to.appendingPathComponent(n)
                try FileManager.default.copyItem(at: from.appendingPathComponent(n), to: target)
            }
            emit(Data("\(to.path): \(names.filter { $0.hasSuffix(".jpg") }.count) frames and index.json\n".utf8))
        } catch { fail(error.localizedDescription) }
    }
    if call.cmd == "shot", !isTestCopy || call.value("--device") != nil || ProcessInfo.processInfo.environment["AMBO_SHOT_REPLY"] != nil {
        // His own app answered with the picture itself: the file is written here, by the caller.
        let path = (call.words[0] as NSString).expandingTildeInPath
        do { try out.write(to: URL(fileURLWithPath: path)) } catch { fail(error.localizedDescription) }
        emit(Data((path + "\n").utf8))
    }
    emit(out)
}

/// `diag`: the log is read here, in the command's process (a day's file may be megabytes); the app, when it runs, first
/// writes what it holds (`diag path`) and takes a mark itself, so that a mark also saves the rewind ring.
@MainActor private func runDiag(_ call: CLICall) -> Never {
    let w = call.words
    let answering = CommandServer.answering
    func ask(_ args: [String]) -> Data? {
        guard answering, let r = CommandServer.send(args) else { return nil }
        if r.first != 0 { fail(String(decoding: r.dropFirst(), as: UTF8.self)) }
        return Data(r.dropFirst())
    }
    if w[0] == "mark" {
        if let out = ask(["diag", "--", "mark", w[1]]) { emit(out) }
        Diag.writeNow(root: Store.root, "agent.mark", ["text": w[1]])
        exit(0)
    }
    var dir = Store.root.appendingPathComponent("diag", isDirectory: true)
    if let out = ask(["diag", "--", "path"]) {
        dir = URL(fileURLWithPath: String(decoding: out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }
    if w[0] == "path" { emit(Data((dir.path + "\n").utf8)) }
    let n = w.count > 1 ? Int(w[1]) ?? 20 : 20
    let days = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
        .filter { $0.hasSuffix(".jsonl") }.sorted(by: >)
    var lines: [Substring] = []
    for day in days where lines.count < n {
        guard let text = try? String(contentsOf: dir.appendingPathComponent(day), encoding: .utf8) else { continue }
        lines = text.split(separator: "\n").suffix(n - lines.count) + lines
    }
    if call.flags.contains("--json") { emit(Data(lines.map { $0 + "\n" }.joined().utf8)) }
    let full = call.flags.contains("--full")
    var out = ""
    for l in lines {
        guard let o = (try? JSONSerialization.jsonObject(with: Data(l.utf8))) as? [String: Any],
              let ts = o["ts"] as? String, let event = o["event"] as? String else { out += l + "\n"; continue }
        // «13:20:05.123 stall ms=412 crumb=…»: the day is in the file's name.
        var parts = [ts.count >= 23 ? String(ts.dropFirst(11).prefix(12)) : ts, event]
        for k in o.keys.sorted() where k != "ts" && k != "event" {
            var v: String
            switch o[k] {
            case let a as [Any]: v = a.map { "\($0)" }.joined(separator: " | ")
            case let s as String: v = s
            case let x?: v = "\(x)"
            case nil: v = ""
            }
            if !full, v.count > DebugTree.valueCut { v = String(v.prefix(DebugTree.valueCut - 1)) + "…" }
            parts.append("\(k)=\(v)")
        }
        out += parts.joined(separator: " ") + "\n"
    }
    emit(Data(out.utf8))
}

/// `update`: the running app checks (it owns the updater, and the install replaces the bundle it runs from); its steps
/// are printed as they come, errors to standard error. Right after a launch Sparkle's own first check holds the session
/// («busy»): asked again for up to a minute. «installing» ends with Ambo quitting and Sparkle opening the new one: the
/// command waits for the new version to answer. The same contract as the other windowed apps (grids-cli
/// and tts-cli update), plus «waiting» while chats work.
@MainActor private func runUpdate(_ sent: [String]) -> Never {
    func ask(_ args: [String]) -> (lines: [[String]], done: Bool) {
        guard let r = CommandServer.send(args) else { fail("Ambo quit before the update check ended.") }
        guard r.first == 0 else { fail(String(decoding: r.dropFirst(), as: UTF8.self)) }
        let o = (try? JSONSerialization.jsonObject(with: Data(r.dropFirst()))) as? [String: Any] ?? [:]
        return ((o["lines"] as? [[String]]) ?? [], o["done"] as? Bool ?? true)
    }
    var last = "", lastText = "", installing: String?
    for attempt in 0..<30 {
        if attempt > 0 { usleep(2_000_000) }
        var r = ask(sent)
        last = ""
        while true {
            for l in r.lines where l.count == 2 {
                last = l[0]; lastText = l[1]
                switch l[0] {
                case "busy": break
                case "error": FileHandle.standardError.write(Data((l[1] + "\n").utf8))
                case "installing":
                    let p = l[1].split(separator: " ", maxSplits: 1).map(String.init)
                    installing = p.first
                    print(p.count > 1 ? p[1] : l[1])
                default: print(l[1])
                }
                fflush(stdout)
            }
            if r.done || installing != nil { break }
            usleep(300_000)
            r = ask(["update", "--poll", "--"])
        }
        if last != "busy" { break }
    }
    if last == "busy" { fail(lastText) }
    guard let installing else { exit(["current", "waiting"].contains(last) ? 0 : 1) }
    // Ambo quits, Sparkle replaces it and opens the new one: done when the bundle has the new version and it answers.
    let plist = appBundle.bundleURL.appendingPathComponent("Contents/Info.plist")
    let before = appBundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    let until = Date().addingTimeInterval(120)
    while Date() < until {
        let v = NSDictionary(contentsOf: plist)?["CFBundleShortVersionString"] as? String ?? before
        if v != before && CommandServer.answering { print("Updated to \(installing); running."); exit(0) }
        usleep(500_000)
    }
    fail("The update to \(installing) did not finish in 2 minutes.")
}

/// Polls the app until the chat's turn ends, then prints the answer (the error to standard error, exit 1).
@MainActor private func waitTurn(_ call: CLICall) -> Never {
    let limit = call.value("--timeout").flatMap(Double.init).map { Date().addingTimeInterval($0) }
    func finish(_ d: Data) -> Never {
        let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
        let answer = o["answer"] as? String ?? ""
        if !answer.isEmpty { FileHandle.standardOutput.write(Data((answer + "\n").utf8)) }
        if let e = o["error"] as? String { fail(e) }
        exit(0)
    }
    guard CommandServer.answering else {
        switch CLIState.offline.find(call.words[0]) {
        case .failure(let e): fail(e.message)
        case .success(let c): finish(Commands.turn(CLIState.offline, c))
        }
    }
    var chat = call.words[0]
    while true {
        guard let r = CommandServer.send(["wait", "--", chat]) else { fail("Ambo quit before the turn ended.") }
        guard r.first == 0 else { fail(String(decoding: r.dropFirst(), as: UTF8.self)) }
        let d = Data(r.dropFirst())
        let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
        let busy = o?["busy"] as? Bool ?? false
        // From here by its id: a number in the list, or a title, is another chat's as soon as the list moves.
        if let id = o?["id"] as? String { chat = id }
        if !busy { finish(d) }
        if let limit, Date() > limit { fail("Still working after \(call.value("--timeout") ?? "") s.") }
        usleep(300_000)
    }
}

/// Starts the app in the background (no window shown, nothing activated) and waits until it answers.
@MainActor private func startApp() {
    if CommandServer.answering { return }
    // A copy that runs and does not answer is still starting (its socket comes a moment after launch), quitting (a stop
    // just before), or an older build without the command line: waited for a while, and never started twice. Test copies
    // of other data folders may run beside this one: a test copy starts its own instance (`open -n`).
    if !isTestCopy {
        let until = Date().addingTimeInterval(15)
        while !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty {
            if CommandServer.answering { return }
            if Date() > until { fail("Ambo runs but does not answer: an older build without \(cliName)? Quit it and run again.") }
            // The run loop, not a sleep: the list of running apps is brought up to date on it.
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
    }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    var args = isTestCopy ? ["-g", "-n", appBundle.bundlePath] : ["-g", appBundle.bundlePath]
    // A test copy's own data folder and test switches (AMBO_OFFSCREEN, AMBO_IDLE_SHUTDOWN…) go with it (`open` does not
    // pass the caller's environment).
    for (k, v) in ProcessInfo.processInfo.environment.sorted(by: { $0.key < $1.key }) where isTestCopy && k.hasPrefix("AMBO_") && !v.isEmpty {
        args += ["--env", k + "=" + v]
    }
    p.arguments = args + ["--args", "--background"]
    do { try p.run() } catch { fail("Ambo could not be started: \(error.localizedDescription)") }
    p.waitUntilExit()
    let until = Date().addingTimeInterval(30)
    while !CommandServer.answering {
        if Date() > until { fail("Ambo did not start.") }
        usleep(50_000)
    }
}

@MainActor private func printStatus(_ s: [String: Any], json: Bool) -> Never {
    if json { emit(Commands.json(s) + Data("\n".utf8)) }
    var out = ""
    for k in ["version", "testCopy", "running", "windowShown", "openChat", "openChatId", "chatWindows", "dataFolder", "chats", "recentlyDeleted", "drafts", "unread",
              "working", "statuses", "backgroundTasks", "newChatModel", "pickerModels", "hiddenModels", "textSize", "work", "sidebar", "sendWith", "keepAwake", "keepAwakeLid", "followUp", "keepDeleted", "dockBounce", "compactLong", "idleCompact", "autoContinue", "folder", "saveTo", "pickerGroup", "providerOrder", "newerModels", "codex", "claudeLimits", "antigravityLimits", "codexLimits"] {
        guard let v = s[k] else { continue }
        let shown: String
        if CFGetTypeID(v as CFTypeRef) == CFBooleanGetTypeID(), let b = v as? Bool {
            shown = ["sidebar", "dockBounce", "autoContinue"].contains(k) ? (b ? "on" : "off") : (b ? "yes" : "no")
        } else if let a = v as? [String] {
            shown = a.joined(separator: k == "chatWindows" ? " | " : " ")
        } else if let d = v as? [String: Any] {
            shown = d.keys.sorted().map { "\($0) \(d[$0] ?? "")" }.joined(separator: ", ")
        } else { shown = "\(v)" }
        out += "\(k): \(shown)\n"
    }
    emit(Data(out.utf8))
}
