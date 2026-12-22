# Ambo: what people ask for, and what could be made of it (22 December 2026)

## 1. What people complain of

**Where this comes from.** 487 issues of 22 projects on GitHub, opened 24 December 2025 to 22 December 2026: the most supported ones (338) and the newest ones (149). They are Claude Code's desktop app and remote control, the Codex app and the Codex part of ChatGPT on the phone, the Antigravity remote, and the independent apps of the same kind (T3 Code, Happy, Paseo, Orca, CloudCLI, cmux, AionUi, Nimbalyst, HAPI, Remodex, Happier, Prowl, 1Code, CodexMonitor, opcode, Jean, Gemini Desktop).
**How far to trust it.** GitHub alone: no forums, no shops' reviews, so programmers speak here and others hardly do. All 487 titles were read, but only 127 of the texts, and of those the beginning. Each issue counts once, in the first group that fits its title; 54 fitted none and are left out. A count says how many issues, 👍 how many reactions one of them had. None of these is about Ambo itself.

| Group | Issues | The most supported one |
|---|---|---|
| Losing the link between computer and phone | 42 | [claude-code 29006](https://github.com/anthropics/claude-code/issues/29006), 165 👍 |
| Linux, Windows, other computers | 37 | [codex 11023](https://github.com/openai/codex/issues/11023), 1467 👍 |
| Other agents and providers, helpers | 34 | [t3code 402](https://github.com/pingdotgg/t3code/issues/402), 198 👍 |
| Git, diffs, branches, terminal | 33 | [claude-code 23626](https://github.com/anthropics/claude-code/issues/23626), 144 👍 |
| Lists of chats: order, search, delete, finding one again | 28 | [codex 13018](https://github.com/openai/codex/issues/13018), 113 👍 |
| Accounts and signing in | 25 | [claude-code 18435](https://github.com/anthropics/claude-code/issues/18435), 1693 👍 |
| How answers are drawn: right-to-left, formulas, copying | 22 | [claude-code 38005](https://github.com/anthropics/claude-code/issues/38005), 132 👍 |
| Chats the same on every device | 21 | [codex 21803](https://github.com/openai/codex/issues/21803), 74 👍 |
| Windows and panes | 20 | [claude-code 30154](https://github.com/anthropics/claude-code/issues/30154), 319 👍 |
| Permission questions | 20 | [claude-code 29214](https://github.com/anthropics/claude-code/issues/29214), 87 👍 |
| Limits: where they went, what is left, going on after them | 19 | [codex 28879](https://github.com/openai/codex/issues/28879), 556 👍 |
| Crashes and chats that do not open | 15 | [codex 55744](https://github.com/openai/codex/issues/55744), 175 👍 |
| Look: size, colours, width, pets | 14 | [claude-code 48237](https://github.com/anthropics/claude-code/issues/48237), 136 👍 |
| Which models are offered | 13 | [claude-code 49689](https://github.com/anthropics/claude-code/issues/49689), 76 👍 |
| Commands with «/» | 13 | [claude-code 20697](https://github.com/anthropics/claude-code/issues/20697), 175 👍 |
| Lost history, lost layout | 12 | [cmux 480](https://github.com/manaflow-ai/cmux/issues/480), 50 👍 |
| Typing and sending | 10 | [claude-code 89673](https://github.com/anthropics/claude-code/issues/89673), 181 👍 |
| Slow, hot, heavy | 9 | [codex 25719](https://github.com/openai/codex/issues/25719), 455 👍 |
| Being told when it is your turn | 9 | [claude-code 29438](https://github.com/anthropics/claude-code/issues/29438), 69 👍 |
| Updating | 9 | [CodexMonitor 305](https://github.com/Dimillian/CodexMonitor/issues/305), 7 👍 |
| Voice | 8 | [claude-code 42700](https://github.com/anthropics/claude-code/issues/42700), 109 👍 |
| Command line beside the app | 7 | [claude-code 28791](https://github.com/anthropics/claude-code/issues/28791), 206 👍 |
| Seeing the work and the thoughts | 4 | [codex 10472](https://github.com/openai/codex/issues/10472), 67 👍 |
| Privacy | 4 | [t3code 4123](https://github.com/pingdotgg/t3code/issues/4123), 46 👍 |
| Messages taken and never answered | 3 | [claude-code 119537](https://github.com/anthropics/claude-code/issues/119537), 0 👍 |
| A status that says something untrue | 2 | [cmux 1027](https://github.com/manaflow-ai/cmux/issues/1027), 45 👍 |

### What they say, where it touches Ambo

**Which of my chats needs me?** «my only real complaint is how i manage all of these chats» ([codex 70071](https://github.com/openai/codex/issues/70071)). One person with many windows cannot tell which does what ([Prowl 453](https://github.com/onevcat/Prowl/issues/453), in Chinese). «Running» and «Needs Input» marks elsewhere are «flaky and unreliable» ([cmux 1027](https://github.com/manaflow-ai/cmux/issues/1027), 45 👍); a thread waits for an answer and shows neither the question nor where to answer ([claude-code 119536](https://github.com/anthropics/claude-code/issues/119536)); finished background work leaves no mark ([codex 69360](https://github.com/openai/codex/issues/69360)). A notification «when it's your turn», with a summary, is asked for in [claudecodeui 287](https://github.com/siteboon/claudecodeui/issues/287).
Ambo: the unread dot says that it is your turn. It did not say for what.

**Finding what was said.** Search inside a chat is missing ([paseo 1920](https://github.com/getpaseo/paseo/issues/1920)) or passes over the answers ([codex 58648](https://github.com/openai/codex/issues/58648)).
Ambo: searches the whole text of all chats and opens at the place, but only by the exact phrase, and ⌘F misses the words in tables.

**A message sent too early, a stop not meant.** «I keep sending unfinished messages by pressing Enter out of habit» ([orca 21238](https://github.com/stablyai/orca/issues/21238), 39 👍; the same wish: [claude-code 89673](https://github.com/anthropics/claude-code/issues/89673), 181 👍). Esc «is easy to press by accident» and stops the work ([claude-code 119532](https://github.com/anthropics/claude-code/issues/119532)). Editing a message already sent: [codex 11086](https://github.com/openai/codex/issues/11086), 85 👍, [CodexMonitor 511](https://github.com/Dimillian/CodexMonitor/issues/511).
Ambo: has ⌘Return as a choice. Esc still stops, and a message stopped at once has to be copied back by hand.

**Silence.** Messages after a lost link «silently fail» ([claude-code 28571](https://github.com/anthropics/claude-code/issues/28571), 55 👍); prompts «were accepted but never answered» ([claude-code 119537](https://github.com/anthropics/claude-code/issues/119537)); one turn ran for more than five hours without a word ([claude-code 119548](https://github.com/anthropics/claude-code/issues/119548)).
Ambo: marks what was not delivered and sends it again. Nothing tells a long quiet step from a stuck one.

**Limits.** They go faster than before ([codex 28879](https://github.com/openai/codex/issues/28879), 556 👍); the sign of how much is left was taken away ([codex 23794](https://github.com/openai/codex/issues/23794), 253 👍; [t3code 9352](https://github.com/pingdotgg/t3code/issues/9352), 45 👍); going on by itself after the reset is asked for ([codex 28931](https://github.com/openai/codex/issues/28931), 92 👍).
Ambo: has all three.

**What the model did and thought.** Shown while it works and afterwards ([codex 10472](https://github.com/openai/codex/issues/10472), 67 👍). Answering single lines of what it wrote: [paseo 499](https://github.com/getpaseo/paseo/issues/499), [Prowl 221](https://github.com/onevcat/Prowl/issues/221).
Ambo: has both; the second is Quote.

**Reading.** The text column is too narrow for some ([codex 16669](https://github.com/openai/codex/issues/16669), 79 👍); formulas come out as raw signs ([claude-code 65632](https://github.com/anthropics/claude-code/issues/65632), 94 👍; [claude-code 65777](https://github.com/anthropics/claude-code/issues/65777), 64 👍); right-to-left text ([claude-code 38005](https://github.com/anthropics/claude-code/issues/38005), 132 👍); a small moving picture that heats the machine ([codex 16857](https://github.com/openai/codex/issues/16857), 140 👍).
Ambo: the column's width is a choice made on purpose; formulas are shown as written.

**Updates and leaving.** An app that quits itself to update while nobody is there ([claude-code 95364](https://github.com/anthropics/claude-code/issues/95364), 38 👍), and the opposite wish: update by itself when nothing runs ([claude-code 119538](https://github.com/anthropics/claude-code/issues/119538)).
Ambo: asks first and waits for the chats to finish.

**Small and practical.** Open the project's folder in Finder ([claudecodeui 2041](https://github.com/siteboon/claudecodeui/issues/2041)); copy the session's id to go on in the terminal ([Prowl 1234](https://github.com/onevcat/Prowl/issues/1234)).
Ambo: `ambo-cli` gives both, the window neither.

**Asked for loudly and decided against before.** Permission questions, reading aloud, pets, projects and folders for chats, a menu bar icon, notifications, split panes, a terminal, other people's servers. Nothing in these issues answers the reasons given then, so none of them comes back below.

## 2. What could be made of it, best first

Read for this: the file of decisions whole, and of the Mac app the window, the list, the composer, the transcript, the store, the chat's own engine room, Claude's and Gemini's engines, search and menus. Not read whole: Codex's engine, usage and prices, most of Settings, the phone's server, the command line and the phone's app (looked up where an idea touched them). «Code» counts the app's lines, not the checks.

1. **The row shows the question.** A chat whose last answer ends with a question shows that question in the list, not the answer's beginning. *Draft: `draft/question-in-list`.*
   Helps whoever has more than two chats going, many times a day: what to answer is seen without opening. No other app here does it. Code: about 155 lines. Clutter: none, the same two lines. Could go wrong: a question asked out of politeness («Anything else?») takes the place of the news; it is read by the text's shape, not its meaning.
2. **An unread chat opens where its answer begins.** When the answer is longer than the window, its first line is on top and not its last. *Draft: `draft/open-at-answer`.*
   Helps at every long answer that ended while you were elsewhere, several times a day. Code: about 60 lines. Clutter: none. Could go wrong: who only wants the last line clicks the button to the end; the phone still opens at the end until its feed gets the same.
3. **Search by words in any order, and by files.** «router port» finds «the port on the router»; a file's name finds the chat it was sent to or changed in. *Draft: `draft/search-any-order`.*
   Helps a few times a week, and then it is the difference between finding and not. Improves an old function, and makes the list lighter while a word stands in the field. Code: about 230 lines. Clutter: none. Could go wrong: common words find more chats than the phrase did; quotes narrow it.
4. **A message stopped before its answer comes back into the field.** Stop within the first seconds, with nothing answered yet, puts a copy of the message into the empty composer to mend and send again.
   Helps after a slip of Return, about once a week. ↑ for the last message was turned down because every message stands in the chat to copy; here the message is known to be wrong and the hand is already on the keys. Code: about 40 lines. Clutter: none. Could go wrong: the first version stays in the model's memory, so the chat must go on showing both.
5. **Steps between your own messages.** Two commands in the menu, Previous Message and Next Message, with keys: the view goes to the message of yours above or below.
   Helps in long chats, daily: the beginning of any earlier answer is two keys away. Code: about 50 lines. Clutter: two lines in a menu. Could go wrong: keys that a system or a hand already uses.
6. **⌘F finds the words in tables.** A table is one picture to the text view, so its words are never found; they would be found and the table pointed at.
   Helps weekly: models answer in tables. A known fault of an old function. Code: 100 to 200 lines, the search bar's own client in place of the text view's. Clutter: none. Could go wrong: the count and the marks of the system's bar are easy to break; only a Mac shows it.
7. **A long silence is named.** When nothing has come from the model for ten minutes, the live line says since when («Running · swift build · quiet for 12m»).
   Helps weekly, with long tasks: stuck or slow is seen without opening the step. Code: about 30 lines. Clutter: some words, only then. Could go wrong: alarms over a build that simply takes long; so it states, and offers nothing.
8. **A search that finds nothing looks into Recently Deleted.** The empty list says «1 in Recently Deleted», and a click shows it.
   Helps rarely, but then a lot. A gap you already know of. Code: about 40 lines. Clutter: one line on an empty page. Could go wrong: little.
9. **The reading place outlives a restart.** The place in a chat is kept with the chat and not only until Ambo quits.
   Helps after each update, with chats left half read. Code: about 30 lines and one more field in the chat's file. Clutter: none. Could go wrong: a place in a text drawn differently by a newer version lands a little off.
10. **⌘G goes on from a found chat.** After opening a chat from the search, ⌘G goes to the next place of the same words.
   Helps weekly. Code: about 15 lines. Clutter: none. Could go wrong: the system shares the words of ⌘G between apps, so another app's search would be replaced, as Safari does.
11. **A mark for unsent text.** A chat with a message begun and not sent says «Draft» in its row, on the phone too; now only a chat never sent does.
   Helps weekly. Code: about 20 lines. Clutter: a word where the time stands. Could go wrong: a forgotten letter in the field marks a chat for weeks.
12. **The phone opens at the answer's beginning too.** Idea 2 in the phone's feed.
   Helps more than on the Mac, the screen being small. Code: about 60 lines in a feed that has been hard to steady. Clutter: none. Could go wrong: the feed jumps again; worth it only after 2 has proved itself.
13. **The chat's folder and session in one menu.** Show in Finder and Copy Session ID in the «…» menu.
   Helps programmers, monthly; `ambo-cli` does it now. Code: about 25 lines. Clutter: two lines in a short menu, which is why it stands last.

Looked at and left: a width for the column (a setting for a matter already settled), formulas drawn as formulas (a library of its own, or a web page in every such answer), a choice's buttons under a question (more controls, and a word typed is as quick).
