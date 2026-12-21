// One short-lived CLI process asked over JSON-RPC on its pipes and ended: what Codex's skills are read with (SlashCatalog.swift).
import Foundation

enum ACPOnce {
    static func run(_ binary: String, arguments: [String] = ["acp"], cwd: String,
                    initialize: [String: Any] = ["protocolVersion": 1, "clientCapabilities": [String: Any]()], initialized: Bool = false,
                    requests: [(String, [String: Any])], timeout: TimeInterval = 20)
        -> (results: [[String: Any]?], updates: [[String: Any]])? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: binary)
        p.arguments = arguments
        p.environment = EngineEnvironment.base   // the person's PATH and exports: launchd's bare ones find no node of nvm's
        p.currentDirectoryURL = URL(fileURLWithPath: cwd)
        let inp = Pipe(), out = Pipe()
        p.standardInput = inp
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        // A request written after the CLI ended (it crashed, or the timeout below killed it) must fail with EPIPE, not
        // end the app with SIGPIPE (ChildProcess sets the same on the engines' pipes).
        _ = fcntl(inp.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        // The process never outlives the call: killed at the timeout (a hung CLI), and after the last answer.
        // A CLI that ignores SIGTERM is killed two seconds on: waited for without end, it stopped every later listing.
        let pid = p.processIdentifier
        let end = { if p.isRunning { p.terminate(); DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if p.isRunning { kill(pid, SIGKILL) } } } }
        let killer = DispatchWorkItem { end() }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        defer { killer.cancel(); end(); p.waitUntilExit() }
        let reader = out.fileHandleForReading
        var buffer = Data()
        func nextLine() -> [String: Any]? {
            while true {
                if let nl = buffer.firstIndex(of: 0x0A) {
                    let line = buffer[buffer.startIndex..<nl]
                    buffer = Data(buffer[buffer.index(after: nl)...])
                    if let o = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] { return o }
                    continue
                }
                let chunk = reader.availableData
                if chunk.isEmpty { return nil }   // closed: exited or killed
                buffer.append(chunk)
            }
        }
        func send(_ id: Int, _ method: String, _ params: [String: Any]) -> Bool {
            guard let d = try? JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "method": method, "params": params]) else { return false }
            do { try inp.fileHandleForWriting.write(contentsOf: d + Data([0x0A])) } catch { return false }
            return true
        }
        var updates: [[String: Any]] = []
        func reply(_ id: Int) -> [String: Any]?? {
            while let o = nextLine() {
                if o["method"] as? String == "session/update", let u = (o["params"] as? [String: Any])?["update"] as? [String: Any] {
                    updates.append(u)
                    continue
                }
                if o["method"] != nil, let rid = o["id"] {
                    // A request from the agent (a permission): refused, nothing runs here.
                    if let d = try? JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": rid, "error": ["code": -32601, "message": "not supported"]]) {
                        try? inp.fileHandleForWriting.write(contentsOf: d + Data([0x0A]))
                    }
                    continue
                }
                if o["id"] as? Int == id { return .some(o["result"] as? [String: Any]) }
            }
            return .none
        }
        guard send(1, "initialize", initialize), case .some = reply(1) else { return nil }
        if initialized, let d = try? JSONSerialization.data(withJSONObject: ["method": "initialized", "params": [String: Any]()]) {
            try? inp.fileHandleForWriting.write(contentsOf: d + Data([0x0A]))
        }
        var results: [[String: Any]?] = []
        for (i, r) in requests.enumerated() {
            guard send(i + 2, r.0, r.1), let got = reply(i + 2) else { return nil }
            results.append(got)
        }
        return (results, updates)
    }
}
