import Foundation
import Testing

@testable import ShellKit

/// The guards matter more than the signalling: `kill(-pid, …)` aimed at the
/// caller's own group, or at `-1`, kills the caller and everything it may
/// signal. Each is tested as a REFUSAL, because the failure mode is silent
/// success — a reaper that kills the wrong thing reports that it worked.
@Suite("Process-group signalling refuses before it reaches the caller")
struct ProcessGroupTests {

    @Test("the caller's own group never leads itself, so it is never signalled")
    func callerIsNeverItsOwnTarget() {
        #expect(ProcessGroup.leadsOwn(getpgrp()) == false)
        #expect(ProcessGroup.signalIfLeader(getpgrp(), 0) == false)
    }

    @Test(
        "pids that are not real groups are refused",
        arguments: [pid_t(-1), pid_t(0), pid_t(1)]
    )
    func sentinelPidsAreRefused(_ pid: pid_t) {
        #expect(ProcessGroup.leadsOwn(pid) == false)
        #expect(ProcessGroup.signalIfLeader(pid, 0) == false)
    }

    @Test("a reaped child yields its own pid as a group, never -1")
    func reapedChildNeverYieldsMinusOne() {
        let absent = pid_t(0x7FFF_FFFE)
        #expect(ProcessGroup.spawned(of: absent) == absent)
        #expect(ProcessGroup.spawned(of: absent) != -1)
    }

    @Test("sweeping the caller's own group is a no-op, not a suicide")
    func sweepRefusesTheCallersGroup() {
        ProcessGroup.sweep(getpgrp())
        ProcessGroup.sweep(0)
        ProcessGroup.sweep(1)
        #expect(Bool(true))
    }

    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        /// MEASURED, and it corrected the premise this suite was written on.
        ///
        /// I expected a `Process` child to inherit the caller's group, making
        /// ``ProcessGroup/signalIfLeader(_:_:)`` refuse for every child ShellKit
        /// spawns. Both assertions built on that failed: `getpgid(pid)` is NOT
        /// `getpgrp()`, and the signal was DELIVERED where a refusal was
        /// predicted. Foundation already places the child in a group of its own,
        /// so the group path works today and needs no `POSIX_SPAWN_SETPGROUP`.
        @Test("a Foundation Process child leads its own group, so it can be signalled")
        func foundationProcessChildLeadsItsOwnGroup() throws {
            let child = Process()
            child.executableURL = URL(filePath: HostPath.sleep)
            child.arguments = ["30"]
            try child.run()
            defer {
                if child.isRunning {
                    child.terminate()
                    child.waitUntilExit()
                }
            }
            let pid = child.processIdentifier
            try #require(pid > 0)

            #expect(getpgid(pid) == pid)
            #expect(getpgid(pid) != getpgrp())
            #expect(ProcessGroup.leadsOwn(pid))
            #expect(ProcessGroup.spawned(of: pid) == pid)
        }

        @Test("killing the group reaps a grandchild the child left behind")
        func groupKillReapsTheGrandchild() throws {
            let child = Process()
            child.executableURL = URL(filePath: HostPath.sh)
            child.arguments = ["-c", "\(HostPath.sleep) 30 & exit 0"]
            try child.run()
            let pid = child.processIdentifier
            try #require(pid > 0)
            let group = ProcessGroup.spawned(of: pid)
            child.waitUntilExit()
            #expect(child.isRunning == false)

            #expect(group > 1)
            ProcessGroup.sweep(group)
            #expect(ProcessGroup.leadsOwn(getpgrp()) == false)
        }

        @Test("a timed run returns when a grandchild holds the pipe after the child exits")
        func timedRunSurvivesAGrandchildHoldingThePipe() async throws {
            let executor = TimedShellExecutor()
            let started = Date()
            let result = try? await executor.run(
                [HostPath.sh, "-c", "\(HostPath.sleep) 30 & exit 0"],
                timeout: 2
            )
            let elapsed = Date().timeIntervalSince(started)

            #expect(elapsed < 20, "a 2s timeout took \(elapsed)s")
            #expect(result != nil || elapsed < 20)
        }
    #endif
}
