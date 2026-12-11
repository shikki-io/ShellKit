import CoreKit
import CoreKitTestSupport
import Foundation
import Testing
@testable import ShellKit

private struct NoTracking: ProcessTracking {
    func register(pid: Int32) async {}
    func unregister(pid: Int32) async {}
}

@Suite("The process ledger records who started what, and closes it")
struct ProcessLedgerTests {

    private func makeLedger() throws -> (FileProcessLedger, URL) {
        let directory = try TestScratch.forPackage(fromTestFile: #filePath).makeScratchDir(scope: "ProcessLedgerTests")
        return (FileProcessLedger(directory: directory), directory)
    }

    private func cleanUp(_ directory: URL) {
        TestScratch.forPackage(fromTestFile: #filePath).sweep(directory) { Issue.record(Comment(rawValue: $0)) }
    }

    private func sh(_ script: String) -> [String] { [HostPath.sh, "-c", script] }

    private let owner = ProcessOwner(
        lane: "shikki-08", session: "s-1", flowCorrelation: "flow-9", spec: "57988101", wave: "W2"
    )

    @Test("a tracked run writes an entry with its owner, verb, command, group and deadline")
    func entryCarriesTheOwner() async throws {
        let (ledger, directory) = try makeLedger()
        defer { cleanUp(directory) }
        let executor = TrackedShellExecutor(
            tracker: NoTracking(), ledger: ledger, owner: owner, verb: "test-gate", intent: "swift test"
        )
        let before = Date()
        _ = try await executor.run(sh("exit 0"), cwd: nil, env: nil, timeout: 30, stdin: nil)

        let entry = try #require(try ledger.entries().first)
        #expect(entry.owner == owner)
        #expect(entry.verb == "test-gate")
        #expect(entry.command == sh("exit 0"))
        #expect(entry.intent == "swift test")
        #expect(entry.pgid == entry.pid)
        let deadline = try #require(entry.deadline)
        #expect(deadline.timeIntervalSince(before) > 25 && deadline.timeIntervalSince(before) < 35)
    }

    @Test("the entry is open while the child runs and closed with its exit status after")
    func entryClosesOnExit() async throws {
        let (ledger, directory) = try makeLedger()
        defer { cleanUp(directory) }
        let executor = TrackedShellExecutor(tracker: NoTracking(), ledger: ledger, owner: owner, verb: "v")
        let run = Task { try await executor.run(sh("sleep 1; exit 3"), cwd: nil, env: nil, timeout: 30, stdin: nil) }

        var open: ProcessLedgerEntry?
        for _ in 0..<60 where open == nil {
            open = try ledger.entries().first { $0.ended == nil }
            if open == nil { try await Task.sleep(nanoseconds: 50_000_000) }
        }
        #expect(open != nil)
        _ = try await run.value

        let closed = try #require(try ledger.entries().first)
        #expect(closed.ended != nil)
        #expect(closed.exitStatus == 3)
        #expect(closed.endReason == .exited)
    }

    @Test("a timed-out run is closed too, with no exit status")
    func timeoutClosesTheEntry() async throws {
        let (ledger, directory) = try makeLedger()
        defer { cleanUp(directory) }
        let executor = TrackedShellExecutor(tracker: NoTracking(), ledger: ledger, owner: owner, verb: "v")
        _ = try? await executor.run(sh("sleep 30"), cwd: nil, env: nil, timeout: 1, stdin: nil)

        let entry = try #require(try ledger.entries().first)
        #expect(entry.ended != nil)
        #expect(entry.exitStatus == nil)
        #expect(entry.endReason == .timedOut)
    }

    @Test("a spawn with no owner is recorded as unknown")
    func unownedIsUnknown() async throws {
        let (ledger, directory) = try makeLedger()
        defer { cleanUp(directory) }
        let executor = TrackedShellExecutor(tracker: NoTracking(), ledger: ledger)
        _ = try await executor.run(sh("exit 0"), cwd: nil, env: nil, timeout: 30, stdin: nil)

        #expect(try ledger.entries().first?.owner == ProcessOwner.unknown)
    }

    @Test("an entry whose pid now belongs to another process is read as gone")
    func reusedPidIsNotAlive() throws {
        let me = getpid()
        let start = try #require(ProcessIdentity.startTime(of: me))
        func entry(startTime: Double?) -> ProcessLedgerEntry {
            ProcessLedgerEntry(
                id: "e", pid: me, pgid: me, startTime: startTime, verb: "v", command: [], cwd: nil,
                owner: .unknown, started: Date(), deadline: nil, intent: nil
            )
        }
        #expect(ProcessIdentity.isAlive(entry(startTime: start)))
        #expect(!ProcessIdentity.isAlive(entry(startTime: start - 100_000)))
    }

    @Test("a recorded entry survives a new ledger instance on the same directory")
    func persistsAcrossInstances() async throws {
        let (ledger, directory) = try makeLedger()
        defer { cleanUp(directory) }
        _ = try await TrackedShellExecutor(tracker: NoTracking(), ledger: ledger, owner: owner, verb: "v")
            .run(sh("exit 0"), cwd: nil, env: nil, timeout: 30, stdin: nil)

        #expect(try FileProcessLedger(directory: directory).entries().count == 1)
    }

    @Test("an error maps to the reason the entry ends for")
    func endReasonFromError() {
        #expect(ProcessEndReason(error: ShellError.timeout(args: ["x"], limit: 1)) == .timedOut)
        #expect(ProcessEndReason(error: CancellationError()) == .cancelled)
        #expect(ProcessEndReason(error: ShellError.launchFailed(args: ["x"], underlying: "no")) == .failed)
    }

    @Test("one undecodable file is reported and never stops other entries from being read or closed")
    func corruptFileDoesNotBlockTheLedger() async throws {
        let (ledger, directory) = try makeLedger()
        defer { cleanUp(directory) }
        let executor = TrackedShellExecutor(tracker: NoTracking(), ledger: ledger, owner: owner, verb: "v")
        _ = try await executor.run(sh("exit 0"), cwd: nil, env: nil, timeout: 30, stdin: nil)
        try Data("not json".utf8).write(to: directory.appending(path: "broken.json"))
        _ = try await executor.run(sh("exit 0"), cwd: nil, env: nil, timeout: 30, stdin: nil)

        #expect(try ledger.entries().count == 2)
        #expect(try ledger.entries().allSatisfy { $0.ended != nil })
        #expect(try ledger.unreadableEntries() == ["broken.json"])
    }

    @Test("a pid that runs but cannot be compared is unverifiable, never the same process")
    func unverifiableIsNotAlive() {
        let me = getpid()
        let entry = ProcessLedgerEntry(
            id: "e", pid: me, pgid: me, startTime: nil, verb: "v", command: [], cwd: nil,
            owner: .unknown, started: Date(), deadline: nil, intent: nil
        )
        #expect(ProcessIdentity.verdict(for: entry) == .unverifiable)
        #expect(!ProcessIdentity.isAlive(entry))
    }

    @Test("the start time is read from a /proc stat line whose command name holds spaces and parentheses")
    func parsesProcStat() {
        let line = "4242 (my (odd) cmd) S 1 4242 4242 0 -1 4194560 100 0 0 0 1 2 0 0 20 0 1 0 5000 123456 78 18446744073709551615"
        #expect(ProcessIdentity.startTime(procPidStat: line, bootTime: 1_000_000, ticksPerSecond: 100) == 1_000_050)
        #expect(ProcessIdentity.startTime(procPidStat: "garbage", bootTime: 1, ticksPerSecond: 100) == nil)
        #expect(ProcessIdentity.bootTime(procStat: "cpu 1 2 3\nbtime 1700000000\nprocesses 9\n") == 1_700_000_000)
    }
}
