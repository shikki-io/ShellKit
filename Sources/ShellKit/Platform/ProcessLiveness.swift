import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Whether a pid can still run.
///
/// ## Why this is a three-state answer
///
/// `kill(pid, 0)` succeeds on a zombie until its parent reaps it, so the
/// cheapest probe reports the dead as living. On 2026-12-19 and again on
/// 2026-12-24 that single fact deadlocked both fleet build slots: CI children
/// whose parent never reaped them held the locks, answered `kill` with
/// success, and blocked every lane for nineteen minutes with nothing running.
///
/// The fix is not simply "ask harder", because asking can fail. A probe that
/// cannot read the process table must be able to SAY so: a reclaimer that
/// treats "I could not tell" as "gone" takes a lock from a live build, which
/// is worse than leaving a dead one held. So the answer is `Bool?` — gone,
/// alive, or unknown — and callers that reclaim must require `true`.
///
/// ## Why both platform paths are here
///
/// Measured 2026-12-25, this package and shikki each had HALF the answer,
/// with opposite coverage. This package tested `/proc/<pid>/stat` for state
/// `Z`, correct on Linux and inert on Darwin, where `/proc` does not exist
/// and the guard fell through to a second `kill` — so the whole function
/// reduced to `kill` on the platform the build slots run on. shikki's
/// `MkdirSlot.isAlive` tested `kinfo_proc.kp_proc.p_stat == SZOMB`, correct
/// on Darwin, and fell back to `kill` on Linux behind a FIXME. Each was right
/// about its own platform and wrong to generalise. This is both.
public enum ProcessLiveness {
    /// True when `pid` can no longer run, false when it can, nil when the
    /// question could not be answered.
    ///
    /// A pid that exists but cannot be signalled (`EPERM`) is ALIVE: the
    /// permission error proves the process is there.
    public static func isGone(_ pid: Int32) -> Bool? {
        guard pid > 0 else { return nil }
        #if canImport(Darwin)
        return darwinIsGone(pid)
        #elseif canImport(Glibc) || canImport(Musl)
        return linuxIsGone(pid)
        #else
        return signalSaysGone(pid)
        #endif
    }

    /// True when `pid` has exited but has not been reaped. Nil when unknown.
    public static func isZombie(_ pid: Int32) -> Bool? {
        guard pid > 0 else { return nil }
        #if canImport(Darwin)
        guard let state = darwinProcessState(pid) else { return signalSaysGone(pid) == true ? false : nil }
        return state == SZOMB
        #elseif canImport(Glibc) || canImport(Musl)
        guard let state = linuxProcessState(pid) else { return nil }
        return state == "Z" || state == "X"
        #else
        return nil
        #endif
    }

    /// `kill(pid, 0)` alone: gone only when the pid does not exist.
    /// Never sufficient on its own — a zombie answers this with success.
    private static func signalSaysGone(_ pid: Int32) -> Bool? {
        if kill(pid, 0) == 0 { return false }
        switch errno {
        case ESRCH: return true
        case EPERM: return false
        default: return nil
        }
    }

    #if canImport(Darwin)
    /// The `p_stat` byte from the kernel's process table, or nil when the
    /// process is absent or unreadable.
    private static func darwinProcessState(_ pid: Int32) -> Int32? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0, size > 0 else {
            return nil
        }
        return Int32(info.kp_proc.p_stat)
    }

    private static func darwinIsGone(_ pid: Int32) -> Bool? {
        // WHY: no row in the table means gone OR unreadable; `kill` separates them.
        guard let state = darwinProcessState(pid) else { return signalSaysGone(pid) }
        if state == SZOMB { return true }
        return false
    }
    #endif

    #if canImport(Glibc) || canImport(Musl)
    /// The state letter from `/proc/<pid>/stat`, or nil when unreadable.
    private static func linuxProcessState(_ pid: Int32) -> Character? {
        let statURL = URL(fileURLWithPath: "/proc", isDirectory: true)
            .appending(path: String(pid)).appending(path: "stat")
        guard let stat = try? String(contentsOf: statURL, encoding: .utf8),
            let closing = stat.lastIndex(of: ")")
        else { return nil }
        return stat[stat.index(after: closing)...].drop { $0 == " " }.first
    }

    private static func linuxIsGone(_ pid: Int32) -> Bool? {
        // WHY: the entry vanished mid-read, or /proc is absent; `kill` answers the first.
        guard let state = linuxProcessState(pid) else { return signalSaysGone(pid) }
        return state == "Z" || state == "X"
    }
    #endif
}

/// True when `pid` can no longer run, treating an unanswerable probe as
/// "still running" so a caller that cannot express doubt never reclaims on it.
///
/// Prefer ``ProcessLiveness/isGone(_:)``, which keeps the third answer.
func processIsGone(_ pid: Int32) -> Bool {
    ProcessLiveness.isGone(pid) ?? false
}
