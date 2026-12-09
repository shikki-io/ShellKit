//
//  TerminalProcess.swift
//  ShellKit
//
//  Addition 4 of 0.11.0 — a run ATTACHED to the caller's terminal.
//
//  Thirteen of the 27 raw `Process()` sites in shikki#2027 are this one shape:
//  `tmux attach`, `fzf` pickers, TUI binaries, an emacs-like app, renders,
//  `shi doctor --fix` writing to the terminal, `swift package edit`. None of
//  them wants its output captured — the whole point is that the child draws on
//  the operator's screen and reads the operator's keys.
//
//  ShellKit had no primitive for it, and every existing one is actively wrong
//  here: `TimedShellExecutor` gives the child pipes and `/dev/null` for stdin,
//  so a TUI sees no terminal and a picker reads EOF; `DetachedProcess` points
//  both streams at a file or the null device by design and never waits.
//  So each site hand-rolled `Process()` and lost the deadline, the
//  SIGTERM→SIGKILL escalation and the kqueue exit fix with it.
//

import CoreKit
import Foundation

// MARK: - TerminalRunResult

/// How a terminal-attached run ended.
///
/// There is no `stdout`/`stderr` here, and that absence is the type's main
/// statement: this run never captured anything. The bytes went to the terminal
/// as they were produced. A caller that wants the output wants
/// ``TimedShellExecutor``.
public struct TerminalRunResult: Sendable, Equatable {
    /// The child's exit status, whatever it is. A non-zero code is a result, not
    /// an error: `fzf` exits 130 when the operator presses Ctrl-C, and 1 when
    /// they pick nothing, and both are answers the caller needs.
    public let exitCode: Int32

    /// Wall-clock seconds from the spawn to the exit.
    public let duration: TimeInterval

    /// The signals that were actually forwarded to the child.
    ///
    /// May be FEWER than asked for, and the difference is reported rather than
    /// swallowed: a signal this platform cannot ignore cannot be forwarded
    /// either (see ``SignalForwarder``), so it gets no source and does not
    /// appear here. On Windows that is every signal and this is empty — which a
    /// caller can act on, instead of believing Ctrl-C will reach the child.
    public let forwardedSignals: [Int32]

    public init(exitCode: Int32, duration: TimeInterval, forwardedSignals: [Int32]) {
        self.exitCode = exitCode
        self.duration = duration
        self.forwardedSignals = forwardedSignals
    }
}

// MARK: - TerminalAttachment

/// Which file descriptors the child is given.
///
/// ``inherited`` is the default and the reason this type exists. The second case
/// is not a convenience: it is what makes the first one's promise **assertable**
/// — that the child is handed real descriptors and *never a pipe* — from a test
/// that can look at where the bytes landed. `PipeDrain` is `internal` rather
/// than `private` for the same reason, and records it.
public enum TerminalAttachment: Sendable {
    /// The caller's own fd 0, 1 and 2, inherited by the child.
    ///
    /// **The one deliberate inheritance in this package.** Everywhere else a
    /// child gets a pipe or the null device, and that difference is why this
    /// type has its own name: nobody should be able to reach terminal
    /// inheritance by passing an option to ``TimedShellExecutor``, whose `nil`
    /// stdin is `/dev/null` precisely so a captured run cannot silently steal
    /// the operator's keyboard.
    case inherited

    /// Specific descriptors, used as given. A `nil` stdin is the null device —
    /// the same rule ``TimedShellExecutor`` follows, so a child that reads gets
    /// EOF rather than the caller's keystrokes.
    case handles(stdin: FileHandle?, stdout: FileHandle, stderr: FileHandle)

    /// Point `process` at these descriptors.
    func apply(to process: Process) {
        switch self {
        case .inherited:
            // Left nil ON PURPOSE, and this is the whole mechanism: Foundation
            // inherits the parent's stdin/stdout/stderr for a nil
            // `standardInput`/`standardOutput`/`standardError`. Assigning
            // `FileHandle.standardOutput` instead would hand Foundation a
            // process-wide singleton whose lifetime we do not own, to get a
            // result we already have.
            break
        case .handles(let stdin, let stdout, let stderr):
            process.standardInput = stdin ?? FileHandle.nullDevice
            process.standardOutput = stdout
            process.standardError = stderr
        }
    }
}

// MARK: - TerminalProcess

/// A child run attached to the caller's terminal: it inherits fd 0/1/2, its exit
/// code comes back, it can have a deadline, and terminal signals reach it.
///
/// ## Why a namespace and not a handle type
///
/// ``InteractiveProcess`` and ``DetachedProcess`` are objects because the caller
/// keeps talking to the child — writing lines, reading replies, reaping it
/// later. Here the call OWNS the child for its whole life: the operator is
/// interacting with it directly, and the caller is doing nothing but waiting.
/// There is no handle worth keeping. A caller that needs one while it runs takes
/// `onSpawn` for the pid, or a ``ProcessStopRequest`` to stop it from outside.
///
/// ## No concurrency cap, deliberately
///
/// ``TimedShellExecutor`` caps parallel children at 4 to keep GCD's thread usage
/// below its soft limit (H7). This has no cap: only one child can meaningfully
/// own a terminal at a time, and queueing a `tmux attach` behind three captured
/// `git` calls would hang the operator's screen on unrelated work.
///
/// ## Example
///
/// ```swift
/// let picked = try await TerminalProcess.run(["fzf"])
/// // picked.exitCode == 130 when the operator pressed Ctrl-C
/// ```
public enum TerminalProcess {
    /// Run `args` attached to this process's terminal and wait for it.
    ///
    /// - Parameters:
    ///   - args: argv. An absolute `args[0]` execs directly; a bare name goes
    ///     through the platform's lookup, as everywhere else in the kit.
    ///   - cwd: working directory; `nil` inherits the caller's.
    ///   - env: extra variables merged OVER the parent's environment. Never
    ///     assigned in place of it — a terminal child with no `TERM`, `PATH` or
    ///     `HOME` misbehaves immediately.
    ///   - deadline: ``ShellDeadline/unbounded`` by default, because that is the
    ///     honest answer for `tmux attach` or an editor: it ends when the
    ///     operator ends it. Pass ``ShellDeadline/after(_:)`` for something that
    ///     genuinely must not outlive a limit.
    ///   - attachment: ``TerminalAttachment/inherited`` by default.
    ///   - forwardedSignals: the signals to pass on while the child holds the
    ///     terminal. Defaults to ``TerminalSignal/terminalDefaults``. Pass `[]`
    ///     to forward nothing and leave this process's dispositions untouched.
    ///   - stop: a stop button, for ending the child from outside the terminal.
    ///   - onSpawn: the child's pid, once, after the launch.
    /// - Returns: ``TerminalRunResult`` — exit code, duration, and the signals
    ///   that were really forwarded.
    /// - Throws: ``ShellError/launchFailed(args:underlying:)``,
    ///   ``ShellError/timeout(args:limit:)`` when a deadline fires, or
    ///   `CancellationError` when the task is cancelled. In all three the child
    ///   is stopped first.
    ///
    /// SPEC 4179a346 BR-62-03 — `@concurrent`. A static member of an `enum` is
    /// nonisolated, so under 6.2's `NonisolatedNonsendingByDefault` this body
    /// would run on the caller's executor. A `@MainActor` caller would then
    /// perform `posix_spawn`, install the `sigaction` dispositions through
    /// ``SignalForwarder`` — a PROCESS-WIDE change — and hold the main actor
    /// for as long as the child owns the terminal, which for the interactive
    /// child this type exists to run is unbounded. The inheritance this type
    /// grants is of file descriptors, never of the caller's actor.
    @concurrent
    public static func run(
        _ args: [String],
        cwd: String? = nil,
        env: [String: String]? = nil,
        deadline: ShellDeadline = .unbounded,
        attachment: TerminalAttachment = .inherited,
        forwardedSignals: [Int32] = TerminalSignal.terminalDefaults,
        stop: ProcessStopRequest? = nil,
        onSpawn: (@Sendable (Int32) -> Void)? = nil
    ) async throws -> TerminalRunResult {
        let start = Date()
        let process = makeChildProcess(ChildSpec(args: args, cwd: cwd, env: env))
        attachment.apply(to: process)

        // One request governs this child whether or not the caller wanted a
        // handle: cancellation needs something to press.
        let request = stop ?? ProcessStopRequest()
        let pid = LockedState<Int32?>(nil)
        let forwarder = SignalForwarder(signals: forwardedSignals, pid: pid)

        // On EVERY path out, including a throw: leaving SIG_IGN behind would
        // make this process deaf to Ctrl-C for the rest of its life.
        defer { forwarder.remove() }

        let exit = try await withTaskCancellationHandler {
            try await launchAndAwaitExit(
                process,
                args: args,
                deadline: deadline,
                stop: request,
                onSpawn: { spawnedPid in
                    pid.withLock { $0 = spawnedPid }
                    // AFTER the spawn, never before: an ignored disposition is
                    // INHERITED across exec, so installing first would hand the
                    // child a process that cannot be Ctrl-C'd. Measured; see
                    // `SignalForwarder`.
                    forwarder.install()
                    onSpawn?(spawnedPid)
                }
            )
        } onCancel: {
            request.stopForCancellation()
        }

        let result = TerminalRunResult(
            exitCode: exit.exitCode,
            duration: Date().timeIntervalSince(start),
            forwardedSignals: forwarder.forwardedSignals
        )

        if let limit = exit.firedLimit {
            throw ShellError.timeout(args: args, limit: limit)
        }
        // A cancelled run reports the cancellation rather than an exit code that
        // is really "killed by SIGTERM". Ordered after the deadline check for
        // the reason `spawnAndWait` gives: a limit that fired is the more
        // specific fact.
        try Task.checkCancellation()

        return result
    }
}
