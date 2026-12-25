import Foundation
import Testing

@testable import ShellKit

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Spawns `/usr/bin/true`, waits for it to exit, and deliberately does NOT
/// reap it. The pid is then a zombie of this test process — the exact state
/// that deadlocked both fleet build slots on 2026-12-19 and 2026-12-24.
private func makeZombie() -> Int32? {
    var pid: pid_t = 0
    let path = HostPath.trueCommand
    var argv: [UnsafeMutablePointer<CChar>?] = [strdup(path), nil]
    defer { argv.compactMap { $0 }.forEach { free($0) } }
    guard posix_spawn(&pid, path, nil, nil, &argv, environ) == 0, pid > 0 else { return nil }
    // WHY: WNOWAIT observes the exit without collecting it, leaving the zombie.
    var info = siginfo_t()
    _ = waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT)
    return pid
}

private func reap(_ pid: Int32) {
    var status: Int32 = 0
    _ = waitpid(pid, &status, 0)
}

@Suite("ProcessLiveness sees a zombie as dead", .serialized)
struct ProcessLivenessZombieSuite {
    @Test("a zombie is gone, though kill(pid, 0) still succeeds")
    func zombieIsGone() throws {
        let pid = try #require(makeZombie(), "could not create a zombie to test against")
        defer { reap(pid) }
        #expect(kill(pid, 0) == 0, "precondition: the cheap probe still reports it alive")
        #expect(ProcessLiveness.isGone(pid) == true)
        #expect(ProcessLiveness.isZombie(pid) == true)
    }

    @Test("a reaped pid is gone and is no longer a zombie")
    func reapedIsGone() throws {
        let pid = try #require(makeZombie(), "could not create a zombie to test against")
        reap(pid)
        #expect(ProcessLiveness.isGone(pid) == true)
        #expect(ProcessLiveness.isZombie(pid) != true)
    }
}

@Suite("ProcessLiveness answers for ordinary pids")
struct ProcessLivenessSuite {
    @Test("this process is alive and is not a zombie")
    func selfIsAlive() {
        #expect(ProcessLiveness.isGone(getpid()) == false)
        #expect(ProcessLiveness.isZombie(getpid()) == false)
    }

    @Test("pid 1 is alive and readable")
    func initIsAlive() {
        #expect(ProcessLiveness.isGone(1) == false)
    }

    @Test("a pid that cannot exist is not a measurement")
    func nonPositivePidIsUnknown() {
        #expect(ProcessLiveness.isGone(0) == nil)
        #expect(ProcessLiveness.isGone(-1) == nil)
        #expect(ProcessLiveness.isZombie(0) == nil)
    }

    @Test("the legacy predicate treats an unanswerable probe as still running")
    func legacyNeverReclaimsOnDoubt() {
        #expect(processIsGone(0) == false)
    }
}

@Suite("ProcessTree reports the set, not a verdict")
struct ProcessTreeSuite {
    @Test("a spawned child appears among this process's descendants")
    func childIsADescendant() throws {
        var pid: pid_t = 0
        let path = HostPath.sleep
        var argv: [UnsafeMutablePointer<CChar>?] = [strdup(path), strdup("5"), nil]
        defer { argv.compactMap { $0 }.forEach { free($0) } }
        try #require(posix_spawn(&pid, path, nil, nil, &argv, environ) == 0)
        defer {
            kill(pid, SIGKILL)
            reap(pid)
        }
        let descendants = try #require(ProcessTree.descendants(of: getpid()))
        #expect(descendants.contains(pid))
        #expect(ProcessTree.hasLiveDescendant(of: getpid()) == true)
    }

    @Test("a pid with no children has an empty set, which is not nil")
    func leafHasEmptySet() throws {
        let pid = try #require(makeZombie(), "could not create a childless pid")
        defer { reap(pid) }
        #expect(ProcessTree.descendants(of: pid) == [])
        #expect(ProcessTree.hasLiveDescendant(of: pid) == false)
    }

    @Test("a non-positive pid yields nil, never an empty set")
    func nonPositivePidIsUnknown() {
        #expect(ProcessTree.descendants(of: 0) == nil)
        #expect(ProcessTree.hasLiveDescendant(of: -1) == nil)
    }

    @Test("the tree excludes the root itself")
    func rootIsNotItsOwnDescendant() throws {
        let descendants = try #require(ProcessTree.descendants(of: getpid()))
        #expect(descendants.contains(getpid()) == false)
    }
}
