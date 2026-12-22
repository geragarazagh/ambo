import AppKit
import AVFoundation
import MediaPlayer

// A sound in an answer: the Markdown image syntax around a local audio file, «![title](/path/file.mp3)», becomes a
// row that plays where it stands, as a picture is shown where it stands. Why: to compare voices or takes the person
// listens right beside the words about each, without another app. One sound at a time: a row started stops the other.
// The speed is one for all rows and is remembered. The sound is a Now Playing item of the system, so the media keys
// and Control Center hold it when its row is scrolled away or another chat is open.

enum AudioFile {
    static func timeText(_ seconds: Double) -> String {
        let s = seconds.isFinite ? max(0, Int(seconds.rounded(.down))) : 0
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }

    static func rateText(_ rate: Float) -> String { "\(rate.formatted(.number.precision(.fractionLength(0...2))))×" }
}

// MARK: - The player

@MainActor
final class AudioPlayback {
    static let shared = AudioPlayback()
    static let rates: [Float] = [1, 1.25, 1.5, 1.75, 2]
    // nosemgrep (the name of a settings key, not a secret)
    private static let rateKey = "audioRate"

    /// The file in the player, playing or paused; nil when none.
    private(set) var path: String?
    private(set) var playing = false
    private var title = ""
    private var player: AVPlayer?
    private var ticker: Any?
    private var ended: (any NSObjectProtocol)?
    private var commandsReady = false
    /// Where each file was left, so going back to a row goes on from there.
    private var positions: [String: Double] = [:]
    private var durations: [String: Double] = [:]
    private let rows = NSHashTable<AudioRowView>.weakObjects()

    /// Silent in tests: a simulator or a test copy plays through the speakers of whoever sits at the Mac.
    var volume: Float = TestBuild.on ? 0 : 1 { didSet { player?.volume = volume } }

    var rate: Float {
        get {
            let r = UserDefaults.standard.float(forKey: Self.rateKey)
            return Self.rates.contains(r) ? r : 1
        }
        set {
            // nosemgrep (a setting of the app, not sensitive data)
            UserDefaults.standard.set(newValue, forKey: Self.rateKey)
            player?.defaultRate = newValue
            if playing { player?.rate = newValue }
            changed()
        }
    }

    func add(_ row: AudioRowView) { rows.add(row) }

    func position(of path: String) -> Double {
        if path == self.path, let t = player?.currentTime().seconds, t.isFinite { return t }
        return positions[path] ?? 0
    }

    func duration(of path: String) -> Double? { durations[path] }

    /// The length is read off the main thread, once for each version of the file.
    func readDuration(_ path: String) {
        Task {
            let asset = Self.asset(path), stamp = FileStamp.of(path)
            // Written on meanwhile: the length is of neither version, and the watch asks again.
            guard let d = try? await asset.load(.duration).seconds, d.isFinite, d > 0, FileStamp.of(path) == stamp else { return }
            durations[path] = d
            changed()
        }
    }

    func forget(_ path: String) {
        durations[path] = nil
        if path == self.path { stop() }   // which keeps the place
        positions[path] = nil
    }

    func toggle(_ path: String, title: String) {
        if path == self.path, playing { pause() } else { play(path, title: title) }
    }

    func play(_ path: String, title: String) {
        if path != self.path {
            let start = positions[path] ?? 0
            stop()
            let item = AVPlayerItem(asset: Self.asset(path))
            item.audioTimePitchAlgorithm = .timeDomain   // speech stays clean at 2×
            let p = AVPlayer(playerItem: item)
            p.volume = volume
            player = p
            self.path = path
            self.title = title
            if start > 0 { p.seek(to: Self.time(start), toleranceBefore: .zero, toleranceAfter: .zero) }
            ticker = p.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { _ in
                MainActor.assumeIsolated { AudioPlayback.shared.tick() }
            }
            ended = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item,
                                                           queue: .main) { _ in
                MainActor.assumeIsolated { AudioPlayback.shared.finished() }
            }
        }
        MediaTurn.take(self) { $0.pause() }
        player?.defaultRate = rate
        player?.play()
        playing = true
        prepareCommands()
        changed()
        // A file AVFoundation cannot play never ends either, and its row stood as playing for good.
        Task {
            let plays = (try? await Self.asset(path).load(.isPlayable)) ?? false
            if !plays, path == self.path, playing { pause() }
        }
    }

    func pause() {
        player?.pause()
        playing = false
        changed()
    }

    func seek(_ path: String, to seconds: Double) {
        positions[path] = seconds
        if path == self.path { player?.seek(to: Self.time(seconds), toleranceBefore: .zero, toleranceAfter: .zero) }
        changed()
    }

    /// Lets the file go; its place is kept.
    private func stop() {
        if let path { positions[path] = position(of: path) }
        player?.pause()
        if let ticker { player?.removeTimeObserver(ticker) }
        if let ended { NotificationCenter.default.removeObserver(ended) }
        ticker = nil
        ended = nil
        player = nil
        path = nil
        playing = false
        changed()
    }

    private func finished() {
        guard let path else { return }
        stop()
        positions[path] = nil
        changed()
    }

    private func tick() {
        for row in rows.allObjects where row.path == path { row.showTime() }
    }

    private func changed() {
        for row in rows.allObjects { row.refresh() }
        nowPlaying()
    }

    private static func asset(_ path: String) -> AVURLAsset {
        // An mp3 of variable bitrate tells its true length and places only when read exactly.
        AVURLAsset(url: URL(fileURLWithPath: path), options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    }

    private static func time(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: 600) }

    // MARK: Now Playing

    private func nowPlaying() {
        guard !TestBuild.on, commandsReady else { return }
        let center = MPNowPlayingInfoCenter.default()
        guard let path else {
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            return
        }
        center.nowPlayingInfo = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyPlaybackDuration: durations[path] ?? 0,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position(of: path),
            MPNowPlayingInfoPropertyPlaybackRate: playing ? Double(rate) : 0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: Double(rate),
        ]
        center.playbackState = playing ? .playing : .paused
    }

    /// The system calls these on a queue of its own.
    private func prepareCommands() {
        guard !commandsReady, !TestBuild.on else { return }
        commandsReady = true
        let c = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ run: @escaping @MainActor @Sendable (AudioPlayback) -> Void) {
            command.addTarget { @Sendable _ in
                Task { @MainActor in run(.shared) }
                return .success
            }
        }
        on(c.playCommand) { p in if let path = p.path { p.play(path, title: p.title) } }
        on(c.pauseCommand) { $0.pause() }
        on(c.togglePlayPauseCommand) { p in if let path = p.path { p.toggle(path, title: p.title) } }
        c.changePlaybackPositionCommand.addTarget { @Sendable event in
            guard let t = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime else { return .commandFailed }
            Task { @MainActor in
                let p = AudioPlayback.shared
                if let path = p.path { p.seek(path, to: t) }
            }
            return .success
        }
    }
}

// MARK: - The row

final class AudioAttachment: TranscriptAttachment {
    let path: String
    @MainActor let stamp: FileStamp?
    @MainActor let title: String
    @MainActor let context: TranscriptContext
    private let scale: CGFloat

    @MainActor init(path: String, title: String, stamp: FileStamp?, context: TranscriptContext) {
        self.path = path
        self.title = title.isEmpty ? ((path as NSString).lastPathComponent as NSString).deletingPathExtension : title
        self.stamp = stamp
        self.context = context
        scale = context.bodySize / 15
        super.init(data: nil, ofType: nil)
        diagFollow(kind: "audio", context: context, files: 1)
    }

    required init?(coder: NSCoder) { fatalError("AudioAttachment is never archived") }

    override func size(forWidth width: CGFloat) -> CGSize {
        CGSize(width: floor(min(width, 440 * scale)), height: floor(44 * scale))
    }

    @MainActor override func makeView() -> NSView { AudioRowView(attachment: self) }
}

@MainActor
final class AudioRowView: NSView {
    private weak var attachment: AudioAttachment?
    let path: String
    private let scale: CGFloat
    let button = NSButton()
    let slider = NSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    let time = NSTextField(labelWithString: "")
    let speed = NSPopUpButton(frame: .zero, pullsDown: false)
    /// The name, shown once the file is gone and there is nothing to play.
    let name = NSTextField(labelWithString: "")
    private var present = true
    private var downAt: NSPoint?

    init(attachment: AudioAttachment) {
        self.attachment = attachment
        path = attachment.path
        scale = attachment.context.bodySize / 15
        super.init(frame: .zero)
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleNone
        button.contentTintColor = .controlAccentColor
        button.target = self
        button.action = #selector(toggle)
        slider.isContinuous = true
        slider.controlSize = .small
        slider.target = self
        slider.action = #selector(slide)
        slider.setAccessibilityLabel("Position")
        time.font = .monospacedDigitSystemFont(ofSize: 12 * scale, weight: .regular)
        time.textColor = .secondaryLabelColor
        time.alignment = .right
        speed.isBordered = false
        speed.font = .monospacedDigitSystemFont(ofSize: 12 * scale, weight: .medium)
        (speed.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        speed.addItems(withTitles: AudioPlayback.rates.map(AudioFile.rateText))
        speed.target = self
        speed.action = #selector(pickSpeed)
        speed.setAccessibilityLabel("Speed")
        name.font = .systemFont(ofSize: 13 * scale)
        name.textColor = .secondaryLabelColor
        name.lineBreakMode = .byTruncatingMiddle
        name.stringValue = attachment.title
        for v in [button, slider, time, speed, name] as [NSView] { addSubview(v) }
        toolTip = attachment.title
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(attachment.title)
        stamp = FileStamp.of(path)
        AudioPlayback.shared.add(self)
        AudioPlayback.shared.readDuration(path)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("AudioRowView is never archived") }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let h = bounds.height, pad = 8 * scale, side = 30 * scale
        button.frame = NSRect(x: pad, y: (h - side) / 2, width: side, height: side)
        let speedW = ceil(("1.75×" as NSString).size(withAttributes: [.font: speed.font!]).width) + 18
        let speedH = speed.intrinsicContentSize.height
        speed.frame = NSRect(x: bounds.maxX - pad - speedW, y: (h - speedH) / 2, width: speedW, height: speedH)
        // As wide as the text gets, so that the slider does not move under the pointer as the seconds go.
        let length = AudioFile.timeText(AudioPlayback.shared.duration(of: path) ?? 0)
        let timeW = ceil(("\(length) / \(length)" as NSString).size(withAttributes: [.font: time.font!]).width) + 6
        let timeH = time.intrinsicContentSize.height
        time.frame = NSRect(x: speed.frame.minX - timeW - 2 * scale, y: (h - timeH) / 2, width: timeW, height: timeH)
        let sliderH = slider.intrinsicContentSize.height, x = button.frame.maxX + pad
        slider.frame = NSRect(x: x, y: (h - sliderH) / 2, width: max(20, time.frame.minX - 6 * scale - x), height: sliderH)
        let nameH = name.intrinsicContentSize.height
        name.frame = NSRect(x: x, y: (h - nameH) / 2, width: max(20, bounds.maxX - pad - x), height: nameH)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        attachment?.diag(window == nil ? "row.detach" : "row.attach")
        guard window != nil else { FileWatch.shared.unwatch(self); return }
        FileWatch.shared.watch([path], by: self) { [weak self] _ in self?.fileChanged() }
        // Written again while the row was off the screen: the old take played.
        if FileStamp.of(path) != stamp { fileChanged() } else { refresh() }
    }
    private var stamp: FileStamp?

    /// Written again: its length is read anew and it starts from the beginning. Gone: the row stays, greyed.
    private func fileChanged() {
        stamp = FileStamp.of(path)
        AudioPlayback.shared.forget(path)
        AudioPlayback.shared.readDuration(path)
        refresh()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let radius = min(bounds.height / 2, 12 * scale)
        context.addPath(CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil))
        context.setFillColor(NSColor.quaternarySystemFill.cgColor)
        context.fillPath()
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    /// What the player says now: the button, the place, the length, the speed.
    func refresh() {
        present = FileStamp.of(path) != nil
        let player = AudioPlayback.shared, on = player.path == path && player.playing
        button.image = NSImage(systemSymbolName: on ? "pause.circle.fill" : "play.circle.fill", accessibilityDescription: on ? "Pause" : "Play")?
            .withSymbolConfiguration(.init(pointSize: 26 * scale, weight: .regular))
        button.setAccessibilityLabel(on ? "Pause" : "Play")
        for c in [button, slider, speed] as [NSControl] { c.isEnabled = present }
        speed.selectItem(withTitle: AudioFile.rateText(player.rate))
        for c in [slider, speed, time] as [NSView] { c.isHidden = !present }
        name.isHidden = present
        showTime()
        needsLayout = true
    }

    func showTime() {
        let player = AudioPlayback.shared
        let length = player.duration(of: path), now = min(player.position(of: path), length ?? .infinity)
        if let length, length > 0 { slider.doubleValue = now / length } else { slider.doubleValue = 0 }
        time.stringValue = length.map { "\(AudioFile.timeText(now)) / \(AudioFile.timeText($0))" } ?? ""
    }

    @objc private func toggle() {
        guard present, let attachment else { return }
        AudioPlayback.shared.toggle(path, title: attachment.title)
    }

    @objc private func slide() {
        guard let length = AudioPlayback.shared.duration(of: path) else { return }
        AudioPlayback.shared.seek(path, to: slider.doubleValue * length)
    }

    @objc private func pickSpeed() {
        let i = speed.indexOfSelectedItem
        guard AudioPlayback.rates.indices.contains(i) else { return }
        AudioPlayback.shared.rate = AudioPlayback.rates[i]
    }

    // The row's own ground: a drag carries the file out, as a picture does; a right click gives the file's menu.
    override func mouseDown(with event: NSEvent) { downAt = event.locationInWindow }
    override func mouseUp(with event: NSEvent) { downAt = nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDragged(with event: NSEvent) {
        guard present, let start = downAt,
              hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) > 3 else { return }
        downAt = nil
        let icon = NSWorkspace.shared.icon(forFile: path), p = convert(event.locationInWindow, from: nil)
        FileDrag.begin(path, from: self, event: event, frame: NSRect(x: p.x - 16, y: p.y - 16, width: 32, height: 32), image: icon)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let attachment else { return super.menu(for: event) }
        let path = path
        return FileMenu.make(path: path, preview: { [weak attachment] in attachment?.context.preview([path], index: 0) }, save: true)
    }
}

extension AudioRowView: NSDraggingSource {
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        FileDrag.operation(context)
    }
}

/// One thing sounds at a time, a sound or a film: whoever starts stops the one before.
@MainActor
enum MediaTurn {
    private weak static var holder: AnyObject?
    private static var stop: (() -> Void)?

    static func take<T: AnyObject>(_ who: T, stop: @escaping @MainActor (T) -> Void) {
        if holder !== who { self.stop?() }
        holder = who
        self.stop = { [weak who] in if let who { stop(who) } }
    }
}
