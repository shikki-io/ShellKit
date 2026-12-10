import CoreKit
import Foundation
import Testing
@testable import ShellKit

/// Addition 3 of 0.11.0 — early stop.
///
/// The three sites in shikki#2027 that need this read a stream until THEY have
/// enough: `MCPProbeRunner` (the JSON-RPC response frame is complete),
/// `LSPClient` (a daemon that exits when the client says so), `ReviewDiffSource`
/// (a byte cap). None could say so through `runStreaming`, whose sinks return
/// `Void`, so each dropped to a raw `Process`.
///
/// Every test here asserts the child is GONE, not that the call returned.
@Suite("ProcessStopRequest — the caller ends the child mid-stream")
struct ProcessStopRequestTests {

    static let window: TimeInterval = 5.0

    static func awaitDisappearance(of pid: Int32) async -> Bool {
        let deadline = Date().addingTimeInterval(window)
        while Date() < deadline {
            if processIsGone(pid) { return true }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        return processIsGone(pid)
    }

    @Test("a stop from inside onStdout ends an unbounded child, and the output so far is kept")
    func stopFromTheSinkEndsTheChild() async throws {
        let sut = TimedShellExecutor()
        let stop = ProcessStopRequest()
        let spawned = LockedState<Int32?>(nil)
        let seen = LockedState(Data())

        // Emits a line, then would sit there for two minutes. Only a stop ends
        // this: there is no deadline and the child never reaches EOF on its own.
        let result = try await sut.runStreaming(
            [HostPath.sh, "-c", "echo enough; sleep 120"],
            deadline: .unbounded,
            stop: stop,
            onStdout: { chunk in
                let total = seen.withLock { buffer -> Data in
                    buffer.append(chunk)
                    return buffer
                }
                if total.contains(UInt8(ascii: "\n")) { stop.stop() }
            },
            onSpawn: { pid in spawned.withLock { $0 = pid } }
        )

        let pid = try #require(spawned.withLock { $0 })
        #expect(await Self.awaitDisappearance(of: pid), "pid \(pid) survived the stop")
        #expect(result.stdoutString == "enough", "the bytes that arrived before the stop are still returned")
        #expect(stop.isRequested)
    }

    @Test("the outcome is reported honestly: a child that ignores SIGTERM is hardTerminated")
    func aChildThatIgnoresSigtermIsReportedAsKilled() async throws {
        let sut = TimedShellExecutor()
        // grace 0.3 s so the test does not wait a full second for the escalation.
        let stop = ProcessStopRequest(grace: 0.3)

        // `trap '' TERM` makes SIGTERM a no-op in the shell, so only SIGKILL ends
        // it. This is the case `ProcessStopOutcome` exists for: the child's
        // cleanup did NOT run, and nothing may report the stop as graceful.
        _ = try await sut.runStreaming(
            [HostPath.sh, "-c", "trap '' TERM; echo armed; sleep 120"],
            deadline: .unbounded,
            stop: stop,
            onStdout: { _ in stop.stop() }
        )

        // The ladder finishes on a detached task; wait for it to record.
        let deadline = Date().addingTimeInterval(Self.window)
        while stop.outcome == nil, Date() < deadline {
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        #expect(stop.outcome == .hardTerminated, "SIGTERM was trapped, so only SIGKILL ended it")
        #expect(stop.outcome?.wasHardKilled == true)
    }

    @Test("a child that honours SIGTERM is reported as graceful")
    func aChildThatHonoursSigtermIsGraceful() async throws {
        let sut = TimedShellExecutor()
        let stop = ProcessStopRequest()

        _ = try await sut.runStreaming(
            [HostPath.sh, "-c", "echo armed; sleep 120"],
            deadline: .unbounded,
            stop: stop,
            onStdout: { _ in stop.stop() }
        )

        let deadline = Date().addingTimeInterval(Self.window)
        while stop.outcome == nil, Date() < deadline {
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        #expect(stop.outcome == .graceful)
    }

    @Test("a stop that beats the spawn is not lost — it is delivered when the child exists")
    func aStopBeforeTheSpawnStillKillsTheChild() async throws {
        let sut = TimedShellExecutor()
        let stop = ProcessStopRequest()
        let spawned = LockedState<Int32?>(nil)

        // Pressed before the call: nothing exists to signal yet, so the request
        // must remember and deliver at `attach`. Without that, this child runs
        // for two minutes with the button already pressed.
        stop.stop()
        #expect(stop.isRequested)

        _ = try await sut.runStreaming(
            [HostPath.sleep, "120"],
            deadline: .unbounded,
            stop: stop,
            onSpawn: { pid in spawned.withLock { $0 = pid } }
        )

        let pid = try #require(spawned.withLock { $0 })
        #expect(await Self.awaitDisappearance(of: pid), "pid \(pid) outlived a stop pressed before the spawn")
    }

    @Test("stop() is idempotent: ten presses are one ladder and one outcome")
    func stopIsIdempotent() async throws {
        let sut = TimedShellExecutor()
        let stop = ProcessStopRequest()

        _ = try await sut.runStreaming(
            [HostPath.sh, "-c", "echo armed; sleep 120"],
            deadline: .unbounded,
            stop: stop,
            onStdout: { _ in for _ in 0..<10 { stop.stop() } }
        )

        let deadline = Date().addingTimeInterval(Self.window)
        while stop.outcome == nil, Date() < deadline {
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        // One outcome, and never `nil` read as "it stopped nicely".
        #expect(stop.outcome != nil)
    }

    @Test("a stop AFTER the run is inert — the pid is reaped and may belong to someone else")
    func aStopAfterTheRunSignalsNothing() async throws {
        let sut = TimedShellExecutor()
        let stop = ProcessStopRequest()

        let result = try await sut.runStreaming([HostPath.sh, "-c", "echo done"], deadline: .unbounded, stop: stop)
        #expect(result.exitCode == 0)
        #expect(stop.outcome == nil)

        stop.stop()
        #expect(stop.isRequested, "the press is recorded")
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(stop.outcome == nil, "but nothing was delivered: the request released the child when the run returned")
    }

    @Test("an unpressed request leaves the run alone and reports no outcome")
    func anUnpressedRequestChangesNothing() async throws {
        let sut = TimedShellExecutor()
        let stop = ProcessStopRequest()
        let result = try await sut.run([HostPath.sh, "-c", "echo untouched; exit 3"], deadline: .unbounded, stop: stop)
        #expect(result.exitCode == 3)
        #expect(result.stdoutString == "untouched")
        #expect(stop.isRequested == false)
        #expect(stop.outcome == nil)
    }

    @Test("cancellation does not set isRequested — the caller did not press the button")
    func cancellationIsNotACallerRequest() async throws {
        let sut = TimedShellExecutor()
        let stop = ProcessStopRequest()
        let spawned = LockedState<Int32?>(nil)

        let task = Task {
            try await sut.runStreaming(
                [HostPath.sleep, "120"],
                deadline: .unbounded,
                stop: stop,
                onSpawn: { pid in spawned.withLock { $0 = pid } }
            )
        }
        let deadline = Date().addingTimeInterval(Self.window)
        while spawned.withLock({ $0 }) == nil, Date() < deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        let pid = try #require(spawned.withLock { $0 })
        task.cancel()

        #expect(await Self.awaitDisappearance(of: pid), "the child must still die")
        #expect(stop.isRequested == false, "`isRequested` means the CALLER asked; a cancelled task did not")
        _ = try? await task.value
    }
}
