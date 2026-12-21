// The process table: what the kernel says of a pid (alive, parent, group, path, arguments), for the
// CLI guard and ending a chat's processes (ProcessGroups.swift). Apart so the
// small harnesses can compile it alone.
import Darwin
import Foundation

enum Processes {
    /// The process lives: it exists and has not exited. An exited child its parent has not reaped yet (a zombie) still
    /// answers kill(pid, 0) and proc_pidinfo, so its state is read too.
    static func alive(_ pid: pid_t) -> Bool {
        guard kill(pid, 0) == 0 || errno == EPERM else { return false }
        return !zombie(pid)
    }

    /// From the kernel's process table: proc_pidinfo has nothing for a zombie (measured in the self-test
    /// run), so its state is read through sysctl.
    static func zombie(_ pid: pid_t) -> Bool {
        var kp = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &kp, &size, nil, 0) == 0, size > 0 else { return false }
        return Int32(kp.kp_proc.p_stat) == SZOMB
    }

    /// A C buffer's text up to its terminating zero.
    private static func text(_ buf: [CChar]) -> String {
        String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func info(_ pid: pid_t) -> proc_bsdinfo? {
        var i = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &i, size) == size ? i : nil
    }

    static func start(_ pid: pid_t) -> Date? {
        info(pid).map { Date(timeIntervalSince1970: Double($0.pbi_start_tvsec) + Double($0.pbi_start_tvusec) / 1_000_000) }
    }

    static func parent(_ pid: pid_t) -> pid_t? { info(pid).map { pid_t($0.pbi_ppid) } }

    static func path(_ pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        return n > 0 ? text(buf) : nil
    }

    static func group(_ pid: pid_t) -> pid_t? { info(pid).map { pid_t($0.pbi_pgid) } }

    /// Started by Ambo itself (its chats' engines, its title and usage runs), by this copy or another Ambo (a test copy
    /// beside the user's): up its parents to an Ambo app, and in the same process group as that Ambo's child it descends from.
    /// The group tells Ambo's own run from what runs under it: a version manager's shim (nvm, mise, asdf) between Ambo
    /// and the CLI is a non-interactive script whose child keeps its group, while a terminal tab's
    /// shell puts each command in a group of its own (job control) and Claude Code starts its Bash tool's shell in a new
    /// group (measured zsh under claude, pgid = its own pid), so a `claude -p` or `agy -p` typed in the
    /// Terminal panel or started by an Ambo chat's agent is listed (four hops without the group hid them all).
    static func startedByAmbo(_ pid: pid_t) -> Bool {
        var child = pid
        for _ in 0..<5 {
            guard let pp = parent(child), pp > 1 else { return false }
            if pp == getpid() || path(pp)?.hasSuffix(".app/Contents/MacOS/Ambo") == true {
                guard let mine = group(pid), let root = group(child) else { return false }
                return mine == root
            }
            child = pp
        }
        return false
    }

    /// The processes whose executable is this file (its real path).
    static func running(_ executable: String) -> [pid_t] {
        // Room for processes born between the two calls.
        var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
        let n = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        return pids.prefix(Int(max(0, n))).filter { $0 > 0 && path($0) == executable }
    }
}
