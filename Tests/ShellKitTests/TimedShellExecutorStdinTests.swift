import Foundation
import Testing
@testable import ShellKit

@Suite("TimedShellExecutor — a nil stdin is the null device")
struct TimedShellExecutorStdinTests {

    @Test("a child launched with stdin: nil reads /dev/null")
    func nilStdinIsNullDevice() async throws {
        let sut = TimedShellExecutor()
        let result = try await sut.run(
            [HostPath.sh, "-c", "if [ /dev/stdin -ef /dev/null ]; then echo null; else echo inherited; fi"],
            cwd: nil, env: nil, timeout: 10, stdin: nil
        )
        #expect(result.exitCode == 0)
        #expect(result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines) == "null")
    }

    @Test("a child that reads stdin to EOF returns at once instead of waiting for the deadline")
    func readToEOFReturnsImmediately() async throws {
        let sut = TimedShellExecutor()
        let started = Date()
        let result = try await sut.run([HostPath.cat], cwd: nil, env: nil, timeout: 10, stdin: nil)
        #expect(result.exitCode == 0)
        #expect(result.stdoutString.isEmpty)
        #expect(Date().timeIntervalSince(started) < 5)
    }

    @Test("explicit stdin data still reaches the child")
    func explicitStdinStillDelivered() async throws {
        let sut = TimedShellExecutor()
        let result = try await sut.run(
            [HostPath.cat], cwd: nil, env: nil, timeout: 10, stdin: Data("payload".utf8)
        )
        #expect(result.stdoutString == "payload")
    }
}
