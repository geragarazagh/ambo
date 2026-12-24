// What the app asks Codex besides chats: whether the CLI is installed and signed in, which models it offers, and the
// account's rate limits. Each is one short conversation with `codex app-server` (JSON-RPC over stdio, the CLI's own
// protocol; CodexEngine.swift for the chats), never a request of the app's own, so Ambo never touches Codex's
// credentials. Measured on codex-cli 0.177.0, with no sign-in:
// - account/read answers {account: null, requiresOpenaiAuth: true} when nobody is signed in; signed in, account is
//   {type: "chatgpt", email, planType} or {type: "apiKey"}. requiresOpenaiAuth false: a provider that needs no OpenAI
//   sign-in (a local model through --oss), so Codex can run.
// - model/list answers without a sign-in (ComposerCatalog.swift, ModelParse.codex); Codex is offered only when signed in.
// - account/rateLimits/read: «codex account authentication required to read rate limits» without a sign-in; signed in,
//   {rateLimits: {limitId, limitName, primary, secondary: {usedPercent, windowDurationMins, resetsAt}, planType, …},
//   rateLimitsByLimitId}. Read from the generated schema, not yet from a signed-in account.
// - The server stops when its stdin closes, without answering what is still pending (measured), so stdin stays open
//   until every answer came.
// The sign-in flow itself (install, `codex login`) is the first-launch onboarding's, not here.
import Foundation

/// Whether Codex can be offered: the CLI installed and an account signed in.
@MainActor enum CodexCLI {
    /// The CLI is on disk (EngineBinary.codex: the Homebrew cask's /opt/homebrew/bin/codex, or npm's).
    static var installed: Bool { EngineBinary.codex() != nil }

    /// Whether Codex has a sign-in, as account/read last answered (ModelDiscovery asks with the model list); nil
    /// before the first answer. Kept across launches, so the picker knows at once.
    static var signedIn: Bool? {
        get { UserDefaults.standard.object(forKey: signedInKey) as? Bool }
        // nosemgrep (a setting of the app, not sensitive data)
        set { UserDefaults.standard.set(newValue, forKey: signedInKey) }
    }
    // nosemgrep (the name of a settings key, not a secret)
    private static let signedInKey = "codexSignedIn"

    /// What account/read said, for `ambo-cli status` («chatgpt plus», «apiKey»); nil when not signed in or not known.
    static var account: String? {
        get { UserDefaults.standard.string(forKey: accountKey) }
        // nosemgrep (a setting of the app, not sensitive data)
        set { UserDefaults.standard.set(newValue, forKey: accountKey) }
    }
    // nosemgrep (the name of a settings key, not a secret)
    private static let accountKey = "codexAccount"

    /// Asks the CLI now, off the main thread: installed, and signed in (nil when the CLI did not answer).
    static func check() async -> (installed: Bool, signedIn: Bool?) {
        guard let binary = EngineBinary.codex() else { return (false, false) }
        let answers = await Task.detached(priority: .utility) {
            CodexAsk.run(binary, [("account/read", Data("{}".utf8))], timeout: 20)
        }.value
        let line = answers?.first ?? nil
        return (true, CodexAccount(line.flatMap(CodexAsk.result))?.signedIn)
    }
}

/// account/read's answer, reduced.
struct CodexAccount: Sendable, Equatable {
    var signedIn: Bool
    var description: String?

    init?(_ result: [String: Any]?) {
        guard let result else { return nil }
        let account = result["account"] as? [String: Any]
        signedIn = account != nil || result["requiresOpenaiAuth"] as? Bool == false
        description = account.map { a in
            [a["type"] as? String, a["planType"] as? String].compactMap { $0 }.joined(separator: " ")
        }
    }
}

enum CodexAsk {
    /// The params of each request as JSON; ids are 1… in order, after initialize (id 0).
    typealias Request = (method: String, params: Data)

    /// One answer line's `result` object; nil for an error or another shape.
    static func result(_ line: Data) -> [String: Any]? {
        guard let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return nil }
        return o["result"] as? [String: Any]
    }

    /// One answer line's error message, if it is an error.
    static func error(_ line: Data) -> String? {
        guard let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return nil }
        return (o["error"] as? [String: Any])?["message"] as? String
    }

    /// Starts `codex app-server` in /tmp, initializes it and sends the requests; returns each request's answer line in
    /// order (nil for one that did not come), or nil when the server did not start or initialize. Blocking: call it
    /// off the main thread. AMBO_CODEX_BIN points a test copy at a stand-in server.
    static func run(_ binary: String, _ requests: [Request], timeout: TimeInterval) -> [Data?]? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: binary)
        p.arguments = ["app-server"]
        p.environment = EngineEnvironment.base
        p.currentDirectoryURL = URL(fileURLWithPath: NSTemporaryDirectory())   // not /tmp, which is every account's
        let input = Pipe(), output = Pipe()
        p.standardInput = input
        p.standardOutput = output
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        // A server that already ended must fail the write with EPIPE, not end the app with SIGPIPE (as ChildProcess).
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)

        var payload = Data()
        func line(_ s: String) { payload.append(Data((s + "\n").utf8)) }
        line(#"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"clientInfo":{"name":"ambo","title":"Ambo","version":"1.0"},"capabilities":{"experimentalApi":false,"requestAttestation":false}}}"#)
        line(#"{"jsonrpc":"2.0","method":"initialized","params":{}}"#)
        for (i, r) in requests.enumerated() {
            line(#"{"jsonrpc":"2.0","id":\#(i + 1),"method":"\#(r.method)","params":"# + String(decoding: r.params, as: UTF8.self) + "}")
        }
        try? input.fileHandleForWriting.write(contentsOf: payload)

        let box = AnswerBox(count: requests.count + 1)
        let reader = output.fileHandleForReading
        let readDone = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            var pending = Data()
            while true {
                let chunk = reader.availableData
                if chunk.isEmpty { break }
                pending.append(chunk)
                while let nl = pending.firstIndex(of: 0x0A) {
                    let l = pending[pending.startIndex..<nl]
                    pending = Data(pending[pending.index(after: nl)...])
                    if let o = try? JSONSerialization.jsonObject(with: l) as? [String: Any], o["method"] == nil, let id = o["id"] as? Int {
                        box.set(id, Data(l))
                    }
                }
                if box.complete { break }
            }
            readDone.signal()
        }
        _ = readDone.wait(timeout: .now() + timeout)
        try? input.fileHandleForWriting.close()
        if p.isRunning {
            // EOF ends it within a moment; a server that hangs is killed.
            let ended = DispatchSemaphore(value: 0)
            DispatchQueue.global(qos: .utility).async { p.waitUntilExit(); ended.signal() }
            if ended.wait(timeout: .now() + 2) == .timedOut {
                p.terminate()
                kill(p.processIdentifier, SIGKILL)
            }
        }
        let answers = box.all
        guard let initialized = answers[0], error(initialized) == nil else { return nil }
        return Array(answers.dropFirst())
    }

    /// The JSON of a params object.
    static func params(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
    }
}

/// The answers by id, filled by the reading thread; the lock guards both fields.
private final class AnswerBox: @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [Data?]
    init(count: Int) { answers = Array(repeating: nil, count: count) }
    func set(_ id: Int, _ line: Data) { lock.withLock { if answers.indices.contains(id) { answers[id] = line } } }
    var complete: Bool { lock.withLock { !answers.contains { $0 == nil } } }
    var all: [Data?] { lock.withLock { answers } }
}

extension PlanLimits {
    /// account/rateLimits/read's answer: one pool per metered limit (rateLimitsByLimitId; else the single rateLimits),
    /// named as Codex names it (limitName, else its id; «codex» is the Codex limit), each with its windows by length:
    /// 300 minutes is the 5-hour limit, 10 080 the weekly one. A window of another length has no row here and is left
    /// out rather than shown under a wrong name. nil when no window is known.
    static func parseCodex(_ result: [String: Any]) -> PlanLimits? {
        var snapshots: [[String: Any]] = []
        if let by = result["rateLimitsByLimitId"] as? [String: Any] {
            snapshots = by.keys.sorted { a, b in a == "codex" ? true : b == "codex" ? false : a < b }.compactMap { by[$0] as? [String: Any] }
        }
        if snapshots.isEmpty, let one = result["rateLimits"] as? [String: Any] { snapshots = [one] }
        var pools: [LimitPool] = []
        var plan: String?
        for s in snapshots {
            let id = s["limitId"] as? String
            let name = (s["limitName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (id == nil || id == "codex" ? "Codex" : id!)
            var pool = LimitPool(name: name, models: (s["normalModelSlug"] as? String).map { [$0] } ?? [])
            for key in ["primary", "secondary"] {
                guard let w = s[key] as? [String: Any], let used = (w["usedPercent"] as? NSNumber)?.doubleValue else { continue }
                let minutes = (w["windowDurationMins"] as? NSNumber)?.intValue
                let resets = (w["resetsAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
                switch minutes {
                case 300: pool.fiveHour = LimitWindow(used: max(0, min(100, used)), resets: resets, length: 5 * 3600)
                case 10_080: pool.week = LimitWindow(used: max(0, min(100, used)), resets: resets, length: 7 * 86400)
                default: continue
                }
            }
            if plan == nil, let p = s["planType"] as? String { plan = p }
            if pool.fiveHour != nil || pool.week != nil { pools.append(pool) }
        }
        guard !pools.isEmpty else { return nil }
        var out = PlanLimits(pools: pools)
        out.plan = plan.map { "Plan: \($0)" }
        return out
    }
}
