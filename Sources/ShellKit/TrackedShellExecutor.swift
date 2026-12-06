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

    public init(tracker: any ProcessTracking) {
        self.tracker = tracker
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
        let outcome: Result<ShellCommandResult, Error>
        do {
            outcome = .success(try await TimedShellExecutor().runStreaming(
                args, cwd: cwd, env: env, timeout: timeout, stdin: stdin,
                onSpawn: { pid in spawned.yield(pid) }
            ))
        } catch {
            outcome = .failure(error)
        }
        spawned.finish()
        if let pid = await registration.value {
            await tracker.unregister(pid: pid)
        }
        return try outcome.get()
    }
}
