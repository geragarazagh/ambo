// The «/» menu's content (nothing of Ambo's own, no
// phrases): the chat's provider's own skills and commands, each as its CLI reports them, so a skill is called by its exact name and a
// command runs as in the provider's terminal. The menu itself: SlashMenu.swift (Mac), ios/app/Composer.swift (phone);
// this file is Foundation only and compiled into both apps (ios/project.yml), so the two filter alike.
//
// What each maker gives, measured:
// - Claude Code 2.1.332 over stream-json. The `initialize` control request (the one the Agent SDK sends first, and
//   whose answer its supportedCommands() reads) answers `commands`: {name, description, argumentHint, builtin?,
//   aliases?}, 117 on the measured Mac, descriptions as the terminal's own menu shows them («… (user)»). The same list comes
//   again as `system`/`commands_changed` when it changes (an MCP server's prompts arrive). The `system`/`init` line,
//   written only with the first message, names the session's `skills` and its `terminal_slash_commands` (doctor, color,
//   focus, reload-plugins: they exist only in the terminal's UI). A message that begins «/name args» runs the command or
//   skill: «/usage» and «/cost» (its alias) and «/context» answer as an assistant line of model «<synthetic>» with
//   `local_command_run` {command, args}, 0 tokens; a project skill and a project command ran on Haiku as typed;
//   «/compact» is Compaction.swift's; «/clear» answers `conversation_reset` and a new session id (below).
//   An MCP server's prompt is listed as «server:prompt (MCP)» but the init line names it «mcp__server__prompt», which
//   is what is typed (Claude Code's slash-command docs: «/mcp__<server>__<prompt>»).
// - Antigravity 1.5.25 over ACP: `session/update` `available_commands_update` right after session/new or resume, each
//   {name, description} (the protocol's `input.hint` is never sent), its own commands (goal, compact, plan, …) and its
//   skills in one list. ACP gives no grouping, so Ambo shows one «Commands» section. A prompt that begins «/name» runs it
//   (the ACP spec, «Slash Commands»). Not probed for a chat with no session: session/new writes an empty conversation
//   into agy's history (measured), so a new Gemini chat shows the list the last Gemini session reported.
// - Codex 0.177.4's app-server has no «/» text commands (its slash commands live in its terminal UI); skills come from
//   `skills/list` {cwds} (name, description, path; measured with an API-key sign-in) and go with the message
//   as a `skill` input item {name, path} beside its text (the protocol's UserInput, `codex app-server
//   generate-json-schema`). The server answers only while its stdin stays open: closed at once, it exits unanswered.
//
// Not listed, by decision: «/model», «/effort» (the composer's pickers), «/clear» (in Ambo a new conversation is New
// Chat; over stream-json it starts a new session while the chat still shows the old one, an untrue picture), «/rename»
// (renames the CLI's session, not the chat: Ambo's Rename does that), the session-type-only entries the CLI itself
// marks («__…», workflow-launch-exec), and the terminal-only ones.
//
// The lists are kept per provider and working folder in <data>/commands.json, refreshed by each session's own report,
// so a new chat has its list before any process runs. A Claude folder never seen is read once by a one-shot
// `initialize`, no model turn and nothing written (--no-session-persistence; user hooks off for it, so none
// runs): the same road ModelDiscovery.swift takes for models.
import Foundation

/// One row of the «/» menu.
struct SlashEntry: Codable, Sendable, Equatable {
    enum Kind: String, Codable, Sendable {
        case skill, command
        /// A kind a later Mac may send is a command here: unknown, it made the whole chat's frame unreadable on an older phone.
        init(from d: any Decoder) throws { self = Kind(rawValue: try d.singleValueContainer().decode(String.self)) ?? .command }
    }
    var kind: Kind
    /// What follows the slash (a skill's or command's name, as typed).
    var name: String
    /// The one-line description in the secondary colour.
    var detail: String = ""
    /// The provider's argument hint, shown after «/name » as the placeholder.
    var hint: String? = nil
    /// Other names the provider takes for it («/cost» for «/usage»): typing one finds it.
    var aliases: [String]? = nil
    /// A Codex skill's SKILL.md, which its `skill` input item names (CodexEngine); nil for the others.
    var path: String? = nil

    /// What taking the row puts into the field.
    var insertion: String { "/" + name + " " }
    /// The row's title as the menu shows it.
    var title: String { "/" + name }
}

/// A raw entry of a CLI's list, parsed off the main thread (ClaudeWire, GeminiWire).
struct SlashRaw: Sendable, Equatable {
    var name: String
    var description: String
    var hint: String?
    var aliases: [String]
}

/// The folder's Codex skills by name, for the `skill` items of a message (CodexEngine): SlashCatalog's, set at launch;
/// empty where no catalog runs (the harnesses).
@MainActor enum CodexSkills {
    static var paths: (String) -> [String: String] = { _ in [:] }
}

enum SlashParse {
    /// Codex's `skills/list` result: {data: [{cwd, skills: [{name, description, path, enabled}]}]}; enabled ones only.
    static func codexSkills(_ any: Any?) -> [SlashEntry]? {
        guard let r = any as? [String: Any], let data = r["data"] as? [[String: Any]] else { return nil }
        var seen = Set<String>(), out: [SlashEntry] = []
        for d in data {
            for s in d["skills"] as? [[String: Any]] ?? [] {
                guard let name = s["name"] as? String, !name.isEmpty, s["enabled"] as? Bool != false, seen.insert(name).inserted else { continue }
                let short = (s["interface"] as? [String: Any])?["shortDescription"] as? String
                out.append(SlashEntry(kind: .skill, name: name, detail: short ?? (s["description"] as? String ?? ""), path: s["path"] as? String))
            }
        }
        return out
    }

    /// Claude Code's `commands` array (the initialize answer, commands_changed).
    static func claudeRaw(_ any: Any?) -> [SlashRaw]? {
        guard let list = any as? [Any] else { return nil }
        return list.compactMap { item in
            guard let o = item as? [String: Any], let name = o["name"] as? String, !name.isEmpty else { return nil }
            let hint = (o["argumentHint"] as? String).flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
            return SlashRaw(name: name, description: o["description"] as? String ?? "", hint: hint,
                            aliases: o["aliases"] as? [String] ?? [])
        }
    }

    /// ACP's `availableCommands` (Antigravity): {name, description, input: {hint}?}.
    static func acp(_ any: Any?) -> [SlashEntry]? {
        guard let list = any as? [Any] else { return nil }
        return list.compactMap { item in
            guard let o = item as? [String: Any], let name = o["name"] as? String, !name.isEmpty else { return nil }
            let hint = ((o["input"] as? [String: Any])?["hint"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            return SlashEntry(kind: .command, name: name, detail: oneLine(o["description"] as? String ?? ""), hint: hint)
        }
    }

    /// The names Claude Code takes but Ambo does not offer (the head of this file says why).
    static let claudeHidden: Set<String> = ["model", "effort", "clear", "rename", "workflow-launch-exec"]
    /// Claude Code 2.1.332's `terminal_slash_commands`, for a list read before any session of this Mac reported its own.
    static let claudeTerminalSeed = ["doctor", "color", "focus", "reload-plugins"]

    /// Claude's menu entries: skills (by the init line's `skills`) and commands, terminal-only ones left out.
    static func claude(_ raw: [SlashRaw], skills: Set<String>, terminal: Set<String>) -> [SlashEntry] {
        var out: [SlashEntry] = []
        var seen: Set<String> = []
        for r in raw {
            let name = invokeName(r.name)
            guard !name.hasPrefix("__"), !claudeHidden.contains(name), !terminal.contains(name), seen.insert(name).inserted else { continue }
            out.append(SlashEntry(kind: skills.contains(name) ? .skill : .command, name: name, detail: oneLine(r.description),
                                  hint: r.hint, aliases: r.aliases.isEmpty ? nil : r.aliases))
        }
        return out
    }

    /// «cinemac:weekend_picks (MCP)» is typed «mcp__cinemac__weekend_picks» (the init line's form).
    static func invokeName(_ listed: String) -> String {
        guard listed.hasSuffix(" (MCP)") else { return listed }
        let base = listed.dropLast(" (MCP)".count)
        guard let colon = base.firstIndex(of: ":") else { return String(base) }
        return "mcp__" + base[..<colon] + "__" + base[base.index(after: colon)...]
    }

    /// A description is one line in the menu; a very long one is cut by the row, not here.
    static func oneLine(_ s: String) -> String {
        s.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
    }
}

/// When the menu applies and what is typed after the slash; which rows match.
enum SlashMenuLogic {
    /// The query (the text between the slash and the caret) when the field holds nothing but whitespace before a «/»
    /// that begins it and the caret stands in the word right after it; nil otherwise. A quote token (U+FFFC) or any
    /// word before the slash, a path («/Users/x»: a second slash), or a space typed after the name close it: the CLIs
    /// take a command only at the very start of the prompt.
    static func query(_ s: String, caret: Int) -> String? {
        let ns = s as NSString
        var i = 0
        while i < ns.length, isSpace(ns.character(at: i)) { i += 1 }
        guard i < ns.length, ns.character(at: i) == 0x2F, caret > i, caret <= ns.length else { return nil }
        var end = i + 1
        while end < ns.length, !isSpace(ns.character(at: end)) { end += 1 }
        guard caret <= end else { return nil }
        // What stands between the slash and the caret (a caret moved back into the name narrows by what is before it);
        // a second slash anywhere in the word is a path.
        guard !ns.substring(with: NSRange(location: i + 1, length: end - i - 1)).contains("/") else { return nil }
        let q = ns.substring(with: NSRange(location: i + 1, length: caret - i - 1))
        return q
    }

    /// Where the slash stands (the replaced range starts there) and where the word after it ends.
    static func word(_ s: String) -> NSRange? {
        let ns = s as NSString
        var i = 0
        while i < ns.length, isSpace(ns.character(at: i)) { i += 1 }
        guard i < ns.length, ns.character(at: i) == 0x2F else { return nil }
        var end = i + 1
        while end < ns.length, !isSpace(ns.character(at: end)) { end += 1 }
        return NSRange(location: i, length: end - i)
    }

    /// The rows for a query, in sections (skills, commands), each ranked: names that begin with it first, then
    /// names that contain it, then descriptions that contain it; the provider's order within a rank.
    static func filter(_ entries: [SlashEntry], _ query: String) -> [SlashEntry] {
        let q = query.lowercased()
        func rank(_ e: SlashEntry) -> Int? {
            if q.isEmpty { return 0 }
            let names = [e.name.lowercased()] + (e.aliases ?? []).map { $0.lowercased() }
            if names.contains(where: { $0.hasPrefix(q) }) { return 0 }
            if names.contains(where: { $0.contains(q) }) { return 1 }
            if e.detail.lowercased().contains(q) { return 2 }
            return nil
        }
        var out: [SlashEntry] = []
        for kind in [SlashEntry.Kind.skill, .command] {
            let ranked = entries.enumerated().compactMap { i, e -> (Int, Int, SlashEntry)? in
                guard e.kind == kind, let r = rank(e) else { return nil }
                return (r, i, e)
            }.sorted { ($0.0, $0.1) < ($1.0, $1.1) }
            out += ranked.map(\.2)
        }
        return out
    }

    /// Return with the menu open sends what is typed, not the row, when the typed word already is that row's whole name:
    /// «/compact⏎» typed at speed sends «/compact» whatever the list shows.
    static func returnSends(typed query: String, selected: SlashEntry?) -> Bool {
        guard let e = selected else { return true }
        return query == e.name || (e.aliases ?? []).contains(query)
    }

    /// Whitespace or a line break (Foundation only: this file is compiled into the iOS app too).
    static func isSpace(_ c: unichar) -> Bool {
        guard let u = Unicode.Scalar(c) else { return false }
        return CharacterSet.whitespacesAndNewlines.contains(u)
    }

    static func sectionTitle(_ k: SlashEntry.Kind) -> String {
        switch k {
        case .skill: return "Skills"
        case .command: return "Commands"
        }
    }
}
