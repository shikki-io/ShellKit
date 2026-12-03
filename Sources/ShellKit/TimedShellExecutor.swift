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

//
// Canonical async shell executor for the shikki CLI.
//
// Root causes addressed (per @t-completeness audit 2026-05-29/30):
//
//   H6 — Pipe deadlock: `waitUntilExit()` before `readDataToEndOfFile()`.
//         Fix: stdout/stderr drained by child Tasks IN PARALLEL with wait.
//
//   H7 — GCD starvation: 134 sequential `waitUntilExit()` exhaust GCD's
//         64-thread soft limit. Fix: `AsyncSemaphore` caps concurrency at
//         `maxConcurrent` (default 4).
//
//   H2 — `resolveRepoPath()` unguarded: zero timeout guard.
//         Fix: all callers use TimedShellExecutor which has a hard timeout.
//
//   H1/H3 — posix_spawn blocking + SIGTERM ignored: timeout wraps the
//            ENTIRE spawn+wait block; SIGTERM → 1s grace → SIGKILL escalation.
//
//   W1.3 — NSTask kqueue EVFILT_PROC race: `Task.detached { waitUntilExit() }`
//           subscribes to kqueue AFTER posix_spawn returns. Fast children (e.g.
//           `git rev-parse`, `/usr/bin/true`) can exit in the gap → notification
//           missed → infinite block. Fix: use `terminationHandler` (set on the
//           Process object BEFORE proc.run()) which is wired at spawn time by
//           NSTask internally, so exit can never be missed regardless of timing.

public actor TimedShellExecutor: ShellExecutorProtocol {
    /// SIGKILL grace period after SIGTERM. 1 second is sufficient for
    /// well-behaved processes; D-state processes are killed forcibly by SIGKILL.
    private static let sigtermGracePeriod: TimeInterval = 1.0

    /// W1.4 — post-exit pipe-drain grace. After the child exits, its buffered
    /// output flushes within milliseconds; anything later can only come from a
    /// grandchild that inherited the write-end. 2 s is generous for flush and
    /// keeps a daemonized holder from hanging the caller forever.
    private static let drainGracePeriod: TimeInterval = 2.0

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
    /// with no sinks — one implementation, not two. Review on PR #3: *"Did
    /// it's implementation cannot call itself the streaming implementation?
    /// Do be DRY?"* Correct: the first draft duplicated the permit
    /// acquisition, the detached signal and the cancellation handler in both
    /// methods, which is two copies of the concurrency contract that would
    /// have had to be kept in step by hand.
    ///
    /// To receive live output as chunks arrive, call ``runStreaming`` directly
    /// (via the `ShellExecutorProtocol` reference), or use the convenience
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
    /// concrete type. Delegates to ``runStreaming`` — all timeout,
    /// SIGTERM/SIGKILL escalation, concurrency-cap and pipe-deadlock
    /// guarantees apply unchanged.
    ///
    /// - Note: `onStdout`/`onStderr` have no defaults here: they must be
    ///   passed explicitly so Swift resolves this overload unambiguously from
    ///   the five-parameter version. Pass `nil` for a channel you don't need.
    ///
    ///   This overload exists only on `TimedShellExecutor`, not on
    ///   `ShellExecutorProtocol`. Callers holding a protocol reference call
    ///   ``runStreaming`` directly; calling ``run`` through the protocol always
    ///   buffers (sinks are nil). This is correct for test doubles, which have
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
    /// concurrency cap and the H6 pipe-deadlock fixes that live here. kagami's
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
    ///   - onStdout: called on a dispatch source thread per chunk. Must be
    ///     cheap and non-blocking: a slow sink stalls the drain, which is what
    ///     re-introduces the pipe-deadlock class (H6). Buffer and hand off.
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
    ///   - deadline: ``ShellDeadline/after(_:)`` for a real limit,
    ///     ``ShellDeadline/unbounded`` for a run that ends when the work does.
    ///     `unbounded` removes the deadline and nothing else — the drain, the
    ///     cap, the `FD_CLOEXEC` fix and the cancellation ladder all stand.
    ///   - stop: a stop button to hold while the run is in flight. Press it from
    ///     `onStdout` to end the child the moment you have what you came for.
    ///   - onStdout: called on a dispatch source thread per chunk. Must be cheap
    ///     and non-blocking: a slow sink stalls the drain, which is what
    ///     re-introduces the pipe-deadlock class (H6). Buffer and hand off.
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
        // Acquire permit — suspends here if concurrency cap is reached (H7 fix).
        await semaphore.wait()
        // W1.1 fix: Task.detached avoids actor-mailbox starvation.
        // Under load the actor mailbox queues deeply; a Task { await self.semaphore.signal() }
        // inherits actor isolation and joins the mailbox queue — it may never execute
        // while all cooperative threads are IDLE waiting on blocked semaphore.wait() calls.
        // Task.detached runs on the cooperative pool without actor isolation, so signal()
        // fires immediately after the subprocess exits, regardless of mailbox depth.
        let semaphore = self.semaphore // capture by value — no self. in closure
        defer { Task.detached { await semaphore.signal() } }

        // One request governs this child whether or not the caller wanted a
        // handle: `onCancel` needs something to press, and it cannot reach into
        // `spawnAndWait`'s frame for the `Process` itself.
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
            // THE FIX. This body was empty, and the comment in it said the
            // timeout task inside `spawnAndWait` would SIGKILL the child — which
            // it does, at the deadline, which may be minutes away or (since
            // 0.11.0) never. `stop()` is non-blocking by contract, which is what
            // makes it legal here: `onCancel` runs synchronously on whichever
            // thread cancelled the task, and blocking it for the grace period
            // would park that thread.
            request.stopForCancellation()
        }
    }

    /// Execute a command with an explicit ``ShellDeadline`` — including none —
    /// and return its full output at exit.
    ///
    /// The captured counterpart of
    /// ``runStreaming(_:cwd:env:deadline:stdin:stop:onStdout:onStderr:onSpawn:)``,
    /// and the shape the ten "no wrapper fits" sites in shikki#2027 were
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
    /// said. Measured 2026-09-25 (kagami, spec 6d5f3f5e W2):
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
            // STATUS: compiles by inspection, unproven on Windows (backlog afb8cd83)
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

        // Release the child when this frame ends, whichever way it ends. After
        // this the request can no longer signal: the pid is reaped, and a pid
        // the kernel has reclaimed may already belong to somebody else.
        defer { stop.detach() }

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        // W1.2 fix: set FD_CLOEXEC on pipe write-ends (and read-ends defensively)
        // so that when Process() calls posix_spawn for child N, the kernel closes
        // the parent's reference to the write-end of child N-1's pipe — preventing
        // the cascade hang where readDataToEndOfFile() on pipe N-1 blocks waiting
        // for all N..N+78 children to close their inherited copy of the write-end.
        // macOS Pipe() does NOT set O_CLOEXEC by default; this is the root cause
        // that defeated PRs #585 → #596 → #657 → #714 → #719.
        // Unconditional: `setCloseOnExec` lives in Platform/ and covers Darwin,
        // Glibc AND Musl. This block was gated on `canImport(Darwin) ||
        // canImport(Glibc)`, which is FALSE on the static musl triple that
        // `shi ship --platform linux` produces (decision 7701c618) — so the
        // cascade this comment describes was still live there, on the one Linux
        // flavour we actually ship. v0.6.0 contains zero `canImport(Musl)`, and
        // its Linux gate is native glibc (`swift:6.3-jammy`), which cannot see it.
        setCloseOnExec(stdoutPipe.fileHandleForWriting.fileDescriptor)
        setCloseOnExec(stderrPipe.fileHandleForWriting.fileDescriptor)
        setCloseOnExec(stdoutPipe.fileHandleForReading.fileDescriptor)
        setCloseOnExec(stderrPipe.fileHandleForReading.fileDescriptor)
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        if let stdinData = stdin {
            let stdinPipe = Pipe()
            proc.standardInput = stdinPipe
            stdinPipe.fileHandleForWriting.writeabilityHandler = { handle in
                handle.write(stdinData)
                handle.closeFile()
                handle.writeabilityHandler = nil
            }
        } else {
            proc.standardInput = FileHandle.nullDevice
        }

        // W1.3 fix: set terminationHandler BEFORE proc.run() so that child-exit
        // can never be missed regardless of timing (NSTask registers the kqueue
        // EVFILT_PROC/NOTE_EXIT subscription internally when the handler is set,
        // before posix_spawn is called). The old `Task.detached { waitUntilExit() }`
        // pattern subscribed to kqueue AFTER posix_spawn returned — fast children
        // (e.g. `git rev-parse`, `/usr/bin/true`) could exit in that window and
        // the notification was never delivered → infinite block.
        //
        // Guard against double-resume: terminationHandler can fire in a narrow
        // window even if proc.run() throws synchronously on some error paths.
        // flag (review threads r4738026059 / r4738033569). The CAS still runs
        // under one acquisition — `withLock` is what makes "resume exactly
        // once" atomic with the flag recording it — and the justification now
        let resumedBox = LockedState(false)

        // Timeout watchdog: fires concurrently with the wait continuation.
        // SIGTERM → 1s grace → SIGKILL. Cannot be ignored or caught.
        // We use a nonisolated flag to communicate whether the timeout fired
        // before the process exited naturally.
        // This was `final class TimeoutFlag: @unchecked Sendable { var fired = false }`
        // — a mutable `var` crossing tasks with NO LOCK AT ALL, written by the
        // watchdog and read by the caller. `@unchecked` silenced the compiler
        // about a genuine data race that happened to work because of the
        // happens-before the `await` provided. Nobody flagged this one; it is
        // the more dangerous of the two, because the pattern the operator's
        // rule names (`@unchecked` + a lock) at least HAD the discipline.
        //
        // 0.11.0: it carries the LIMIT that fired rather than a `Bool`. With
        // `ShellDeadline.unbounded` there is no limit to report, so a Bool flag
        // would have forced the throw site to invent one — the same fabrication
        // `ShellDeadline` exists to remove, one layer down. `nil` means the
        // watchdog never fired, which on an unbounded run is the only outcome.
        let firedLimit = LockedState<TimeInterval?>(nil)

        // H6 fix: drain pipes IN PARALLEL with the wait.
        // Reading pipes only after waitUntilExit() deadlocks when child
        // produces >64KB (the pipe kernel buffer size on macOS). Handlers are
        // installed here (before proc.run()) so draining is live by the time
        // the child starts writing — no backpressure window.
        //
        // W1.4 (mop-gh hang, shikki @db c6e806e7): the drains are
        // readabilityHandler-based (dispatch source), NOT a thread blocked in
        // readDataToEndOfFile(). A grandchild that daemonizes holding the
        // inherited write-end (credential-helper pattern) postpones pipe EOF
        // indefinitely — a blocked read() cannot be cancelled on Darwin, but a
        // handler-based drain can be force-finished after the post-exit grace.
        let stdoutDrain = PipeDrain(handle: stdoutPipe.fileHandleForReading, onChunk: onStdout)
        let stderrDrain = PipeDrain(handle: stderrPipe.fileHandleForReading, onChunk: onStderr)

        // Wire handler and run — the continuation resumes when the process exits.
        // proc.run() is called INSIDE the continuation so the handler is wired
        // first. The timeout task is launched before awaiting the continuation
        // so it fires concurrently if the process takes too long.
        // posix_spawn itself can block under extreme load (H1 fix: the entire
        // block is covered by the timeout task launched just below).
        //
        // `nil` when the deadline is `.unbounded`: there is no watchdog at all,
        // rather than a watchdog with a very large number in it. That is the
        // difference between "no deadline" and "a deadline nobody chose", and
        // it is the whole point of the type.
        let timeoutTask: Task<Void, Error>? = deadline.seconds.map { limit in
            Task {
                try await Task.sleep(nanoseconds: UInt64(max(0, limit) * 1_000_000_000))
                // Timeout fired: record the limit then kill.
                // SIGKILL causes NSTask to invoke terminationHandler, which resumes
                // the continuation — no explicit continuation.resume() needed here.
                // RESOLUTION, #21 x #25 (2026-11-30): `.set(true)` is #25's box API
                // (`.fired` is no longer a member, so #21's spelling would not
                // compile), and the ladder stays #21's SHARED async one.
                firedLimit.withLock { $0 = limit }
                // The async ladder (operator decision D4): graceful request, grace
                // period, escalate — and it reports which happened. `Thread.sleep`
                // here would park a cooperative thread, so this is the `await`
                // variant, not the synchronous one wrapped in a Task. #25's side
                // hand-rolled SIGTERM + Task.sleep + forceKill inline, which is what
                // D4 deleted from all three call sites.
                //
                // The outcome is not surfaced to `run`'s caller yet: a timeout is
                // already reported as `ShellError.timeout`, and widening that error
                // to carry the stop outcome is a public API change that belongs with
                // the consumer that needs it, not with this fix.
                _ = await stopProcessAsync(proc, grace: Self.sigtermGracePeriod)
            }
        }

        // The continuation yields the exit status when the kernel reported it
        // before Foundation did (Linux, descendant holding Foundation's exit
        // descriptor — see Process.kernelReportedExitStatus), nil when
        // Foundation's own terminationHandler fired (always, on Darwin).
        let kernelStatus: Int32?
        do {
            kernelStatus = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int32?, Error>) in
                proc.terminationHandler = { _ in
                    resumedBox.claimOnce { continuation.resume(returning: nil) }
                }
                do {
                    try proc.run()
                } catch {
                    resumedBox.claimOnce {
                        continuation.resume(throwing: ShellError.launchFailed(
                            args: args, underlying: error.localizedDescription
                        ))
                    }
                    return
                }
                // The request governs the child BEFORE the caller's callback can
                // run, so a `stop()` that arrived during the launch is already
                // delivered by the time anybody is told a pid.
                stop.attach(proc)
                onSpawn?(proc.processIdentifier)
                #if canImport(Glibc) || canImport(Musl)
                Task.detached {
                    while !resumedBox.withLock({ $0 }) {
                        if let status = proc.kernelReportedExitStatus {
                            resumedBox.claimOnce { continuation.resume(returning: status) }
                            return
                        }
                        try? await Task.sleep(nanoseconds: 20_000_000)
                    }
                }
                #endif
            }
        } catch {
            timeoutTask?.cancel()
            throw error
        }
        timeoutTask?.cancel()

        let exitCode = kernelStatus ?? proc.terminationStatus
        // W1.4: bound the post-exit drain. The child has exited; give the
        // pipes a short window to flush buffered output, then force-finish
        // with whatever arrived. Without this, `await` here was UNBOUNDED
        // (the timeout watchdog is already cancelled) and a write-end holder
        // hung the caller forever — the live-sampled `shi mop` gh-leg hang.
        let drainGraceTask = Task.detached {
            try? await Task.sleep(nanoseconds: UInt64(Self.drainGracePeriod * 1_000_000_000))
            await stdoutDrain.forceFinish()
            await stderrDrain.forceFinish()
        }
        let stdout = await stdoutDrain.value()
        let stderr = await stderrDrain.value()
        drainGraceTask.cancel()
        let duration = Date().timeIntervalSince(start)

        // Detect timeout: the watchdog recorded its limit before the process exited.
        if let limit = firedLimit.withLock({ $0 }) {
            throw ShellError.timeout(args: args, limit: limit)
        }

        // A cancelled run reports the cancellation, not a result it did not
        // finish. The child is already stopped by now — `onCancel` saw to that —
        // so returning a `ShellCommandResult` here would hand the caller a
        // partial buffer and an exit code that is really "killed by SIGTERM",
        // dressed as the answer to the question they stopped asking. This is
        // AFTER the timeout check on purpose: a deadline that fired is a more
        // specific fact than the cancellation it then caused.
        try Task.checkCancellation()

        return ShellCommandResult(exitCode: exitCode, stdout: stdout, stderr: stderr, duration: duration)
    }
}

// MARK: - PipeDrain (W1.4)

/// Handler-based pipe accumulator with a force-finish escape hatch.
///
/// The ``PipePump`` delivers chunks without ever parking a thread in a blocking
/// `read(2)`, so the drain can always be terminated even when pipe EOF never
/// arrives (a daemonized grandchild holding the write-end).
/// EOF (empty `availableData`) finishes naturally; `forceFinish()` finishes
/// with whatever accumulated.
///
/// ## Why this is an actor (review thread r4738033569)
///
/// It used to be `private final class PipeDrain: @unchecked Sendable` with an
/// `NSLock` guarding `buffer`, `finished`, `pump` **and a stored
/// `CheckedContinuation<Data, Never>`**. That last one is the sharp edge the
/// operator's rule is pointed at, and it is not a style question:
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
        // Both closures capture ONLY `Sendable` values — the continuation and
        // the caller's `@Sendable` sink. Capturing `self` here would make the
        // pump's synchronous callback reach an actor, which is the `Task { }`
        self.pump = PipePump(
            handle: handle,
            onChunk: { chunk in
                ingress.yield(chunk)
                // Outside the accumulation: a slow consumer must not stall the
                // drain, which is what re-introduces the pipe-deadlock class (H6).
                onChunk?(chunk)
            },
            onEnd: { ingress.finish() }  // EOF — all write-ends closed.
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
        // `self` is an actor, so this captures a `Sendable` value only.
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
