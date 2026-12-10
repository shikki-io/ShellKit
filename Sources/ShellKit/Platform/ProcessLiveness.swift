import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// True when `pid` can no longer run: it cannot be signalled, or it is a zombie.
///
/// A zombie answers `kill(pid, 0)` with success until its parent reaps it, and on
/// Linux corelibs does not reap a child while a grandchild still holds a
/// descriptor the child inherited. The child is dead either way, so liveness is
/// read from `/proc` where that exists and from `kill` everywhere else.
func processIsGone(_ pid: Int32) -> Bool {
    guard kill(pid, 0) == 0 else { return true }
    guard let stat = try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8),
        let closing = stat.lastIndex(of: ")")
    else { return false }
    let afterName = stat[stat.index(after: closing)...].drop { $0 == " " }
    return afterName.first == "Z" || afterName.first == "X"
}
