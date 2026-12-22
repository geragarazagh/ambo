// Checks of AskedQuestion: each a shape real answers end in, English and Russian.
import Foundation

nonisolated(unsafe) var bad = 0, all = 0
@MainActor func check(_ got: String?, _ want: String?, _ what: String) {
    all += 1
    if got == want { print("ok   \(what)") } else { bad += 1; print("FAIL \(what)\n     got  \(got ?? "nil")\n     want \(want ?? "nil")") }
}
let q = { (s: String) in AskedQuestion.text(in: s) }

check(q("I read all the files and moved them.\n\nShould I delete the old folder now?"), "Should I delete the old folder now?", "the last paragraph")
check(q("Everything builds. The tests pass. Should I push it to the server today?"), "Should I push it to the server today?", "the last sentence of a line")
check(q("Перенёс всё. Старую папку удалить или оставить как есть?"), "Старую папку удалить или оставить как есть?", "Russian")
check(q("I will delete the branch and its files.\n\nOK?"), "I will delete the branch and its files. OK?", "a short one takes the line above")
check(q("Done. I will remove the old folder. Shall I?"), "I will remove the old folder. Shall I?", "a short one takes the sentence before it")
check(q("Two ways.\n\nWhich one do you prefer for the site?\n\n1. Static pages\n2. A small server"), "Which one do you prefer for the site?", "choices under the question")
check(q("Which one do you prefer for the site?\n\n- **A.** Static\n- **B.** Server\n\nI would take the first."), "Which one do you prefer for the site?", "choices and one line of advice")
check(q("Which one do you prefer for the site?\n\n**A.** Static\n**B)** Server"), "Which one do you prefer for the site?", "choices in bold, not a list")
check(q("Fixed.\n\nWhat changed?\n\n- The cache is new\n- The token lives longer"), nil, "a question answered by its own list")
check(q("Before I start:\n\n1. What color is the logo?\n2. Which size do you need?\n3. By when?"), "What color is the logo? Which size do you need? By when?", "numbered questions in a row")
check(q("Is it `config.json?raw=1` or the v1.2 file. **Which should I keep?**"), "Which should I keep?", "bold, and marks inside names")
check(q("Do you want it on the left? Or on the right side?"), "Do you want it on the left? Or on the right side?", "two questions in a row")
check(q("Should I also update the README (it still names the old path?)"), "Should I also update the README (it still names the old path?)", "the mark inside a bracket")

check(q("All done. Nothing needs you."), nil, "no question")
check(q("Why did it fail? The cache was old.\n\nI cleared it. It works now."), nil, "asked and answered by itself")
check(q("What do you think about it?\n\nFirst paragraph after.\n\nSecond paragraph after."), nil, "two paragraphs after it")
check(q("Fixed.\n\n```\nlet a = b ? c : d // ok?\n```"), nil, "a mark in code")
check(q("Fixed it.\n\n> Can you fix it?"), nil, "the person's own words quoted")
check(q("## What next?"), nil, "a heading")
check(q("| Ready? |\n|---|\n| yes |"), nil, "a table")
check(q(""), nil, "an empty answer")
check(q("See https://example.com/?a=1"), nil, "an address")

let long = String(repeating: "A line of the report that says something.\n", count: 400)
check(q(long + "\nShould I send the report to the client?"), "Should I send the report to the client?", "after a long answer")
check(q("```\n" + long + "echo done?\n```\n\nShall I run this script on the server?"), "Shall I run this script on the server?", "the cut falls inside code")
check(q("```\n" + long + "echo done?\n"), nil, "code still open at the end")
let json = "{" + String(repeating: "\"some_long_name_here\": \"va_lue\", ", count: 8_000) + "}"
let t0 = Date()
let end = q(json + ". Is this the right file?")
check(end, "Is this the right file?", "after a line of 260 KB")
let took = Date().timeIntervalSince(t0)
all += 1
if took < 0.5 { print("ok   it took \(Int(took * 1000)) ms") } else { bad += 1; print("FAIL it took \(took) s") }
check(q("Should I " + String(repeating: "really ", count: 80) + "do it?").map { String($0.count <= 301) + String($0.hasSuffix("do it?")) }, "truetrue", "a question of 600 characters gives its end")
print("\(all - bad)/\(all)")
exit(bad == 0 ? 0 : 1)
