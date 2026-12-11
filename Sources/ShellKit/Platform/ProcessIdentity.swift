import Foundation

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// Who a pid really is: its start time, which a reused pid does not share with its predecessor.
public enum ProcessIdentity {
    /// Seconds since the epoch at which `pid` started, or `nil` when the OS cannot say.
    public static func startTime(of pid: Int32) -> Double? {
        #if canImport(Darwin)
            var info = kinfo_proc()
            var size = MemoryLayout<kinfo_proc>.stride
            var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
            guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
            let started = info.kp_proc.p_un.__p_starttime
            return Double(started.tv_sec) + Double(started.tv_usec) / 1_000_000
        #else
            return nil
        #endif
    }

    /// Whether the process the entry recorded is still the one running under its pid.
    public static func isAlive(_ entry: ProcessLedgerEntry) -> Bool {
        guard kill(entry.pid, 0) == 0 || errno == EPERM else { return false }
        guard let recorded = entry.startTime, let current = startTime(of: entry.pid) else { return true }
        return abs(current - recorded) < 2
    }
}

/// Stops the process group a ledger entry names. Addressed by entry, never by name or pattern.
public enum ProcessGroupStopper {
    /// SIGTERM to the group, `grace` seconds, then SIGKILL to the group.
    /// `.alreadyExited` when the entry's process is gone, its pid was reused, or the group is the caller's own.
    public static func stop(
        _ entry: ProcessLedgerEntry, grace: TimeInterval = 1, poll: TimeInterval = 0.05
    ) async -> ProcessStopOutcome {
        let group = entry.pgid
        guard group > 1, group != getpgrp(), entry.pid == group else { return .alreadyExited }
        if kill(entry.pid, 0) == 0, let recorded = entry.startTime, let current = ProcessIdentity.startTime(of: entry.pid),
            abs(current - recorded) >= 2 {
            return .alreadyExited
        }
        guard kill(-group, 0) == 0 else { return .alreadyExited }

        _ = kill(-group, SIGTERM)
        let deadline = Date().addingTimeInterval(grace)
        while kill(-group, 0) == 0, Date() < deadline {
            try? await Task.sleep(nanoseconds: UInt64(poll * 1_000_000_000))
        }
        guard kill(-group, 0) == 0 else { return .graceful }

        sweepProcessGroup(group)
        let confirm = Date().addingTimeInterval(killConfirmationWindow)
        while kill(-group, 0) == 0, Date() < confirm {
            try? await Task.sleep(nanoseconds: UInt64(poll * 1_000_000_000))
        }
        return .hardTerminated
    }
}
