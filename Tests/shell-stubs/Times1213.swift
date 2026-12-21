// AMBO_SELFTEST=times1213: the times on the messages (MessageTimes, MarkdownBlocks.swift):
// the user's send time inside the user's bubble at its bottom right, the answer's time after «Worked for», no Show Times;
// and the controls under an answer (Copy as its glyph, Share) as bright as the «Worked for» text, light and dark.
// Makes its own chat; run on a scratch AMBO_DATA_DIR, offscreen. TIMES1213=shots pauses on each look with «STEP» lines
// for a screen shot on a test machine.
import AppKit

#if STUB_TRANSCRIPT
@MainActor enum Times1213 { static func run() async { SelfTest.log("times1213 needs the real transcript") } }
#else
@MainActor enum Times1213 {
    private static var pass = 0, fail = 0
    private static func check(_ ok: Bool, _ what: String) {
        if ok { pass += 1 } else { fail += 1 }
        SelfTest.log((ok ? "ok   " : "FAIL ") + what)
    }
    private static func pause(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
    private static let shots = ProcessInfo.processInfo.environment["TIMES1213"] == "shots"

    static func run() async {
        await pause(1)
        guard let m = (NSApp.delegate as? AppDelegate)?.main, let w = m.window else { SelfTest.log("FAIL no window"); return }
        let model = Catalog.model(Catalog.defaultModel) ?? Catalog.models[0]
        let c = Store.shared.newDraft(model: model, effort: Catalog.defaultEffort)
        let cal = Calendar.current
        let t0 = cal.date(bySettingHour: 9, minute: 41, second: 0, of: Date()) ?? Date()
        func msg(_ role: Role, _ text: String, _ at: Date, kind: MessageKind? = nil, worked: Double? = nil) -> Message {
            Message(id: UUID(), role: role, text: text, attachments: [], quote: nil, date: at, kind: kind, worked: worked)
        }
        let short = "Почему роутер перезагрузился ночью?"
        // Long enough to wrap: its last line decides whether the time shares it or takes its own.
        let long = "А почему не включился ИБП? Он же стоит ровно для этого, и вечером, когда я ложился, индикатор горел зелёным, "
            + "а утром экран был тёмный и вентилятор не крутился"
        Store.shared.update(c.id) {
            $0.title = "Время у сообщений"
            $0.messages = [
                msg(.user, short, t0),
                msg(.assistant, "Смотрю журнал роутера.", t0.addingTimeInterval(4), kind: .thinking),
                msg(.assistant, "Ночью в 03:12 пропало питание: в журнале «kernel: power loss», после него загрузка с нуля.", t0.addingTimeInterval(40), worked: 95),
                msg(.user, long, t0.addingTimeInterval(3 * 3600 + 7 * 60)),
                msg(.assistant, "ИБП был на батарее с вечера: заряд кончился в 03:11, за минуту до роутера.", t0.addingTimeInterval(3 * 3600 + 8 * 60), worked: 31),
            ]
            $0.updated = t0.addingTimeInterval(3 * 3600 + 8 * 60)
        }
        m.show(c.id); m.sidebar.select(c.id)
        w.displayIfNeeded()
        await pause(1)
        let t = m.pane.transcript
        let tv = t.debugTextView
        guard let storage = tv.textStorage, let tlm = tv.textLayoutManager else { SelfTest.log("FAIL no text"); return }
        let text0 = storage.string as NSString

        // The controls under each answer: Copy as its glyph, then Share.
        check(t.debugTurnControls == ["CopyIcon", "Share", "CopyIcon", "Share"], "under each answer: Copy (glyph) and Share \(t.debugTurnControls)")

        // Where a range stands in the text view (the union of its segments) and its line boxes.
        func rects(_ r: NSRange) -> [CGRect] {
            guard let a = tlm.location(tlm.documentRange.location, offsetBy: r.location),
                  let b = tlm.location(a, offsetBy: r.length), let range = NSTextRange(location: a, end: b) else { return [] }
            tlm.ensureLayout(for: range)
            var out: [CGRect] = []
            tlm.enumerateTextSegments(in: range, type: .standard, options: []) { _, frame, _, _ in out.append(frame); return true }
            let o = tv.textContainerOrigin
            return out.map { $0.offsetBy(dx: o.x, dy: o.y) }
        }
        let column = tv.textContainer?.size.width ?? 0
        let padH = TranscriptMetrics.bubblePadH * (t.debugScale)
        let rightEdge = tv.textContainerOrigin.x + column - padH

        // A third message of the user's whose one line fills the pill but for less than the time's room: the time must take
        // a line of its own (Telegram's way), not squeeze in or run past the pill.
        let body = storage.attribute(.font, at: text0.range(of: short).location, effectiveRange: nil) as? NSFont ?? .systemFont(ofSize: 15)
        let maxText = column * TranscriptMetrics.bubbleMaxFraction - 2 * padH
        let timeRoom = (" " as NSString).size(withAttributes: [.font: body, .kern: body.pointSize * 0.5]).width
            + (MessageTimes.text(t0) as NSString).size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: (body.pointSize * 0.87 * 2).rounded() / 2, weight: .regular)]).width
        var full = "Да"
        for word in Array(repeating: ["и", "ещё", "раз", "проверь", "ночную", "сборку"], count: 40).joined() {
            let next = full + " " + word
            if (next as NSString).size(withAttributes: [.font: body]).width > maxText - timeRoom / 3 { break }
            full = next
        }
        let fullAt = t0.addingTimeInterval(4 * 3600)
        // The same turns again with it at the end, as a chat of its own (a chat shown again is not re-read).
        let c2 = Store.shared.newDraft(model: model, effort: Catalog.defaultEffort)
        let turns = Store.shared.chat(c.id)?.messages ?? []
        Store.shared.update(c2.id) {
            $0.title = "Время у сообщений 2"
            $0.messages = turns + [msg(.user, full, fullAt)]
            $0.updated = fullAt
        }
        m.show(c2.id); m.sidebar.select(c2.id)
        w.displayIfNeeded()
        await pause(1)
        let text = storage.string as NSString

        // The user's send time inside each pill, at its right end, clear of the user's words; Copy of the message leaves it out.
        var ownLine = false
        for (words, at) in [(short, t0), (long, t0.addingTimeInterval(3 * 3600 + 7 * 60)), (full, fullAt)] {
            let time = MessageTimes.text(at)
            let mr = text.range(of: words)
            guard mr.location != NSNotFound else { check(false, "his message «\(words.prefix(20))…» in the text"); continue }
            let tr = text.range(of: time, options: [], range: NSRange(location: NSMaxRange(mr), length: text.length - NSMaxRange(mr)))
            guard tr.location != NSNotFound else { check(false, "its time \(time) after it"); continue }
            let between = text.substring(with: NSRange(location: NSMaxRange(mr), length: tr.location - NSMaxRange(mr)))
            check(between == " \t\u{2060}", "\(time) follows his last word in the same paragraph (\(between.unicodeScalars.map { String($0.value, radix: 16) }))")
            let info = storage.attribute(.amboBlock, at: tr.location, effectiveRange: nil) as? BlockInfo
            check(info?.kind == .userBubble && info?.closesBubble == true, "\(time) inside the pill's last paragraph")
            let timeRect = rects(tr).reduce(CGRect.null) { $0.union($1) }
            let wordRects = rects(mr)
            check(abs(timeRect.maxX - rightEdge) <= 2, "\(time) ends at the pill's right edge (\(Int(timeRect.maxX)) vs \(Int(rightEdge)))")
            check(!wordRects.contains { $0.insetBy(dx: 1, dy: 1).intersects(timeRect) }, "\(time) clear of his words")
            let lastLine = wordRects.max { $0.minY < $1.minY } ?? .null
            let sameLine = abs(lastLine.midY - timeRect.midY) < lastLine.height / 2
            if words == full { ownLine = !sameLine }
            check(sameLine ? timeRect.minX - lastLine.maxX >= 8 : timeRect.minY >= lastLine.maxY - 1,
                  "\(time) on his last line with room before it, or on a line of its own (\(sameLine ? "same line" : "own line"))")
            if let msgRange = t.debugMessageRange(containing: mr.location) {
                check(t.plainText(in: [msgRange]).trimmingCharacters(in: .whitespacesAndNewlines) == words, "Copy of his message leaves the time out")
            } else { check(false, "his message's range") }
        }

        check(ownLine, "a full last line sends the time to a line of its own")

        // The answer's time packed after «Worked for» (the user's send plus the turn's length).
        let worked = [MessageTimes.worked("Worked for 1m 35s", end: t0.addingTimeInterval(95)),
                      // Never before its last piece began: that piece came at +3h 8m, past send + 31 s.
                      MessageTimes.worked("Worked for 31s", end: t0.addingTimeInterval(3 * 3600 + 8 * 60))]
        for line in worked {
            let head = String(line.prefix { $0 != "·" })
            let at = text.range(of: head)
            let shown = at.location == NSNotFound ? "none" : text.substring(with: NSRange(location: at.location, length: min(40, text.length - at.location)))
            check(text.range(of: line).location != NSNotFound, "«\(line)» (shown: «\(shown)»)")
        }
        check(!(storage.string.contains("Read ")), "no «Read» anywhere")

        // No Show Times left: the conversation menu is Messages' Quote / Copy / Select All only; no `ambo-cli times`.
        let left = tv.textContainerOrigin.x
        let menu = ((tv as? TranscriptTextView)?.debugMenu(at: NSPoint(x: left + 40, y: 120)).titles ?? [])
        check(!menu.contains { $0.hasSuffix("Times") }, "no Show / Hide Times in the menu: \(menu)")
        check(CLICall.parse(["times"]) == nil && CLICall.parse(["times", "on"]) == nil, "no ambo-cli times")

        // Copy and Share as bright as the «Worked for» text beside them, light and dark: the brightest (dark) or darkest
        // (light) pixel of each, drawn by the text view itself.
        for name in [NSAppearance.Name.darkAqua, .aqua] {
            w.appearance = NSAppearance(named: name)
            tv.needsDisplay = true
            w.displayIfNeeded()
            await pause(0.4)
            let lr = text.range(of: worked[0])
            let line = rects(lr).reduce(CGRect.null) { $0.union($1) }
            let words = rects(NSRange(location: lr.location, length: ("Worked for 1m 35s" as NSString).length)).reduce(CGRect.null) { $0.union($1) }
            let band = CGRect(x: words.minX, y: line.minY - 2, width: column, height: line.height + 4).integral
            // Drawn from the window's root, so the scroll view's background is under the text as on screen.
            guard let root = w.contentView?.superview ?? w.contentView else { continue }
            let at = tv.convert(band, to: root)
            guard let rep = root.bitmapImageRepForCachingDisplay(in: at) else { check(false, "a picture of the line"); continue }
            root.cacheDisplay(in: at, to: rep)
            let dark = name == .darkAqua
            let bg = rep.colorAt(x: rep.pixelsWide - 2, y: 1)?.usingColorSpace(.sRGB)?.redComponent ?? 0
            func extreme(_ x0: CGFloat, _ x1: CGFloat) -> CGFloat {
                let sx = CGFloat(rep.pixelsWide) / band.width
                var best: CGFloat = dark ? 0 : 1
                for x in Int((x0 - band.minX) * sx)..<min(rep.pixelsWide, Int((x1 - band.minX) * sx)) {
                    for y in 0..<rep.pixelsHigh {
                        guard let v = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)?.redComponent else { continue }
                        best = dark ? max(best, v) : min(best, v)
                    }
                }
                return abs(best - bg)
            }
            let wordsInk = extreme(words.minX, words.maxX)
            let iconsInk = extreme(line.maxX + 2, band.maxX)
            check(abs(iconsInk - wordsInk) <= 0.06,
                  "\(dark ? "dark" : "light"): Copy and Share ink \(String(format: "%.2f", iconsInk)) as the text's \(String(format: "%.2f", wordsInk))")
            if shots { SelfTest.log("STEP \(dark ? "dark" : "light") window=\(w.windowNumber)"); await pause(6) }
        }
        w.appearance = nil
        SelfTest.log("times1213: \(pass)/\(pass + fail)")
    }
}
#endif
