import CoreKit
import Foundation
import Testing
@testable import ShellKit

@Suite("TimedShellExecutor.runBlocking — the synchronous bridge on the shared spawn core")
struct RunBlockingTests {

    @Test("captures stdout and the exit code from a synchronous caller")
    func capturesStdoutAndExitCode() throws {
        let result = try TimedShellExecutor.runBlocking([HostPath.sh, "-c", "echo hello; exit 3"], timeout: 10)
        #expect(result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines) == "hello")
        #expect(result.exitCode == 3)
    }

    @Test("a nil stdin is /dev/null, like the async path")
    func nilStdinIsNullDevice() throws {
        let result = try TimedShellExecutor.runBlocking(
            [HostPath.sh, "-c", "if [ /dev/stdin -ef /dev/null ]; then echo null; else echo inherited; fi"],
            timeout: 10
        )
        #expect(result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines) == "null")
    }

    @Test("a child that outlives the deadline is killed and the call throws timeout")
    func deadlineKillsAndThrows() {
        let started = Date()
        #expect(throws: ShellError.self) {
            _ = try TimedShellExecutor.runBlocking([HostPath.sleep, "30"], timeout: 1)
        }
        #expect(Date().timeIntervalSince(started) < 10)
    }

    @Test("onSpawn reports the child's pid")
    func onSpawnReportsPid() throws {
        let reported = LockedState<Int32?>(nil)
        let result = try TimedShellExecutor.runBlocking(
            [HostPath.sh, "-c", "echo $$"], timeout: 10, onSpawn: { pid in reported.withLock { $0 = pid } }
        )
        #expect(reported.withLock { $0 } == Int32(result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    @Test("stderr beyond a pipe buffer does not deadlock the synchronous caller")
    func largeStderrDoesNotDeadlock() throws {
        let result = try TimedShellExecutor.runBlocking(
            [HostPath.sh, "-c", "head -c 200000 /dev/zero | tr '\\\\0' x >&2; echo done"], timeout: 20
        )
        #expect(result.exitCode == 0)
        #expect(result.stdoutString.contains("done"))
        #expect(result.stderr.count >= 200_000)
    }
}
