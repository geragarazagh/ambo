// Whether the Mac has a network path at all, from Apple's own Network framework (NWPathMonitor), so a turn that stalls
// because the internet is down says so as a fact: «No Internet Connection», Apple's own title for it (Notes, Screen
// Sharing, Game Center, Tips: their .loctable entries). The CLIs only retry and say less: Claude Code «API error ·
// retrying in 4s · attempt 3/10», Codex «Reconnecting... waiting for network», Antigravity «… (attempt 2/10),
// retrying in 12s». Nothing is sent anywhere: the monitor only reads the system's own view of the interfaces.
import Foundation
import Network

@MainActor final class Reachability {
    static let shared = Reachability()
    static let didChange = Notification.Name("ambo.reachability.didChange")

    /// False only when the system has no usable path (Wi-Fi off, cable out, no network joined); a network joined with
    /// no internet behind it still reads true, and then the CLI's own failed connection tells it (ChatController).
    /// AMBO_OFFLINE=1 (test copies only) holds it false.
    private(set) var online = true
    private var monitor: NWPathMonitor?

    func start() {
        guard monitor == nil else { return }
        if TestBuild.on, ProcessInfo.processInfo.environment["AMBO_OFFLINE"] == "1" { online = false; return }
        let m = NWPathMonitor()
        m.pathUpdateHandler = { path in
            let up = path.status == .satisfied
            Task { @MainActor in
                guard Reachability.shared.online != up else { return }
                Reachability.shared.online = up
                NotificationCenter.default.post(name: Reachability.didChange, object: nil)
            }
        }
        m.start(queue: DispatchQueue(label: "ambo.reachability"))
        monitor = m
    }
}
