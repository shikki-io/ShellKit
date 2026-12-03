import CoreKit
import CoreKitTestSupport
import Foundation
import Testing

@testable import ShellKit

/// Addition 4 of 0.11.0 — a run attached to the caller's terminal.
///
/// ## Why nothing here forwards SIGTERM or SIGINT
///
/// Forwarding takes over a **process-wide** disposition: while a child holds the
/// terminal, this process ignores the signal so it can pass it on. Swift Testing
/// runs suites in parallel, and an ignored disposition is INHERITED across exec
/// (measured — see `SignalForwarder`). So a test that ignored SIGTERM here would
/// hand every child spawned by a concurrently running test a SIG_IGN for
/// SIGTERM, and `ProcessStopRequestTests`'s "a child that honours SIGTERM is
/// reported as graceful" would flake into `.hardTerminated` for reasons nowhere
/// near itself.
///
/// Every test that actually installs a forwarder therefore uses **SIGWINCH
/// only**, and the default set is asserted as a VALUE rather than installed. The
/// suite is `.serialized` on top of that, so the two tests that do touch
/// SIGWINCH cannot overlap each other.
///
/// SIGWINCH is also the only signal whose round trip is safe to assert at all:
/// its default disposition is *ignore*, so `kill(getpid(), …)` cannot kill the
/// test runner even if the implementation is broken. With a lethal signal a
/// broken implementation would take the whole suite down instead of failing one
/// test.
@Suite("TerminalProcess — the run that owns the caller's terminal", .serialized)
struct TerminalProcessTests {

    // MARK: - Scratch space

    private let scratchSpace = TestScratch.forPackage(fromTestFile: #filePath)

    private func scratch(_ name: String) throws -> URL {
        let dir = try scratchSpace.makeScratchDir(scope: "TerminalProcessTests")
        return dir.appending(path: name)
    }

    /// Nothing here forwards a signal unless the test is about forwarding.
    private static let noSignals: [Int32] = []

    // MARK: - The exit code comes back

    @Test("the child's exit code is returned, not translated")
    func exitCodeIsReturned() async throws {
        let result = try await TerminalProcess.run(
            [HostPath.sh, "-c", "exit 7"], forwardedSignals: Self.noSignals
        )
        #expect(result.exitCode == 7)
        #expect(result.duration >= 0)
    }

    @Test("a non-zero exit is a RESULT, not a thrown error — fzf exits 130 on Ctrl-C")
    func nonZeroExitDoesNotThrow() async throws {
        let result = try await TerminalProcess.run(
            [HostPath.sh, "-c", "exit 130"], forwardedSignals: Self.noSignals
        )
        #expect(result.exitCode == 130)
    }

    @Test("a launch that cannot happen throws launchFailed")
    func launchFailureThrows() async {
        await #expect(throws: ShellError.self) {
            try await TerminalProcess.run(
                [HostPath.absolute("nonexistent", "terminal-binary")],
                forwardedSignals: Self.noSignals
            )
        }
    }

    // MARK: - The inheritance, which is the point of the type

    /// `.inherited` is defined as "change nothing", so this asserts that and not
    /// a particular value.
    ///
    /// The first draft asserted the three properties were `nil`, on the
    /// reasoning that Foundation documents a nil stream as inherited. Measured,
    /// that is wrong on Darwin: a fresh `Process` already reports
    /// `Optional(<_NSStdIOFileHandle>)` for all three — Foundation pre-populates
    /// them with THIS process's own std streams. Inheritance therefore happens
    /// because the defaults already are the caller's descriptors, not because
    /// they are absent, and corelibs-foundation is free to spell that difference
    /// its own way.
    ///
    /// So the portable, true property is identity: whatever Foundation put
    /// there, `.inherited` must still be exactly it afterwards.
    @Test("`.inherited` changes nothing — the child keeps Foundation's defaults, which are this process's own streams")
    func inheritedLeavesTheStreamsAlone() {
        let process = Process()
        let before = (process.standardInput, process.standardOutput, process.standardError)
        TerminalAttachment.inherited.apply(to: process)

        #expect(process.standardInput as AnyObject === before.0 as AnyObject)
        #expect(process.standardOutput as AnyObject === before.1 as AnyObject)
        #expect(process.standardError as AnyObject === before.2 as AnyObject)

        // And the thing that would break a TUI: stdin must NOT have become the
        // null device, which is what every other run shape in this kit does.
        #expect(process.standardInput as? FileHandle !== FileHandle.nullDevice)
    }

    @Test("`.handles` gives the child exactly the descriptors it was handed, and a nil stdin is the null device")
    func handlesAreUsedAsGiven() throws {
        let process = Process()
        let pipe = Pipe()
        TerminalAttachment
            .handles(stdin: nil, stdout: pipe.fileHandleForWriting, stderr: pipe.fileHandleForWriting)
            .apply(to: process)
        #expect(process.standardOutput as? FileHandle === pipe.fileHandleForWriting)
        #expect(process.standardError as? FileHandle === pipe.fileHandleForWriting)
        // The same rule TimedShellExecutor follows: a child that reads gets EOF,
        // never the operator's keystrokes.
        #expect(process.standardInput as? FileHandle === FileHandle.nullDevice)
    }

    /// The load-bearing property: this run hands the child a real descriptor and
    /// **never a pipe nobody drains**.
    ///
    /// 200 KiB is three times the 64 KiB pipe buffer. Were stdout a pipe with no
    /// reader, the child would block at the buffer and the 10 s deadline would
    /// kill it — so this test fails as a timeout against the wrong
    /// implementation, rather than passing for the wrong reason.
    @Test("a child writing 200 KiB to its given descriptor completes — there is no undrained pipe")
    func aChattyChildIsNotBlockedByAPipe() async throws {
        let path = try scratch("chatty.out")
        FileManager.default.createFile(atPath: path.path, contents: nil)
        let handle = try FileHandle(forWritingTo: path)
        defer { try? handle.close() }

        let zero = HostPath.absolute("dev", "zero")
        let result = try await TerminalProcess.run(
            [HostPath.sh, "-c", "head -c 200000 \(zero)"],
            deadline: .after(10),
            attachment: .handles(stdin: nil, stdout: handle, stderr: handle),
            forwardedSignals: Self.noSignals
        )

        #expect(result.exitCode == 0)
        let written = try FileManager.default.attributesOfItem(atPath: path.path)[.size] as? Int
        #expect(written == 200_000, "the bytes landed in the descriptor the child was handed")
    }

    // MARK: - The deadline and the stop ladder

    @Test("a deadline fires on a terminal run too, and the child is gone")
    func theDeadlineKillsTheChild() async throws {
        let spawned = LockedState<Int32?>(nil)
        await #expect(throws: ShellError.self) {
            try await TerminalProcess.run(
                [HostPath.sleep, "120"],
                deadline: .after(0.3),
                attachment: .handles(stdin: nil, stdout: FileHandle.nullDevice, stderr: FileHandle.nullDevice),
                forwardedSignals: Self.noSignals,
                onSpawn: { pid in spawned.withLock { $0 = pid } }
            )
        }
        let pid = try #require(spawned.withLock { $0 })
        #expect(await Self.awaitDisappearance(of: pid), "pid \(pid) outlived its deadline")
    }

    @Test("cancelling a terminal run kills the child and reports the cancellation")
    func cancellationKillsTheChild() async throws {
        let spawned = LockedState<Int32?>(nil)
        let task = Task {
            try await TerminalProcess.run(
                [HostPath.sleep, "120"],
                attachment: .handles(stdin: nil, stdout: FileHandle.nullDevice, stderr: FileHandle.nullDevice),
                forwardedSignals: Self.noSignals,
                onSpawn: { pid in spawned.withLock { $0 = pid } }
            )
        }
        let pid = try #require(await Self.awaitSpawn(spawned))
        task.cancel()

        #expect(await Self.awaitDisappearance(of: pid), "pid \(pid) outlived the cancel")
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test("a stop button ends a terminal child from outside the terminal")
    func aStopEndsTheChild() async throws {
        let stop = ProcessStopRequest()
        let spawned = LockedState<Int32?>(nil)
        let task = Task {
            try await TerminalProcess.run(
                [HostPath.sleep, "120"],
                attachment: .handles(stdin: nil, stdout: FileHandle.nullDevice, stderr: FileHandle.nullDevice),
                forwardedSignals: Self.noSignals,
                stop: stop,
                onSpawn: { pid in spawned.withLock { $0 = pid } }
            )
        }
        let pid = try #require(await Self.awaitSpawn(spawned))
        stop.stop()
        #expect(await Self.awaitDisappearance(of: pid), "pid \(pid) outlived the stop")
        _ = try? await task.value
    }

    // MARK: - Signal forwarding

    @Test("the default set is the terminal's signals, and excludes the two that cannot be forwarded")
    func theDefaultSetIsStatedNotInstalled() {
        // A VALUE assertion on purpose: installing the default set would ignore
        // SIGTERM process-wide and flake every concurrently running suite that
        // relies on SIGTERM reaching a child. See this suite's note.
        let defaults = TerminalSignal.terminalDefaults
        #expect(defaults.contains(TerminalSignal.interrupt))
        #expect(defaults.contains(TerminalSignal.terminate))
        #expect(defaults.contains(TerminalSignal.hangUp))
        #expect(defaults.contains(TerminalSignal.quit))
        #expect(defaults.contains(TerminalSignal.windowChanged), "a TUI that never learns it was resized looks broken")
        #expect(defaults.allSatisfy { isIgnorableSignal($0) }, "a signal that cannot be ignored cannot be forwarded")
    }

    @Test("a signal that cannot be ignored is not claimed as forwarded")
    func anUnforwardableSignalIsReportedHonestly() async throws {
        // SIGKILL: the kernel acts before any handler could run. Nothing is
        // installed, so this changes no disposition and is safe beside any test.
        let result = try await TerminalProcess.run(
            [HostPath.sh, "-c", "exit 0"],
            forwardedSignals: [9]
        )
        #expect(result.forwardedSignals.isEmpty, "SIGKILL must not be reported as forwarded — it cannot be")
    }

    @Test("forwarding nothing reports nothing and leaves this process's dispositions untouched")
    func forwardingNothingClaimsNothing() async throws {
        let result = try await TerminalProcess.run(
            [HostPath.sh, "-c", "exit 0"], forwardedSignals: Self.noSignals
        )
        #expect(result.forwardedSignals.isEmpty)
    }

    /// The round trip: this process receives SIGWINCH, the child gets it.
    ///
    /// The child traps WINCH and exits 44, a code nothing else produces. It
    /// backgrounds `sleep` and `wait`s rather than running `sleep` last, because
    /// a shell execs its final command and would replace itself — trap and all.
    @Test("a signal this process receives is forwarded to the child")
    func aReceivedSignalReachesTheChild() async throws {
        let path = try scratch("ready.out")
        FileManager.default.createFile(atPath: path.path, contents: nil)
        let handle = try FileHandle(forWritingTo: path)
        defer { try? handle.close() }

        let script = "trap 'exit 44' WINCH; echo ready; sleep 20 & wait"
        let spawned = LockedState<Int32?>(nil)

        async let run = TerminalProcess.run(
            [HostPath.sh, "-c", script],
            deadline: .after(20),
            attachment: .handles(stdin: nil, stdout: handle, stderr: handle),
            forwardedSignals: [TerminalSignal.windowChanged],
            onSpawn: { pid in spawned.withLock { $0 = pid } }
        )

        // The trap is armed only once the shell has printed; signalling before
        // that would be delivered to a process with the default disposition and
        // the test would prove nothing.
        try #require(await Self.awaitContents(of: path, containing: "ready"), "the child never armed its trap")
        _ = try #require(await Self.awaitSpawn(spawned))

        posixKill(ProcessInfo.processInfo.processIdentifier, TerminalSignal.windowChanged)

        let result = try await run
        #expect(result.exitCode == 44, "the child did not receive the forwarded SIGWINCH")
        #expect(result.forwardedSignals == [TerminalSignal.windowChanged])
    }

    /// The promise that this type BORROWS a disposition rather than clobbering it.
    ///
    /// A host CLI with its own SIGINT handler must still have it after shelling
    /// out to `fzf`. Asserted with SIGWINCH for this suite's stated reason, and
    /// through a `@convention(c)` handler storing to a single `Int32` — a plain
    /// store is async-signal-safe, where a lock is not.
    @Test("the previous disposition is restored, not reset to the default")
    func thePreviousDispositionIsPutBack() async throws {
        TerminalProcessSignalProbe.reset()
        let previous = try #require(
            installSignalHandler(TerminalSignal.windowChanged, TerminalProcessSignalProbe.handler),
            "could not install the probe handler"
        )
        defer { previous.restore() }

        // During the run the disposition is SIG_IGN, so the probe must NOT fire.
        _ = try await TerminalProcess.run(
            [HostPath.sh, "-c", "exit 0"],
            forwardedSignals: [TerminalSignal.windowChanged]
        )
        #expect(TerminalProcessSignalProbe.fired == 0, "nothing should have reached the probe during the run")

        // After the run the probe must be back. If `remove()` had reset to
        // SIG_DFL — or left SIG_IGN behind — this would stay 0.
        posixKill(ProcessInfo.processInfo.processIdentifier, TerminalSignal.windowChanged)
        #expect(
            await Self.awaitProbe(),
            "the probe handler was not restored: TerminalProcess clobbered a disposition it only borrowed"
        )
    }

    // MARK: - Waiting, bounded

    static let window: TimeInterval = 5.0

    static func awaitDisappearance(of pid: Int32) async -> Bool {
        let deadline = Date().addingTimeInterval(window)
        while Date() < deadline {
            if posixKill(pid, 0) != 0 { return true }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        return posixKill(pid, 0) != 0
    }

    static func awaitSpawn(_ box: LockedState<Int32?>) async -> Int32? {
        let deadline = Date().addingTimeInterval(window)
        while Date() < deadline {
            if let pid = box.withLock({ $0 }) { return pid }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return box.withLock { $0 }
    }

    static func awaitContents(of url: URL, containing needle: String) async -> Bool {
        let deadline = Date().addingTimeInterval(window)
        while Date() < deadline {
            if let text = try? String(contentsOf: url, encoding: .utf8), text.contains(needle) { return true }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        return false
    }

    static func awaitProbe() async -> Bool {
        let deadline = Date().addingTimeInterval(window)
        while Date() < deadline {
            if TerminalProcessSignalProbe.fired > 0 { return true }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        return TerminalProcessSignalProbe.fired > 0
    }
}

// MARK: - TerminalProcessSignalProbe

/// A signal handler a test can own, and the one counter it writes.
///
/// `@convention(c)` cannot capture, so the counter has to be reachable from a
/// global. Three candidates were rejected before this one:
///
///   * `nonisolated(unsafe) var` — compiles, and this package has not one such
///     escape hatch. A test is the worst place to open the first; it is exactly
///     what the `@unchecked Sendable` ratchet exists to keep shut.
///   * a global `let` of `UnsafeMutablePointer<Int32>` — does NOT compile:
///     `UnsafeMutablePointer` is not `Sendable`, so the static property is
///     diagnosed as shared mutable state.
///   * `LockedState` — compiles and is WRONG. It is a spinlock on Apple
///     platforms, and taking one inside a handler that interrupted the thread
///     already holding it deadlocks the process. A signal handler may do almost
///     nothing, and locking is top of the list.
///
/// So the global is the pointer's ADDRESS as an `Int`, which is `Sendable`, and
/// the handler reconstitutes it and performs a single `Int32` store — the one
/// thing here that is genuinely async-signal-safe.
enum TerminalProcessSignalProbe {
    /// Allocated once; the address outlives the process, which is what a signal
    /// handler needs and why nothing frees it.
    private static let address: Int = {
        let pointer = UnsafeMutablePointer<Int32>.allocate(capacity: 1)
        pointer.initialize(to: 0)
        return Int(bitPattern: pointer)
    }()

    private static var counter: UnsafeMutablePointer<Int32>? {
        UnsafeMutablePointer<Int32>(bitPattern: address)
    }

    /// Installed by the test; does nothing but the store.
    static let handler: CSignalHandler = { _ in
        TerminalProcessSignalProbe.counter?.pointee += 1
    }

    static var fired: Int32 { counter?.pointee ?? 0 }

    static func reset() { counter?.pointee = 0 }
}
