import Foundation

// `engine-harness <scratch> slash`: how the engines read the «/» list and a command's answer from each CLI's own lines
// (Slash.swift), offline: no process, no turn. The lines are the makers' shapes, trimmed from real ones recorded
// 2026-12-14 (Claude Code 2.1.332: the initialize answer, the init line, commands_changed, a `/usage` answer; Antigravity
// 1.5.25: available_commands_update). The menu itself is the self-test Slash1213's.

private let initialize = #"{"type":"control_response","response":{"subtype":"success","request_id":"ambo-initialize","response":{"commands":[{"name":"echo-word","description":"Replies with the word. (project)","argumentHint":"<word>"},{"name":"bare","description":"","argumentHint":""},{"name":"model","description":"Set the AI model","argumentHint":"<model>","builtin":true},{"name":"usage","description":"Show plan usage","argumentHint":"","builtin":true,"aliases":["cost"]},{"name":"doctor","description":"Diagnose","argumentHint":"","builtin":true},{"name":"cinemac:weekend_picks (MCP)","description":"Weekend picks."}],"models":[]}}}"#
private let initLine = #"{"type":"system","subtype":"init","session_id":"s1","skills":["echo-word"],"slash_commands":["echo-word","bare","model","usage","doctor","mcp__cinemac__weekend_picks"],"terminal_slash_commands":["doctor","color","focus","reload-plugins"]}"#
private let olderInit = #"{"type":"system","subtype":"init","session_id":"s1"}"#
private let changed = #"{"type":"system","subtype":"commands_changed","session_id":"s1","commands":[{"name":"echo-word","description":"Echo.","argumentHint":"<word>"},{"name":"x"}]}"#
private let usage = #"{"type":"assistant","session_id":"s1","parent_tool_use_id":null,"local_command_run":{"command":"usage","args":""},"message":{"model":"<synthetic>","role":"assistant","content":[{"type":"text","text":"<local-command-stdout>Current week (all models): 89% used</local-command-stdout>"}],"usage":{"input_tokens":0,"output_tokens":0}}}"#
private let limit = #"{"type":"assistant","session_id":"s1","parent_tool_use_id":null,"message":{"model":"<synthetic>","role":"assistant","content":[{"type":"text","text":"You've hit your limit"}]}}"#
private let otherControl = #"{"type":"control_response","response":{"subtype":"success","request_id":"ambo-3"}}"#
private let acp = #"{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"g1","update":{"sessionUpdate":"available_commands_update","availableCommands":[{"name":"goal","description":"Run until the goal is finished."},{"name":"plan","description":"Plan first.","input":{"hint":"<task>"}},{"name":"accounts"}]}}}"#

@MainActor func runSlash() async {
    section("slash: the «/» list and a command's answer, as the engines read them")
    func wire(_ s: String) -> ClaudeWire.Kind { ClaudeWire.parse(Data(s.utf8)).kind }
    if case .commandList(let raw) = wire(initialize) {
        check("claude: the initialize answer's commands (6, with descriptions, hints, aliases)", raw.count == 6 && raw[0].hint == "<word>"
              && raw[1].description.isEmpty && raw[1].hint == nil && raw[3].aliases == ["cost"], "\(raw)")
        if case .initialized(let skills, let terminal) = wire(initLine) {
            let list = SlashParse.claude(raw, skills: Set(skills ?? []), terminal: Set(terminal ?? []))
            check("claude: skills by the init line; model and the terminal-only doctor left out; MCP as typed",
                  list.map { "\($0.kind.rawValue):\($0.name)" } == ["skill:echo-word", "command:bare", "command:usage", "command:mcp__cinemac__weekend_picks"],
                  list.map { "\($0.kind.rawValue):\($0.name)" }.joined(separator: " "))
        } else { check("claude: the init line names skills and terminal commands", false) }
    } else { check("claude: the initialize answer is the list", false) }
    // Codex: skills/list as its app-server answers, and the skill item beside the text.
    let codexAnswer: [String: Any] = ["data": [["cwd": "/w", "skills": [
        ["name": "imagegen", "description": "Long text.", "interface": ["shortDescription": "Generate images"], "path": "/s/imagegen/SKILL.md", "enabled": true],
        ["name": "off-one", "description": "x", "path": "/s/off/SKILL.md", "enabled": false],
        ["name": "openai-docs", "description": "Docs Q&A", "path": "/s/docs/SKILL.md", "enabled": true]]]]]
    let cs = SlashParse.codexSkills(codexAnswer) ?? []
    check("codex: enabled skills with their short description and path",
          cs.map { "\($0.name)|\($0.detail)|\($0.path ?? "")" } == ["imagegen|Generate images|/s/imagegen/SKILL.md", "openai-docs|Docs Q&A|/s/docs/SKILL.md"],
          cs.map(\.name).joined(separator: " "))
    let paths = Dictionary(uniqueKeysWithValues: cs.compactMap { e in e.path.map { (e.name, $0) } })
    let items = CodexWire.input("/imagegen a cat, then $openai-docs and /unknown", skills: paths)
    check("codex: a message naming skills carries a skill item for each known one, text kept",
          items.count == 3 && items[0]["type"] as? String == "text" && items[1]["name"] as? String == "imagegen"
          && items[1]["path"] as? String == "/s/imagegen/SKILL.md" && items[2]["name"] as? String == "openai-docs", "\(items)")
    check("codex: plain text, no skill item", CodexWire.input("no skills here /tmp/x", skills: paths).count == 1)
    if case .initialized(let skills, let terminal) = wire(olderInit) {
        check("claude: an init line without the lists (an older CLI) still opens the session", skills == nil && terminal == nil)
    } else { check("claude: an older init line", false) }
    if case .commandList(let raw) = wire(changed) { check("claude: commands_changed is the list again; an entry with no description kept", raw.count == 2 && raw[1].description.isEmpty) }
    else { check("claude: commands_changed", false) }
    if case .commandOutput(let t) = wire(usage) { check("claude: a local command's answer, unwrapped", t == "Current week (all models): 89% used", t) }
    else { check("claude: a local command's answer is command output", false) }
    if case .notice(let t) = wire(limit) { check("claude: other synthetic text stays a notice", t == "You've hit your limit") } else { check("claude: other synthetic text stays a notice", false) }
    if case .control(let id, let error, _) = wire(otherControl) { check("claude: other control answers still settle their request", id == "ambo-3" && error == nil) }
    else { check("claude: other control answers", false) }
    if case .update(_, .commands(let list)) = GeminiWire.parse(Data(acp.utf8)) {
        check("antigravity: available_commands_update, hint when sent, no description kept empty",
              list.map(\.name) == ["goal", "plan", "accounts"] && list[1].hint == "<task>" && list[2].detail.isEmpty && list.allSatisfy { $0.kind == .command })
    } else { check("antigravity: available_commands_update is the list", false) }
    check("«/compact» with or without instructions is Compact's road", Compaction.isCommand("/compact") && Compaction.isCommand(" /compact keep the plan")
          && !Compaction.isCommand("/compacted"))
    let failed = Results.all.filter { !$0.1 }
    print("\n\(stamp()) SUMMARY slash: \(Results.all.count - failed.count)/\(Results.all.count) passed\(failed.isEmpty ? "" : "; failed: " + failed.map(\.0).joined(separator: "; "))")
    exit(failed.isEmpty ? 0 : 1)
}
