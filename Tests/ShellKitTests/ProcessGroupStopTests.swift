import CoreKit
import Foundation
import Testing
@testable import ShellKit

@Suite("A stop reaches the whole process group, grandchildren included")
struct ProcessGroupStopTests {

    private static let stubbornGrandchild =
        "\(HostPath.sh) -c 'trap \"\" TERM; echo $$; exec \(HostPath.sleep) 60' & wait"

    private static func isAlive(_ pid: Int32) -> Bool {
        kill(pid, 0) == 0
    }

    private static func waitUntilGone(_ pid: Int32, within seconds: TimeInterval = 5) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while isAlive(pid), Date() < deadline {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return !isAlive(pid)
    }

    private static func reportedPid(_ captured: LockedState<Data>) -> Int32? {
        let text = String(data: captured.withLock { $0 }, encoding: .utf8) ?? ""
        return Int32(text.split(separator: "\n").first.map(String.init) ?? "")
    }

    @Test("a timeout kills a grandchild that ignores SIGTERM")
    func timeoutKillsStubbornGrandchild() async throws {
        let out = LockedState(Data())
        do {
            _ = try await TimedShellExecutor().runStreaming(
                [HostPath.sh, "-c", Self.stubbornGrandchild],
                timeout: 1,
                onStdout: { chunk in out.withLock { $0.append(chunk) } }
            )
            Issue.record("expected a timeout")
        } catch ShellError.timeout {}
        let grandchild = try #require(Self.reportedPid(out))
        #expect(await Self.waitUntilGone(grandchild))
        if Self.isAlive(grandchild) { kill(grandchild, SIGKILL) }
    }

    @Test("an explicit stop request kills the grandchild too")
    func explicitStopKillsGrandchild() async throws {
        let out = LockedState(Data())
        let request = ProcessStopRequest()
        let run = Task {
            try await TimedShellExecutor().runStreaming(
                [HostPath.sh, "-c", Self.stubbornGrandchild],
                cwd: nil, env: nil, deadline: .unbounded, stdin: nil, stop: request,
                onStdout: { chunk in out.withLock { $0.append(chunk) } }, onStderr: nil, onSpawn: nil
            )
        }
        while Self.reportedPid(out) == nil { try await Task.sleep(nanoseconds: 50_000_000) }
        let grandchild = try #require(Self.reportedPid(out))
        request.stop()
        _ = try? await run.value
        #expect(await Self.waitUntilGone(grandchild))
        if Self.isAlive(grandchild) { kill(grandchild, SIGKILL) }
    }

    @Test("cancelling the caller kills the grandchild too")
    func cancellationKillsGrandchild() async throws {
        let out = LockedState(Data())
        let run = Task {
            try await TimedShellExecutor().runStreaming(
                [HostPath.sh, "-c", Self.stubbornGrandchild],
                timeout: 60,
                onStdout: { chunk in out.withLock { $0.append(chunk) } }
            )
        }
        while Self.reportedPid(out) == nil { try await Task.sleep(nanoseconds: 50_000_000) }
        let grandchild = try #require(Self.reportedPid(out))
        run.cancel()
        _ = try? await run.value
        #expect(await Self.waitUntilGone(grandchild))
        if Self.isAlive(grandchild) { kill(grandchild, SIGKILL) }
    }

    @Test("a child that exits by itself leaves its background grandchild alone")
    func normalExitIsNotSwept() async throws {
        let result = try await TimedShellExecutor().runStreaming(
            [HostPath.sh, "-c", "\(HostPath.sleep) 30 >/dev/null 2>&1 & echo $!"],
            timeout: 10
        )
        let grandchild = try #require(Int32(result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(Self.isAlive(grandchild))
        kill(grandchild, SIGKILL)
    }

    @Test("the group signal is refused for a pid that is not its own group leader")
    func neverSignalsTheCallersGroup() {
        #expect(signalGroupIfLeader(getpid(), SIGCONT) == false)
        #expect(getpgrp() == getpgid(getpid()))
    }

    @Test("sweeping a group whose leader already exited still kills the members")
    func sweepAfterLeaderGone() async throws {
        let result = try await TimedShellExecutor().runStreaming(
            [HostPath.sh, "-c", "(trap '' TERM; exec \(HostPath.sleep) 60) & echo $$ $!"],
            timeout: 10
        )
        let ids = result.stdoutString.split(whereSeparator: \.isWhitespace).compactMap { Int32($0) }
        let leader = try #require(ids.first)
        let grandchild = try #require(ids.last)
        #expect(Self.isAlive(grandchild))
        sweepProcessGroup(leader)
        #expect(await Self.waitUntilGone(grandchild))
        if Self.isAlive(grandchild) { kill(grandchild, SIGKILL) }
    }
}
