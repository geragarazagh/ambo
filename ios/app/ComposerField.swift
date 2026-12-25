// The composer's text field: a UITextView of its own instead of SwiftUI's TextField (2026-12-23), for the paste.
//
// SwiftUI's field takes a paste as any typing: the whole of it is laid out first, and only then is the app told. A million
// characters held the main thread for 10 seconds (his iPhone's log, 2026-12-23 14:47), and the field said its text twice, before and
// after the app had taken the long part out, so one paste made two files. Here a paste is looked at before the text sees it, as on
// the Mac (ComposerText.swift, Intake): long text goes to a file off the main thread and never enters the field, pictures and
// files become chips, short text goes the system's own way.
import GameController
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Moves the keyboard to a field and away; asked before the field is on the screen, it is done when it comes.
@MainActor final class FieldFocus {
    fileprivate weak var view: PasteTextView? { didSet { if wanted, view?.window != nil { take() } } }
    private var wanted = false
    func take() {
        guard let view, view.window != nil else { wanted = true; return }
        wanted = false
        view.becomeFirstResponder()
    }
    func leave() { wanted = false; view?.resignFirstResponder() }
    fileprivate func arrived() { if wanted { take() } }
}

enum MenuKey { case up, down, take }

struct ComposerField: UIViewRepresentable {
    @Binding var text: String
    var placeholder = ""
    /// It grows to this many lines, then scrolls.
    var lines = 8
    var label: String?
    var identifier: String?
    var focus: FieldFocus?
    /// The list open over the field: a keyboard's arrows and Return are its. nil: they are the text's.
    var menu: ((MenuKey) -> Void)?
    var onEditing: (Bool) -> Void = { _ in }
    /// Text too long for the field, as UTF-8.
    let onLongText: (Data) -> Void
    /// Pictures and files.
    let onItems: ([NSItemProvider]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> PasteTextView {
        let v = PasteTextView()
        v.delegate = context.coordinator
        v.pasteDelegate = context.coordinator
        v.font = .preferredFont(forTextStyle: .body)
        v.adjustsFontForContentSizeCategory = true
        v.textColor = .label
        v.backgroundColor = .clear
        v.textContainerInset = UIEdgeInsets(top: 7, left: 0, bottom: 7, right: 0)
        v.textContainer.lineFragmentPadding = 0
        v.allowedWritingToolsResultOptions = .plainText
        v.text = text
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return v
    }

    func updateUIView(_ v: PasteTextView, context: Context) {
        context.coordinator.field = self
        v.onLongText = onLongText
        v.onItems = onItems
        v.accessibilityIdentifier = identifier
        v.accessibilityLabel = label ?? placeholder
        v.placeholder.text = placeholder
        v.focus = focus
        v.menu = menu
        if focus?.view !== v { focus?.view = v }
        // Changed by the app, not by the hand on it: sent, a dictation's words, a «/» row. The caret goes after it,
        // but stays where it is in the middle of the text when words only came after its end: a dictation's, as one types.
        if v.text != text {
            let here = v.selectedRange, was = v.text ?? ""
            let stays = !was.isEmpty && here.location < (was as NSString).length && text.hasPrefix(was)
            v.text = text
            v.selectedRange = stays ? here : NSRange(location: (text as NSString).length, length: 0)
            v.showsEnd = true
        }
        v.placeholder.isHidden = !v.text.isEmpty
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView v: PasteTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, width < .infinity else { return nil }
        let line = v.font?.lineHeight ?? 22, inset = v.textContainerInset.top + v.textContainerInset.bottom
        let all = v.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return CGSize(width: width, height: min(ceil(all), ceil(line * CGFloat(max(1, lines)) + inset)))
    }

    @MainActor final class Coordinator: NSObject, UITextViewDelegate, UITextPasteDelegate {
        var field: ComposerField
        init(_ f: ComposerField) { field = f }

        func textViewDidChange(_ v: UITextView) {
            (v as? PasteTextView)?.placeholder.isHidden = !v.text.isEmpty
            field.text = v.text
        }
        func textView(_ v: UITextView, editMenuForTextInRanges ranges: [NSValue], suggestedActions: [UIMenuElement]) -> UIMenu? {
            SelectionMenu.menu(suggestedActions)
        }
        func textViewDidBeginEditing(_ v: UITextView) { field.onEditing(true) }
        func textViewDidEndEditing(_ v: UITextView) { field.onEditing(false) }

        /// Text dropped at the caret comes here before it is laid out (a paste has been looked at already): a long one is a file.
        func textPasteConfigurationSupporting(_ s: any UITextPasteConfigurationSupporting, transform item: any UITextPasteItem) {
            guard (s as? PasteTextView)?.pasting != true, item.itemProvider.hasItemConformingToTypeIdentifier(UTType.utf8PlainText.identifier) else {
                item.setDefaultResult()
                return
            }
            // UIKit's item is answered once, from here; it is not marked Sendable in the SDK.
            nonisolated(unsafe) let item = item
            _ = item.itemProvider.loadDataRepresentation(for: .utf8PlainText) { d, _ in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        if let d, LongText.isLong(d) { item.setNoResult(); self.field.onLongText(d) } else { item.setDefaultResult() }
                    }
                }
            }
        }
    }
}

enum LongText {
    /// The Mac's limit (ComposerText.swift, Intake.longText), in characters.
    static let limit = 4_321
    /// Counted only where the bytes leave a doubt: a character has at least one, and few have more than ten.
    static func isLong(_ d: Data) -> Bool { d.count > limit && (d.count > limit * 10 || String(decoding: d, as: UTF8.self).count > limit) }
}

final class PasteTextView: UITextView {
    let placeholder = UILabel()
    var onLongText: (Data) -> Void = { _ in }
    var onItems: ([NSItemProvider]) -> Void = { _ in }
    weak var focus: FieldFocus?
    var menu: ((MenuKey) -> Void)?
    override var keyCommands: [UIKeyCommand]? {
        // Not while an input method composes: the keys choose its candidate.
        guard menu != nil, markedTextRange == nil else { return super.keyCommands }
        return [(UIKeyCommand.inputUpArrow, #selector(menuUp)), (UIKeyCommand.inputDownArrow, #selector(menuDown))].map {
            let k = UIKeyCommand(input: $0.0, modifierFlags: [], action: $0.1)
            k.wantsPriorityOverSystemBehavior = true
            return k
        }
    }
    @objc private func menuUp() { menu?(.up) }
    @objc private func menuDown() { menu?(.down) }
    /// A keyboard's Return, taken as the text it types (as a key command it did nothing in the simulator, iPadOS 27.2). The one on the screen
    /// makes a new line as ever: no row is marked there.
    override func insertText(_ t: String) {
        if t == "\n", let menu, markedTextRange == nil, GCKeyboard.coalesced != nil { menu(.take) } else { super.insertText(t) }
    }
    fileprivate(set) var pasting = false
    fileprivate var showsEnd = false

    init() {
        super.init(frame: .zero, textContainer: nil)
        placeholder.font = .preferredFont(forTextStyle: .body)
        placeholder.adjustsFontForContentSizeCategory = true
        placeholder.textColor = .placeholderText
        placeholder.isAccessibilityElement = false
        addSubview(placeholder)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        placeholder.frame = CGRect(x: 0, y: textContainerInset.top, width: bounds.width, height: placeholder.intrinsicContentSize.height)
        // Once the field has its new height: before it, the end is not where it will be.
        if showsEnd { showsEnd = false; scrollRangeToVisible(selectedRange) }
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { focus?.arrived() }
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(menuUp) || action == #selector(menuDown) { return menu != nil }
        if action == #selector(selectAll(_:)) { return SelectionMenu.selectsAll(self) }
        // Pictures and files too, which a text view does not offer to paste. Asking the count shows no «Allow Paste».
        if action == #selector(paste(_:)) { return isEditable && UIPasteboard.general.numberOfItems > 0 }
        return super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) {
        let pb = UIPasteboard.general, items = pb.itemProviders
        guard let first = items.first else { return }
        // Text, unless it is a text file (Files gives its name with it) or a picture that also has a name in words.
        let types = first.registeredContentTypes
        let named = UTType(filenameExtension: ((first.suggestedName ?? "") as NSString).pathExtension, conformingTo: .text).map { !$0.isDynamic } == true
        let words = types.firstIndex { $0.conforms(to: .text) }, picture = types.firstIndex { $0.conforms(to: .image) }
        // As on the Mac: styled text and cells come with a picture of themselves, and the text is meant.
        let styled = types.contains { $0.conforms(to: .rtf) || $0 == .tabSeparatedText }
        let meant = words.map { w in picture.map { styled || w < $0 } ?? true } ?? false
        let isText = pb.hasStrings && !named && meant
            || pb.hasURLs && picture == nil && !types.contains { $0.conforms(to: .fileURL) }
        guard isText else { onItems(items); return }
        // The bytes alone, no string made of them: ten million characters are a copy of memory, not a layout.
        if items.count == 1, let d = pb.data(forPasteboardType: UTType.utf8PlainText.identifier) ?? pb.string.map({ Data($0.utf8) }), LongText.isLong(d) {
            onLongText(d)
            return
        }
        pasting = true
        super.paste(sender)
        pasting = false
    }
}
