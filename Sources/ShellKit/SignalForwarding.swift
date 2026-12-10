//
//  SignalForwarding.swift
//  ShellKit
//
//  While a child owns the caller's terminal, a terminal signal belongs to the
//  CHILD. This passes the ones this process receives on to it, and reports
//  honestly which ones it could.
//

import CoreKit

// @preconcurrency, and ONLY because of a platform annotation gap — measured,
// not guessed. `DispatchSourceSignal` is `Sendable` on Darwin, where the
// overlay annotates it, and is NOT on corelibs-libdispatch. So storing the
// sources in a `LockedState` compiles here and fails for Linux with
//
//     error: type 'any DispatchSourceSignal' does not conform to 'Sendable'
//
// Found by the musl cross-build (`.woodpecker/musl-cross.yml`), which is the
// gate that exists for exactly this: a macOS build cannot see it.
//
// This is a MISSING ANNOTATION, not a real data race. A dispatch source is a
// thread-safe object and `cancel()` is documented as callable from any thread
// — which is why Darwin marks it `Sendable` at all. The alternatives were
// worse: `@unchecked Sendable` is what `UncheckedSendableRatchetTests` exists
// to keep at its baseline, and `nonisolated(unsafe)` has no precedent in this
// package. Narrow by construction: Dispatch is imported here and nowhere else
// in ShellKit, so the relaxation cannot reach another file.
@preconcurrency import Dispatch
import Foundation

/// Forwards the signals this process receives to a child that owns the terminal.
///
/// ## The ordering that makes this correct, and it is not the obvious one
///
/// `install()` must be called **after** `posix_spawn`, never before. An ignored
/// disposition is **inherited across `exec`** — unlike a handled one, which is
/// reset to the default. Measured on this machine, 2026-12-03, with a C probe
/// that spawns `sleep 5` and sends it SIGINT:
///
///     parent SIGINT=SIG_DFL -> child KILLED by signal 2  => ignore NOT inherited
///     parent SIGINT=SIG_IGN -> child survived, exited 0   => IGNORE WAS INHERITED
///
/// So ignoring SIGINT before the spawn would hand `fzf`, `tmux attach` or any
/// TUI a process that **cannot be interrupted by Ctrl-C at all** — the opposite
/// of what forwarding is for, and a defect no compiler or type could catch.
/// `TerminalProcess` therefore installs from inside `onSpawn`, which
/// `launchAndAwaitExit` fires immediately after `Process.run()` returns.
///
/// The window between the spawn and the install is microseconds wide, and a
/// signal landing in it takes this process's previous disposition. That is
/// stated rather than hidden: it is the price of Foundation's `Process` offering
/// no pre-exec hook.
///
/// ## Why the ignore is REQUIRED, not merely tidy
///
/// `DispatchSourceSignal` observes a signal; it does not replace the default
/// action. Install a source for SIGINT without ignoring it and the kernel still
/// terminates this process — the source fires into a process that is already
/// dying. The ignore is what makes forwarding possible at all, and it is also
/// correct on its own terms: a shell ignores SIGINT while a foreground job runs.
///
/// The ignore is installed **before** the source, deliberately. On Linux
/// libdispatch may install a disposition of its own when a signal source is
/// created; doing the ignore first means such a handler replaces `SIG_IGN`
/// rather than being replaced BY it, so delivery survives either implementation.
/// Either way ``SignalDisposition/restore()`` puts back what was there before
/// this type touched anything.
///
/// ## What it refuses to pretend
///
/// A signal that cannot be ignored gets no source and is **not** reported as
/// forwarded. SIGKILL and SIGSTOP are the permanent cases; on Windows, where
/// `ignoreSignal` always returns nil, that is every signal — so
/// ``TerminalRunResult/forwardedSignals`` comes back empty and says so, instead
/// of a caller believing Ctrl-C will reach the child.
final class SignalForwarder: Sendable {
    private struct State: Sendable {
        /// Previous dispositions, one per signal actually taken over.
        var dispositions: [SignalDisposition] = []
        /// The live sources. `DispatchSourceSignal` is `Sendable`.
        var sources: [any DispatchSourceSignal] = []
        var cancelled: [DispatchSemaphore] = []
        var installed = false
        var removed = false
    }

    private let state = LockedState(State())
    private let requested: [Int32]
    /// The child's pid, filled in by the spawn. Read inside the source handler,
    /// so it is a box rather than a stored `Int32`.
    private let pid: LockedState<Int32?>

    init(signals: [Int32], pid: LockedState<Int32?>) {
        requested = signals
        self.pid = pid
    }

    /// The signals this forwarder actually took over. Empty until ``install()``.
    var forwardedSignals: [Int32] {
        state.withLock { $0.dispositions.map(\.number) }
    }

    /// Take over the requested signals. Call AFTER the spawn — see the type's note.
    ///
    /// Idempotent, and a no-op once ``remove()`` has run, so a late `onSpawn`
    /// cannot resurrect a forwarder whose run is over.
    func install() {
        guard state.withLock({ state -> Bool in
            guard !state.installed, !state.removed else { return false }
            state.installed = true
            return true
        }) else { return }

        let pid = pid
        for number in requested {
            // Ignore FIRST: without it the default action kills this process
            // before the source is of any use. `nil` means this platform cannot
            // ignore it, so nothing is claimed for it.
            guard let disposition = ignoreSignal(number) else { continue }
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler {
                // Deliver to the child, not to our own process group: a group
                // signal would come straight back to us. `nil` only while the
                // spawn has not reported, which cannot happen after `install()`.
                guard let target = pid.withLock({ $0 }) else { return }
                posixKill(target, number)
            }
            let cancelled = DispatchSemaphore(value: 0)
            source.setCancelHandler { cancelled.signal() }
            source.resume()
            state.withLock { state in
                state.dispositions.append(disposition)
                state.sources.append(source)
                state.cancelled.append(cancelled)
            }
        }
    }

    /// Hand the signals back: cancel the sources, restore the dispositions.
    ///
    /// Idempotent, and it MUST run on every path out of the run — a library that
    /// leaves `SIG_IGN` behind has silently made its host deaf to Ctrl-C for the
    /// rest of the process's life. `TerminalProcess` calls it from a `defer`.
    ///
    /// Cancelling a dispatch source is asynchronous, and on Linux libdispatch resets the
    /// signal's action when the cancellation completes. So this waits (bounded) for each
    /// source's cancel handler before restoring: restoring first would be overwritten.
    func remove() {
        let (sources, cancelled, dispositions) = state.withLock {
            state -> ([any DispatchSourceSignal], [DispatchSemaphore], [SignalDisposition]) in
            guard !state.removed else { return ([], [], []) }
            state.removed = true
            let taken = (state.sources, state.cancelled, state.dispositions)
            state.sources = []
            state.cancelled = []
            state.dispositions = []
            return taken
        }
        // Cancel before restoring, so no handler can fire against a disposition
        // that is already back in the host's hands.
        for source in sources { source.cancel() }
        for done in cancelled { _ = done.wait(timeout: .now() + 2) }
        for disposition in dispositions { disposition.restore() }
    }
}
