import Foundation

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// Process-group signalling: the public face of the helpers in `PosixSignal.swift`.
///
/// ShellKit is the fleet's process SSoT, so the rule that a reaper must signal
/// the GROUP rather than the pid belongs here and not in each caller. A child
/// that forks its own children — `swift build` forking `swift-frontend`, or
/// `swift test` forking `swiftpm-testing-helper` — leaves grandchildren that a
/// pid-targeted kill never reaches. They survive the parent's death, re-parent
/// to `launchd`, and hold CPU and build slots long after the run that started
/// them was reported finished.
///
/// The logic was already written and correct, and `internal`, so every consumer
/// outside ShellKit had to duplicate it. kagami was about to, which is what
/// prompted the export.
///
/// ## A group kill is one character from catastrophe
///
/// `kill(-pid, …)` signals a process GROUP. Two values turn that into a weapon
/// pointed at the caller: the caller's own group, and `-1`, which POSIX defines
/// as "every process the caller has permission to signal". Both are guarded
/// here rather than in the callers, because a caller that forgets does not get
/// a bug report — it kills the session.
public enum ProcessGroup {

    /// The group a freshly spawned child leads.
    ///
    /// A child already reaped answers `-1` to `getpgid`; its own pid is returned
    /// instead, so the result is NEVER the `-1` that would make a later group
    /// signal reach every process the caller may signal.
    public static func spawned(of pid: pid_t) -> pid_t {
        spawnedGroup(of: pid)
    }

    /// Whether `pid` leads its own process group, so signalling that group
    /// cannot reach the caller.
    ///
    /// TRUE for a child spawned by Foundation's `Process`: it is placed in a
    /// group of its own, which `foundationProcessChildLeadsItsOwnGroup`
    /// measures rather than assumes.
    public static func leadsOwn(_ pid: pid_t) -> Bool {
        leadsOwnProcessGroup(pid)
    }

    /// Signal the whole group `pid` leads; refuse, returning `false`, when it
    /// does not lead one.
    ///
    /// The refusal is the feature: it is what keeps a reaper that was handed the
    /// wrong pid from signalling the group its own tool runs in.
    ///
    /// It does NOT make this inert for ordinary children. A child spawned by
    /// Foundation's `Process` leads a group of its own, so the signal is
    /// delivered and reaches the grandchildren that child forked — which is the
    /// whole point, since those are what a pid-targeted kill leaves behind.
    /// This was measured after the opposite was assumed; see the tests.
    @discardableResult
    public static func signalIfLeader(_ pid: pid_t, _ signal: Int32) -> Bool {
        signalGroupIfLeader(pid, signal)
    }

    /// `SIGKILL` every remaining member of `pgid`, including after its leader was
    /// reaped. Never touches the caller's own group, and never `-1`.
    public static func sweep(_ pgid: pid_t) {
        sweepProcessGroup(pgid)
    }
}
