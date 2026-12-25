// The menu over chosen text: iOS's own, whole (Look Up, Translate, Share, and where one writes Replace, AutoFill, Writing
// Tools), with the app's items first and Select All there also when something is chosen. Shared by copy between the author's apps.
// Search Web is not among what the system hands over: it puts it beside Look Up as the menu is shown, and only while the Look Up
// group is there (seen on iOS 26.0 and 27.2, 2026-12-25).

import UIKit

@MainActor enum SelectionMenu {
    /// `suggested`: what the system offers for the text; `own`: the app's items, first; `after`: those that come after Copy.
    static func menu(_ suggested: [UIMenuElement], own: [UIMenuElement] = [], after: [UIMenuElement] = []) -> UIMenu {
        // Bold, fonts, the writing's direction: nothing here has them.
        var items = suggested.filter { ($0 as? UIMenu)?.identifier != .format }
        if !after.isEmpty {
            let at = items.firstIndex { ($0 as? UIMenu)?.identifier == .standardEdit }.map { $0 + 1 } ?? items.count
            items.insert(UIMenu(options: .displayInline, children: after), at: at)
        }
        return UIMenu(children: own + items)
    }

    /// For a text view's canPerformAction. iOS offers Select All only with nothing chosen; a person who has a word chosen wants it as
    /// well. Its own command and not an item of ours: after it the system shows the menu again, over all of the text; ours closed it.
    static func selectsAll(_ tv: UITextView) -> Bool { tv.isSelectable && tv.selectedRange.length < tv.textStorage.length }
}

/// A plain text view that offers Select All so; one with a class of its own asks SelectionMenu.selectsAll itself.
class SelectableTextView: UITextView {
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        action == #selector(selectAll(_:)) ? SelectionMenu.selectsAll(self) : super.canPerformAction(action, withSender: sender)
    }
}
