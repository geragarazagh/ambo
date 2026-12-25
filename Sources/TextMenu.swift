// The menu a right click on text opens: Apple's own, whole, with the app's items on top. Shared by copy between the
// author's Mac apps (Ambo, Merum, TTS, Shatun): a change here goes to all of them.
//
// Why AppKit's menu and not one made here: what people are used to in every other app (Look Up, Translate, the web
// search, Share, Speech, Services, Writing Tools) is made by AppKit for the text and the system at hand; most of it has no
// public action to put into a menu of one's own. So the full menu is asked for, and only what does nothing here is taken out.

import AppKit

@MainActor enum TextMenu {
    /// `own`: the app's items for this place, first. Cut, Copy, Paste and Select All come after them, each only when it
    /// applies (`selectAll` false: not offered). A read-only text loses the two submenus that only change text.
    static func menu(for t: NSTextView, own: [NSMenuItem] = [], copy: Bool = true, selectAll: Bool = true, canPaste: Bool, system: NSMenu?) -> NSMenu? {
        let m = system ?? NSMenu()
        let sel = t.selectedRange().length > 0
        let edits: Set<Selector> = [#selector(NSText.cut(_:)), #selector(NSText.copy(_:)), #selector(NSText.paste(_:)),
                                    #selector(NSTextView.pasteAsPlainText(_:)), #selector(NSText.selectAll(_:))]
        // Fonts and vertical text are for a document; the text here is plain.
        var out = [#selector(NSTextView.changeLayoutOrientation(_:)), #selector(NSFontManager.orderFrontFontPanel(_:))]
        if !t.isEditable { out += [#selector(NSText.checkSpelling(_:)), #selector(NSTextView.orderFrontSubstitutionsPanel(_:)), #selector(NSResponder.uppercaseWord(_:))] }
        for it in m.items where it.action.map(edits.contains) == true || it.submenu.map({ holds($0, out) }) == true { m.removeItem(it) }
        // With nothing selected there is nothing to look up, share or change the case of: only what the text itself takes stays.
        if !sel { for it in m.items where !(it.submenu.map { holds($0, [#selector(NSText.checkSpelling(_:)), #selector(NSTextView.orderFrontSubstitutionsPanel(_:))]) } ?? false) { m.removeItem(it) } }
        if t.isEditable, sel, let cases = m.items.first(where: { $0.submenu.map { holds($0, [#selector(NSResponder.uppercaseWord(_:))]) } == true })?.submenu,
           !holds(cases, [#selector(NSTextView.sentenceCase(_:))]) {
            let it = NSMenuItem(title: "Sentence Case", action: #selector(NSTextView.sentenceCase(_:)), keyEquivalent: "")
            it.target = t
            cases.addItem(it)
        }
        var first = own
        func add(_ title: String, _ action: Selector) {
            let it = NSMenuItem(title: title, action: action, keyEquivalent: "")
            it.target = t
            first.append(it)
        }
        if t.isEditable, sel { add("Cut", #selector(NSText.cut(_:))) }
        if copy, sel { add("Copy", #selector(NSText.copy(_:))) }
        if t.isEditable, canPaste { add("Paste", #selector(NSText.paste(_:))) }
        if selectAll, !t.string.isEmpty, t.selectedRange().length < (t.string as NSString).length { add("Select All", #selector(NSText.selectAll(_:))) }
        if !first.isEmpty, !m.items.isEmpty { m.insertItem(.separator(), at: 0) }
        for (i, it) in first.enumerated() { m.insertItem(it, at: i) }
        tidy(m)
        return m.items.isEmpty ? nil : m
    }

    /// The click AppKit is asked about: on the selection itself, wherever the pointer is. Asked about a point outside it,
    /// AppKit selects the word there, and the person's selection was gone. No selection: the click as it came.
    static func event(_ e: NSEvent, onSelectionOf t: NSTextView) -> NSEvent {
        let r = t.selectedRange()
        guard r.length > 0, let w = t.window, t.textLayoutManager == nil, let lm = t.layoutManager, let tc = t.textContainer else { return e }
        // Its first character in sight: one far away would have the text between laid out.
        let shown = lm.characterRange(forGlyphRange: lm.glyphRange(forBoundingRectWithoutAdditionalLayout: t.visibleRect.offsetBy(dx: -t.textContainerOrigin.x, dy: -t.textContainerOrigin.y), in: tc), actualGlyphRange: nil)
        let seen = NSIntersectionRange(r, shown)
        let at = NSRange(location: seen.length > 0 ? seen.location : r.location, length: 1)
        let box = lm.boundingRect(forGlyphRange: lm.glyphRange(forCharacterRange: at, actualCharacterRange: nil), in: tc)
        let p = NSPoint(x: box.midX + t.textContainerOrigin.x, y: box.midY + t.textContainerOrigin.y)
        return NSEvent.mouseEvent(with: .rightMouseDown, location: t.convert(p, to: nil), modifierFlags: [], timestamp: e.timestamp,
                                  windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) ?? e
    }

    private static func holds(_ m: NSMenu, _ actions: [Selector]) -> Bool { m.items.contains { $0.action.map(actions.contains) == true } }

    /// No separator first, last or doubled.
    private static func tidy(_ m: NSMenu) {
        var before = true
        for it in m.items {
            if it.isSeparatorItem, before { m.removeItem(it) } else if !it.isHidden { before = it.isSeparatorItem }
        }
        while let last = m.items.last, last.isSeparatorItem { m.removeItem(last) }
    }
}

extension NSTextView {
    /// Transformations ▸ Sentence Case, the one AppKit lacks: every sentence begins with a capital. The rest is left as it
    /// was written, names too; only a text all in capitals is made small first.
    @objc func sentenceCase(_ sender: Any?) { recase("Sentence Case", Self.sentences) }

    /// The chosen text in another case, one undo step. What is no letter but an object in the text (a quote in Ambo's field)
    /// stays: only the words between are put in anew. False: nothing chosen.
    @discardableResult func recase(_ name: String, _ change: (String) -> String) -> Bool {
        let r = selectedRange()
        guard isEditable, r.length > 0, let s = textStorage else { return false }
        let old = (s.string as NSString).substring(with: r), new = change(old)
        let was = old.components(separatedBy: "\u{FFFC}"), now = new.components(separatedBy: "\u{FFFC}")
        guard new != old, was.count == now.count, shouldChangeText(in: r, replacementString: new) else { return true }
        s.beginEditing()
        var end = NSMaxRange(r)
        for (a, b) in zip(was, now).reversed() {
            let n = (a as NSString).length
            if a != b { s.replaceCharacters(in: NSRange(location: end - n, length: n), with: b) }
            end -= n + 1
        }
        s.endEditing()
        didChangeText()
        undoManager?.setActionName(name)
        setSelectedRange(NSRange(location: r.location, length: (new as NSString).length))
        return true
    }

    nonisolated static func sentences(_ t: String) -> String {
        let small = t.lowercased()
        let shouted = t != small && t == t.uppercased() && small.count == t.count && t.filter(\.isLetter).count > 1
        var out = Array(shouted ? small : t)
        // By hand and not by the system's sentences: those do not end at a line, and a list is lines.
        var begins = true
        for i in out.indices {
            let c = out[i]
            if c.isNewline { begins = true; continue }
            if c.isLetter || c.isNumber {
                if begins, c.isLetter { let u = String(c).uppercased(); if u.count == 1 { out[i] = Character(u) } }
                begins = false
            } else if ".!?…".contains(c) {
                // «3.5», «file.txt»: a full stop with no space after it ends nothing.
                let next = i + 1 < out.count ? out[i + 1] : " "
                if next.isWhitespace || "»”\"')".contains(next) { begins = true }
            }
        }
        return String(out)
    }
}
