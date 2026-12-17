import Foundation
import Testing
@testable import ShellKit

@Suite("Stopping a ledger entry stops its whole group, and only that group")
struct ProcessGroupStopperTests {

    private func spawn(_ script: String) throws -> (process: Process, firstLine: Pipe) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: HostPath.sh)
        process.arguments = ["-c", script]
        let pipe = Pipe()
        process.standardOutput = pipe
        try withCleanChildSignals { try process.run() }
        return (process, pipe)
    }

    private func waitUntilGone(_ pid: Int32, within seconds: TimeInterval = 5) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while kill(pid, 0) == 0, Date() < deadline { try? await Task.sleep(nanoseconds: 50_000_000) }
        return kill(pid, 0) != 0
    }

    private func grandchildPid(_ pipe: Pipe) -> Int32? {
        let text = String(data: pipe.fileHandleForReading.availableData, encoding: .utf8) ?? ""
        return Int32(text.trimmingCharacters(in: .whitespacesAndNewlines))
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
        let (process, pipe) = try spawn("trap '' TERM; \(HostPath.sh) -c 'trap \"\" TERM; echo $$; exec \(HostPath.sleep) 60' & wait")
        let grandchild = try #require(grandchildPid(pipe))
        #expect(kill(grandchild, 0) == 0)
        let outcome = await ProcessGroupStopper.stop(entry(for: process), grace: 0.3)
        #expect(outcome == .hardTerminated)
        process.waitUntilExit()
        #expect(await waitUntilGone(grandchild))
    }

    @Test("stopping the same entry again reports it already gone")
    func secondStopIsIdempotent() async throws {
        let (process, _) = try spawn("exec \(HostPath.sleep) 60")
        let recorded = entry(for: process)
        _ = await ProcessGroupStopper.stop(recorded, grace: 0.3)
        process.waitUntilExit()
        #expect(await ProcessGroupStopper.stop(recorded, grace: 0.3) == .alreadyExited)
    }

    @Test("an entry whose pid was reused is never signalled")
    func reusedPidIsLeftAlone() async throws {
        let (process, _) = try spawn("exec \(HostPath.sleep) 60")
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

    @Test("an entry with no recorded start time is never signalled: the pid cannot be told from a reused one")
    func unverifiableEntryIsLeftAlone() async throws {
        let (process, _) = try spawn("exec \(HostPath.sleep) 60")
        defer { process.terminate(); process.waitUntilExit() }
        let unknown = ProcessLedgerEntry(
            id: "u", pid: process.processIdentifier, pgid: process.processIdentifier, startTime: nil, verb: "test",
            command: [], cwd: nil, owner: .unknown, started: Date(), deadline: nil, intent: nil
        )
        #expect(await ProcessGroupStopper.stop(unknown, grace: 0.2) == .alreadyExited)
        #expect(process.isRunning)
    }
}
