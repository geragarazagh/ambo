// AMBO_SELFTEST=filter1213: the sidebar's two lists (Sidebar.swift, ChatFilter): the chats and Recently Deleted; Delete, Recover, a message
// to a deleted chat, its end after the days set (RecentlyDeleted.swift), and what deleting for good leaves on the disk (SessionFiles.swift).
// Makes its own chats; run on a scratch AMBO_DATA_DIR. FILTER1213=shots draws the windows into AMBO_DATA_DIR on the way.
import AppKit

@MainActor enum Filter1213 {
    private static var pass = 0, fail = 0
    private static func check(_ ok: Bool, _ what: String) {
        if ok { pass += 1 } else { fail += 1 }
        SelfTest.log((ok ? "ok   " : "FAIL ") + what)
    }
    private static func pause(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }

    static func run() async {
        await pause(1)
        guard let m = (NSApp.delegate as? AppDelegate)?.main, let w = m.window else { SelfTest.log("FAIL no window"); return }
        let sb = m.sidebar
        let model = Catalog.model(Catalog.defaultModel) ?? Catalog.models[0]
        func chat(_ title: String, ago: Double, pinned: Bool = false, unread: Bool = false) -> UUID {
            let c = Store.shared.newDraft(model: model, effort: Catalog.defaultEffort)
            let d = Date().addingTimeInterval(-ago * 60)
            Store.shared.update(c.id) {
                $0.title = title
                $0.messages.append(Message(id: UUID(), role: .user, text: "Вопрос в чате «\(title)»", attachments: [], quote: nil, date: d))
                $0.messages.append(Message(id: UUID(), role: .assistant, text: "Ответ в чате «\(title)»", attachments: [], quote: nil, date: d))
                $0.pinned = pinned; $0.updated = d
            }
            if unread { Unread.shared.set([c.id], unread: true, in: nil) }
            return c.id
        }
        let p = chat("Статус текущих задач", ago: 30, pinned: true)
        let c1 = chat("Мерум для iPad", ago: 60, unread: true)
        let c2 = chat("Сбой сценария «Кино»", ago: 100)
        let c3 = chat("Иконка Ambo", ago: 200, unread: true)
        let c4 = chat("Роутер: VPN и Binance", ago: 300)
        let a1 = chat("Обои для Мака", ago: 3000)
        let a2 = chat("Почта мамы: отписки", ago: 6000, unread: true)
        let a3 = chat("Старый план поездки", ago: 9000)
        func settle() async { sb.reload(); await pause(0.4) }
        func chats() -> [UUID] { sb.rows.compactMap { if case .chat(let id) = $0 { return id }; return nil } }
        func name(_ id: UUID?) -> String { id.flatMap { Store.shared.chat($0)?.listTitle } ?? "nil" }
        func names() -> String {
            sb.rows.map { r -> String in
                switch r {
                case .header(let h): "[\(h)]"
                case .note: "[note]"
                case .chat(let id): name(id)
                }
            }.joined(separator: " | ")
        }
        func open(_ id: UUID) async {
            guard let i = sb.rows.firstIndex(of: .chat(id)) else { check(false, "«\(name(id))» not in the list to click: \(names())"); return }
            sb.table.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false)   // as a click: the delegate opens it
            await pause(0.3)
        }
        m.show(c2); sb.select(c2)
        await settle()
        let ids = w.toolbar?.items.map(\.itemIdentifier.rawValue) ?? []
        check(ids.contains("filterChats"), "the filter in the toolbar (\(ids))")
        check(chats() == [p, c1, c2, c3, c4, a1, a2, a3], "every chat in one list: pinned, then the rest (\(names()))")
        await open(c3)
        check(m.pane.chatID == c3 && chats().count == 8, "a chat opened stays where it was")
        sb.search.stringValue = "чате"
        sb.reload(); await pause(0.4)   // the search runs aside
        check(chats().count == 8, "a search finds every chat (\(chats().count))")
        sb.clearSearch()
        // The row's menu and its swipes.
        let row = sb.rows.firstIndex(of: .chat(c1)) ?? 0
        let left = sb.tableView(sb.table, rowActionsForRow: row, edge: .trailing), right = sb.tableView(sb.table, rowActionsForRow: row, edge: .leading)
        check(left.map { $0.image?.accessibilityDescription } == ["Delete"] && right.map { $0.image?.accessibilityDescription } == ["Pin"],
              "a swipe deletes from the right and pins from the left")
        let words = (NSApp.mainMenu?.items.compactMap(\.submenu).flatMap(\.items).map(\.title) ?? []) + ChatOptions.menu(m.pane).items.map(\.title)
        check(words.contains("Pin") && !words.contains { $0.contains("rchive") }, "no Archive in the menus")
        check(words.contains("Recently Deleted") && words.filter { $0 == "Recover" }.count == 2, "Recently Deleted and Recover in the menus")
        // A chat's file from a build with an archive: the chat is in the list, nothing lives on unseen.
        if let c = Store.shared.chat(a1), let d = try? JSONEncoder().encode(c), var o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            o["archived"] = true
            let back = (try? JSONSerialization.data(withJSONObject: o)).flatMap { try? JSONDecoder().decode(Chat.self, from: $0) }
            check(back?.id == a1, "a chat archived by an older build is read as any other")
        }
        check(CLICall.parse(["archive", "x"]) == nil && CLICall.parse(["keep-deleted", "2"]) == nil && CLICall.parse(["keep-deleted", "forever"]) != nil, "ambo-cli: no archive; the days as set")

        // Delete, the chat open: at once, the next one opens, nothing of it on the list or in a search; its file stays.
        func shot(_ n: String) {
            guard ProcessInfo.processInfo.environment["FILTER1213"] == "shots", let v = w.contentView?.superview, let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
            v.cacheDisplay(in: v.bounds, to: r)
            try? r.representation(using: .png, properties: [:])?.write(to: Store.root.appendingPathComponent(n + ".png"))
        }
        func label(_ id: UUID) -> [String] {
            guard let i = sb.rows.firstIndex(of: .chat(id)), let v = sb.table.view(atColumn: 0, row: i, makeIfNecessary: true) else { return [] }
            return v.subviews.compactMap { ($0 as? NSTextField)?.stringValue }
        }
        func onDisk(_ id: UUID) -> Bool { FileManager.default.fileExists(atPath: Store.shared.dir.appendingPathComponent(id.uuidString.lowercased() + ".json").path) }
        ChatOps.delete(c3, in: w)
        await settle()
        check(w.attachedSheet == nil && !chats().contains(c3) && m.pane.chatID == c4 && onDisk(c3), "deleted with no question; the next chat opens (\(name(m.pane.chatID)))")
        check(Store.shared.chat(c3)?.isUnread == false, "a deleted chat is not unread")
        // Closes the undo group between the two deletes, as the next click would (Basics1212.endEvent).
        if let e = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) {
            NSApp.postEvent(e, atStart: false)
        }
        await pause(0.2)
        ChatOps.delete([c2, p], in: w)
        await settle()
        check(w.attachedSheet == nil && chats() == [c1, c4, a1, a2, a3], "several at once (\(names()))")
        sb.search.stringValue = "Иконка"; sb.reload(); await pause(0.4)
        check(sb.rows == [.header("Recently Deleted"), .chat(c3)], "a search among the chats finds a deleted one under its heading")
        sb.clearSearch()
        w.undoManager?.undo(); await settle()
        check(chats() == [p, c1, c2, c4, a1, a2, a3], "undo brings both back, the pinned one pinned (\(names()))")
        ChatOps.delete([c2, p], in: w); await settle()

        // The other list.
        m.toggleRecentlyDeleted(nil); await settle()
        check(sb.rows.first == .note && Set(chats()) == [p, c2, c3] && m.pane.chatID == c4, "Recently Deleted under its note, the open chat left open (\(names()))")
        check(label(c3).contains("30 days"), "the days left where the time stands (\(label(c3)))")
        shot("deleted")
        sb.search.stringValue = "Иконка"; sb.reload(); await pause(0.4)
        check(chats() == [c3], "a search there finds the same")
        sb.clearSearch()
        await open(c3)
        check(m.pane.chatID == c3 && sb.filter == .deleted && Store.shared.chat(c3)?.isDeleted == true, "opened to be read, it stays deleted")
        let r3 = sb.rows.firstIndex(of: .chat(c3)) ?? 0
        check(sb.tableView(sb.table, rowActionsForRow: r3, edge: .leading).map { $0.image?.accessibilityDescription } == ["Recover"], "a swipe from the left recovers")
        let rec = NSMenuItem(title: "Recover", action: #selector(ChatPane.recoverChat(_:)), keyEquivalent: ""), pin = NSMenuItem(title: "Pin", action: #selector(ChatPane.togglePinChat(_:)), keyEquivalent: "")
        check(m.pane.validateMenuItem(rec) && !rec.isHidden && !m.pane.validateMenuItem(pin), "Recover is offered, Pin is not")
        shot("deleted-open")
        // A message to it: back, with the list, and it works.
        Chats.shared.controller(c3).send(text: "Продолжаем", attachments: [], quote: nil)
        await settle()
        check(Store.shared.chats[c3] != nil && sb.filter == .chats && sb.selectedID == c3 && m.pane.chatID == c3, "written to, it is back in the list, open (\(names()))")
        // Deleted at work: one question; after it the work has stopped and nothing comes to the list.
        if Chats.shared.isWorking(c3) {
            ChatOps.delete(c3, in: w); await pause(0.4)
            check(w.attachedSheet != nil && Store.shared.chats[c3] != nil, "a working chat is asked about")
            shot("working")
            if let s = w.attachedSheet { w.endSheet(s, returnCode: .alertFirstButtonReturn) }
            await pause(0.6)
            let n = Store.shared.chat(c3)?.messages.count
            await pause(6)
            check(Store.shared.deleted[c3] != nil && !Chats.shared.isWorking(c3) && Store.shared.chat(c3)?.messages.count == n && Store.shared.chat(c3)?.isUnread == false,
                  "then it sleeps: no work, no new message, no dot")
            Chats.shared.recover(c3)
            check(Store.shared.chat(c3)?.interrupted == true, "recovered, it can be continued")
        } else { check(false, "the stand-in answered too fast for the working chat's check (AMBO_STUB_DELAY)") }
        // Deleted under a window that goes on showing it (the other list on screen), then written to from there: one controller, not two.
        m.show(a1); sb.select(a1); sb.filter = .deleted; await settle()
        ChatOps.delete(a1, in: w); await settle()
        let same = m.pane.controller === Chats.shared.controller(a1)
        m.pane.controller?.send(text: "Ещё раз", attachments: [], quote: nil); await settle()
        check(same && Store.shared.chats[a1] != nil && Chats.shared.isWorking(a1) && sb.filter == .chats, "written to from the window that showed it, it works in the list")
        ChatUndo.recover([c2, p], in: w); await settle()
        check(Store.shared.deleted.isEmpty && Store.shared.chat(p)?.pinned == true, "recovered whole")
        sb.filter = .deleted; await settle()
        check(sb.rows.isEmpty, "an empty Recently Deleted")
        shot("empty")
        m.newChat(nil); await settle()
        check(sb.filter == .chats, "New Chat stands among the chats")

        // The days: each counted from its own delete; for ever never ends; a chat open in a window waits.
        m.show(c1); sb.select(c1)
        Chats.shared.delete(c4)
        let day = 86_400.0
        Chats.shared.eraseDue(Date().addingTimeInterval(29.9 * day))
        check(Store.shared.deleted[c4] != nil && KeepDeleted.month.left(Store.shared.deleted[c4]!, now: Date().addingTimeInterval(29.5 * day)) == "1 day", "the last day is still there")
        KeepDeleted.set(.forever)
        Chats.shared.eraseDue(Date().addingTimeInterval(4000 * day))
        check(Store.shared.deleted[c4] != nil && KeepDeleted.forever.left(Store.shared.deleted[c4]!) == nil, "for ever stays")
        KeepDeleted.set(.week)
        Chats.shared.eraseDue(Date().addingTimeInterval(7.1 * day)); await pause(0.4)
        check(Store.shared.chat(c4) == nil && !onDisk(c4), "a week over: gone, its file too")
        KeepDeleted.set(.month)

        // Deleted: the session stays with the chat. For good: its own files go too, another session's stay.
        let root = ProcessInfo.processInfo.environment["AMBO_CLAUDE_DIR"] ?? "", fm = FileManager.default
        let sid = UUID().uuidString.lowercased(), other = UUID().uuidString.lowercased(), dir = root + "/projects/-tmp-x"
        for s in [sid, other] {
            try? fm.createDirectory(atPath: dir + "/" + s + "/subagents", withIntermediateDirectories: true)
            try? fm.createDirectory(atPath: root + "/file-history/" + s, withIntermediateDirectories: true)
            fm.createFile(atPath: dir + "/" + s + ".jsonl", contents: Data("{}".utf8))
        }
        // What it spent, never looked at before the delete: counted all the same (SessionFiles.sweep).
        let spent = #"{"type":"assistant","timestamp":"2026-12-19T10:00:00.000Z","message":{"id":"msg_1","model":"claude-opus-5-5","usage":{"input_tokens":1000,"output_tokens":234}}}"#
        try? Data((spent + "\n").utf8).write(to: URL(fileURLWithPath: dir + "/" + sid + ".jsonl"))
        Store.shared.update(a3) { $0.provider = .claude; $0.sessionId = sid }
        Chats.shared.delete(a3)
        await pause(5)
        check(fm.fileExists(atPath: dir + "/" + sid + ".jsonl"), "a chat in Recently Deleted keeps its session")
        Chats.shared.erase(a3)
        await pause(8)
        let total = await UsageHistory.shared.summary(since: .distantPast).providers[.claude]?.total.total ?? 0
        check(total == 1234 && fm.fileExists(atPath: Store.root.appendingPathComponent("usage-archive.json").path),
              "what a deleted session spent is still counted, and on the disk (\(total))")
        check(![dir + "/" + sid + ".jsonl", dir + "/" + sid, root + "/file-history/" + sid].contains(where: fm.fileExists), "a deleted chat's session is gone from the disk")
        check([dir + "/" + other + ".jsonl", dir + "/" + other, root + "/file-history/" + other].allSatisfy(fm.fileExists), "another session's files stay")
        check(!SessionFiles.deleteClaude("../x", root: root) && !SessionFiles.deleteClaude("", root: root), "only a session id is taken")
        SelfTest.log("filter1213: \(pass)/\(pass + fail)")
        _ = w
    }
}
