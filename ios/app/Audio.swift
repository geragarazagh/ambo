// A sound in an answer plays where it stands, as on the Mac (Sources/TranscriptAudio.swift): to compare voices the
// person listens beside the words about each. Play fetches the file from the Mac once; one sound at a time, each keeps
// its place, the speed is one for all and remembered. Leaving the app pauses it, and so does leaving the chat it belongs
// to (another chat, the list, New Chat: AmboModel.selectionChanged); a sheet, Quick Look or a scroll over the same chat
// does not, since the chat is still the one in front.
import AVFoundation
import SwiftUI

@MainActor @Observable
final class PhoneAudio {
    static let shared = PhoneAudio()
    static let rates: [Float] = [1, 1.25, 1.5, 1.75, 2]
    // nosemgrep (the name of a settings key, not a secret)
    private nonisolated static let rateKey = "audioRate"

    /// The sound in the player (file and version); nil when none.
    private(set) var key: String?
    private(set) var playing = false
    /// A dictation has the microphone: a sound started now would take the session from it, and what is said after was lost.
    var held = false
    private(set) var positions: [String: Double] = [:]
    private(set) var durations: [String: Double] = [:]
    var rate: Float {
        didSet {
            // nosemgrep (a setting of the app, not sensitive data)
            UserDefaults.standard.set(rate, forKey: Self.rateKey)
            player?.defaultRate = rate
            if playing { player?.rate = rate }
        }
    }
    @ObservationIgnored private var player: AVPlayer?
    /// The sound the person pressed Play on last, while its file comes from the Mac: a slow download of an earlier one
    /// started over the one pressed after it. Pause lets it go too.
    @ObservationIgnored private(set) var asked: String?
    /// The chat of the sound in the player or asked for: leaving it pauses the one and forgets the other.
    @ObservationIgnored private var chat: UUID?
    @ObservationIgnored private var ticker: Any?
    @ObservationIgnored private var watchers: [any NSObjectProtocol] = []

    private init() {
        let r = UserDefaults.standard.float(forKey: Self.rateKey)
        rate = Self.rates.contains(r) ? r : 1
        let nc = NotificationCenter.default
        // A call, another app's sound, the app left: it pauses and says so.
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { n in
            // Only its beginning: the same notification says when it ended, and a sound resumed by hand was paused again.
            guard (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) != AVAudioSession.InterruptionType.ended.rawValue else { return }
            MainActor.assumeIsolated { PhoneAudio.shared.pause() }
        }
        // Headphones pulled out: iOS stops the player itself, and the button said Pause over silence.
        nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { n in
            guard (n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt) == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
            MainActor.assumeIsolated { PhoneAudio.shared.pause() }
        }
        nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { PhoneAudio.shared.pause() }
        }
    }

    /// Play was pressed on `key` in `chat`; its file is on its way from the Mac.
    func ask(_ key: String, in chat: UUID) {
        asked = key
        self.chat = chat
    }

    /// The chat in front changed to `chat` (nil: the list or New Chat). A sound of another chat pauses, as on leaving the
    /// app, and one still downloading for it does not start when its file arrives. On an iPad the list stays beside the
    /// chat and leaves the selection as it was, so only a change of chat comes here with another id.
    func left(for chat: UUID?) {
        guard let mine = self.chat, mine != chat else { return }
        pause()
        self.chat = nil
    }

    func play(_ key: String, url: URL) {
        guard !held else { asked = nil; return }
        if key != self.key {
            let start = positions[key] ?? 0
            stop()
            let item = AVPlayerItem(asset: AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]))
            item.audioTimePitchAlgorithm = .timeDomain   // speech stays clean at 2×
            let p = AVPlayer(playerItem: item)
            player = p
            self.key = key
            if start > 0 { p.seek(to: CMTime(seconds: start, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) }
            ticker = p.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 5), queue: .main) { t in
                MainActor.assumeIsolated { PhoneAudio.shared.tick(t.seconds) }
            }
            watchers = [NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { _ in
                MainActor.assumeIsolated { PhoneAudio.shared.finished() }
            }]
            Task {
                if let d = try? await item.asset.load(.duration).seconds, d.isFinite, d > 0 { durations[key] = d }
            }
        }
        // Heard with the ring switch on silent too: the person pressed Play.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        try? AVAudioSession.sharedInstance().setActive(true)
        player?.defaultRate = rate
        player?.play()
        playing = true
    }

    func pause() {
        asked = nil
        guard playing else { return }
        player?.pause()
        playing = false
        // Another app's music, stopped by the first sound, may go on.
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func seek(_ key: String, to seconds: Double) {
        positions[key] = seconds
        if key == self.key { player?.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) }
    }

    private func tick(_ seconds: Double) { if let key, seconds.isFinite, playing { positions[key] = seconds } }

    private func stop() {
        if let ticker { player?.removeTimeObserver(ticker) }
        watchers.forEach(NotificationCenter.default.removeObserver)
        watchers = []
        ticker = nil
        player?.pause()
        player = nil
        key = nil
        playing = false
    }

    private func finished() {
        let ended = key, next = asked
        pause()
        asked = next   // pressed and still on its way from the Mac
        stop()
        if let ended { positions[ended] = 0 }
    }
}

struct AudioRow: View {
    let file: RemoteFile
    let title: String
    @Environment(AmboModel.self) private var model
    @Environment(\.macChat) private var chat
    @State private var busy = false
    @Environment(\.dynamicTypeSize) private var typeSize

    private var key: String { "\(file.path)|\(file.stamp ?? "")" }

    var body: some View {
        let audio = PhoneAudio.shared
        let on = audio.key == key && audio.playing
        let length = audio.durations[key], now = min(audio.positions[key] ?? 0, length ?? .infinity)
        HStack(spacing: 10) {
            Button { toggle() } label: {
                ZStack {
                    Image(systemName: on ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 32))
                        .foregroundStyle(Color.systemAccent)
                        .opacity(busy ? 0 : 1)
                    if busy { ProgressView() }
                }
            }
            .buttonStyle(.plain)
            .disabled(audio.held && !on)
            .accessibilityLabel(on ? "Pause" : "Play")
            .accessibilityIdentifier("audio-play-\(file.name)")
            if let length {
                // At the largest sizes the time stands under the slider, which had no width left beside it.
                let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: 10))
                layout {
                    Slider(value: Binding(get: { now / length }, set: { audio.seek(key, to: $0 * length) }))
                        .tint(Color.systemAccent)
                        .accessibilityLabel("Position")
                        .accessibilityValue("\(Self.time(now)) of \(Self.time(length))")
                    Text("\(Self.time(now)) / \(Self.time(length))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize()
                        .accessibilityHidden(true)
                }
            } else {
                // Not fetched yet: what it is and how much there is to fetch.
                Text(title).font(.footnote).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                if let s = file.sizeText { Text(s).font(.caption).foregroundStyle(.secondary) }
            }
            SpeedMenu()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: 440)
        .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .modifier(FileActions(file: file, opens: false, busy: $busy))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .accessibilityIdentifier("audio-\(file.name)")
    }

    private func toggle() {
        let audio = PhoneAudio.shared
        if audio.key == key, audio.playing { audio.pause(); return }
        guard let chat, !busy else { return }
        busy = true
        audio.ask(key, in: chat)
        Task {
            defer { busy = false }
            do {
                let url = try await model.file(file, chat: chat, preview: false)
                guard audio.asked == key else { return }
                audio.play(key, url: url)
            } catch { model.say(error.localizedDescription) }
        }
    }

    static func time(_ seconds: Double) -> String {
        let s = seconds.isFinite ? max(0, Int(seconds)) : 0
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
    fileprivate static func rate(_ r: Float) -> String { "\(r.formatted(.number.precision(.fractionLength(0...2))))×" }
}

/// Apart from the row: the row is drawn anew as the time goes, and an open menu must not be.
private struct SpeedMenu: View {
    var body: some View {
        let audio = PhoneAudio.shared
        Menu {
            Picker("Speed", selection: Binding(get: { audio.rate }, set: { audio.rate = $0 })) {
                ForEach(PhoneAudio.rates, id: \.self) { Text(AudioRow.rate($0)).tag($0) }
            }
        } label: {
            Text(AudioRow.rate(audio.rate)).font(.caption.weight(.medium).monospacedDigit()).frame(minWidth: 34, minHeight: 32)
        }
        .accessibilityLabel("Speed")
        .accessibilityValue(AudioRow.rate(audio.rate))
    }
}
