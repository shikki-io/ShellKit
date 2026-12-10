import CoreKit
import Foundation
import Testing
@testable import ShellKit

/// The defect: `runStreaming` wrapped its body in
/// `withTaskCancellationHandler { … } onCancel: { }` with an **empty** handler,
/// and the comment inside it said there was "nothing extra to do here — the
/// timeout Task inside spawnAndWait will SIGKILL the process".
///
/// That is true only at the deadline. Cancel the Task and the child kept
/// running for the whole remaining `timeout`, with nothing holding its
/// reins — the caller had already walked away. `WorkspaceTopologyBuilder:467`
/// is the measured site: a cancelled topology scan left `git` children alive.
///
/// With an unbounded deadline (`ShellDeadline.unbounded`, added in the same
/// change) the leak stops being bounded by anything at all, which is why these
/// two land together: an unbounded run that cannot be cancelled is not a
/// feature, it is a way to leak a process for the life of the host.
///
/// Every test here asserts on the **pid**, not on the call returning. A child
/// is gone when the kernel says it cannot be signalled, and `kill(pid, 0)` is
/// the POSIX existence probe that asks exactly that.
@Suite("a cancelled run terminates its child")
struct RunCancellationTests {

    /// How long to wait for a killed pid to disappear. SIGTERM delivery plus
    /// reaping is milliseconds; this is generous enough for a loaded machine
    /// and bounded so the test itself can never be the hang.
    static let disappearanceWindow: TimeInterval = 5.0

    /// Poll `kill(pid, 0)` until the pid is unsignallable, or the window ends.
    ///
    /// - Returns: `true` when the child is gone.
    static func awaitDisappearance(of pid: Int32) async -> Bool {
        let deadline = Date().addingTimeInterval(disappearanceWindow)
        while Date() < deadline {
            if processIsGone(pid) { return true }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        return processIsGone(pid)
    }

    @Test("cancelling the task kills the child instead of leaving it to the deadline")
    func cancellationKillsTheChild() async throws {
        let sut = TimedShellExecutor()
        let spawned = LockedState<Int32?>(nil)

        let task = Task {
            try await sut.runStreaming(
                [HostPath.sleep, "120"],
                timeout: 300,
                onSpawn: { pid in spawned.withLock { $0 = pid } }
            )
        }

        // Wait for the spawn, so cancelling cannot race the launch.
        let pid = try #require(await Self.awaitSpawn(spawned), "the child never reported a pid")
        #expect(kill(pid, 0) == 0, "the child should be alive before the cancel")

        task.cancel()

        #expect(
            await Self.awaitDisappearance(of: pid),
            """
            pid \(pid) is STILL ALIVE \(Self.disappearanceWindow)s after the task was cancelled.
            `onCancel` must stop the child: SIGTERM, grace, then SIGKILL.
            """
        )
        _ = try? await task.value
    }

    @Test("cancelling an UNBOUNDED run kills the child — there is no deadline to fall back on")
    func cancellationKillsAnUnboundedChild() async throws {
        let sut = TimedShellExecutor()
        let spawned = LockedState<Int32?>(nil)

        let task = Task {
            try await sut.runStreaming(
                [HostPath.sleep, "120"],
                deadline: .unbounded,
                onSpawn: { pid in spawned.withLock { $0 = pid } }
            )
        }

        let pid = try #require(await Self.awaitSpawn(spawned), "the child never reported a pid")
        task.cancel()

        #expect(
            await Self.awaitDisappearance(of: pid),
            "pid \(pid) outlived the cancel of an unbounded run — nothing else would ever have stopped it"
        )
        _ = try? await task.value
    }

    @Test("a cancelled run reports the cancellation rather than a result it did not finish")
    func cancellationSurfacesAsCancellationError() async throws {
        let sut = TimedShellExecutor()
        let spawned = LockedState<Int32?>(nil)

        let task = Task {
            try await sut.runStreaming(
                [HostPath.sleep, "120"],
                deadline: .unbounded,
                onSpawn: { pid in spawned.withLock { $0 = pid } }
            )
        }
        _ = await Self.awaitSpawn(spawned)
        task.cancel()

        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test("a run that is never cancelled still returns its result")
    func theUncancelledPathIsUnchanged() async throws {
        let sut = TimedShellExecutor()
        let result = try await sut.runStreaming([HostPath.sh, "-c", "echo kept"], timeout: 10)
        #expect(result.exitCode == 0)
        #expect(result.stdoutString == "kept")
    }

    /// Wait for `onSpawn` to report, bounded.
    static func awaitSpawn(_ box: LockedState<Int32?>) async -> Int32? {
        let deadline = Date().addingTimeInterval(disappearanceWindow)
        while Date() < deadline {
            if let pid = box.withLock({ $0 }) { return pid }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return box.withLock { $0 }
    }
}
