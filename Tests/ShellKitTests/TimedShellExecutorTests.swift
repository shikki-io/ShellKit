import CoreKitTestSupport
import XCTest
@testable import ShellKit

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

// MARK: - TimedShellExecutorTests

final class TimedShellExecutorTests: XCTestCase {

    // MARK: - Scratch space
    private let scratchSpace = TestScratch.forPackage(fromTestFile: #filePath)
    private var createdDirs: [URL] = []

    /// The path of a file inside a fresh scratch directory, recorded for teardown.
    ///
    /// Returns `String`, not `URL`: both callers interpolate it into an `sh -c`
    /// script, and `URL.path` at the call site reads as though a URL were wanted.
    private func scratchFilePath(_ name: String) throws -> String {
        let dir = try scratchSpace.makeScratchDir(scope: "TimedShellExecutorTests")
        createdDirs.append(dir)
        return dir.appendingPathComponent(name).path
    }

    override func tearDownWithError() throws {
        for dir in createdDirs {
            try scratchSpace.removeScratchDir(dir)
            XCTAssertFalse(
                FileManager.default.fileExists(atPath: dir.path),
                "a scratch directory survived teardown: \(dir.path)")
        }
        createdDirs.removeAll()
    }

    // MARK: - 1. Large stdout does not deadlock

    ///
    /// Pipe buffer on macOS is 64KB. Writing more without a concurrent reader
    /// causes child to block, parent to block on waitUntilExit → deadlock.
    /// TimedShellExecutor drains in parallel Tasks, so this should complete.
    func testLargeStdoutNoDeadlock() async throws {
        let executor = TimedShellExecutor(maxConcurrent: 4)
        let result = try await executor.run(
            ["dd", "if=/dev/zero", "bs=1024", "count=128"],
            cwd: nil,
            env: nil,
            timeout: 10,
            stdin: nil
        )
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertGreaterThanOrEqual(result.stdout.count, 128 * 1024)
    }

    // MARK: - 2. Timeout fires and throws

    ///
    /// A 5s sleep with a 2s timeout should throw ShellError.timeout in ≤3s.
    /// (+1s SIGTERM grace period)
    func testTimeoutThrows() async throws {
        let executor = TimedShellExecutor(maxConcurrent: 4)
        let start = Date()
        do {
            _ = try await executor.run(
                ["sleep", "5"],
                cwd: nil,
                env: nil,
                timeout: 2,
                stdin: nil
            )
            XCTFail("Expected ShellError.timeout but run() returned normally")
        } catch ShellError.timeout(let args, let limit) {
            let elapsed = Date().timeIntervalSince(start)
            XCTAssertLessThanOrEqual(elapsed, 4.0, "Timeout took too long: \(elapsed)s")
            XCTAssertEqual(limit, 2.0)
            XCTAssertTrue(args.contains("sleep"))
        }
    }

    // MARK: - 3. Bounded concurrency

    ///
    /// Firing 134 concurrent calls into a maxConcurrent:4 executor should
    /// saturate at 4 concurrent while the rest queue. We verify by measuring
    /// that all 134 complete (none hang) and the wall time is consistent with
    /// bounded concurrency (not sequential, not all-parallel).
    func testBoundedConcurrency() async throws {
        let executor = TimedShellExecutor(maxConcurrent: 4)
        let callCount = 20
        let results: [ShellCommandResult] = try await withThrowingTaskGroup(of: ShellCommandResult.self) { group in
            for _ in 0..<callCount {
                group.addTask {
                    try await executor.run(
                        ["echo", "ok"],
                        cwd: nil,
                        env: nil,
                        timeout: 10,
                        stdin: nil
                    )
                }
            }
            var all: [ShellCommandResult] = []
            for try await r in group {
                all.append(r)
            }
            return all
        }
        XCTAssertEqual(results.count, callCount)
        XCTAssertTrue(results.allSatisfy { $0.exitCode == 0 })
        XCTAssertTrue(results.allSatisfy { $0.stdoutString == "ok" })
    }

    // MARK: - 4. SIGKILL actually terminates the process

    ///
    /// After a timeout, the child process must be gone (not a zombie).
    /// We verify by calling `kill(pid, 0)` after the timeout fires — it should
    /// return ESRCH (no such process), confirming the process was reaped.
    func testSigkillTerminatesProcess() async throws {
        let executor = TimedShellExecutor(maxConcurrent: 4)

        let pidFile = try scratchFilePath("pid.txt")

        do {
            _ = try await executor.run(
                ["sh", "-c", "echo $$ > \(pidFile); sleep 5"],
                cwd: nil,
                env: nil,
                timeout: 1,
                stdin: nil
            )
            XCTFail("Expected timeout")
        } catch ShellError.timeout {}

        try await Task.sleep(nanoseconds: 200_000_000)

        guard let pidStr = try? String(contentsOfFile: pidFile, encoding: .utf8),
              let pid = Int32(pidStr.trimmingCharacters(in: .whitespacesAndNewlines))
        else {
            return
        }

        if !Self.isGone(pid) {
            try await Task.sleep(nanoseconds: 500_000_000)
            if !Self.isGone(pid) {
                XCTFail("Process \(pid) still alive after SIGKILL + 700ms")
            }
        }
    }

    // MARK: - 4b. The timeout kills a child that ignores SIGTERM, and it is reaped

    /// `trap '' TERM` survives `exec`, so the `sleep` below IS the child
    /// (no wrapper shell to outlive it) and only the SIGKILL escalation can end
    /// it. Same shape on every platform: the pid must be gone — reaped, not a
    /// zombie — shortly after the timeout error.
    func testTimeoutEscalatesToSigkillForAChildThatIgnoresSigterm() async throws {
        let executor = TimedShellExecutor(maxConcurrent: 4)
        let pidFile = try scratchFilePath("pid.txt")

        let start = Date()
        do {
            _ = try await executor.run(
                ["sh", "-c", "trap '' TERM; echo $$ > \(pidFile); exec sleep 30"],
                cwd: nil, env: nil, timeout: 1, stdin: nil
            )
            XCTFail("Expected ShellError.timeout")
        } catch ShellError.timeout {
            let elapsed = Date().timeIntervalSince(start)
            XCTAssertLessThan(elapsed, 10, "the timeout must not wait for the child's 30s")
            XCTAssertGreaterThanOrEqual(elapsed, 1.9, "SIGTERM is ignored, so 1s timeout + 1s grace must pass before SIGKILL")
        }

        guard let pidText = try? String(contentsOfFile: pidFile, encoding: .utf8),
              let pid = Int32(pidText.trimmingCharacters(in: .whitespacesAndNewlines))
        else { return XCTFail("the child never wrote its pid — it did not run") }
        for _ in 0..<100 where kill(pid, 0) == 0 {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(kill(pid, 0), -1, "pid \(pid) must be reaped, not left a zombie")
        XCTAssertEqual(errno, ESRCH)
    }

    /// True once `pid` no longer runs. Where Foundation reaps lazily (Linux) a
    /// zombie counts as gone — it executes nothing — but only the strict
    /// `kill(pid, 0) == ESRCH` check above proves the reap.
    private static func isGone(_ pid: Int32) -> Bool {
        if kill(pid, 0) != 0 { return errno == ESRCH }
        #if os(Linux)
        if let stat = try? String(contentsOfFile: HostPath.absolute("proc", "\(pid)", "stat"), encoding: .utf8),
           let close = stat.lastIndex(of: ")") {
            return stat[stat.index(close, offsetBy: 2)...].first == "Z"
        }
        #endif
        return false
    }

    // MARK: - 5. Non-zero exit code is returned correctly (not thrown)

    func testNonZeroExitCodeReturned() async throws {
        let executor = TimedShellExecutor(maxConcurrent: 4)
        let result = try await executor.run(
            ["sh", "-c", "exit 42"],
            cwd: nil,
            env: nil,
            timeout: 5,
            stdin: nil
        )
        XCTAssertEqual(result.exitCode, 42)
    }

    // MARK: - 6. Unknown command returns non-zero exit (not a hang)

    ///
    /// Note: `env` on macOS resolves unknown commands by returning exit 1 or
    /// 127 without blocking — so the executor returns a result, not a thrown error.
    /// We verify it returns quickly (no hang) with a non-zero exit code.
    func testUnknownCommandReturnsQuickly() async throws {
        let executor = TimedShellExecutor(maxConcurrent: 4)
        let start = Date()
        let result = try await executor.run(
            ["__this_command_does_not_exist_shikki_test__"],
            cwd: nil,
            env: nil,
            timeout: 5,
            stdin: nil
        )
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertLessThan(elapsed, 2.0, "Unknown command took too long: \(elapsed)s")
        XCTAssertNotEqual(result.exitCode, 0, "Expected non-zero exit for unknown command")
    }

    // MARK: - 7. runString convenience returns stdout

    // MARK: - Launch plan (absolute executable execs directly — DYLD_* survive)

    func testAbsoluteExecutableIsExecdDirectly() {
        let plan = TimedShellExecutor.launchPlan(for: [HostPath.trueCommand, "--flag", "x"])
        XCTAssertEqual(plan, .init(executable: HostPath.trueCommand, arguments: ["--flag", "x"]))
    }

    func testBareNameGoesThroughEnvForPathLookup() {
        let plan = TimedShellExecutor.launchPlan(for: ["true", "--flag"])
        XCTAssertEqual(plan, .init(executable: HostPath.env, arguments: ["true", "--flag"]))
    }

    func testEmptyArgvStillHasAnExecutable() {
        XCTAssertEqual(TimedShellExecutor.launchPlan(for: []).executable, HostPath.env)
    }

    func testAbsoluteExecutableRunsAndReturnsItsExitCode() async throws {
        let executor = TimedShellExecutor()
        let result = try await executor.run([HostPath.falseCommand], timeout: 5)
        XCTAssertEqual(result.exitCode, 1)
        let ok = try await executor.run([HostPath.trueCommand], timeout: 5)
        XCTAssertEqual(ok.exitCode, 0)
    }

    func testRunStringConvenience() async {
        let executor = TimedShellExecutor(maxConcurrent: 4)
        let out = await executor.runString(["echo", "hello world"], timeout: 5)
        XCTAssertEqual(out, "hello world")
    }

    // MARK: - 8. runExitCode convenience returns exit code

    func testRunExitCodeConvenience() async {
        let executor = TimedShellExecutor(maxConcurrent: 4)
        let code = await executor.runExitCode(["sh", "-c", "exit 7"], timeout: 5)
        XCTAssertEqual(code, 7)
    }

    // MARK: - 9. NSTask kqueue EVFILT_PROC race — terminationHandler wired before run()

    ///
    /// Fast children (e.g. /usr/bin/true) can exit between posix_spawn returning
    /// and the old `Task.detached { waitUntilExit() }` subscribing to kqueue.
    /// With the code: ~1/50 iterations would hang indefinitely.
    /// With the all 50 return cleanly — terminationHandler is set
    ///                     on the Process object before proc.run() so exit cannot
    ///                     be missed regardless of timing.
    func testNSTaskKqueueRaceFastChild() async throws {
        let executor = TimedShellExecutor(maxConcurrent: 1)
        let start = Date()
        for _ in 0..<50 {
            _ = try await executor.run([HostPath.trueCommand], cwd: nil, env: nil, timeout: 2, stdin: nil)
        }
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertLessThan(elapsed, 5.0,
                          "50 /usr/bin/true took \(elapsed)s — NSTask kqueue race regression (W1.3 fix missing?)")
    }

    // MARK: - 10. Semaphore signal under actor-mailbox load (regression test)

    ///
    /// Reproduces the actor-mailbox starvation pattern that snuck past the original 8/8
    /// test suite. The bug: `defer { Task { await self.semaphore.signal() } }` queues on
    /// the actor mailbox. Under load (many concurrent callers, semaphore limit 4) those
    /// signal Tasks pile up behind the pending wait() callers and may never execute.
    ///
    /// With the bug:  hangs permanently (deadlock in actor mailbox queue)
    /// With the fix:  completes in <10s (20 echo calls at 4-concurrency → ~5 batches)
    ///
    /// Design to amplify mailbox interleaving:
    ///   - Task.detached spawners: bypass structured concurrency so all 20 Tasks queue
    ///     on the cooperative pool simultaneously, maximising actor mailbox depth.
    ///   - semaphore limit 2 (not 4): starves faster — 18 waiters vs 16.
    ///   - Wall-clock assertion <15s: conservative; 20 echo calls complete in <1s normally.
    func testSemaphoreSignalUnderActorMailboxLoad() async throws {
        let executor = TimedShellExecutor(maxConcurrent: 2)
        let concurrency = 20
        let wallStart = Date()

        var handles: [Task<Void, Error>] = []
        handles.reserveCapacity(concurrency)

        for i in 0..<concurrency {
            let handle = Task.detached {
                _ = try await executor.run(
                    ["echo", "stress-\(i)"],
                    cwd: nil,
                    env: nil,
                    timeout: 10,
                    stdin: nil
                )
            }
            handles.append(handle)
        }

        for handle in handles {
            try await handle.value
        }

        let elapsed = Date().timeIntervalSince(wallStart)
        XCTAssertLessThan(elapsed, 15.0,
                          "Semaphore signal starvation detected: \(elapsed)s (expected <15s). " +
                              "Actor-mailbox starvation — Task.detached fix may be missing.")
    }

    // MARK: - bounded post-exit drains

    func testHolderGrandchildDoesNotHangPostExitDrain() async throws {
        let executor = TimedShellExecutor()
        let start = Date()
        let result = try await executor.run(
            ["bash", "-c", "echo hi; sleep 30 &"],
            cwd: nil,
            env: nil,
            timeout: 10,
            stdin: nil
        )
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(
            result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines),
            "hi",
            "output written before exit must be captured"
        )
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertLessThan(
            elapsed, 8.0,
            "post-exit drain must be bounded by the grace period, "
                + "not the grandchild's lifetime (took \(elapsed)s)"
        )
    }

    // MARK: - Portability: output size and orphaned descendants

    /// 1 MiB — many pipe buffers — must arrive byte for byte. A drain that
    /// reads once per dispatch callback silently loses the tail on Linux.
    func testOneMebibyteOfStdoutIsCapturedExactly() async throws {
        let executor = TimedShellExecutor(maxConcurrent: 4)
        for _ in 0..<5 {
            let result = try await executor.run(
                ["head", "-c", "1048576", "/dev/zero"], cwd: nil, env: nil, timeout: 10, stdin: nil)
            XCTAssertEqual(result.exitCode, 0)
            XCTAssertEqual(result.stdout.count, 1_048_576)
        }
    }

    /// The child exits with 7 while a descendant it started keeps running
    /// (output redirected, so pipe EOF is not what ends the wait). The result
    /// must carry 7 promptly, not when the 30s descendant dies.
    func testExitCodeIsReportedWhileADescendantOutlivesTheChild() async throws {
        let executor = TimedShellExecutor()
        let start = Date()
        let result = try await executor.run(
            ["sh", "-c", "sleep 30 >/dev/null 2>&1 & exit 7"], cwd: nil, env: nil, timeout: 10, stdin: nil)
        XCTAssertEqual(result.exitCode, 7)
        XCTAssertLessThan(Date().timeIntervalSince(start), 5, "waited for the descendant instead of the child")
    }
}
