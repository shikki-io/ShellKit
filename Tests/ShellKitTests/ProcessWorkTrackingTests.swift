import CoreKit
import Foundation
import Testing

@testable import ShellKit

private let epoch = Date(timeIntervalSince1970: 1_700_000_000)

private func makeEntry(
    id: String = "entry-1",
    pid: Int32 = 4786,
    startTime: Double? = 1234.5,
    ended: Date? = nil,
    exitStatus: Int32? = nil,
    endReason: ProcessEndReason? = nil,
    activity: WorkActivity = WorkActivity()
) -> ProcessLedgerEntry {
    ProcessLedgerEntry(
        id: id, pid: pid, pgid: pid, startTime: startTime, verb: "build",
        command: ["swift", "build"], cwd: nil, owner: ProcessOwner(lane: "disk-lane"),
        started: epoch, deadline: epoch.addingTimeInterval(600), intent: "compile",
        ended: ended, exitStatus: exitStatus, endReason: endReason, activity: activity)
}

private func makeLedgerDirectory() -> URL {
    URL(fileURLWithPath: NSTemporaryDirectory())
        .appending(path: "shellkit-ledger-\(UUID().uuidString)")
}

@Suite("A process entry projects onto the neutral record")
struct ProcessTrackedWorkSuite {
    @Test("the projection always declares that it needs a shell")
    func projectionRequiresAShell() {
        #expect(makeEntry().trackedWork.requirements == [.shell])
        #expect(makeEntry().trackedWork.canRun(given: []) == false)
    }

    @Test("owner, timing and activity cross the projection")
    func projectionCarriesTheFacts() {
        var activity = WorkActivity()
        activity.observeOutput("Compiling 12/40", at: epoch) { _ in
            WorkProgress(completed: 12, total: 40, label: "modules")
        }
        let work = makeEntry(activity: activity).trackedWork
        #expect(work.owner.lane == "disk-lane")
        #expect(work.started == epoch)
        #expect(work.deadline == epoch.addingTimeInterval(600))
        #expect(work.activity.progress?.completed == 12)
        #expect(work.activity.lastLines == ["Compiling 12/40"])
    }

    @Test("an entry with no verb still names its kind")
    func emptyVerbStillHasAKind() {
        let entry = ProcessLedgerEntry(
            id: "x", pid: 1, pgid: 1, startTime: nil, verb: "", command: ["git"], cwd: nil,
            owner: .unknown, started: epoch, deadline: nil, intent: nil)
        #expect(entry.trackedWork.kind == "process")
    }

    @Test("every end reason maps onto a neutral one")
    func endReasonsMap() {
        #expect(ProcessEndReason.exited.workEndReason == .ended)
        #expect(ProcessEndReason.timedOut.workEndReason == .timedOut)
        #expect(ProcessEndReason.cancelled.workEndReason == .cancelled)
        #expect(ProcessEndReason.failed.workEndReason == .failed)
    }

    @Test("an unfinished entry projects no ending")
    func unfinishedProjectsNoEnding() {
        let work = makeEntry().trackedWork
        #expect(work.hasEnded == false)
        #expect(work.endedSuccessfully == nil)
    }
}

@Suite("An entry written before activity existed still decodes")
struct ProcessLedgerBackCompatSuite {
    /// The entry shape ShellKit wrote before 0.17, as its own Codable type.
    ///
    /// One Codable type per wire shape, so the CODEC decides how a `Date` is
    /// written rather than my memory of it. The first version of this fixture
    /// was hand-written JSON with a numeric `started` and failed, because
    /// `JSONCodec` writes a Date as an ISO-8601 string — a reminder that a
    /// literal fixture tests the author's recollection of a format, not the
    /// format.
    private struct LegacyEntry: Codable {
        let id: String
        let pid: Int32
        let pgid: Int32
        let startTime: Double?
        let verb: String
        let command: [String]
        let cwd: String?
        let owner: WorkOwner
        let started: Date
        let deadline: Date?
        let intent: String?
    }

    private func legacyEncoding(id: String) throws -> Data {
        try JSONCodec().encode(
            LegacyEntry(
                id: id, pid: 4786, pgid: 4786, startTime: 1234.5, verb: "build",
                command: ["swift", "build"], cwd: nil, owner: WorkOwner(lane: "disk-lane"),
                started: epoch, deadline: epoch.addingTimeInterval(600), intent: "compile"))
    }

    @Test("a pre-0.17 entry reads, with an empty activity")
    func legacyEntryDecodes() throws {
        let entry = try JSONCodec().decode(
            ProcessLedgerEntry.self, from: try legacyEncoding(id: "old-1"))
        #expect(entry.id == "old-1")
        #expect(entry.pid == 4786)
        #expect(entry.owner.lane == "disk-lane")
        #expect(entry.activity.outputBytes == 0)
        #expect(entry.activity.lastActivityAt == nil)
    }

    @Test("a legacy entry survives a round trip through the ledger")
    func legacyEntrySurvivesTheLedger() throws {
        let directory = makeLedgerDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let legacy = try legacyEncoding(id: "old-2")
        try legacy.write(to: directory.appending(path: "old-2").appendingPathExtension("json"))
        let ledger = FileProcessLedger(directory: directory)
        #expect(try ledger.entries().count == 1)
        #expect(try ledger.unreadableEntries().isEmpty)
        #expect(try ledger.entries().first?.activity.outputBytes == 0)
    }

    @Test("an entry written today round-trips with its activity intact")
    func currentEntryKeepsActivity() throws {
        var activity = WorkActivity()
        activity.observeOutput("line\n", at: epoch)
        activity.observeError("bad\n", at: epoch)
        let entry = makeEntry(activity: activity)
        let codec = JSONCodec()
        let back = try codec.decode(ProcessLedgerEntry.self, from: codec.encode(entry))
        #expect(back.activity.outputBytes == entry.activity.outputBytes)
        #expect(back.activity.errorBytes == entry.activity.errorBytes)
        #expect(
            back.activity.lastLines == ["line", "bad"],
            "the tail interleaves BOTH streams — observeError absorbs a line too")
    }
}

@Suite("Liveness for a pid-backed entry")
struct ProcessEntryLivenessSuite {
    @Test("a closed entry is gone whatever its pid now holds")
    func closedEntryIsGone() {
        let entry = makeEntry(ended: epoch, exitStatus: 0, endReason: .exited)
        #expect(ProcessEntryLiveness.isGone(entry) == true)
    }

    @Test("this process, recorded with its real start time, is alive")
    func selfIsAlive() throws {
        let pid = getpid()
        let startTime = try #require(ProcessIdentity.startTime(of: pid))
        #expect(ProcessEntryLiveness.isGone(makeEntry(pid: pid, startTime: startTime)) == false)
    }

    @Test("a recycled pid means the recorded work is gone, not running")
    func recycledPidIsGone() {
        let entry = makeEntry(pid: getpid(), startTime: 1)
        #expect(ProcessEntryLiveness.isGone(entry) == true)
    }

    @Test("a live pid with no recorded start time cannot be judged")
    func noStartTimeIsUnknown() {
        #expect(ProcessEntryLiveness.isGone(makeEntry(pid: getpid(), startTime: nil)) == nil)
    }

    @Test("an id the ledger does not know teaches nothing")
    func unknownIdIsUnknown() throws {
        let directory = makeLedgerDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let ledger = FileProcessLedger(directory: directory)
        let probe = ProcessLedgerLiveness(ledger: ledger)
        #expect(probe.isGone(makeEntry().trackedWork) == nil)
    }

    @Test("the probe answers from the entry the ledger holds")
    func probeReadsTheLedger() throws {
        let directory = makeLedgerDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let ledger = FileProcessLedger(directory: directory)
        let entry = makeEntry(ended: epoch, exitStatus: 0, endReason: .exited)
        try ledger.record(entry)
        #expect(ProcessLedgerLiveness(ledger: ledger).isGone(entry.trackedWork) == true)
    }
}

@Suite("A tracked run publishes what it has seen", .serialized)
struct TrackedRunActivitySuite {
    private struct NoTracking: ProcessTracking {
        func register(pid: Int32) async {}
        func unregister(pid: Int32) async {}
    }

    @Test("the closed entry carries the bytes and lines the child produced")
    func activityReachesTheLedger() async throws {
        let directory = makeLedgerDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let ledger = FileProcessLedger(directory: directory)
        let executor = TrackedShellExecutor(
            tracker: NoTracking(), ledger: ledger, owner: ProcessOwner(lane: "test"),
            verb: "echo")
        _ = try await executor.run(
            [HostPath.sh, "-c", "echo one; echo two 1>&2"],
            cwd: nil, env: nil, timeout: 30, stdin: nil)
        let entry = try #require(try ledger.entries().first)
        #expect(entry.activity.outputBytes > 0)
        #expect(entry.activity.errorBytes > 0)
        #expect(entry.activity.lastLines.contains("one"))
        #expect(entry.activity.lastActivityAt != nil)
        #expect(entry.endReason == .exited)
    }

    @Test("a reading supplied by the caller lands on the entry")
    func progressReadingLandsOnTheEntry() async throws {
        let directory = makeLedgerDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let ledger = FileProcessLedger(directory: directory)
        let executor = TrackedShellExecutor(
            tracker: NoTracking(), ledger: ledger, verb: "echo",
            progressReading: { line in
                WorkProgress(completed: line.count, total: 99, label: "chars")
            })
        _ = try await executor.run(
            [HostPath.sh, "-c", "echo abcd"], cwd: nil, env: nil, timeout: 30, stdin: nil)
        let entry = try #require(try ledger.entries().first)
        #expect(entry.activity.progress?.completed == 4)
        #expect(entry.activity.progress?.label == "chars")
    }

    /// The regression 0.17.0 shipped.
    ///
    /// An hour of pacing means no throttled write can possibly fire, so if the
    /// bytes are on disk the END-OF-RUN FLUSH is the only thing that put them
    /// there. Before the fix, `close` wrote only the terminal fields, so
    /// everything since the last paced write was lost — and with the 2 s
    /// default that is most of a short run.
    @Test("a run shorter than the pacing window still records BOTH streams")
    func pacingDoesNotLoseAShortRun() async throws {
        let directory = makeLedgerDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let ledger = FileProcessLedger(directory: directory)
        let executor = TrackedShellExecutor(
            tracker: NoTracking(), ledger: ledger, verb: "echo",
            publishEvery: .seconds(3600))
        _ = try await executor.run(
            [HostPath.sh, "-c", "echo one; echo two 1>&2"],
            cwd: nil, env: nil, timeout: 30, stdin: nil)
        let entry = try #require(try ledger.entries().first)
        #expect(entry.activity.outputBytes > 0, "stdout lost to the pacing window")
        #expect(entry.activity.errorBytes > 0, "stderr lost to the pacing window")
        #expect(entry.activity.lastLines.contains("two"))
        #expect(entry.ended != nil, "the flush must not stop close from running")
        #expect(entry.endReason == .exited)
    }

    @Test("stderr arriving with no stdout at all is still recorded")
    func stderrOnlyIsRecorded() async throws {
        let directory = makeLedgerDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let ledger = FileProcessLedger(directory: directory)
        let executor = TrackedShellExecutor(
            tracker: NoTracking(), ledger: ledger, verb: "echo",
            publishEvery: .seconds(3600))
        _ = try await executor.run(
            [HostPath.sh, "-c", "echo only-stderr 1>&2"],
            cwd: nil, env: nil, timeout: 30, stdin: nil)
        let entry = try #require(try ledger.entries().first)
        #expect(entry.activity.errorBytes > 0)
        #expect(entry.activity.outputBytes == 0)
        #expect(entry.activity.lastActivityAt != nil)
    }

    @Test("a run with no ledger still succeeds")
    func noLedgerStillRuns() async throws {
        let executor = TrackedShellExecutor(tracker: NoTracking())
        let result = try await executor.run(
            [HostPath.sh, "-c", "echo fine"], cwd: nil, env: nil, timeout: 30, stdin: nil)
        #expect(result.exitCode == 0)
    }
}
