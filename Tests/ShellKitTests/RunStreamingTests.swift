import CoreKit
import Foundation
import Testing

@testable import ShellKit

/// `runStreaming` exists because `run` buffers until exit, which forced every
/// caller needing live output onto a raw `Process` — losing the timeout, the
/// SIGTERM/SIGKILL escalation, the concurrency cap and the pipe-deadlock
/// fixes. kagami's `GoScopeRunner` names this API in a source comment as the
/// missing primitive.
///
/// These tests pin the property that makes it worth having: chunks arrive
/// BEFORE the process exits. A streaming API that delivers everything at the
/// end is `run` with extra steps.
@Suite("TimedShellExecutor.runStreaming")
struct RunStreamingTests {

    /// THE POINT. Three lines, a beat apart. If the first chunk only lands
    /// after exit, this is not streaming.
    @Test("stdout chunks arrive before the process exits")
    func chunksArriveDuringTheRun() async throws {
        let firstChunkAt = LockedState<Date?>(nil)
        let exec = TimedShellExecutor()

        let result = try await exec.runStreaming(
            ["sh", "-c", "echo one; sleep 0.4; echo two"],
            timeout: 10,
            onStdout: { _ in firstChunkAt.withLock { if $0 == nil { $0 = Date() } } }
        )
        let finishedAt = Date()

        let first = try #require(firstChunkAt.withLock { $0 })
        #expect(result.exitCode == 0)
        #expect(
            finishedAt.timeIntervalSince(first) > 0.2,
            "the first chunk must land well before exit — otherwise this is buffering, not streaming"
        )
    }

    /// Streaming must not cost the caller the buffer; `GoScopeRunner` needs
    /// BOTH (live re-emit AND counts parsed from the whole output).
    @Test("the full output is still returned alongside the live chunks")
    func bufferIsStillReturned() async throws {
        let streamed = LockedState(Data())
        let exec = TimedShellExecutor()

        let result = try await exec.runStreaming(
            ["sh", "-c", "printf 'alpha\\nbeta\\n'"],
            timeout: 10,
            onStdout: { chunk in streamed.withLock { $0.append(chunk) } }
        )

        #expect(result.stdoutString.contains("alpha"))
        #expect(result.stdoutString.contains("beta"))
        let live = String(data: streamed.withLock { $0 }, encoding: .utf8) ?? ""
        #expect(live.contains("alpha") && live.contains("beta"), "the sink saw the same bytes")
    }

    @Test("stderr streams independently of stdout")
    func stderrStreamsToo() async throws {
        let err = LockedState(Data())
        let exec = TimedShellExecutor()

        let result = try await exec.runStreaming(
            ["sh", "-c", "printf 'oops\\n' 1>&2"],
            timeout: 10,
            onStderr: { chunk in err.withLock { $0.append(chunk) } }
        )

        #expect(result.stderrString.contains("oops"))
        #expect((String(data: err.withLock { $0 }, encoding: .utf8) ?? "").contains("oops"))
    }

    /// The whole reason to be in ShellKit rather than a raw `Process`: the
    /// timeout still applies. A streaming call that could hang forever would
    /// be strictly worse than what it replaces.
    @Test("the timeout still kills a streaming process")
    func timeoutStillApplies() async throws {
        let exec = TimedShellExecutor()
        await #expect(throws: ShellError.self) {
            _ = try await exec.runStreaming(["sh", "-c", "sleep 30"], timeout: 0.5)
        }
    }

    @Test("no sinks behaves exactly like run")
    func sinklessIsPlainRun() async throws {
        let exec = TimedShellExecutor()
        let result = try await exec.runStreaming(["sh", "-c", "echo plain"], timeout: 10)
        #expect(result.exitCode == 0)
        #expect(result.stdoutString == "plain")
    }

    /// The regression anchor for the protocol default that ignores the sinks.
    /// A call through `any ShellExecutorProtocol` must reach the real executor's
    /// `runStreaming(_:options:)` — not the default that delegates to `run` and
    /// drops both sinks. Before the fix this returned exit code 0 with no live
    /// output; the sinks were never called.
    @Test("the protocol call streams both sinks through the real executor")
    func protocolCallStreamsBothSinks() async throws {
        let exec: any ShellExecutorProtocol = TimedShellExecutor()
        let out = LockedState(Data())
        let err = LockedState(Data())

        let result = try await exec.runStreaming(
            ["sh", "-c", "printf 'alpha\\n'; printf 'oops\\n' 1>&2"],
            options: ShellStreamOptions(
                timeout: 10,
                onStdout: { chunk in out.withLock { $0.append(chunk) } },
                onStderr: { chunk in err.withLock { $0.append(chunk) } }
            )
        )

        #expect(result.exitCode == 0)
        #expect(
            (String(data: out.withLock { $0 }, encoding: .utf8) ?? "").contains("alpha"),
            "the stdout sink must receive the bytes"
        )
        #expect(
            (String(data: err.withLock { $0 }, encoding: .utf8) ?? "").contains("oops"),
            "the stderr sink must receive the bytes"
        )
    }
}

/// A conformer that implements ONLY `run` — the shape every existing test
/// double in the fleet has (`ParityStubExecutor`, `StubShellExecutor`,
/// `StubResolvedBinaryExecutor`, …).
///
/// Before the default implementation this did not COMPILE: adding
/// `runStreaming` to the protocol was a source-breaking change delivered
/// inside a `from: "0.1.0"` range those consumers already accept.
private struct LegacyConformer: ShellExecutorProtocol {
    func run(
        _ args: [String], cwd: String?, env: [String: String]?,
        timeout: TimeInterval, stdin: Data?
    ) async throws -> ShellCommandResult {
        ShellCommandResult(
            exitCode: 0, stdout: Data("legacy".utf8), stderr: Data(), duration: 0)
    }
}

@Suite("ShellExecutorProtocol — existing conformers keep compiling")
struct LegacyConformerTests {

    /// The regression anchor for the source break. If `runStreaming` ever
    /// becomes a bare requirement again, this file stops compiling — which is
    /// exactly the failure the fleet would hit.
    @Test("a conformer implementing only run() still satisfies the protocol")
    func legacyConformerStillConforms() async throws {
        let exec: any ShellExecutorProtocol = LegacyConformer()
        let result = try await exec.run(["true"], cwd: nil, env: nil, timeout: 1, stdin: nil)
        #expect(result.stdoutString == "legacy")
    }

    /// The default ignores the sinks and delegates — correct for a test
    /// double, which has no live output to emit.
    @Test("the default runStreaming delegates to run and never calls the sinks")
    func defaultStreamingDelegates() async throws {
        let exec: any ShellExecutorProtocol = LegacyConformer()
        let sinkCalled = LockedState(false)
        let result = try await exec.runStreaming(
            ["true"],
            options: ShellStreamOptions(timeout: 1, onStdout: { _ in sinkCalled.withLock { $0 = true } }))
        #expect(result.stdoutString == "legacy")
        #expect(!sinkCalled.withLock { $0 }, "a non-streaming conformer must not pretend to stream")
    }
}

/// The asymmetry is load-bearing: `TimedShellExecutor.run` delegates DOWN to
/// `runStreaming`, while the protocol default delegates UP to `run`. If the
/// default were ever "fixed" to match the executor's direction it would call
/// itself, and this test would hang rather than fail — so it is pinned with a
/// real call through the default on a conformer that has no streaming of its
/// own.
extension LegacyConformerTests {

    @Test("the default fallback terminates instead of recursing")
    func defaultDoesNotRecurse() async throws {
        let exec: any ShellExecutorProtocol = LegacyConformer()
        let result = try await exec.runStreaming(["true"], options: ShellStreamOptions(timeout: 1))
        #expect(result.stdoutString == "legacy", "the default must reach run(), not itself")
    }
}
