// The sidebar's width logic (WindowGeometry): counted in title characters, a third of the window at most, never the
// whole chat's room, one magnet at the ideal width. Chrome and character width are the ones measured on macOS 27 (119 pt
// and 7.02 pt); the checks hold the logic, not these figures.
import AppKit

@main enum GeometryHarness {
    nonisolated(unsafe) static var failed = 0
    static func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        print((ok ? "ok   " : "FAIL ") + name + (detail.isEmpty ? "" : "  (" + detail + ")"))
        if !ok { failed += 1 }
    }

    static func main() {
        let cw: CGFloat = 7.02, chrome: CGFloat = 119
        let s = WindowGeometry.sidebarWidths(charWidth: cw, chrome: chrome)
        print("widths min=\(s.min) ideal=\(s.ideal) max=\(s.max)")
        let chars = { (w: CGFloat) in Int((w - chrome) / cw) }
        check("narrowest shows about 12-15 title characters", (12...15).contains(chars(s.min)), "\(chars(s.min))")
        check("ideal holds a 3-5 word title (~24)", (22...26).contains(chars(s.ideal)), "\(chars(s.ideal))")
        check("min < ideal < max", s.min < s.ideal && s.ideal < s.max)
        check("min near Notes' 200-260 floor", (200...260).contains(s.min), "\(s.min)")
        check("max no wider than Telegram's 540", s.max <= 540, "\(s.max)")

        let pane: CGFloat = 796, d: CGFloat = 1
        // Maximum: a third of the window, the whole chat's room, the cap; never under the minimum.
        check("wide window: the cap", WindowGeometry.sidebarMaximum(window: 2560, pane: pane, divider: d, widths: s) == s.max)
        check("his 1728 window: a third, 576 -> cap 540", WindowGeometry.sidebarMaximum(window: 1728, pane: pane, divider: d, widths: s) == min(s.max, 576))
        check("1200 window: a third (400)", WindowGeometry.sidebarMaximum(window: 1200, pane: pane, divider: d, widths: s) == min(400, 1200 - pane - d))
        check("narrowest window: never under min", WindowGeometry.sidebarMaximum(window: pane + d + s.min - 30, pane: pane, divider: d, widths: s) == s.min)

        // Magnet: within the radius of the ideal lands on it, outside it stays; not when the ideal does not fit.
        let r = WindowGeometry.sidebarSnapRadius
        check("snap inside radius", WindowGeometry.sidebarSnap(s.ideal - r, widths: s, maximum: s.max) == s.ideal
              && WindowGeometry.sidebarSnap(s.ideal + r, widths: s, maximum: s.max) == s.ideal)
        check("free outside radius", WindowGeometry.sidebarSnap(s.ideal - r - 1, widths: s, maximum: s.max) == s.ideal - r - 1
              && WindowGeometry.sidebarSnap(s.ideal + r + 1, widths: s, maximum: s.max) == s.ideal + r + 1)
        check("no snap past the maximum", WindowGeometry.sidebarSnap(s.ideal - 3, widths: s, maximum: s.ideal - 5) == s.ideal - 3)
        check("below min left to AppKit's fold", WindowGeometry.sidebarSnap(s.min / 2 - 1, widths: s, maximum: s.max) == s.min / 2 - 1)

        // First window: the ideal sidebar fits beside the whole chat, and within a third.
        let fw = WindowGeometry.firstWidth(pane: pane, divider: d, widths: s)
        check("first window holds the ideal sidebar", WindowGeometry.sidebarMaximum(window: fw, pane: pane, divider: d, widths: s) >= s.ideal, "\(fw)")
        check("first window stays near 1080", fw <= 1080 + 20, "\(fw)")
        let m = WindowGeometry.minimum(paneWidth: pane, paneHeight: 300, sidebar: s.min, divider: d, visible: NSSize(width: 1470, height: 919))
        check("window minimum = whole chat + narrowest sidebar", m.width == pane + d + s.min, "\(m.width)")
        print(failed == 0 ? "ALL OK" : "\(failed) FAILED")
        exit(failed == 0 ? 0 : 1)
    }
}
