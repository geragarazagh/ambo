// The providers' command-line tools as accounts (Settings ▸ Accounts, and the welcome window on a first launch): for
// each, whether its CLI is installed and signed in, and one button for the next step. Installing and signing in run
// the vendor's own commands in Terminal (the maker's installer, the CLI's own login), where the person sees the tool's own
// words and answers its own prompts (a code for the browser); Ambo never touches a token. It
// notices the result by itself: the states are read again when Ambo comes forward and every few seconds while a step
// runs. On a fresh Mac Ambo is among the first apps installed and connects Claude Code, Antigravity
// and Codex in a couple of clear clicks.
import AppKit

/// What one provider needs from this Mac, and how its CLI says whether it is signed in.
struct ProviderSetup: Sendable {
    var provider: Provider
    var name: String                    // as the vendor names the tool
    var binary: @Sendable () -> String?
    var cask: String                    // Homebrew cask (the vendors document these)
    var page: URL                       // the vendor's page, when Homebrew is missing and there is no installer below
    /// The vendor's own installer for a Mac without Homebrew, as its install page gives it (checked).
    var installer: String? = nil
    var signIn: [String]                // the CLI's own sign-in, run in Terminal
    /// Signed in, and what to say about it («Signed in as …»); nil when the CLI says it is not, or cannot tell.
    var status: @Sendable (_ binary: String) -> AccountState.Signed

    /// By name, as every list of providers (Provider's cases stand in that order).
    static let all: [ProviderSetup] = Provider.allCases.map { $0 == .claude ? claude : $0 == .gemini ? antigravity : codex }

    static func of(_ p: Provider) -> ProviderSetup? { all.first { $0.provider == p } }

    /// `claude auth status --json`: {"loggedIn": true, "email": …, "subscriptionType": "max", …}.
    static let claude = ProviderSetup(
        provider: .claude, name: "Claude Code", binary: { EngineBinary.claude() }, cask: "claude-code",
        page: URL(string: "https://claude.com/product/claude-code")!,
        installer: "curl -fsSL https://claude.ai/install.sh | bash", signIn: ["auth", "login"],
        status: { bin in
            guard let out = OneShot.run(bin, ["auth", "status", "--json"], environment: EngineEnvironment.claude, timeout: 20),
                  let o = try? JSONSerialization.jsonObject(with: out.stdout) as? [String: Any] else { return .unknown }
            guard o["loggedIn"] as? Bool == true else { return .no }
            // A key exported in the shell goes before the sign-in, and every chat is then paid by the token: said here, since
            // nothing else shows it.
            if let key = o["apiKeySource"] as? String, key != "none" { return .yes("Uses \(key): paid by the token") }
            return .yes((o["email"] as? String).map { "Signed in as \($0)" } ?? "Signed in")
        })

    /// Antigravity has no status command: `agy usage` answers with the account's quotas only when signed in. Its
    /// sign-in is the browser's, on the first run of `agy` itself.
    static let antigravity = ProviderSetup(
        provider: .gemini, name: "Antigravity", binary: { EngineBinary.agy() }, cask: "antigravity-cli",
        page: URL(string: "https://antigravity.google/product/antigravity-cli")!,
        installer: "curl -fsSL https://antigravity.google/cli/install.sh | bash", signIn: [],
        status: { bin in
            guard let out = OneShot.run("/bin/sh", ["-c", "exec \"$0\" usage 2>&1", bin], environment: EngineEnvironment.base, timeout: 30) else { return .unknown }
            let text = String(decoding: out.stdout, as: UTF8.self)
            if out.status == 0, text.contains("\t") { return .yes("Signed in") }
            // Only its own words for it mean signed out: a server's error or a rate limit says nothing of the account.
            return text.range(of: #"not (signed|logged) in|sign in|log ?in|unauthenticated|\b401\b"#, options: [.regularExpression, .caseInsensitive]) != nil ? .no : .unknown
        })

    /// `codex login status`: exit 0 when signed in, 1 with «Not logged in» when not; it writes to stderr, which a one-shot
    /// run does not keep, so the exit status alone decides (measured, Codex CLI 0.177.0).
    static let codex = ProviderSetup(
        provider: .codex, name: "Codex", binary: { EngineBinary.codex() }, cask: "codex",
        page: URL(string: "https://developers.openai.com/codex/cli")!,
        installer: "curl -fsSL https://chatgpt.com/codex/install.sh | sh", signIn: ["login"],
        status: { bin in
            guard let out = OneShot.run(bin, ["login", "status"], environment: EngineEnvironment.base, timeout: 20) else { return .unknown }
            return out.status == 0 ? .yes("Signed in") : .no
        })
}

struct AccountState: Equatable, Sendable {
    enum Signed: Equatable, Sendable { case yes(String), no, unknown }
    var installed: Bool
    var signed: Signed
    var ready: Bool { if installed, case .yes = signed { return true }; return false }
}

@MainActor final class Accounts {
    static let shared = Accounts()
    static let changed = Notification.Name("AmboAccountsChanged")

    private(set) var states: [Provider: AccountState] = [:]
    /// A step started in Terminal and not seen finished: its row says so, and the states are read every 3 s.
    private(set) var pending: [Provider: String] = [:]
    /// When each step began: one left unfinished (Terminal closed mid-install, a sign-in abandoned) gives the button back
    /// after `pendingLife` and stops the 3-second checks, which before ran until Ambo quit.
    private var pendingSince: [Provider: Date] = [:]
    static let pendingLife: TimeInterval = 15 * 60
    private var checking = false
    private var timer: Timer?
    private var observer: NSObjectProtocol?
    private var envObserver: NSObjectProtocol?

    private init() {
        // The person's shell answered late: a tool it alone finds (nvm, mise) is looked for again.
        envObserver = NotificationCenter.default.addObserver(forName: EngineEnvironment.found, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Accounts.shared.refresh() }
        }
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            // Each look runs a command or two per CLI: once a minute is enough for coming back to the app.
            MainActor.assumeIsolated {
                let me = Accounts.shared
                if me.pending.isEmpty, let at = me.refreshedAt, Date().timeIntervalSince(at) < 60 { return }
                me.refresh()
            }
        }
    }
    private var refreshedAt: Date?

    var anyReady: Bool { states.values.contains { $0.ready } }

    /// Reads every provider's state off the main thread (each CLI answers in about a second).
    func refresh() {
        CLIUpdates.shared.check(olderThan: 600)
        guard !checking else { return }
        // Test copies only: AMBO_ACCOUNTS=claude:none,gemini:out,… (none: not installed, out: not signed in, in: signed in)
        // draws the states a fresh Mac shows without touching the real CLIs.
        if TestBuild.on, let fake = ProcessInfo.processInfo.environment["AMBO_ACCOUNTS"] {
            for pair in fake.split(separator: ",") {
                let kv = pair.split(separator: ":").map(String.init)
                guard kv.count == 2, let p = Provider(rawValue: kv[0]) else { continue }
                states[p] = AccountState(installed: kv[1] != "none", signed: kv[1] == "in" ? .yes("Signed in as someone@example.com") : .no)
            }
            NotificationCenter.default.post(name: Accounts.changed, object: nil)
            return
        }
        checking = true
        refreshedAt = Date()
        Task.detached(priority: .userInitiated) {
            var found: [Provider: AccountState] = [:]
            for s in ProviderSetup.all {
                guard let bin = s.binary() else { found[s.provider] = AccountState(installed: false, signed: .no); continue }
                found[s.provider] = AccountState(installed: true, signed: s.status(bin))
            }
            let read = found
            await MainActor.run {
                var found = read
                let accounts = Accounts.shared
                accounts.checking = false
                for (p, st) in found where accounts.pending[p] != nil {
                    // A step is over when its result shows: installed after Install, signed in after Sign In.
                    if accounts.pending[p] == Words.installing ? st.installed : st.ready { accounts.pending[p] = nil }
                }
                for (p, since) in accounts.pendingSince where accounts.pending[p] == nil || Date().timeIntervalSince(since) > Accounts.pendingLife {
                    accounts.pending[p] = nil
                    accounts.pendingSince[p] = nil
                }
                if accounts.pending.isEmpty { accounts.timer?.invalidate(); accounts.timer = nil }
                // Antigravity says «signed in» only by answering with its quotas, which needs the network: offline, what was
                // known stays («Not signed in» and a Sign In button stood there for a signed-in person).
                // The same when the tool answered with a fault of the service.
                for (p, st) in found where st.installed && st.signed == .unknown {
                    // Just installed: what was known before is that it was not there.
                    if let was = accounts.states[p], was.installed { found[p] = was }
                }
                if !Reachability.shared.online {
                    for (p, st) in found where st.installed && !st.ready {
                        found[p] = accounts.states[p].flatMap { $0.installed ? $0 : nil } ?? AccountState(installed: true, signed: .unknown)
                    }
                }
                let joined = found.filter { $0.value.ready && accounts.states[$0.key].map { !$0.ready } ?? false }.map(\.key)
                accounts.states = found
                joined.forEach(ModelDiscovery.shared.connected)
                // Signed out or removed: the plan's old limits are no longer this account's, and were shown until each
                // window's reset passed, up to a week (Codex's go the same way, ModelDiscovery).
                for p in [Provider.claude, .gemini] where found[p].map({ !$0.installed || $0.signed == .no }) ?? false {
                    UsageLimits.of(p).clear()
                }
                NotificationCenter.default.post(name: Accounts.changed, object: nil)
            }
        }
    }

    /// The one button of a row: Install… (no CLI), Sign In… (installed, not signed in), or nothing.
    func act(_ p: Provider) {
        guard let s = ProviderSetup.of(p) else { return }
        let st = states[p] ?? AccountState(installed: s.binary() != nil, signed: .unknown)
        if !st.installed {
            let done = "\(s.name) is installed. You can close this window and go back to Ambo."
            // The maker's own installer first: Claude Code's and Antigravity's update themselves in the background, while
            // their Homebrew casks do not (Antigravity's cask turns the self-updater off on purpose), and a CLI that never
            // updates would hold every Ambo user back. Homebrew only where a maker gives no installer.
            if let installer = s.installer {
                runInTerminal(p, Words.installing, installer, done: done)
            } else if let brew = Self.brew {
                runInTerminal(p, Words.installing, "\(Self.quote(brew)) install --cask \(s.cask)", done: done)
            } else {
                NSWorkspace.shared.open(s.page)
            }
        } else if let bin = s.binary() {
            let cmd = ([Self.quote(bin)] + s.signIn).joined(separator: " ")
            let note = s.signIn.isEmpty ? "Sign in when \(s.name) asks, then type /quit and go back to Ambo." : ""
            runInTerminal(p, Words.signingIn, cmd, done: "You can close this window and go back to Ambo.", before: note)
        }
    }

    /// A CLI that is signed out says so in its own words, which tell a terminal user to run a command («Please run
    /// /login», «codex login»); in Ambo the sign-in is in Settings, so the error says where.
    nonisolated static func withSignInHint(_ error: String) -> String {
        let e = error.lowercased()
        guard e.contains("/login") || e.contains("codex login") || e.contains("not signed in") || e.contains("not logged in"),
              !error.contains("Settings > Accounts") else { return error }
        // The terminal's instruction is dropped, not left beside Ambo's («Not logged in · Please run /login Sign in…»,
        // seen on a clean Mac), and the CLI's words end as a sentence before Ambo's.
        var text = error
        for pattern in [#"\s*[·:;,\-–—]?\s*please run /login\.?"#, #"\s*[·:;,\-–—]?\s*run /login\.?"#, #"\s*\(codex login\)"#,
                        #"\s*[·:;,\-–—]?\s*(please )?run [`'"]?codex login[`'"]?\.?"#] {
            text = text.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        text = text.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "·:;,-–—")))
        if text.isEmpty { text = "Not signed in" }
        if let last = text.last, !".!?".contains(last) { text += "." }
        return text + " Sign in from Settings > Accounts."
    }

    enum Words {
        static let installing = "Installing in Terminal…"
        static let signingIn = "Signing in through Terminal…"
    }

    static var brew: String? {
        ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// A `.command` file opened by Terminal (its default handler): no Automation permission is asked, and the window
    /// is the tool's own. A test copy never opens Terminal on the user's screen: it logs the command instead.
    private func runInTerminal(_ p: Provider, _ step: String, _ command: String, done: String, before: String = "") {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "com.geragaraza.ambo", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("\(p.rawValue)-setup.command")
        // The script removes itself first (zsh keeps reading the open file), so nothing of it stays in Caches.
        var script = "#!/bin/zsh -il\nrm -f -- \"$0\"\nsetopt pipefail\nclear\n"   // curl … | bash: offline, bash alone ends well on nothing
        // Where the person's own shell keeps the tool's sign-in, when that shell is not zsh: signed in elsewhere, the chats did not see it.
        // nosemgrep (names of folders' variables, no secret)
        for name in ["CLAUDE_CONFIG_DIR", "CODEX_HOME"] {
            if let v = EngineEnvironment.ready?[name], !v.isEmpty { script += "export \(name)=\(Self.quote(v))\n" }
        }
        if !before.isEmpty { script += "echo \(Self.quote(before))\necho\n" }
        // The closing line only after the tool succeeded; a failure leaves the tool's own words as the last ones.
        script += "if \(command); then\n  echo\n  echo \(Self.quote(done))\nelse\n  echo\n  echo 'It did not finish: the lines above say why.'\nfi\n"
        do { try script.write(to: file, atomically: true, encoding: .utf8) } catch {
            // Said, not left at «Installing in Terminal…» with no Terminal.
            RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { _ = NSAlert(error: error).runModal() } }
            return
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        pending[p] = step
        pendingSince[p] = Date()
        NotificationCenter.default.post(name: Accounts.changed, object: nil)
        // AMBO_TERMINAL=1 lets a test copy open Terminal on a test machine's screen (the end-to-end install check).
        if TestBuild.on, ProcessInfo.processInfo.environment["AMBO_TERMINAL"] != "1" {
            Diag.log("accounts.terminal", ["provider": p.rawValue, "command": command])
        } else if let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") {
            NSWorkspace.shared.open([file], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
        }
        timer?.invalidate()
        let t = Timer(timeInterval: 3, repeats: true) { _ in MainActor.assumeIsolated { Accounts.shared.refresh() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
}

/// The rows of the providers, one under another: the tool's name, a line on its state, and its button. Used by
/// Settings ▸ Accounts and the welcome window.
@MainActor final class AccountsView: NSStackView {
    private var rows: [Provider: (version: NSTextField, status: NSTextField, button: NSButton, spinner: NSProgressIndicator)] = [:]
    private var token: NSObjectProtocol?

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 14
        for (i, s) in ProviderSetup.all.enumerated() {
            if i > 0 {
                let line = NSBox()
                line.boxType = .separator
                addArrangedSubview(line)
                line.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
            }
            let name = NSTextField(labelWithString: s.name)
            name.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
            let status = NSTextField(labelWithString: " ")
            status.textColor = .secondaryLabelColor
            status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            status.lineBreakMode = .byTruncatingTail
            status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            // The version beside the name, as App Store and Software Update say it, quieter than the name.
            let version = NSTextField(labelWithString: "")
            version.textColor = .secondaryLabelColor
            version.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            let head = NSStackView(views: [name, version])
            head.orientation = .horizontal
            head.alignment = .firstBaseline
            head.spacing = 6
            let text = NSStackView(views: [head, status])
            text.orientation = .vertical
            text.alignment = .leading
            text.spacing = 2
            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.isDisplayedWhenStopped = false
            let button = NSButton(title: "", target: self, action: #selector(act(_:)))
            button.bezelStyle = .push
            button.tag = i
            let row = NSStackView(views: [text, NSView(), spinner, button])
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 8
            row.setHuggingPriority(.defaultLow, for: .horizontal)
            addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
            rows[s.provider] = (version, status, button, spinner)
        }
        token = NotificationCenter.default.addObserver(forName: Accounts.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
        update()
        Accounts.shared.refresh()
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    isolated deinit { token.map(NotificationCenter.default.removeObserver) }

    @objc private func act(_ sender: NSButton) {
        guard ProviderSetup.all.indices.contains(sender.tag) else { return }
        let p = ProviderSetup.all[sender.tag].provider
        // A signed-out tool is signed in first; its update waits for the next look at the row.
        guard Accounts.shared.states[p]?.ready == true, let u = CLIUpdates.shared.states[p], u.available != nil else {
            return Accounts.shared.act(p)
        }
        if case .failed(let said) = u.step, let w = window {
            // What the tool said, before it is tried again: the reason is often one the person can remove.
            let a = NSAlert()
            a.messageText = "\(ProviderSetup.all[sender.tag].name) could not be updated."
            a.informativeText = said
            a.addButton(withTitle: "Try Again")
            a.addButton(withTitle: "Cancel")
            a.beginSheetModal(for: w) { r in
                MainActor.assumeIsolated { if r == .alertFirstButtonReturn { CLIUpdates.shared.update(p) } }
            }
        } else {
            CLIUpdates.shared.update(p)
        }
    }

    private func update() {
        for s in ProviderSetup.all {
            guard let r = rows[s.provider] else { continue }
            defer { r.button.setAccessibilityLabel("\(r.button.title) \(s.name)") }
            let st = Accounts.shared.states[s.provider]
            let pending = Accounts.shared.pending[s.provider]
            switch (st, pending) {
            case (_, let step?):
                r.status.stringValue = step
                r.spinner.startAnimation(nil)
            case (nil, _):
                r.status.stringValue = "Checking…"
                r.spinner.startAnimation(nil)
            case (let st?, nil):
                r.spinner.stopAnimation(nil)
                if !st.installed {
                    r.status.stringValue = "Not installed"
                } else {
                    switch st.signed {
                    case .yes(let words): r.status.stringValue = words
                    case .no: r.status.stringValue = "Not signed in"
                    case .unknown: r.status.stringValue = "Installed"
                    }
                }
            }
            if let st, !st.installed {
                r.button.title = Accounts.brew == nil && s.installer == nil ? "Get \(s.name)…" : "Install…"
                r.button.isHidden = false
            } else if let st, !st.ready {
                r.button.title = "Sign In…"
                r.button.isHidden = false
            } else {
                r.button.isHidden = true
            }
            // While Terminal does its step the button stays usable: Terminal closed half-way, the step is simply started again.
            r.button.isEnabled = true
            guard let st, st.installed, let u = CLIUpdates.shared.states[s.provider] else { r.version.stringValue = ""; continue }
            r.version.stringValue = u.installed
            // Its update is said only on a row with nothing nearer to do, and the button is there only while there is one.
            guard st.ready, pending == nil, let new = u.available else { continue }
            r.button.title = "Update"
            r.button.isHidden = false
            switch u.step {
            case nil: r.version.stringValue = "\(u.installed) (\(new) available)"
            case .waiting:
                r.status.stringValue = "Updates to \(new) when its chats finish"
                r.button.isHidden = true
            case .updating:
                r.status.stringValue = "Updating to \(new)…"
                r.spinner.startAnimation(nil)
                r.button.isHidden = true
            case .failed:
                r.status.stringValue = "Could not update to \(new)"
                r.button.title = "Try Again…"
            }
        }
    }
}

/// The working folder as Safari shows its download location: a pop-up with the folder (its Finder icon and name), a
/// separator and «Other…», which opens the system's folder chooser (WorkingFolder).
@MainActor final class FolderPopup: NSPopUpButton {
    // Said plainly, here and in Settings: the CLIs run with their approvals off (Claude Code's
    // --dangerously-skip-permissions, Codex's approvalPolicy never), so a model acts without asking first.
    static let note = "Chats start in this folder and keep it. The models read and change files and run commands anywhere on this Mac, without asking first."

    init() {
        super.init(frame: .zero, pullsDown: false)
        target = self
        action = #selector(chosen)
        reload()
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func reload() {
        removeAllItems()
        let path = WorkingFolder.current
        addItem(withTitle: FileManager.default.displayName(atPath: path))
        let icon = NSWorkspace.shared.icon(forFile: path)
        icon.size = NSSize(width: 16, height: 16)
        lastItem?.image = icon
        lastItem?.toolTip = WorkingFolder.display(path)
        menu?.addItem(.separator())
        addItem(withTitle: "Other…")
        selectItem(at: 0)
        setAccessibilityValueDescription(WorkingFolder.display(path))
    }

    @objc private func chosen() {
        guard indexOfSelectedItem == numberOfItems - 1 else { return }
        selectItem(at: 0)
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.directoryURL = URL(fileURLWithPath: WorkingFolder.current)
        let apply: (NSApplication.ModalResponse) -> Void = { [weak self] r in
            MainActor.assumeIsolated {
                guard r == .OK, let url = panel.url else { return }
                WorkingFolder.current = url.path
                self?.reload()
            }
        }
        if let w = window { panel.beginSheetModal(for: w, completionHandler: apply) } else { apply(panel.runModal()) }
    }
}
