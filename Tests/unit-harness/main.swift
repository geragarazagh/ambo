import Foundation
var bad = 0
func ck(_ ok: Bool, _ n: String) { print(ok ? "ok  " : "FAIL", n); if !ok { bad += 1 } }
do {
    let g = MarkdownBlocks.groups("See [Docs][1] here.\n\nOther.\n\n```\na [1]\n```\n\n[1]: https://example.com/a \"T\"")
    ck(g[0].hasSuffix("[1]: https://example.com/a \"T\"") && g[1] == "Other." && !g[2].contains("https"), "a reference link's address goes with its paragraph, not into code")
    ck((try? AttributedString(markdown: g[0]))?.runs.contains { $0.link?.host == "example.com" } == true, "and the paragraph parses it as a link")
    ck(MarkdownBlocks.definitions("1. ```sh\n   ls\n   ```\n\n[1]: https://example.com").count == 1
       && MarkdownBlocks.definitions("```\n[1]: https://example.com\n```").isEmpty, "an address after code in a list item counts, one inside code does not")
    ck(MarkdownBlocks.definitions("a [^1]: note\n[^1]: note").isEmpty && MarkdownBlocks.definitions("[x]: two words here").isEmpty, "a footnote or a sentence is no address")
}
func dec(_ s: String) -> [String: Any]? { JSONLine.decode(Data(s.utf8)) }
ck(dec(#"{"a":"x\ud83d"}"#)?["a"] as? String == "x\u{FFFD}", "lone high half")
ck(dec(#"{"a":"\ude00y"}"#)?["a"] as? String == "\u{FFFD}y", "lone low half")
ck(dec(#"{"a":"\ud83d\ude00 \ud83d"}"#)?["a"] as? String == "😀 \u{FFFD}", "a whole pair stays")
ck(dec(#"{"a":"\\ud83d"}"#)?["a"] as? String == #"\ud83d"#, "an escaped backslash is text")
ck(dec("{bad") == nil, "broken stays broken")
let a = MarkdownBlocks.groups("1. ```bash\n   ls\n\n   pwd\n   ```\n\nAfter it.\n\n```\nx\n\ny\n```\n\nEnd.")
ck(a.last == "End." && a.contains("After it.") && a.contains("```\nx\n\ny\n```"), "fence on an item's line: \(a.count) groups")
let b = MarkdownBlocks.groups("```markdown\n- item\n    ```\n    code\n    ```\n\nstill inside\n```\n\nAfter.")
ck(b.count == 2 && b.last == "After.", "a deep fence inside a block does not close it: \(b.count)")
ck(MarkdownBlocks.stableStreamingPrefix(of: "`code` opens it") == "`code` opens it" && MarkdownBlocks.stableStreamingPrefix(of: "``").isEmpty, "inline code shows at once")
for (i, o) in [("/x/a.swift#L42", "/x/a.swift"), ("/x/a.swift#L42-L58", "/x/a.swift"), ("/x/a.swift:42-58", "/x/a.swift"), ("/x/a.swift:4:2", "/x/a.swift"), ("/x/a.swift", "/x/a.swift")] { ck(TranscriptPaths.file(i) == o, i) }
exit(bad == 0 ? 0 : 1)
