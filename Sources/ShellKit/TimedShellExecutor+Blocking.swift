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
        try runBlocking(
            args, cwd: cwd, env: env, deadline: .after(timeout), stdin: stdin,
            stop: nil, onSpawn: onSpawn
        )
    }

    /// The blocking bridge with an explicit ``ShellDeadline`` and an optional
    /// ``ProcessStopRequest``.
    ///
    /// ## `unbounded` here is sharper than it is on the async path
    ///
    /// This call parks the CALLING THREAD until the child exits. There is no
    /// task to cancel, so `ShellDeadline.unbounded` without a `stop` means the
    /// thread is committed for as long as the child chooses to live — and if
    /// that thread belongs to the cooperative pool, the whole runtime is a
    /// thread short for the duration ([[sync-subprocess-from-async-wedges-the-runtime]]).
    /// The `@available(*, noasync)` on this extension is what keeps an async
    /// caller from arriving here by accident; it cannot help a synchronous one.
    ///
    /// So: pass a `stop` whose button something else can press — a signal
    /// handler, a watchdog thread, a UI action — or pass a real `.after`. An
    /// unbounded blocking run with no stop is a deliberate, permanent commitment
    /// of one thread, and it should read like one at the call site.
    public static func runBlocking(
        _ args: [String],
        cwd: String? = nil,
        env: [String: String]? = nil,
        deadline: ShellDeadline,
        stdin: Data? = nil,
        stop: ProcessStopRequest? = nil,
        onSpawn: (@Sendable (Int32) -> Void)? = nil
    ) throws -> ShellCommandResult {
        let outcome = LockedState<Result<ShellCommandResult, Error>?>(nil)
        let done = DispatchSemaphore(value: 0)
        // The request is created here rather than inside `spawnAndWait` so a
        // caller-supplied one is honoured and a missing one still gives the core
        // something to attach the child to.
        let request = stop ?? ProcessStopRequest()
        Task.detached {
            do {
                let result = try await spawnAndWait(
                    ChildSpec(args: args, cwd: cwd, env: env),
                    deadline: deadline, stdin: stdin, stop: request, onSpawn: onSpawn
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
