import CoreKit
import Foundation

@available(*, noasync, message: "blocks the calling thread; from async code call run(_:) or runStreaming(_:)")
extension TimedShellExecutor {
    /// Synchronous bridge over the same spawn core as ``runStreaming(_:cwd:env:timeout:stdin:onStdout:onStderr:onSpawn:)``:
    /// concurrent drain, deadline with SIGTERM → SIGKILL, `nil` stdin is `/dev/null`. Blocks the calling thread.
    public static func runBlocking(
        _ args: [String],
        cwd: String? = nil,
        env: [String: String]? = nil,
        timeout: TimeInterval = 10,
        stdin: Data? = nil,
        onSpawn: (@Sendable (Int32) -> Void)? = nil
    ) throws -> ShellCommandResult {
        let outcome = LockedState<Result<ShellCommandResult, Error>?>(nil)
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            do {
                let result = try await spawnAndWait(
                    args: args, cwd: cwd, env: env, timeout: timeout, stdin: stdin, onSpawn: onSpawn
                )
                outcome.withLock { $0 = .success(result) }
            } catch {
                outcome.withLock { $0 = .failure(error) }
            }
            done.signal()
        }
        done.wait()
        guard let result = outcome.withLock({ $0 }) else {
            preconditionFailure("runBlocking resumed without an outcome")
        }
        return try result.get()
    }
}
