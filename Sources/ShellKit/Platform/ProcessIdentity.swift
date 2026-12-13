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
        #elseif os(Linux)
            let proc = URL(fileURLWithPath: "/proc", isDirectory: true)
            guard let stat = try? String(contentsOf: proc.appending(path: String(pid)).appending(path: "stat"), encoding: .utf8),
                let system = try? String(contentsOf: proc.appending(path: "stat"), encoding: .utf8),
                let boot = bootTime(procStat: system)
            else { return nil }
            return startTime(procPidStat: stat, bootTime: boot, ticksPerSecond: Double(sysconf(Int32(_SC_CLK_TCK))))
        #else
            return nil
        #endif
    }

    /// The start time from one `/proc/<pid>/stat` line: field 22, in clock ticks after boot. The command name is the parenthesised
    /// field 2 and may itself hold spaces and parentheses, so the fields are counted after the LAST `)`: the first of them is field 3.
    static func startTime(procPidStat: String, bootTime: Double, ticksPerSecond: Double) -> Double? {
        guard ticksPerSecond > 0, let close = procPidStat.lastIndex(of: ")") else { return nil }
        let fields = procPidStat[procPidStat.index(after: close)...].split(separator: " ")
        guard fields.count > 19, let ticks = Double(fields[19]) else { return nil }
        return bootTime + ticks / ticksPerSecond
    }

    /// The `btime` line of `/proc/stat`: seconds since the epoch at which the machine booted.
    static func bootTime(procStat: String) -> Double? {
        for line in procStat.split(separator: "\n") where line.hasPrefix("btime ") {
            return Double(line.dropFirst("btime ".count).trimmingCharacters(in: .whitespaces))
        }
        return nil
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
