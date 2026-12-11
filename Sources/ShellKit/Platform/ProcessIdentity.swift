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
