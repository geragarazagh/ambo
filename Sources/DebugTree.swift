// `ambo-cli tree`: the app's interface as text, for the agents that build and test Ambo
// (debugging tools only under the hood, with no load on the interface or the work). What a person could name in each
// window, nested as the system's accessibility tree has it, read from inside the app through NSAccessibility's own
// protocol on the app's own objects: nothing crosses a process, so no Accessibility permission is involved, and
// nothing is observed, cached or kept: the walk happens when the command asks and costs nothing otherwise. A text
// view's value is its whole text, megabytes in a long chat, so each value is cut to a line (`--full`: whole), and a
// text view also gives what is in sight (`visible`), which is what a reader of the window sees. Frames are in the
// window's points from its top left corner. The walk is bounded (elements, depth, time on the main thread), and says
// so when a bound cut it.
import AppKit

@MainActor enum DebugTree {
    /// Bounds of one walk: enough for the largest window (a sidebar of hundreds of chats), short enough that a reader
    /// of the app never feels the command (measured 12 ms for the main window with 6 chats, test copy).
    static let maxNodes = 6000
    static let maxDepth = 80
    static let maxSeconds = 0.4
    /// A value's length in the text form without --full.
    static let valueCut = 160
    /// The text in sight of a text view, at most (a screenful of a transcript is about 3 000 characters).
    static let visibleCut = 6000

    struct Node {
        var role: String
        var label: String
        var value: String
        var visible: String?
        var frame: NSRect?
        var flags: [String]
        var children: [Node]
    }

    private struct Walk {
        var nodes = 0
        var cut: String?
        let deadline: Date
        let window: NSWindow
        let full: Bool
    }

    /// Every shown window of the app (sheets and popovers are windows of their own), front to back.
    static func windows(full: Bool) -> [(window: NSWindow, node: Node, cut: String?)] {
        let ordered = NSApp.orderedWindows
        let all = ordered + NSApp.windows.filter { w in !ordered.contains { $0 === w } }
        return all.filter { $0.isVisible && $0.frame.width > 1 }.map { w in
            var walk = Walk(deadline: Date().addingTimeInterval(maxSeconds), window: w, full: full)
            let node = self.node(w, depth: 0, walk: &walk)
            return (w, node, walk.cut)
        }
    }

    private static func node(_ e: NSAccessibilityProtocol, depth: Int, walk: inout Walk) -> Node {
        walk.nodes += 1
        // A table's row view names no role of its own: it is the row, and says whether it is the chosen one.
        let row = e as? NSTableRowView
        let role = row != nil ? "Row" : e.accessibilityRole()?.rawValue.replacingOccurrences(of: "AX", with: "") ?? "Unknown"
        let label = [e.accessibilityLabel(), e.accessibilityTitle()].compactMap { $0 }.first { !$0.isEmpty } ?? ""
        var value = ""
        switch e.accessibilityValue() {
        case let s as String: value = s
        case let s as NSAttributedString: value = s.string
        case let n as NSNumber: value = n.stringValue
        default: break
        }
        var visible: String?
        if let t = e as? NSTextView, !t.string.isEmpty {
            // What is in sight: the text of the lines the visible rectangle holds.
            let range = t.accessibilityVisibleCharacterRange()
            if range.location != NSNotFound, range.length > 0, NSMaxRange(range) <= (t.string as NSString).length {
                let s = (t.string as NSString).substring(with: range)
                visible = s.count > visibleCut && !walk.full ? String(s.prefix(visibleCut)) + "…" : s
            }
        }
        var flags: [String] = []
        if e.isAccessibilityFocused() { flags.append("focused") }
        // A control that is off. Only what a person presses or types in is asked: text and layout answer «not enabled»
        // for themselves, which says nothing.
        let pressed: Set<NSAccessibility.Role> = [.button, .popUpButton, .menuButton, .checkBox, .radioButton, .textField, .slider, .menuItem, .comboBox]
        if let r = e.accessibilityRole(), pressed.contains(r), !e.isAccessibilityEnabled() { flags.append("disabled") }
        if row?.isSelected ?? e.isAccessibilitySelected() { flags.append("selected") }
        if (e as? NSView)?.isHiddenOrHasHiddenAncestor == true { flags.append("hidden") }
        var frame: NSRect?
        let f = e.accessibilityFrame()
        if f.width > 0 || f.height > 0 {
            let w = walk.window.frame
            frame = NSRect(x: (f.minX - w.minX).rounded(), y: (w.maxY - f.maxY).rounded(), width: f.width.rounded(), height: f.height.rounded())
        }
        var children: [Node] = []
        if depth < maxDepth {
            // A table gives its rows apart from its children: the ones in sight, as a reader has them.
            var list = e.accessibilityChildren() ?? []
            if let t = e as? NSTableView, !list.contains(where: { ($0 as? NSAccessibilityProtocol)?.accessibilityRole() == .row }) {
                let rows = t.rows(in: t.visibleRect)
                let views: [Any] = (rows.location..<NSMaxRange(rows)).compactMap { t.rowView(atRow: $0, makeIfNecessary: false) }
                list = views + list
            }
            for child in list {
                guard let c = child as? NSAccessibilityProtocol else { continue }
                if walk.nodes >= maxNodes { walk.cut = "cut at \(maxNodes) elements"; break }
                if Date() > walk.deadline { walk.cut = "cut after \(maxSeconds) s"; break }
                children.append(node(c, depth: depth + 1, walk: &walk))
            }
        } else {
            walk.cut = "cut at depth \(maxDepth)"
        }
        return Node(role: role, label: label, value: value, visible: visible, frame: frame, flags: flags, children: children)
    }

    // MARK: forms

    static func text(full: Bool) -> String {
        var out = ""
        for (i, w) in windows(full: full).enumerated() {
            let f = w.window.frame
            var head = "window \(i + 1): \(quoted(w.window.title)) \(Int(f.width))×\(Int(f.height)) at \(Int(f.minX)),\(Int(f.minY))"
            if w.window.isKeyWindow { head += " key" }
            if w.window.isMainWindow { head += " main" }
            if let c = w.cut { head += " (" + c + ")" }
            out += head + "\n"
            for c in w.node.children { line(c, indent: 1, full: full, into: &out) }
        }
        return out.isEmpty ? "No window is shown.\n" : out
    }

    private static func line(_ n: Node, indent: Int, full: Bool, into out: inout String) {
        // A group that says nothing of its own is a level of the tree, not a line: its children stand in its place.
        let silent = ["Group", "Unknown", "SplitGroup", "LayoutArea", "ScrollArea"].contains(n.role) && n.label.isEmpty && n.value.isEmpty
        var next = indent
        if !silent || n.children.isEmpty {
            var s = String(repeating: "  ", count: indent) + n.role
            if !n.label.isEmpty { s += " " + quoted(n.label) }
            if !n.value.isEmpty, n.visible == nil { s += " = " + quoted(cut(n.value, full: full)) }
            if let f = n.frame { s += " [\(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))×\(Int(f.height))]" }
            if !n.flags.isEmpty { s += " " + n.flags.joined(separator: " ") }
            out += s + "\n"
            if let v = n.visible {
                let pad = String(repeating: "  ", count: indent + 1)
                for l in v.split(separator: "\n", omittingEmptySubsequences: true) { out += pad + "| " + l + "\n" }
            }
            next = indent + 1
        }
        for c in n.children { line(c, indent: next, full: full, into: &out) }
    }

    private static func cut(_ s: String, full: Bool) -> String {
        let one = s.replacingOccurrences(of: "\n", with: "⏎")
        return full || one.count <= valueCut ? one : String(one.prefix(valueCut)) + "… (\(s.count) characters)"
    }

    private static func quoted(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\\\"") + "\"" }

    static func json(full: Bool) -> Data {
        func object(_ n: Node) -> [String: Any] {
            var o: [String: Any] = ["role": n.role]
            if !n.label.isEmpty { o["label"] = n.label }
            if !n.value.isEmpty { o["value"] = full || n.value.count <= valueCut ? n.value : String(n.value.prefix(valueCut)) }
            if !n.value.isEmpty { o["length"] = n.value.count }
            if let v = n.visible { o["visible"] = v }
            if let f = n.frame { o["frame"] = [f.minX, f.minY, f.width, f.height] }
            if !n.flags.isEmpty { o["flags"] = n.flags }
            if !n.children.isEmpty { o["children"] = n.children.map(object) }
            return o
        }
        let list = windows(full: full).map { w -> [String: Any] in
            let f = w.window.frame
            var o: [String: Any] = ["title": w.window.title, "frame": [f.minX, f.minY, f.width, f.height], "key": w.window.isKeyWindow,
                                    "main": w.window.isMainWindow, "children": w.node.children.map(object)]
            if let c = w.cut { o["cut"] = c }
            return o
        }
        return (try? JSONSerialization.data(withJSONObject: list, options: [.prettyPrinted, .withoutEscapingSlashes])) ?? Data("[]".utf8)
    }
}
