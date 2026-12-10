import Foundation
import Testing
@testable import ShellKit

@Suite("DetachedProcess.terminate(grace:) — SIGTERM gets exactly the grace it is given")
struct DetachedProcessGraceTests {

    @Test("a child that ignores SIGTERM is SIGKILLed after the given grace, not the default")
    func customGraceIsHonoured() throws {
        let child = try DetachedProcess([HostPath.sh, "-c", "trap '' TERM; sleep 30"])
        Thread.sleep(forTimeInterval: 0.3)
        let started = Date()
        _ = child.terminate(grace: 0.5)
        let elapsed = Date().timeIntervalSince(started)
        #expect(elapsed >= 0.4)
        #expect(elapsed < DetachedProcess.terminationGrace)
        #expect(processIsGone(child.processIdentifier))
    }

    @Test("the default grace is unchanged for existing callers")
    func defaultGraceUnchanged() {
        #expect(DetachedProcess.terminationGrace == 2.0)
    }
}
