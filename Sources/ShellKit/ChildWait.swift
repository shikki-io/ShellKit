//
//  ChildWait.swift
//  ShellKit
//

import CoreKit
import Foundation

// WHY: internal to the process layer and built on Foundation's Process, which does not exist off macOS/Linux. No public symbol is lost by guarding the whole file.
#if os(macOS) || os(Linux)

///  Launch a child and await its exit: the deadline ladder, the stop request, the
///  double-resume guard and the Linux kernel-status race, in ONE place.
///
///  Extracted from `TimedShellExecutor.spawnAndWait` in 0.11.0 because
///  `TerminalProcess` needs every one of those and needs NO pipes — and the rule
///  for this release is to reuse the spawn core rather than grow a second
///  pipeline. Before the extraction, the only way to get the kqueue fix, the
///  drain grace and the SIGTERM→SIGKILL escalation was to also accept pipes
///  you did not want, which is precisely why thirteen sites in
///  hand-rolled `Process()` instead.
///
///  What stays with the CALLER, because it differs by run shape:
///    * the streams — pipes drained concurrently (TimedShellExecutor), a file or
///      the null device (DetachedProcess), nothing at all so Foundation inherits
///      the caller's own fd 0/1/2 (TerminalProcess);
///    * what to do with `firedLimit` — a captured run drains first and then
///      throws `ShellError.timeout`, a terminal run has nothing to drain;
///    * where `Task.checkCancellation()` goes, which is an ordering decision each
///      caller documents at its own return.
///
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
/// deliberately NOT `@concurrent`, although it is this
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
    defer { stop.detach() }

    let resumedBox = LockedState(false)

    let firedLimit = LockedState<TimeInterval?>(nil)

    let timeoutTask: Task<Void, Error>? = deadline.seconds.map { limit in
        Task {
            try await Task.sleep(nanoseconds: UInt64(max(0, limit) * 1_000_000_000))
            firedLimit.withLock { $0 = limit }
            _ = await stopProcessAsync(process, grace: grace)
        }
    }

    let kernelStatus: Int32?
    do {
        kernelStatus = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int32?, Error>) in
            process.terminationHandler = { _ in
                resumedBox.claimOnce { continuation.resume(returning: nil) }
            }
            do {
                try withCleanChildSignals { try process.run() }
            } catch {
                resumedBox.claimOnce {
                    continuation.resume(throwing: ShellError.launchFailed(
                        args: args, underlying: error.localizedDescription
                    ))
                }
                return
            }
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

#endif
