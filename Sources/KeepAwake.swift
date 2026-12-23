// Keep Mac awake (Settings ▸ General; `ambo-cli keep-awake`): while Ambo is open the Mac does not sleep (the phone
// must be able to reach Ambo at any time). Three values:
// - Off: the Mac sleeps as System Settings say, but not while a chat works (Chats.holdActivity).
// - On: an IOKit power assertion (PreventUserIdleSystemSleep) held while Ambo runs; idle sleep is off, a closed lid
//   without an external display still sleeps the Mac (IOPMLib.h says so, and so it measures). No root needed.
// - On with Lid Closed: the same assertion, plus the system's SleepDisabled switch, which only root may set, through
//   Ambo's launch daemon (KeepAwakeHelper/main.swift) registered with SMAppService and approved once by the person in
//   System Settings ▸ General ▸ Login Items & Extensions. The helper holds SleepDisabled at 1 only while this process
//   keeps its XPC connection open, so a quit, a crash or a kill gives the Mac its sleep back.
// The display is left alone: whether it dims or turns off stays the system's setting.
import AppKit
import IOKit.pwr_mgt
import ServiceManagement

enum KeepAwakeMode: String, CaseIterable, Sendable {
    case off, on, lid

    // nosemgrep (the name of a settings key, not a secret)
    static let defaultsKey = "keepAwake"

    static var current: KeepAwakeMode {
        get { UserDefaults.standard.string(forKey: defaultsKey).flatMap(KeepAwakeMode.init(rawValue:)) ?? .off }
        // nosemgrep (a setting of the app, not sensitive data)
        set { UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey) }
    }
}

@MainActor final class KeepAwake {
    static let shared = KeepAwake()
    /// Posted when `lid` changes, for the Settings pane.
    static let changed = Notification.Name("AmboKeepAwakeChanged")

    /// Where the lid part stands.
    enum Lid: Equatable {
        case notAsked          // the mode is not «On with Lid Closed»
        case needsApproval     // the helper waits for the person's switch in Login Items & Extensions
        case starting          // approved, the helper is being reached
        case active            // SleepDisabled is 1, held by this process
        case failed(String)    // the helper could not be registered or reached

        var word: String {
            switch self {
            case .notAsked: return "off"
            case .needsApproval: return "needs approval"
            case .starting: return "starting"
            case .active: return "active"
            case .failed(let why): return "failed: " + why
            }
        }
    }

    private(set) var lid: Lid = .notAsked {
        didSet {
            if lid != oldValue { NotificationCenter.default.post(name: Self.changed, object: nil) }
            if case .failed(let why) = lid, why != Self.unsigned { retryLater() }
        }
    }
    private static let unsigned = "this build is not signed by a developer"
    private var retry: Timer?
    private var assertion: IOPMAssertionID = 0
    private var connection: xpc_connection_t?
    private var approvalPoll: Timer?
    private var applied: KeepAwakeMode?
    private var defaultsObserver: NSObjectProtocol?

    private static let appID = Bundle.main.bundleIdentifier ?? "com.geragaraza.ambo"
    private static let serviceName = appID + ".keepawake"
    private var service: SMAppService { SMAppService.daemon(plistName: Self.serviceName + ".plist") }

    func start() {
        apply()
        // Set elsewhere (the pane, `ambo-cli keep-awake`): followed at once.
        defaultsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { KeepAwake.shared.apply() }
        }
    }

    func apply() {
        let mode = KeepAwakeMode.current
        guard mode != applied else { return }
        applied = mode
        holdAssertion(mode != .off)
        if mode == .lid { startLid() } else { stopLid() }
    }

    /// System Settings ▸ General ▸ Login Items & Extensions, where the helper is switched on.
    func openApproval() { SMAppService.openSystemSettingsLoginItems() }

    // MARK: the assertion

    private func holdAssertion(_ on: Bool) {
        if on, assertion == 0 {
            let r = IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleSystemSleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                "Ambo keeps the Mac awake (Settings > General)" as CFString, &assertion)
            if r != kIOReturnSuccess { assertion = 0 }
        } else if !on, assertion != 0 {
            IOPMAssertionRelease(assertion)
            assertion = 0
        }
    }

    // MARK: the lid, through the helper

    private func startLid() {
        let s = service
        if s.status == .notRegistered || s.status == .notFound {
            do { try s.register() } catch {
                // Not approved yet comes back as an error too; the status says which.
                if s.status != .requiresApproval { lid = .failed(error.localizedDescription); return }
            }
        }
        switch s.status {
        case .enabled: connect()
        case .requiresApproval:
            lid = .needsApproval
            pollApproval()
        default: lid = .failed("the helper is not registered")
        }
    }

    private func stopLid() {
        retry?.invalidate()
        retry = nil
        approvalPoll?.invalidate()
        approvalPoll = nil
        // The helper sees the connection end and lets the Mac sleep again; the service stays registered (and approved),
        // and gives back only a SleepDisabled it set itself (KeepAwakeHelper/main.swift).
        if let c = connection { xpc_connection_cancel(c) }
        connection = nil
        lid = .notAsked
    }

    /// A helper that could not be registered or reached is tried again a minute later while the mode stays «On with Lid
    /// Closed»: `apply` acts only on a change of the mode, so a failure (a helper being replaced by an update, launchd
    /// busy at login) left the Mac sleeping on a closed lid until the setting was switched off and on.
    private func retryLater() {
        retry?.invalidate()
        let t = Timer(timeInterval: 60, repeats: false) { _ in
            MainActor.assumeIsolated {
                let k = KeepAwake.shared
                k.retry = nil
                guard KeepAwakeMode.current == .lid, k.applied == .lid, case .failed = k.lid else { return }
                if let c = k.connection { xpc_connection_cancel(c) }
                k.connection = nil
                k.startLid()
            }
        }
        t.tolerance = 10
        RunLoop.main.add(t, forMode: .common)
        retry = t
    }

    /// The approval comes from System Settings with no notice to the app: looked at every two seconds while waiting.
    private var polls = 0
    private func pollApproval() {
        approvalPoll?.invalidate()
        polls = 0
        approvalPoll = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            MainActor.assumeIsolated {
                let k = KeepAwake.shared
                guard KeepAwakeMode.current == .lid else { k.approvalPoll?.invalidate(); k.approvalPoll = nil; return }
                // Every two seconds for five minutes, then once in half a minute: the approval may never come.
                k.polls += 1
                guard k.polls < 150 || k.polls % 15 == 0 else { return }
                if k.service.status == .enabled {
                    k.approvalPoll?.invalidate()
                    k.approvalPoll = nil
                    k.connect()
                }
            }
        }
        // Waiting for a person's click: a second's slack lets the system group its wake-ups.
        approvalPoll?.tolerance = 1
    }

    private func connect() {
        lid = .starting
        guard let req = SigningTeam.requirement(for: Self.serviceName) else { lid = .failed(Self.unsigned); return }
        let c = xpc_connection_create_mach_service(Self.serviceName, .main, UInt64(XPC_CONNECTION_MACH_SERVICE_PRIVILEGED))
        // Only Ambo's own helper, signed by the same team, is told anything.
        _ = xpc_connection_set_peer_code_signing_requirement(c, req)
        // Closures hold the connection's identity, not the connection (not Sendable); the current one is `connection`.
        let id = ObjectIdentifier(c)
        xpc_connection_set_event_handler(c) { e in
            // Only errors arrive here (the helper sends nothing unasked); read before crossing to the main actor.
            let what: ConnectionEvent = e === XPC_ERROR_CONNECTION_INTERRUPTED ? .interrupted
                : e === XPC_ERROR_PEER_CODE_SIGNING_REQUIREMENT ? .wrongSignature : e === XPC_ERROR_CONNECTION_INVALID ? .invalid : .other
            MainActor.assumeIsolated { KeepAwake.shared.event(what, on: id) }
        }
        xpc_connection_activate(c)
        connection = c
        ask()
    }

    private func ask() {
        guard let c = connection else { return }
        let id = ObjectIdentifier(c)
        let msg = xpc_dictionary_create_empty()
        xpc_dictionary_set_bool(msg, "keepAwake", true)
        xpc_connection_send_message_with_reply(c, msg, .main) { reply in
            // nil: an error instead of a reply, which the event handler reports.
            let disabled: Bool? = xpc_get_type(reply) == XPC_TYPE_DICTIONARY ? xpc_dictionary_get_bool(reply, "sleepDisabled") : nil
            MainActor.assumeIsolated {
                let k = KeepAwake.shared
                guard let now = k.connection, ObjectIdentifier(now) == id, let disabled else { return }
                k.lid = disabled ? .active : .failed("the helper did not set SleepDisabled")
            }
        }
    }

    private enum ConnectionEvent: Sendable { case interrupted, invalid, wrongSignature, other }

    private func event(_ e: ConnectionEvent, on id: ObjectIdentifier) {
        guard let c = connection, ObjectIdentifier(c) == id else { return }
        switch e {
        case .interrupted:
            // The helper restarted (updated, killed): its fresh start reset SleepDisabled, so ask again.
            // A second later, or a helper that dies at every start was started again without a pause.
            lid = .starting
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                MainActor.assumeIsolated {
                    let k = KeepAwake.shared
                    if let now = k.connection, ObjectIdentifier(now) == id { k.ask() }
                }
            }
        case .invalid, .wrongSignature:
            xpc_connection_cancel(c)
            connection = nil
            // Switched off in Login Items & Extensions: back to waiting for it to be switched on.
            if service.status == .requiresApproval { lid = .needsApproval; pollApproval(); return }
            lid = .failed(e == .wrongSignature ? "the helper’s signature doesn’t match" : "the helper can’t be reached")
        case .other: break
        }
    }
}
