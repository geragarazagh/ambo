// What Ambo reads of Claude Code's own folder (~/.claude, or $CLAUDE_CONFIG_DIR): a
// session's transcript as the transcript view's messages, and the helpers (subagents) a session started, each with a
// transcript of its own. Read only: nothing is ever written there. Foundation only and isolated to no actor, so the
// big reads run off the main thread and a harness can build this file alone (Tests/helpers-harness).
//
// The helpers' files, measured 2026-12-13 on Claude Code 2.1.332 (452 of them on a developer's Mac, Tests/helpers-harness):
// - Beside the session's transcript <projects>/<slug>/<sessionId>.jsonl, a folder <sessionId>/subagents/ holds, per
//   helper, agent-<agentId>.jsonl (its transcript: the main transcript's lines, every one `isSidechain: true` with its
//   `agentId`, plus bookkeeping lines of other types: attachment, api-request, api-request-shape, api-request-blob,
//   data-flow-records) and agent-<agentId>.meta.json {agentType, description, toolUseId, spawnDepth, requestShape
//   background|foreground, model (the alias asked: «sonnet», «opus»; absent when the caller named none), finished,
//   stoppedByUser, parentAgentId}.
// - `toolUseId` is the id of the Agent tool call that started it: a step of the session's transcript (Ambo's «Started a
//   helper» step), or, for a helper's own helper (spawnDepth 2, `parentAgentId` set), a step of the parent helper's
//   transcript. Nested helpers' files sit in the same flat folder.
// - The meta file is written when the helper starts; `finished: true` is added once its final answer is in (the last
//   assistant line then has stop_reason «end_turn»), `stoppedByUser: true` when it was stopped. A helper whose process
//   died with its session (the app quit) keeps neither: its last assistant line stops at «tool_use». So a helper runs
//   while its session works and its meta says neither finished nor stopped, and its transcript has not ended its turn.
// - A Workflow run's agents sit deeper (subagents/workflows/<run>/) with no toolUseId: no step started them; left out.
import Foundation

// MARK: - Claude Code's registry of live processes

enum ClaudeRegistry {
    /// Claude Code's own folder: $CLAUDE_CONFIG_DIR of Ambo's own or of the login shell, where the CLI takes it from, else ~/.claude; AMBO_CLAUDE_DIR for tests.
    static var root: String {
        let env = ProcessInfo.processInfo.environment
        if let d = env["AMBO_CLAUDE_DIR"], !d.isEmpty { return d }
        if let d = env["CLAUDE_CONFIG_DIR"] ?? EngineEnvironment.ready?["CLAUDE_CONFIG_DIR"], !d.isEmpty { return d }
        return NSHomeDirectory() + "/.claude"
    }
    /// Where Claude Code keeps the session's transcript: its project folder is the working folder with every character
    /// but a letter or digit made «-» (/Users/me/work → -Users-me-work); any project folder holding the id
    /// otherwise.
    static func transcript(sessionId: String, cwd: String) -> String? {
        let projects = root + "/projects"
        let slug = String(cwd.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
        let direct = projects + "/" + slug + "/" + sessionId + ".jsonl"
        if FileManager.default.fileExists(atPath: direct) { return direct }
        for d in (try? FileManager.default.contentsOfDirectory(atPath: projects)) ?? [] {
            let p = projects + "/" + d + "/" + sessionId + ".jsonl"
            if FileManager.default.fileExists(atPath: p) { return p }
        }
        // Not written yet (the first prompt goes in a moment after the registry entry): followed at the expected place.
        return direct
    }
}

// MARK: - A Claude Code transcript as the transcript view's messages

enum ClaudeTranscript {
    /// One thing a transcript line holds, in order.
    enum Piece: Sendable {
        case prompt(String, Date)
        case text(String, Date)
        case thinking(String, Date)
        case tool(ToolStep, Date)
        case result(id: String, failed: Bool, output: String?)
        case model(String)
    }

    struct History: Sendable {
        var messages: [Message] = []
        var model: String?
        /// Steps whose result has not come yet: running now, if the run still lives.
        var open: [ToolStep] = []
        /// Bytes read up to the end of the last whole line: following starts here.
        var offset: UInt64 = 0
    }

    /// `sidechain`: the file is a helper's own transcript (its lines are all marked isSidechain), not a session's.
    static func read(path: String, cwd: String, sidechain: Bool = false) -> History? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        var h = History()
        // Only whole lines: a file being written ends mid-line, and that line is read once it is whole (the follower).
        let end = data.lastIndex(of: 0x0A).map { $0 + 1 } ?? data.startIndex
        h.offset = UInt64(end - data.startIndex)
        let lines = data[data.startIndex..<end].split(separator: 0x0A)
        let all = lines.flatMap { pieces(Data($0), cwd: cwd, sidechain: sidechain) }
        h.messages = messages(all, model: &h.model)
        var finished: Set<String> = []
        for p in all { if case .result(let id, _, _) = p { finished.insert(id) } }
        h.open = h.messages.compactMap(\.tool).filter { !finished.contains($0.id) }
        return h
    }

    /// The pieces in the order the transcript view shows them: the user's prompt, then the model's prose, thinking and steps,
    /// each step's result folded into it; «Worked for» on the last message of every turn that another prompt followed.
    static func messages(_ pieces: [Piece], model: inout String?) -> [Message] {
        var out: [Message] = []
        var turnStart: (index: Int, date: Date)?
        func closeTurn() {
            guard let t = turnStart, out.count - 1 > t.index else { return }
            out[out.count - 1].worked = max(0, out[out.count - 1].date.timeIntervalSince(t.date))
        }
        for p in pieces {
            switch p {
            case .prompt(let text, let d):
                closeTurn()
                out.append(Message(id: UUID(), role: .user, text: text, attachments: [], quote: nil, date: d))
                turnStart = (out.count - 1, d)
            case .text(let text, let d):
                out.append(Message(id: UUID(), role: .assistant, text: text, attachments: [], quote: nil, date: d))
            case .thinking(let text, let d):
                out.append(Message(id: UUID(), role: .assistant, text: text, attachments: [], quote: nil, date: d, kind: .thinking))
            case .tool(let step, let d):
                out.append(Message(id: UUID(), role: .assistant, text: "", attachments: [], quote: nil, date: d, kind: .tool, tool: step))
            case .result(let id, let failed, let output):
                if let i = out.lastIndex(where: { $0.tool?.id == id }) {
                    out[i].tool?.failed = failed
                    out[i].tool?.output = output
                }
            case .model(let m):
                model = m
            }
        }
        return out
    }

    nonisolated(unsafe) private static let iso: ISO8601DateFormatter = {   // read only after it is made; ISO8601DateFormatter is thread safe
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    /// One line of the transcript. Only the conversation's own lines count: in a session's transcript its main thread's
    /// (a subagent's lines, isSidechain, are a helper's), in a helper's transcript (`sidechain`) its own; never the CLI's
    /// own inserts (isMeta: skills, reminders, command output) or its bookkeeping lines (other types).
    static func pieces(_ line: Data, cwd: String, sidechain: Bool = false) -> [Piece] {
        guard let o = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return [] }
        return pieces(o, cwd: cwd, sidechain: sidechain)
    }

    static func pieces(_ o: [String: Any], cwd: String, sidechain: Bool) -> [Piece] {
        guard let type = o["type"] as? String, (o["isSidechain"] as? Bool ?? false) == sidechain else { return [] }
        let date = (o["timestamp"] as? String).flatMap { iso.date(from: $0) } ?? Date()
        // A message the user sent while the model worked is not a `user` line: Claude Code keeps it as an `attachment` of
        // type queued_command, commandMode «prompt», its text in `prompt` (a string, or blocks as a user line's content),
        // where it reached the model (measured on 2.1.332: 356 such records in one projects folder, beside 753 of mode
        // «task-notification», which are the CLI's own notices of background work, not anyone's words). An importer that
        // reads only user and assistant lines loses them.
        if type == "attachment" {
            guard let a = o["attachment"] as? [String: Any], a["type"] as? String == "queued_command",
                  a["commandMode"] as? String == "prompt" else { return [] }
            if let text = a["prompt"] as? String { return prompt(text, date) }
            let blocks = a["prompt"] as? [[String: Any]] ?? []
            return prompt(blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n\n"), date)
        }
        // A compaction's summary (isCompactSummary, «This session is being continued from a previous conversation…») is
        // the CLI's text for the model, not the user's: Claude Code's own TUI shows only that the conversation was compacted.
        guard type == "user" || type == "assistant", o["isMeta"] as? Bool != true, o["isCompactSummary"] as? Bool != true,
              let message = o["message"] as? [String: Any] else { return [] }
        if type == "user" {
            if let text = message["content"] as? String { return prompt(text, date) }
            let blocks = message["content"] as? [[String: Any]] ?? []
            var out: [Piece] = []
            for b in blocks {
                switch b["type"] as? String {
                case "tool_result":
                    if let id = b["tool_use_id"] as? String {
                        out.append(.result(id: id, failed: b["is_error"] as? Bool ?? false, output: ToolSummary.claudeOutput(b["content"])))
                    }
                case "text":
                    out += prompt(b["text"] as? String ?? "", date)
                default: break
                }
            }
            return out
        }
        var out: [Piece] = []
        if let m = message["model"] as? String, !m.isEmpty, m != "<synthetic>" { out.append(.model(m)) }
        for b in message["content"] as? [[String: Any]] ?? [] {
            switch b["type"] as? String {
            case "text":
                let t = b["text"] as? String ?? ""
                if !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.append(.text(t, date)) }
            case "thinking":
                // Claude Code keeps thinking only as its signature (the text empty) unless the run asked for it.
                let t = b["thinking"] as? String ?? ""
                if !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.append(.thinking(t, date)) }
            case "tool_use":
                guard let id = b["id"] as? String, !id.isEmpty else { continue }
                out.append(.tool(ToolSummary.claude(id: id, name: b["name"] as? String ?? "", input: b["input"] as? [String: Any] ?? [:], cwd: cwd), date))
            default: break
            }
        }
        return out
    }

    /// A prompt as the user would read it; the CLI's own wrapped lines (a slash command's echo, its output, a background task's
    /// notice, the marker an interrupt leaves) are not prompts.
    private static func prompt(_ text: String, _ date: Date) -> [Piece] {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !t.hasPrefix("<command-"), !t.hasPrefix("<local-command"), !t.hasPrefix("<system-reminder>"),
              !t.hasPrefix("<task-notification>"), !t.hasPrefix("[Request interrupted by user") else { return [] }
        return [.prompt(text, date)]
    }
}

// MARK: - The helpers a session started

/// One helper as Claude Code keeps it (the measurements at the top of this file).
struct HelperFile: Sendable, Equatable {
    var agentId: String
    /// The step that started it: in the session's transcript, or in its parent helper's.
    var toolUseId: String?
    var title: String
    var agentType: String
    /// The model alias it was asked to run on («sonnet»), when the caller named one; its transcript has the real id.
    var model: String?
    var parentAgentId: String?
    var background: Bool
    var finished: Bool
    var stopped: Bool
    /// Its own transcript.
    var transcript: String
    /// When it started: its transcript's first line (its brief); the file's birth if that has no time. Not the meta file's
    /// birth: a meta file written anew when the helper ends would move its start (seen in the stand-in, 2026-12-13).
    var created: Date
}

/// The end of a helper's transcript, read without reading it whole (its last 256 KB): what it does now, its last words,
/// its model, and whether its turn has ended.
struct HelperTail: Sendable, Equatable {
    /// Its last step when no result followed: running now, while the helper runs.
    var step: ToolStep?
    /// The last thing it did was thinking.
    var thinking = false
    /// The last line of prose it wrote.
    var said: String?
    var model: String?
    /// The last assistant line's stop_reason is «end_turn»: its final answer is in.
    var ended = false
    var modified: Date
}

enum ClaudeSubagents {
    /// The folder of a session's helpers (it exists once the session started one).
    static func folder(sessionId: String, cwd: String) -> String? {
        guard let t = ClaudeRegistry.transcript(sessionId: sessionId, cwd: cwd), t.hasSuffix(".jsonl") else { return nil }
        return String(t.dropLast(".jsonl".count)) + "/subagents"
    }

    /// One helper's meta file read; nil when it is not one of a step's (no toolUseId) or its transcript is gone.
    static func meta(folder: String, agentId: String) -> HelperFile? {
        let base = folder + "/agent-" + agentId
        let fm = FileManager.default
        guard fm.fileExists(atPath: base + ".jsonl"), let data = fm.contents(atPath: base + ".meta.json"),
              let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let created = firstTime(base + ".jsonl")
            ?? (try? fm.attributesOfItem(atPath: base + ".jsonl"))?[.creationDate] as? Date ?? Date()
        func s(_ k: String) -> String? { (o[k] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        return HelperFile(agentId: agentId, toolUseId: s("toolUseId"), title: s("description") ?? s("agentType") ?? agentId,
                          agentType: s("agentType") ?? "", model: s("model"), parentAgentId: s("parentAgentId"),
                          background: s("requestShape") == "background", finished: o["finished"] as? Bool ?? false,
                          stopped: o["stoppedByUser"] as? Bool ?? false, transcript: base + ".jsonl", created: created)
    }

    nonisolated(unsafe) private static let iso: ISO8601DateFormatter = {   // read only after it is made; thread safe
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    /// The time of a transcript's first line, from its first 8 KB (the brief's line; a longer brief has its time near
    /// its end, so the whole first line is read when it is longer, up to 1 MB).
    static func firstTime(_ path: String) -> Date? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        var data = Data()
        while data.count < 1 << 20, let chunk = try? h.read(upToCount: 8192), !chunk.isEmpty {
            data.append(chunk)
            if data.contains(0x0A) { break }
        }
        let line = data.split(separator: 0x0A, maxSplits: 1, omittingEmptySubsequences: true).first.map { Data($0) } ?? data
        guard let o = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any], let t = o["timestamp"] as? String else { return nil }
        return iso.date(from: t)
    }

    /// Every helper of the folder that a step started, oldest first.
    static func list(_ folder: String) -> [HelperFile] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        return names.compactMap { n -> HelperFile? in
            guard n.hasPrefix("agent-"), n.hasSuffix(".meta.json") else { return nil }
            let id = String(n.dropFirst("agent-".count).dropLast(".meta.json".count))
            return meta(folder: folder, agentId: id).flatMap { $0.toolUseId == nil ? nil : $0 }
        }.sorted { $0.created < $1.created }
    }

    /// The last `bytes` of a helper's transcript, read for what it does now. A step whose result follows is done; a line
    /// cut at the window's start, or still being written at the end, is skipped (it is not valid JSON).
    static func tail(_ path: String, cwd: String, bytes: Int = 256 * 1024) -> HelperTail? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        let modified = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date ?? Date()
        guard let size = try? h.seekToEnd() else { return nil }
        let from = size > UInt64(bytes) ? size - UInt64(bytes) : 0
        guard (try? h.seek(toOffset: from)) != nil, let data = try? h.readToEnd() else { return nil }
        var lines = data.split(separator: 0x0A)
        if from > 0, !lines.isEmpty { lines.removeFirst() }   // begun before the window
        var t = HelperTail(modified: modified)
        for line in lines {
            guard let o = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any] else { continue }
            if o["type"] as? String == "assistant", let stop = (o["message"] as? [String: Any])?["stop_reason"] as? String {
                t.ended = stop == "end_turn"
            }
            for p in ClaudeTranscript.pieces(o, cwd: cwd, sidechain: true) {
                switch p {
                case .tool(let s, _): t.step = s; t.thinking = false
                case .result(let id, _, _): if t.step?.id == id { t.step = nil }
                case .thinking: t.thinking = true
                case .text(let s, _):
                    t.thinking = false
                    t.step = nil
                    t.said = s.split(whereSeparator: \.isNewline).last { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.map(String.init)
                case .prompt: t.ended = false; t.step = nil
                case .model(let m): t.model = m
                }
            }
        }
        return t
    }
}

/// The folders' helpers kept between reads, so the main thread can ask «which helper did this step start?» while a
/// transcript is drawn without reading a folder every time. Unchecked Sendable: every access holds `lock`.
final class HelperIndex: @unchecked Sendable { // safe: every access holds `lock`
    static let shared = HelperIndex()
    private let lock = NSLock()
    private var folders: [String: (read: Date, files: [HelperFile])] = [:]
    private var tails: [String: (size: UInt64, tail: HelperTail)] = [:]

    /// A folder's helpers, read again when older than `fresh` seconds (a directory of small files: well under a
    /// millisecond for 40 helpers, measured 2026-12-13).
    func files(_ folder: String, fresh: TimeInterval = 1) -> [HelperFile] {
        if let c = lock.withLock({ folders[folder] }), Date().timeIntervalSince(c.read) < fresh { return c.files }
        let files = ClaudeSubagents.list(folder)
        lock.withLock { folders[folder] = (Date(), files) }
        return files
    }

    func file(_ folder: String, step toolUseId: String) -> HelperFile? {
        files(folder).first { $0.toolUseId == toolUseId }
    }

    /// A transcript's tail, read again only when the file grew or shrank.
    func tail(_ path: String, cwd: String) -> HelperTail? {
        let size = ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.uint64Value ?? 0
        if let c = lock.withLock({ tails[path] }), c.size == size { return c.tail }
        guard let t = ClaudeSubagents.tail(path, cwd: cwd) else { return nil }
        lock.withLock { tails[path] = (size, t) }
        return t
    }
}
