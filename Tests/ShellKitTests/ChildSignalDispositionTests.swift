import Foundation
import Testing
@testable import ShellKit

/// A child starts from default signal dispositions, whatever this process had ignored when it was spawned.
@Suite("A spawned child starts with default signal dispositions", .serialized)
struct ChildSignalDispositionTests {

    private static let trapScript = "trap 'echo trapped' TERM; kill -TERM $$; echo after"

    @Test("a signal this process ignores is trappable in the child")
    func anIgnoredSignalIsDefaultInTheChild() async throws {
        let ignored = try #require(ignoreSignal(TerminalSignal.terminate))
        defer { ignored.restore() }

        let result = try await TimedShellExecutor().run(
            [HostPath.sh, "-c", Self.trapScript], cwd: nil, env: nil, timeout: 10, stdin: nil
        )

        #expect(result.stdoutString.contains("trapped"), "the child inherited the ignore: \(result.stdoutString)")
    }

    @Test("the ignore is back in this process once the child is spawned")
    func theIgnoreIsRestoredAfterTheSpawn() async throws {
        let ignored = try #require(ignoreSignal(TerminalSignal.terminate))
        defer { ignored.restore() }

        _ = try await TimedShellExecutor().run(
            [HostPath.sh, "-c", "exit 0"], cwd: nil, env: nil, timeout: 10, stdin: nil
        )

        #expect(isSignalIgnored(TerminalSignal.terminate))
    }

    @Test("a signal this process does not ignore is left alone by a spawn")
    func aSpawnLeavesOtherDispositionsAlone() async throws {
        #expect(!isSignalIgnored(TerminalSignal.windowChanged))

        _ = try await TimedShellExecutor().run(
            [HostPath.sh, "-c", "exit 0"], cwd: nil, env: nil, timeout: 10, stdin: nil
        )

        #expect(!isSignalIgnored(TerminalSignal.windowChanged))
    }
}
