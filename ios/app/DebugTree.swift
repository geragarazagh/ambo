// The agents' debugging commands on the phone (tools only under the hood; glitches on
// the iPhone are what an agent cannot see). The Mac asks over the link it already has (`debug`, RemoteWire.swift:
// `ambo-cli tree --device`, `shot --device`) and the app answers from inside itself: its interface as text, read from
// the accessibility hierarchy UIKit and SwiftUI give every view (the same tree VoiceOver and UI tests read), and its
// window drawn into a PNG by UIKit's drawHierarchy. Nothing is observed or kept: the walk and the drawing happen when
// the Mac asks and cost nothing otherwise. Answered only while the app is in front (AmboModel.handle). The text has the
// Mac's form (DebugTree.swift there): «window N: …», then a line per element a person could name, nested, with its
// frame in the window's points from the top left and its flags.
// Compiled only into a debug build and the one ios/install-device makes (PHONE_DEBUG): in the App Store's build the paired Mac,
// and any agent on it, could take the app's picture with nothing on the screen saying so.
#if DEBUG || PHONE_DEBUG
import UIKit

@MainActor enum PhoneDebug {
    /// Bounds of one walk, as the Mac's: no screen of the app holds this many, and the main thread is never held long.
    static let maxNodes = 4000
    static let maxDepth = 80
    nonisolated static let maxSeconds = 0.4
    static let valueCut = 160

    struct Node {
        var role: String
        var label: String
        var value: String
        var frame: CGRect
        var flags: [String]
        var children: [Node]
    }

    private struct Walk {
        var nodes = 0
        var cut: String?
        let deadline = Date().addingTimeInterval(PhoneDebug.maxSeconds)
        let window: UIWindow
    }

    /// The app's shown windows, front first.
    static var windows: [UIWindow] {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).filter { !$0.isHidden && $0.alpha > 0 && $0.bounds.width > 1 }
            .sorted { $0.windowLevel.rawValue > $1.windowLevel.rawValue || ($0.windowLevel == $1.windowLevel && $0.isKeyWindow) }
    }

    // MARK: the tree

    private static func nodes(of window: UIWindow) -> ([Node], String?) {
        var walk = Walk(window: window)
        let kids = children(window, depth: 0, walk: &walk)
        return (kids, walk.cut)
    }

    /// What stands under `o` in the accessibility tree: its elements when it is a container that lists them (SwiftUI's
    /// hosting views do), else its subviews.
    private static func children(_ o: NSObject, depth: Int, walk: inout Walk) -> [Node] {
        guard depth < maxDepth else { walk.cut = "cut at depth \(maxDepth)"; return [] }
        var items: [NSObject] = []
        if let list = o.accessibilityElements as? [NSObject] {
            items = list
        } else if o.accessibilityElementCount() != NSNotFound, o.accessibilityElementCount() > 0 {
            items = (0..<o.accessibilityElementCount()).compactMap { o.accessibilityElement(at: $0) as? NSObject }
        } else if let v = o as? UIView {
            // Front to back as a reader meets them: subviews are back to front.
            items = v.subviews
        }
        var out: [Node] = []
        for item in items {
            if walk.nodes >= maxNodes { walk.cut = "cut at \(maxNodes) elements"; break }
            if Date() > walk.deadline { walk.cut = "cut after \(maxSeconds) s"; break }
            if let v = item as? UIView, v.isHidden || v.alpha < 0.01 || v.accessibilityElementsHidden { continue }
            if item.accessibilityElementsHidden { continue }
            out += node(item, depth: depth + 1, walk: &walk)
        }
        return out
    }

    /// The element as a node, or, for a container that names nothing, its children in its place.
    private static func node(_ o: NSObject, depth: Int, walk: inout Walk) -> [Node] {
        walk.nodes += 1
        let kids = o.isAccessibilityElement ? [] : children(o, depth: depth, walk: &walk)
        let label = o.accessibilityLabel ?? ""
        let value = o.accessibilityValue ?? ""
        let t = o.accessibilityTraits
        let named: String? = {
            switch o {
            case is UITextField: return "TextField"
            case is UITextView: return "TextView"
            case is UIScrollView: return "ScrollView"
            case is UINavigationBar: return "NavigationBar"
            case is UIToolbar: return "Toolbar"
            case is UITabBar: return "TabBar"
            case is UISwitch: return "Switch"
            default: return nil
            }
        }()
        let role: String
        if let named { role = named }
        else if t.contains(.searchField) { role = "SearchField" }
        else if t.contains(.button) { role = "Button" }
        else if t.contains(.link) { role = "Link" }
        else if t.contains(.header) { role = "Heading" }
        else if t.contains(.adjustable) { role = "Adjustable" }
        else if t.contains(.image) { role = "Image" }
        else if t.contains(.staticText) { role = "Text" }
        else { role = o.isAccessibilityElement ? "Element" : "Group" }
        // A container that says nothing of its own is a level of the tree, not a line (as on the Mac).
        if !o.isAccessibilityElement, named == nil, label.isEmpty, value.isEmpty { return kids }
        // An element with no place of its own gives CGRect.null (an infinite origin) or CGRect.infinite (±1e308, finite
        // to the letter): Int() of either ended the app (crashes of 2026-12-16). Such a one has an empty frame and is
        // «offscreen» below.
        let placed = walk.window.convert(o.accessibilityFrame, from: nil)
        let frame = [placed.minX, placed.minY, placed.width, placed.height].allSatisfy { abs($0) < 1e6 } ? placed : .zero
        var flags: [String] = []
        if t.contains(.selected) { flags.append("selected") }
        if t.contains(.notEnabled) { flags.append("disabled") }
        if (o as? UIResponder)?.isFirstResponder == true { flags.append("focused") }
        if frame.isEmpty || !frame.intersects(walk.window.bounds) { flags.append("offscreen") }
        if let id = (o as? UIAccessibilityIdentification)?.accessibilityIdentifier, !id.isEmpty { flags.append("id=" + id) }
        return [Node(role: role, label: label, value: value, frame: frame, flags: flags, children: kids)]
    }

    static func text(full: Bool) -> String {
        var out = ""
        var found = false
        for (i, w) in windows.enumerated() {
            let (kids, cut) = nodes(of: w)
            if !kids.isEmpty { found = true }
            let b = w.bounds
            var head = "window \(i + 1): \(quoted(w.windowScene?.title ?? "")) \(Int(b.width))×\(Int(b.height))"
            if w.isKeyWindow { head += " key" }
            head += " " + UIApplication.shared.applicationState.word
            if let cut { head += " (" + cut + ")" }
            out += head + "\n"
            for k in kids { line(k, indent: 1, full: full, into: &out) }
        }
        if out.isEmpty { return "No window is shown.\n" }
        // SwiftUI makes its accessibility elements only while something reads them (VoiceOver, Voice Control, a UI test):
        // on a person's own device there is usually nothing to list (iPhone and iPad, 2026-12-16 and 17).
        return found ? out : out + "No elements: SwiftUI lists them only while an accessibility service or a UI test runs. Use shot.\n"
    }

    private static func line(_ n: Node, indent: Int, full: Bool, into out: inout String) {
        var s = String(repeating: "  ", count: indent) + n.role
        if !n.label.isEmpty { s += " " + quoted(cut(n.label, full: full)) }
        if !n.value.isEmpty { s += " = " + quoted(cut(n.value, full: full)) }
        let f = n.frame
        s += " [\(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))×\(Int(f.height))]"
        if !n.flags.isEmpty { s += " " + n.flags.joined(separator: " ") }
        out += s + "\n"
        for c in n.children { line(c, indent: indent + 1, full: full, into: &out) }
    }

    private static func cut(_ s: String, full: Bool) -> String {
        let one = s.replacingOccurrences(of: "\n", with: "⏎")
        return full || one.count <= valueCut ? one : String(one.prefix(valueCut)) + "… (\(s.count) characters)"
    }

    private static func quoted(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\\\"") + "\"" }

    static func json() -> String {
        func object(_ n: Node) -> [String: Any] {
            var o: [String: Any] = ["role": n.role, "frame": [n.frame.minX, n.frame.minY, n.frame.width, n.frame.height]]
            if !n.label.isEmpty { o["label"] = n.label }
            if !n.value.isEmpty { o["value"] = n.value }
            if !n.flags.isEmpty { o["flags"] = n.flags }
            if !n.children.isEmpty { o["children"] = n.children.map(object) }
            return o
        }
        let list = windows.map { w -> [String: Any] in
            let (kids, cut) = nodes(of: w)
            var o: [String: Any] = ["title": w.windowScene?.title ?? "", "frame": [0, 0, w.bounds.width, w.bounds.height],
                                    "key": w.isKeyWindow, "children": kids.map(object)]
            if let cut { o["cut"] = cut }
            return o
        }
        let d = (try? JSONSerialization.data(withJSONObject: list, options: [.prettyPrinted, .withoutEscapingSlashes])) ?? Data("[]".utf8)
        return String(decoding: d, as: UTF8.self)
    }

    // MARK: the picture

    /// The key window (sheets and alerts included: SwiftUI presents them in it) drawn as the screen shows it, at the
    /// screen's scale, as PNG.
    static func png() -> Data? {
        guard let w = windows.first(where: \.isKeyWindow) ?? windows.first else { return nil }
        let format = UIGraphicsImageRendererFormat(for: w.traitCollection)
        format.opaque = true
        return UIGraphicsImageRenderer(bounds: w.bounds, format: format).pngData { _ in
            _ = w.drawHierarchy(in: w.bounds, afterScreenUpdates: false)
        }
    }

    /// The answer to the Mac's `debug` frame: `debugged` with the text or the picture, or an error, under its req.
    static func answer(_ f: Frame) -> Frame {
        guard UIApplication.shared.applicationState == .active else {
            return .error("Ambo is not in front", req: f.req)
        }
        var r = Frame(.debugged)
        r.req = f.req
        switch f.text {
        case "tree": r.text = text(full: false)
        case "tree-full": r.text = text(full: true)
        case "tree-json": r.text = json()
        case "shot":
            guard let d = png() else { return .error("no window is shown", req: f.req) }
            r.bytes = d
        default: return .error("not a request this build knows", req: f.req)
        }
        return r
    }
}

private extension UIApplication.State {
    var word: String {
        switch self {
        case .active: return "active"
        case .inactive: return "inactive"
        case .background: return "background"
        @unknown default: return "unknown"
        }
    }
}
#endif
