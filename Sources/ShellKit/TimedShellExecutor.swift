import CoreKit
import Foundation
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#elseif canImport(WinSDK)
    import WinSDK
#endif

// MARK: - TimedShellExecutor

public actor TimedShellExecutor: ShellExecutorProtocol {
    /// SIGKILL grace period after SIGTERM. 1 second is sufficient for
    /// well-behaved processes; D-state processes are killed forcibly by SIGKILL.
    static let sigtermGracePeriod: TimeInterval = 1.0

    /// post-exit pipe-drain grace. After the child exits, its buffered
    /// output flushes within milliseconds; anything later can only come from a
    /// grandchild that inherited the write-end. 2 s is generous for flush and
    /// keeps a daemonized holder from hanging the caller forever.
    static let drainGracePeriod: TimeInterval = 2.0

    private let semaphore: AsyncSemaphore

    /// Create a new executor.
    ///
    /// - Parameter maxConcurrent: Maximum number of subprocesses running in
    ///   parallel. Callers beyond this limit suspend until a slot is freed.
    ///   Default 4 is conservative to keep GCD thread usage far below the 64
    ///   soft limit even if the entire mop scan races.
    public init(maxConcurrent: Int = 4) {
        semaphore = AsyncSemaphore(limit: maxConcurrent)
    }

    /// Execute a command and return its full output at exit.
    ///
    /// This IS ``runStreaming(_:cwd:env:timeout:stdin:onStdout:onStderr:)``
    /// with no sinks — one implementation, not two.
    /// The first draft duplicated the permit
    /// acquisition, the detached signal and the cancellation handler in both
    /// methods, which is two copies of the concurrency contract that would
    /// have had to be kept in step by hand.
    ///
    /// To receive live output as chunks arrive, call
    /// ``ShellExecutorProtocol/runStreaming(_:cwd:env:timeout:stdin:onStdout:onStderr:)``
    /// directly, or use the convenience
    /// overload ``run(_:cwd:env:timeout:stdin:onStdout:onStderr:)`` on this
    /// concrete type. The full output is still returned in `ShellCommandResult`
    /// so the caller can stream live AND inspect the buffer after exit.
    public func run(
        _ args: [String],
        cwd: String? = nil,
        env: [String: String]? = nil,
        timeout: TimeInterval = 10,
        stdin: Data? = nil
    ) async throws -> ShellCommandResult {
        try await runStreaming(
            args, cwd: cwd, env: env, timeout: timeout, stdin: stdin,
            onStdout: nil, onStderr: nil
        )
    }

    /// Execute a command, forwarding live output as chunks arrive and
    /// returning the full output at exit.
    ///
    /// Convenience overload of ``run(_:cwd:env:timeout:stdin:)`` on the
    /// concrete type. Delegates to ``runStreaming(_:cwd:env:timeout:stdin:onStdout:onStderr:onSpawn:)`` — all timeout,
    /// SIGTERM/SIGKILL escalation, concurrency-cap and pipe-deadlock
    /// guarantees apply unchanged.
    ///
    /// - Note: `onStdout`/`onStderr` have no defaults here: they must be
    ///   passed explicitly so Swift resolves this overload unambiguously from
    ///   the five-parameter version. Pass `nil` for a channel you don't need.
    ///
    ///   This overload exists only on `TimedShellExecutor`, not on
    ///   `ShellExecutorProtocol`. Callers holding a protocol reference call
    ///   ``ShellExecutorProtocol/runStreaming(_:cwd:env:timeout:stdin:onStdout:onStderr:)``
    ///   directly; calling ``ShellExecutorProtocol/run(_:cwd:env:timeout:stdin:)`` through the
    ///   protocol always buffers (sinks are nil). This is correct for test doubles, which have
    ///   no live output to emit.
    public func run(
        _ args: [String],
        cwd: String? = nil,
        env: [String: String]? = nil,
        timeout: TimeInterval = 10,
        stdin: Data? = nil,
        onStdout: (@Sendable (Data) -> Void)?,
        onStderr: (@Sendable (Data) -> Void)?
    ) async throws -> ShellCommandResult {
        try await runStreaming(
            args, cwd: cwd, env: env, timeout: timeout, stdin: stdin,
            onStdout: onStdout, onStderr: onStderr
        )
    }

    /// Execute a command, delivering stdout/stderr chunks AS THEY ARRIVE.
    ///
    /// WHY THIS EXISTS. `run` accumulates and returns everything at exit, so
    /// any caller needing live output had to bypass this executor with a raw
    /// `Process` — losing the timeout, the SIGTERM/SIGKILL escalation, the
    /// concurrency cap and the pipe-deadlock fixes that live here. kagami's
    /// `GoScopeRunner` says so in a comment and names this API as the fix:
    ///
    ///   "It CANNOT migrate to ShellKit.TimedShellExecutor yet — that API
    ///    buffers stdout until exit (no streaming callback), which would
    ///    silence a 30s go-test run and kill the live -json re-emit. The
    ///    missing primitive goes UPSTREAM first: ShellKit runStreaming(...)"
    ///
    /// The drain ALREADY received chunks incrementally; it simply had no way
    /// to hand them on. So this is the same code path as `run`, with a sink —
    /// not a second execution mechanism. The full output is still returned, so
    /// a caller can stream AND keep the buffer.
    ///
    /// - Parameters:
    ///   - args: argv. An absolute `args[0]` execs directly; a bare name goes
    ///     through ``ExecutableResolver``.
    ///   - cwd: working directory; `nil` inherits the caller's.
    ///   - env: extra variables merged OVER the parent's environment, never
    ///     assigned in place of it.
    ///   - timeout: wall-clock limit in seconds. For a run with no limit at
    ///     all, use the ``ShellDeadline``-taking overload with
    ///     ``ShellDeadline/unbounded``.
    ///   - stdin: data to write to the child, then close. `nil` is
    ///     `/dev/null` — never the caller's terminal.
    ///   - onStdout: called on a dispatch source thread per chunk. Must be
    ///     cheap and non-blocking: a slow sink stalls the drain, which is what
    ///     re-introduces the pipe-deadlock class. Buffer and hand off.
    ///   - onStderr: same contract for stderr.
    ///   - onSpawn: called once with the child's pid, after it launched and before it is awaited.
    public func runStreaming(
        _ args: [String],
        cwd: String? = nil,
        env: [String: String]? = nil,
        timeout: TimeInterval = 10,
        stdin: Data? = nil,
        onStdout: (@Sendable (Data) -> Void)? = nil,
        onStderr: (@Sendable (Data) -> Void)? = nil,
        onSpawn: (@Sendable (Int32) -> Void)? = nil
    ) async throws -> ShellCommandResult {
        try await runStreaming(
            args, cwd: cwd, env: env, deadline: .after(timeout), stdin: stdin,
            stop: nil, onStdout: onStdout, onStderr: onStderr, onSpawn: onSpawn
        )
    }

    /// Streams with the protocol's ``ShellStreamOptions``; the timeout becomes ``ShellDeadline/after(_:)``.
    public func runStreaming(_ args: [String], options: ShellStreamOptions) async throws -> ShellCommandResult {
        try await runStreaming(
            args, cwd: options.cwd, env: options.env, deadline: .after(options.timeout),
            stdin: options.stdin, onStdout: options.onStdout, onStderr: options.onStderr
        )
    }

    /// Execute a command with an explicit ``ShellDeadline`` — including none —
    /// and an optional ``ProcessStopRequest`` the caller can press.
    ///
    /// **This is the one implementation.** Every other `run` and `runStreaming`
    /// on this type, and ``runBlocking(_:cwd:env:timeout:stdin:onSpawn:)``,
    /// arrive here; the `timeout:`-labelled ones simply pass
    /// `deadline: .after(timeout)`. Both additions of 0.11.0 that touch the
    /// captured path land in this single body, so there is no second place for
    /// the drain, the escalation ladder or the cancellation contract to drift.
    ///
    /// ## The three ways this run ends
    ///
    /// 1. **The child exits.** You get its ``ShellCommandResult``, whatever the
    ///    exit code.
    /// 2. **The deadline fires** (`.after` only). SIGTERM, 1 s, SIGKILL, and
    ///    ``ShellError/timeout(args:limit:)`` carrying the limit that fired.
    /// 3. **It is stopped** — by `stop.stop()` or by cancelling the task. Either
    ///    way the child is sent down the same ladder. A `stop()` returns the
    ///    output that arrived; a cancellation throws `CancellationError`,
    ///    because a cancelled caller is no longer owed an answer.
    ///
    /// The last of those three is new, and it is a **defect fix**. This method's
    /// cancellation handler used to be empty, with a comment saying the timeout
    /// task would deal with it — true only at the deadline. Until then a
    /// cancelled run left its child running with nobody holding the reins;
    /// `WorkspaceTopologyBuilder:467` is the measured site. With
    /// `deadline: .unbounded` that leak has no end at all, which is why the two
    /// ship together. See `RunCancellationTests`.
    ///
    /// - Parameters:
    ///   - args: argv. An absolute `args[0]` execs directly; a bare name goes
    ///     through ``ExecutableResolver``.
    ///   - cwd: working directory; `nil` inherits the caller's.
    ///   - env: extra variables merged OVER the parent's environment, never
    ///     assigned in place of it.
    ///   - stdin: data to write to the child, then close. `nil` is
    ///     `/dev/null` — never the caller's terminal.
    ///   - deadline: ``ShellDeadline/after(_:)`` for a real limit,
    ///     ``ShellDeadline/unbounded`` for a run that ends when the work does.
    ///     `unbounded` removes the deadline and nothing else — the drain, the
    ///     cap, the `FD_CLOEXEC` fix and the cancellation ladder all stand.
    ///   - stop: a stop button to hold while the run is in flight. Press it from
    ///     `onStdout` to end the child the moment you have what you came for.
    ///   - onStdout: called on a dispatch source thread per chunk. Must be cheap
    ///     and non-blocking: a slow sink stalls the drain, which is what
    ///     re-introduces the pipe-deadlock class. Buffer and hand off.
    ///     ``ProcessStopRequest/stop()`` is safe to call from here — it is
    ///     non-blocking by contract for exactly this reason.
    ///   - onStderr: same contract for stderr.
    ///   - onSpawn: called once with the child's pid, after it launched and
    ///     before it is awaited.
    public func runStreaming(
        _ args: [String],
        cwd: String? = nil,
        env: [String: String]? = nil,
        deadline: ShellDeadline,
        stdin: Data? = nil,
        stop: ProcessStopRequest? = nil,
        onStdout: (@Sendable (Data) -> Void)? = nil,
        onStderr: (@Sendable (Data) -> Void)? = nil,
        onSpawn: (@Sendable (Int32) -> Void)? = nil
    ) async throws -> ShellCommandResult {
        await semaphore.wait()
        let semaphore = self.semaphore
        defer { Task.detached { await semaphore.signal() } }

        let request = stop ?? ProcessStopRequest()

        return try await withTaskCancellationHandler {
            try await Self.spawnAndWait(
                ChildSpec(args: args, cwd: cwd, env: env),
                deadline: deadline,
                stdin: stdin,
                stop: request,
                onStdout: onStdout,
                onStderr: onStderr,
                onSpawn: onSpawn
            )
        } onCancel: {
            request.stopForCancellation()
        }
    }

    /// Execute a command with an explicit ``ShellDeadline`` — including none —
    /// and return its full output at exit.
    ///
    /// The captured counterpart of
    /// ``runStreaming(_:cwd:env:deadline:stdin:stop:onStdout:onStderr:onSpawn:)``,
    /// and the shape the ten "no wrapper fits" sites in  were
    /// missing: a run that takes as long as it legitimately takes. `swift build`
    /// on a cold cache, `notarytool --wait`, an MLX inference — each of those had
    /// to invent a `timeout:` to use this executor at all, and an invented
    /// number is a SIGKILL waiting for a loaded machine.
    ///
    /// ```swift
    /// let build = try await executor.run(
    ///     ["swift", "build"], cwd: repo, deadline: .unbounded, stop: stop
    /// )
    /// ```
    public func run(
        _ args: [String],
        cwd: String? = nil,
        env: [String: String]? = nil,
        deadline: ShellDeadline,
        stdin: Data? = nil,
        stop: ProcessStopRequest? = nil
    ) async throws -> ShellCommandResult {
        try await runStreaming(
            args, cwd: cwd, env: env, deadline: deadline, stdin: stdin,
            stop: stop, onStdout: nil, onStderr: nil, onSpawn: nil
        )
    }

    // MARK: - Core spawn implementation (nonisolated static)

    // MARK: - Launch plan

    /// How `args` are launched: an ABSOLUTE `args[0]` is exec'd directly; a
    /// bare name goes through `/usr/bin/env` for the PATH lookup.
    ///
    /// Why the distinction matters: `/usr/bin/env` is a SIP-restricted binary,
    /// and the kernel strips every `DYLD_*` variable from a restricted
    /// process's environment — so a child launched THROUGH it can never
    /// receive `DYLD_FRAMEWORK_PATH` / `DYLD_LIBRARY_PATH`, whatever `env`
    /// said. Measured 2026-09-25 (kagami, ):
    /// `swiftpm-testing-helper` exec'd directly with those two variables ran
    /// 29 events; the same argv through `/usr/bin/env` died in
    /// dlopen(XCTest.framework), exit 133. A caller that resolved its
    /// executable to an absolute path gets exactly the exec it asked for.
    public struct LaunchPlan: Equatable, Sendable {
        public let executable: String
        public let arguments: [String]
    }

    /// Pure and tested: absolute `args[0]` → direct exec; otherwise, on POSIX,
    /// `/usr/bin/env`.
    ///
    /// Windows has no `env` to delegate the lookup to, so the lookup happens
    /// here, through ``ExecutableResolver`` (which also tries the `PATHEXT`
    /// suffixes, so `git` reaches `git.exe`). An unresolvable name is passed
    /// through unchanged rather than guessed at: `Process.run()` then fails
    /// with the launch error the caller needs to read, and this function stays
    /// what its callers rely on — pure, and never a thrower.
    public static func launchPlan(for args: [String]) -> LaunchPlan {
        guard let first = args.first, PlatformPaths.isAbsolute(first) else {
            #if os(Windows)
            guard let first = args.first, !first.isEmpty else {
                return LaunchPlan(executable: "", arguments: args)
            }
            let executable = ExecutableResolver.resolve(first) ?? first
            return LaunchPlan(executable: executable, arguments: Array(args.dropFirst()))
            #else
            return LaunchPlan(executable: HostPath.env, arguments: args)
            #endif
        }
        return LaunchPlan(executable: first, arguments: Array(args.dropFirst()))
    }

    /// `@concurrent`, and on this package it is the one
    /// annotation that changes behaviour rather than documenting it.
    ///
    /// `spawnAndWait` is a STATIC member of `TimedShellExecutor`, so it is
    /// nonisolated even though the actor's own `run`/`runStreaming` are not.
    /// Under 6.2's `NonisolatedNonsendingByDefault` a nonisolated `async`
    /// function runs on its CALLER's executor — and the caller here is
    /// `runStreaming` at line ~235, an actor-isolated method. So without this
    /// attribute the whole spawn would move ONTO the `TimedShellExecutor`
    /// actor's serial executor: `Pipe()` twice, the `FD_CLOEXEC` loop,
    /// `posix_spawn`, and the task group that drains both pipes while waiting.
    /// That is the actor this type uses to hand out `AsyncSemaphore` permits,
    /// and `maxConcurrent` (default 4) exists to keep FOUR children genuinely
    /// in flight — the GCD-starvation fix named at the top of this file.
    /// Serialising the spawns onto the permit-granting actor is exactly the
    /// regression that cap was built to prevent, so `@concurrent` here keeps
    /// 6.0's executor behaviour, which is the behaviour the fix measured.
    @concurrent
    static func spawnAndWait(
        _ spec: ChildSpec,
        deadline: ShellDeadline,
        stdin: Data?,
        stop: ProcessStopRequest,
        onStdout: (@Sendable (Data) -> Void)? = nil,
        onStderr: (@Sendable (Data) -> Void)? = nil,
        onSpawn: (@Sendable (Int32) -> Void)? = nil
    ) async throws -> ShellCommandResult {
        let start = Date()
        let args = spec.args

        let proc = makeChildProcess(spec)

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        setCloseOnExec(stdoutPipe.fileHandleForWriting.fileDescriptor)
        setCloseOnExec(stderrPipe.fileHandleForWriting.fileDescriptor)
        setCloseOnExec(stdoutPipe.fileHandleForReading.fileDescriptor)
        setCloseOnExec(stderrPipe.fileHandleForReading.fileDescriptor)
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        if let stdinData = stdin {
            let stdinPipe = Pipe()
            proc.standardInput = stdinPipe
            feedStdin(stdinData, into: stdinPipe)
        } else {
            proc.standardInput = FileHandle.nullDevice
        }

        let stdoutDrain = PipeDrain(handle: stdoutPipe.fileHandleForReading, onChunk: onStdout)
        let stderrDrain = PipeDrain(handle: stderrPipe.fileHandleForReading, onChunk: onStderr)

        let exit = try await launchAndAwaitExit(
            proc,
            args: args,
            deadline: deadline,
            stop: stop,
            grace: Self.sigtermGracePeriod,
            onSpawn: onSpawn
        )
        let exitCode = exit.exitCode
        let drainGraceTask = Task.detached {
            try? await Task.sleep(nanoseconds: UInt64(Self.drainGracePeriod * 1_000_000_000))
            await stdoutDrain.forceFinish()
            await stderrDrain.forceFinish()
        }
        let stdout = await stdoutDrain.value()
        let stderr = await stderrDrain.value()
        drainGraceTask.cancel()
        let duration = Date().timeIntervalSince(start)

        if let limit = exit.firedLimit {
            throw ShellError.timeout(args: args, limit: limit)
        }

        try Task.checkCancellation()

        return ShellCommandResult(exitCode: exitCode, stdout: stdout, stderr: stderr, duration: duration)
    }
}

// MARK: - PipeDrain ()

/// Handler-based pipe accumulator with a force-finish escape hatch.
///
/// The ``PipePump`` delivers chunks without ever parking a thread in a blocking
/// `read(2)`, so the drain can always be terminated even when pipe EOF never
/// arrives (a daemonized grandchild holding the write-end).
/// EOF (empty `availableData`) finishes naturally; `forceFinish()` finishes
/// with whatever accumulated.
///
/// ## Why this is an actor
///
/// It used to be `private final class PipeDrain: @unchecked Sendable` with an
/// `NSLock` guarding `buffer`, `finished`, `pump` **and a stored
/// `CheckedContinuation<Data, Never>`**. That last one is the sharp edge the
///
///   * resume it twice and the process **traps** at runtime;
///   * resume it zero times and the caller **hangs forever**;
///   * only lock discipline stood between those two, and a convention is
///     exactly what the next edit breaks silently.
///
/// It had a live instance of the second failure already: `value()` stored the
/// continuation in a single `var`, so a second caller would overwrite the
/// first — dropping a continuation that could then never be resumed.
///
/// The continuation is gone. Ingress is an `AsyncStream` the pump yields into
/// (synchronous, `Sendable`, and **FIFO from a single producer** — `PipePump`
/// is one reader thread, or one `readabilityHandler` per handle), and the
/// result is a `Task` that `value()` awaits. Awaiting a task's value is
/// idempotent by construction: N callers get the same bytes and there is no
/// resume to double. `AsyncStream.Continuation.finish()` is likewise
/// idempotent, so `forceFinish()` is safe to call repeatedly and safe to race
/// with EOF.
///
/// The pump itself never escapes the actor — it is an isolated `let`, so there
/// is no non-`Sendable` capture to launder and no reason for an `@unchecked`
/// conformance anywhere in this type.
///
/// `internal`, not `private`, for one reason: the property that matters here —
/// that a double finish and a concurrent double `value()` cannot trap or hang —
/// is only assertable from a test. See `PipeDrainCancellationTests`.
actor PipeDrain {
    /// FIFO ingress. The pump yields here; nothing else does.
    private let ingress: AsyncStream<Data>.Continuation
    /// The pump, owned by this actor and never handed out.
    private let pump: PipePump
    /// The single consumer, created on first `value()`.
    private var accumulation: Task<Data, Never>?
    /// The stream, moved into the consumer exactly once.
    private var stream: AsyncStream<Data>?

    init(handle: FileHandle, onChunk: (@Sendable (Data) -> Void)? = nil) {
        let (stream, ingress) = AsyncStream<Data>.makeStream(of: Data.self, bufferingPolicy: .unbounded)
        self.stream = stream
        self.ingress = ingress
        self.pump = PipePump(
            handle: handle,
            onChunk: { chunk in
                ingress.yield(chunk)
                onChunk?(chunk)
            },
            onEnd: { ingress.finish() }
        )
        pump.start()
    }

    /// Finish with the accumulated data regardless of EOF (post-exit grace).
    ///
    /// Idempotent, and safe to race with EOF: `finish()` on an
    /// `AsyncStream.Continuation` that has already finished is a no-op.
    func forceFinish() {
        ingress.finish()
    }

    /// Await the drained data. Resolves on EOF or `forceFinish()`, whichever
    /// comes first. Safe to call from several tasks: they await one `Task` and
    /// receive the same bytes.
    func value() async -> Data {
        if let accumulation {
            return await accumulation.value
        }
        let task = Task { await self.accumulate() }
        accumulation = task
        return await task.value
    }

    /// The one consumer of the stream. Isolated, so there is exactly one.
    private func accumulate() async -> Data {
        guard let stream else { return Data() }
        self.stream = nil
        var buffer = Data()
        for await chunk in stream {
            buffer.append(chunk)
        }
        pump.stop(waiting: false)
        return buffer
    }
}

// MARK: - Convenience extensions

public extension TimedShellExecutor {
    /// Run a command and return stdout as a trimmed string.
    /// Returns empty string on non-zero exit (mirrors legacy `run()` behaviour).
    func runString(
        _ args: [String],
        cwd: String? = nil,
        timeout: TimeInterval = 10
    ) async -> String {
        guard let result = try? await run(args, cwd: cwd, env: nil, timeout: timeout, stdin: nil) else {
            return ""
        }
        return result.stdoutString
    }

    /// Run a command and return the exit code.
    /// Returns -1 on launch failure, `timeout_exit_code` on timeout.
    func runExitCode(
        _ args: [String],
        cwd: String? = nil,
        timeout: TimeInterval = 10
    ) async -> Int32 {
        do {
            let result = try await run(args, cwd: cwd, env: nil, timeout: timeout, stdin: nil)
            return result.exitCode
        } catch ShellError.timeout {
            return -2
        } catch {
            return -1
        }
    }
}
