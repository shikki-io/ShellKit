//
//  ProcessStopRequest.swift
//  ShellKit
//

import CoreKit
import Foundation

///  early stop: the caller ends the child mid-stream.
///
///  The third group is three sites that read a stream until THEY have
///  enough and then want the child gone:
///
///    * `MCPProbeRunner` speaks raw JSON-RPC framing over stdout. The probe is
///      finished when the response frame is complete; the server would otherwise
///      sit there forever.
///    * `LSPClient` starts a language server as a daemon. It exits when the
///      client says so, not on EOF.
///    * `ReviewDiffSource` caps a diff at N bytes. Past the cap the remaining
///      output is not wanted and reading it is pure cost.
///
///  None of the three can express that through `runStreaming`: the sinks return
///  `Void`, so a sink that has seen enough has no way to say so, and the only
///  exit was the deadline — which is exactly the invented number ShellDeadline
///  exists to remove.
///
/// A stop button for a running child, held by the caller.
///
/// ## Why a handle and not a decision returned from the sink
///
/// The obvious alternative is to let `onStdout` return `.continue` / `.stop`.
/// It reads beautifully at the decision point and it does not work here:
/// `onStdout` is an existing public parameter of type
/// `(@Sendable (Data) -> Void)?`, so changing its return type breaks every
/// caller in the fleet, and ADDING a decision-returning overload makes
/// `onStdout: nil` ambiguous between the two — the compiler cannot pick a
/// closure type for a bare `nil`. A handle is one new parameter, breaks
/// nothing, and leaves the sink signature alone.
///
/// The handle also turned out to be the same mechanism three features needed,
/// which is the better argument for it:
///
///   * early stop (this type's reason for existing),
///   * cancellation — `runStreaming`'s `onCancel` had an EMPTY body and leaked
///     the child; it now holds one of these and calls ``stop()``,
///   * ``TerminalProcess``, whose child owns the caller's terminal and must be
///     stoppable from outside the terminal.
///
/// One primitive, three call sites, one ladder — `stopProcessAsync`, the same
/// SIGTERM → grace → SIGKILL the deadline watchdog uses.
///
/// ## Contract
///
/// - ``stop()`` is **non-blocking** and **idempotent**. It must be, because it
///   is called from a pipe-drain thread (a slow sink stalls the drain, which is
///   the pipe-deadlock class) and from `onCancel` (a synchronous handler on
///   whichever thread cancelled the task).
/// - ``stop()`` may be called **before** the spawn. The request is remembered
///   and delivered the moment the child exists, so a stop that races the launch
///   cannot be lost.
/// - ``stop()`` may be called **after** the run returns. It is then a no-op: the
///   child has been reaped and the request no longer holds it.
/// - One request serves one run at a time. Reusing an instance across runs is
///   sound but pointless — once ``isRequested`` is true it stays true, so the
///   next run would be stopped at its own spawn.
///
/// ## What the caller learns
///
/// ``outcome`` is the honest answer from ``ProcessStopOutcome``: whether the
/// child got its cleanup (`graceful`), was killed outright (`hardTerminated`),
/// or had already gone (`alreadyExited`). It is `nil` until a stop has actually
/// been delivered and completed, so `nil` never reads as "it stopped nicely".
///
/// ## Example — stop at a byte cap
///
/// ```swift
/// let stop = ProcessStopRequest()
/// let seen = LockedState(0)
/// let result = try await executor.runStreaming(
///     ["git", "diff"],
///     deadline: .unbounded,
///     stop: stop,
///     onStdout: { chunk in
///         let total = seen.withLock { $0 += chunk.count; return $0 }
///         if total > 1 << 20 { stop.stop() }
///     }
/// )
/// // `result.stdout` holds what arrived; `stop.outcome` says how it ended.
/// ```
public final class ProcessStopRequest: Sendable {
    /// How long the child gets between SIGTERM and SIGKILL. One second matches
    /// ``TimedShellExecutor``'s deadline watchdog, so a stop and a timeout treat
    /// the same child the same way.
    public static let defaultGrace: TimeInterval = 1.0

    /// Everything guarded, in one value, so "remember the request" and "claim
    /// the delivery" happen under a single acquisition and cannot interleave.
    private struct State: Sendable {
        #if os(macOS) || os(Linux)
            /// The running child, present only between the spawn and the return.
            var process: Process?
        #endif
        /// Whether the CALLER asked for a stop. Cancellation does not set this.
        var requested = false
        /// A stop — from either source — arrived before there was a child to
        /// send it to. Survives `process` being nil, so `attach` delivers it.
        var pendingWithoutChild = false
        /// Whether the ladder has been started. The latch that makes `stop()`
        /// idempotent and keeps `attach` from re-delivering.
        var delivered = false
        /// What the ladder reported, once it finished.
        var outcome: ProcessStopOutcome?
    }

    private let state = LockedState(State())
    private let grace: TimeInterval

    /// - Parameter grace: seconds between the graceful request and the kill.
    public init(grace: TimeInterval = ProcessStopRequest.defaultGrace) {
        self.grace = grace
    }

    /// Whether ``stop()`` has been called. Never returns to `false`.
    public var isRequested: Bool { state.withLock { $0.requested } }

    /// What happened to the child, or `nil` while no stop has completed.
    ///
    /// `nil` means "no stop has finished", never "it stopped cleanly" — the
    /// distinction ``ProcessStopOutcome`` exists to keep.
    public var outcome: ProcessStopOutcome? { state.withLock { $0.outcome } }

    /// Ask the child to stop: SIGTERM, ``defaultGrace``, then SIGKILL.
    ///
    /// Returns immediately; the ladder runs on a detached task. Safe from a
    /// pipe-drain thread, from `onCancel`, before the spawn and after the run.
    public func stop() {
        requestStop(markRequestedByCaller: true)
    }

    // MARK: - Wiring, used by the run that owns the child

    /// Stop the child because the surrounding task was cancelled.
    ///
    /// Deliberately NOT ``stop()``: ``isRequested`` means "the caller asked",
    /// and a cancelled task did not. A caller that passes one request and then
    /// cancels would otherwise read its own flag back as if it had pressed the
    /// button itself. Cancellation surfaces as `CancellationError` from the
    /// run; this method only makes sure the child does not outlive it.
    func stopForCancellation() {
        requestStop(markRequestedByCaller: false)
    }

    /// Claim the delivery, if there is a child and nobody has claimed it yet.
    private func requestStop(markRequestedByCaller: Bool) {
        #if os(macOS) || os(Linux)
            guard let target = state.withLock({ state -> Process? in
                if markRequestedByCaller { state.requested = true }
                state.pendingWithoutChild = state.process == nil
                guard !state.delivered, let process = state.process else { return nil }
                state.delivered = true
                return process
            }) else { return }
            deliver(to: target)
        #else
            // WHY: no spawner here can succeed, so there is never a child and pendingWithoutChild stays true.
            state.withLock { state in
                if markRequestedByCaller { state.requested = true }
                state.pendingWithoutChild = true
            }
        #endif
    }

#if os(macOS) || os(Linux)

    /// Hand the request the child it governs.
    ///
    /// If a stop was already asked for, it is delivered here — that is the race
    /// this method exists to close. A `stop()` that beats `posix_spawn` by a
    /// microsecond must still kill the child, and without this it would have
    /// been dropped on the floor.
    func attach(_ process: Process) {
        guard let target = state.withLock({ state -> Process? in
            state.process = process
            guard state.pendingWithoutChild, !state.delivered else { return nil }
            state.delivered = true
            return process
        }) else { return }
        deliver(to: target)
    }

    /// Release the child. Called when the run returns, so a later ``stop()``
    /// cannot signal a pid the kernel may already have handed to someone else.
    func detach() {
        state.withLock { $0.process = nil }
    }

    /// The one ladder, on a detached task so no caller of ``stop()`` waits for
    /// the grace period.
    ///
    /// `Task.detached` rather than `Task`: the stop must complete even when the
    /// surrounding task is the one being cancelled, and an inherited task would
    /// be cancelled with it — which is the defect this type helps fix, not a
    /// shape to repeat.
    private func deliver(to process: Process) {
        let grace = grace
        let state = state
        DispatchQueue.global().async {
            let outcome = stopProcess(process, grace: grace)
            state.withLock { $0.outcome = outcome }
        }
    }

#endif
}
