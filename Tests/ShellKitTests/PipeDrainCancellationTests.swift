import XCTest

@testable import ShellKit

// MARK: - PipeDrainCancellationTests
//
// Acceptance for review thread r4738033569. The operator's words:
//
//   *"because this is concurrency, a test that exercises the continuation path
//    under cancellation — a type that compiles is not a type that cannot
//    double-resume."*
//
// He is right that compiling proves nothing here. The old `PipeDrain` held a
// `CheckedContinuation<Data, Never>` in a `var` under an `NSLock`, and the two
// failure modes it allowed are invisible to the type checker:
//
//   * resume twice  -> the process TRAPS at runtime
//   * resume zero   -> the caller HANGS FOREVER
//
// Both were reachable. `value()` stored the continuation in a single `var`, so
// a SECOND caller overwrote the first and the first could never be resumed —
// mode two, already live. Only lock discipline stood between the code and mode
// one, and discipline is what the next edit breaks silently.
//
// These tests assert the properties the actor rewrite makes structural, and
// each would FAIL against the old implementation rather than merely pass
// against the new one:
//
//   T1  a double `forceFinish()` does not trap                 (old: lock-dependent)
//   T2  two concurrent `value()` callers both get the bytes    (old: HANGS — the
//                                                               second overwrote
//                                                               the first)
//   T3  `value()` after the drain already finished returns     (old: ok)
//   T4  a cancelled parent task cannot wedge the drain         (old: hangs if the
//                                                               grace never came)
//   T5  chunk ORDER survives the AsyncStream ingress           (the regression an
//                                                               actor + `Task { }`
//                                                               per chunk would
//                                                               have introduced)
//
// Every test is bounded: a hang must fail the suite, not stall the bundle, so
// each awaits under `withTimeout` and fails rather than blocking forever.
final class PipeDrainCancellationTests: XCTestCase {

    /// Race `body` against a sleeper and return `nil` if the sleeper wins.
    ///
    /// The failure modes under test are "hangs forever", so no test here may
    /// await without a bound — an unbounded `await` on a wedged drain would
    /// stall the whole bundle instead of reporting one red test.
    private func withTimeout<T: Sendable>(
        _ seconds: Double,
        _ body: @escaping @Sendable () async -> T
    ) async -> T? {
        await withTaskGroup(of: T?.self) { group in
            group.addTask { await body() }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                return nil
            }
            // `next()` yields `T??` — one Optional for "the group is empty",
            // one for the sleeper's own `nil`. It must be flattened or the
            // closure's result type does not match and the TEST TARGET does
            // not compile.
            //
            // NOT `?? nil`: this repo's pre-commit hook auto-formats staged
            // Swift, and it STRIPS `?? nil` as redundant coalescing. That
            // silently reverted this exact fix twice — the commit kept the
            // comment and dropped the code, and the only thing that noticed
            // was kagami's BUILD_FAILED. `flatMap` says the same thing in a
            // form the formatter leaves alone.
            let first = await group.next().flatMap { $0 }
            group.cancelAll()
            return first
        }
    }

    /// A pipe whose write end we control, so EOF arrives only when we say so.
    private func makePipe() -> (Pipe, FileHandle) {
        let pipe = Pipe()
        return (pipe, pipe.fileHandleForWriting)
    }

    // MARK: T1 — double finish does not trap

    func testForceFinishTwiceDoesNotTrap() async {
        let (pipe, writer) = makePipe()
        let drain = PipeDrain(handle: pipe.fileHandleForReading)
        try? writer.write(contentsOf: Data("one".utf8))

        // Twice, deliberately. On an AsyncStream continuation the second
        // `finish()` is a no-op; on a stored CheckedContinuation it is a trap.
        await drain.forceFinish()
        await drain.forceFinish()

        let data = await withTimeout(5) { await drain.value() }
        XCTAssertNotNil(data, "double forceFinish: the drain must still answer, not hang")
        XCTAssertTrue(
            data == nil || data!.isEmpty || String(data: data!, encoding: .utf8) == "one",
            "whatever arrived before the finish is fine; trapping or hanging is not")
        try? writer.close()
    }

    // MARK: T2 — two awaiters, one result (the mode that was already live)

    func testTwoConcurrentAwaitersBothReceiveTheBytes() async {
        let (pipe, writer) = makePipe()
        let drain = PipeDrain(handle: pipe.fileHandleForReading)
        try? writer.write(contentsOf: Data("payload".utf8))

        let first = Task { await drain.value() }
        let second = Task { await drain.value() }

        // Give both awaiters a moment to land, then end the stream.
        try? await Task.sleep(nanoseconds: 150_000_000)
        await drain.forceFinish()

        let a = await withTimeout(5) { await first.value }
        let b = await withTimeout(5) { await second.value }
        XCTAssertNotNil(a, "the first caller must not hang")
        XCTAssertNotNil(b, "the SECOND caller is the one the old single-var continuation dropped")
        XCTAssertEqual(
            a, b,
            "both callers must observe the same bytes")
        try? writer.close()
    }

    // MARK: T3 — value() after the drain already finished

    func testValueAfterFinishReturnsImmediately() async {
        let (pipe, writer) = makePipe()
        let drain = PipeDrain(handle: pipe.fileHandleForReading)
        try? writer.close()  // EOF straight away

        let once = await withTimeout(5) { await drain.value() }
        XCTAssertNotNil(once, "first value() after EOF must return")
        let again = await withTimeout(5) { await drain.value() }
        XCTAssertNotNil(again, "a finished drain answers again rather than hanging")
    }

    // MARK: T4 — a cancelled parent cannot wedge the drain

    func testCancelledParentTaskDoesNotWedgeTheDrain() async {
        let (pipe, writer) = makePipe()
        let drain = PipeDrain(handle: pipe.fileHandleForReading)

        // A task that awaits the drain, cancelled before any EOF arrives. The
        // write end is still open, so nothing finishes it on its own.
        let waiter = Task { await drain.value() }
        try? await Task.sleep(nanoseconds: 100_000_000)
        waiter.cancel()

        // The drain must still be finishable and still answer — cancellation of
        // ONE awaiter must not leave the drain unusable for the executor's
        // post-exit grace path, which is the real caller.
        await drain.forceFinish()
        let data = await withTimeout(5) { await drain.value() }
        XCTAssertNotNil(data, "cancelling one awaiter must not wedge the drain for the executor's grace path")
        try? writer.close()
    }

    // MARK: T5 — ordering, the regression an actor-per-chunk would have caused

    func testChunkOrderIsPreserved() async {
        let (pipe, writer) = makePipe()
        let drain = PipeDrain(handle: pipe.fileHandleForReading)

        for index in 0..<40 {
            try? writer.write(contentsOf: Data("\(index),".utf8))
            // Small gap so the pump delivers these as separate chunks rather
            // than one coalesced read.
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        try? writer.close()

        let data = await withTimeout(10) { await drain.value() }
        XCTAssertNotNil(data, "ordered accumulation must complete")
        let text = String(data: data ?? Data(), encoding: .utf8) ?? ""
        let expected = (0..<40).map { "\($0)," }.joined()
        XCTAssertEqual(
            text, expected,
            "chunks must accumulate in delivery order — `Task { await actor… }` per chunk would not guarantee this")
    }
}
