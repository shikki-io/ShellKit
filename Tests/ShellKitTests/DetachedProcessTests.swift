import CoreKitTestSupport
import XCTest
@testable import ShellKit

// MARK: - DetachedProcessTests
//
// Scope: ShellKitTests
// The fire-and-forget primitive. Each test is a failure mode of the raw
// `Process()` dispatchers this type replaces (shikki#1789: three of them,
// each behind a process-bypass exemption).

final class DetachedProcessTests: XCTestCase {

    // MARK: - Scratch space
    //
    // WHY NOT `NSTemporaryDirectory()`, WHICH THIS USED TO DO.
    //
    // The old helper built `NSTemporaryDirectory()/ShellKit-DetachedProcessTests-<UUID>`,
    // created it, and returned a path inside it. Two tests call it, and NOTHING
    // in this file removed anything: no `tearDown`, no `defer`, no `removeItem`.
    // So every run of this suite left two directories behind for good — the same
    // shape as the orphaned fixture dirs shikki#2011 shipped a policy for.
    //
    // `TestScratch` is CoreKit's answer, and its doc comment says so outright
    // ("Replaces NSTemporaryDirectory"). It gives a per-package, per-run sandbox
    // plus `removeScratchDir`, `sweep` and `isInsideSandbox` — the last of which
    // is what lets `testScratchDirectoriesAreRemovedWhenTheSuiteTearsDown` prove
    // a directory is inside the managed sandbox rather than loose in /tmp.
    private let scratchSpace = TestScratch.forPackage(fromTestFile: #filePath)

    /// Every directory ``scratch(_:)`` has created, in creation order.
    ///
    /// Tracked rather than recomputed: `makeScratchDir(scope:)` yields a
    /// DISTINCT directory per call, so there is no single path a teardown could
    /// derive after the fact.
    private var createdDirs: [URL] = []

    /// A path inside a fresh scratch directory, recorded for teardown.
    ///
    /// Throwing, not `try?`: a scratch directory that cannot be created is a
    /// broken fixture, and a test that proceeds with a path nothing backs fails
    /// later with a message about the child process instead.
    private func scratch(_ name: String) throws -> URL {
        let dir = try scratchSpace.makeScratchDir(scope: "DetachedProcessTests")
        createdDirs.append(dir)
        return dir.appendingPathComponent(name)
    }

    override func tearDownWithError() throws {
        try removeScratchDirs()
    }

    /// Removes every directory ``scratch(_:)`` created, and ASSERTS each is gone.
    ///
    /// The assertion is the point. `tearDownWithError()` failing is a test
    /// failure in XCTest, so a removal that silently stops working — a `try?`
    /// swallowing an error, a sandbox path that moved — reds this suite instead
    /// of quietly leaking again. Internal rather than private so the test below
    /// can drive this exact method on a second instance.
    func removeScratchDirs() throws {
        for dir in createdDirs {
            try scratchSpace.removeScratchDir(dir)
            XCTAssertFalse(
                FileManager.default.fileExists(atPath: dir.path),
                "a scratch directory survived teardown: \(dir.path)")
        }
        createdDirs.removeAll()
    }

    // MARK: - 0. The cleanup contract itself, proven by running it

    /// ACCEPTANCE for the scratch-directory change: cleanup is asserted by a
    /// test, not promised by a comment.
    ///
    /// It drives the REAL `scratch(_:)` and the REAL `removeScratchDirs()`, so
    /// what it proves is the path every other test takes rather than a
    /// re-implementation of it. Delete the `removeScratchDir` call from
    /// `removeScratchDirs()` and this test fails on the last assertion; replace
    /// `TestScratch` with a loose `/tmp` path and it fails on `isInsideSandbox`.
    ///
    /// It runs on `self`, and that is not a compromise — XCTest constructs a
    /// FRESH test-case instance for every test method, so `createdDirs` is
    /// already empty here and `self` IS the second instance this test used to
    /// build by hand. The explicit `DetachedProcessTests()` it replaces was also
    /// Darwin-only: swift-corelibs-xctest declares `XCTestCase.init(name:testClosure:)`
    /// and NO no-argument initialiser, so that one line failed to compile the
    /// whole test target on Linux. Calling `removeScratchDirs()` here and again
    /// from `tearDownWithError()` is safe: it clears its own record, so the
    /// second call has nothing left to do.
    func testScratchDirectoriesAreRemovedWhenTheSuiteTearsDown() throws {
        let file = try scratch("probe.log")
        let dir = file.deletingLastPathComponent()

        XCTAssertTrue(
            FileManager.default.fileExists(atPath: dir.path),
            "makeScratchDir must create the directory it returns")
        XCTAssertTrue(
            scratchSpace.isInsideSandbox(dir),
            "a scratch dir must live in CoreKitTestSupport's sandbox, not loose in the temp dir: \(dir.path)")
        XCTAssertEqual(createdDirs, [dir], "the directory must be recorded for teardown")

        try removeScratchDirs()

        XCTAssertFalse(
            FileManager.default.fileExists(atPath: dir.path),
            "teardown must REMOVE the scratch dir — this is the leak this suite had: \(dir.path)")
        XCTAssertTrue(createdDirs.isEmpty, "the record must be cleared with the directories")
    }

    // MARK: - 1. The pid is available, which is the whole point

    func testPidIsAvailableAndChildRuns() async throws {
        let child = try DetachedProcess([HostPath.sh, "-c", "sleep 2"])
        XCTAssertGreaterThan(child.processIdentifier, 0, "a tracker cannot reap what it cannot name")
        XCTAssertTrue(child.isRunning)
        child.terminate()
    }

    // MARK: - 2. A chatty child does not block: no pipe, no 64 KiB wall

    func testChattyChildCompletesWithDiscardedOutput() async throws {
        // 400 KiB of stdout — six times the pipe buffer. A piped primitive
        // that nobody drains deadlocks here; this one must exit cleanly.
        let child = try DetachedProcess([HostPath.sh, "-c", "yes shikki | head -50000"])
        let code = await child.exitCode()
        XCTAssertEqual(code, 0)
    }

    // MARK: - 3. Output to a file is appended, both streams, in order

    func testOutputGoesToTheFileAndAppends() async throws {
        let log = try scratch("dispatch.log")
        let first = try DetachedProcess(
            [HostPath.sh, "-c", "echo out; echo err 1>&2"], output: .file(log))
        let firstCode = await first.exitCode()
        XCTAssertEqual(firstCode, 0)
        let second = try DetachedProcess([HostPath.sh, "-c", "echo again"], output: .file(log))
        let secondCode = await second.exitCode()
        XCTAssertEqual(secondCode, 0)

        let text = try String(contentsOf: log, encoding: .utf8)
        XCTAssertTrue(text.contains("out"), text)
        XCTAssertTrue(text.contains("err"), "stderr must land too, or a failure is invisible")
        XCTAssertTrue(text.contains("again"), "the second launch appends, never truncates")
    }

    // MARK: - 4. The exit code survives, so a dispatcher can report honestly

    func testExitCodeIsReported() async throws {
        let child = try DetachedProcess([HostPath.sh, "-c", "exit 42"])
        let code = await child.exitCode()
        XCTAssertEqual(code, 42)
    }

    // MARK: - 5. No shell: an argument is never re-parsed

    func testArgumentsAreNotReparsedByAShell() async throws {
        // Through `sh -c` this would substitute a command. As argv it is text.
        let log = try scratch("argv.log")
        let marker = try scratch("should-not-exist").path
        let child = try DetachedProcess(
            [HostPath.echo, "$(touch \(marker))"], output: .file(log))
        let code = await child.exitCode()
        XCTAssertEqual(code, 0)
        let text = try String(contentsOf: log, encoding: .utf8)
        XCTAssertTrue(text.contains("$(touch"), "argv must reach the child verbatim: \(text)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker))
    }

    // MARK: - 6. A bare name resolves through PATH; an unknown one fails loudly

    func testBareNameResolvesAndUnknownThrows() async throws {
        let child = try DetachedProcess(["true"])
        let code = await child.exitCode()
        XCTAssertEqual(code, 0)

        XCTAssertThrowsError(try DetachedProcess(["definitely-not-a-binary-\(UUID().uuidString)"])) { error in
            guard case ShellError.launchFailed(_, let underlying) = error else {
                return XCTFail("expected .launchFailed, got \(error)")
            }
            XCTAssertTrue(underlying.contains("not found on PATH"), underlying)
        }
    }

    // MARK: - 7. terminate() stops the child and is idempotent

    func testTerminateStopsTheChildAndIsIdempotent() async throws {
        let child = try DetachedProcess([HostPath.sh, "-c", "sleep 30"])
        child.terminate()
        XCTAssertFalse(child.isRunning, "SIGTERM then SIGKILL — no survivor")
        child.terminate()  // must not trap, must not hang
    }

    // MARK: - 8. An empty argv is refused, not spawned

    func testEmptyArgvIsRefused() {
        XCTAssertThrowsError(try DetachedProcess([])) { error in
            guard case ShellError.launchFailed(_, let underlying) = error else {
                return XCTFail("expected .launchFailed, got \(error)")
            }
            XCTAssertEqual(underlying, "empty argv")
        }
    }
}
