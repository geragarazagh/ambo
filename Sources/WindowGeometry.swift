// Window sizes worked out from the screen's visible area and the content, never from numbers measured on one Mac
// (no fixed pixel sizes). Pure functions, so a script can check them for any screen.
import AppKit

enum WindowGeometry {
    /// The sidebar's widths, counted in characters of a chat's title, measured as about 12 characters at its
    /// narrowest and about 35 at its widest (the old maximum stopped at 360 in a 1728 pt window). At
    /// the narrowest a title shows its start (Notes keeps its folders to 200 pt), by default a whole 3-5 word Haiku title
    /// reads, at the widest a long title and its preview have the room Telegram gives its chat list (540). Within that
    /// the sidebar takes at most a third of the window (Notes' columns go folders < list < note) and never the room of
    /// the whole reading column. Measured 2026-12-09 on macOS 27: Notes folders 200-300 and list 200-500, Telegram
    /// Desktop 260-540 (its source), Messages' list 400, AppKit's sidebar default 144 to an automatic 250.
    static let sidebarChars = (min: 14, ideal: 24, max: 60)
    /// Within this distance of the ideal width a drag lands on it: the one magnet inside the range, so the width a
    /// title reads whole at is found again by hand. Notes and Telegram stop hard at their ends and fold the column away
    /// below half its minimum; the same fold is AppKit's for a sidebar item and is kept.
    static let sidebarSnapRadius: CGFloat = 10

    struct SidebarWidths: Equatable, Sendable {
        var min: CGFloat
        var ideal: CGFloat
        var max: CGFloat
    }

    /// The three widths from the title font's average character and the row's other parts (insets, gap, the time).
    static func sidebarWidths(charWidth: CGFloat, chrome: CGFloat) -> SidebarWidths {
        func w(_ n: Int) -> CGFloat { (chrome + CGFloat(n) * charWidth).rounded() }
        return SidebarWidths(min: w(sidebarChars.min), ideal: w(sidebarChars.ideal), max: w(sidebarChars.max))
    }

    /// The counted widths moved to another default: the narrowest and the widest keep their proportion to it.
    static func sidebarWidths(_ s: SidebarWidths, ideal: CGFloat) -> SidebarWidths {
        let k = ideal / s.ideal
        return SidebarWidths(min: (s.min * k).rounded(), ideal: ideal.rounded(), max: (s.max * k).rounded())
    }

    /// Where a dragged divider stops: on the ideal width when within the radius of it and the window has room for it;
    /// anywhere else as AppKit placed it (its bounds, and the fold below half the minimum, stay AppKit's).
    static func sidebarSnap(_ proposed: CGFloat, widths s: SidebarWidths, maximum: CGFloat) -> CGFloat {
        abs(proposed - s.ideal) <= sidebarSnapRadius && s.ideal <= maximum ? s.ideal : proposed
    }

    /// The widest the sidebar may be in a window this wide: a third of the window, and never more than what is left
    /// beside the narrowest whole chat; never less than the minimum (the window's own minimum keeps that much room).
    static func sidebarMaximum(window: CGFloat, pane: CGFloat, divider: CGFloat, widths s: SidebarWidths) -> CGFloat {
        Swift.max(s.min, Swift.min(s.max, (window / 3).rounded(.down), (window - pane - divider).rounded(.down)))
    }

    /// The first window's width: the settled width, or wider by what the ideal sidebar needs beside the whole chat.
    static func firstWidth(pane: CGFloat, divider: CGFloat, widths s: SidebarWidths) -> CGFloat {
        Swift.max(firstSize.width, pane + divider + s.ideal, (3 * s.ideal).rounded(.up))
    }

    /// The margin a tiled window keeps from the screen's edges, so the first window never touches them.
    static let screenMargin: CGFloat = 8
    /// Air on each side of the reading column in the first window.
    static let columnAir: CGFloat = 72

    /// The first main window, the settled size.
    static let firstSize = NSSize(width: 1080, height: 740)

    /// The narrowest chat pane: the whole reading column at 100 % with its side margins, or what the composer needs,
    /// whichever is wider.
    static func paneMinimumWidth(column: CGFloat, margin: CGFloat, pane: CGFloat) -> CGFloat {
        max(pane, column + 2 * margin).rounded(.up)
    }

    /// The smallest main window: the narrowest whole pane, with the narrowest sidebar beside it when the sidebar is
    /// shown; as high as a few lines over the composer, under the toolbar. Never more than the screen.
    static func minimum(paneWidth: CGFloat, paneHeight: CGFloat, sidebar: CGFloat?, divider: CGFloat, visible: NSSize) -> NSSize {
        let w = paneWidth + (sidebar.map { $0 + divider } ?? 0)
        return NSSize(width: min(w, visible.width).rounded(.up), height: min(paneHeight + toolbarHeight, visible.height).rounded(.up))
    }

    /// The unified toolbar's height on macOS 26 and later (52 pt), the top of the pane under it.
    static let toolbarHeight: CGFloat = 52

    /// The first main window: `firstSize`, cut to the visible area less a margin, never below the minimum; centred as
    /// NSWindow.center places a window (a third of the free height above it, two thirds below).
    static func firstFrame(visible v: NSRect, minimum: NSSize, width: CGFloat = firstSize.width) -> NSRect {
        let w = max(minimum.width, min(width, v.width - 2 * screenMargin)).rounded()
        let h = max(minimum.height, min(firstSize.height, v.height - 2 * screenMargin)).rounded()
        return NSRect(x: (v.midX - w / 2).rounded(), y: (v.minY + (v.height - h) * 2 / 3).rounded(), width: w, height: h)
    }

    /// A chat in a window of its own: the column with air, as tall as the main window, cascaded from it.
    static func standaloneSize(column: CGFloat, minimumPane: NSSize, visible v: NSRect) -> NSSize {
        let w = max(minimumPane.width, min(column + 2 * columnAir, v.width - 2 * screenMargin))
        let h = max(minimumPane.height, min((v.height * 0.85).rounded(), v.height - 2 * screenMargin))
        return NSSize(width: w.rounded(), height: h.rounded())
    }
}
