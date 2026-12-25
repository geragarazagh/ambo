// The menu over chosen text: iOS's own, whole (Look Up, Translate, Share, and where one writes Replace, AutoFill, Writing
// Tools), with the app's items first, a web search, and Select All always there. Shared by copy between the author's apps.

import UIKit

@MainActor enum SelectionMenu {
    static let selectAll = "Select All", searchWeb = "Search Web"

    /// `suggested`: what the system offers for the text; `own`: the app's items, first.
    static func menu(_ suggested: [UIMenuElement], in tv: UITextView, range: NSRange, own: [UIMenuElement] = []) -> UIMenu {
        // Bold, fonts, the writing's direction: nothing here has them.
        var items = suggested.filter { ($0 as? UIMenu)?.identifier != .format }
        // iOS offers Select All only with nothing chosen; a person who has a word chosen wants it as well.
        let total = tv.textStorage.length
        if total > 0, range.length < total, !holds(items, #selector(UIResponderStandardEditActions.selectAll(_:)), allowedBy: tv) {
            let all = UIAction(title: selectAll) { [weak tv] _ in
                guard let tv else { return }
                tv.selectedRange = NSRange(location: 0, length: tv.textStorage.length)
            }
            put(UIMenu(options: .displayInline, children: [all]), into: &items, after: .standardEdit)
        }
        if range.length > 0, NSMaxRange(range) <= total, let search = search((tv.textStorage.string as NSString).substring(with: range)) {
            put(UIMenu(options: .displayInline, children: [search]), into: &items, after: .lookup)
        }
        return UIMenu(children: own + items)
    }

    /// UIKit has no web search among a text view's items (iOS 27.2). Safari's own address searches with the engine chosen in
    /// its settings; Apple does not document it, so a system that no longer takes it is sent to Google.
    private static func search(_ text: String) -> UIAction? {
        // 500 characters: a Cyrillic letter takes 6 in the address, and one over about 8 000 is refused.
        let words = text.replacingOccurrences(of: "\u{FFFC}", with: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(500)
        guard !words.isEmpty, let q = words.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
              let safari = URL(string: "x-web-search://?" + q), let google = URL(string: "https://www.google.com/search?q=" + q) else { return nil }
        return UIAction(title: searchWeb) { _ in
            UIApplication.shared.open(safari) { done in if !done { UIApplication.shared.open(google) } }
        }
    }

    private static func put(_ m: UIMenu, into items: inout [UIMenuElement], after id: UIMenu.Identifier) {
        let at = items.firstIndex { ($0 as? UIMenu)?.identifier == id }.map { $0 + 1 } ?? items.count
        items.insert(m, at: at)
    }

    /// The system hands over every command and drops later those the view refuses, so the view is asked.
    private static func holds(_ items: [UIMenuElement], _ action: Selector, allowedBy tv: UITextView) -> Bool {
        items.contains { ($0 as? UICommand)?.action == action || ($0 as? UIMenu).map { holds($0.children, action, allowedBy: tv) } == true }
            && tv.canPerformAction(action, withSender: nil)
    }
}
