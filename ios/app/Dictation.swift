// Dictation on the phone: it records, the Mac recognises (RemoteWire.swift, `sound`; on the Mac STT, by Sources/Dictation.swift).
// The composer shows it as the Mac's does (DictationRow.swift).
//
// The recording follows the person: begun over one chat it runs on over the next, and the words go to the chat it is ended in,
// after what is there. The sound goes to the Mac as it is said, so a long dictation is mostly read by its end. All of it stays
// in a file here until the Mac has answered with the words: out of the Mac's reach, or with the app ended by iOS, nothing said is lost.
import AVFoundation
import Observation
import UIKit

/// A dictation that is said, or was, and whose words are not here yet; kept beside its sound.
struct Spoken: Codable, Identifiable, Equatable {
    var id = UUID()
    /// Where its words go: the chat in front, as long as it is being said.
    var route: Route
    /// Samples, once it has ended.
    var count: Int?
    /// Files added to the message while it was said (none in one kept by an older build).
    var added: [AddedFile]?
    /// Send was pressed: the message goes with the words. New Chat's choices with it.
    var send = false
    var model = "", effort = "", folder: String?
    /// It waits for the Mac in a line over the field, and the field is free (the Mac was out of reach, or went).
    var away = false
    /// Send was pressed and it waits: what stood in the field goes with it. Left there, the message took whatever was typed after.
    var draft: Draft?
    /// The Mac it was said to, by its certificate's pin (nil: by an older build): its words go to no other.
    var mac: String?
    /// Thrown away: kept beside its sound only for Undo in the same run.
    var thrown: Bool?

    var sound: URL { Self.folder.appendingPathComponent(id.uuidString + ".pcm") }
    private var about: URL { Self.folder.appendingPathComponent(id.uuidString + ".json") }
    /// Beside the outbox, which sweeps its own folder.
    static let folder: URL = {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Dictations", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    // nosemgrep (a dictation goes on with the screen locked: complete protection would refuse the write)
    func save() { try? JSONEncoder().encode(self).write(to: about, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) }
    func delete() { for u in [sound, about] { try? FileManager.default.removeItem(at: u) } }
    static func all() -> [Spoken] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }.compactMap { try? JSONDecoder().decode(Spoken.self, from: Data(contentsOf: $0)) }
            .map { ($0, (try? $0.sound.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast) }
            .sorted { $0.1 < $1.1 }.map(\.0)   // as they were said: the folder gives them in no order
    }
}

@MainActor @Observable
final class PhoneDictation {
    private enum Text {
        static let noMicrophone = "Ambo has no access to the microphone: Settings ▸ Apps ▸ Ambo."
        static let failed = "The recording could not be started."
        static let noSound = "Nothing was heard."
        static let notHeard = "The dictation was not recognised. The recording is in STT’s history on the Mac."
        static let stopped = "The recording stopped."
        static let undo = "Delete Dictation"
    }

    /// STT is on the Mac; as last known while the Mac is out of reach.
    private(set) var there = UserDefaults.standard.bool(forKey: "dictates") { didSet { UserDefaults.standard.set(there, forKey: "dictates") } }
    /// The one being said.
    private(set) var now: Spoken?
    /// Ended, their words not here yet, the oldest first.
    private(set) var waiting: [Spoken] = []
    private(set) var since: Date?
    private(set) var stopped: Date?
    private(set) var levels: [Float] = []
    private var starting = false

    @ObservationIgnored weak var model: AmboModel?
    @ObservationIgnored var send: (Frame) -> Void = { _ in }
    @ObservationIgnored var confirm: (@escaping @MainActor () -> Void) -> Void = { _ in }
    @ObservationIgnored private var recorder: Recorder?
    @ObservationIgnored private var sentTo: [UUID: Int] = [:]
    @ObservationIgnored private var saidEnd: [UUID: Date] = [:]
    @ObservationIgnored private var pumping: Task<Void, Never>?
    @ObservationIgnored private var live = false
    @ObservationIgnored private var tokens: [any NSObjectProtocol] = []

    init() {
        // Left by a run that iOS ended, some of them in the middle of a word: what was said until then goes too.
        for var s in Spoken.all() {
            let size = ((try? FileManager.default.attributesOfItem(atPath: s.sound.path))?[.size] as? Int) ?? 0
            guard size > 2 * 8000, s.thrown != true else { s.delete(); continue }   // half a second
            s.count = s.count ?? size / 2
            s.away = true
            s.save()
            waiting.append(s)
        }
        let nc = NotificationCenter.default
        // A call or Siri takes the microphone: what was said so far is a dictation.
        tokens.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            let began = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue
            MainActor.assumeIsolated { if began, let id = self?.now?.id { self?.lost(id) } }
        })
        tokens.append(nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let id = self?.now?.id { self?.lost(id) } }
        })
    }

    // MARK: what the composer shows

    var recording: Bool { now != nil }
    /// The wave stands in `route`'s field: it is being said, or its last words are read.
    func has(_ route: Route) -> Bool { now != nil || reading(route) != nil }
    func reading(_ route: Route) -> Spoken? { now == nil ? waiting.last { $0.route == route && !$0.away } : nil }
    func away(_ route: Route) -> [Spoken] { waiting.filter { $0.route == route && $0.away } }
    /// One at a time: while the last words of one are read, in whichever chat, the microphone waits.
    var canStart: Bool { there && now == nil && !starting && !waiting.contains { !$0.away } }

    // MARK: the button

    func start(_ route: Route) {
        guard canStart else { return }
        starting = true
        Task {
            defer { starting = false }
            guard await Recorder.allowed() else { model?.say(Text.noMicrophone); return }
            PhoneAudio.shared.pause()
            var s = Spoken(route: model?.selection ?? route)
            s.mac = model?.macPin
            s.save()
            let id = s.id, said = s
            let r = Recorder(s.sound, onLost: { [weak model] in model?.dictation.lost(id) }) { [weak model] new in model?.dictation.heard(new, of: id) }
            PhoneAudio.shared.held = true
            guard await r.start() else { PhoneAudio.shared.held = false; said.delete(); model?.say(Text.failed); return }
            // The app went to the background while it was starting: nobody would see it run.
            guard UIApplication.shared.applicationState != .background else { await r.stop(); PhoneAudio.shared.held = false; said.delete(); return }
            recorder = r
            levels = []; stopped = nil; since = Date()
            now = said
            ScreenAwake.set(.dictation, true)   // the screen going dark would hide that it records
            Haptic.tap()
            pump()
        }
    }

    /// The end of speaking: the words into the field, or (`send`) sent as soon as they are here.
    func end(send: Bool, model m: String = "", effort: String = "", folder: String? = nil, lost: Bool = false) {
        guard var s = now, let r = recorder else {
            // Send pressed while the last words are read.
            if send, let route = model?.selection, let s = reading(route), let i = waiting.firstIndex(where: { $0.id == s.id }) {
                waiting[i].send = true; waiting[i].model = m; waiting[i].effort = effort; waiting[i].folder = folder
                waiting[i].save()
            }
            return
        }
        if !lost, let since, Date().timeIntervalSince(since) < 0.4 { return }   // the second tap of a double one
        stopped = Date()
        s.route = model?.selection ?? s.route
        s.send = send; s.model = m; s.effort = effort; s.folder = folder
        now = nil
        recorder = nil
        waiting.append(s)
        if !live || !there { setAway(waiting.count - 1) }
        ScreenAwake.set(.dictation, false)
        let id = s.id
        Task {
            let count = await r.stop()   // a little later: the last word's sound comes after the tap
            PhoneAudio.shared.held = now != nil
            guard let i = waiting.firstIndex(where: { $0.id == id }) else { return }
            guard count > 8000, r.heardAnything else {
                if let d = waiting[i].draft { model?.putBack(d, into: waiting[i].route) }
                forget(id)
                if count > 16000 { model?.say(Text.noSound) }
                return
            }
            waiting[i].count = count
            waiting[i].save()
            pump()
            awaySoon(id)
        }
    }

    /// The × beside the wave: what was said is thrown away, here and on the Mac, and the field is as it was. A shake brings it back.
    func cancel(undo: UndoManager?) {
        guard let s = now, let r = recorder else { return }
        now = nil
        recorder = nil
        ScreenAwake.set(.dictation, false)
        var f = Frame(.soundDrop); f.upload = s.id; send(f)
        sentTo[s.id] = nil
        Task {
            let count = await r.stop(late: false)
            PhoneAudio.shared.held = now != nil
            if count > 8000, r.heardAnything { throwAway(s, count: count, undo: undo) } else { s.delete() }
        }
    }

    /// The last few thrown away in this run, the oldest first.
    @ObservationIgnored private var thrown: [Spoken] = []
    private func throwAway(_ s: Spoken, count: Int, undo: UndoManager?) {
        guard let undo else { s.delete(); return }
        var s = s
        s.count = count; s.thrown = true; s.draft = nil; s.send = false
        s.save()
        thrown.append(s)
        while thrown.count > 5 { thrown.removeFirst().delete() }
        let id = s.id
        undo.registerUndo(withTarget: self) { d in MainActor.assumeIsolated { d.bringBack(id) } }
        undo.setActionName(Text.undo)
        NotificationCenter.default.post(name: UndoAnchor.AnchorView.wanted, object: nil)
    }

    /// Undo: its words come into the field of the chat in front, as if it had been ended with «stop». Under a new id, since the Mac was
    /// told to forget the old one.
    private func bringBack(_ id: UUID) {
        guard let i = thrown.firstIndex(where: { $0.id == id }) else { return }
        let old = thrown.remove(at: i)
        var s = old
        s.id = UUID()
        guard (try? FileManager.default.moveItem(at: old.sound, to: s.sound)) != nil else { old.delete(); return }
        old.delete()
        s.thrown = nil; s.away = false
        s.route = model?.selection ?? s.route
        s.save()
        if now == nil {
            stopped = Date()
            since = Date().addingTimeInterval(-Double(s.count ?? 0) / 16000)
        }
        waiting.append(s)
        if !live || !there { setAway(waiting.count - 1) }
        pump()
        awaySoon(s.id)
    }

    /// A Mac that says nothing for half a minute (asleep, a link that died unseen) does not hold the field.
    private func awaySoon(_ id: UUID) {
        Task {
            try? await Task.sleep(for: .seconds(30))
            if let i = waiting.firstIndex(where: { $0.id == id }), !waiting[i].away { setAway(i) }
        }
    }

    /// Thrown away from its line over the field; a shake brings its words back, too.
    func drop(_ s: Spoken, undo: UndoManager?) {
        if mine(s) { var f = Frame(.soundDrop); f.upload = s.id; send(f) }
        if let d = s.draft { model?.putBack(d, into: s.route) }
        forget(s.id, keeping: true)
        throwAway(s, count: s.count ?? 0, undo: undo)
    }

    /// Send pressed, and a file meant for the message could not be taken: the words come into the field unsent.
    func unsend(_ route: Route) {
        for i in waiting.indices where waiting[i].route == route && waiting[i].send && !waiting[i].away { waiting[i].send = false; waiting[i].save() }
    }

    func mine(_ s: Spoken) -> Bool { s.mac == nil || s.mac == model?.macPin }

    private func setAway(_ i: Int) {
        waiting[i].away = true
        if waiting[i].send, waiting[i].draft == nil { waiting[i].draft = model?.takeField(waiting[i].route) ?? Draft() }
        waiting[i].save()
    }

    /// No microphone any more, or no room for its sound: what was said so far is a dictation.
    private func lost(_ id: UUID) {
        guard now?.id == id else { return }
        end(send: false, lost: true)
        model?.say(Text.stopped)
    }

    /// A moment of the dictation being said, by its sound. A photo is there seconds after it was chosen: it belongs to the choice.
    struct Moment { fileprivate let id: UUID, at: Double }
    var moment: Moment? { now.map { Moment(id: $0.id, at: Double(levels.count) * 0.05) } }
    /// A file came into the message: the model is told where in the words.
    func added(_ name: String, at m: Moment) {
        let file = AddedFile(at: m.at, name: name)
        // Read first, then written: `now?.added = (now?.added …)` reads it while it is being changed, which ended the app at the
        // first photo put on while speaking.
        if var s = now, s.id == m.id { s.added = (s.added ?? []) + [file]; now = s; s.save() }
        else if let i = waiting.firstIndex(where: { $0.id == m.id }), saidEnd[m.id] == nil { var s = waiting[i]; s.added = (s.added ?? []) + [file]; waiting[i] = s; s.save() }
    }

    /// The person went to another chat: the one being said goes with them.
    func moved(to route: Route?) {
        guard let route, now != nil, now?.route != route else { return }
        now?.route = route
        now?.save()
    }
    /// New Chat became a chat.
    func created(_ id: UUID) {
        if now?.route == .new { now?.route = .chat(id); now?.save() }
        for i in waiting.indices where waiting[i].route == .new && mine(waiting[i]) { waiting[i].route = .chat(id); waiting[i].save() }
    }

    private func forget(_ id: UUID, keeping: Bool = false) {
        guard let i = waiting.firstIndex(where: { $0.id == id }) else { return }
        let gone = waiting.remove(at: i)
        if !keeping { gone.delete() }
        sentTo[id] = nil; saidEnd[id] = nil
    }

    private func heard(_ new: [Float], of id: UUID) {
        guard now?.id == id else { return }
        levels += new
    }

    // MARK: the Mac

    func linkChanged(live on: Bool) {
        live = on
        saidEnd = [:]
        // The wave would stand over the field for as long as the Mac is away.
        if !on { for i in waiting.indices where !waiting[i].away { setAway(i) } }
        pump()
    }

    /// True when the frame was one of dictation's.
    func take(_ f: Frame) -> Bool {
        switch f.t {
        case .dictates:
            there = f.on ?? false
            saidEnd = [:]
            pump()
        case .soundMore:
            guard let id = f.upload, let from = f.index else { return true }
            sentTo[id] = max(0, from)
            saidEnd[id] = nil
            pump()
        case .heard:
            guard let id = f.upload, let s = waiting.first(where: { $0.id == id }) else { return true }
            let text = f.text ?? ""
            // Off the disk only once its message is on it.
            defer { forget(id, keeping: model?.keepNow() == false) }   // no room for it: heard again at the next launch
            if f.on == false { if let d = s.draft { model?.putBack(d, into: s.route) }; model?.say(Text.notHeard) } else { if text.isEmpty { model?.say(Text.noSound) }; model?.dictated(text, s) }
        default: return false
        }
        return true
    }

    /// The sound to the Mac, two seconds of it at a time at most, the next piece when the Mac has the one before: a message or a
    /// picture on the same link is not held up behind minutes of sound after a reconnect.
    private func pump() {
        guard pumping == nil, live, there, next != nil else { return }
        pumping = Task { [weak self] in
            while let self, self.live, self.there, let s = self.next {
                let at = self.sentTo[s.id] ?? 0
                let have = s.count ?? self.recorder?.written ?? 0, n = min(have - at, 32000)
                // A quarter of a second of speech is worth a frame; the last piece goes whatever its size.
                if n >= 4000 || n > 0 && s.count != nil {
                    guard let d = Recorder.read(s.sound, from: at, count: n) else {
                        // It stays in its line with Delete; the others do not wait for it.
                        Diag.log("dictation.unreadable", ["at": at])
                        self.unreadable.insert(s.id)
                        continue
                    }
                    var f = Frame(.sound)
                    f.upload = s.id; f.index = at; f.bytes = d
                    self.send(f)
                    self.sentTo[s.id] = at + n
                    await self.received()
                } else if let count = s.count, self.saidEnd[s.id].map({ Date().timeIntervalSince($0) > 20 }) ?? true {
                    var f = Frame(.soundEnd)
                    f.upload = s.id; f.size = count; f.added = s.added
                    self.saidEnd[s.id] = Date()
                    self.send(f)
                } else {
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
            self?.pumping = nil
        }
    }
    /// The one to go now, this Mac's.
    private var next: Spoken? {
        func goes(_ s: Spoken) -> Bool { mine(s) && !unreadable.contains(s.id) }
        return waiting.first(where: goes) ?? now.flatMap { goes($0) ? $0 : nil }
    }
    @ObservationIgnored private var unreadable: Set<UUID> = []
    /// The Mac has what was sent, or five seconds passed, or the link went.
    private func received() async {
        var there = false
        confirm { there = true }
        for _ in 0..<250 where !there && live { try? await Task.sleep(for: .milliseconds(20)) }
    }
}

/// The microphone into a file, 16 kHz mono 16-bit, and how loud each 50 ms of it was. Everything of the audio engine happens on
/// one queue: starting the session takes a tenth of a second, which the screen would stand still for.
final class Recorder: @unchecked Sendable {   // its state is touched on `queue` only, but for the two figures behind `lock`
    private let queue = DispatchQueue(label: "ambo.recorder", qos: .userInitiated)
    private let lock = NSLock()
    private var samples = 0, loud = false
    private let url: URL
    private let onLevels: @MainActor @Sendable ([Float]) -> Void
    private var engine: AVAudioEngine?, file: FileHandle?, rest: [Int16] = [], change: (any NSObjectProtocol)?
    private var feed: DispatchSourceTimer?

    private let onLost: @MainActor @Sendable () -> Void

    init(_ url: URL, onLost: @escaping @MainActor @Sendable () -> Void, onLevels: @escaping @MainActor @Sendable ([Float]) -> Void) {
        self.url = url; self.onLost = onLost; self.onLevels = onLevels
    }

    static func allowed() async -> Bool {
        #if DEBUG
        if Self.stand != nil { return true }
        #endif
        return await AVAudioApplication.requestRecordPermission()
    }

    /// The microphone the system has chosen, headphones' too (his word 2026-12-24): without this option iOS leaves Bluetooth out and
    /// takes the phone's own.
    private static let input: AVAudioSession.CategoryOptions = [.allowBluetoothHFP]

    /// Samples in the file.
    var written: Int { lock.withLock { samples } }
    var heardAnything: Bool { lock.withLock { loud } }

    static func read(_ url: URL, from: Int, count: Int) -> Data? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        guard (try? h.seek(toOffset: UInt64(from * 2))) != nil, let d = try? h.read(upToCount: count * 2), !d.isEmpty else { return nil }
        return d
    }

    func start() async -> Bool {
        await withCheckedContinuation { c in queue.async { c.resume(returning: self.open()) } }
    }

    /// `late`: the sound of the last word is waited for.
    @discardableResult func stop(late: Bool = true) async -> Int {
        if late { try? await Task.sleep(for: .milliseconds(300)) }
        return await withCheckedContinuation { c in queue.async { self.close(); c.resume(returning: self.written) } }
    }

    private func open() -> Bool {
        // nosemgrep (a dictation goes on with the screen locked: complete protection would refuse the write)
        guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]),
              let h = try? FileHandle(forWritingTo: url) else { return false }
        file = h
        #if DEBUG
        if Self.stand != nil { try? listen(); watch(); return true }
        #endif
        let session = AVAudioSession.sharedInstance()
        do {
            // Another app's music stops for as long as one speaks, as STT does on the Mac.
            try session.setCategory(.record, mode: .default, options: Self.input)
            try session.setActive(true)
            // Headphones may need a moment to give their microphone (listenAgain).
            for left in (0..<5).reversed() {
                do { try listen(); break } catch { if left == 0 { throw error }; Thread.sleep(forTimeInterval: 0.4) }
            }
        } catch {
            Diag.log("dictation.microphone", ["why": error.localizedDescription])
            try? session.setActive(false, options: .notifyOthersOnDeactivation)   // music that stopped for it goes on
            close()
            return false
        }
        // Headphones put on or taken off: the engine has stopped, and goes on with the new microphone.
        change = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: nil) { [weak self] n in
            // Of the engine in use: one let go says so too, and started the next one over again.
            let whose = (n.object as? AVAudioEngine).map(ObjectIdentifier.init)
            guard let self else { return }
            self.queue.async { if whose == nil || whose == self.engine.map(ObjectIdentifier.init) { self.listenAgain() } }
        }
        watch()
        return true
    }

    /// A microphone that runs gives sound all the time, silence too. None: the engine stopped before its change was listened for,
    /// and is started again, or it runs and the headphones' microphone is still to come, and is waited for. Told after eight seconds of
    /// it, or the wave stood still over lost words.
    private func watch(_ had: Int = 0, dry: Int = 0) {
        queue.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, self.file != nil, !self.gone else { return }
            let now = self.written
            if now > had { self.watch(now); return }
            Diag.log("dictation.dry", ["times": dry + 1])
            if dry == 3 { self.giveUp(); return }
            if !self.trying, self.engine?.isRunning != true { self.listenAgain() }
            self.watch(now, dry: dry + 1)
        }
    }

    /// The new microphone may not be ready yet, or another sound has the session: five tries in two seconds. Given up without a
    /// word, the wave stood still and all that was said after it was lost.
    private func listenAgain(_ left: Int = 5) {
        guard file != nil else { return }
        do {
            if left < 5 {
                try AVAudioSession.sharedInstance().setCategory(.record, mode: .default, options: Self.input)
                try AVAudioSession.sharedInstance().setActive(true)
            }
            try listen()
        } catch {
            if left > 1 { trying = true; queue.asyncAfter(deadline: .now() + 0.4) { self.trying = false; self.listenAgain(left - 1) }; return }
            Diag.log("dictation.microphone", ["why": error.localizedDescription])
            giveUp()
        }
    }
    private func giveUp() {
        guard !gone else { return }
        gone = true
        let tell = onLost
        DispatchQueue.main.async { MainActor.assumeIsolated { tell() } }
    }
    private var gone = false, trying = false

    private func listen() throws {
        #if DEBUG
        if let s = Self.stand { feed?.cancel(); play(s); return }
        #endif
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        let e = AVAudioEngine(), from = e.inputNode.outputFormat(forBus: 0)
        // Another rate than the microphone's own (a route still changing) ends the app in installTap, not with an error.
        guard from.sampleRate > 0, from.channelCount > 0, e.inputNode.inputFormat(forBus: 0).sampleRate == from.sampleRate,
              let to = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: from, to: to) else { throw CocoaError(.featureUnsupported) }
        e.inputNode.installTap(onBus: 0, bufferSize: 2048, format: from) { [weak self] b, _ in
            guard let out = AVAudioPCMBuffer(pcmFormat: to, frameCapacity: AVAudioFrameCount(Double(b.frameLength) * 16000 / from.sampleRate) + 64) else { return }
            nonisolated(unsafe) var given = false
            nonisolated(unsafe) let input = b   // the converter asks for it at once, here
            converter.convert(to: out, error: nil) { _, status in
                if given { status.pointee = .noDataNow; return nil }
                given = true
                status.pointee = .haveData
                return input
            }
            guard let p = out.int16ChannelData?[0] else { return }
            let new = Array(UnsafeBufferPointer(start: p, count: Int(out.frameLength)))
            guard let self else { return }
            self.queue.async { self.take(new) }
        }
        e.prepare()
        try e.start()
        engine = e
    }

    private func take(_ new: [Int16]) {
        guard let file, !new.isEmpty else { return }
        do { try file.write(contentsOf: new.withUnsafeBytes { Data($0) }) } catch { giveUp(); return }   // a full disk: what is there stays
        lock.withLock { samples += new.count; if !loud { loud = new.contains { abs(Int($0)) > 60 } } }
        rest += new
        var levels: [Float] = []
        while rest.count >= 800 {
            let sum = rest[..<800].reduce(Float(0)) { $0 + pow(Float($1) / 32768, 2) }
            rest.removeFirst(800)
            // As STT's on the Mac (entry.swift, levels).
            levels.append(max(0, min(1, (10 * log10(max(sum / 800, 1e-10)) + 55) / 50)))
        }
        guard !levels.isEmpty else { return }
        let l = levels, tell = onLevels
        DispatchQueue.main.async { MainActor.assumeIsolated { tell(l) } }
    }

    private func close() {
        if let change { NotificationCenter.default.removeObserver(change) }
        change = nil
        feed?.cancel(); feed = nil
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        engine = nil
        try? file?.close()
        file = nil
    }

    #if DEBUG
    /// Tests: a file of 16 kHz mono 16-bit sound in the microphone's place (the simulator's would be this Mac's own), at the speed of speech.
    private static let stand = ProcessInfo.processInfo.environment["AMBO_SOUND"].flatMap { try? Data(contentsOf: URL(fileURLWithPath: $0)) }
    private func play(_ d: Data) {
        let all = d.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        var at = 0
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: 0.1)
        t.setEventHandler { [weak self] in
            self?.take((0..<1600).map { all[(at + $0) % all.count] })
            at += 1600
        }
        t.resume()
        feed = t
    }
    #endif
}
