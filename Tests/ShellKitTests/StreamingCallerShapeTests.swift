import CoreKit
import Foundation
import Testing
@testable import ShellKit

/// An executor that records the options it is handed and replays its sinks, so a test sees exactly what reached it.
private struct OptionsRecorder: ShellExecutorProtocol {
    let seen = LockedState<[ShellStreamOptions]>([])

    func run(_ args: [String], cwd: String?, env: [String: String]?, timeout: TimeInterval, stdin: Data?) async throws -> ShellCommandResult {
        ShellCommandResult(exitCode: 0, stdout: Data(), stderr: Data(), duration: 0)
    }

    func runStreaming(_ args: [String], options: ShellStreamOptions) async throws -> ShellCommandResult {
        seen.withLock { $0.append(options) }
        options.onStdout?(Data("out".utf8))
        options.onStderr?(Data("err".utf8))
        return ShellCommandResult(exitCode: 3, stdout: Data("done".utf8), stderr: Data(), duration: 0)
    }
}

@Suite("runStreaming through the protocol keeps the call shape it had before 0.13.0")
struct StreamingCallerShapeTests {

    @Test("every argument of the old shape reaches ShellStreamOptions")
    func everyFieldIsForwarded() async throws {
        let recorder = OptionsRecorder()
        let executor: any ShellExecutorProtocol = recorder
        let result = try await executor.runStreaming(
            ["tool", "--flag"],
            cwd: "work",
            env: ["KEY": "value"],
            timeout: 42,
            stdin: Data("input".utf8),
            onStdout: nil,
            onStderr: nil
        )
        let options = try #require(recorder.seen.withLock { $0.first })
        #expect(result.exitCode == 3)
        #expect(options.cwd == "work")
        #expect(options.env == ["KEY": "value"])
        #expect(options.timeout == 42)
        #expect(options.stdin == Data("input".utf8))
    }

    @Test("the sinks the caller passed are the ones the executor calls")
    func sinksArePassedThrough() async throws {
        let recorder = OptionsRecorder()
        let executor: any ShellExecutorProtocol = recorder
        let out = LockedState<[String]>([])
        let err = LockedState<[String]>([])
        _ = try await executor.runStreaming(
            ["tool"],
            cwd: nil,
            env: nil,
            timeout: 10,
            stdin: nil,
            onStdout: { chunk in if let text = String(data: chunk, encoding: .utf8) { out.withLock { $0.append(text) } } },
            onStderr: { chunk in if let text = String(data: chunk, encoding: .utf8) { err.withLock { $0.append(text) } } }
        )
        #expect(out.withLock { $0 } == ["out"])
        #expect(err.withLock { $0 } == ["err"])
    }

    @Test("a caller that passes neither sink still reaches the options form")
    func nilSinksAreAllowed() async throws {
        let recorder = OptionsRecorder()
        let executor: any ShellExecutorProtocol = recorder
        _ = try await executor.runStreaming(["tool"], cwd: nil, env: nil, timeout: 10, stdin: nil, onStdout: nil, onStderr: nil)
        let options = try #require(recorder.seen.withLock { $0.first })
        #expect(options.onStdout == nil)
        #expect(options.onStderr == nil)
    }

    @Test("on the concrete executor the call still reaches the real streaming implementation")
    func concreteExecutorStillStreams() async throws {
        let chunks = LockedState<[String]>([])
        let result = try await TimedShellExecutor().runStreaming(
            [HostPath.sh, "-c", "echo streamed"],
            cwd: nil,
            env: nil,
            timeout: 10,
            stdin: nil,
            onStdout: { chunk in if let text = String(data: chunk, encoding: .utf8) { chunks.withLock { $0.append(text) } } },
            onStderr: nil
        )
        #expect(result.exitCode == 0)
        #expect(chunks.withLock { $0 }.joined().contains("streamed"))
    }
}
