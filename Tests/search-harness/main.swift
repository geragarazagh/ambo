// Checks of SearchWords and ChatSearch.
import Foundation

/// The chats' folder, which paths in steps are written against (WorkSteps.swift); the real one reads the app's settings.
enum WorkingFolder { static let current = "/work" }

nonisolated(unsafe) var bad = 0, all = 0
@MainActor func check<T: Equatable>(_ got: T, _ want: T, _ what: String) {
    all += 1
    if got == want { print("ok   \(what)") } else { bad += 1; print("FAIL \(what)\n     got  \(got)\n     want \(want)") }
}

// The line taken apart.
check(SearchWords("router port").words, ["router", "port"], "two words")
check(SearchWords("  router\n port router ").words, ["router", "port"], "spaces and a repeat")
check(SearchWords("\"on the router\" port").words, ["on the router", "port"], "a quoted piece")
check(SearchWords("«на роутере» порт").words, ["на роутере", "порт"], "Russian quotes")
check(SearchWords("\"on the rou").words, ["on the rou"], "a quote still open")
check(SearchWords("it's 5\"").words, ["it's", "5\""], "marks inside words are words")
check(SearchWords("   ").isEmpty, true, "only spaces")

// The place to show.
func at(_ line: String, _ text: String) -> String? { SearchWords(line).best(in: text).map { text.distance(from: text.startIndex, to: $0.lowerBound).description + " " + text[$0] } }
check(at("port router", "The router. And a port router here."), "18 port router", "the phrase as typed goes first")
check(at("PORT", "Le Pört"), "3 Pört", "case and accents")
let far = "port " + String(repeating: "x ", count: 200) + "the port of the router"
check(at("router port", far), "409 port", "where the words stand together, not the first of them")
check(at("router nothing", "a router"), "2 router", "a word alone is still shown")
check(at("no such", "a router"), nil, "none")
let bold = "The Port on the router, port 8080"
check(SearchWords("router port").ranges(in: bold).map { String(bold[$0]) }, ["Port", "router", "port"], "all of them in bold")
check(SearchWords("route router").ranges(in: "a router").map { String("a router"[$0]) }, ["router"], "one inside another once")
// The phone's bold: a range of a string taken into an attributed one (ios/app/ChatList.swift, marked).
let marked = AttributedString(bold)
check(SearchWords("router port").ranges(in: bold).compactMap { Range($0, in: marked) }.map { String(marked.characters[$0]) }, ["Port", "router", "port"], "in an attributed string")

// The chat.
func m(_ role: Role, _ text: String, files: [String] = [], tool: ToolStep? = nil, thinking: Bool = false) -> Message {
    var x = Message(id: UUID(), role: role, text: text, attachments: files, quote: nil, date: Date())
    x.tool = tool
    x.kind = tool != nil ? .tool : thinking ? .thinking : nil
    return x
}
let chat = [
    m(.user, "Look at the contract", files: ["/Users/me/Desktop/Lease Berlin.pdf"]),
    m(.assistant, "The clause on heating is missing", thinking: true),
    m(.assistant, "", tool: ToolStep(id: "1", verb: "Read", detail: "Sources/Window.swift", symbol: "doc")),
    m(.assistant, "", tool: ToolStep(id: "2", verb: "Edited", detail: "Sources/Sidebar.swift", symbol: "pencil")),
    m(.assistant, "The port on the router is 8080."),
    m(.user, "And the heating?"),
]
func hit(_ q: String, title: String = "Home network", draft: String? = nil) -> ChatSearch.Hit? {
    ChatSearch.hit(SearchWords(q), title: title, draft: draft, messages: chat)
}
func where_(_ q: String) -> Int? { hit(q)?.message.flatMap { id in chat.firstIndex { $0.id == id } } }
check(where_("router port"), 4, "words in another order")
check(where_("router clause"), nil, "words in two messages do not find the chat")
check(where_("network port"), 4, "one in the title, one in a message")
check(hit("home network"), ChatSearch.Hit(), "only the title")
check(where_("heating"), 5, "what was said before what was thought")
check(where_("clause heating"), 1, "what was thought")
check(where_("berlin lease"), 0, "the name of a file sent")
check(hit("contract berlin")?.text, "Lease Berlin.pdf", "the text and its file together show the file")
check(where_("sidebar.swift"), 3, "a file the model changed")
check(hit("sidebar.swift")?.text, "Edited Sources/Sidebar.swift", "and what was done to it")
check(hit("edited") == nil, true, "the app's own word finds nothing")
check(hit("window.swift") == nil, true, "a file only read does not")
check(hit("milk", draft: "buy milk"), ChatSearch.Hit(message: nil, text: "buy milk"), "the unsent text")
check(hit("  ") == nil, true, "nothing typed finds nothing")
for q in ["router port", "router clause", "network port", "home network", "berlin lease", "edited", "nothing here"] {
    check(ChatSearch.found(SearchWords(q), title: "Home network", draft: nil, messages: chat[...]), hit(q) != nil, "found and hit agree: \(q)")
}

// The memo.
var memo = ChatSearch.Memo()
let id = UUID()
var growing = chat
@MainActor func ask(_ q: String, title: String = "Home network") -> Bool { memo.found(SearchWords(q), chat: id, title: title, draft: nil, messages: growing) }
check(ask("zebra"), false, "memo: not there")
growing[growing.count - 1].text += " A zeb"
check(ask("zebra"), false, "memo: half a word written")
growing[growing.count - 1].text += "ra."
check(ask("zebra"), true, "memo: the last message grew to hold it")
check(ask("lemur"), false, "memo: other words")
growing += [m(.assistant, "one"), m(.assistant, "a lemur"), m(.assistant, "three")]
check(ask("lemur"), true, "memo: several messages came at once")
growing = [m(.user, "new")]
check(ask("lemur"), false, "memo: the chat was emptied")
check(ask("lemur", title: "Lemur"), true, "memo: another title")

// What the list pays with a word in the field: 200 chats of 100 messages, 2 KB each, asked ten times a second.
let body = String(repeating: "A line of an answer with some words in it. ", count: 45)
let chats = (0..<200).map { _ in (UUID(), (0..<100).map { _ in m(.assistant, body) }) }
var big = ChatSearch.Memo()
let w = SearchWords("no such words")
@MainActor func pass() -> Double { let t = Date(); for (id, c) in chats { _ = big.found(w, chat: id, title: "", draft: nil, messages: c) }; return Date().timeIntervalSince(t) * 1000 }
let first = pass(), next = pass()
check(next < first / 10, true, "memo: asked again, \(Int(first)) ms became \(Int(next)) ms")
print("\(all - bad)/\(all)")
exit(bad == 0 ? 0 : 1)
