import CoreKit
import Foundation
import Testing

@testable import ShellKit

/// `runBlocking` reached from more tasks than the cooperative pool has threads must still finish.
@Suite("runBlocking under a saturated cooperative pool", .serialized)
struct RunBlockingSaturationTests {

    private static let callers = ProcessInfo.processInfo.activeProcessorCount * 3

    private static func exitCode() -> Int32 {
        do {
            return try TimedShellExecutor.runBlocking([HostPath.sleep, "0.2"], timeout: 20).exitCode
        } catch {
            return -1
        }
    }

    /// The wait is on a plain semaphore: a wedged pool cannot stop this test from reporting.
    @Test("more blocking callers than cores all complete")
    func moreCallersThanCoresComplete() {
        let finished = DispatchSemaphore(value: 0)
        let succeeded = LockedState(0)
        for _ in 0..<Self.callers {
            Task.detached {
                let code = Self.exitCode()
                if code == 0 { succeeded.withLock { $0 += 1 } }
                finished.signal()
            }
        }
        let deadline = DispatchTime.now() + .seconds(60)
        var completed = 0
        while completed < Self.callers, finished.wait(timeout: deadline) == .success {
            completed += 1
        }

        #expect(completed == Self.callers, "deadlocked: \(completed) of \(Self.callers) returned")
        #expect(succeeded.withLock { $0 } == Self.callers)
    }
}
