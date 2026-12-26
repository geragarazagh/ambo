import Darwin
import Foundation

// The engines drive the official CLIs (Claude Code, Antigravity `agy acp`) as child processes over stdio.

struct EngineConfig: Sendable {
    var provider: Provider
    var model: String           // UI id, e.g. "opus", "gemini-4-neon"
    var effort: String          // "low" | "medium" | "high" | "xhigh" | "max"
    var cwd: String
    var resumeSessionId: String?
    /// The chat's whole conversation before the message being sent, asked only when the saved session turns out to be gone
    /// (Claude Code deletes a transcript after 30 days by default, `cleanupPeriodDays`): the fresh session then gets it
    /// in front of that message. Without it the chat showed everything and the model knew only the last message.
    var conversation: (@MainActor @Sendable () -> String?)? = nil
    /// The chat's title now: the CLI's session is started under it (`Engine.rename`).
    var title: (@MainActor @Sendable () -> String)? = nil
}

/// What stands before the message of a session made anew because the saved one was gone: the conversation, one blank line, the
/// message.
enum HandoverText {
    static func prefixed(_ content: String, with block: String) -> String { block + "\n\n" + content }
}

/// What an engine reports, in the order the CLI produced it. A turn is a run of pieces: prose (`assistantText`
/// deltas), thinking (`thinking` deltas) and tool steps (`toolStarted`, later `toolFinished` with the same id).
/// A change of kind separates pieces by itself; `assistantBreak` is sent only between two prose pieces that have
/// nothing else between them (a new message of the model after a steer, or after a block the engine does not
/// show). Every step started in a turn is finished before that turn's `busy(false)`; a step the CLI never closed
/// (an interrupt, a crash) is finished there as failed, with no output.
enum EngineEvent: Sendable {
    case session(id: String)                    // persist for --resume / session/resume
    case busy(Bool)                             // a turn running (the answer is being written) or not
    case assistantText(String)                  // delta of visible assistant prose
    case assistantBreak                         // a new prose piece starts right after another one
    case thinking(String)                       // delta of the model's thinking (summarised by the provider)
    case narration(String)                      // the thinking block just streamed (its whole text) was the model's
                                                // words to the user, not reasoning: shown as prose (Claude)
    case toolStarted(ToolStep)                  // a tool call began (WorkSteps.swift)
    case toolFinished(id: String, failed: Bool, output: String?) // the call of that id ended; what came back
    case background([BackgroundTask])           // what of the session still runs outside its turn, all of it each time (Claude)
    case wakeup(Date?)                          // the model set the session to wake itself then (ScheduleWakeup); nil: called off (Claude)
    case context(used: Int, window: Int)        // for the «% of context used» readout
    case compactPoint(Int)                      // where the CLI compacts by itself, as it reports it; 0: never (Claude)
    case title(String)                          // auto title when the provider gives one
    case error(String)                          // a fact, shown quietly; the turn it came in counts as failed
    case notice(String)                         // something beside the turn went wrong (a model switch refused, an
                                                // interrupt not taken): shown quietly, the turn goes on and is no failed one
    case dropped(Int)                           // the last n messages sent were let go before the CLI had them (Stop
                                                // during start-up): the chat hands them again with its next message
    case notStarted(String)                     // the CLI could not be started, so the message reached nobody; the reason.
                                                // `busy(false)` follows it
    case switchRefused                          // the session did not take the model or effort just chosen: the picker goes back
    case taken(all: Bool)                       // the model has the oldest message sent and not yet read / every one (Claude)
    case reopened(String)                       // the saved session was gone and a fresh one has the conversation (log only)
    case retrying(RetryNote)                    // the CLI's request failed and it tries again by itself (Claude)
    case compacting(Bool)                       // the CLI compacts the conversation now / no longer (Compaction.swift; Claude)
    case compacted(before: Int?)                // it did: the tokens before, when reported (Claude's compact_boundary)
    case commands([SlashEntry], terminal: [String]?) // the session's own «/» list as its CLI reported it (Slash.swift);
                                                // terminal: Claude's terminal-only names when its init line named them
    case commandOutput(String)                  // what a command the CLI ran by itself printed (Claude's «/usage»,
                                                // «/context»): no model's words, shown quietly as the terminal shows it
}

/// A request the CLI retries by itself (Claude Code's stream-json `system`/`api_retry`): which try, of how many, when the
/// next one goes, and whether the API answered at all (no HTTP status: the connection itself failed, as offline).
struct RetryNote: Sendable, Equatable {
    var attempt: Int
    var max: Int
    var next: Date
    var connection: Bool
}

/// One background task of a session (a subagent, a background command, a monitor), as the CLI lists it in
/// `background_tasks_changed`; `since` is when this engine first saw it, `parent` the task that started it (a command a
/// subagent left running).
struct BackgroundTask: Sendable, Equatable {
    var id: String
    var kind: String        // the CLI's task_type: local_agent, local_bash, …
    var title: String       // the CLI's description
    var parent: String?
    var since: Date
}

@MainActor protocol Engine: AnyObject {
    var onEvent: ((EngineEvent) -> Void)? { get set }
    func send(text: String, attachments: [String], quote: String?)  // also while busy = steering
    /// Send Now on a queued message, while a turn runs: what the maker's own app does then.
    func sendNow(text: String, attachments: [String], quote: String?)
    func interrupt()
    func update(model: String, effort: String)  // same family only
    func shutdown()
    /// The chat got another title: the session of a living process takes it too, so that other sessions, `/resume` and the user see
    /// one name. Without a process the next start gives it.
    func rename(_ title: String)
    /// Asks the CLI to compact the conversation as its maker documents (Compaction.command); false when it cannot.
    func compact() -> Bool
    /// A CLI process of this engine lives now (Restart Session ends it: ChatController.restartSession).
    var hasProcess: Bool { get }
    /// It says `taken` when the model reads a message: one whose process ended first is sent again (Chat.unseen).
    var acknowledges: Bool { get }
}

extension Engine {
    /// An engine with no process of its own (a run Ambo only follows) has none to restart.
    var hasProcess: Bool { false }
    var acknowledges: Bool { false }
    /// Into the running turn: Codex's own button on a queued message is Steer (turn/steer), and Antigravity's Send Now hands it to the
    /// agent at its next step. Claude Code has a request of its own (ClaudeEngine).
    func sendNow(text: String, attachments: [String], quote: String?) { send(text: text, attachments: attachments, quote: quote) }
    /// agy 1.6.1 has no way to name a conversation; Codex's `thread/name/set` is left out, never tried live.
    func rename(_ title: String) {}
}

@MainActor func makeEngine(_ config: EngineConfig) -> Engine {
    EngineEnvironment.prewarm()
    switch config.provider {
    case .claude: return ClaudeEngine(config: config)
    case .gemini: return GeminiEngine(config: config)
    case .codex: return CodexEngine(config: config)
    }
}

// MARK: - Shared pieces

enum EffortLevel {
    static let ordered = ["low", "medium", "high", "xhigh", "max"]
}

/// What the user typed, as the model receives it: the quote as a Markdown blockquote first, then the message,
/// then one absolute path per attachment line. Paths, not file bytes: the model opens what it needs with its
/// own tools, so fifty videos cost fifty lines. But for a text file that asks for it in its first line (`asText`): its
/// text stands in the message. A path is an offer, and a model given 23 files opened 19 and said nothing of the other
/// four (2026-12-26); what was gathered to be read whole must not depend on that.
enum PromptText {
    static let asText = "<!-- ambo: send as text -->"
    /// Past this a file goes as its path all the same: 966 KB of mixed Russian and English were 322 thousand tokens
    /// (2026-12-26), and a model's window is a million at most.
    static let asTextLimit = 2_000_000

    /// The text of a file that asks to be sent as text; nil for every other file, which costs a read of a few bytes.
    static func fileText(_ path: String) -> String? {
        FarDisk.ask(path, nil) {
            guard let f = FileHandle(forReadingAtPath: path) else { return nil }
            defer { try? f.close() }
            let mark = Data(asText.utf8)
            guard (try? f.read(upToCount: mark.count)) == mark,
                  let rest = try? f.read(upToCount: asTextLimit + 1), rest.count <= asTextLimit else { return nil }
            return String(data: rest, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    static func compose(text: String, attachments: [String], quote: String?) -> String {
        var parts: [String] = []
        if let quote, !quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let lines = quote.trimmingCharacters(in: .newlines).split(separator: "\n", omittingEmptySubsequences: false)
            parts.append(lines.map { $0.isEmpty ? ">" : "> " + $0 }.joined(separator: "\n"))
        }
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { parts.append(text) }
        let read = attachments.map { ($0, fileText($0)) }
        let paths = read.filter { $0.1 == nil }.map(\.0)
        if !paths.isEmpty { parts.append(paths.joined(separator: "\n")) }
        for case let (path, text?) in read { parts.append("<attached_file path=\"\(path)\">\n\(text)\n</attached_file>") }
        return parts.joined(separator: "\n\n")
    }
}

/// Set once by the thread that reaps the child; read by the owner before it signals the group, so that a
/// process group id freed long ago (and possibly reused) is never signalled.
private final class ExitFlag: @unchecked Sendable { // the lock guards `value`
    private let lock = NSLock()
    private var value = false
    func set() { lock.withLock { value = true } }
    func get() -> Bool { lock.withLock { value } }
}

/// The run of pieces in one turn, kept by both engines: whether prose that starts now needs an `assistantBreak`
/// first, and which tool steps are still open. Main actor only (a plain value inside an engine).
struct TurnPieces {
    private enum Piece { case none, prose, work }
    private var last = Piece.none
    private var boundary = false
    private var open: [String] = []
    private var seen: Set<String> = []

    /// A new turn: nothing before it counts as adjacent prose. Ids seen stay remembered (the CLI may repeat them).
    mutating func newTurn() {
        last = .none
        boundary = false
    }

    /// Something the user does not see ended the current prose (a new model message, a steer, a hidden block).
    mutating func markBoundary() {
        if last == .prose { boundary = true }
    }

    /// Prose arrives; true when an `assistantBreak` must go out before it.
    mutating func prose() -> Bool {
        defer {
            last = .prose
            boundary = false
        }
        return boundary && last == .prose
    }

    /// Thinking arrives: it separates the prose around it by itself.
    mutating func thinking() {
        last = .work
        boundary = false
    }

    /// A tool step starts; false when this id was already shown (the CLI repeats lines).
    mutating func start(_ id: String) -> Bool {
        guard seen.insert(id).inserted else { return false }
        open.append(id)
        last = .work
        boundary = false
        return true
    }

    /// A tool step ends; false for an id never started here (a subagent's, or already finished).
    mutating func finish(_ id: String) -> Bool {
        guard let index = open.firstIndex(of: id) else { return false }
        open.remove(at: index)
        return true
    }

    /// The steps still open, in start order, now forgotten: the turn ended without their results.
    mutating func drainOpen() -> [String] {
        defer { open.removeAll() }
        return open
    }
}

// MARK: - Child process

struct ChildProcessError: Error, Sendable, CustomStringConvertible {
    let description: String
}

/// One CLI child in its own process group, spawned with posix_spawn so that it inherits only its three pipes
/// (POSIX_SPAWN_CLOEXEC_DEFAULT: no other engine's pipes leak into it) and so that the whole tree it starts
/// (tools, MCP servers) can be signalled at once through the group.
///
/// Threads: one blocking reader per output pipe and one waiter that reaps the child (no zombies). Callbacks
/// arrive on those threads; the engines hop to the main queue themselves.
final class ChildProcess: @unchecked Sendable { // see the safety note below
    // Safety of @unchecked Sendable: `pid` and `stdinFD` never change after init; `inputOpen` is read and
    // written only on `writeQueue`.
    let pid: pid_t
    private let stdinFD: Int32
    private let writeQueue = DispatchQueue(label: "ambo.engine.stdin")
    private var inputOpen = true
    private let exited = ExitFlag()

    init(
        executable: String,
        arguments: [String],
        environment: [String: String],
        cwd: String,
        onStdoutLine: @escaping @Sendable (Data) -> Void,
        onStderr: @escaping @Sendable (Data) -> Void,
        onExit: @escaping @Sendable (Int32) -> Void
    ) throws {
        // posix_spawn reports a working folder that is gone (a chat's project deleted or renamed, a session listed without
        // one) as ENOENT, which the error below put on the executable («claude: No such file or directory»).
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: cwd, isDirectory: &isFolder), isFolder.boolValue else {
            throw ChildProcessError(description: "the folder \(cwd.isEmpty ? "(none)" : cwd) does not exist")
        }
        guard access(cwd, X_OK) == 0 else { throw ChildProcessError(description: "the folder \(cwd) cannot be opened: \(String(cString: strerror(errno)))") }
        var inPipe: [Int32] = [-1, -1]
        var outPipe: [Int32] = [-1, -1]
        var errPipe: [Int32] = [-1, -1]
        guard pipe(&inPipe) == 0 else { throw ChildProcessError(description: "pipe: \(String(cString: strerror(errno)))") }
        guard pipe(&outPipe) == 0 else {
            ChildProcess.closeAll(inPipe)
            throw ChildProcessError(description: "pipe: \(String(cString: strerror(errno)))")
        }
        guard pipe(&errPipe) == 0 else {
            ChildProcess.closeAll(inPipe + outPipe)
            throw ChildProcessError(description: "pipe: \(String(cString: strerror(errno)))")
        }
        let all = inPipe + outPipe + errPipe
        // Close-on-exec on every end in this process, so that a Process started elsewhere in the app does not
        // inherit them (an inherited write end would keep our reader from ever seeing EOF).
        for fd in all { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, inPipe[0], 0)
        posix_spawn_file_actions_adddup2(&actions, outPipe[1], 1)
        posix_spawn_file_actions_adddup2(&actions, errPipe[1], 2)
        posix_spawn_file_actions_addchdir(&actions, cwd)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        let flags = POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
        posix_spawnattr_setflags(&attributes, Int16(flags))
        posix_spawnattr_setpgroup(&attributes, 0)
        var defaults = sigset_t()
        sigfillset(&defaults)
        sigdelset(&defaults, SIGKILL)
        sigdelset(&defaults, SIGSTOP)
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        var mask = sigset_t()
        sigemptyset(&mask)
        posix_spawnattr_setsigmask(&attributes, &mask)

        let argv: [UnsafeMutablePointer<CChar>?] = ([executable] + arguments).map { strdup($0) } + [nil]
        let envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            for pointer in argv { free(pointer) }
            for pointer in envp { free(pointer) }
        }

        var child: pid_t = 0
        let status = posix_spawn(&child, executable, &actions, &attributes, argv, envp)
        close(inPipe[0])
        close(outPipe[1])
        close(errPipe[1])
        guard status == 0 else {
            ChildProcess.closeAll([inPipe[1], outPipe[0], errPipe[0]])
            throw ChildProcessError(description: "\(executable): \(String(cString: strerror(status)))")
        }
        pid = child
        ProcessGroups.began(child)
        stdinFD = inPipe[1]
        // A write to a child that already died must fail with EPIPE, not kill the app with SIGPIPE.
        _ = fcntl(stdinFD, F_SETNOSIGPIPE, 1)

        let stdoutDone = DispatchSemaphore(value: 0)
        let stdoutFD = outPipe[0]
        let stderrFD = errPipe[0]
        let watch = ProcessGroups.Watch(child)
        let outThread = Thread {
            ChildProcess.readLines(fd: stdoutFD) { line in
                watch.lineSeen()
                onStdoutLine(line)
            }
            stdoutDone.signal()
        }
        outThread.name = "ambo.engine.stdout"
        outThread.start()
        let stderrDone = DispatchSemaphore(value: 0)
        let errThread = Thread {
            ChildProcess.readChunks(fd: stderrFD, onChunk: onStderr)
            stderrDone.signal()
        }
        errThread.name = "ambo.engine.stderr"
        errThread.start()
        let exitFlag = exited
        let spawned = child
        let waitThread = Thread {
            var raw: Int32 = 0
            while waitpid(spawned, &raw, 0) == -1 && errno == EINTR {}
            exitFlag.set()
            ProcessGroups.gone(spawned)
            // Whatever the CLI left behind (a tool or MCP server of a crashed CLI, the Bash tool's commands in groups of
            // their own) goes with it: SIGTERM, then SIGKILL to what is left.
            watch.endAll()
            // Deliver the last lines before the exit, stderr's too (the engines quote its tail as the reason the CLI
            // stopped, and it was read on its own thread: the exit could come first); a grandchild still holding either
            // pipe open must not hang us.
            let deadline = DispatchTime.now() + 2
            _ = stdoutDone.wait(timeout: deadline)
            _ = stderrDone.wait(timeout: deadline)
            let signal = raw & 0x7f
            onExit(signal == 0 ? (raw >> 8) & 0xff : -signal)
        }
        waitThread.name = "ambo.engine.wait"
        waitThread.start()
    }

    deinit {
        if !exited.get() { ChildProcess.endTree(pid) }
        let fd = stdinFD
        writeQueue.async { [inputOpen] in if inputOpen { close(fd) } }
    }

    func write(_ data: Data) {
        let fd = stdinFD
        writeQueue.async { [self] in
            guard inputOpen else { return }
            let ok = data.withUnsafeBytes { buffer -> Bool in
                guard var pointer = buffer.baseAddress else { return true }
                var left = buffer.count
                while left > 0 {
                    let written = Darwin.write(fd, pointer, left)
                    if written < 0 {
                        if errno == EINTR { continue }
                        return false
                    }
                    left -= written
                    pointer += written
                }
                return true
            }
            if !ok {
                close(fd)
                inputOpen = false
            }
        }
    }

    /// Ends the child and everything it started: SIGTERM to the group now, SIGKILL to what is left after 2 s.
    func terminate() {
        let fd = stdinFD
        writeQueue.async { [self] in
            if inputOpen {
                close(fd)
                inputOpen = false
            }
        }
        if !exited.get() { ChildProcess.endTree(pid) }
    }

    var isRunning: Bool { !exited.get() }

    private static func endTree(_ pid: pid_t) { ProcessGroups.end(pid) }

    private static func closeAll(_ fds: [Int32]) {
        for fd in fds where fd >= 0 { close(fd) }
    }

    /// Splits the stream on newlines, scanning each byte once (a single tool-result line can be megabytes).
    private static func readLines(fd: Int32, onLine: @Sendable (Data) -> Void) {
        var pending = Data()
        let size = 1 << 16
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 1)
        defer {
            buffer.deallocate()
            close(fd)
        }
        while true {
            let count = read(fd, buffer, size)
            if count < 0 {
                if errno == EINTR { continue }
                break
            }
            if count == 0 { break }
            var chunk = Data(bytes: buffer, count: count)
            while let newline = chunk.firstIndex(of: 0x0A) {
                pending.append(chunk[chunk.startIndex..<newline])
                // A thread of its own has no pool that empties: what decoding a line leaves stayed until the CLI ended (days).
                if !pending.isEmpty { autoreleasepool { onLine(pending) } }
                pending = Data()
                chunk = chunk[chunk.index(after: newline)...]
            }
            pending.append(chunk)
        }
        if !pending.isEmpty { onLine(pending) }
    }

    private static func readChunks(fd: Int32, onChunk: @Sendable (Data) -> Void) {
        let size = 1 << 14
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 1)
        defer {
            buffer.deallocate()
            close(fd)
        }
        while true {
            let count = read(fd, buffer, size)
            if count < 0 {
                if errno == EINTR { continue }
                break
            }
            if count == 0 { break }
            autoreleasepool { onChunk(Data(bytes: buffer, count: count)) }
        }
    }
}

enum JSONLine {
    static func encode(_ object: [String: Any]) -> Data? {
        guard var data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]) else {
            return nil
        }
        data.append(0x0A)
        return data
    }

    static func decode(_ line: Data) -> [String: Any]? {
        if let o = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] { return o }
        // Half of a surrogate pair (Claude Code cuts a long output by UTF-16 units, inside an emoji too): Foundation refuses the
        // whole line for it. The lone half becomes U+FFFD and the line is read once more.
        guard let text = String(data: line, encoding: .utf8), text.contains("\\u"), let half,
              case let fixed = half.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "$1\\\\ufffd"),
              fixed != text else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(fixed.utf8))) as? [String: Any]
    }
    /// A high half with no low half after it, or a low one with no high one before it; `$1`: the even run of backslashes
    /// before it (an escaped backslash is no start of an escape).
    private static let half = try? NSRegularExpression(
        pattern: #"(?<!\\)((?:\\\\)*)(?:\\u[dD][89abAB][0-9a-fA-F]{2}(?!\\u[dD][c-fC-F][0-9a-fA-F]{2})|(?<!\\u[dD][89abAB][0-9a-fA-F]{2})\\u[dD][c-fC-F][0-9a-fA-F]{2})"#)
}

/// The last few hundred characters a CLI wrote to stderr, kept for the error shown when it stops.
struct StderrTail {
    private(set) var text = ""
    mutating func append(_ chunk: String) {
        text += chunk
        if text.count > 1500 { text = String(text.suffix(1500)) }
    }
    var lastLines: String {
        text.split(separator: "\n").suffix(3).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }
}
