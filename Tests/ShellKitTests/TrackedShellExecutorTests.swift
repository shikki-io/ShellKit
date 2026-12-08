import Foundation
import Testing
@testable import ShellKit

/// Records the order of register and unregister calls.
private actor RecordingTracker: ProcessTracking {
    private(set) var events: [String] = []

    func register(pid: Int32) async { events.append("register") }
    func unregister(pid: Int32) async { events.append("unregister") }
}

@Suite("TrackedShellExecutor")
struct TrackedShellExecutorTests {

    private func sh(_ script: String) -> [String] { [HostPath.sh, "-c", script] }

    @Test("a nil stdin gives the child /dev/null, not an inherited descriptor")
    func nilStdinIsTheNullDevice() async throws {
        let executor = TrackedShellExecutor(tracker: RecordingTracker())

        let result = try await executor.run(
            sh("if [ /dev/stdin -ef /dev/null ]; then echo null; else echo inherited; fi"),
            cwd: nil, env: nil, timeout: 10, stdin: nil)

        #expect(String(bytes: result.stdout, encoding: .utf8) == "null\n")
    }

    @Test("the child is registered once, then released after it exits")
    func registersThenUnregisters() async throws {
        let tracker = RecordingTracker()

        _ = try await TrackedShellExecutor(tracker: tracker).run(
            sh("exit 0"), cwd: nil, env: nil, timeout: 10, stdin: nil)

        #expect(await tracker.events == ["register", "unregister"])
    }

    @Test("a non-zero exit is passed through and the child is still released")
    func resultPassesThrough() async throws {
        let tracker = RecordingTracker()

        let result = try await TrackedShellExecutor(tracker: tracker).run(
            sh("echo out; exit 3"), cwd: nil, env: nil, timeout: 10, stdin: nil)

        #expect(result.exitCode == 3)
        #expect(String(bytes: result.stdout, encoding: .utf8) == "out\n")
        #expect(await tracker.events == ["register", "unregister"])
    }

    @Test("a timeout throws and the child is still released")
    func timeoutStillReleases() async throws {
        let tracker = RecordingTracker()
        let executor = TrackedShellExecutor(tracker: tracker)

        await #expect {
            _ = try await executor.run(
                [HostPath.sleep, "30"], cwd: nil, env: nil, timeout: 1, stdin: nil)
        } throws: { error in
            if case ShellError.timeout = error { return true }
            return false
        }

        #expect(await tracker.events == ["register", "unregister"])
    }

    @Test("a launch failure throws and nothing is registered")
    func launchFailureRegistersNothing() async throws {
        let tracker = RecordingTracker()
        let executor = TrackedShellExecutor(tracker: tracker)

        await #expect(throws: (any Error).self) {
            _ = try await executor.run(
                [HostPath.sh + ".missing"], cwd: nil, env: nil, timeout: 5, stdin: nil)
        }

        #expect(await tracker.events.isEmpty)
    }
}
