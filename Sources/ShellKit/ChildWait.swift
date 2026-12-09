//
//  ChildWait.swift
//  ShellKit
//
//  Launch a child and await its exit: the deadline ladder, the stop request, the
//  double-resume guard and the Linux kernel-status race, in ONE place.
//
//  Extracted from `TimedShellExecutor.spawnAndWait` in 0.11.0 because
//  `TerminalProcess` needs every one of those and needs NO pipes — and the rule
//  for this release is to reuse the spawn core rather than grow a second
//  pipeline. Before the extraction, the only way to get the W1.3 kqueue fix, the
//  W1.4 drain grace and the SIGTERM→SIGKILL escalation was to also accept pipes
//  you did not want, which is precisely why thirteen sites in shikki#2027
//  hand-rolled `Process()` instead.
//
//  What stays with the CALLER, because it differs by run shape:
//    * the streams — pipes drained concurrently (TimedShellExecutor), a file or
//      the null device (DetachedProcess), nothing at all so Foundation inherits
//      the caller's own fd 0/1/2 (TerminalProcess);
//    * what to do with `firedLimit` — a captured run drains first and then
//      throws `ShellError.timeout`, a terminal run has nothing to drain;
//    * where `Task.checkCancellation()` goes, which is an ordering decision each
//      caller documents at its own return.
//

import CoreKit
import Foundation

/// Everything `launchAndAwaitExit` learned about how the child ended.
struct ChildExit: Sendable {
    /// The child's exit status.
    let exitCode: Int32
    /// The deadline that fired, or `nil` when none did — which on an
    /// ``ShellDeadline/unbounded`` run is the only possibility.
    ///
    /// Carried as the limit rather than a `Bool` so the caller reporting
    /// ``ShellError/timeout(args:limit:)`` has the real number and never has to
    /// invent one.
    let firedLimit: TimeInterval?
}

/// Launch `process`, wire the deadline and the stop request, and await its exit.
///
/// - Parameters:
///   - process: configured but NOT launched. Its streams are the caller's
///     business and are already set by the time this is called.
///   - args: argv, for the error messages only — `ShellError` reports the
///     command that failed, and `Process` will not give it back in a usable
///     shape once `executableURL` has been rewritten by the launch plan.
///   - deadline: `.after` installs the watchdog; `.unbounded` installs none.
///     Not "a watchdog with a very large number in it": there is no task.
///   - stop: attached the instant the spawn succeeds, so a `stop()` that beat
///     `posix_spawn` is delivered rather than dropped, and detached when this
///     returns, so a later `stop()` cannot signal a reaped pid.
///   - grace: seconds between SIGTERM and SIGKILL when the deadline fires.
///   - onSpawn: the child's pid, once, after the launch and before the wait.
/// - Throws: ``ShellError/launchFailed(args:underlying:)``. A deadline that
///   fired is REPORTED, not thrown — see ``ChildExit/firedLimit`` — because the
///   captured path must finish draining before it decides.
///
/// SPEC 4179a346 BR-62-03 — deliberately NOT `@concurrent`, although it is this
/// function that calls `process.run()`. Its `process` parameter is a
/// non-`Sendable` `Process` that the caller keeps using afterwards, so an
/// explicit hop here would have to send a value that is in the caller's region.
/// It does not need one: both call sites — `TimedShellExecutor.spawnAndWait` and
/// `TerminalProcess.run` — are `@concurrent`, so this frame inherits the
/// concurrent executor from them and never reaches a caller's actor.
func launchAndAwaitExit(
    _ process: Process,
    args: [String],
    deadline: ShellDeadline,
    stop: ProcessStopRequest,
    grace: TimeInterval = ProcessStopRequest.defaultGrace,
    onSpawn: (@Sendable (Int32) -> Void)? = nil
) async throws -> ChildExit {
    // Release the child when this frame ends, whichever way it ends. After this
    // the request can no longer signal: the pid is reaped, and a pid the kernel
    // has reclaimed may already belong to somebody else.
    defer { stop.detach() }

    // W1.3 fix: set terminationHandler BEFORE process.run() so that child-exit
    // can never be missed regardless of timing (NSTask registers the kqueue
    // EVFILT_PROC/NOTE_EXIT subscription internally when the handler is set,
    // before posix_spawn is called). The old `Task.detached { waitUntilExit() }`
    // pattern subscribed to kqueue AFTER posix_spawn returned — fast children
    // (e.g. `git rev-parse`, `/usr/bin/true`) could exit in that window and the
    // notification was never delivered → infinite block.
    //
    // Guard against double-resume: terminationHandler can fire in a narrow
    // window even if process.run() throws synchronously on some error paths
    // (review threads r4738026059 / r4738033569). The CAS runs under one
    // acquisition — `withLock` is what makes "resume exactly once" atomic with
    // the flag recording it.
    let resumedBox = LockedState(false)

    // The limit that fired, written by the watchdog and read by the caller.
    // This was `final class TimeoutFlag: @unchecked Sendable { var fired = false }`
    // — a mutable `var` crossing tasks with NO LOCK AT ALL. `@unchecked`
    // silenced the compiler about a genuine data race that happened to work
    // because of the happens-before the `await` provided.
    let firedLimit = LockedState<TimeInterval?>(nil)

    // Timeout watchdog: fires concurrently with the wait continuation.
    // SIGTERM → grace → SIGKILL. Cannot be ignored or caught.
    //
    // `nil` when the deadline is `.unbounded`: there is no watchdog at all,
    // rather than a watchdog with a very large number in it. That is the
    // difference between "no deadline" and "a deadline nobody chose", and it is
    // the whole point of `ShellDeadline`.
    //
    // posix_spawn itself can block under extreme load (H1 fix): the watchdog is
    // launched before the continuation is awaited, so it covers the spawn too.
    let timeoutTask: Task<Void, Error>? = deadline.seconds.map { limit in
        Task {
            try await Task.sleep(nanoseconds: UInt64(max(0, limit) * 1_000_000_000))
            // SIGKILL causes NSTask to invoke terminationHandler, which resumes
            // the continuation — no explicit continuation.resume() needed here.
            firedLimit.withLock { $0 = limit }
            // The async ladder (operator decision D4): graceful request, grace
            // period, escalate — and it reports which happened. `Thread.sleep`
            // here would park a cooperative thread, so this is the `await`
            // variant, not the synchronous one wrapped in a Task.
            //
            // The outcome is not surfaced to the caller: a timeout is already
            // reported as `ShellError.timeout`, and widening that error to carry
            // the stop outcome is a public API change that belongs with the
            // consumer that needs it. A caller that wants the outcome holds a
            // `ProcessStopRequest` and reads `outcome`.
            _ = await stopProcessAsync(process, grace: grace)
        }
    }

    // The continuation yields the exit status when the kernel reported it before
    // Foundation did (Linux, descendant holding Foundation's exit descriptor —
    // see Process.kernelReportedExitStatus), nil when Foundation's own
    // terminationHandler fired (always, on Darwin).
    let kernelStatus: Int32?
    do {
        kernelStatus = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int32?, Error>) in
            process.terminationHandler = { _ in
                resumedBox.claimOnce { continuation.resume(returning: nil) }
            }
            do {
                try process.run()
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
            stop.attach(process)
            onSpawn?(process.processIdentifier)
            #if canImport(Glibc) || canImport(Musl)
            Task.detached {
                while !resumedBox.withLock({ $0 }) {
                    if let status = process.kernelReportedExitStatus {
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

    return ChildExit(
        exitCode: kernelStatus ?? process.terminationStatus,
        firedLimit: firedLimit.withLock { $0 }
    )
}
