// Test copies only (TEST=1 build, AMBO_OFFSCREEN=1): every window of the copy lives far outside every screen, so a
// scripted check never shows on the user's screen, and `ambo-cli shot PNG` draws the copy's
// windows (with their sheets and popovers) into a picture from the views themselves, because the system's window
// capture (`screencapture -l`, ScreenCaptureKit) gives nothing for a window off every screen (measured).
// In a normal build `offscreen` is false; `shot` there gives the picture to the command, which writes the file itself
// (CLI.swift).
import AppKit

enum TestShot {
    @MainActor static let offscreen = TestBuild.on && ProcessInfo.processInfo.environment["AMBO_OFFSCREEN"] == "1"
    /// Far below any arrangement of displays; x stays 0 because AppKit pulls a popover's x back onto a screen (its y
    /// it leaves), so the popover stays beside its window and out of sight too (measured).
    static let origin = NSPoint(x: 0, y: -20_000)

    /// Draws the copy's visible windows into one PNG file; the fault in words, or nil.
    @MainActor static func shot(to path: String) -> String? {
        switch png() {
        case .failure(let e): return e.message
        case .success(let d):
            do { try d.write(to: URL(fileURLWithPath: path)) } catch { return error.localizedDescription }
            return nil
        }
    }

    struct Fault: Error { var message: String }

    /// The app's visible windows, back to front at their places, as one PNG at the screens' scale: drawn from the
    /// views themselves, so nothing shows on a screen and no Screen Recording permission is involved.
    @MainActor static func png() -> Result<Data, Fault> {
        // Popovers and sheets are not in orderedWindows: they go on top of the window they belong to.
        let ordered = Array(NSApp.orderedWindows.reversed())
        let windows = (ordered + NSApp.windows.filter { w in !ordered.contains { $0 === w } })
            .filter { $0.isVisible && $0.frame.width > 1 }
        guard !windows.isEmpty else { return .failure(Fault(message: "No window is shown.")) }
        let union = windows.map(\.frame).reduce(windows[0].frame) { $0.union($1) }
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(union.width * scale),
                                         pixelsHigh: Int(union.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                                         bitsPerPixel: 0) else { return .failure(Fault(message: "No bitmap.")) }
        rep.size = union.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        for w in windows {
            guard let v = w.contentView?.superview ?? w.contentView else { continue }
            v.layoutSubtreeIfNeeded()
            guard let part = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
            v.cacheDisplay(in: v.bounds, to: part)
            let at = NSRect(x: w.frame.minX - union.minX, y: w.frame.minY - union.minY, width: w.frame.width, height: w.frame.height)
            // An opaque window's background under its views, as on screen; a popover or sheet draws its own.
            if w.isOpaque {
                w.backgroundColor.setFill()
                at.fill()
            }
            part.draw(in: at, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let png = rep.representation(using: .png, properties: [:]) else { return .failure(Fault(message: "No PNG.")) }
        return .success(png)
    }
}

/// The app's windows: an ordinary NSWindow, kept beyond every screen in a test copy with AMBO_OFFSCREEN.
final class AppWindow: NSWindow {
    // A copy kept off every screen is also kept out of Mission Control, App Exposé, ⌘` and the Window menu: a window
    // ordered in on no screen is still listed there, as an empty pane where a click lands on nothing.
    // .transient is AppKit's documented «hidden by Exposé»; it replaces the .fullScreenPrimary the
    // controllers ask for (a test copy never goes full screen).
    override var collectionBehavior: NSWindow.CollectionBehavior {
        get { super.collectionBehavior }
        set { super.collectionBehavior = TestShot.offscreen ? [.transient, .ignoresCycle] : newValue }
    }

    // Every window of the app comes through here (convenience inits included), so Settings and Usage get it too.
    override init(contentRect: NSRect, styleMask style: NSWindow.StyleMask, backing: NSWindow.BackingStoreType,
                  defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: style, backing: backing, defer: flag)
        if TestShot.offscreen { collectionBehavior = [] }
    }

    // Rewind (Rewind.swift): the main window drew, so a frame of the last minute is due. While rewind is off this is
    // the whole of its cost: one Bool read per display pass.
    override func displayIfNeeded() {
        if TestBuild.on, Rewind.armed, ProcessInfo.processInfo.environment["AMBO_REWIND_WHY"] != nil, let root = contentView?.superview {
            var dirty: [String] = []
            func walk(_ l: CALayer) {
                if l.needsDisplay() || l.needsLayout() { dirty.append("\(l.delegate.map { "\(type(of: $0))" } ?? "\(type(of: l))")\(l.needsDisplay() ? "" : "(layout)")") }
                l.sublayers?.forEach(walk)
            }
            if let l = root.layer { walk(l) }
            Diag.log("rewind.why", ["views": dirty, "vnd": viewsNeedDisplay, "crumb": Diag.crumb])
        }
        super.displayIfNeeded()
        if Rewind.armed, self === (NSApp.delegate as? AppDelegate)?.main?.window { Rewind.shared.changed() }
    }

    override var isExcludedFromWindowsMenu: Bool {
        get { TestShot.offscreen || super.isExcludedFromWindowsMenu }
        set { super.isExcludedFromWindowsMenu = newValue }
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        TestShot.offscreen ? NSRect(origin: TestShot.origin, size: frameRect.size) : super.constrainFrameRect(frameRect, to: screen)
    }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        super.setFrame(TestShot.offscreen ? NSRect(origin: TestShot.origin, size: frameRect.size) : frameRect, display: flag)
    }

    override func setFrameOrigin(_ point: NSPoint) { super.setFrameOrigin(TestShot.offscreen ? TestShot.origin : point) }

    override func setFrame(_ frameRect: NSRect, display displayFlag: Bool, animate animateFlag: Bool) {
        super.setFrame(TestShot.offscreen ? NSRect(origin: TestShot.origin, size: frameRect.size) : frameRect, display: displayFlag,
                       animate: animateFlag)
    }
}
