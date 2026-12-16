//
//  PosixTerminalSignals.swift
//  ShellKit
//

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

///  The signals a terminal sends to its foreground job, and the two operations
///  `TerminalProcess` needs on this process's own dispositions.
///
///  WHY IT IS IN Platform/. `Sources/ShellKit/Platform/` is the one subtree where
///  a platform condition may appear (, by PATH never by filename), and
///  `PosixSignal.swift` states the house rule this file extends: "This exists so
///  that NO CALL SITE OUTSIDE Platform/ NAMES SIGKILL." A signal number is a libc
///  constant, so naming `SIGINT` at a call site drags a libc import along with it
///  — and that import is what made a previous author reach for
///  `#if canImport(Darwin)` around the escalation in `InteractiveProcess`, which
///  turned "SIGKILL if still alive" into "nothing at all" on Linux.
///
///  So `TerminalSignal` is a typed table, the same shape `HostPath` gives the
///  fleet's host binaries, and `TerminalProcess` names no signal itself.
///
/// The signals that belong to a terminal and the job attached to it.
///
/// Named rather than spelled, so a caller of
/// ``TerminalProcess/run(_:cwd:env:deadline:attachment:forwardedSignals:stop:onSpawn:)``
/// can choose a set without importing a libc.
public enum TerminalSignal {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        /// `SIGINT` — Ctrl-C.
        public static let interrupt: Int32 = SIGINT
        /// `SIGTERM` — the polite "please exit", which is why it is catchable.
        public static let terminate: Int32 = SIGTERM
        /// `SIGHUP` — the terminal went away.
        public static let hangUp: Int32 = SIGHUP
        /// `SIGQUIT` — Ctrl-\, quit and dump core.
        public static let quit: Int32 = SIGQUIT
        /// `SIGWINCH` — the terminal was resized. A full-screen child redraws on
        /// this one, so forwarding it is what keeps a TUI from staying the size
        /// the window used to be.
        public static let windowChanged: Int32 = SIGWINCH
    #else
        public static let interrupt: Int32 = 2
        public static let terminate: Int32 = 15
        public static let hangUp: Int32 = 1
        public static let quit: Int32 = 3
        public static let windowChanged: Int32 = 28
    #endif

    /// What ``TerminalProcess`` forwards unless told otherwise.
    ///
    /// `SIGKILL` and `SIGSTOP` are deliberately absent and cannot be added:
    /// neither is catchable or ignorable, so neither can be forwarded — the
    /// kernel acts on them before any handler could run. `SIGWINCH` is present
    /// because a resize that does not reach the child is the most visible way a
    /// terminal-attached run can look broken.
    public static let terminalDefaults: [Int32] = [interrupt, terminate, hangUp, quit, windowChanged]
}

/// What `signal` was set to before we ignored it, and how to put it back.
///
/// The previous disposition is a C function pointer. It never leaves this file
/// as one: `@convention(c)` function types are `Sendable` (they cannot capture),
/// so this struct is `Sendable` and `TerminalProcess` can hold a list of them
/// across suspension points without an `@unchecked` anywhere.
struct SignalDisposition: Sendable {
    let number: Int32

    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        /// The handler `signal(2)` reported. **`nil` means `SIG_DFL`**, not
        /// "nothing to restore" — see `restore()`.
        private let previous: CSignalHandler?

        fileprivate init(number: Int32, previous: CSignalHandler?) {
            self.number = number
            self.previous = previous
        }

        /// Put the previous disposition back.
        ///
        /// Restoring what was there — rather than resetting to `SIG_DFL`
        /// unconditionally — is the difference between a library that borrows a
        /// disposition and one that clobbers a host's own handler. A CLI that
        /// installs its own SIGINT handler and then shells out to `fzf` must
        /// still have that handler afterwards.
        ///
        /// ## Why `nil` restores SIG_DFL instead of returning early
        ///
        /// `SIG_DFL` is `(void (*)(int))0` — a NULL function pointer — so
        /// `signal(2)` reports "it was the default" by returning NULL, which
        /// Swift imports as `nil`. An earlier draft read that `nil` as "there
        /// was nothing there, so leave it alone" and returned without doing
        /// anything.
        ///
        /// That is a one-line bug with a large blast radius, and it is the COMMON
        /// case: a host that has never installed a handler has SIG_DFL, so every
        /// forwarded signal would have been left at `SIG_IGN` **permanently**.
        /// One `TerminalProcess.run` forwarding SIGINT would make the whole CLI
        /// deaf to Ctrl-C for the rest of its life.
        ///
        /// Caught by `TerminalProcessTests.thePreviousDispositionIsPutBack`,
        /// which failed only when it ran AFTER the forwarding test — the leak
        /// crossed from one test to the next, exactly as it would cross from one
        /// `run` to the next in a real process.
        func restore() {
            signalDispositionLock.withLock { _ in _ = signal(number, previous ?? SIG_DFL) }
        }
    #else
        fileprivate init(number: Int32, previous: CSignalHandler?) { self.number = number }
        func restore() {}
    #endif
}

/// A libc signal handler. Spelled once, here, because Darwin calls it `sig_t`
/// and glibc calls it `sighandler_t` and neither name may appear elsewhere.
///
/// Declared unconditionally — the TYPE is just a C function pointer and is valid
/// on every target — so `installSignalHandler` has one signature everywhere and
/// a caller in `Tests/` needs no platform condition of its own (which the
/// portability ratchet scans for, in Tests as well as Sources).
typealias CSignalHandler = @convention(c) (Int32) -> Void

/// What `installSignalHandler` accepts. Same type; named separately so the
/// parameter reads as "a handler going in" rather than "the one coming out".
typealias CSignalHandlerInput = @convention(c) (Int32) -> Void

/// Whether this process may ignore `number`.
///
/// `SIGKILL` and `SIGSTOP` are neither catchable nor ignorable: `signal(2)`
/// refuses them with `SIG_ERR`. A number outside `1..<NSIG` is not a signal at
/// all. Asked as a predicate rather than discovered from a failed `signal()`
/// call, because the failure value is a sentinel function pointer that Swift
/// cannot compare without an `unsafeBitCast`.
func isIgnorableSignal(_ number: Int32) -> Bool {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        guard number > 0, number < NSIG else { return false }
        return number != SIGKILL && number != SIGSTOP
    #else
        return false
    #endif
}

/// Stop this process acting on `number` itself, and report what it was set to.
///
/// ## Why ignoring is REQUIRED, not merely tidy
///
/// `DispatchSourceSignal` observes a signal; it does not replace the default
/// action. Install a source for `SIGINT` without ignoring it and the kernel
/// still terminates this process — the source fires into a process that is
/// already dying. So the ignore is what makes forwarding possible at all.
///
/// It is also the right behaviour on its own terms: while a child owns the
/// terminal, the parent must not act on terminal signals, it must pass them on.
/// That is exactly what a shell does with a foreground job.
///
/// - Returns: the token that restores the previous disposition, or `nil` when
///   `number` cannot be ignored on this platform — in which case nothing was
///   changed and the caller must not claim to forward it.
func ignoreSignal(_ number: Int32) -> SignalDisposition? {
    guard isIgnorableSignal(number) else { return nil }
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        let previous: CSignalHandler? = signalDispositionLock.withLock { _ in signal(number, SIG_IGN) }
        return SignalDisposition(number: number, previous: previous)
    #else
        return nil
    #endif
}

/// Install `handler` as this process's disposition for `number`, reporting what
/// was there before.
///
/// This exists for ONE reason: ``SignalDisposition/restore()`` promises to put a
/// host's own handler back rather than reset to `SIG_DFL`, and that promise is
/// only assertable from a test that first installs a handler of its own. Without
/// this seam the test would have to name `signal` and `SIGWINCH` itself, which
/// is the libc leak outside `Platform/` that `PosixSignal.swift` exists to stop.
///
/// - Parameter handler: `@convention(c)`, so it cannot capture — which is also
///   what makes it legal in a signal handler. Whatever it does must be
///   async-signal-safe; a lock is not.
func installSignalHandler(_ number: Int32, _ handler: @escaping CSignalHandlerInput) -> SignalDisposition? {
    guard isIgnorableSignal(number) else { return nil }
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        let previous: CSignalHandler? = signalDispositionLock.withLock { _ in signal(number, handler) }
        return SignalDisposition(number: number, previous: previous)
    #else
        return nil
    #endif
}

#if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
    /// Serialises every change to this process's signal dispositions: a forwarder taking one over or giving it back,
    /// and ``withDefaultDispositions(_:)`` lending it out for a spawn.
    let signalDispositionLock = LockedState<Void>(())

    private let noopSignalHandler: CSignalHandler = { _ in }

    /// The signals a spawn leaves alone: synchronous faults a crash reporter owns, and the child-exit
    /// notification the runtime waits on. Neither is something a child would want reset on its behalf.
    private let spawnExemptSignals: Set<Int32> = [SIGSEGV, SIGBUS, SIGILL, SIGFPE, SIGABRT, SIGTRAP, SIGSYS, SIGCHLD]
#endif

/// `SIG_IGN` is `(void (*)(int))1` in every libc this target builds against.
private let ignoredHandlerBits = 1

/// Whether this process currently ignores `number`.
func isSignalIgnored(_ number: Int32) -> Bool {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        guard isIgnorableSignal(number) else { return false }
        var action = sigaction()
        guard sigaction(number, nil, &action) == 0 else { return false }
        #if canImport(Darwin)
            let handler = action.__sigaction_u.__sa_handler
        #elseif canImport(Glibc)
            let handler = action.__sigaction_handler.sa_handler
        #else
            let handler = action.__sa_handler.sa_handler
        #endif
        return unsafeBitCast(handler, to: Int.self) == ignoredHandlerBits
    #else
        return false
    #endif
}

/// Runs `launch`, a synchronous spawn, so the child starts with default dispositions for each signal this process ignores.
/// Each is swapped to a no-op handler for the spawn and put back after; a handled signal resets across `exec`.
func withDefaultDispositions<T: Sendable>(_ launch: @Sendable () throws -> T) rethrows -> T {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        return try signalDispositionLock.withLock { _ in
            var swapped: [Int32] = []
            for number in 1..<NSIG where isIgnorableSignal(number) && !spawnExemptSignals.contains(number) {
                guard isSignalIgnored(number) else { continue }
                signal(number, noopSignalHandler)
                swapped.append(number)
            }
            defer { for number in swapped { signal(number, SIG_IGN) } }
            return try launch()
        }
    #else
        return try launch()
    #endif
}
