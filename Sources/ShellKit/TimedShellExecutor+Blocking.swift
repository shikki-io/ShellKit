import CoreKit
import Foundation

// WHY: internal to the process layer and built on Foundation's Process, which does not exist off macOS/Linux. No public symbol is lost by guarding the whole file.
#if os(macOS) || os(Linux)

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
        // The request is created here when the caller gave none, so the wait always has one to attach the child to.
        let request = stop ?? ProcessStopRequest()
        return try spawnAndBlock(
            ChildSpec(args: args, cwd: cwd, env: env),
            deadline: deadline, stdin: stdin, stop: request, onSpawn: onSpawn
        )
    }

    /// The same run as `spawnAndWait`, on the calling thread. It uses no Swift concurrency at all: a caller that
    /// is itself a cooperative-pool thread must never wait on work that needs another pool thread to progress.
    private static func spawnAndBlock(
        _ spec: ChildSpec,
        deadline: ShellDeadline,
        stdin: Data?,
        stop: ProcessStopRequest,
        onSpawn: (@Sendable (Int32) -> Void)?
    ) throws -> ShellCommandResult {
        let start = Date()
        let process = makeChildProcess(spec)

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        for handle in [
            stdoutPipe.fileHandleForWriting, stderrPipe.fileHandleForWriting,
            stdoutPipe.fileHandleForReading, stderrPipe.fileHandleForReading,
        ] {
            setCloseOnExec(handle.fileDescriptor)
        }
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        if let stdin {
            let stdinPipe = Pipe()
            process.standardInput = stdinPipe
            feedStdin(stdin, into: stdinPipe)
        } else {
            process.standardInput = FileHandle.nullDevice
        }

        let stdoutDrain = BlockingDrain(handle: stdoutPipe.fileHandleForReading)
        let stderrDrain = BlockingDrain(handle: stderrPipe.fileHandleForReading)

        // Foundation calls this on its own queue, never on the cooperative pool.
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        defer { stop.detach() }
        do {
            try withCleanChildSignals { try process.run() }
        } catch {
            throw ShellError.launchFailed(args: spec.args, underlying: error.localizedDescription)
        }
        stop.attach(process)
        onSpawn?(process.processIdentifier)

        var firedLimit: TimeInterval?
        var kernelStatus: Int32?
        while exited.wait(timeout: .now() + .milliseconds(20)) == .timedOut {
            #if canImport(Glibc) || canImport(Musl)
            if let status = process.kernelReportedExitStatus {
                kernelStatus = status
                break
            }
            #endif
            if firedLimit == nil, let limit = deadline.seconds, Date().timeIntervalSince(start) >= limit {
                firedLimit = limit
                _ = stopProcess(process, grace: Self.sigtermGracePeriod)
            }
        }

        // A grandchild can hold the pipes open after the child is gone: wait for both only up to the grace.
        let drainDeadline = DispatchTime.now() + Self.drainGracePeriod
        let stdout = stdoutDrain.value(by: drainDeadline)
        let stderr = stderrDrain.value(by: drainDeadline)

        if let firedLimit {
            throw ShellError.timeout(args: spec.args, limit: firedLimit)
        }
        return ShellCommandResult(
            exitCode: kernelStatus ?? process.terminationStatus,
            stdout: stdout, stderr: stderr, duration: Date().timeIntervalSince(start))
    }
}

/// Collects a pipe's bytes for a caller that blocks, without a task or an actor.
private final class BlockingDrain: Sendable {
    private let buffer: LockedState<Data>
    private let ended: DispatchSemaphore
    private let pump: PipePump

    init(handle: FileHandle) {
        let buffer = LockedState(Data())
        let ended = DispatchSemaphore(value: 0)
        self.buffer = buffer
        self.ended = ended
        self.pump = PipePump(
            handle: handle,
            onChunk: { chunk in buffer.withLock { $0.append(chunk) } },
            onEnd: { ended.signal() }
        )
        pump.start()
    }

    /// The bytes read so far, once the pipe ends or `deadline` passes.
    func value(by deadline: DispatchTime) -> Data {
        _ = ended.wait(timeout: deadline)
        pump.stop(waiting: false)
        return buffer.withLock { $0 }
    }
}

#endif
