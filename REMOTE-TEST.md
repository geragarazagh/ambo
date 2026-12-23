# Testing the iOS app against the real Mac server

Server: Sources/RemoteServer.swift (in Ambo.app); the protocol, with this Mac playing the phone: Tests/remote-harness/run.

`ios/test-real local DEVICE [ONLY]` runs UI tests against the TEST copy built in this repo (`TEST=1 ./build`), offscreen on this
Mac, on port 47642 (AMBO_LOCAL_PORT), its data and the restart bridge under AMBO_LOCAL_DIR (default
$TMPDIR/ambo-ios-local); a second simulator runs beside it with another folder and port.

Notes for the app:
- Photos: send JPEG (or PNG), not HEIC: the models read jpeg/png/gif/webp only. Name the file as Photos names it,
  extension changed.
- `chat` frames replace the whole message list; `delta` appends to `streaming`; `line` replaces the live line,
  `busy` and `limits`. After `new` → `created`, the server opens that chat for the phone by itself (frames follow).
- `send` to a chat other than the open one also opens it.
- The chat list holds every chat with a message or a kept draft (`draft` true)
  (wire version 2, 2026-12-12).
- Version 2 frames: `rename`, `pin`, `setModel` (the Mac answers with the list and the open chat's frame);
  `copy` → `copied` (Copy Chat with Steps with `work` true, Copy Chat false); `search` → `found` (the query echoed);
  `usage` → `limits` at once, `spend` once the logs are read, `limits` again on every change. An `error` about an
  upload carries its `upload` id, about a chat its `chat`. In a test copy an upload named «FAIL-…» fails on purpose.
- The stand-in engine: a message starting «WORK-STEPS» gets thinking, a line of narration and one step before its
  answer. ios/test-real points the copy's usage commands at stand-ins (AMBO_CLAUDE_USAGE, AMBO_AGY_USAGE).
- Files (night 2026-12-12, still version 2): a message's `media` names his attachments and the answer's pictures (path,
  size, `stamp`, a picture's width and height in points, `src` = the link as the Markdown has it). `fetch` (chat, path,
  req, px for a preview) → `file` (req, name, size, stamp) and then `size` bytes in binary frames of 1 MB, one request
  after another; `error` with `req` when the path is not one the chat references, gone, cut off, or over 200 MB (a test
  copy takes AMBO_REMOTE_MAX_FILE). A watched file that changes sends the chat frame again with its new `stamp`.
- Work: a chat frame's `runs` (each after the shown message it follows, `after`): the Mac's summary line and the steps,
  input, output and thinking cut at 3 000 characters. A chat frame goes again 0.3 s after a step starts or changes.
- The stand-in engine: «SHOW-PICTURE» with a picture attached answers with that picture in its Markdown. test-real seeds
  «Picture chat» (Wide.png 1200×800 and notes.txt, and such an answer) for the files UI test.

