// The «/» menu's lists on the Mac: each provider's entries per working folder as its sessions last reported them, kept
// in <data>/commands.json so a new chat has them before any process runs; the phone reads them from here (RemoteServer),
// never a copy of its own. What each CLI reports and why some entries are left out: Slash.swift.
import Foundation

@MainActor final class SlashCatalog {
    static let shared = SlashCatalog()
    /// Posted when a list changed (the composer's open menu, the phone).
    static let changed = Notification.Name("ambo.slash.changed")

    private struct Stored: Codable, Sendable {
        var entries: [SlashEntry]
        var date: Date
    }
    private struct File: Codable, Sendable {
        /// "<provider>\n<folder>" → the list; "<provider>" alone → the last list of any folder (a folder never seen).
        var lists: [String: Stored] = [:]
        /// Claude Code's `terminal_slash_commands` as the last init line named them.
        var claudeTerminal: [String]?
    }

    private var file: File
    private let url = Store.root.appendingPathComponent("commands.json")
    /// Folders read by the one-shot this launch (once each, success or not).
    private var probed: Set<String> = []

    private init() {
        file = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(File.self, from: $0) } ?? File()
    }

    // MARK: provider lists

    /// What the menu lists for a provider in a folder: the folder's own last list, else the provider's last of any folder.
    func entries(_ p: Provider, folder: String) -> [SlashEntry] {
        (file.lists[key(p, folder)] ?? file.lists[p.rawValue])?.entries ?? []
    }

    /// Whether this folder has a list of its own (else `entries` falls back, and Claude's is read once: `ensure`).
    func has(_ p: Provider, folder: String) -> Bool { file.lists[key(p, folder)] != nil }

    /// A session's report: kept for its folder and as the provider's latest; listeners told when it changed.
    func set(_ p: Provider, folder: String, entries: [SlashEntry], terminal: [String]? = nil) {
        var changed = file.lists[key(p, folder)]?.entries != entries
        let latest = file.lists[p.rawValue]?.entries != entries
        let now = Date()
        file.lists[key(p, folder)] = Stored(entries: entries, date: now)
        file.lists[p.rawValue] = Stored(entries: entries, date: now)
        if p == .claude, let terminal, terminal != file.claudeTerminal { file.claudeTerminal = terminal; changed = true }
        if changed || latest { save() }
        if changed { NotificationCenter.default.post(name: Self.changed, object: nil) }
    }

    /// Terminal-only names to leave out of a list read without an init line (the one-shot).
    var claudeTerminal: Set<String> { Set(file.claudeTerminal ?? SlashParse.claudeTerminalSeed) }
    /// Skill names Claude's sessions reported, for a list read without an init line.
    var claudeSkills: Set<String> {
        Set(file.lists.filter { $0.key.hasPrefix(Provider.claude.rawValue) }.values.flatMap { $0.entries.filter { $0.kind == .skill }.map(\.name) })
    }

    private func key(_ p: Provider, _ folder: String) -> String { p.rawValue + "\n" + folder }

    private static let writer = DispatchQueue(label: "ambo.slash.save", qos: .utility)
    /// Off the main thread: half a megabyte for many folders, written at every session's start.
    private func save() {
        let file = file, url = url
        Self.writer.async {
            let enc = JSONEncoder()
            enc.outputFormatting = [.sortedKeys]
            guard let d = try? enc.encode(file) else { return }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? d.write(to: url, options: .atomic)
        }
    }

    /// Claude: a folder with no list of its own is read once, by the `initialize` control request alone (no model turn,
    /// no session written, the user's hooks off for it: `disableAllHooks` in flag settings, which outrank the user's own; measured
    /// 2026-12-14, ~1 s). Antigravity is not probed (Slash.swift: session/new writes a conversation). A test copy runs
    /// it only against AMBO_CLAUDE_COMMANDS (a stand-in fed the request on stdin) or with AMBO_LIVE_MODELS=1.
    func ensure(_ p: Provider, folder: String) {
        if p == .codex { ensureCodex(folder: folder); return }
        guard p == .claude, !has(p, folder: folder), probed.insert(folder).inserted else { return }
        let env = EngineBinary.readsStandIns ? ProcessInfo.processInfo.environment : [:]
        let stub = env["AMBO_CLAUDE_COMMANDS"].flatMap { $0.isEmpty ? nil : $0 }
        if TestBuild.on, stub == nil, env["AMBO_LIVE_MODELS"] != "1" { return }
        guard let path = stub ?? EngineBinary.claude() else { return }
        let args = stub != nil ? [] : ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                                       "--no-session-persistence", "--settings", #"{"disableAllHooks":true}"#]
        let request = Data((#"{"type":"control_request","request_id":"ambo-commands","request":{"subtype":"initialize"}}"# + "\n").utf8)
        let skills = claudeSkills, terminal = claudeTerminal
        Task.detached(priority: .utility) {
            let out = OneShot.run(path, args, stdin: request, environment: EngineEnvironment.claude, cwd: folder, timeout: 30)
            let raw = out.flatMap { $0.status == 0 ? Self.initializeAnswer($0.stdout) : nil }
            await MainActor.run {
                guard let raw else {
                    Diag.log("slash.fail", ["folder": folder])
                    return
                }
                // A session of the folder may have reported meanwhile: its list (with the init line's kinds) wins.
                guard !SlashCatalog.shared.has(.claude, folder: folder) else { return }
                SlashCatalog.shared.set(.claude, folder: folder, entries: SlashParse.claude(raw, skills: skills, terminal: terminal))
            }
        }
    }

    /// The `commands` of the initialize answer among a one-shot's lines.
    nonisolated static func initializeAnswer(_ out: Data) -> [SlashRaw]? {
        for line in out.split(separator: UInt8(ascii: "\n")) {
            guard let o = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any], o["type"] as? String == "control_response",
                  let r = o["response"] as? [String: Any], let answer = r["response"] as? [String: Any],
                  let list = SlashParse.claudeRaw(answer["commands"]) else { continue }
            return list
        }
        return nil
    }

    /// Codex: the folder's skills from its app-server's `skills/list`, read again for each new chat (a skill added
    /// on disk shows the next time). A test copy reads them only from AMBO_CODEX_BIN's stand-in.
    private var codexProbing: Set<String> = [], codexRead: [String: Date] = [:]
    private func ensureCodex(folder: String) {
        // The composer asks at every change of its chat: a process each time. Once a minute sees a skill just added.
        if let at = codexRead[folder], Date().timeIntervalSince(at) < 60 { return }
        guard let path = EngineBinary.codex(), codexProbing.insert(folder).inserted else { return }   // looked for again once Codex is there
        if TestBuild.on, (ProcessInfo.processInfo.environment["AMBO_CODEX_BIN"] ?? "").isEmpty { codexProbing.remove(folder); return }
        Task.detached(priority: .utility) {
            let skills = Self.codexSkills(path, folder: folder)
            await MainActor.run {
                SlashCatalog.shared.codexProbing.remove(folder)
                SlashCatalog.shared.codexRead[folder] = Date()
                if let skills { SlashCatalog.shared.set(.codex, folder: folder, entries: skills) } else { Diag.log("slash.fail", ["folder": folder, "provider": "codex"]) }
            }
        }
    }

    nonisolated static var codexInitialize: [String: Any] {
        ["clientInfo": ["name": "ambo", "title": "Ambo", "version": "1.0"], "capabilities": ["experimentalApi": false, "requestAttestation": false]]
    }

    /// One app-server, asked skills/list and ended (ACPOnce: a process that dies early or says nothing costs this answer, never
    /// the app; the copy of it that stood here could end Ambo with SIGPIPE).
    nonisolated static func codexSkills(_ path: String, folder: String) -> [SlashEntry]? {
        guard let got = ACPOnce.run(path, arguments: ["app-server"], cwd: folder, initialize: codexInitialize, initialized: true,
                                    requests: [("skills/list", ["cwds": [folder]])], timeout: 15), let r = got.results.first ?? nil else { return nil }
        return SlashParse.codexSkills(r)
    }

    /// The Codex skills of a folder by name, for the `skill` input items of a message (CodexSkills.paths, CodexEngine).
    func codexSkillPaths(_ folder: String) -> [String: String] {
        Dictionary(entries(.codex, folder: folder).compactMap { e in e.path.map { (e.name, $0) } }, uniquingKeysWith: { a, _ in a })
    }

    /// The whole menu for a chat: its provider's own, nothing of Ambo's.
    func menu(_ p: Provider, folder: String) -> [SlashEntry] { entries(p, folder: folder) }
}
