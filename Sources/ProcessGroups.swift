// Ending the CLIs' process groups (ChildProcess in Engine.swift; the stand-in engine in tests uses the same road):
// SIGTERM to the group now, SIGKILL to what is left 2 s later. On quit that later SIGKILL never came, the app being gone
// first, and a CLI that outlived its SIGTERM mid-turn stayed alive, an orphan of launchd, while the next Ambo resumed the
// same chat with a new process: two copies of one session worked the same task at once.
// So quitting waits for them here, on the main thread, and kills what is left before the app exits.
// Claude Code's Bash tool runs each command in a process group of its own (measured: pgid = its pid), out of reach of
// the CLI's group signal, and a CLI killed hard cannot end them: they outlived it under launchd. So the whole tree under the CLI is read before any signal (afterwards its orphans belong to launchd and
// cannot be told apart), and every group in it gets the same SIGTERM, then SIGKILL.
import Darwin
import Foundation

enum ProcessGroups {
    /// The groups sent SIGTERM whose SIGKILL is still to come (main thread and a utility queue).
    private static let ending = Pending()

    private final class Pending: @unchecked Sendable { // the lock guards `pids`
        private let lock = NSLock()
        private var pids = Set<pid_t>()
        /// False when it is being ended already.
        func add(_ p: pid_t) -> Bool { lock.withLock { pids.insert(p).inserted } }
        func remove(_ p: pid_t) { lock.withLock { _ = pids.remove(p) } }
        var all: [pid_t] { lock.withLock { Array(pids) } }
    }

    /// Ends the group led by `pid` and every other group under it: SIGTERM now, SIGKILL to what is left after `grace`.
    static func end(_ pid: pid_t, grace: TimeInterval = 2) {
        guard pid > 0 else { return }
        end(groups: [pid] + groups(under: pid).sorted(), grace: grace)
    }

    /// The process groups of everything under `pid` other than its own (Claude Code's Bash tool: one for each command).
    static func groups(under pid: pid_t) -> Set<pid_t> {
        Set(descendants(of: pid).compactMap(Processes.group)).subtracting([pid, 0, 1, getpgrp()])
    }

    /// SIGTERM to each group now, SIGKILL to what is left of them after `grace`.
    static func end(groups: [pid_t], grace: TimeInterval = 2) {
        // Told already (terminate, then the CLI's own exit): its SIGKILL is on the way too.
        let groups = groups.filter { $0 > 1 && $0 != getpgrp() && ending.add($0) }
        guard !groups.isEmpty else { return }
        for g in groups { kill(-g, SIGTERM) }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + grace) {
            for g in groups {
                _ = kill(-g, SIGKILL)
                ending.remove(g)
            }
        }
    }

    // MARK: a CLI that died by itself

    /// The groups under one living CLI, looked at again within half a second of each line it writes (a command starts in
    /// a turn, and the CLI says so on its output): a CLI that crashes leaves its tools' groups to launchd, where they can
    /// no longer be told apart from anyone's, so they are known before. Ended with the CLI's own group when it is gone.
    final class Watch: @unchecked Sendable { // the lock guards every var
        private let root: pid_t
        private let lock = NSLock()
        /// Each group seen, with its leader's start time then (0: the leader had already gone), to know a reused pid.
        private var seen: [pid_t: Double] = [:]
        /// When they were seen: a group of that id made since is another one (its members all started later).
        private var seenAt = Date.distantPast
        private var owed = false, over = false
        init(_ root: pid_t) { self.root = root }

        /// A line came from the CLI: the tree is read at most twice a second, the last line always followed by a look.
        func lineSeen() {
            let go = lock.withLock { () -> Bool in
                guard !owed, !over else { return false }
                owed = true
                return true
            }
            guard go else { return }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) { [self] in look() }
        }

        private func look() {
            let at = Date()
            let now = ProcessGroups.groups(under: root)
            let times = Dictionary(uniqueKeysWithValues: now.map { ($0, Processes.start($0)?.timeIntervalSince1970 ?? 0) })
            lock.withLock {
                owed = false
                guard !over, Processes.alive(root) else { return }
                // Only what is under the CLI now: a job it detached on purpose (nohup, left to launchd) is nobody's to end.
                seen = times
                seenAt = at
            }
        }

        /// The CLI is gone: its own group and every group seen under it end, SIGKILL after SIGTERM. Only a group that is
        /// the same one for certain: its leader alive with the start time seen, or, the leader gone, a member that was
        /// there when it was seen. A pid the kernel gave to a later process leads another group (or none), and one not
        /// told apart is left alone: a stray kept is better than a stranger's program killed.
        func endAll() {
            let (left, at) = lock.withLock { () -> ([pid_t: Double], Date) in
                over = true
                return (seen, seenAt)
            }
            let others = left.filter { g, t in
                if Processes.alive(g) {
                    guard t > 0, let now = Processes.start(g) else { return false }
                    return abs(now.timeIntervalSince1970 - t) < 0.01
                }
                return ProcessGroups.hasMember(g, startedBy: at)
            }.keys.sorted()
            // The CLI's own group: just reaped, its pid is not given again while a member of it lives.
            ProcessGroups.end(groups: (ProcessGroups.hasMember(root, startedBy: Date()) ? [root] : []) + others)
        }
    }

    // MARK: after a crash

    /// Every CLI started and not yet seen gone, with its start time, so that the next launch can end what a crash or a Force
    /// Quit left behind: macOS kills no children, and Continue then put a second process on a session the first still worked in.
    private static let started = Started()
    private final class Started: @unchecked Sendable { // the lock guards `live`
        private let lock = NSLock()
        private var live: [pid_t: Double] = [:]
        // nosemgrep (process ids and start times of the CLIs Ambo ran, not sensitive)
        func set(_ p: pid_t, _ t: Double?) {
            lock.withLock {
                live[p] = t
                let rows = live.map { "\($0.key) \($0.value)" }
                // Written outside the lock, in order: the write waits for observers on the main thread, and the main thread
                // starting another CLI waited for this lock.
                // nosemgrep (process numbers, no secret)
                saver.async { UserDefaults.standard.set(rows, forKey: ProcessGroups.key) }
            }
        }
        private let saver = DispatchQueue(label: "ambo.processgroups.saver", qos: .userInitiated)
    }
    // nosemgrep (the name of a settings key, not a secret)
    private static let key = "runningCLIs"
    static func began(_ pid: pid_t) { if let t = Processes.start(pid) { started.set(pid, t.timeIntervalSince1970) } }
    static func gone(_ pid: pid_t) { started.set(pid, nil) }

    /// At launch, before any engine starts: a process counts only if its pid still has the start time written for it.
    static func endSurvivors() {
        for row in UserDefaults.standard.stringArray(forKey: key) ?? [] {
            let f = row.split(separator: " ")
            guard f.count == 2, let pid = pid_t(f[0]), let t = Double(f[1]), Processes.alive(pid),
                  let now = Processes.start(pid)?.timeIntervalSince1970, abs(now - t) < 0.01,
                  // Left behind means launchd's by now. One whose Ambo still lives is that Ambo's: two test copies share these
                  // settings, and one's launch ended the other's running turns (2026-12-17).
                  Processes.parent(pid) == 1 else { continue }
            end(pid)
        }
        UserDefaults.standard.removeObject(forKey: key)
    }

    /// Every process under `pid`, read from the kernel's list in one pass.
    static func descendants(of pid: pid_t) -> [pid_t] {
        let n = proc_listallpids(nil, 0)
        guard n > 0 else { return [] }
        var all = [pid_t](repeating: 0, count: Int(n) + 64)
        let got = all.withUnsafeMutableBufferPointer { proc_listallpids($0.baseAddress, Int32($0.count * MemoryLayout<pid_t>.size)) }
        guard got > 0 else { return [] }
        var children: [pid_t: [pid_t]] = [:]
        for p in all.prefix(Int(got)) where p > 0 {
            if let pp = Processes.parent(p) { children[pp, default: []].append(p) }
        }
        var out: [pid_t] = [], stack = children[pid] ?? []
        while let p = stack.popLast() {
            out.append(p)
            stack += children[p] ?? []
        }
        return out
    }

    /// A process of group `g` started no later than `date`: the group is the one there was then, not a later one of the
    /// same id (macOS gives no pid while a group of that id has members, so a new group starts with new processes).
    static func hasMember(_ g: pid_t, startedBy date: Date) -> Bool {
        let n = proc_listpids(UInt32(PROC_PGRP_ONLY), UInt32(g), nil, 0)
        guard n > 0 else { return false }
        var pids = [pid_t](repeating: 0, count: Int(n) / MemoryLayout<pid_t>.size + 16)
        let got = pids.withUnsafeMutableBufferPointer {
            proc_listpids(UInt32(PROC_PGRP_ONLY), UInt32(g), $0.baseAddress, Int32($0.count * MemoryLayout<pid_t>.size))
        }
        guard got > 0 else { return false }
        return pids.prefix(Int(got) / MemoryLayout<pid_t>.size).contains { p in
            p > 0 && Processes.alive(p) && (Processes.start(p).map { $0 <= date } ?? false)
        }
    }

    /// The groups still ending that have a live member.
    static var alive: [pid_t] { ending.all.filter { kill(-$0, 0) == 0 } }

    /// Quitting: waits up to `seconds` for every group being ended to be gone, then kills what is left and gives the
    /// kernel a moment to take it down (SIGKILL cannot be caught or ignored).
    static func endAllBeforeQuit(within seconds: TimeInterval = 2) {
        let until = Date().addingTimeInterval(seconds)
        var left = alive
        while !left.isEmpty, Date() < until {
            usleep(50_000)
            left = alive
        }
        for pid in left { kill(-pid, SIGKILL) }
        let after = Date().addingTimeInterval(0.5)
        while !alive.isEmpty, Date() < after { usleep(20_000) }
    }
}
