//
//  PosixFD.swift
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

/// Mark a file descriptor close-on-exec, so it is not inherited by any child we
/// spawn after this point.
///
/// This is what keeps `readDataToEndOfFile()` on child N's pipe from waiting on
/// children N+1… to close their inherited copy of the write end. Without it, one
/// slow sibling holds the reader open and the parent blocks on EOF that can
/// never arrive.
///
/// Unqualified `fcntl` on purpose, for the reason `posixKill` documents: a
/// module-qualified `Darwin.fcntl` compiles on exactly one platform and reads as
/// Darwin-specific API, which is the misreading that produced both of these
/// defects.
///
/// - Returns: `true` when the flag was set. The result is `@discardableResult`
///   because the call sites cannot act on a failure — a pipe end that refuses
///   `F_SETFD` is a descriptor we did not open — but it is returned rather than
///   swallowed so a test can assert the syscall actually happened.
@discardableResult
func setCloseOnExec(_ fd: Int32) -> Bool {
    fcntl(fd, F_SETFD, FD_CLOEXEC) != -1
}
