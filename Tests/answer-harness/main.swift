// Checks of AnswerStart: the message a chat with an unread answer opens at.
import Foundation

/// The chats' folder, which paths in steps are written against (WorkSteps.swift); the real one reads the app's settings.
enum WorkingFolder { static let current = "/work" }

nonisolated(unsafe) var bad = 0, all = 0
func m(_ role: Role, _ text: String, step: Bool = false, thinking: Bool = false, compacted: Int? = nil) -> Message {
    var x = Message(id: UUID(), role: role, text: text, attachments: [], quote: nil, date: Date())
    if step { x.kind = .tool; x.tool = ToolStep(id: UUID().uuidString, verb: "Ran", detail: "ls", symbol: "terminal") }
    if thinking { x.kind = .thinking }
    x.compacted = compacted
    return x
}
@MainActor func check(_ chat: [Message], _ want: Int?, _ what: String) {
    all += 1
    let got = AnswerStart.message(in: chat).flatMap { id in chat.firstIndex { $0.id == id } }
    if got == want { print("ok   \(what)") } else { bad += 1; print("FAIL \(what): got \(got.map(String.init) ?? "nil"), want \(want.map(String.init) ?? "nil")") }
}
let ask = m(.user, "How?"), old = m(.assistant, "An old answer."), step = m(.assistant, "", step: true)
check([ask, m(.assistant, "So.")], 1, "one answer")
check([m(.user, "First?"), old, ask, m(.assistant, "So.")], 3, "the last turn's, not the first")
check([ask, m(.assistant, "Let me look."), step, m(.assistant, "It is so."), m(.assistant, "And so.")], 3, "after the last step, all of it")
check([ask, m(.assistant, "", thinking: true), step, m(.assistant, "It is so.")], 3, "thinking and work before it")
check([ask, m(.assistant, "It is so."), m(.assistant, "Hm.", thinking: true), m(.assistant, "That is all.")], 1, "thinking after it does not cut it")
check([ask, m(.assistant, "Half an ans"), step], 1, "stopped at a step: what was said last")
check([m(.user, "First?"), old, ask], nil, "nothing said yet")
check([m(.user, "First?"), old, ask, step], nil, "only work so far")
check([ask, m(.assistant, "", compacted: 1000), m(.assistant, " \n"), m(.assistant, "So.")], 3, "the app's marks and an empty piece passed over")
check([ask, m(.assistant, "So."), m(.assistant, Message.quietReply)], 1, "a quiet reply is no answer")
check([ask, m(.assistant, "Long."), m(.user, "And this?"), m(.assistant, "This too.")], 3, "a message sent on the way: from it on")
check([], nil, "an empty chat")
print("\(all - bad)/\(all)")
exit(bad == 0 ? 0 : 1)
