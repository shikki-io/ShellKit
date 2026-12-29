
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

    // MARK: TrackedShellExecutor — keep a persistent ledger

    static func keepingALedger(directory: URL) async throws -> ProcessLedgerEntry? {
        struct Forget: ProcessTracking {
            func register(pid: Int32) {}
            func unregister(pid: Int32) {}
        }

        let ledger = FileProcessLedger(directory: directory)
        let executor = TrackedShellExecutor(
            tracker: Forget(),
            ledger: ledger,
            owner: ProcessOwner(lane: "build", spec: "docs"),
            verb: "greet",
            intent: "say hello"
        )
        _ = try await executor.run([HostPath.echo, "hello"], cwd: nil, env: nil, timeout: 5, stdin: nil)

        return try ledger.entries().first
    }

    // MARK: TimedShellExecutor.run — a child that can trap a signal

    static func trappingASignal() async throws -> String {
        let script = "trap 'echo trapped' TERM; kill -TERM $$; echo after"
        let result = try await TimedShellExecutor().run([HostPath.sh, "-c", script], timeout: 5)
        return result.stdoutString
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
        let result = try TimedShellExecutor.runBlocking([HostPath.echo, "ready"], timeout: 5)
        return result.exitCode
    }

    // MARK: ShellQuoting — a value interpolated into a shell script

    /// The fence in `ChoosingAProcessAPI.md`. `pattern` and `path` arrive as
    /// parameters because the point of the example is that UNTRUSTED text can
    /// be put into a shell script safely.
    static func quotedIntoAShellScript(pattern: String, path: String) throws -> Int32 {
        let script = "grep -c " + ShellQuoting.singleQuoted(pattern) + " < " + ShellQuoting.singleQuoted(path)
        let result = try TimedShellExecutor.runBlocking([HostPath.sh, "-c", script], timeout: 10)
        return result.exitCode
    }

    // MARK: ShellDeadline.unbounded — a run with no deadline

    static func noDeadline() async throws -> Int32 {
        let executor = TimedShellExecutor()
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
                stop.stop()
            }
        )

        return (result.stdoutString, stop.isRequested)
    }

    // MARK: DetachedProcess — a child that outlives the caller

    static func detachedDaemon(logFile: URL) throws -> (pid: Int32, outcome: ProcessStopOutcome) {
        let daemon = try DetachedProcess(
            [HostPath.sh, "-c", "echo started; sleep 30"],
            output: .file(logFile)
        )
        let pid = daemon.processIdentifier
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
        let args = [HostPath.sh, "-c", "echo hello"]
        let result = try await TimedShellExecutor().run(args, timeout: 5)
        return result.stdoutString
    }

    // MARK: TerminalProcess — a child that owns the terminal

    static func childOwnsTheTerminal() async throws -> Int32 {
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

    @Test("a ledger entry records the verb, ends as exited, and the child leads its own group")
    func keepingALedgerWorks() async throws {
        let dir = try scratchSpace.makeScratchDir(scope: "DocumentationSnippetTests")
        defer { try? scratchSpace.removeScratchDir(dir) }
        let entry = try #require(try await DocSnippet.keepingALedger(directory: dir))
        #expect(entry.verb == "greet")
        #expect(entry.endReason == .exited)
        #expect(entry.pgid == entry.pid)
    }

    @Test("a child can trap TERM, so it was not handed a signal state that ignores it")
    func trappingASignalWorks() async throws {
        let out = try await DocSnippet.trappingASignal()
        #expect(out == "trapped\nafter")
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
        #expect(Date().timeIntervalSince(started) < 20)
        #expect(stopped)
        #expect(captured.trimmingCharacters(in: .whitespacesAndNewlines) == "header")
    }

    @Test("a detached child gets a real pid and its output lands in the given file")
    func detachedDaemonWorks() throws {
        let dir = try scratchSpace.makeScratchDir(scope: "DocumentationSnippetTests")
        defer { try? scratchSpace.removeScratchDir(dir) }
        let logFile = dir.appending(path: "daemon.log")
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
