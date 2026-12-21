# Testing the iOS app against the real Mac server (branch phone-1211)

Server: Sources/RemoteServer.swift (in Ambo.app); protocol harness Tests/remote-harness/run (25/25 pass, 2026-12-11).

1. `VM_TOKEN=<your name> Tests/remote-harness/serve start mac-27b /tmp/ambo-payload.json`
   Builds a TEST copy (stand-in engine: canned streamed answers, obeys steering and Stop), runs it off-screen in the
   test machine mac-27b on port 47640, writes a pairing payload and prints the machine's IP (192.168.64.x). The
   simulator reaches that IP directly; the payload's `hosts` list it.
2. Copy the payload into the simulator app's Documents as pairing.json
   (`cp /tmp/ambo-payload.json "$(xcrun simctl get_app_container <dev> com.geragaraza.ambo data)/Documents/pairing.json"`),
   or open its link: `… serve pair` then build the link from the JSON (PairingPayload.link).
   A payload is valid 10 minutes and its secret works once: `Tests/remote-harness/serve pair mac-27b FILE` for a new one.
3. `Tests/remote-harness/serve stop mac-27b` when done (also releases the lock).

Without a test machine (2026-12-13): `ios/test-real local DEVICE [ONLY]` runs the TEST copy built in this repo
(`TEST=1 ./build`) on this Mac, offscreen, on port 47642 (AMBO_LOCAL_PORT), its data and the restart bridge under
AMBO_LOCAL_DIR (default $TMPDIR/ambo-ios-local); a second simulator runs beside it with another folder and port.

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

