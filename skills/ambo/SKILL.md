---
name: ambo
description: "Drives Ambo (a Mac app for chatting with Antigravity, Claude Code and Codex through their own command-line tools, with an iPhone and iPad app) via ambo-cli: lists, reads, searches and starts chats, sends messages, changes any setting. Use when the user asks to find or read a past chat, to message a chat or start one, or to change Ambo."
license: MIT
compatibility: "Apple silicon Mac with Ambo installed (/Applications/Ambo.app)."
---

# Ambo

Everything the app does, from the command line. `ambo-cli --help` is the full reference: read it before a command that is not below.

## Locate the CLI

Use the first that exits 0:

```sh
ambo-cli --version
/Applications/Ambo.app/Contents/MacOS/Ambo --version
```

If neither works, tell the user Ambo is not installed and stop.

## Chats

A CHAT is an id (or its first 8 characters), a title, or a number from `list`. Numbers move as chats get messages: use ids.

```sh
ambo-cli list [--unread] [--json]                # --json: also "question", the one the last answer ends with
ambo-cli search "router" [--json]               # every past chat: every word in any order, in one message, its title or its files; "\"exact phrase\""
ambo-cli cat CHAT --conversation                # the user's messages and the final answers; without the flag, everything
ambo-cli send CHAT "text" [--attach FILE] [--wait [--timeout S]]   # `-` instead of the text reads standard input
ambo-cli interrupt CHAT                         # stops the running turn
```

An attached file goes to the model as its path, to be opened or not. A UTF-8 text file whose first line is `<!-- ambo: send as text -->` goes as its text (up to 2 MB), so the model has all of it.

`search` looks through the chats, then Recently Deleted (marked `deleted`), then the sessions of Claude Code, Antigravity and Codex on this Mac that no chat holds (marked `session`, number 0); under each stands the line it was found in. A session is only read: `cat ID`.

## Starting a chat from a script

`new` with a text starts an ordinary chat in the user's list.

```sh
id=$(printf '%s' "$BRIEF" | ambo-cli new --model sonnet --effort medium -)
ambo-cli wait "$id"                             # prints the answer when the turn ends
ambo-cli models [--json]                        # model ids and their efforts
```

It spends the user's own subscription: start one only when the user asked for it.

## Window, settings, state

`queue CHAT` lists the messages waiting behind a running reply (`--clear` takes them off, `--send` sends the oldest now, as its agent's own Send Now does).
`show`, `hide`, `open CHAT`, `status [--json]`. Each setting prints its value without an argument and sets it with one: `folder PATH`, `send-with return|command-return`, `follow-up steer|queue`, `compact-long automatic|ask|never`, `auto-continue on|off`, `keep-awake off|on|lid`, `text-size 125`, `models show|hide|order`, `tools auto on|off`. `tree` prints the windows as text, `shot FILE.png` draws them.

## Rules

- Never edit the files in `~/.local/share/ambo/`: the running app holds them in memory and writes over a change. Reading them is fine.
- `delete` moves a chat to Recently Deleted and stops its work; `list --deleted` shows what is there, `recover` (or a message to it) brings it back, and after `keep-deleted` days (30) it goes by itself. `delete --permanently` is for good, asks nothing and takes the CLI's own session off the disk. `stop --force` ends every chat's work, your own turn included when you run inside Ambo.
- Commands that make Ambo run something (`send`, `new` with a text) and what shows its screen (`tree`, `shot`) are taken only from inside Ambo: a chat's agent. Do not work around a refusal: tell the user.

## Rebuilding from source

Clone `https://github.com/geragarazagh/ambo`, read `AGENTS.md`, edit, and run `./build` (Xcode is needed for the icon; without it the app is built with a plain one).
