import Foundation
import Testing
@testable import ShellKit

@Suite("Stopping a ledger entry stops its whole group, and only that group")
struct ProcessGroupStopperTests {

    private func spawn(_ script: String) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: HostPath.sh)
        process.arguments = ["-c", script]
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        return process
    }

    private func entry(for process: Process, startTime: Double? = nil) -> ProcessLedgerEntry {
        let pid = process.processIdentifier
        return ProcessLedgerEntry(
            id: "e-\(pid)", pid: pid, pgid: pid, startTime: startTime ?? ProcessIdentity.startTime(of: pid),
            verb: "test", command: [], cwd: nil, owner: .unknown, started: Date(), deadline: nil, intent: nil
        )
    }

    @Test("a group whose members ignore SIGTERM is killed and reported hard-terminated")
    func stopsStubbornGroup() async throws {
        let process = try spawn("(trap '' TERM; exec \(HostPath.sleep) 60) & trap '' TERM; wait")
        try await Task.sleep(nanoseconds: 300_000_000)
        let outcome = await ProcessGroupStopper.stop(entry(for: process), grace: 0.3)
        #expect(outcome == .hardTerminated)
        process.waitUntilExit()
        #expect(kill(-process.processIdentifier, 0) != 0)
    }

    @Test("stopping the same entry again reports it already gone")
    func secondStopIsIdempotent() async throws {
        let process = try spawn("exec \(HostPath.sleep) 60")
        let recorded = entry(for: process)
        _ = await ProcessGroupStopper.stop(recorded, grace: 0.3)
        process.waitUntilExit()
        #expect(await ProcessGroupStopper.stop(recorded, grace: 0.3) == .alreadyExited)
    }

    @Test("an entry whose pid was reused is never signalled")
    func reusedPidIsLeftAlone() async throws {
        let process = try spawn("exec \(HostPath.sleep) 60")
        defer { process.terminate(); process.waitUntilExit() }
        let stale = entry(for: process, startTime: (ProcessIdentity.startTime(of: process.processIdentifier) ?? 0) - 100_000)
        #expect(await ProcessGroupStopper.stop(stale, grace: 0.3) == .alreadyExited)
        #expect(process.isRunning)
    }

    @Test("the caller's own group is never signalled")
    func refusesOwnGroup() async {
        let own = ProcessLedgerEntry(
            id: "own", pid: getpid(), pgid: getpgrp(), startTime: ProcessIdentity.startTime(of: getpid()),
            verb: "test", command: [], cwd: nil, owner: .unknown, started: Date(), deadline: nil, intent: nil
        )
        #expect(await ProcessGroupStopper.stop(own, grace: 0.1) == .alreadyExited)
    }
}
