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
/// Same function, one `#if os(Windows)` arm here, and the caller keeps one spelling on
/// every OS.
///
/// Graceful stop is **not** this function and never was: that is
/// `Foundation.Process.terminate()`, which sends `SIGTERM`. Both of this
/// package's call sites try that first, wait out a grace period, and only then
/// call this.
@discardableResult
func hardKill(_ pid: pid_t) -> Int32 {
    posixKill(pid, SIGKILL)
}
