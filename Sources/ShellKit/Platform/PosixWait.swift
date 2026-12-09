//
//  PosixWait.swift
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

#if canImport(Darwin) || canImport(Glibc) || canImport(Musl)

    /// The child pid and exit status carried by a `SIGCHLD` `siginfo_t`, as filled
    /// by `waitid(2)`.
    ///
    /// - Returns: `nil` when the struct describes no child (`si_pid == 0`), which
    ///   is how `waitid(WNOHANG)` reports "nothing to see yet".
    func siginfoChildExit(_ info: siginfo_t) -> (pid: pid_t, status: Int32)? {
        #if canImport(Darwin)
            // Darwin's siginfo_t is flat: si_pid and si_status are real members.
            let pid = info.si_pid
            let status = info.si_status
        #elseif canImport(Glibc)
            let pid = info._sifields._sigchld.si_pid
            let status = info._sifields._sigchld.si_status
        #elseif canImport(Musl)
            // The macro paths from signal.h, spelled out because Swift cannot see
            // a C macro.
            let pid = info.__si_fields.__si_common.__first.__piduid.si_pid
            let status = info.__si_fields.__si_common.__second.__sigchld.si_status
        #endif
        guard pid != 0 else { return nil }
        return (pid, status)
    }

#endif
