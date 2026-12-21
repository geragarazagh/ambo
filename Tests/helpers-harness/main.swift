// Checks of the helper readers in ClaudeFiles.swift on files of Claude Code's own shape (made here, content made up),
// then a read-only pass over the real helper folders of this Mac, if there are any.
import Foundation

var pass = 0, fail = 0
@MainActor func check(_ ok: Bool, _ what: String) {
    if ok { pass += 1 } else { fail += 1 }
    print((ok ? "ok   " : "FAIL ") + what)
}
func line(_ o: [String: Any]) -> String {
    String(decoding: (try? JSONSerialization.data(withJSONObject: o, options: [.withoutEscapingSlashes])) ?? Data(), as: UTF8.self) + "\n"
}
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : NSTemporaryDirectory()
let folder = out + "/subagents"
try? FileManager.default.removeItem(atPath: folder)
try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
let cwd = "/tmp/work"

func side(_ agent: String, _ type: String, _ message: [String: Any], ts: String = "2026-12-13T09:00:00.000Z") -> [String: Any] {
    ["parentUuid": NSNull(), "isSidechain": true, "agentId": agent, "type": type, "message": message, "timestamp": ts,
     "uuid": UUID().uuidString, "sessionId": "s1", "cwd": cwd, "version": "2.1.332"]
}

// 1. One line at a time, as the follower reads them.
let brief = line(side("a1", "user", ["role": "user", "content": "Build the sheet."]))
check(ClaudeTranscript.pieces(Data(brief.utf8), cwd: cwd, sidechain: true).count == 1, "a helper's brief is its prompt")
check(ClaudeTranscript.pieces(Data(brief.utf8), cwd: cwd).isEmpty, "the same line is not a session's own (sidechain)")
let main = line(["type": "user", "isSidechain": false, "message": ["role": "user", "content": "His message"], "timestamp": "2026-12-13T09:00:00.000Z"])
check(ClaudeTranscript.pieces(Data(main.utf8), cwd: cwd, sidechain: true).isEmpty, "a session's own line is not a helper's")
for t in ["attachment", "api-request", "api-request-shape", "api-request-blob", "data-flow-records"] {
    let l = line(["type": t, "isSidechain": true, "agentId": "a1", "message": ["role": "user", "content": "x"]])
    check(ClaudeTranscript.pieces(Data(l.utf8), cwd: cwd, sidechain: true).isEmpty, "a bookkeeping line (\(t)) is nothing")
}
let tool = line(side("a1", "assistant", ["model": "claude-sonnet-5", "stop_reason": "tool_use",
                                         "content": [["type": "tool_use", "id": "t1", "name": "Bash", "input": ["command": "swift build"]]]]))
check(ClaudeTranscript.pieces(Data(tool.dropLast(9).utf8), cwd: cwd, sidechain: true).isEmpty, "a line cut while it is written is skipped")

// 2. A whole transcript, its last line still being written.
let result = line(side("a1", "user", ["role": "user", "content": [["type": "tool_result", "tool_use_id": "t1", "content": "built", "is_error": false]]]))
let said = line(side("a1", "assistant", ["model": "claude-sonnet-5", "stop_reason": "end_turn", "content": [["type": "text", "text": "Done.\nAll built."]]]))
let path = folder + "/agent-a1.jsonl"
let whole = brief + line(["type": "attachment", "isSidechain": true, "agentId": "a1", "attachment": ["type": "x"]]) + tool
FileManager.default.createFile(atPath: path, contents: Data((whole + String(result.prefix(40))).utf8))
let h = ClaudeTranscript.read(path: path, cwd: cwd, sidechain: true)
check(h?.messages.count == 2 && h?.messages.last?.tool?.id == "t1", "read: the brief and the step, the half line left (\(h?.messages.count ?? -1))")
check(h?.offset == UInt64(whole.utf8.count), "following starts after the last whole line")
check(h?.open.map(\.id) == ["t1"], "the step is open")
check(h?.model == "claude-sonnet-5", "its model")
var t = ClaudeSubagents.tail(path, cwd: cwd)
check(t?.step?.id == "t1" && t?.ended == false, "tail: it runs the open step")
FileManager.default.createFile(atPath: path, contents: Data((whole + result + said).utf8))
t = ClaudeSubagents.tail(path, cwd: cwd)
check(t?.step == nil && t?.said == "All built." && t?.ended == true, "tail: its last words, its turn ended")
t = ClaudeSubagents.tail(path, cwd: cwd, bytes: said.utf8.count + 10)
check(t?.said == "All built.", "tail: a window that starts mid-line skips that line")

// 3. Meta files and the listing.
@MainActor func meta(_ agent: String, _ o: [String: Any]) {
    FileManager.default.createFile(atPath: folder + "/agent-" + agent + ".meta.json", contents: Data(line(o).utf8))
}
meta("a1", ["agentType": "general-purpose", "description": "Build the sheet", "toolUseId": "toolu_1", "spawnDepth": 1,
            "requestShape": "background", "model": "sonnet", "finished": true])
FileManager.default.createFile(atPath: folder + "/agent-a2.jsonl", contents: Data(line(side("a2", "user", ["role": "user", "content": "Check it."], ts: "2026-12-13T09:05:00.000Z")).utf8))
meta("a2", ["agentType": "Explore", "description": "Check it", "toolUseId": "toolu_2", "parentAgentId": "a1", "spawnDepth": 2, "requestShape": "foreground"])
meta("a3", ["agentType": "general-purpose", "description": "Gone", "toolUseId": "toolu_3"])   // no transcript
FileManager.default.createFile(atPath: folder + "/agent-a4.jsonl", contents: Data(brief.utf8))
meta("a4", ["agentType": "general-purpose", "description": "A workflow's agent"])            // no step started it
let files = ClaudeSubagents.list(folder)
check(files.map(\.agentId) == ["a1", "a2"], "the listing: the helpers a step started with a transcript, oldest first (\(files.map(\.agentId)))")
check(files.first?.finished == true && files.first?.background == true && files.first?.model == "sonnet", "the meta's fields")
check(files.last?.parentAgentId == "a1" && files.last?.agentType == "Explore", "a helper's helper names its parent")
let iso = ISO8601DateFormatter(); iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
check(files.last?.created == iso.date(from: "2026-12-13T09:05:00.000Z"), "its start is its first line's time")
check(HelperIndex.shared.file(folder, step: "toolu_2")?.agentId == "a2", "the index finds a helper by its step")
check(HelperIndex.shared.file(folder, step: "toolu_3") == nil, "not one whose transcript is gone")

// 4. The real folders of this Mac, read only: every helper listed and its tail read.
let projects = NSHomeDirectory() + "/.claude/projects"
var folders = 0, helpers = 0, bad = 0
for p in (try? FileManager.default.contentsOfDirectory(atPath: projects)) ?? [] {
    for s in (try? FileManager.default.contentsOfDirectory(atPath: projects + "/" + p)) ?? [] {
        let f = projects + "/" + p + "/" + s + "/subagents"
        guard FileManager.default.fileExists(atPath: f) else { continue }
        folders += 1
        for h in ClaudeSubagents.list(f) {
            helpers += 1
            if ClaudeSubagents.tail(h.transcript, cwd: "/") == nil { bad += 1 }
        }
    }
}
if folders > 0 { check(bad == 0, "this Mac's \(helpers) helpers in \(folders) folders all read (\(bad) failed)") }
print("helpers-harness: \(pass) ok, \(fail) FAIL")
exit(fail == 0 ? 0 : 1)
