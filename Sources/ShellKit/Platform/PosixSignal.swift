//
//  PosixSignal.swift
//  ShellKit
//

import Foundation

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// `kill(2)`, from whichever libc this target has.
///
/// Unqualified on purpose: `kill` is POSIX and every supported libc module
/// exports it, so the import above is the only thing that needs to know which
/// one. A module-qualified `Darwin.kill` compiles on exactly one platform and
/// reads as if it were a Darwin-specific API, which it is not.
///
/// The result is discarded, as it was at both call sites before this function
/// existed: the only failures `kill` reports are ESRCH (the process is already
/// gone, which is the outcome the caller wanted) and EPERM (it is not ours to
/// kill, which a signal cannot fix). Both call sites check `isRunning` first.
///  ShellKit is AIKit's subprocess primitive, excluded from
///  every non-macOS target by `condition: .when(platforms: [.macOS])` in AIKit's
///  manifest. The stated reason was iOS — `Foundation.Process` does not exist
///  there — but the condition also excluded LINUX, where `Process` does exist.
///
///  Measured 2026-11-15 with the Static Linux SDK: the package was ONE
///  diagnostic away from building for `aarch64-swift-linux-musl`.
///
///      Sources/ShellKit/TimedShellExecutor.swift:286:21:
///      error: cannot find 'Darwin' in scope
///
///  `import Darwin` was correctly guarded by `#if canImport(Darwin)`; the two
///  CALLS through it, `Darwin.kill(...)`, were not. That is the exact shape the
///  spec predicted for this wave — "the likely failure is ShellKit being CALLED
///  where the condition only excluded it at LINK time" — and it is why a
///  manifest condition is not a portability check.
///
///  `Sources/ShellKit/Platform/` is the one subtree where a platform condition
///  may appear, the same rule CoreKit and NetKit now carry.
///
@discardableResult
func posixKill(_ pid: pid_t, _ signal: Int32) -> Int32 {
    kill(pid, signal)
}

/// Escalate to an unconditional kill: the child does not get to run cleanup.
///
/// This exists so that **no call site outside `Platform/` names `SIGKILL`**.
/// `SIGKILL` is a libc constant, so naming it at a call site drags a libc import
/// along with it — and that import is what made the previous author reach for
/// `#if canImport(Darwin)` around the escalation in `InteractiveProcess`, which
/// turned "SIGKILL if still alive" into "nothing at all" on Linux.
///
/// It is also the seam for Windows under:
/// there is no `SIGKILL` there, and the equivalent is `TerminateProcess` (with
/// `CTRL_BREAK` first when the child is a console process in its own process
/// group). Same function, one `#if os(Windows)` arm here, and the caller keeps
/// one spelling on every OS.
///
/// Graceful stop is **not** this function and never was: that is
/// `Foundation.Process.terminate()`, which sends `SIGTERM`. Both of this
/// package's call sites try that first, wait out a grace period, and only then
/// call this.
@discardableResult
func hardKill(_ pid: pid_t) -> Int32 {
    posixKill(pid, SIGKILL)
}

/// Runs `launch` on the calling thread with an empty signal mask, then puts the
/// thread's mask back.
///
/// A child inherits the signal mask of the thread that spawns it. libdispatch
/// worker threads, which is where async code runs on Linux, block nearly every
/// signal, so a child spawned from one starts with SIGTERM and SIGWINCH blocked
/// and can neither be asked to stop nor be sent a terminal resize. Measured on
/// swift:6.3-jammy: `SigBlk: fffffffe3bfbea27` on a freshly spawned `sh`.
/// `Process` offers no hook for the spawn attributes, so the mask is cleared
/// around the synchronous `run()` instead. A no-op where the mask is not
/// inherited this way.
func withEmptySignalMask<T>(_ launch: () throws -> T) rethrows -> T {
    #if canImport(Glibc) || canImport(Musl)
    var empty = sigset_t()
    var previous = sigset_t()
    sigemptyset(&empty)
    pthread_sigmask(SIG_SETMASK, &empty, &previous)
    defer { pthread_sigmask(SIG_SETMASK, &previous, nil) }
    #endif
    return try launch()
}

/// Runs `launch`, a synchronous spawn, with the signal state a child should start from: an empty mask and no
/// inherited ignores.
func withCleanChildSignals<T: Sendable>(_ launch: @Sendable () throws -> T) rethrows -> T {
    try withDefaultDispositions { try withEmptySignalMask(launch) }
}

/// The group a child just spawned leads: its own, read back while it exists, since every spawn gives the child a group.
/// A child already reaped answers `-1` to `getpgid`, so its own pid is used.
func spawnedGroup(of pid: Int32) -> Int32 {
    let group = getpgid(pid)
    return group > 0 ? group : pid
}

/// Whether `pid` leads its own process group, so a group signal cannot reach the caller.
func leadsOwnProcessGroup(_ pid: pid_t) -> Bool {
    pid > 1 && getpgid(pid) == pid && pid != getpgrp()
}

/// Signal the whole group `pid` leads. Refuses, returning `false`, when `pid` is not its own group leader.
@discardableResult
func signalGroupIfLeader(_ pid: pid_t, _ signal: Int32) -> Bool {
    guard leadsOwnProcessGroup(pid) else { return false }
    return kill(-pid, signal) == 0
}

/// SIGKILL every remaining member of the group `pgid`, including after its leader was reaped.
/// Never touches the caller's own group.
func sweepProcessGroup(_ pgid: pid_t) {
    guard pgid > 1, pgid != getpgrp() else { return }
    _ = kill(-pgid, SIGKILL)
}
