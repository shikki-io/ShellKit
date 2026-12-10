import XCTest

@testable import ShellKit

// MARK: - PipeDrainCancellationTests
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
        try? writer.close()

        let once = await withTimeout(5) { await drain.value() }
        XCTAssertNotNil(once, "first value() after EOF must return")
        let again = await withTimeout(5) { await drain.value() }
        XCTAssertNotNil(again, "a finished drain answers again rather than hanging")
    }

    // MARK: T4 — a cancelled parent cannot wedge the drain

    func testCancelledParentTaskDoesNotWedgeTheDrain() async {
        let (pipe, writer) = makePipe()
        let drain = PipeDrain(handle: pipe.fileHandleForReading)

        let waiter = Task { await drain.value() }
        try? await Task.sleep(nanoseconds: 100_000_000)
        waiter.cancel()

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
