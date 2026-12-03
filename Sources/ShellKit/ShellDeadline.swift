//
//  ShellDeadline.swift
//  ShellKit
//
//  Addition 1 of 0.11.0 — the bound a run is given, INCLUDING "none".
//
//  shikki#2027 lists 27 raw `Process()` sites as "no wrapper fits". Ten of them
//  are the same shape: a captured run with NO honest deadline — MLX inference,
//  `notarytool --wait`, `xcrun stapler`, the test and scope runners, `apt` /
//  `brew`, `swift build`, a provider session. Every one of those is "however
//  long it legitimately takes", and `TimedShellExecutor.run(timeout:)` demanded
//  a `TimeInterval`, so each site invented a number.
//
//  An invented number is worse than no number. `timeout: 3600` is not a
//  deadline, it is a guess that reads like a guarantee: too small and a cold
//  `swift build` on a loaded machine is SIGKILLed halfway through, too large
//  and the bound protects nothing while still claiming to. The honest options
//  are a real limit or none, so this type is the two of them and nothing else.
//

import Foundation

/// How long a child may run before ShellKit stops it.
///
/// ## Why a type rather than `TimeInterval?`
///
/// `nil` is the cheapest thing to type and the easiest to arrive at by
/// accident — an unwrapped optional threaded through three call layers becomes
/// an unbounded subprocess that nobody chose. ``unbounded`` cannot be reached
/// without writing the word, which is the whole point: a run with no deadline
/// is a decision, and the reader of the call site should be able to see that
/// the decision was made.
///
/// ## Why `unbounded` and not `none`
///
/// `.none` is also `Optional.none`. A `ShellDeadline?` spelled `.none` would be
/// ambiguous to a reader and, worse, resolve silently to the WRONG one of the
/// two in some positions. The name says what it means with no second meaning
/// available.
///
/// ## What `unbounded` does and does not remove
///
/// It removes the deadline. It removes nothing else: the concurrent pipe drain,
/// the post-exit drain grace, the `FD_CLOEXEC` cascade fix, the concurrency cap
/// and — since 0.11.0 — SIGTERM-then-SIGKILL on cancellation all still apply.
/// An unbounded run is still stoppable two ways: cancel the task, or hold a
/// ``ProcessStopRequest`` and call ``ProcessStopRequest/stop()``. That pairing
/// is not optional politeness. An unbounded run that could not be stopped would
/// be a way to leak a child for the life of the host, which is why the
/// cancellation defect is fixed in the same release that adds this type.
public enum ShellDeadline: Sendable, Equatable {
    /// Stop the child `seconds` after the spawn block begins: SIGTERM, a grace
    /// period, then SIGKILL. The run throws ``ShellError/timeout(args:limit:)``.
    ///
    /// A non-positive value is not rejected — it means "stop it at once", which
    /// is occasionally what a caller wants from a probe — but it is also never
    /// what anyone wants by accident, so ``isImmediate`` names it.
    case after(TimeInterval)

    /// No deadline. The run ends when the child ends, when the task is
    /// cancelled, or when a ``ProcessStopRequest`` asks for it.
    case unbounded

    /// The limit in seconds, or `nil` when there is none.
    ///
    /// For the one caller that genuinely needs the number back —
    /// ``ShellError/timeout(args:limit:)`` reports it — and for tests.
    public var seconds: TimeInterval? {
        switch self {
        case .after(let seconds): seconds
        case .unbounded: nil
        }
    }

    /// Whether this deadline has already expired at the moment of the spawn.
    public var isImmediate: Bool {
        switch self {
        case .after(let seconds): seconds <= 0
        case .unbounded: false
        }
    }
}
