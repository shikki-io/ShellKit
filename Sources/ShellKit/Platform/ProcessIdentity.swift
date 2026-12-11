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
    /// Two start times closer than this are the same process; the OS clocks round to whole seconds.
    public static let startTimeTolerance: Double = 2

    /// What a recorded entry says about the process now running under its pid.
    public enum Verdict: Sendable, Equatable {
        /// The pid is gone.
        case gone
        /// The pid runs the process the entry recorded.
        case sameProcess
        /// The pid runs a different process: it was reused.
        case differentProcess
        /// The entry or the OS gave no start time, so the pid cannot be told from a reused one.
        case unverifiable
    }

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
            let proc = URL(filePath: PlatformPaths.pathSeparator).appending(path: "proc")
            guard let stat = try? String(contentsOf: proc.appending(components: String(pid), "stat"), encoding: .utf8),
                let system = try? String(contentsOf: proc.appending(path: "stat"), encoding: .utf8),
                let boot = bootTime(procStat: system)
            else { return nil }
            return startTime(procPidStat: stat, bootTime: boot, ticksPerSecond: Double(sysconf(Int32(_SC_CLK_TCK))))
        #else
            return nil
        #endif
    }

    /// The start time from a `/proc/<pid>/stat` line: field 22, in clock ticks after boot. The command name is the
    /// parenthesised field 2 and may itself hold spaces and parentheses, so the fields are counted after the last `)`.
    static func startTime(procPidStat: String, bootTime: Double, ticksPerSecond: Double) -> Double? {
        guard ticksPerSecond > 0, let close = procPidStat.lastIndex(of: ")") else { return nil }
        let fields = procPidStat[procPidStat.index(after: close)...].split(separator: " ")
        guard fields.count > 19, let ticks = Double(fields[19]) else { return nil }
        return bootTime + ticks / ticksPerSecond
    }

    /// The `btime` line of `/proc/stat`: seconds since the epoch at which the machine booted.
    static func bootTime(procStat: String) -> Double? {
        procStat.split(separator: "\n")
            .first { $0.hasPrefix("btime ") }
            .flatMap { Double($0.dropFirst("btime ".count)) }
    }

    /// What the entry says about the pid now. A pid that runs but cannot be compared is `.unverifiable`, never `.sameProcess`.
    public static func verdict(for entry: ProcessLedgerEntry) -> Verdict {
        guard kill(entry.pid, 0) == 0 || errno == EPERM else { return .gone }
        guard let recorded = entry.startTime, let current = startTime(of: entry.pid) else { return .unverifiable }
        return abs(current - recorded) < startTimeTolerance ? .sameProcess : .differentProcess
    }

    /// Whether the process the entry recorded is still the one running under its pid.
    public static func isAlive(_ entry: ProcessLedgerEntry) -> Bool {
        verdict(for: entry) == .sameProcess
    }
}

/// Stops the process group a ledger entry names. Addressed by entry, never by name or pattern.
public enum ProcessGroupStopper {
    /// SIGTERM to the group, `grace` seconds, then SIGKILL to the group.
    /// `.alreadyExited` when the entry's process is gone, its pid was reused or cannot be verified, or the group is the
    /// caller's own. A group is signalled only when its leader is verified as the recorded process, or is gone and
    /// members remain (a pid cannot be reused while its group lives).
    public static func stop(
        _ entry: ProcessLedgerEntry, grace: TimeInterval = 1, poll: TimeInterval = 0.05
    ) async -> ProcessStopOutcome {
        let group = entry.pgid
        guard group > 1, group != getpgrp(), entry.pid == group else { return .alreadyExited }
        switch ProcessIdentity.verdict(for: entry) {
        case .differentProcess, .unverifiable: return .alreadyExited
        case .sameProcess, .gone: break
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
