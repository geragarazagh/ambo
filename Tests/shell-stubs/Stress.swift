// Data-safety runs (AMBO_SELFTEST=repro | stress | stress-kill | verify), against AMBO_DATA_DIR, never the user's chats.
// stress: 20 chats made fast, messages sent into streaming chats, chats switched mid-stream, a second window, drafts
// left empty, then quit mid-stream; every user message sent is written to a ledger first. stress-kill: the same, then
// waits to be killed (-9) mid-stream. verify: a fresh launch compares every chat file on disk with the ledger.
import AppKit

@MainActor enum Stress {
    private static let env = ProcessInfo.processInfo.environment
    private static var ledgerURL: URL { URL(fileURLWithPath: (env["AMBO_SELFTEST_LOG"] ?? "/tmp/ambo-selftest.log") + ".ledger.json") }
    private static var ledger: [String: [String]] = [:]
    private static var main: MainWindowController? { (NSApp.delegate as? AppDelegate)?.main }

    private static func log(_ s: String) { SelfTest.log(s) }

    private static func record(_ id: UUID, _ text: String) {
        ledger[id.uuidString, default: []].append(text)
        if let d = try? JSONEncoder().encode(ledger) { try? d.write(to: ledgerURL, options: .atomic) }
    }

    /// Types and sends through the composer, as Return does.
    private static func send(_ pane: ChatPane, _ text: String) {
        guard let id = pane.chatID else { log("FAIL send with no chat"); return }
        let before = pane.controller?.chat?.messages.filter { $0.role == .user }.count ?? 0
        pane.composer.textView.string = text
        pane.composer.textView.didChangeText()
        pane.composer.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        let after = Store.shared.chat(id)?.messages.filter { $0.role == .user }.count ?? 0
        if after == before + 1 { record(id, text) } else { log("FAIL send not taken: «\(text)» chat=\(id) users \(before)->\(after)") }
    }

    private static func pause(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }

    /// The first run's lost chats: a scripted Return read the modifier flags of the last event the app had dequeued,
    /// which was a Shift from someone typing, and made a new line instead of sending.
    static func repro() async {
        guard let m = main else { return }
        m.newChat(nil)
        let pane = m.pane
        guard let shift = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: .shift, timestamp: 0,
                                           windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                                           isARepeat: false, keyCode: 56) else { return }
        NSApp.postEvent(shift, atStart: true)
        _ = NSApp.nextEvent(matching: .flagsChanged, until: Date().addingTimeInterval(1), inMode: .default, dequeue: true)
        log("current event: type=\(NSApp.currentEvent?.type.rawValue ?? 0) shift=\(NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false)")
        let id = pane.chatID
        pane.composer.textView.string = "Scripted message"
        pane.composer.textView.didChangeText()
        pane.composer.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        let sent = id.flatMap { Store.shared.chat($0) }?.messages.count ?? 0
        log("repro: sent=\(sent > 0) composer=«\(pane.composer.textView.string.replacingOccurrences(of: "\n", with: "⏎"))» draft=\(id.map { Store.shared.isDraft($0) } ?? false)")
        await pause(3000)
    }

    static func stress(kill: Bool) async {
        guard let m = main else { log("FAIL no window"); return }
        let pane = m.pane
        var ids: [UUID] = []
        // 20 chats as fast as the code goes, each one streaming right after its first message.
        for i in 0..<20 {
            m.newChat(nil)
            guard let id = pane.chatID else { continue }
            ids.append(id)
            send(pane, "Chat \(i), first message. Киев Харьков Одесса")
        }
        log("made \(ids.count) chats, busy now: \(ids.filter { Chats.shared.isBusy($0) }.count)")
        // Switch around mid-stream (as a click in the list does) and send into running turns.
        var rng = SystemRandomNumberGenerator()
        for k in 0..<40 {
            let id = ids[Int(rng.next() % UInt64(ids.count))]
            m.sidebar.select(id)
            m.show(id)
            if k % 2 == 0 { send(pane, "Steer \(k) into a running turn") }
            await pause(Int(rng.next() % 90) + 10)
        }
        // A second window on one chat, sending from it while the main window shows another.
        ChatOps.openInNewWindow(ids[3])
        await pause(200)
        if let other = NSApp.windows.compactMap({ $0.windowController as? StandaloneWindowController }).first {
            m.show(ids[4]); m.sidebar.select(ids[4])
            send(other.pane, "From the second window")
            send(pane, "From the main window at the same time")
            await pause(300)
            other.close()
        }
        // Drafts left empty go; one sent and left at once stays.
        m.newChat(nil)
        m.show(ids[0]); m.sidebar.select(ids[0])
        m.newChat(nil)
        if let id = pane.chatID { ids.append(id) }
        send(pane, "A draft sent and left at once")
        m.show(ids[1]); m.sidebar.select(ids[1])
        // Settle part of them, then start a new round and stop mid-stream.
        await pause(2500)
        for id in ids.prefix(12) {
            m.show(id); m.sidebar.select(id)
            send(pane, "Last round for \(id.uuidString.prefix(4))")
        }
        await pause(400)
        log("mid-stream: busy \(ids.filter { Chats.shared.isBusy($0) }.count) of \(ids.count); ledger \(ledger.values.reduce(0) { $0 + $1.count }) messages")
        if kill {
            log("KILL-ME")
            try? await Task.sleep(for: .seconds(30))
        }
    }

    /// Every chat file on disk, read by a plain decoder, against the ledger: the user messages, in order, all there.
    static func verify() async {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        let files = (try? FileManager.default.contentsOfDirectory(at: Store.shared.dir, includingPropertiesForKeys: nil)) ?? []
        var disk: [String: Chat] = [:]
        var bad = 0
        for f in files where f.pathExtension == "json" {
            guard let data = try? Data(contentsOf: f), let c = try? d.decode(Chat.self, from: data) else { bad += 1; continue }
            disk[c.id.uuidString] = c
        }
        guard let data = try? Data(contentsOf: ledgerURL), let led = try? JSONDecoder().decode([String: [String]].self, from: data) else {
            log("FAIL no ledger"); return
        }
        var missing = 0, wrong = 0, extra = 0
        for (id, texts) in led {
            guard let c = disk[id] else { missing += 1; log("FAIL chat missing on disk: \(id) (\(texts.count) sent)"); continue }
            let users = c.messages.filter { $0.role == .user }.map(\.text)
            if users != texts { wrong += 1; log("FAIL chat \(id): sent \(texts.count), on disk \(users.count)") }
        }
        for (id, c) in disk where led[id] == nil { extra += 1; log("FAIL chat on disk never sent to: \(id) messages=\(c.messages.count)") }
        let empty = disk.values.filter { $0.messages.isEmpty }.count
        let assistant = disk.values.reduce(0) { $0 + $1.messages.filter { $0.role == .assistant }.count }
        log("verify: files=\(files.count) unreadable=\(bad) ledger chats=\(led.count) sent=\(led.values.reduce(0) { $0 + $1.count }) missing=\(missing) mismatched=\(wrong) unexpected=\(extra) empty=\(empty) assistant messages=\(assistant) store=\(Store.shared.chats.count)")
        log(missing + wrong + extra + bad + empty == 0 ? "VERIFY OK" : "VERIFY FAILED")
    }
}
