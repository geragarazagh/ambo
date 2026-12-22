// AmboKeepAwake: Ambo's privileged helper for Settings ▸ General ▸ Keep Mac awake ▸ On with Lid Closed (dev/ambo.md,
// «Keep the Mac awake»). A launch daemon registered by the app with SMAppService (Contents/Library/LaunchDaemons,
// approved once in System Settings ▸ General ▸ Login Items & Extensions), run as root by launchd on demand.
//
// Why root: a closed lid without an external display sleeps the Mac whatever power assertions a program holds (the
// SDK's IOPMLib.h: «the system may still sleep for lid close»; measured with caffeinate on macOS 27.2). The one switch
// that stops it is the system-wide SleepDisabled setting, which only root writes (`pmset -a disablesleep`, Apple's own
// tool). It survives a quit, a crash and a reboot, so this helper ties it to the app's life:
// - SleepDisabled is 1 only while at least one Ambo process holds an open XPC connection here and asked for it; when the
//   last such connection goes (the app quit, crashed, was killed, or switched the setting off) it is set back to 0;
// - only a 1 this helper set is ever set back (a mark file says so, `heldMark`): the person's own `pmset disablesleep 1`,
//   or another tool's, stays as it was. The service stays registered after the lid mode is switched off, and launchd
//   starts it at every boot, so without the mark it undid that setting at each start and each connection;
// - on every start (launchd's RunAtLoad at boot, or a launch on demand) a 1 it left from before is reset, since no app
//   can hold a connection to a process that has just started (a power cut while the lid mode was on);
// - SIGTERM (shutdown, the service unregistered or switched off in System Settings) resets its own 1 before exiting;
// - with no app connected it exits after a few seconds: nothing resident, launchd starts it again on the next connection;
// - once its own executable has moved (Sparkle replaced the app: the old bundle goes to Sparkle's working folder) it
//   takes no new connection and exits, so launchd starts the new helper from the new bundle. Measured 2026-12-13 in a
//   test machine: Sparkle relaunches the app within the 5 idle seconds, the new app reached the old helper still
//   running from ~/Library/Caches/<id>/org.sparkle-project.Sparkle/Installation/…, and its check of the helper's
//   signature never answered, so «On with Lid Closed» stayed «starting» until the helper was restarted by hand.
// Only Ambo itself, signed by the same Developer ID team as this helper (Sources/SigningTeam.swift), may connect (the peer's code
// signature is checked by XPC).
import Foundation
import os

let log = Logger(subsystem: "com.geragaraza.ambo", category: "keep-awake-helper")

/// The Mach service is the launchd label, which launchd hands over as XPC_SERVICE_NAME; the app's id is the label without
/// «.keepawake» (the build names them so). Not from argv[0] (launchd starts a BundleProgram with a relative one,
/// «Contents/MacOS/…») nor Bundle.main's executable (inside an app's Contents/MacOS that is the app's own).
let serviceName = ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"].flatMap { $0.hasSuffix(".keepawake") ? $0 : nil }
    ?? (Bundle.main.bundleIdentifier ?? "com.geragaraza.ambo") + ".keepawake"
let appID = String(serviceName.dropLast(".keepawake".count))
let peerRequirement = SigningTeam.requirement(for: appID)

/// Where this process's executable is now (it follows a move of the file).
func executablePath() -> String {
    var buf = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
    let n = proc_pidpath(getpid(), &buf, UInt32(buf.count))
    return n > 0 ? String(decoding: buf.prefix(Int(n)), as: UTF8.self) : ""
}
let startPath = executablePath()

/// SleepDisabled as pmset reports it now; nil when it does not say. Taken for «0», an unreadable answer took away the mark that the
/// helper owes the reset, and the Mac never slept again with its lid closed.
func sleepDisabled() -> Bool? {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
    p.arguments = ["-g"]
    let out = Pipe()
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return nil }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
        let f = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
        if f.count == 2, f[0] == "SleepDisabled" { return f[1] == "1" }
    }
    return nil
}

/// Present while SleepDisabled is 1 because this helper set it; kept on disk, so a power cut does not lose it.
let heldMark = "/var/db/" + serviceName + ".held"
func heldByHelper() -> Bool { FileManager.default.fileExists(atPath: heldMark) }

/// Gives back a 1 this helper set; any other value is left alone.
func releaseSleep() {
    guard heldByHelper() else { return }
    // The mark goes only with the hold; else the next start tries again.
    if sleepDisabled() != false, !setSleepDisabled(false) || sleepDisabled() == true { return }
    try? FileManager.default.removeItem(atPath: heldMark)
}

@discardableResult func setSleepDisabled(_ on: Bool) -> Bool {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
    p.arguments = ["-a", "disablesleep", on ? "1" : "0"]
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    do { try p.run(); p.waitUntilExit() } catch { log.error("pmset failed: \(error.localizedDescription, privacy: .public)"); return false }
    log.notice("SleepDisabled set to \(on ? 1 : 0, privacy: .public), pmset \(p.terminationStatus, privacy: .public)")
    return p.terminationStatus == 0
}

/// Every connection, handler and timer runs on the main queue (the listener's and each peer's target queue), so this
/// state has one owner; hence @unchecked Sendable (XPC objects are not Sendable, and its handlers are @Sendable).
final class Keeper: @unchecked Sendable {
    static let shared = Keeper()
    private var peers: [ObjectIdentifier: xpc_connection_t] = [:]
    private var holders: Set<ObjectIdentifier> = []
    private var idleExit: DispatchWorkItem?
    /// Seconds with no app connected before the helper exits.
    private let idleSeconds = 5.0

    /// Makes SleepDisabled match whether anyone holds it, and says what it is now.
    @discardableResult func apply() -> Bool {
        if holders.isEmpty {
            releaseSleep()
        } else if sleepDisabled() != true {
            // The mark first: a crash or a power cut between the two then leaves a mark the next start clears, never a 1
            // nobody will give back. No mark, no hold: a 1 this helper could not say was its own would stay for good.
            let had = heldByHelper()
            guard FileManager.default.createFile(atPath: heldMark, contents: nil) else {
                log.error("the held mark could not be written: sleep is not disabled")
                return false
            }
            let done = setSleepDisabled(true)
            // pmset failed: the mark goes, so the person's own 1 set later is not taken for this helper's.
            if !done && !had || sleepDisabled() == false { try? FileManager.default.removeItem(atPath: heldMark) }
        }
        return sleepDisabled() ?? false
    }

    func accept(_ peer: xpc_connection_t) {
        let key = ObjectIdentifier(peer)
        // The app was updated under this process: the new app is served by the new helper, which launchd starts from the
        // new bundle once this one is gone (the app sees the connection interrupted and asks again).
        if executablePath() != startPath {
            log.notice("executable moved (app updated): exiting for the new helper")
            xpc_connection_cancel(peer)
            if holders.isEmpty { releaseSleep() }
            exit(0)
        }
        guard let peerRequirement, xpc_connection_set_peer_code_signing_requirement(peer, peerRequirement) == 0 else { xpc_connection_cancel(peer); return }
        peers[key] = peer
        idleExit?.cancel()
        idleExit = nil
        xpc_connection_set_target_queue(peer, .main)
        // The handler holds the peer's identity, not the peer (not Sendable); a reply goes back on the message's own
        // connection.
        xpc_connection_set_event_handler(peer) { event in
            let isMessage = xpc_get_type(event) == XPC_TYPE_DICTIONARY
            let wants: Bool? = isMessage ? xpc_dictionary_get_bool(event, "keepAwake") : nil
            let now = Keeper.shared.handle(wants, from: key)
            if isMessage, let reply = xpc_dictionary_create_reply(event), let conn = xpc_dictionary_get_remote_connection(event) {
                xpc_dictionary_set_bool(reply, "sleepDisabled", now)
                xpc_connection_send_message(conn, reply)
            }
        }
        xpc_connection_activate(peer)
        log.notice("app connected, pid \(xpc_connection_get_pid(peer), privacy: .public)")
    }

    /// `wants`: the app's request; nil: an error ended the connection (the app quit, crashed, was killed or cancelled;
    /// a failed code signature check ends here too). Returns whether SleepDisabled is 1 now.
    func handle(_ wants: Bool?, from key: ObjectIdentifier) -> Bool {
        guard let wants else {
            if let peer = peers[key] { log.notice("app gone, pid \(xpc_connection_get_pid(peer), privacy: .public)") }
            peers[key] = nil
            holders.remove(key)
            let now = apply()
            if peers.isEmpty { scheduleExit() }
            return now
        }
        if wants { holders.insert(key) } else { holders.remove(key) }
        return apply()
    }

    func scheduleExit() {
        idleExit?.cancel()
        let item = DispatchWorkItem {
            guard Keeper.shared.peers.isEmpty else { return }
            Keeper.shared.apply()
            exit(0)
        }
        idleExit = item
        DispatchQueue.main.asyncAfter(deadline: .now() + idleSeconds, execute: item)
    }
}

MainActor.assumeIsolated {
    // A value this helper left from before this process (no app can be connected yet) is stale.
    if heldByHelper() { log.notice("stale hold at start") }
    releaseSleep()
    signal(SIGTERM, SIG_IGN)
    let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    term.setEventHandler { releaseSleep(); exit(0) }
    term.activate()
    let listener = xpc_connection_create_mach_service(serviceName, .main, UInt64(XPC_CONNECTION_MACH_SERVICE_LISTENER))
    xpc_connection_set_event_handler(listener) { peer in
        guard xpc_get_type(peer) == XPC_TYPE_CONNECTION else { return }
        Keeper.shared.accept(peer)
    }
    xpc_connection_activate(listener)
    Keeper.shared.scheduleExit()
    withExtendedLifetime((listener, term)) { dispatchMain() }
}
