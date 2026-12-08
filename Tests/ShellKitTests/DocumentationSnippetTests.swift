//
//  DocumentationSnippetTests.swift
//  ShellKitTests
//
//  THE SNIPPETS IN `ShellKit.docc` ARE THESE SNIPPETS.
//
//  A documentation example that does not compile is a lie, and one that
//  compiled when it was written is a lie with a delay on it. So every fenced
//  `swift` block in the catalog is pasted from a function in this file, and
//  `DocumentationFencesMatchTheCompiledSnippetsTests` fails the build if the
//  two ever drift apart.
//
//  That ratchet is the reason the bodies below are written the way a CONSUMER
//  would write them rather than the way a test would: no `#expect` inside a
//  snippet function, no test-only helper, nothing a reader would have to
//  mentally delete. Each snippet is the code the doc shows, and the `@Test`
//  that calls it adds the assertions.
//
//  Why not DocC `@Snippet`: the `Snippets/` directory is built by
//  swift-docc-plugin, and this package deliberately has one dependency
//  (CoreKit). See the PR body — the fence ratchet buys the same guarantee
//  without a second dependency in every consumer's resolution.
//

import CoreKit
import CoreKitTestSupport
import Foundation
import Testing
@testable import ShellKit

// MARK: - The snippets, exactly as the catalog shows them

/// Each function here is one documentation example. The body is what appears
/// between the fences in `ShellKit.docc`, dedented by one level.
enum DocSnippet {

    // MARK: TrackedShellExecutor — keep a ledger of live children

    static func trackingChildren() async throws -> [String] {
        // Your ledger: a supervisor, a health check, anything that must know
        // which children are alive.
        actor Ledger: ProcessTracking {
            private(set) var events: [String] = []
            func register(pid: Int32) { events.append("register \(pid)") }
            func unregister(pid: Int32) { events.append("unregister \(pid)") }
        }

        let ledger = Ledger()
        let executor = TrackedShellExecutor(tracker: ledger)
        _ = try await executor.run([HostPath.echo, "hello"], cwd: nil, env: nil, timeout: 5, stdin: nil)
        return await ledger.events
    }

    // MARK: TimedShellExecutor.run — capture a command's output

    static func capturingOutput() async throws -> String {
        let executor = TimedShellExecutor()
        let result = try await executor.run([HostPath.echo, "hello"], timeout: 5)
        return result.stdoutString
    }

    // MARK: runStreaming + onSpawn — stream a long build

    static func streamingALongBuild() async throws -> (lines: [String], pid: Int32?) {
        let executor = TimedShellExecutor()
        let lines = LockedState<[String]>([])
        let pid = LockedState<Int32?>(nil)

        _ = try await executor.runStreaming(
            [HostPath.sh, "-c", "echo configuring; echo compiling; echo linking"],
            deadline: .after(600),
            onStdout: { chunk in
                let text = String(bytes: chunk, encoding: .utf8) ?? ""
                lines.withLock { $0.append(contentsOf: text.split(separator: "\n").map(String.init)) }
            },
            onSpawn: { spawned in pid.withLock { $0 = spawned } }
        )

        return (lines.withLock { $0 }, pid.withLock { $0 })
    }

    // MARK: runBlocking — the synchronous bridge

    static func synchronousBridge() throws -> Int32 {
        // No `await` to be had here: a synchronous `main`, a `deinit`, an
        // AppKit action. `runBlocking` parks THIS thread until the child exits.
        let result = try TimedShellExecutor.runBlocking([HostPath.echo, "ready"], timeout: 5)
        return result.exitCode
    }

    // MARK: ShellDeadline.unbounded — a run with no deadline

    static func noDeadline() async throws -> Int32 {
        let executor = TimedShellExecutor()
        // `.unbounded` removes the deadline and NOTHING else: the drain still
        // runs in parallel, and cancelling the task still stops the child.
        let result = try await executor.run([HostPath.sleep, "0.2"], deadline: .unbounded)
        return result.exitCode
    }

    // MARK: ProcessStopRequest — stop the child mid-stream

    static func stoppingEarly() async throws -> (captured: String, stopped: Bool) {
        let executor = TimedShellExecutor()
        let stop = ProcessStopRequest()

        let result = try await executor.runStreaming(
            [HostPath.sh, "-c", "echo header; sleep 30"],
            deadline: .unbounded,
            stop: stop,
            onStdout: { _ in
                // The header is all this caller wanted. `stop()` is
                // non-blocking by contract, so calling it from the sink is
                // safe — it presses the button and returns.
                stop.stop()
            }
        )

        // `isRequested` is set synchronously by `stop()`. `outcome` is NOT:
        // the SIGTERM/SIGKILL ladder runs in a detached task, so it may still
        // be nil here. Read it for logging, never to branch on right away.
        return (result.stdoutString, stop.isRequested)
    }

    // MARK: DetachedProcess — a child that outlives the caller

    static func detachedDaemon(logFile: URL) throws -> (pid: Int32, outcome: ProcessStopOutcome) {
        let daemon = try DetachedProcess(
            [HostPath.sh, "-c", "echo started; sleep 30"],
            output: .file(logFile)
        )
        let pid = daemon.processIdentifier
        // Nothing waits for it. Returning from this scope does not reap it.
        return (pid, daemon.terminate())
    }

    // MARK: InteractiveProcess — a REPL or language server you talk to

    static func talkingToAREPL() throws -> String? {
        let repl = try InteractiveProcess(executablePath: HostPath.cat)
        defer { _ = repl.terminate() }

        try repl.sendLine("ping")
        return repl.readLineString(deadline: Date().addingTimeInterval(5))
    }

    // MARK: HostPath — a platform-correct absolute path

    static func findingTheExecutable() async throws -> String {
        // `HostPath` is the typed table; an already-absolute `args[0]` is
        // exec'd directly, so nothing has to guess where `sh` lives.
        let args = [HostPath.sh, "-c", "echo hello"]
        let result = try await TimedShellExecutor().run(args, timeout: 5)
        return result.stdoutString
    }

    // MARK: TerminalProcess — a child that owns the terminal

    static func childOwnsTheTerminal() async throws -> Int32 {
        // fd 0, 1 and 2 are THIS process's. The child draws on the operator's
        // screen and reads their keys; nothing is captured.
        let result = try await TerminalProcess.run([HostPath.sh, "-c", "exit 3"])
        return result.exitCode
    }
}

// MARK: - The snippets actually run

@Suite("Documentation snippets — every catalog example runs and returns what the doc claims")
struct DocumentationSnippetTests {

    private let scratchSpace = TestScratch.forPackage(fromTestFile: #filePath)

    @Test("a tracked run registers the child's pid and releases the same one")
    func trackingChildrenWorks() async throws {
        let events = try await DocSnippet.trackingChildren()
        let pid = try #require(events.first?.split(separator: " ").last)
        #expect(events == ["register \(pid)", "unregister \(pid)"])
    }

    @Test("capturing a command's output returns its stdout")
    func capturingOutputWorks() async throws {
        let stdout = try await DocSnippet.capturingOutput()
        #expect(stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "hello")
    }

    @Test("streaming a long build delivers every line to the sink and reports the pid")
    func streamingWorks() async throws {
        let (lines, pid) = try await DocSnippet.streamingALongBuild()
        #expect(lines.filter { !$0.isEmpty } == ["configuring", "compiling", "linking"])
        #expect((pid ?? 0) > 0)
    }

    // NOT async, deliberately: `runBlocking` parks the calling thread, and the
    // doc says so. Parking a cooperative-pool thread is the misuse the article
    // warns about, so the example may not be demonstrated from one.
    @Test("the synchronous bridge returns the child's exit code without an await")
    func synchronousBridgeWorks() throws {
        #expect(try DocSnippet.synchronousBridge() == 0)
    }

    @Test("an unbounded run still completes and still returns an exit code")
    func noDeadlineWorks() async throws {
        #expect(try await DocSnippet.noDeadline() == 0)
    }

    @Test("stopping from the sink ends a child that would have run for 30 seconds")
    func stoppingEarlyWorks() async throws {
        let started = Date()
        let (captured, stopped) = try await DocSnippet.stoppingEarly()
        // The proof is the clock: `sleep 30` did not run its course.
        #expect(Date().timeIntervalSince(started) < 20)
        #expect(stopped)
        // The bytes produced before the stop are still returned.
        #expect(captured.trimmingCharacters(in: .whitespacesAndNewlines) == "header")
    }

    @Test("a detached child gets a real pid and its output lands in the given file")
    func detachedDaemonWorks() throws {
        let dir = try scratchSpace.makeScratchDir(scope: "DocumentationSnippetTests")
        defer { try? scratchSpace.removeScratchDir(dir) }
        let logFile = dir.appendingPathComponent("daemon.log")
        let (pid, outcome) = try DocSnippet.detachedDaemon(logFile: logFile)
        #expect(pid > 0)
        #expect(outcome == .graceful || outcome == .hardTerminated || outcome == .alreadyExited)
        #expect(FileManager.default.fileExists(atPath: logFile.path))
    }

    @Test("a REPL echoes the line it was sent")
    func replWorks() throws {
        let reply = try DocSnippet.talkingToAREPL()
        #expect(reply?.trimmingCharacters(in: .whitespacesAndNewlines) == "ping")
    }

    @Test("a HostPath argv runs without anyone hardcoding /bin/sh")
    func findingTheExecutableWorks() async throws {
        let out = try await DocSnippet.findingTheExecutable()
        #expect(out.trimmingCharacters(in: .whitespacesAndNewlines) == "hello")
    }

    @Test("a terminal-attached child reports its exit code as a result, not an error")
    func terminalWorks() async throws {
        #expect(try await DocSnippet.childOwnsTheTerminal() == 3)
    }
}
