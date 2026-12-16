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
/// read from `/proc` where that exists and from `kill` everywhere else. An unreadable `/proc` entry means the
/// process was reaped between the two reads, so `kill` is asked again.
func processIsGone(_ pid: Int32) -> Bool {
    guard kill(pid, 0) == 0 else { return true }
    let statURL = URL(fileURLWithPath: "/proc", isDirectory: true)
        .appending(path: String(pid)).appending(path: "stat")
    guard let stat = try? String(contentsOf: statURL, encoding: .utf8),
        let closing = stat.lastIndex(of: ")")
    else { return kill(pid, 0) != 0 }
    let afterName = stat[stat.index(after: closing)...].drop { $0 == " " }
    return afterName.first == "Z" || afterName.first == "X"
}
