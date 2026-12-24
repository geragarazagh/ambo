// A chat cut by Ambo's end waits for the user after the next launch: its foot says «Interrupted» with Continue, and nothing
// is sent by itself (with ten chats, some the user no longer
// wants run, a relaunch must not start them; replacing's «goes on by itself»). What may go on by itself is
// only what the user armed: the continue after a usage limit, compaction.
// - The mark: a turn writes Chat.turn into its file when it starts, and its end in any ordinary way (an answer, Stop, an
//   error, a usage limit, Restart Session) takes it off (ChatController), unless background tasks, helpers or a
//   wake-up of the chat still run: then it stays until the last of them ends, since they die with Ambo too and the
//   chat that waited for them must be told to go on (an orchestrator waiting for its helpers). Quitting does not take it off, whether the user
//   answered the quit question «Quit», an update installed, the Mac logged out, Ambo crashed or the power went: whatever
//   ended the app ended the CLI process with it (it is Ambo's child, in its own process group), and the turn with it.
// - At launch, before any chat runs (`atLaunch`, from AutoResume.start): every chat whose file still says a turn ran is
//   marked interrupted, with no continue armed. The user's Continue sends the app's message, «Continue from where you left
//   off.»: the engine opens the saved session with its maker's documented resume (Claude Code `--resume`, agy
//   `session/resume` or `session/load`, Codex `thread/resume`) and the message drives it on; a message of the user's own
//   instead resumes the session the same way.
// - Why a message and not Claude Code's own CLAUDE_CODE_RESUME_INTERRUPTED_TURN=1 (read at code.claude.com/docs/en/
//   env-vars and /headless): the variable makes Claude Code continue by itself at every resume of a session
//   that ended mid-turn, with the same words by default (CLAUDE_CODE_RESUME_PROMPT); it is Claude's only (agy and Codex
//   document nothing like it), and it would act at whatever start of the engine came next, past Turn Off and the user's own
//   message. The message is one road for the three providers, under the switch the user has; Claude Code documents that the
//   interrupted turn then stays as it was and the next prompt drives the conversation (/headless, «If the process is
//   killed»).
// - What the cut turn streamed and Ambo saved stays as it was, as a stopped answer stays: no mark of its own, nothing
//   repeated (the continue is a new turn of the provider's, after it).
// - A cut before any saved session (the CLI had not yet named one: the first second of a new chat) has nothing to
//   resume, and «Continue from where you left off.» to a fresh session would mean nothing: the user's last message, which never
//   reached a kept conversation, goes again as the turn's prompt, once, without a second copy of it in the transcript.
// - Messages the user queued behind the cut turn go after the continued turn ends, as they would have; a continue turned off
//   leaves them waiting, as after Stop.
import Foundation

enum InterruptedText {
    /// Claude Code's own word for a turn that ended before its answer («Interrupted · What should Claude do instead?»).
    static let interrupted = "Interrupted"
    /// The line's action when the continue is not armed: the app's own message, now.
    static let continueNow = "Continue"
}

@MainActor enum Interrupted {
    /// Every chat whose file still says a turn ran is cut: marked interrupted, waiting for the user's Continue. Called once at
    /// launch, before any engine starts.
    static func atLaunch(now: Date = Date()) {
        for c in Store.shared.chats.values {
            guard let mark = c.turn else { continue }
            let again = mark.continued == true
            Diag.log("turn.cut", ["chat": c.id.uuidString, "since": mark.started.timeIntervalSince1970, "again": again])
            Store.shared.update(c.id, notify: false) {
                $0.turn = nil
                $0.interrupted = true
                // The cut turn's line replaces any older error: it is what happened last.
                $0.lastError = nil
                // A continue armed before the cut (a usage limit's) is dropped too: nothing goes by itself after a relaunch.
                $0.autoResume = nil
            }
            // At launch no pane shows it yet; a controller already made (a self-test) redraws its line.
            Chats.shared.existing(c.id)?.lineChanged()
        }
    }

    /// The message a continue of `c` sends: the user's last message again when no session was saved, else nil (the app's own).
    static func resend(_ c: Chat) -> Message? {
        guard c.sessionId == nil else { return nil }
        return lastAsked(c)
    }

    /// The last message the engine was given: his own, or the app's continue where a session or a handed-over conversation gives it
    /// a meaning. His last one alone was, after a continue that did not start, a request answered long ago, asked again. Never
    /// «/compact».
    static func lastAsked(_ c: Chat) -> Message? {
        c.messages.last { m in
            m.role == .user && (m.auto != true || (m.text == AutoResumeText.message && (c.sessionId != nil || c.handover == true)))
        }
    }
}
