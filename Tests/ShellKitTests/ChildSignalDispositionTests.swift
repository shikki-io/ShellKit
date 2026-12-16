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
}
