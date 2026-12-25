// The menu a right click on text opens: Apple's own, whole, with the app's items on top. Shared by copy between the
// author's Mac apps (Ambo, Merum, TTS, Shatun, Earbook): a change here goes to all of them.
//
// Why AppKit's menu and not one made here: what people are used to in every other app (Look Up, Translate, the web
// search, Share, Speech, Services, Writing Tools) is made by AppKit for the text and the system at hand; most of it has no
// public action to put into a menu of one's own. So the full menu is asked for, and only what does nothing here is taken out.

import AppKit

@MainActor enum TextMenu {
    /// AppKit reads and lays out all of a selection for its items, and nobody looks up or translates a book: over more
    /// characters than this the menu is the app's own items alone.
    static let most = 10_000
    static func big(_ ranges: [NSValue]) -> Bool { ranges.reduce(0) { $0 + $1.rangeValue.length } > most }

    /// `own`: the app's items for this place, first. Cut, Copy, Paste and Select All come after them, each only when it
    /// applies (`edits` false: the app has put its own among `own`). A read-only text loses the submenus that only change text.
    /// `system`: super.menu(for:) of the view, asked with the event given to it.
    static func menu(for t: NSTextView, _ event: NSEvent, own: [NSMenuItem] = [], edits ours: Bool = true, canPaste: Bool, system: (NSEvent) -> NSMenu?) -> NSMenu? {
        let big = big(t.selectedRanges), asked = big ? nil : system(self.event(event, onSelectionOf: t))
        let m = asked ?? NSMenu()
        if asked == nil {
            m.allowsContextMenuPlugIns = false
            if #available(macOS 15.2, *) { m.automaticallyInsertsWritingToolsItems = false }
        }
        // AppKit may hand over the menu of the last time, with what was put in then.
        for it in m.items where added.contains(it) { m.removeItem(it) }
        let sel = t.selectedRange().length > 0
        let edits: Set<Selector> = [#selector(NSText.cut(_:)), #selector(NSText.copy(_:)), #selector(NSText.paste(_:)),
                                    #selector(NSTextView.pasteAsPlainText(_:)), #selector(NSText.selectAll(_:))]
        // Fonts and vertical text are for a document; the text here is plain.
        var out = [#selector(NSTextView.changeLayoutOrientation(_:)), #selector(NSFontManager.orderFrontFontPanel(_:))]
        if !t.isEditable { out += [#selector(NSText.checkSpelling(_:)), #selector(NSTextView.orderFrontSubstitutionsPanel(_:)), #selector(NSResponder.uppercaseWord(_:))] }
        for it in m.items where it.action.map(edits.contains) == true || it.submenu.map({ holds($0, out) }) == true { m.removeItem(it) }
        // With nothing selected there is nothing to look up, share or change the case of: only what the text itself takes stays.
        let whole = [#selector(NSText.checkSpelling(_:)), #selector(NSTextView.orderFrontSubstitutionsPanel(_:)), #selector(NSTextView.startSpeaking(_:))]
        if !sel { for it in m.items where it.submenu.map({ holds($0, whole) }) != true { m.removeItem(it) } }
        // Links and detected dates are formatting too: nothing here shows them.
        let links = [#selector(NSTextView.toggleAutomaticLinkDetection(_:)), #selector(NSTextView.toggleAutomaticDataDetection(_:))]
        for s in m.items.compactMap(\.submenu) { for it in s.items where it.action.map(links.contains) == true || added.contains(it) { s.removeItem(it) } }
        if t.isEditable, sel, let cases = m.items.first(where: { $0.submenu.map { holds($0, [#selector(NSResponder.uppercaseWord(_:))]) } == true })?.submenu {
            cases.addItem(item("Sentence Case", #selector(NSTextView.sentenceCase(_:)), t))
        }
        var first = own
        if ours, t.isEditable, sel { first.append(item("Cut", #selector(NSText.cut(_:)), t)) }
        if ours, sel { first.append(item("Copy", #selector(NSText.copy(_:)), t)) }
        if ours, t.isEditable, canPaste { first.append(item("Paste", #selector(NSText.paste(_:)), t)) }
        // The storage's length: `string` copies the text, which may be millions of characters.
        if ours, let n = t.textStorage?.length, t.selectedRange().length < n { first.append(item("Select All", #selector(NSText.selectAll(_:)), t)) }
        if !first.isEmpty, !m.items.isEmpty { first.append(.separator()) }
        for (i, it) in first.enumerated() { added.add(it); m.insertItem(it, at: i) }
        tidy(m)
        return m.items.isEmpty ? nil : m
    }

    /// Everything put into AppKit's menus, to be taken out when one comes back.
    private static let added = NSHashTable<NSMenuItem>.weakObjects()

    private static func item(_ title: String, _ action: Selector, _ t: NSTextView) -> NSMenuItem {
        let it = NSMenuItem(title: title, action: action, keyEquivalent: "")
        it.target = t
        added.add(it)
        return it
    }

    /// The click AppKit is asked about: on the selection itself, wherever the pointer is. Asked about a point outside it,
    /// AppKit selects the word there, and the person's selection was gone. No selection, or one scrolled out of sight: the
    /// click as it came, so the word under the pointer, as everywhere on a Mac.
    private static func event(_ e: NSEvent, onSelectionOf t: NSTextView) -> NSEvent {
        let ranges = t.selectedRanges.map(\.rangeValue).filter { $0.length > 0 }
        guard let r = ranges.first, let last = ranges.last, let w = t.window else { return e }
        let sight = t.visibleRect
        // Its first character, its last, or the one in the middle of what is seen of it; the first of them that stands in sight.
        let middle = t.characterIndexForInsertion(at: NSPoint(x: sight.midX, y: sight.midY))
        var box = NSRect.zero
        for at in [r.location, NSMaxRange(last) - 1, last.location, min(max(middle, r.location), NSMaxRange(r) - 1)] {
            // Both kinds of text layout answer this one; asked for its layout manager, a TextKit 2 view falls back to TextKit 1.
            let b = t.firstRect(forCharacterRange: NSRange(location: at, length: 1), actualRange: nil)
            let p = t.convert(w.convertPoint(fromScreen: NSPoint(x: b.midX, y: b.midY)), from: nil)
            if b.height > 0, sight.contains(p) { box = b; break }
        }
        guard box.height > 0 else { return e }
        return NSEvent.mouseEvent(with: .rightMouseDown, location: w.convertPoint(fromScreen: NSPoint(x: box.midX, y: box.midY)), modifierFlags: [],
                                  timestamp: e.timestamp, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) ?? e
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

/// A text the person writes in. AppKit forgets the switches of Spelling and Grammar and of Substitutions with the view: here
/// each one turned by hand is kept, for the next launch and for every such text open now.
class WritingTextView: NSTextView {
    /// Which switches; an app that keeps some of them itself leaves those out.
    class var kept: [String] {
        ["continuousSpellCheckingEnabled", "grammarCheckingEnabled", "automaticSpellingCorrectionEnabled", "automaticQuoteSubstitutionEnabled",
         "automaticDashSubstitutionEnabled", "automaticTextReplacementEnabled", "smartInsertDeleteEnabled"]
    }
    private static let open = NSHashTable<WritingTextView>.weakObjects()

    /// Called when the view is made, after the app's own defaults are set.
    func takeSwitches() {
        Self.open.add(self)
        for k in Self.kept { if let v = UserDefaults.standard.object(forKey: "text.\(k)") as? Bool { setValue(v, forKey: k) } }
    }
    private func keep(_ k: String) {
        guard Self.kept.contains(k), Self.open.contains(self), let v = value(forKey: k) as? Bool else { return }
        UserDefaults.standard.set(v, forKey: "text.\(k)")
        for t in Self.open.allObjects where t !== self { t.setValue(v, forKey: k) }
    }
    override func toggleContinuousSpellChecking(_ s: Any?) { super.toggleContinuousSpellChecking(s); keep("continuousSpellCheckingEnabled") }
    override func toggleGrammarChecking(_ s: Any?) { super.toggleGrammarChecking(s); keep("grammarCheckingEnabled") }
    override func toggleAutomaticSpellingCorrection(_ s: Any?) { super.toggleAutomaticSpellingCorrection(s); keep("automaticSpellingCorrectionEnabled") }
    override func toggleAutomaticQuoteSubstitution(_ s: Any?) { super.toggleAutomaticQuoteSubstitution(s); keep("automaticQuoteSubstitutionEnabled") }
    override func toggleAutomaticDashSubstitution(_ s: Any?) { super.toggleAutomaticDashSubstitution(s); keep("automaticDashSubstitutionEnabled") }
    override func toggleAutomaticTextReplacement(_ s: Any?) { super.toggleAutomaticTextReplacement(s); keep("automaticTextReplacementEnabled") }
    override func toggleSmartInsertDelete(_ s: Any?) { super.toggleSmartInsertDelete(s); keep("smartInsertDeleteEnabled") }
}

extension NSTextView {
    /// Transformations ▸ Sentence Case, the one AppKit lacks: every sentence begins with a capital. The rest is left as it
    /// was written, names too; only a text all in capitals is made small first.
    @objc func sentenceCase(_ sender: Any?) { recase("Sentence Case", Self.sentences) }

    /// The chosen text in another case, one undo step. What is no letter but an object in the text (a quote in Ambo's field)
    /// stays: only the words between are put in anew. False: nothing chosen.
    @discardableResult func recase(_ name: String, _ change: (String) -> String) -> Bool {
        let ranges = selectedRanges.map(\.rangeValue).filter { $0.length > 0 }.sorted { $0.location < $1.location }
        guard isEditable, !ranges.isEmpty, let s = textStorage else { return false }
        let all = s.string as NSString   // once: it copies the text
        let old = ranges.map { all.substring(with: $0) }, new = old.map(change)
        let cut = "\u{FFFC}"
        guard new != old, zip(old, new).allSatisfy({ $0.components(separatedBy: cut).count == $1.components(separatedBy: cut).count }),
              shouldChangeText(inRanges: ranges.map { NSValue(range: $0) }, replacementStrings: new) else { return true }
        s.beginEditing()
        for (r, (o, n)) in zip(ranges, zip(old, new)).reversed() {
            var end = NSMaxRange(r)
            for (a, b) in zip(o.components(separatedBy: cut), n.components(separatedBy: cut)).reversed() {
                let l = (a as NSString).length
                if a != b { s.replaceCharacters(in: NSRange(location: end - l, length: l), with: b) }
                end -= l + 1
            }
        }
        s.endEditing()
        didChangeText()
        undoManager?.setActionName(name)
        var moved = 0
        selectedRanges = zip(ranges, new).map { r, n in
            let l = (n as NSString).length, at = r.location + moved
            moved += l - r.length
            return NSValue(range: NSRange(location: at, length: l))
        }
        return true
    }

    /// By hand and not by the system's sentences: those do not end at a line, and a list is lines. Over UTF-16 units, one pass: a note
    /// may be ten million characters long.
    nonisolated static func sentences(_ t: String) -> String {
        var u = Array(t.utf16)
        // All in capitals, two of them at least and no small letter: made small first, whatever the words are.
        var small = false, capitals = 0
        for s in t.unicodeScalars { if s.properties.isLowercase { small = true; break }; if s.properties.isUppercase { capitals += 1 } }
        if !small, capitals > 1 { u = Array(t.lowercased().utf16) }
        func scalar(_ i: Int) -> Unicode.Scalar? { u.indices.contains(i) ? Unicode.Scalar(u[i]) : nil }
        func letter(_ i: Int) -> Bool { scalar(i)?.properties.isAlphabetic == true }
        let closing = Set("»”’\"')]".utf16), ends = Set(".!?…".utf16), lines: Set<UInt16> = [0x0A, 0x0D, 0x0B, 0x0C, 0x85, 0x2028, 0x2029]
        var begins = true
        for i in u.indices {
            let c = u[i]
            if lines.contains(c) { begins = true; continue }
            if ends.contains(c) {
                // «3.5», «file.txt»: a full stop with no space after it ends nothing; nor does one after a single letter («т. е.», «e.g.», «А. С. Пушкин»).
                if c == 0x2E, letter(i - 1), !letter(i - 2) { continue }
                if i + 1 == u.count || closing.contains(u[i + 1]) || scalar(i + 1)?.properties.isWhitespace == true { begins = true }
                continue
            }
            guard begins, let s = scalar(i) else { continue }
            if s.properties.isAlphabetic {
                begins = false
                // iPhone, macOS: a word with a capital inside is a name written so.
                var j = i + 1, name = false
                while letter(j) { if scalar(j)?.properties.isUppercase == true { name = true; break }; j += 1 }
                let up = Array(s.properties.uppercaseMapping.utf16)
                if !name, up.count == 1 { u[i] = up[0] }
            } else if s.properties.numericType != nil { begins = false }
        }
        return String(decoding: u, as: UTF16.self)
    }
}
