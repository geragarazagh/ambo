// The providers' command-line tools kept up to date (Settings ▸ Accounts): which version of each is installed, which
// one its maker offers, and the update itself, always by the tool's own documented command. Ambo never installs a
// version of its own choosing: a new model often needs the newest CLI, so an old one would hold every chat back.
//
// The way of it, after reading how others do it (T3 Code's «Automatically update provider CLIs», Orca's
// agent-cli-update; 2026-12-16) and how macOS does (App Store: «Automatic updates», an Update button only on what has
// one):
// - «Update automatically» (on by default): a newer version goes in by itself at a moment when no chat of that provider
//   works. A version that failed is tried again a day later, a newer one at once.
// - Off: nothing is installed by itself, and the CLIs Ambo starts are told not to either (`quiet`: Claude Code's
//   DISABLE_AUTOUPDATER, Antigravity's AGY_CLI_DISABLE_AUTO_UPDATE, both documented by their makers). The person's own
//   settings files are not touched: in a terminal each tool follows its own.
// - The person who switched Claude Code's updater off for themselves (DISABLE_AUTOUPDATER or DISABLE_UPDATES in the
//   shell or ~/.claude/settings.json) keeps that version until they click Update.
// - Who owns the file decides the command (`Owner`): a Homebrew cask is upgraded by `brew`, since the tool's own updater
//   cannot or will not replace it; everything else by `claude update`, `agy update`, `codex update`.
// - A maker's own install puts the new version beside the old one or swaps the file whole, so running chats go on with
//   theirs. Homebrew and npm delete the old files under a running process, so there the update waits for the provider's
//   chats, and for any run of the tool outside Ambo; a message sent during the swap itself (seconds) goes right after.
// - After an update the provider's idle engines are ended: the next message starts the new version with the saved session.
import AppKit

enum CLIInstall {
    enum Owner: Equatable, Sendable {
        case maker                  // the maker's installer
        case cask(String)           // a Homebrew cask, by its name (claude-code, claude-code@latest, codex…)
        case npm
        /// The old files go while a process may still run them.
        var replacesInPlace: Bool { self != .maker }
    }

    /// Read off the real path behind ~/.local/bin or /opt/homebrew/bin.
    static func owner(_ realPath: String) -> Owner {
        let parts = realPath.split(separator: "/").map(String.init)
        if let i = parts.firstIndex(of: "Caskroom"), i + 1 < parts.count { return .cask(parts[i + 1]) }
        if parts.contains("node_modules") { return .npm }
        return .maker
    }

    static func realPath(_ binary: String) -> String { URL(fileURLWithPath: binary).resolvingSymlinksInPath().path }

    /// «2.1.348 (Claude Code)», «codex-cli 0.178.0», «1.5.32», a cask's «1.5.32,6473668667244544», a tag «rust-v0.178.0».
    static func version(in text: String) -> String? {
        text.firstMatch(of: /\d+\.\d+\.\d+(?:-[0-9A-Za-z.]+)?/).map { String($0.output) }
    }

    static func isNewer(_ a: String, than b: String) -> Bool {
        func split(_ s: String) -> (String, Bool) {
            let i = s.firstIndex(of: "-")
            return (String(s[..<(i ?? s.endIndex)]), i != nil)
        }
        let (x, xPre) = split(a), (y, yPre) = split(b)
        switch x.compare(y, options: .numeric) {
        case .orderedDescending: return true
        case .orderedAscending: return false
        // The same numbers: a release is newer than its own preview; two previews by their names.
        case .orderedSame: return xPre == yPre ? a.compare(b, options: .numeric) == .orderedDescending : yPre
        }
    }

    /// Where the version that the update command would install is published: the same place the command itself reads.
    static func feed(_ p: Provider, _ owner: Owner, claudeChannel: String = "latest") -> URL {
        if case .cask(let name) = owner { return URL(string: "https://formulae.brew.sh/api/cask/\(name).json")! }
        switch (p, owner) {
        case (.claude, .npm): return URL(string: "https://registry.npmjs.org/@anthropic-ai/claude-code/\(claudeChannel)")!
        case (.claude, _): return URL(string: "https://downloads.claude.ai/claude-code-releases/\(claudeChannel)")!
        case (.gemini, _): return URL(string: "https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/darwin_arm64.json")!
        case (.codex, _): return URL(string: "https://api.github.com/repos/openai/codex/releases/latest")!
        }
    }

    /// A feed's answer: JSON with `version` (Homebrew, npm, Google) or `tag_name` (GitHub), or the bare version (Anthropic).
    static func offered(_ data: Data) -> String? {
        if let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return ((o["version"] ?? o["tag_name"]) as? String).flatMap(version(in:))
        }
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.count < 40 ? version(in: text) : nil     // not an error page that happens to hold a number
    }

    /// The commands of one update, in order; the last one replaces the files. Homebrew downloads first, so that the swap
    /// itself takes seconds.
    static func commands(binary: String, owner: Owner, brew: String?) -> [[String]]? {
        guard case .cask(let name) = owner else { return [[binary, "update"]] }
        guard let brew else { return nil }
        return [[brew, "update", "--quiet"], [brew, "fetch", "--cask", name], [brew, "upgrade", "--cask", name]]
    }
}

@MainActor final class CLIUpdates {
    static let shared = CLIUpdates()

    nonisolated static let defaultsKey = EngineEnvironment.updatesKey
    /// Settings ▸ Accounts ▸ Update automatically.
    nonisolated static var automatic: Bool {
        get { UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true }
        // nosemgrep (a setting of the app, not sensitive data)
        set { UserDefaults.standard.set(newValue, forKey: defaultsKey) }
    }

    enum Step: Equatable { case waiting, updating, failed(String) }
    struct State: Equatable {
        var installed: String
        var offered: String?
        var owner: CLIInstall.Owner
        var step: Step?
        var available: String? { offered.flatMap { CLIInstall.isNewer($0, than: installed) ? $0 : nil } }
    }
    private(set) var states: [Provider: State] = [:]

    /// An update replaces the files right now: nothing of this provider may start (ChatController.deliver).
    private var swapping: Set<Provider> = []
    private var held: [Provider: [@MainActor () -> Void]] = [:]
    private var checkedAt: Date?
    private var checking = false
    /// What asked for a check while one ran: run when that one ends, on the states it read (run at once, it read the old).
    private var afterCheck: [@MainActor () -> Void] = []
    private var timer: Timer?

    /// A test copy works only on stand-ins (AMBO_CODEX_BIN with AMBO_CLI_FEED, a file holding the offered version): it never updates
    /// the real tools of the Mac it runs on.
    private nonisolated static var testFeed: String? { TestBuild.on ? ProcessInfo.processInfo.environment["AMBO_CLI_FEED"] : nil }
    private nonisolated static func binary(_ s: ProviderSetup) -> String? {
        if TestBuild.on, testFeed == nil || s.provider != .codex { return nil }
        return s.binary()
    }

    /// At launch: the first look a minute in, out of the way of the chats' own start, then every five minutes. A tick asks the
    /// makers' feeds at most every four hours; in between it only looks whether a known update can go in now.
    func start() {
        guard !TestBuild.on else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { MainActor.assumeIsolated { CLIUpdates.shared.tick() } }
        let t = Timer(timeInterval: 300, repeats: true) { _ in MainActor.assumeIsolated { CLIUpdates.shared.tick() } }
        t.tolerance = 60
        RunLoop.main.add(t, forMode: .common)
        timer = t
        // «Updates when its chats finish» goes the moment they do, not at the next tick.
        token = NotificationCenter.default.addObserver(forName: ChatController.statusChanged, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let me = CLIUpdates.shared
                if me.states.values.contains(where: { $0.step == .waiting }) { me.proceed() }
            }
        }
    }
    private var token: NSObjectProtocol?

    private func tick() {
        if checkedAt.map({ Date().timeIntervalSince($0) > 4 * 3600 }) ?? true { check() } else { proceed() }
    }

    /// Reads the installed versions, and asks the feeds when the last answer is older than `age` (Settings: ten minutes).
    func check(olderThan age: TimeInterval = 0, then: (@MainActor () -> Void)? = nil) {
        // Scripted pictures only: AMBO_CLI_VERSIONS=claude:2.1.345:2.1.348,… (installed, offered) draws the states.
        if TestBuild.on, let fake = ProcessInfo.processInfo.environment["AMBO_CLI_VERSIONS"] {
            for entry in fake.split(separator: ",") {
                let f = entry.split(separator: ":").map(String.init)
                if f.count == 3, let p = Provider(rawValue: f[0]), states[p] == nil { states[p] = State(installed: f[1], offered: f[2], owner: .maker) }
            }
            changed(); then?(); return
        }
        guard !checking else { if let then { afterCheck.append(then) }; return }
        checking = true
        let ask = checkedAt.map { Date().timeIntervalSince($0) >= age } ?? true
        let known = states
        Task.detached(priority: .utility) {
            var found: [Provider: State] = [:]
            for s in ProviderSetup.all {
                guard let bin = Self.binary(s), let v = Self.installedVersion(bin) else { continue }
                let owner = CLIInstall.owner(CLIInstall.realPath(bin))
                let before = known[s.provider]
                var offered = before?.owner == owner ? before?.offered : nil
                if ask || offered == nil, let new = await Self.fetch(s.provider, owner) { offered = new }
                found[s.provider] = State(installed: v, offered: offered, owner: owner)
            }
            let result = found
            await MainActor.run {
                let me = CLIUpdates.shared
                me.checking = false
                if ask { me.checkedAt = Date() }
                for p in ProviderSetup.all.map(\.provider) {
                    let step = me.states[p]?.step
                    // Its files are being replaced: what was read of it now is nothing to go by, and taking it dropped the
                    // «updating» mark and let a second update start.
                    if step == .updating { continue }
                    me.states[p] = result[p]
                    // A failure is said until a newer version or a success replaces it.
                    if me.states[p]?.available != nil { me.states[p]?.step = step }
                }
                me.changed()
                me.proceed()
                let waiting = me.afterCheck
                me.afterCheck = []
                then?()
                waiting.forEach { $0() }
            }
        }
    }

    private nonisolated static func installedVersion(_ binary: String) -> String? {
        OneShot.run(binary, ["--version"], environment: EngineEnvironment.person, timeout: 20)
            .flatMap { $0.status == 0 ? CLIInstall.version(in: String(decoding: $0.stdout, as: UTF8.self)) : nil }
    }

    /// Memory only, as Ambo's other requests (Prices.swift): nothing is kept on disk and nothing about the Mac is sent.
    private nonisolated static let session = URLSession(configuration: .ephemeral)
    private nonisolated static func fetch(_ p: Provider, _ owner: CLIInstall.Owner) async -> String? {
        if let testFeed { return (try? Data(contentsOf: URL(fileURLWithPath: testFeed))).flatMap(CLIInstall.offered) }
        let channel = claudeSettings["autoUpdatesChannel"] as? String == "stable" ? "stable" : "latest"
        let r = URLRequest(url: CLIInstall.feed(p, owner, claudeChannel: channel), timeoutInterval: 15)
        guard let (d, resp) = try? await session.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return CLIInstall.offered(d)
    }

    private nonisolated static var claudeSettings: [String: Any] {
        let f = URL(fileURLWithPath: ClaudeRegistry.root + "/settings.json")
        return (try? Data(contentsOf: f)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }

    /// The person told this tool itself not to update by itself.
    private static func heldByPerson(_ p: Provider) -> Bool {
        func on(_ v: Any?) -> Bool { v.map { !["", "0", "false"].contains("\($0)".lowercased()) } ?? false }
        let env = EngineEnvironment.person
        switch p {
        case .claude:
            let own = claudeSettings["env"] as? [String: Any] ?? [:]
            return ["DISABLE_AUTOUPDATER", "DISABLE_UPDATES"].contains { on(env[$0]) || on(own[$0]) }
        case .gemini: return on(env["AGY_CLI_DISABLE_AUTO_UPDATE"])
        case .codex: return false
        }
    }

    // MARK: updating

    /// The Update button (and `ambo-cli tools update`). False when there is nothing newer to install.
    @discardableResult func update(_ p: Provider) -> Bool {
        guard let s = states[p], s.available != nil, s.step != .updating else { return false }
        states[p]?.step = .waiting
        changed()
        proceed()
        return true
    }

    /// Switching it on lets a waiting version in at once; off takes nothing back.
    func setAutomatic(_ on: Bool) {
        Self.automatic = on
        changed()
        if on { proceed() }
    }

    /// Starts what may start now: one tool at a time, since two Homebrew runs lock each other out.
    private func proceed() {
        guard !states.values.contains(where: { $0.step == .updating }) else { return }
        for p in ProviderSetup.all.map(\.provider) {
            guard let s = states[p], let version = s.available else { continue }
            let asked = s.step == .waiting
            guard asked || (Self.automatic && !Self.heldByPerson(p) && !triedLately(p, version)) else { continue }
            // Asked for by hand, a maker's own install need not wait: the running chats keep the version they have.
            if !asked || s.owner.replacesInPlace { guard idle(p, s.owner) else { continue } }
            run(p, version, s.owner, asked: asked)
            return
        }
    }

    private func idle(_ p: Provider, _ owner: CLIInstall.Owner) -> Bool {
        if Chats.shared.anyWorking(p) { return false }
        guard owner.replacesInPlace, let bin = ProviderSetup.of(p).flatMap({ Self.binary($0) }) else { return true }
        let real = CLIInstall.realPath(bin)
        return !Processes.running(real).contains { !Processes.startedByAmbo($0) } && (owner != .npm || !Self.scriptRuns([real, bin]))
    }

    /// An npm tool is a script: the process that runs is node, and the script stands in its arguments. In a terminal of the
    /// person's it was replaced while it worked.
    private static func scriptRuns(_ paths: [String]) -> Bool {
        var size = 0
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_UID, Int32(getuid())]
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0 else { return false }
        var all = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride + 16)
        size = all.count * MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &all, &size, nil, 0) == 0 else { return false }
        for p in all.prefix(size / MemoryLayout<kinfo_proc>.stride) {
            let pid = p.kp_proc.p_pid
            guard Processes.path(pid)?.hasSuffix("/node") == true, !Processes.startedByAmbo(pid) else { continue }
            var args: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid], n = 0
            guard sysctl(&args, 3, nil, &n, nil, 0) == 0, n > 0 else { continue }
            var buf = [UInt8](repeating: 0, count: n)
            guard sysctl(&args, 3, &buf, &n, nil, 0) == 0 else { continue }
            let words = buf.prefix(n).split(separator: 0).prefix(8).map { String(decoding: $0, as: UTF8.self) }
            if words.contains(where: paths.contains) { return true }
        }
        return false
    }

    private func run(_ p: Provider, _ version: String, _ owner: CLIInstall.Owner, asked: Bool) {
        guard let bin = ProviderSetup.of(p).flatMap({ Self.binary($0) }) else { return }
        guard let commands = CLIInstall.commands(binary: bin, owner: owner, brew: Accounts.brew) else {
            return finish(p, version, "Homebrew was not found.")
        }
        states[p]?.step = .updating
        changed()
        Diag.log("cli.update", ["provider": p.rawValue, "to": version, "asked": asked])
        step(p, version, owner, commands, asked: asked)
    }

    private func step(_ p: Provider, _ version: String, _ owner: CLIInstall.Owner, _ commands: [[String]], asked: Bool) {
        guard let command = commands.first else { return verify(p, version, "") }
        let last = commands.count == 1
        if last, owner.replacesInPlace {
            // A chat may have begun while Homebrew downloaded: then it waits for the next quiet moment, the download kept.
            guard idle(p, owner) else {
                states[p]?.step = asked ? .waiting : nil
                return changed()
            }
            Chats.shared.endIdleEngines(p)
            swapping.insert(p)
        }
        Task.detached(priority: .utility) {
            // stderr joined to stdout: the tools say why they failed on either.
            let out = OneShot.run("/bin/sh", ["-c", "exec \"$0\" \"$@\" 2>&1"] + command, environment: EngineEnvironment.person, timeout: 20 * 60)
            let said = out.map { String(decoding: $0.stdout, as: UTF8.self) } ?? "It did not finish in 20 minutes."
            let ok = out?.status == 0
            await MainActor.run {
                let me = CLIUpdates.shared
                // Only the last command's failure counts: a refresh or a download that failed shows in the upgrade itself.
                if last { me.verify(p, version, ok ? "" : said) } else { me.step(p, version, owner, Array(commands.dropFirst()), asked: asked) }
            }
        }
    }

    /// The version read back decides, not the command's word: Homebrew ends with 0 when it had nothing to do.
    private func verify(_ p: Provider, _ version: String, _ said: String) {
        guard let bin = ProviderSetup.of(p).flatMap({ Self.binary($0) }) else { return finish(p, version, said.isEmpty ? "The tool is gone after its update." : said) }
        Task.detached(priority: .utility) {
            let now = Self.installedVersion(bin)
            await MainActor.run {
                let me = CLIUpdates.shared
                if let now { me.states[p]?.installed = now }
                let done = now.map { !CLIInstall.isNewer(version, than: $0) } ?? false
                me.finish(p, version, done ? nil : said.isEmpty ? "Version \(now ?? "unknown") is still installed." : said)
            }
        }
    }

    private func finish(_ p: Provider, _ version: String, _ failure: String?) {
        swapping.remove(p)
        Diag.log("cli.updated", ["provider": p.rawValue, "to": version, "ok": failure == nil, "said": failure.map { String($0.suffix(400)) } ?? ""])
        let key = "updateCLIs.tried." + p.rawValue
        if let failure {
            let lines = failure.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            states[p]?.step = .failed(lines.suffix(4).joined(separator: "\n"))
            // nosemgrep (a setting of the app, not sensitive data)
            UserDefaults.standard.set(["version": version, "date": Date()], forKey: key)
        } else {
            states[p]?.step = nil
            UserDefaults.standard.removeObject(forKey: key)
            Chats.shared.endIdleEngines(p)
            ModelDiscovery.shared.refresh()     // a new version often brings a new model
        }
        changed()
        held.removeValue(forKey: p)?.forEach { $0() }
        proceed()
    }

    private func triedLately(_ p: Provider, _ version: String) -> Bool {
        guard let t = UserDefaults.standard.dictionary(forKey: "updateCLIs.tried." + p.rawValue),
              t["version"] as? String == version, let d = t["date"] as? Date else { return false }
        return Date().timeIntervalSince(d) < 24 * 3600
    }

    /// Runs `go` now, or right after the swap of this provider's files.
    func whenReady(_ p: Provider, _ go: @escaping @MainActor () -> Void) {
        if swapping.contains(p) { held[p, default: []].append(go) } else { go() }
    }
    func isSwapping(_ p: Provider) -> Bool { swapping.contains(p) }

    private func changed() { NotificationCenter.default.post(name: Accounts.changed, object: nil) }
}
