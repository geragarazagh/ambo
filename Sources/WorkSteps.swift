import Foundation

// The model's work between its words: one tool call as a step the transcript shows on one quiet line, and the
// short English line made from a Claude Code tool call's name and input, or from an ACP tool call of agy.
// The thinking and what the model does are shown: more information is better than less.

/// One tool call. `verb` is what the line starts with ("Read", "Ran"), `detail` what it acted on (a path, a
/// command), `symbol` an SF Symbol name for the glyph in front. `input` is the whole call as a person reads it
/// (the full command, an edit as a diff, the content written, the parameters) and `output` what came back as
/// text; both are shown when the step is expanded (any step can be opened, read,
/// copied and quoted), each capped at `ToolSummary.cap` characters.
struct ToolStep: Codable, Sendable, Equatable {
    var id: String
    var verb: String
    var detail: String
    var symbol: String
    var failed: Bool = false
    var input: String = ""
    var output: String? = nil

    init(id: String, verb: String, detail: String, symbol: String, failed: Bool = false, input: String = "",
         output: String? = nil) {
        self.id = id
        self.verb = verb
        self.detail = detail
        self.symbol = symbol
        self.failed = failed
        self.input = input
        self.output = output
    }

    // Written by hand so that a stored step without the later fields still decodes.
    private enum CodingKeys: String, CodingKey { case id, verb, detail, symbol, failed, input, output }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        verb = try c.decode(String.self, forKey: .verb)
        detail = try c.decodeIfPresent(String.self, forKey: .detail) ?? ""
        symbol = try c.decodeIfPresent(String.self, forKey: .symbol) ?? "gearshape"
        failed = try c.decodeIfPresent(Bool.self, forKey: .failed) ?? false
        input = try c.decodeIfPresent(String.self, forKey: .input) ?? ""
        output = try c.decodeIfPresent(String.self, forKey: .output)
    }
}

enum ToolSummary {
    /// The working directory of every chat; paths inside it are shown relative, other home paths with «~».
    static var cwd: String { WorkingFolder.current }

    /// Longest `input` or `output` kept, in characters; the rest is cut with a line saying how much was left out.
    static let cap = 20_000

    static func claude(id: String, name: String, input: [String: Any], cwd: String = ToolSummary.cwd) -> ToolStep {
        var step = claudeLine(id: id, name: name, input: input, cwd: cwd)
        step.input = capped(claudeInput(name: name, input: input))
        return step
    }

    private static func claudeLine(id: String, name: String, input: [String: Any], cwd: String) -> ToolStep {
        func s(_ key: String) -> String { (input[key] as? String) ?? "" }
        func path(_ p: String) -> String { ToolSummary.path(p, cwd: cwd) }
        func step(_ verb: String, _ detail: String, _ symbol: String) -> ToolStep {
            ToolStep(id: id, verb: verb, detail: oneLine(detail), symbol: symbol)
        }
        switch name {
        case "Read":
            var d = path(s("file_path"))
            if let offset = input["offset"] as? Int {
                let limit = input["limit"] as? Int
                // Wrapping: both numbers come from the model's tool input, and an offset or limit near Int.max
                // trapped here (on every opening of the chat, since Claude's own transcript is read back too).
                d += limit.map { "  lines \(offset)–\(offset &+ $0 &- 1)" } ?? "  from line \(offset)"
            }
            return step("Read", d, "doc.text")
        case "Write": return step("Wrote", path(s("file_path")), "square.and.pencil")
        case "Edit", "MultiEdit": return step("Edited", path(s("file_path")), "pencil")
        case "NotebookEdit": return step("Edited", path(s("notebook_path")), "pencil")
        case "Bash":
            let command = s("command")
            return step(input["run_in_background"] as? Bool == true ? "Started" : "Ran", command, "terminal")
        case "BashOutput": return step("Checked", "background command output", "terminal")
        case "KillShell", "KillBash": return step("Stopped", "background command", "stop.circle")
        case "TaskStop": return step("Stopped", s("task_id").isEmpty ? s("shell_id") : s("task_id"), "stop.circle")
        case "Monitor":
            let ws = (input["ws"] as? [String: Any])?["url"] as? String ?? ""
            let what = s("description").isEmpty ? (ws.isEmpty ? s("command") : ws) : s("description")
            return step("Watching", what, "eye")
        case "SendMessage": return step("Messaged", s("to") + (s("summary").isEmpty ? "" : ": " + s("summary")), "paperplane")
        case "Grep":
            var d = "\"\(s("pattern"))\""
            let p = s("path")
            if !p.isEmpty { d += " in " + path(p) }
            if let g = input["glob"] as? String, !g.isEmpty { d += " (\(g))" }
            return step("Searched", d, "magnifyingglass")
        case "Glob":
            var d = s("pattern")
            let p = s("path")
            if !p.isEmpty { d += " in " + path(p) }
            return step("Listed", d, "folder")
        case "WebFetch": return step("Opened", s("url"), "globe")
        case "WebSearch": return step("Searched the web", s("query"), "globe")
        case "Agent", "Task":
            let what = s("description").isEmpty ? s("prompt") : s("description")
            return step("Started a helper", what, "person.2")
        case "TodoWrite": return step("Updated the plan", todo(input), "checklist")
        case "Skill": return step("Used skill", s("skill").isEmpty ? s("command") : s("skill"), "book")
        case "ToolSearch": return step("Loaded tools", s("query"), "wrench.and.screwdriver")
        case "ScheduleWakeup": return step("Set a wake-up", s("reason"), "alarm")
        case "AskUserQuestion":
            // Claude's tool carries a list of questions, each with its choices.
            let asked = (input["questions"] as? [[String: Any]] ?? []).compactMap { $0["question"] as? String }
            return step("Asked", asked.isEmpty ? s("question") : asked.joined(separator: " "), "questionmark.bubble")
        default:
            if name.hasPrefix("mcp__") {
                // mcp__server__tool → «Server: tool». A plugin's server is plugin_<plugin>_<server>
                // (mcp__plugin_cloudflare_cloudflare__search): the server part alone is the name.
                let parts = name.components(separatedBy: "__").filter { !$0.isEmpty }
                var server = parts.count > 1 ? parts[1] : name
                if server.hasPrefix("plugin_"), let last = server.split(separator: "_").last { server = String(last) }
                let tool = parts.count > 2 ? parts[2...].joined(separator: " ") : ""
                return step(server.replacingOccurrences(of: "-", with: " ").capitalized + ": " +
                            tool.replacingOccurrences(of: "_", with: " "), compact(input), "puzzlepiece")
            }
            return step(name, compact(input), "gearshape")
        }
    }

    /// The whole call as a person reads it. Paths stay absolute here: this is the full form.
    private static func claudeInput(name: String, input: [String: Any]) -> String {
        func s(_ key: String) -> String { (input[key] as? String) ?? "" }
        switch name {
        case "Bash":
            let description = s("description")
            return (description.isEmpty ? "" : "# " + description + "\n") + s("command")
        case "Edit":
            return s("file_path") + "\n" + diff(old: s("old_string"), new: s("new_string"),
                                                 all: input["replace_all"] as? Bool == true)
        case "MultiEdit":
            let edits = input["edits"] as? [[String: Any]] ?? []
            return s("file_path") + "\n" + edits.map {
                diff(old: $0["old_string"] as? String ?? "", new: $0["new_string"] as? String ?? "",
                     all: $0["replace_all"] as? Bool == true)
            }.joined(separator: "\n")
        case "Write":
            return s("file_path") + "\n\n" + s("content")
        case "Read":
            var text = s("file_path")
            if let offset = input["offset"] as? Int { text += "\noffset \(offset)" }
            if let limit = input["limit"] as? Int { text += "\nlimit \(limit)" }
            if let pages = input["pages"] as? String, !pages.isEmpty { text += "\npages \(pages)" }
            return text
        case "Grep", "Glob", "WebFetch", "WebSearch", "Agent", "Task":
            return parameters(input)
        default:
            return pretty(input)
        }
    }

    /// An edit as a unified-diff-like hunk: every old line with «-», every new line with «+».
    private static func diff(old: String, new: String, all: Bool) -> String {
        func mark(_ text: String, _ sign: String) -> [String] {
            // «\r\n» is one Character, no «\n»: an edit of a Windows file was one line for the whole text.
            text.isEmpty ? [] : text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).map { sign + $0 }
        }
        return ([all ? "@@ every occurrence @@" : "@@"] + mark(old, "-") + mark(new, "+")).joined(separator: "\n")
    }

    /// «key: value» lines, keys sorted; strings as they are, anything else as compact JSON.
    private static func parameters(_ input: [String: Any]) -> String {
        input.keys.sorted().map { key -> String in
            let value = input[key]
            if let text = value as? String { return "\(key): \(text)" }
            return "\(key): " + json(value as Any, pretty: false)
        }.joined(separator: "\n")
    }

    static func pretty(_ value: Any) -> String { json(value, pretty: true) }

    private static func json(_ value: Any, pretty: Bool) -> String {
        var options: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed]
        if pretty { options.insert(.prettyPrinted) }
        guard JSONSerialization.isValidJSONObject([value]),
              let data = try? JSONSerialization.data(withJSONObject: value, options: options) else { return "\(value)" }
        return String(decoding: data, as: UTF8.self)
    }

    /// A Claude tool_result's content as text: a string as is, text blocks joined, an image as «[image]».
    static func claudeOutput(_ content: Any?) -> String? {
        if let text = content as? String { return capped(text) }
        guard let blocks = content as? [[String: Any]] else { return nil }
        let parts = blocks.map { block -> String in
            switch block["type"] as? String {
            case "text": return block["text"] as? String ?? ""
            case "image": return "[image]"
            default: return "[\(block["type"] as? String ?? "block")]"
            }
        }
        return capped(parts.joined(separator: "\n"))
    }

    /// An ACP tool call's input: the command for a shell call, else rawInput as pretty JSON, else its paths.
    static func acpInput(rawInput: Any?, command: String?, paths: [String]) -> String {
        if let command, !command.isEmpty {
            let summary = (rawInput as? [String: Any])?["toolSummary"] as? String ?? ""
            return capped((summary.isEmpty ? "" : "# " + summary + "\n") + command)
        }
        if let rawInput, !(rawInput is NSNull) { return capped(pretty(rawInput)) }
        return paths.joined(separator: "\n")
    }

    /// An ACP tool_call_update's output: its content (text blocks, diffs), else rawOutput (agy's {output}, a
    /// string, or JSON).
    static func acpOutput(content: Any?, rawOutput: Any?) -> String? {
        var parts: [String] = []
        for item in content as? [[String: Any]] ?? [] {
            switch item["type"] as? String {
            case "content":
                let inner = item["content"] as? [String: Any]
                if inner?["type"] as? String == "text", let text = inner?["text"] as? String { parts.append(text) }
                else if inner?["type"] as? String == "image" { parts.append("[image]") }
            case "diff":
                let path = item["path"] as? String ?? ""
                parts.append(path + "\n" + diff(old: item["oldText"] as? String ?? "", new: item["newText"] as? String ?? "",
                                                 all: false))
            case "terminal":
                parts.append("[terminal \(item["terminalId"] as? String ?? "")]")
            default:
                break
            }
        }
        if !parts.isEmpty { return capped(parts.joined(separator: "\n")) }
        if let text = rawOutput as? String { return capped(text) }
        if let object = rawOutput as? [String: Any] {
            if let text = object["output"] as? String { return capped(text) }
            return object.isEmpty ? nil : capped(pretty(object))
        }
        return nil
    }

    /// At most `cap` characters: the beginning and the end, with «… (N more characters)» on a line of its own between them. A
    /// build's errors and a test's result stand at the end.
    static func capped(_ text: String) -> String {
        // The CLIs' JSON leaves texts as Foundation's UTF-16, whose characters Swift counts many times slower than its own.
        var text = text
        text.makeContiguousUTF8()
        guard text.utf8.count > cap, text.count > cap else { return text }
        let tail = cap / 2
        return String(text.prefix(cap - tail)) + "\n… (\(text.count - cap) more characters)\n" + String(text.suffix(tail))
    }

    /// ACP tool_call (Antigravity). The protocol gives a human `title` and a `kind`; agy's titles are the bare
    /// command for `execute` and «File name» for files, so the line is rebuilt like Claude's where the call says
    /// more: the command from rawInput.CommandLine (agy's run_command), the path from `locations`. Measured on
    /// antigravity-cli 1.5.25, 2026-12-08: names run_command, read_file, write_file; kinds execute, read, edit.
    static func acp(id: String, title: String, kind: String?, name: String? = nil, command: String? = nil,
                    paths: [String] = [], rawInput: Any? = nil, cwd: String = ToolSummary.cwd) -> ToolStep {
        let place = paths.map { path($0, cwd: cwd) }.joined(separator: ", ")
        let symbol: String
        var verb = oneLine(title)
        var detail = ""
        switch kind {
        case "read":
            symbol = "doc.text"
            if !place.isEmpty { verb = "Read"; detail = place }
        case "edit":
            symbol = "pencil"
            if !place.isEmpty { verb = name == "write_file" ? "Wrote" : "Edited"; detail = place }
        case "delete":
            symbol = "trash"
            if !place.isEmpty { verb = "Deleted"; detail = place }
        case "move":
            symbol = "arrow.right.doc.on.clipboard"
            if !place.isEmpty { verb = "Moved"; detail = place }
        case "search":
            symbol = "magnifyingglass"
            if !title.isEmpty { verb = "Searched"; detail = title }
        case "execute":
            symbol = "terminal"
            let line = command ?? title
            if !line.isEmpty { verb = "Ran"; detail = line }
        case "think": symbol = "brain"
        case "fetch":
            symbol = "globe"
            if !title.isEmpty { verb = "Opened"; detail = title }
        default: symbol = "gearshape"
        }
        if verb.isEmpty { verb = name ?? "Tool" }
        return ToolStep(id: id, verb: verb, detail: oneLine(detail), symbol: symbol,
                        input: acpInput(rawInput: rawInput, command: kind == "execute" ? command : nil, paths: paths))
    }

    /// A path as a person reads it: relative inside the chat's directory, «~/…» elsewhere in the home folder.
    /// /tmp and /private/tmp (and /var, /etc) are the same place on macOS; models write either form.
    static func path(_ p: String, cwd: String = ToolSummary.cwd) -> String {
        guard !p.isEmpty else { return p }
        let file = unprivate(p), base = unprivate(cwd)
        if file == base { return "." }
        if file.hasPrefix(base + "/") { return String(file.dropFirst(base.count + 1)) }
        let home = NSHomeDirectory()
        if file.hasPrefix(home + "/") { return "~/" + file.dropFirst(home.count + 1) }
        return file
    }

    private static func unprivate(_ p: String) -> String {
        for top in ["/tmp", "/var", "/etc"] where p == "/private" + top || p.hasPrefix("/private" + top + "/") {
            return String(p.dropFirst("/private".count))
        }
        return p
    }

    /// First line, at most 300 characters (the view truncates to its width; the text stays selectable).
    static func oneLine(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = trimmed.split(separator: "\n", omittingEmptySubsequences: true)
        var first = lines.first.map(String.init) ?? ""
        if lines.count > 1 { first += " …" }
        if first.count > 300 { first = String(first.prefix(300)) + "…" }
        return first
    }

    private static func todo(_ input: [String: Any]) -> String {
        guard let todos = input["todos"] as? [[String: Any]] else { return "" }
        let active = todos.first { ($0["status"] as? String) == "in_progress" }
        let done = todos.filter { ($0["status"] as? String) == "completed" }.count
        let now = (active?["activeForm"] as? String) ?? (active?["content"] as? String) ?? ""
        return "\(done)/\(todos.count) done" + (now.isEmpty ? "" : " · " + now)
    }

    private static func compact(_ input: [String: Any]) -> String {
        let pairs = input.keys.sorted().compactMap { key -> String? in
            let value = input[key]
            if let v = value as? String { return v.isEmpty ? nil : v }
            if let v = value as? NSNumber { return "\(key) \(v)" }
            return nil
        }
        return pairs.joined(separator: " · ")
    }
}
