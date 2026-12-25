// A text file opened from a chat, of any size, at once (2026-12-23). Quick Look laid all of it out first: ten million characters
// stood black for about five seconds. The way is Merum's, measured there on an iPhone 15 Pro with the same ten million: TextKit 1
// with non-contiguous layout, so only what is on the screen is ever laid out (TextKit 2 drops frames on such a text).
// Everything else (pictures, PDF, tables, web pages, a text in another encoding) stays with Quick Look.
import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// A text read and ready to be shown. Made off the main thread, handed over once, and used there alone from then on.
struct OpenedText: Identifiable, @unchecked Sendable {   // the storage is made on one thread and then used on the main one alone
    let id = UUID()
    let url: URL
    let storage: NSTextStorage

    /// nil: not a file for this view.
    static func read(_ url: URL) -> OpenedText? {
        guard let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .text),
              ![UTType.html, .rtf, .commaSeparatedText, .tabSeparatedText, .image, .vCard, .calendarEvent].contains(where: type.conforms),
              let d = try? Data(contentsOf: url, options: .mappedIfSafe), let s = String(data: d, encoding: .utf8) else { return nil }
        let code = type.conforms(to: .sourceCode) || type.conforms(to: .json) || type.conforms(to: .xml) || type.conforms(to: .log)
        let size = UIFont.preferredFont(forTextStyle: .body).pointSize
        let font = code ? UIFont.monospacedSystemFont(ofSize: size * 0.82, weight: .regular) : .preferredFont(forTextStyle: .body)
        return OpenedText(url: url, storage: NSTextStorage(string: s, attributes: [.font: font, .foregroundColor: UIColor.label]))
    }
}

private struct HugeText: UIViewRepresentable {
    let text: OpenedText

    func makeUIView(context: Context) -> UITextView {
        let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        let layout = NSLayoutManager()
        layout.allowsNonContiguousLayout = true
        layout.addTextContainer(container)
        text.storage.addLayoutManager(layout)
        let v = UITextView(frame: .zero, textContainer: container)
        // Left nil it reads as changed at every change of traits, and the whole text's attributes are walked again (Merum, Editor.swift).
        v.traitOverrides.typesettingLanguage = Locale.Language(identifier: "en")
        v.isEditable = false
        v.isFindInteractionEnabled = true
        v.alwaysBounceVertical = true
        v.backgroundColor = .systemBackground
        v.textContainerInset = UIEdgeInsets(top: 8, left: 12, bottom: 24, right: 12)
        v.accessibilityIdentifier = "textFile"
        context.coordinator.view = v
        v.delegate = context.coordinator
        return v
    }
    func updateUIView(_ v: UITextView, context: Context) {
        if context.coordinator.finds != finds { context.coordinator.finds = finds; v.findInteraction?.presentFindNavigator(showingReplace: false) }
    }
    /// Counts the presses of Find.
    var finds = 0
    final class Coordinator: NSObject, UITextViewDelegate {
        weak var view: UITextView?
        var finds = 0
        func textView(_ v: UITextView, editMenuForTextInRanges ranges: [NSValue], suggestedActions: [UIMenuElement]) -> UIMenu? {
            SelectionMenu.menu(suggestedActions, in: v, range: ranges.first?.rangeValue ?? v.selectedRange)
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
}

private struct TextFileScreen: View {
    let text: OpenedText
    @Environment(\.dismiss) private var dismiss
    @State private var finds = 0

    var body: some View {
        NavigationStack {
            HugeText(text: text, finds: finds)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle(text.url.lastPathComponent)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } }
                    ToolbarItemGroup(placement: .primaryAction) {
                        Button("Find", systemImage: "magnifyingglass") { finds += 1 }
                        ShareLink(item: text.url)
                    }
                }
        }
    }
}

/// Opens the file whenever `url` is set, in the view that suits it.
struct FileOpener: ViewModifier {
    @Binding var url: URL?
    @State private var quickLook: URL?
    @State private var text: OpenedText?

    func body(content: Content) -> some View {
        content
            .onChange(of: url) { _, new in
                guard let new else { return }
                url = nil
                Task {
                    let t = await Task.detached(priority: .userInitiated) { OpenedText.read(new) }.value
                    if let t { text = t } else { quickLook = new }
                }
            }
            .quickLookPreview($quickLook)
            .fullScreenCover(item: $text) { TextFileScreen(text: $0) }
    }
}
