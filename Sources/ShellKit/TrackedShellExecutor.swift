import CoreKit
import Foundation

/// Something that wants to know which child pids are alive, such as a kernel's subprocess ledger.
public protocol ProcessTracking: Sendable {
    /// Called once with the child's pid, after it launched.
    func register(pid: Int32) async
    /// Called once after that child exited, timed out or failed.
    func unregister(pid: Int32) async
}

/// A `ShellExecutorProtocol` that registers each child pid with a ``ProcessTracking`` while it runs.
/// A `nil` stdin gives the child `/dev/null`.
public struct TrackedShellExecutor: ShellExecutorProtocol {
    private let tracker: any ProcessTracking
    private let ledger: (any ProcessLedger)?
    private let owner: ProcessOwner
    private let verb: String
    private let intent: String?
    private let onLedgerFailure: @Sendable (any Error) -> Void
    private let publishEvery: Duration
    private let progressReading: (@Sendable (String) -> WorkProgress)?
    private let lineLimit: Int

    public init(tracker: any ProcessTracking) {
        self.init(tracker: tracker, ledger: nil)
    }

    /// Also writes each child into `ledger`, owned by `owner`, and closes the entry when the child ends.
    /// A ledger failure never fails the command; it is handed to `onLedgerFailure`.
    public init(
        tracker: any ProcessTracking,
        ledger: (any ProcessLedger)?,
        owner: ProcessOwner = .unknown,
        verb: String = "",
        intent: String? = nil,
        onLedgerFailure: @escaping @Sendable (any Error) -> Void = { _ in },
        publishEvery: Duration = .seconds(2),
        lineLimit: Int = 20,
        progressReading: (@Sendable (String) -> WorkProgress)? = nil
    ) {
        self.tracker = tracker
        self.ledger = ledger
        self.owner = owner
        self.verb = verb
        self.intent = intent
        self.onLedgerFailure = onLedgerFailure
        self.publishEvery = publishEvery
        self.lineLimit = lineLimit
        self.progressReading = progressReading
    }

    public func run(
        _ args: [String],
        cwd: String?,
        env: [String: String]?,
        timeout: TimeInterval,
        stdin: Data?
    ) async throws -> ShellCommandResult {
        let (pids, spawned) = AsyncStream.makeStream(of: Int32.self)
        let registration = Task { [tracker] () -> Int32? in
            for await pid in pids {
                await tracker.register(pid: pid)
                return pid
            }
            return nil
        }
        let entryID = UUID().uuidString
        let opened = LockedState(false)
        let (ledger, owner, verb, intent, onLedgerFailure) = (ledger, owner, verb, intent, onLedgerFailure)
        let (publishEvery, progressReading) = (publishEvery, progressReading)
        let publisher = ActivityPublisher(
            ledger: ledger, publishEvery: publishEvery, lineLimit: lineLimit,
            reading: progressReading, onFailure: onLedgerFailure)
        let outcome: Result<ShellCommandResult, Error>
        do {
            outcome = .success(try await TimedShellExecutor().runStreaming(
                args, cwd: cwd, env: env, timeout: timeout, stdin: stdin,
                onStdout: { publisher.observe($0, isError: false) },
                onStderr: { publisher.observe($0, isError: true) },
                onSpawn: { pid in
                    spawned.yield(pid)
                    guard let ledger else { return }
                    let entry = ProcessLedgerEntry(
                        id: entryID, pid: pid, pgid: spawnedGroup(of: pid), startTime: ProcessIdentity.startTime(of: pid),
                        verb: verb, command: args, cwd: cwd, owner: owner, started: Date(),
                        deadline: Date().addingTimeInterval(timeout), intent: intent
                    )
                    do {
                        try ledger.record(entry)
                        publisher.opened(entry)
                        opened.withLock { $0 = true }
                    } catch {
                        onLedgerFailure(error)
                    }
                }
            ))
        } catch {
            outcome = .failure(error)
        }
        spawned.finish()
        if let ledger, opened.withLock({ $0 }) {
            let status: Int32?
            let reason: ProcessEndReason
            switch outcome {
            case .success(let result): (status, reason) = (result.exitCode, .exited)
            case .failure(let error): (status, reason) = (nil, ProcessEndReason(error: error))
            }
            do {
                // WHY: close() sets only the terminal fields, so the final activity must land first.
                if let final = publisher.flush() { try ledger.update(final) }
                try ledger.close(id: entryID, exitStatus: status, reason: reason, ended: Date())
            } catch {
                onLedgerFailure(error)
            }
        }
        if let pid = await registration.value {
            await tracker.unregister(pid: pid)
        }
        return try outcome.get()
    }
}

/// Accumulates what a child writes and republishes its ledger entry, paced.
///
/// A separate type rather than a closure inside `run`, for two reasons. It
/// kept that function under the complexity ceiling, and more usefully it puts
/// the throttle where it can be reasoned about: the entry is a FILE another
/// process reads, and a chatty child writes thousands of chunks. Rewriting the
/// record on each one turns following a build into a disk-bound loop — on the
/// machine that prompted this work, disk was already the binding constraint.
///
/// The activity accumulates on EVERY chunk; only the write is paced. Nothing
/// is lost BECAUSE `flush()` is called when the run ends — without that final
/// write the pacing would discard whatever arrived in the last window, which
/// for a sub-second run is almost all of it.
private struct ActivityPublisher: Sendable {
    private struct State {
        var activity: WorkActivity
        var entry: ProcessLedgerEntry?
        var publishedAt: Date = .distantPast
    }

    private let ledger: (any ProcessLedger)?
    private let publishEvery: Duration
    private let reading: (@Sendable (String) -> WorkProgress)?
    private let onFailure: @Sendable (any Error) -> Void
    private let state: LockedState<State>

    init(
        ledger: (any ProcessLedger)?,
        publishEvery: Duration,
        lineLimit: Int,
        reading: (@Sendable (String) -> WorkProgress)?,
        onFailure: @escaping @Sendable (any Error) -> Void
    ) {
        self.ledger = ledger
        self.publishEvery = publishEvery
        self.reading = reading
        self.onFailure = onFailure
        self.state = LockedState(State(activity: WorkActivity(lineLimit: lineLimit)))
    }

    /// Called once the entry exists, so activity has somewhere to be written.
    func opened(_ entry: ProcessLedgerEntry) {
        state.withLock { $0.entry = entry }
    }

    /// Record a chunk, and republish if the pacing interval has elapsed.
    func observe(_ chunk: Data, isError: Bool) {
        guard let ledger, let text = String(data: chunk, encoding: .utf8), !text.isEmpty, let due = accumulate(text, isError: isError, at: Date()) else { return }
        do { try ledger.update(due) } catch { onFailure(error) }
    }

    /// The entry carrying everything observed, regardless of the throttle.
    ///
    /// Called once when the run ends. WITHOUT THIS THE THROTTLE LOSES DATA
    /// PERMANENTLY rather than delaying it: `close` writes only the terminal
    /// fields, so whatever accumulated since the last paced write never
    /// reached disk. With the default 2 s pacing that is MOST of a short
    /// run — the first chunk writes, and everything in the next two seconds
    /// did not. The doc above used to claim nothing was lost; it was wrong,
    /// and this is what makes it true.
    func flush() -> ProcessLedgerEntry? {
        state.withLock { state in
            guard var entry = state.entry else { return nil }
            entry.activity = state.activity
            state.entry = entry
            state.publishedAt = Date()
            return entry
        }
    }

    /// The entry to republish, or nil when there is nothing to write yet.
    private func accumulate(_ text: String, isError: Bool, at now: Date) -> ProcessLedgerEntry? {
        state.withLock { state in
            if isError {
                state.activity.observeError(text, at: now)
            } else {
                state.activity.observeOutput(text, at: now, reading: reading)
            }
            guard var entry = state.entry,
                Duration.seconds(now.timeIntervalSince(state.publishedAt)) >= publishEvery
            else { return nil }
            state.publishedAt = now
            entry.activity = state.activity
            state.entry = entry
            return entry
        }
    }
}
