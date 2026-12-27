# AGENTS.md

For a coding agent (Claude Code, Codex, Antigravity, any other) asked to change Ambo, in this repository or in a
fork. Read it whole before the first edit; it is short on purpose.

## What Ambo is

A native macOS 27 app (Swift 6, AppKit, TextKit 2, Liquid Glass) for talking to language models through their
makers' own command-line tools, and nothing else between the person and the model: a chat list, one reading column,
a composer. It spawns the official CLIs and never touches their tokens: Claude Code (`claude`, stream-json),
Antigravity (`agy acp`, Agent Client Protocol) and Codex. Every chat runs in the working folder (Settings ▸ General;
a chat keeps the folder of its first turn). A universal iOS app (ios/) is the same app on the phone: it reaches the
Mac's chats over the local network and keeps no settings of its own.

The Mac app is distributed outside the Mac App Store on purpose: App Sandbox forbids spawning the CLIs and reading the
home folder.

## How it is built

- `./build`: plain `swiftc`, no Xcode project for the Mac app, Swift 6 with complete concurrency checking and
  warnings as errors. Zero warnings is the bar, always. It signs with a Developer ID when the Mac has one (`SIGN_ID`
  overrides), else ad hoc. The icon (Resources/Ambo.icon, an Icon Composer document) is compiled by `actool`, so
  Xcode must be installed.
- `TEST=1 ./build`: «Ambo Test.app», a copy with its own bundle id and settings, and a stand-in engine
  (Tests/shell-stubs/Engine.swift: canned streamed answers that obey Steer and Stop) instead of the real CLIs, unless
  `LIVE=1`. Use it for every check; it never touches the person's real chats or subscriptions.
- iOS: `ios/make` generates Ambo.xcodeproj with XcodeGen; build with `xcodebuild` (the head of ios/make shows how).
  The wire between Mac and phone is one file both compile: Sources/RemoteWire.swift. Released builds of both sides meet newer ones: what
  a side takes beyond the version it says in `caps`, and a field or kind the other does not know must be passed over.

## Where things are

- Sources/: one file per concern, each opening with a comment that says what it is and why. Start at App.swift
  (launch), Window.swift and WindowPane.swift (the window), TranscriptView.swift (one chat as one TextKit 2 text view),
  ShownFile.swift, TranscriptFiles.swift and TranscriptAudio.swift (a file of any kind in an answer: what it is, how it is shown),
  Composer*.swift (ComposerPicker.swift: how the model picker is grouped and ordered, and what a newer model does;
  Settings ▸ Models edits it, ModelsSettings.swift), Sidebar.swift, Store.swift (chats on disk), ChatController.swift (one chat at work), Engine.swift
  (the engine contract) and ClaudeEngine / GeminiEngine / CodexEngine (one per CLI), Helpers.swift
  (a chat's helpers, read from Claude Code's files: ClaudeFiles.swift), CLI.swift (ambo-cli),
  Settings.swift, Accounts.swift and Welcome.swift (first launch, the CLIs installed and signed in), CLIUpdates.swift
  (the CLIs kept up to date by their own updaters, when their chats are at rest).
- Dictation: STT, the author's dictation app, recognises; nothing of it is built in. On the Mac Dictation.swift (the
  connection) and Composer.swift (the microphone becomes «stop», the text stays free); what was copied while speaking comes with the
  words, files, pictures and texts too long for the field as attachments (`Intake.handed`); on the phone ios/app/Dictation.swift (records, keeps the sound until the
  Mac has answered, sends it as it is said: RemoteWire.swift, `sound`).
- Delete puts a chat into Recently Deleted (Store.swift, `deleted`), where nothing of it runs; a message or Recover brings it back,
  Settings ▸ Chats says for how long it is kept (RecentlyDeleted.swift). Deleted there, it goes for good with its agent's
  session on disk: SessionFiles.swift. Quotes in a message, shared with the phone:
  QuoteText.swift.
- A file attached to a message goes to the model as its path. A UTF-8 text file whose first line is `<!-- ambo: send as text -->`
  goes as its text (up to 2 MB; Engine.swift, PromptText): for what an agent has gathered to be read whole.
- Chats: `~/.local/share/ambo/chats/<uuid>.json`, one plain JSON file per chat, written atomically by the app.
  `AMBO_DATA_DIR` points a test copy (`TEST=1 ./build`) and its command line at another folder; the real app never
  takes one (Store.swift, `root`), and its command line refuses to run with it set. Use a test copy for anything scripted.
  `sessions.json` beside that folder: what was said in the sessions the CLIs keep on this Mac and no chat holds (PastSessions.swift),
  for the search over every past chat (ChatSearch.swift). It mirrors the CLIs' own files: a session gone there leaves it.
  An automatic continue in a chat's file counts after a launch only with Ambo's own mark on it (ChatSeal.swift).
- Diagnostics: `~/.local/share/ambo/diag/YYYY-MM-DD.jsonl` (Diag.swift), local only, seven days. Main-thread stalls of
  250 ms or more are logged with a sampled stack; `crumb` is set only when the last mark fell inside the stall. The
  iPhone app logs the same way and its lines arrive here over the wire as «phone.» events with a `device` field
  (Diag.swift, top).
- skills/ambo/SKILL.md: how a language model drives the installed app (`./build` copies it into the app's Resources).
  A command or setting changed in CLI.swift is changed there too when it is named there.
- Tests/: a check stays here only while it pins a fault that really happened, or guards the person's chats, their paid turns or the
  link to the phone. `*-harness/run` (transcript, composer, usage, unit, remote, updates), `engine-harness/build` then
  `engine-harness SCRATCH codex|claude|gemini` (the last two spend limits), `quit-orphan/run`, and `Tests/selftest NAME` for
  the scripted runs of a TEST copy; each prints ok/FAIL lines. Tests/shell-stubs/ holds those and the stand-in engine.

## Driving it

The app binary is also its command line, `ambo-cli` (`Ambo.app/Contents/MacOS/Ambo --help` lists every command):
list, search, read and copy chats, start one with a brief (`new --model M --effort E -`, brief on stdin), send, stop,
pin, every setting (`folder`, `save-to`, `send-with`, `follow-up`, `keep-deleted`, `compact-long`, `idle-compact`, `auto-continue`, `keep-awake`, `dock-bounce`, `models`, `tools`, …), pair a
phone,
`tree`, which prints what each window shows as text (roles, labels, values, frames, the text in sight), and
`shot PNG`, which draws the app's windows into a picture from the views themselves, on no screen; both take
`--device NAME` to read a paired iPhone's or iPad's screen over its link while Ambo is in front there. `diag tail [N]`,
`diag path` and `diag mark TEXT` read the diagnostics log and leave a line in it («it just glitched»); `rewind on` keeps
the main window's last minute as pictures (off by default, nothing kept or drawn while off), which `rewind save DIR`,
a mark and every logged stall write out beside the log. Prefer it to clicking: whatever a person can
do in the window, an agent can do from here, and a new feature gets its command in the same change. It talks to the app
over a Unix socket in the user's temporary folder, and what would make the app run something with its privacy
permissions (`send`, `new` with a brief, `devices pair`) is taken only from a
process inside Ambo, its descendant or one macOS charges to it: its chats' agents (CLI.swift,
CommandServer.refusal). A test copy takes them from anywhere unless `AMBO_CLI_GUARD` is set.

A test copy run with `AMBO_OFFSCREEN=1` keeps its windows beyond every screen, so scripted checks never cover the
person's work; `AMBO_SHOW=settings|settings-accounts|settings-models|welcome|picker|usage` opens one of those at launch
for a shot. `AMBO_ACCOUNTS=claude:none,gemini:out` fakes the account states a fresh Mac shows.

## How changes are made here

- Apple's own behaviour is the reference, measured, not imitated: names, keys, menus and layouts as Messages, Mail,
  Notes and the system's apps have them on the same OS. No custom control where the system has one.
- Fix causes, not symptoms. A bug that reached a person gets a check that failed before the fix and passes after it, in the
  harness or self-test nearest to it. A new feature gets none: a model testing its own idea of its code proves the idea.
- Every non-obvious line carries its reason in a comment (a magic number, a delay, a workaround of a system bug),
  dated when the reason is a finding. Rewrite an outdated comment instead of adding a second one.
- Before calling a change done: `./build` with zero warnings, your own reading of the diff and a look at the real result (a shot of a
  test copy, not an impression); the one check in Tests/ whose part you changed, when it takes under two minutes. There is
  no whole suite to run. A harness that stops compiling because a source it lists now needs another file gets that file
  in its list (or a stub in its Stubs.swift).
- Never write the chat files of a running app, never quit or signal a copy you did not start, and keep tests off the
  person's screen.

## Forking

Make it yours: another colour, other buttons, other defaults. Keep the engines' contract (Engine.swift) and the
chat-file format (Store.swift, Models.swift) compatible if you want to keep pulling changes from upstream; both decode
older files unchanged, and new fields are optional.

A plain `./build` carries upstream's bundle id (`id`), update feed (`feed`) and Sparkle key (`SUPublicEDKey`), all at
the top of `build`: change them before you hand your build to anyone, or it shares the installed Ambo's settings and
helper and is offered upstream's releases.
