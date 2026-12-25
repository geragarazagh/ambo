// The menu over chosen text: iOS's own, whole (Look Up, Translate, Share, and where one writes Replace, AutoFill, Writing
// Tools), with the app's items first and Select All always there. Shared by copy between the author's apps.
// Search Web is not among what the system hands over: it puts it beside Look Up as the menu is shown, and only while the Look Up
// group is there (seen on iOS 26.0 and 27.2, 2026-12-25).

import UIKit

@MainActor enum SelectionMenu {
    static let selectAll = "Select All"

    /// `suggested`: what the system offers for the text; `own`: the app's items, first; `after`: those that come after Copy.
    /// `all` false: no Select All (a whole book).
    static func menu(_ suggested: [UIMenuElement], in tv: UITextView, range: NSRange, own: [UIMenuElement] = [], after: [UIMenuElement] = [], all: Bool = true) -> UIMenu {
        // Bold, fonts, the writing's direction: nothing here has them.
        var items = suggested.filter { ($0 as? UIMenu)?.identifier != .format }
        // iOS offers Select All only with nothing chosen; a person who has a word chosen wants it as well.
        let total = tv.textStorage.length
        if !after.isEmpty { put(UIMenu(options: .displayInline, children: after), into: &items, after: .standardEdit) }
        if all, total > 0, range.length < total, !holds(items, #selector(UIResponderStandardEditActions.selectAll(_:)), allowedBy: tv) {
            let all = UIAction(title: selectAll) { [weak tv] _ in
                guard let tv else { return }
                tv.selectedRange = NSRange(location: 0, length: tv.textStorage.length)
            }
            put(UIMenu(options: .displayInline, children: [all]), into: &items, after: .standardEdit)
        }
        return UIMenu(children: own + items)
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
