// AMBO_SELFTEST=search1224: one search over the chats, Recently Deleted and the sessions on the disk that no chat holds
// (PastSessions.swift). Guards the person's words: a session a chat holds is not shown twice, a found session cannot be written to,
// deleted or changed, and what is gone from the disk is gone from the search and its file. Makes its own sessions under AMBO_CLAUDE_DIR,
// AMBO_AGY_DIR and AMBO_CODEX_DIR (Tests/selftest gives the folders).
import AppKit

@MainActor enum Search1224 {
    private static func check(_ ok: Bool, _ what: String) { SelfTest.log((ok ? "ok   " : "FAIL ") + what) }
    private static func pause(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }

    static func run() async {
        await pause(1)
        let env = ProcessInfo.processInfo.environment, fm = FileManager.default
        guard let m = (NSApp.delegate as? AppDelegate)?.main, let w = m.window,
              let claude = env["AMBO_CLAUDE_DIR"], let agy = env["AMBO_AGY_DIR"], let codex = env["AMBO_CODEX_DIR"] else { SelfTest.log("FAIL no window or folders"); return }
        let sb = m.sidebar
        func write(_ path: String, _ lines: [[String: Any]]) {
            try? fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            let d = lines.compactMap { try? JSONSerialization.data(withJSONObject: $0, options: [.withoutEscapingSlashes]) }.joined(separator: Data("\n".utf8))
            fm.createFile(atPath: path, contents: Data(d) + Data("\n".utf8))
        }
        let s1 = UUID(), s2 = UUID(), s3 = UUID(), held = UUID(), helper = UUID()
        func claudeFile(_ id: UUID, _ asked: String, _ answered: String) -> String {
            let p = claude + "/projects/-tmp-x/" + id.uuidString.lowercased() + ".jsonl", t = "2026-12-01T10:00:00.000Z"
            write(p, [["type": "user", "cwd": "/tmp/x", "timestamp": t, "message": ["role": "user", "content": asked]],
                      ["type": "user", "timestamp": t, "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "a", "content": "напечатано инструментом жираф"]]]],
                      ["type": "assistant", "timestamp": t, "message": ["role": "assistant", "model": "claude-opus-5-6", "content": [["type": "text", "text": answered]]]]])
            return p
        }
        let p1 = claudeFile(s1, "Почини роутер в терминале", "Порт роутера занят, жираф ни при чём не назван")
        _ = claudeFile(held, "Роутер из чата Ambo", "Да")
        write(agy + "/brain/" + s2.uuidString.lowercased() + "/.system_generated/logs/transcript_full.jsonl",
              [["type": "USER_INPUT", "source": "USER_EXPLICIT", "created_at": "2026-12-02T10:00:00Z", "content": "<USER_REQUEST>\nРоутер у бабушки\n</USER_REQUEST>\n<ADDITIONAL_METADATA>\nбегемот\n</ADDITIONAL_METADATA>"],
               ["type": "PLANNER_RESPONSE", "source": "MODEL", "model": "gemini-4-neon-medium", "created_at": "2026-12-02T10:01:00Z", "content": "Перезагрузить"]])
        write(agy + "/brain/" + helper.uuidString.lowercased() + "/.system_generated/logs/transcript_full.jsonl",
              [["type": "SYSTEM_MESSAGE", "source": "SYSTEM", "content": "роутер помощника"], ["type": "PLANNER_RESPONSE", "source": "MODEL", "content": "роутер помощника"]])
        write(agy + "/brain/" + UUID().uuidString.lowercased() + "/.system_generated/logs/transcript_full.jsonl",
              [["type": "USER_INPUT", "source": "USER_EXPLICIT", "content": "<USER_REQUEST>\n" + ChatTitler.instructions + " роутер\n</USER_REQUEST>"], ["type": "PLANNER_RESPONSE", "source": "MODEL", "content": "Роутер"]])
        write(codex + "/sessions/2026/12/03/rollout-2026-12-03T10-00-00-" + s3.uuidString.lowercased() + ".jsonl",
              [["type": "session_meta", "timestamp": "2026-12-03T10:00:00.000Z", "payload": ["id": s3.uuidString.lowercased(), "cwd": "/tmp/x", "source": "cli"]],
               ["type": "event_msg", "timestamp": "2026-12-03T10:00:01.000Z", "payload": ["type": "user_message", "message": "Роутер в Codex"]],
               ["type": "event_msg", "timestamp": "2026-12-03T10:00:02.000Z", "payload": ["type": "agent_message", "message": "Готово"]]])

        let model = Catalog.model(Catalog.defaultModel) ?? Catalog.models[0]
        func chat(_ title: String, _ said: String, session: UUID? = nil) -> UUID {
            let c = Store.shared.newDraft(model: model, effort: Catalog.defaultEffort)
            Store.shared.update(c.id) {
                $0.title = title; $0.sessionId = session?.uuidString.lowercased()
                $0.messages.append(Message(id: UUID(), role: .user, text: said, attachments: [], quote: nil, date: Date()))
            }
            return c.id
        }
        let here = chat("Сеть", "Роутер из чата Ambo", session: held), gone = chat("Старое", "роутер продан"), other = chat("Обои", "Обои для Мака")
        Chats.shared.delete(gone)
        await Store.shared.freshSessions()
        check(Set(Store.shared.sessionOrder) == [s1, s2, s3] && Store.shared.sessionOrder == [s3, s2, s1], "three sessions, the newest first; a chat's own, a helper's and Ambo's own question are none (\(Store.shared.sessionOrder.count))")

        func shot(_ n: String) {   // SEARCH1224=FOLDER draws the window there
            guard let dir = env["SEARCH1224"], let v = w.contentView?.superview, let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
            v.cacheDisplay(in: v.bounds, to: r)
            try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/" + n + ".png"))
        }
        func typed(_ q: String) async { sb.search.stringValue = q; sb.reload(); await pause(0.5) }
        m.show(other); sb.select(other)
        await typed("роутер")
        check(sb.rows == [.header("Chats"), .chat(here), .header("Recently Deleted"), .chat(gone), .header("Sessions"), .chat(s3), .chat(s2), .chat(s1)], "every kind under its heading (\(sb.rows.count))")
        shot("found")
        await typed("роутер порт")
        check(sb.rows == [.header("Sessions"), .chat(s1)], "every word in one message, in any order")
        await typed("бегемот")
        check(sb.rows.isEmpty, "what a CLI adds to the person's words is not searched")
        await typed("инструментом")
        check(sb.rows.isEmpty, "what a tool printed is not searched")
        await typed("обои")
        check(sb.rows == [.chat(other)], "the chats alone need no heading")

        // Opened: read only, at the words; nothing changes it.
        await typed("занят")
        if let i = sb.rows.firstIndex(of: .chat(s1)) { sb.table.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false) }
        await pause(0.6)
        check(m.pane.chatID == s1 && m.pane.composer.isHidden && m.pane.transcript.revealed != nil, "a session opens at the words, with nowhere to write")
        shot("session")
        let n = Store.shared.chat(s1)?.messages.count
        Chats.shared.controller(s1).send(text: "Нет", attachments: [], quote: nil)
        let went = ChatOps.delete(s1, in: w)
        ChatOps.togglePin(s1, in: w)
        await pause(0.3)
        check(n == 2 && Store.shared.chat(s1)?.messages.count == 2 && !went && w.attachedSheet == nil && Store.shared.isSession(s1) && Store.shared.chat(s1)?.pinned == false
              && !Chats.shared.isWorking(s1) && fm.fileExists(atPath: p1), "it is not written to, deleted or pinned")
        sb.clearSearch(); await pause(0.4)
        check(m.pane.chatID == s1 && !sb.rows.contains(.chat(s1)) && sb.table.selectedRow < 0, "the search over, it stays open and is in no list")
        // Return before the answer to the words has come.
        sb.search.stringValue = "продан"; sb.reload()
        _ = sb.control(sb.search, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
        await pause(0.6)
        check(m.pane.chatID == gone && !m.pane.composer.isHidden, "Return opens what the words find, and the composer is back")
        sb.clearSearch()

        // The file: the person's alone; what is gone from the disk is gone from it.
        let file = Store.root.appendingPathComponent("sessions.json").path
        check((try? fm.attributesOfItem(atPath: file))?[.posixPermissions] as? Int == 0o600, "the words' file is the person's alone")
        try? fm.removeItem(atPath: p1)
        await Store.shared.freshSessions()
        let left = (try? String(contentsOfFile: file, encoding: .utf8)) ?? ""
        check(Store.shared.sessions[s1] == nil && !left.contains("занят") && left.contains("бабушки"), "a session gone from the disk leaves the search and its file")
        sb.reload(); await pause(0.4)
        // Held by a chat gone for good: its words do not come back as a session.
        Chats.shared.erase(here)
        await Store.shared.freshSessions()
        check(Store.shared.sessions[held] == nil, "the session of a chat erased is not found")
    }
}
