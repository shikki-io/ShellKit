import CoreKit
import Foundation
import Testing
@testable import ShellKit

@Suite("TimedShellExecutor.runStreaming — onSpawn reports the child's pid at launch")
struct RunStreamingOnSpawnTests {

    @Test("onSpawn fires once, before exit, with the pid of the child that ran")
    func onSpawnReportsTheChildPid() async throws {
        let sut = TimedShellExecutor()
        let reported = LockedState<[Int32]>([])
        let result = try await sut.runStreaming(
            [HostPath.sh, "-c", "echo $$"],
            timeout: 10,
            onSpawn: { pid in reported.withLock { $0.append(pid) } }
        )
        let pids = reported.withLock { $0 }
        #expect(result.exitCode == 0)
        #expect(pids.count == 1)
        let childPid = try #require(Int32(result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(pids.first == childPid)
    }

    @Test("onSpawn fires while the child is still running")
    func onSpawnFiresBeforeExit() async throws {
        let sut = TimedShellExecutor()
        let aliveAtSpawn = LockedState<Bool?>(nil)
        _ = try await sut.runStreaming(
            [HostPath.sleep, "1"],
            timeout: 10,
            onSpawn: { pid in aliveAtSpawn.withLock { $0 = kill(pid, 0) == 0 } }
        )
        #expect(aliveAtSpawn.withLock { $0 } == true)
    }

    @Test("a launch that fails never calls onSpawn")
    func failedLaunchDoesNotCallOnSpawn() async {
        let sut = TimedShellExecutor()
        let called = LockedState(false)
        _ = try? await sut.runStreaming(
            ["/nonexistent/binary-for-onspawn-test"],
            timeout: 5,
            onSpawn: { _ in called.withLock { $0 = true } }
        )
        #expect(called.withLock { $0 } == false)
    }
}
