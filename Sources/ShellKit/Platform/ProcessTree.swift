import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// The process tree below a pid.
///
/// ## Why a caller wants this
///
/// Silence alone is weak evidence. A linker, a cold compile and a directory
/// walk over a 38 GB tree all go quiet while working hard, so a watcher that
/// acts on silence kills work that was fine. Silence PLUS an empty descendant
/// set is a much stronger claim: a build that has stopped spawning compiler
/// frontends and stopped writing output has, in all likelihood, stopped.
///
/// The combination is the caller's to make. This type reports the set; it
/// takes no view on what an empty one means, because the answer differs
/// between a build (suspicious) and a long single-process computation
/// (ordinary).
///
/// ## Why the whole tree and not direct children
///
/// A build spawns a driver which spawns frontends. Judging the driver by its
/// direct children alone misses the generation doing the work, and a tree
/// that has lost its middle layer still has live leaves.
public enum ProcessTree {
    /// Every descendant of `pid`, at any depth, excluding `pid` itself.
    /// Nil when the process table could not be read — never an empty array
    /// standing in for "I could not tell".
    public static func descendants(of pid: Int32) -> [Int32]? {
        guard pid > 0, let parents = parentsByChild() else { return nil }
        var children: [Int32: [Int32]] = [:]
        for (child, parent) in parents { children[parent, default: []].append(child) }

        var found: [Int32] = []
        var seen: Set<Int32> = [pid]
        var frontier = children[pid] ?? []
        while let next = frontier.popLast() {
            guard seen.insert(next).inserted else { continue }
            found.append(next)
            frontier.append(contentsOf: children[next] ?? [])
        }
        return found.sorted()
    }

    /// Whether any descendant of `pid` is still able to run. Nil when the
    /// table could not be read, or when no descendant's liveness could be
    /// judged — a caller must not read silence of evidence as absence of work.
    public static func hasLiveDescendant(of pid: Int32) -> Bool? {
        guard let descendants = descendants(of: pid) else { return nil }
        if descendants.isEmpty { return false }
        var sawUnknown = false
        for child in descendants {
            switch ProcessLiveness.isGone(child) {
            case false: return true
            case nil: sawUnknown = true
            case true: continue
            }
        }
        return sawUnknown ? nil : false
    }

    /// Every (child, parent) pair the kernel reports, or nil when unreadable.
    private static func parentsByChild() -> [(Int32, Int32)]? {
        #if canImport(Darwin)
        return darwinParents()
        #elseif canImport(Glibc) || canImport(Musl)
        return linuxParents()
        #else
        return nil
        #endif
    }

    #if canImport(Darwin)
    private static func darwinParents() -> [(Int32, Int32)]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0, size > 0 else { return nil }
        let stride = MemoryLayout<kinfo_proc>.stride
        // WHY: the table can grow between sizing and reading, so over-allocate.
        var buffer = [kinfo_proc](repeating: kinfo_proc(), count: size / stride + 16)
        var readSize = buffer.count * stride
        let ok = buffer.withUnsafeMutableBytes { raw -> Bool in
            sysctl(&mib, UInt32(mib.count), raw.baseAddress, &readSize, nil, 0) == 0
        }
        guard ok, readSize > 0 else { return nil }
        return buffer.prefix(readSize / stride).map { ($0.kp_proc.p_pid, $0.kp_eproc.e_ppid) }
    }
    #endif

    #if canImport(Glibc) || canImport(Musl)
    private static func linuxParents() -> [(Int32, Int32)]? {
        let proc = URL(fileURLWithPath: "/proc", isDirectory: true)
        guard
            let names = try? FileManager.default.contentsOfDirectory(atPath: proc.path)
        else { return nil }
        var pairs: [(Int32, Int32)] = []
        for name in names {
            guard let pid = Int32(name),
                let stat = try? String(
                    contentsOf: proc.appending(path: name).appending(path: "stat"), encoding: .utf8),
                let closing = stat.lastIndex(of: ")")
            else { continue }
            let fields = stat[stat.index(after: closing)...].split(separator: " ")
            guard fields.count > 1, let ppid = Int32(fields[1]) else { continue }
            pairs.append((pid, ppid))
        }
        return pairs
    }
    #endif
}
