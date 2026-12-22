// Where the CLIs live and the environment they run in, apart from the engines: the stand-in build (Tests/shell-stubs)
// leaves the engines out, and the one-shot commands beside them (the CLIs' usage commands for the limits, Haiku's chat titles) need
// both.
import Foundation
import Synchronization

enum EngineBinary {
    /// The makers' own installers and Homebrew first; then wherever the person's own shell finds the command (nvm, Volta, mise,
    /// a custom npm prefix), which was told «not installed».
    static func claude() -> String? {
        // ~/.local/bin first: Anthropic's native installer, which updates itself; then a Homebrew cask.
        first([NSHomeDirectory() + "/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]) ?? onPath("claude")
    }

    static func agy() -> String? {
        // ~/.local/bin: Google's own installer (antigravity.google/cli/install.sh), the route that updates itself.
        first([NSHomeDirectory() + "/.local/bin/agy", "/opt/homebrew/bin/agy", "/usr/local/bin/agy"]) ?? onPath("agy")
    }

    /// OpenAI's Codex CLI, from its official Homebrew cask (`brew install --cask codex`) or npm (`@openai/codex`).
    /// AMBO_CODEX_BIN points a test copy or the engine harness at a stand-in app-server script. The real app never reads
    /// it: `open --env AMBO_CODEX_BIN=/tmp/x /Applications/Ambo.app` (or `ambo-cli start`, which passes AMBO_ variables on)
    /// would run any program with Ambo's privacy grants.
    /// By where the program itself lies: run through ambo-cli's symlink, Bundle.main is the link's folder, and the real app
    /// took itself for a harness (AMBO_DATA_DIR then changed the person's own chats, unwarned).
    static let readsStandIns: Bool = {
        if TestBuild.on { return true }
        let program = URL(fileURLWithPath: Bundle.main.executablePath ?? CommandLine.arguments[0]).resolvingSymlinksInPath()
        guard program.path.contains(".app/Contents/MacOS/") else { return true }
        // An app, a fork's own too, is a real one unless it is a test copy (as CLI.swift tells one).
        let app = program.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return app.lastPathComponent == "Ambo Test.app" || Bundle(url: app)?.object(forInfoDictionaryKey: "AmboTestBuild") as? Bool == true
    }()

    static func codex() -> String? {
        if readsStandIns, let s = ProcessInfo.processInfo.environment["AMBO_CODEX_BIN"], !s.isEmpty {
            return FileManager.default.isExecutableFile(atPath: s) ? s : nil
        }
        return first(["/opt/homebrew/bin/codex", "/usr/local/bin/codex", NSHomeDirectory() + "/.local/bin/codex"]) ?? onPath("codex")
    }

    private static func onPath(_ name: String) -> String? {
        first((EngineEnvironment.person["PATH"] ?? "").split(separator: ":").filter { $0.hasPrefix("/") }.map { "\($0)/\(name)" })
    }

    private static func first(_ paths: [String]) -> String? {
        paths.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}

/// The environment the CLIs run in: the user's login shell environment, as a Terminal window would have it,
/// so PATH, Homebrew and the user's exports match what the CLIs see from a terminal. An app started from the
/// Dock gets only launchd's bare environment; inheriting the parent's would also leak a host's variables (an
/// app started from inside Claude Code would pass CLAUDECODE and friends to the child).
enum EngineEnvironment {
    /// The person's own environment, as their terminal has it.
    /// When the login shell did not answer in its time (a slow profile at login, a cold disk), the fallback is used and
    /// the shell is asked again in the background, at most once a minute, until it answers: kept until quit, the
    /// fallback hid every tool found only through the shell (nvm, mise) as «Not installed».
    static var person: [String: String] {
        let (env, probed) = first
        guard !probed else { return env }
        let due = retryAt.withLock { at -> Bool in
            guard Date() >= at else { return false }
            at = Date().addingTimeInterval(60)
            return true
        }
        if due {
            DispatchQueue.global(qos: .utility).async {
                let again = load()
                guard again.probed else { return }
                known.withLock { $0 = again.env }
                heard.withLock { $0 = true }
                retryAt.withLock { $0 = .distantFuture }
                DispatchQueue.main.async { NotificationCenter.default.post(name: found, object: nil) }
            }
        }
        return known.withLock { $0 } ?? env
    }
    /// The person's environment was read after all: what was looked for in the fallback is looked for again.
    static let found = Notification.Name("EngineEnvironmentFound")
    private static let first: (env: [String: String], probed: Bool) = {
        let r = load()
        known.withLock { $0 = r.env }
        heard.withLock { $0 = r.probed }
        // The first retry not at once: the shell that just took 10 s gets time to settle.
        retryAt.withLock { $0 = Date().addingTimeInterval(20) }
        return r
    }()
    private static let retryAt = Mutex<Date>(.distantPast)
    /// The same, or nil while the login shell is still being asked (up to 10 s): for the main thread, which must not wait for it.
    static var ready: [String: String]? { known.withLock { $0 } }
    private static let known = Mutex<[String: String]?>(nil)
    /// The login shell itself answered: `ready` is not the fallback.
    static var answered: Bool { heard.withLock { $0 } }
    private static let heard = Mutex(false)

    /// What every CLI Ambo starts gets: the person's, and with «Update automatically» off (Settings ▸ Accounts) the
    /// makers' documented switches that keep a CLI from updating itself (CLIUpdates.swift). Read at each start, since
    /// the setting changes while Ambo runs.
    static var base: [String: String] { quiet(person) }

    /// The setting's key, read here directly so the harnesses that compile this file need no CLIUpdates.swift.
    // nosemgrep (the name of a settings key, not a secret)
    static let updatesKey = "updateCLIs"
    private static func quiet(_ env: [String: String]) -> [String: String] {
        guard UserDefaults.standard.object(forKey: updatesKey) as? Bool == false else { return env }
        return env.merging(["DISABLE_AUTOUPDATER": "1", "AGY_CLI_DISABLE_AUTO_UPDATE": "1"]) { mine, _ in mine }
    }


    /// The environment of every Claude Code child (the chats' engines, the title, usage and model-list runs): `base` plus
    /// the app's name in `CLAUDE_AGENT_SDK_CLIENT_APP`, the one way Anthropic documents for a host to say who it is (Agent
    /// SDK reference, `env`: «Set CLAUDE_AGENT_SDK_CLIENT_APP to identify your app in the User-Agent header»; Claude Code
    /// 2.1.332 reads it itself and sends «client-app/ambo» in its User-Agent and `x-client-app`). A value the person
    /// exported in their shell stays theirs.
    /// The entrypoint is Ambo's own, `CLAUDE_CODE_ENTRYPOINT=ambo` (a value from the person's shell stays). Measured by
    /// others, not by Anthropic (anthropics/claude-code#97074, open since 2026-09-25, no staff answer): requests marked
    /// `sdk-cli` (Claude Code's own mark for a `--print` run) use a plan's 5-hour window 1.6 to 2.9 times as fast per token
    /// as `cli`, and a host's own entrypoint value (another host's own name) is metered
    /// as `cli`. The variable is in no document of Anthropic's: a workaround:
    /// an honest name rather than a disguise as the terminal; to be removed when Anthropic fixes the
    /// metering or forbids it.
    static var claude: [String: String] { quiet(personClaude) }
    private static var personClaude: [String: String] {
        var env = person
        // An empty export is no value of the person's.
        if env[clientAppKey]?.isEmpty ?? true { env[clientAppKey] = clientApp }
        if env[entrypointKey]?.isEmpty ?? true { env[entrypointKey] = clientApp }
        return env
    }
    // nosemgrep (the name or value of an environment variable of the CLI, not a secret)
    static let clientAppKey = "CLAUDE_AGENT_SDK_CLIENT_APP"
    // nosemgrep (the name or value of an environment variable of the CLI, not a secret)
    static let entrypointKey = "CLAUDE_CODE_ENTRYPOINT"
    // nosemgrep (the name or value of an environment variable of the CLI, not a secret)
    static let clientApp = "ambo"

    /// Computes `base` off the main thread ahead of the first spawn (static lets initialise once, thread-safe).
    static func prewarm() {
        DispatchQueue.global(qos: .userInitiated).async { _ = personClaude.count }
    }

    /// On the main thread once the login shell has answered (or its time is over): what looks for a CLI asks the shell's PATH
    /// when it is not in its usual place, and on the main thread that wait held the first window, up to 11 s.
    static func whenRead(_ go: @escaping @MainActor @Sendable () -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            _ = person.count
            DispatchQueue.main.async { MainActor.assumeIsolated { go() } }
        }
    }

    private static let passthrough = ["SSH_AUTH_SOCK", "__CF_USER_TEXT_ENCODING", "LANG", "TMPDIR"]

    private static func load() -> (env: [String: String], probed: Bool) {
        let parent = ProcessInfo.processInfo.environment
        let home = NSHomeDirectory()
        let user = NSUserName()
        var shell = "/bin/zsh"
        if let entry = getpwuid(getuid()), let raw = entry.pointee.pw_shell {
            let value = String(cString: raw)
            if FileManager.default.isExecutableFile(atPath: value) { shell = value }
        }
        var seed = ["HOME": home, "USER": user, "LOGNAME": user, "SHELL": shell]
        for key in passthrough { if let value = parent[key] { seed[key] = value } }

        let own = probe(shell: shell, seed: seed)
        var env = own ?? fallback(parent: parent)
        for key in passthrough where env[key] == nil { env[key] = parent[key] }
        env["HOME"] = home
        env["USER"] = user
        env["LOGNAME"] = user
        env["SHELL"] = shell
        // Terminal sets a locale itself, so few profiles do: without one Ruby and `pod install` fail on any letter not ASCII.
        if ["LANG", "LC_ALL", "LC_CTYPE"].allSatisfy({ (env[$0] ?? "").isEmpty }) { env["LC_CTYPE"] = "UTF-8" }
        return (env, own != nil)
    }

    /// `<shell> -l -i -c 'env -0'` in a clean environment, with a 10 s limit (a login shell can hang on a broken
    /// profile; then the fallback below is used). Interactive as well as login, as Terminal starts it: zsh reads
    /// ~/.zshrc only in an interactive shell, and that is where the user's PATH additions live (typically
    /// ~/.local/bin; without -i every `aiusage`, `tgsend`… was «command not found» in the CLIs' shells).
    /// A marker record comes first, so whatever the rc files print to stdout is skipped.
    private static let marker = "__ambo_env__"

    private static func probe(shell: String, seed: [String: String]) -> [String: String]? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-l", "-i", "-c", "printf '\\0\(marker)\\0'; /usr/bin/env -0"]
        process.environment = seed
        process.currentDirectoryURL = URL(fileURLWithPath: NSHomeDirectory())
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let collected = DataBox()
        let done = DispatchSemaphore(value: 0)
        let reader = out.fileHandleForReading
        // In pieces, and over when the shell is: a `some-daemon &` in .zshrc keeps the pipe open after it, and the complete
        // answer was thrown away with the 10 s. Half a second after the exit for what is still in the pipe.
        reader.readabilityHandler = { h in
            let piece = h.availableData
            if piece.isEmpty { h.readabilityHandler = nil; done.signal() } else { collected.append(piece) }
        }
        process.terminationHandler = { _ in
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.5) { done.signal() }
        }
        do { try process.run() } catch { reader.readabilityHandler = nil; return nil }
        defer { reader.readabilityHandler = nil }
        if done.wait(timeout: .now() + 10) == .timedOut {
            kill(process.processIdentifier, SIGKILL)
            process.waitUntilExit()
            return nil
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        var env: [String: String] = [:]
        let records = collected.get().split(separator: 0, omittingEmptySubsequences: false)
        guard let start = records.firstIndex(where: { $0.elementsEqual(marker.utf8) }) else { return nil }
        for record in records[(start + 1)...] {
            guard let text = String(data: Data(record), encoding: .utf8), let eq = text.firstIndex(of: "=") else { continue }
            env[String(text[..<eq])] = String(text[text.index(after: eq)...])
        }
        for key in ["PWD", "OLDPWD", "SHLVL", "_"] { env.removeValue(forKey: key) }
        return env["PATH"] == nil ? nil : env
    }

    private static func fallback(parent: [String: String]) -> [String: String] {
        var env = parent.filter { key, _ in
            !(key.hasPrefix("CLAUDE") || key.hasPrefix("T3CODE") || key == "AI_AGENT" || key.hasPrefix("XPC_"))
        }
        let extra = [NSHomeDirectory() + "/.local/bin", "/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin",
                     "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        var merged: [String] = []
        for path in extra + (parent["PATH"] ?? "").split(separator: ":").map(String.init)
        where !path.isEmpty && !merged.contains(path) {
            merged.append(path)
        }
        env["PATH"] = merged.joined(separator: ":")
        return env
    }
}

/// A one-slot box handed between two threads; the lock guards the only mutable field.
private final class DataBox: @unchecked Sendable { // the lock guards `data`
    private let lock = NSLock()
    private var data = Data()
    func append(_ piece: Data) { lock.withLock { data.append(piece) } }
    func get() -> Data { lock.withLock { data } }
}
