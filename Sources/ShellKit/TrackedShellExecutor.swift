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
        onLedgerFailure: @escaping @Sendable (any Error) -> Void = { _ in }
    ) {
        self.tracker = tracker
        self.ledger = ledger
        self.owner = owner
        self.verb = verb
        self.intent = intent
        self.onLedgerFailure = onLedgerFailure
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
        let outcome: Result<ShellCommandResult, Error>
        do {
            outcome = .success(try await TimedShellExecutor().runStreaming(
                args, cwd: cwd, env: env, timeout: timeout, stdin: stdin,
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
