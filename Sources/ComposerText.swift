// The composer's text: plain text and quote tokens, Return sends and Shift-Return (or Option-Return) makes a new line,
// or, with Settings ▸ Chats ▸ Send with ⌘Return, ⌘Return sends and Return makes a new line (SendKey); Esc stops
// a working model. A paste or a drop of files, of an image without a file (a screenshot in the clipboard) or of text
// longer than 4 321 characters becomes attachment chips, never a flood of text or base64 (interview-spec.md, 4 and 7).
// Each «Quote» from the transcript puts a token at the caret, so several quotes sit where the user answers them; sending, and
// copying a token, turn each into a Markdown block quote in place. Pasted text never becomes a token.
import AppKit

private enum Text {
    static let pastedImage = "Pasted Image"
    static let pastedText = "Pasted Text"
    static let pastedPDF = "Pasted PDF"
    static let quote = "Quote"
    static let unsaved = "The file could not be attached."
    static let unsavedNote = "Ambo could not save it on this Mac."
}

/// Which Return sends (Settings ▸ Chats ▸ Send with; `ambo-cli send-with`). Return is the default for everyone, as in
/// Telegram and Messages; ⌘Return for whoever writes long messages with many lines.
enum SendKey: String, CaseIterable, Sendable {
    case returnKey = "return"
    case commandReturn = "command-return"

    // nosemgrep (the name of a settings key, not a secret)
    static let defaultsKey = "sendWith"

    static var current: SendKey {
        get { UserDefaults.standard.string(forKey: defaultsKey).flatMap(SendKey.init(rawValue:)) ?? .returnKey }
        // nosemgrep (a setting of the app, not sensitive data)
        set { UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey) }
    }

    /// Whether a Return pressed with these modifiers sends; otherwise it makes a new line.
    func sends(_ mods: NSEvent.ModifierFlags) -> Bool {
        switch self {
        case .returnKey: return !mods.contains(.shift) && !mods.contains(.option)
        case .commandReturn: return mods.contains(.command)
        }
    }
}

final class ComposerTextView: WritingTextView {
    var placeholder = ""
    var onReturn: (() -> Void)?
    var onEscape: (() -> Void)?
    var onFiles: (([String]) -> Void)?
    /// The «/» list's keys (SlashMenu.swift): asked first for every text command; true when it took the key.
    var onSlashKey: ((Selector) -> Bool)?
    /// A taken command's argument hint, drawn as a placeholder after its «/name » while the text is just that.
    var argHint: (text: String, hint: String)? { didSet { needsDisplay = true } }

    static func make() -> ComposerTextView {
        let t = ComposerTextView(usingTextLayoutManager: false)
        t.isRichText = false
        t.importsGraphics = false
        t.allowsUndo = true
        t.usesFindBar = false
        t.drawsBackground = false
        t.font = .systemFont(ofSize: Composer.baseTextSize)
        t.textColor = .labelColor
        t.textContainerInset = NSSize(width: 0, height: 4)
        t.textContainer?.lineFragmentPadding = 0
        t.isVerticallyResizable = true
        t.isHorizontallyResizable = false
        t.autoresizingMask = [.width]
        t.textContainer?.widthTracksTextView = true
        t.allowedWritingToolsResultOptions = .plainText
        TextMenu.strip(t)
        t.takeSwitches()
        return t
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard !hasMarkedText() else { return }
        let a: [NSAttributedString.Key: Any] = [.font: font ?? NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.placeholderTextColor]
        if string.isEmpty {
            placeholder.draw(at: NSPoint(x: textContainerOrigin.x, y: textContainerOrigin.y), withAttributes: a)
        } else if let h = argHint, string == h.text, let lm = layoutManager, let tc = textContainer {
            // After the text's last glyph, on its line (a taken «/name » is one line).
            let end = lm.boundingRect(forGlyphRange: NSRange(location: max(0, lm.numberOfGlyphs - 1), length: 1), in: tc)
            h.hint.draw(at: NSPoint(x: textContainerOrigin.x + end.maxX, y: textContainerOrigin.y + end.minY), withAttributes: a)
        }
    }

    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
    }

    // MARK: mouse

    /// Only here to be here: a text view that has a mouseDown of its own is tracked by NSTextView's classic loop. Without
    /// one macOS 27 selects through its gesture recognizers (NSTextSelectionManager), which with TextKit 1 put a click on
    /// the empty last line one character early, on the line above: the caret sprang back up and that line could not be
    /// reached with the mouse (measured on 27.2, 2026-12-16: TextKit 1 wrong, TextKit 2 and the classic loop right).
    /// To be removed when a click there lands right without it (AMBO_SELFTEST=caret1216 on a screen).
    override func mouseDown(with event: NSEvent) { super.mouseDown(with: event) }

    // MARK: keys

    /// ⌘Return is no text command, so the key bindings never turn it into insertNewline: it is taken here. Not while
    /// an input method composes (its Return confirms the composition).
    override func keyDown(with event: NSEvent) {
        if Self.isReturn(event), event.modifierFlags.contains(.command), !hasMarkedText() {
            if SendKey.current.sends(event.modifierFlags) { onReturn?() } else { insertNewlineIgnoringFieldEditor(nil) }
            return
        }
        super.keyDown(with: event)
    }

    /// Return or the keypad's Enter.
    static func isReturn(_ e: NSEvent) -> Bool { e.type == .keyDown && (e.keyCode == 36 || e.keyCode == 76) }

    override func doCommand(by selector: Selector) {
        if let f = onSlashKey, f(selector) { return }
        switch selector {
        case #selector(insertNewline(_:)):
            // The modifiers held on this very Return decide, by SendKey. Only a key event counts: a Return that does not
            // come from the keyboard (Accessibility, a script) always sends and must not read the flags of whatever event
            // came last (a Shift held for another app once turned scripted sends into new lines, and the drafts were
            // dropped empty).
            let e = NSApp.currentEvent
            if let e, e.type == .keyDown, !SendKey.current.sends(e.modifierFlags) {
                insertNewlineIgnoringFieldEditor(nil)
            } else {
                onReturn?()
            }
        case #selector(insertBacktab(_:)):
            // Tab types a tab, so this is the keyboard's way out of the field.
            window?.selectPreviousKeyView(nil)
        case #selector(cancelOperation(_:)), #selector(complete(_:)):
            escape()
        default:
            super.doCommand(by: selector)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        if let f = onSlashKey, f(#selector(cancelOperation(_:))) { return }
        escape()
    }

    /// Held down, Esc repeats: the first closed the «/» list and the next ones stopped the reply, then the helpers too.
    private func escape() {
        if let e = NSApp.currentEvent, e.type == .keyDown, e.isARepeat { return }
        onEscape?()
    }

    /// ⌘F from the composer finds in the transcript (the pane handles it up the responder chain).
    override func performFindPanelAction(_ sender: Any?) {
        _ = nextResponder?.tryToPerform(#selector(NSTextView.performFindPanelAction(_:)), with: sender)
    }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(NSTextView.performFindPanelAction(_:)) { return true }
        return takesFiles(item.action) ?? super.validateMenuItem(item)
    }
    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool { takesFiles(item.action) ?? super.validateUserInterfaceItem(item) }

    /// What the text view knows nothing of can be pasted too: a picture or a PDF alone. nil: not asked here.
    private func takesFiles(_ a: Selector?) -> Bool? {
        guard let a, [#selector(paste(_:)), #selector(pasteAsPlainText(_:)), #selector(pasteAsRichText(_:))].contains(a) else { return nil }
        return NSPasteboard.general.availableType(from: [.png, .tiff] + Intake.whole.map(\.type)) != nil ? true : nil
    }

    // MARK: quotes

    /// What typed text looks like; a token's character carries it too, so the line keeps its height.
    private var plain: [NSAttributedString.Key: Any] { [.font: font ?? NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.labelColor] }

    /// Typing after a token must not carry its attachment or tooltip into the new text.
    override var typingAttributes: [NSAttributedString.Key: Any] {
        get { super.typingAttributes }
        set {
            var a = newValue
            a[.attachment] = nil
            a[.toolTip] = nil
            super.typingAttributes = a
        }
    }

    private func token(_ quote: String) -> NSAttributedString {
        var a = plain
        a[.toolTip] = quote
        let s = NSMutableAttributedString(attachment: QuoteToken(quote, font: font ?? .systemFont(ofSize: 14)))
        s.addAttributes(a, range: NSRange(location: 0, length: s.length))
        return s
    }

    /// Puts the quote at the caret (replacing a selection) on a line of its own and leaves the caret on the line under it,
    /// ready for the user's comment. One undo step of its own, «Quote», never merged with
    /// the typing before or after it.
    func insertQuote(_ quote: String) {
        let q = QuoteText.clean(quote)
        guard !q.isEmpty else { return }
        if hasMarkedText() { unmarkText() }
        breakUndoCoalescing()
        defer { breakUndoCoalescing() }
        let r = selectedRange()
        let ns = string as NSString
        let piece = NSMutableAttributedString()
        if r.location > 0, ns.character(at: r.location - 1) != 0x0A { piece.append(NSAttributedString(string: "\n", attributes: plain)) }
        piece.append(token(q))
        let end = NSMaxRange(r)
        let breakFollows = end < ns.length && ns.character(at: end) == 0x0A
        if !breakFollows { piece.append(NSAttributedString(string: "\n", attributes: plain)) }
        guard shouldChangeText(in: r, replacementString: piece.string) else { return }
        textStorage?.replaceCharacters(in: r, with: piece)
        didChangeText()
        undoManager?.setActionName(Text.quote)
        setSelectedRange(NSRange(location: r.location + piece.length + (breakFollows ? 1 : 0), length: 0))
        typingAttributes = plain
        scrollRangeToVisible(selectedRange())
    }

    /// The text at another size (the app's zoom): typed text, the placeholder and every quote token, the caret kept.
    func setTextSize(_ size: CGFloat) {
        guard font?.pointSize != size else { return }
        let f = NSFont.systemFont(ofSize: size)
        let selection = selectedRanges
        font = f
        if let ts = textStorage {
            var tokens: [(NSRange, String)] = []
            ts.enumerateAttribute(.attachment, in: NSRange(location: 0, length: ts.length)) { value, r, _ in
                if let t = value as? QuoteToken { tokens.append((r, t.quote)) }
            }
            ts.beginEditing()
            for (r, quote) in tokens { ts.replaceCharacters(in: r, with: token(quote)) }
            ts.endEditing()
        }
        typingAttributes = plain
        selectedRanges = selection
        needsDisplay = true
    }

    /// The text as runs of typed text and quotes, in order.
    private func pieces(in range: NSRange? = nil) -> [QuoteText.Piece] {
        guard let ts = textStorage else { return [] }
        let range = range ?? NSRange(location: 0, length: ts.length)
        var out: [QuoteText.Piece] = []
        ts.enumerateAttribute(.attachment, in: range) { value, r, _ in
            if let t = value as? QuoteToken {
                // One run per token, unless the same token object was put down twice in a row (undo, redo).
                for _ in 0..<r.length { out.append(.quote(t.quote)) }
            } else {
                out.append(.text(ts.attributedSubstring(from: r).string.replacingOccurrences(of: "\u{FFFC}", with: "")))
            }
        }
        return out
    }

    var quotes: [String] { pieces().compactMap { if case .quote(let q) = $0 { q } else { nil } } }

    /// What is sent: every token expanded in place into a block quote, the whole trimmed.
    var expandedText: String {
        QuoteText.markdown(pieces()).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The draft as one string, each token wrapped in private-use marks; only setDraft reads it back.
    var draftText: String { QuoteText.encode(pieces()) }

    /// Restores a draft: tokens from their marks, and an old draft's separate quote as a token at the start.
    func setDraft(_ text: String, quote: String?) {
        // Letters still being composed (Japanese, Chinese) belong to the chat left.
        if hasMarkedText() { unmarkText(); inputContext?.discardMarkedText() }
        let s = NSMutableAttributedString()
        var parts = QuoteText.decode(text)
        if let q = quote.map(QuoteText.clean), !q.isEmpty { parts.insert(.quote(q), at: 0) }
        // A quote has a line of its own; a draft from before 2026-12-19 had it inside the line, a space on each side.
        for (i, p) in parts.enumerated() {
            switch p {
            case .text(var t):
                if i > 0, case .quote = parts[i - 1], !t.hasPrefix("\n") { t = "\n" + t.drop { $0 == " " } }
                s.append(NSAttributedString(string: t, attributes: plain))
            case .quote(let q):
                if s.length > 0, !s.string.hasSuffix("\n") { s.append(NSAttributedString(string: "\n", attributes: plain)) }
                s.append(token(q))
            }
        }
        textStorage?.setAttributedString(s)
        typingAttributes = plain
        setSelectedRange(NSRange(location: s.length, length: 0))
        needsDisplay = true
    }

    // The field's own words, moved about while the person dictates, are no part of what they say. Nothing chosen, nothing copied.
    override func copy(_ sender: Any?) { own { super.copy(sender) } }
    override func cut(_ sender: Any?) { own { super.cut(sender) } }
    private func own(_ write: () -> Void) {
        let was = NSPasteboard.general.changeCount
        write()
        if NSPasteboard.general.changeCount != was { Dictation.shared.pasted() }
    }

    /// Copy, cut and drag of a selection with tokens give their Markdown; without tokens AppKit writes as usual.
    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        let r = selectedRange()
        let parts = pieces(in: r)
        guard r.length > 0, parts.contains(where: { if case .quote = $0 { true } else { false } }) else {
            return super.writeSelection(to: pboard, types: types)
        }
        pboard.declareTypes([.string], owner: nil)
        return pboard.setString(QuoteText.markdown(parts), forType: .string)
    }

    // MARK: menu, paste, drop

    // AppKit's own put the chosen text back as bare letters, and a quote among them was gone (measured on 27.2). With nothing chosen
    // they are the word's at the caret, AppKit's.
    override func uppercaseWord(_ s: Any?) { if !recase("Make Upper Case", { $0.localizedUppercase }) { super.uppercaseWord(s) } }
    override func lowercaseWord(_ s: Any?) { if !recase("Make Lower Case", { $0.localizedLowercase }) { super.lowercaseWord(s) } }
    override func capitalizeWord(_ s: Any?) { if !recase("Capitalize", { $0.localizedCapitalized }) { super.capitalizeWord(s) } }

    override func menu(for event: NSEvent) -> NSMenu? {
        TextMenu.menu(for: self, event, canPaste: TextMenu.pasteboardHasContent) { super.menu(for: $0) }
    }

    /// The quotes in the text, which Writing Tools must not touch (Composer, the text's delegate).
    func quoteRanges(in range: NSRange) -> [NSRange] {
        var out: [NSRange] = []
        textStorage?.enumerateAttribute(.attachment, in: range) { v, r, _ in if v is QuoteToken { out.append(r) } }
        return out
    }

    override func paste(_ sender: Any?) { take(NSPasteboard.general) }
    override func pasteAsPlainText(_ sender: Any?) { take(NSPasteboard.general) }
    override func pasteAsRichText(_ sender: Any?) { take(NSPasteboard.general) }

    /// Only text is dropped into the text itself; files and images fall through to the pane, which makes chips.
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] { [.string] }

    /// Long text dropped becomes a file, as a long text pasted does; the field's own text only moves.
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard (sender.draggingSource as? NSView) !== self, let s = sender.draggingPasteboard.string(forType: .string), Intake.longer(s, Intake.longText)
        else { return super.performDragOperation(sender) }
        take(sender.draggingPasteboard)
        return true
    }

    /// Text goes in through NSTextView's own paste, so it is one undo step of its own («Paste»), as in Notes and
    /// TextEdit: typed on its own, a paste and the dot typed after it are two steps, and ⌘Z takes the dot alone.
    /// (Inserted as typing, by insertText, it joined the typing around it, and one ⌘Z took the whole text.)
    /// Files, an image and long text become chips (one «Paste» step of the composer's).
    private func take(_ pb: NSPasteboard) {
        if pb.name == .general { Dictation.shared.pasted() }
        switch Intake.read(pb) {
        case .files(let paths): onFiles?(paths)
        case .text: super.pasteAsPlainText(nil)
        case .unsaved: Intake.tellUnsaved(in: window)
        case .none: break
        }
    }

    /// The steps that belong to this text and its chips go when it is replaced wholesale (another chat's draft, a sent
    /// message); the window's other steps (a chat pinned, renamed, deleted) stay.
    func forgetTextUndo(alsoFor other: AnyObject? = nil) {
        breakUndoCoalescing()
        guard let um = undoManager else { return }
        if let ts = textStorage { um.removeAllActions(withTarget: ts) }
        um.removeAllActions(withTarget: self)
        if let other { um.removeAllActions(withTarget: other) }
    }
}

/// What a paste or a drop brings: files by path, an image without a file written to ~/.local/share/ambo/pasted/ as
/// PNG, long text written there as .txt, short text as text.
@MainActor enum Intake {
    /// `unsaved`: there was an image or a long text, and it could not be written (a full disk).
    enum Result { case files([String]), text(String), none, unsaved }
    static let longText = 4_321
    static let whole: [(type: NSPasteboard.PasteboardType, ext: String)] = [
        (.init("public.jpeg"), "jpg"), (.init("public.heic"), "heic"), (.init("org.webmproject.webp"), "webp"), (.init("com.compuserve.gif"), "gif"), (.pdf, "pdf"),
    ]
    static let dir = Store.root.appendingPathComponent("pasted", isDirectory: true)

    /// Text longer than `longText` characters becomes a file.
    static func read(_ pb: NSPasteboard, textAllowed: Bool = true) -> Result {
        // Files first: Finder also puts their names as text and their icon as an image on the pasteboard.
        let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !urls.isEmpty { return .files(urls.map { keep($0) ?? $0.path }) }
        // Cells and styled text out of Excel, Numbers or Word come with a picture of themselves, sometimes first: the text is
        // meant, at any length (long, it becomes a text file as any long text does, never a picture of the cells).
        if textAllowed, let types = pb.types, types.contains(.string), types.contains(.rtf) || types.contains(.tabularText),
           let s = pb.string(forType: .string), !s.isEmpty {
            if longer(s, longText) { return write(Data(s.utf8), base: Text.pastedText, ext: "txt").map { .files([$0]) } ?? .unsaved }
            return .text(s)
        }
        var lost = false
        // Then whichever of image or text the source put first (its own idea of what it copied).
        for t in pb.types ?? [] {
            if t == .png || t == .tiff { if let path = writeImage(pb) { return .files([path]) }; lost = true }
            if t == .string, textAllowed, let s = pb.string(forType: .string) {
                if longer(s, longText) { return write(Data(s.utf8), base: Text.pastedText, ext: "txt").map { .files([$0]) } ?? .unsaved }
                return .text(s)
            }
        }
        // A picture that comes in its own format alone, or a PDF: kept as it is.
        for k in whole {
            guard let d = pb.data(forType: k.type) else { continue }
            return write(d, base: k.type == .pdf ? Text.pastedPDF : Text.pastedImage, ext: k.ext).map { .files([$0]) } ?? .unsaved
        }
        return lost ? .unsaved : .none
    }

    /// What was copied while the person dictated (STT's copied.swift). A file of theirs stays where it is; a picture and a long text STT
    /// wrote down for Ambo (`made`) are moved among the pasted ones, under a paste's name. nil: gone meanwhile.
    static func handed(_ d: [String: Any]) -> String? {
        guard let path = d["path"] as? String, FarDisk.mayExist(path) else { return nil }
        let file = URL(fileURLWithPath: path)
        guard let made = d["made"] as? String else { return keep(file) ?? path }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = free(made == "picture" ? Text.pastedImage : Text.pastedText, file.pathExtension)
        do { try FileManager.default.moveItem(at: file, to: url) } catch { return nil }
        return url.path
    }

    /// More than `n` characters. The clipboard's text counted whole took the window three seconds for a copied chat (his log, 2026-12-24).
    static func longer(_ s: String, _ n: Int) -> Bool {
        var s = s
        s.makeContiguousUTF8()
        return s.index(s.startIndex, offsetBy: n + 1, limitedBy: s.endIndex) != nil
    }

    /// Said on the screen: a paste or a drop that did nothing looked like a key not pressed.
    static func tellUnsaved(in w: NSWindow?) {
        guard let w, w.isVisible, w.attachedSheet == nil else { return }
        let a = NSAlert()
        a.messageText = Text.unsaved
        a.informativeText = Text.unsavedNote
        a.beginSheetModal(for: w)
    }

    /// A file in the system's own temporary folder (the screenshot's floating thumbnail hands such a one) is gone soon after: a copy
    /// among the pasted ones is taken instead. nil for any other file.
    private static func keep(_ file: URL) -> String? {
        let path = file.resolvingSymlinksInPath().path
        guard path.hasPrefix("/var/folders/") || path.hasPrefix("/private/var/folders/"), path.contains("/TemporaryItems/") || path.contains("/NSIRD_"),
              (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stem = file.deletingPathExtension().lastPathComponent, ext = file.pathExtension.isEmpty ? "" : "." + file.pathExtension
        var url = dir.appendingPathComponent(stem + ext), n = 2
        while FileManager.default.fileExists(atPath: url.path) { url = dir.appendingPathComponent("\(stem) \(n)\(ext)"); n += 1 }
        return (try? FileManager.default.copyItem(at: file, to: url)) != nil ? url.path : nil
    }

    private static func writeImage(_ pb: NSPasteboard) -> String? {
        let png = pb.data(forType: .png) ?? pb.data(forType: .tiff).flatMap {
            NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:])
        }
        guard let png else { return nil }
        return write(png, base: Text.pastedImage, ext: "png")
    }

    /// A promised file, written by its source into a folder of its own, moved among the pasted ones (Store.sweepPasted knows
    /// them by name in that one folder) and the folder gone; « 2», « 3» when its name is taken.
    static func adopt(_ file: URL) -> String? {
        let stem = file.deletingPathExtension().lastPathComponent, ext = file.pathExtension.isEmpty ? "" : "." + file.pathExtension
        var url = dir.appendingPathComponent(stem + ext), n = 2
        while FileManager.default.fileExists(atPath: url.path) { url = dir.appendingPathComponent("\(stem) \(n)\(ext)"); n += 1 }
        do { try FileManager.default.moveItem(at: file, to: url) } catch { return nil }
        // Only once it is empty: a promise of several files lands in it one by one.
        rmdir(file.deletingLastPathComponent().path)
        return url.path
    }

    /// «Pasted Image 2026-12-08 at 16.42.05.png», as the system names screenshots; « 2», « 3» when taken.
    private static func write(_ data: Data, base: String, ext: String) -> String? {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = free(base, ext)
        do { try data.write(to: url, options: .atomic) } catch { return nil }
        return url.path
    }
    private static func free(_ base: String, _ ext: String) -> URL {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let stem = "\(base) \(f.string(from: Date()))"
        var url = dir.appendingPathComponent("\(stem).\(ext)")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent("\(stem) \(n).\(ext)")
            n += 1
        }
        return url
    }
}
