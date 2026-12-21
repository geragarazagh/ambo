// AMBO_SELFTEST=cliupdates1216: the CLIs' updates (Sources/CLIUpdates.swift) on a stand-in Codex: a script this test writes,
// whose --version reads a file and whose `update` writes the new version into it (or fails when told to). First the
// parts that only read text: who owns an install, versions, the makers' feeds, the commands. Then the flow: automatic
// updating waits for a working chat and goes in when it ends; a failure is said, kept for a day and tried again by hand;
// switched off, nothing goes in by itself and the CLIs are told not to update themselves.
import AppKit

@MainActor enum CLIUpdates1216 {
    private static var pass = 0, fail = 0
    private static func check(_ ok: Bool, _ what: String) {
        if ok { pass += 1 } else { fail += 1 }
        SelfTest.log((ok ? "ok   " : "FAIL ") + what)
    }
    private static func until(_ s: Double = 15, _ done: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(s)
        while Date() < end { if done() { return true }; try? await Task.sleep(for: .milliseconds(50)) }
        return done()
    }

    static func run() async {
        defer { SelfTest.log("cliupdates1216: \(pass) ok, \(fail) failed") }
        check(CLIInstall.owner("/opt/homebrew/Caskroom/claude-code@latest/2.1.348/claude") == .cask("claude-code@latest"), "a cask by its name")
        check(CLIInstall.owner("/opt/homebrew/lib/node_modules/@openai/codex/bin/codex.js") == .npm, "npm")
        check(CLIInstall.owner("/Users/x/.local/share/claude/versions/2.1.348") == .maker, "the maker's installer")
        check(CLIInstall.version(in: "codex-cli 0.178.0\n") == "0.178.0" && CLIInstall.version(in: "2.1.348 (Claude Code)") == "2.1.348", "versions out of --version")
        check(CLIInstall.isNewer("2.1.100", than: "2.1.99") && !CLIInstall.isNewer("2.1.99", than: "2.1.100") && !CLIInstall.isNewer("1.0.0", than: "1.0.0"), "by number, not by letter")
        check(CLIInstall.isNewer("1.0.0", than: "1.0.0-alpha.2") && !CLIInstall.isNewer("1.0.0-alpha.2", than: "1.0.0"), "a release over its preview")
        check(CLIInstall.offered(Data(#"{"version":"1.5.32,6473668667244544"}"#.utf8)) == "1.5.32", "a cask's feed")
        check(CLIInstall.offered(Data(#"{"tag_name":"rust-v0.178.0"}"#.utf8)) == "0.178.0", "GitHub's")
        check(CLIInstall.offered(Data("2.1.348\n".utf8)) == "2.1.348", "Anthropic's")
        check(CLIInstall.offered(Data("<html><body>Error 1.2.3 happened on this page, try later</body></html>".utf8)) == nil, "an error page is no version")
        check(CLIInstall.commands(binary: "/x/claude", owner: .maker, brew: nil) == [["/x/claude", "update"]], "the tool's own update")
        check(CLIInstall.commands(binary: "/x", owner: .cask("codex"), brew: "/b")?.last == ["/b", "upgrade", "--cask", "codex"], "Homebrew's upgrade for a cask")

        // The stand-in: AMBO_CODEX_BIN and AMBO_CLI_FEED are read at each use, so they are set from here.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cliupdates1216-\(getpid())", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func put(_ name: String, _ text: String) { try? Data(text.utf8).write(to: dir.appendingPathComponent(name)) }
        put("codex", """
        #!/bin/sh
        d=$(dirname "$0")
        case "$1" in
          --version) echo "codex-cli $(cat "$d/have")";;
          update) sleep 1; if [ -e "$d/broken" ]; then echo "No space left on device" >&2; exit 1; fi; cat "$d/feed" > "$d/have";;
          login) exit 0;;
        esac
        """)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.appendingPathComponent("codex").path)
        put("have", "0.177.0"); put("feed", "0.178.0")
        setenv("AMBO_CODEX_BIN", dir.appendingPathComponent("codex").path, 1)
        setenv("AMBO_CLI_FEED", dir.appendingPathComponent("feed").path, 1)
        let d = UserDefaults.standard, tried = "updateCLIs.tried.codex"
        let saved = d.object(forKey: CLIUpdates.defaultsKey)
        defer { d.set(saved, forKey: CLIUpdates.defaultsKey); d.removeObject(forKey: tried) }
        d.removeObject(forKey: CLIUpdates.defaultsKey); d.removeObject(forKey: tried)
        let u = CLIUpdates.shared
        var codex: CLIUpdates.State? { u.states[.codex] }

        check(CLIUpdates.automatic, "automatic by default")
        check(EngineEnvironment.base["AGY_CLI_DISABLE_AUTO_UPDATE"] == EngineEnvironment.person["AGY_CLI_DISABLE_AUTO_UPDATE"], "automatic: the CLIs' own updaters are left alone")

        // A Codex chat at work holds the update; its end lets it in.
        // Its own model: no Codex is installed where this runs, so the catalog may have none.
        let model = Catalog.models(of: .codex).first ?? ModelInfo(id: "codex-standin", name: "Stand-in", provider: .codex, efforts: ["low"])
        let chat = Store.shared.newDraft(model: model, effort: "low")
        check(Store.shared.chat(chat.id)?.provider == .codex, "a Codex chat")
        let c = Chats.shared.controller(chat.id)
        c.send(text: "Hello", attachments: [], quote: nil)
        check(await until { c.working }, "a Codex chat works")
        u.check()
        check(await until { codex?.available == "0.178.0" }, "0.178.0 is offered over 0.177.0")
        try? await Task.sleep(for: .milliseconds(300))
        check(c.working && codex?.step == nil, "nothing is installed under a working chat")
        check(await until(60) { !c.working }, "the chat ends")
        u.check()
        check(await until { codex?.step == .updating }, "then it updates by itself")
        check(await until { codex?.installed == "0.178.0" && codex?.step == nil && codex?.available == nil }, "and 0.178.0 is installed")
        check(!c.hasEngine, "the idle chat's engine was ended, so its next message starts the new version")

        // A failure: said with the tool's words, not tried again by itself, tried again by hand.
        put("feed", "0.179.0"); put("broken", "")
        u.check()
        var said = ""
        check(await until { if case .failed(let s)? = codex?.step { said = s; return true }; return false }, "a failed update is said")
        check(said.contains("No space left on device"), "in the tool's own words: \(said)")
        try? FileManager.default.removeItem(at: dir.appendingPathComponent("broken"))
        u.check()
        try? await Task.sleep(for: .seconds(2))
        check(codex?.installed == "0.178.0", "the same version is not tried again by itself the same day")
        check(u.update(.codex), "Try Again")
        check(await until { codex?.installed == "0.179.0" && codex?.step == nil }, "installs it")

        // Off: only the button, and the CLIs' own updaters are told to rest.
        u.setAutomatic(false)
        check(EngineEnvironment.base["DISABLE_AUTOUPDATER"] == "1" && EngineEnvironment.claude["DISABLE_AUTOUPDATER"] == "1"
              && EngineEnvironment.base["AGY_CLI_DISABLE_AUTO_UPDATE"] == "1", "off: the CLIs Ambo starts do not update themselves")
        put("feed", "0.180.0")
        u.check()
        check(await until { codex?.available == "0.180.0" }, "off: the new version is shown")
        try? await Task.sleep(for: .seconds(2))
        check(codex?.installed == "0.179.0" && codex?.step == nil, "off: it is not installed")
        check(u.update(.codex), "off: Update")
        check(await until { codex?.installed == "0.180.0" }, "installs it")
        check(!u.update(.codex), "nothing newer: Update does nothing")
        Chats.shared.erase(chat.id)
    }
}
