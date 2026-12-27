import Foundation
import Testing

@testable import ShellKit

/// Pins the refusal contract added in 0.20.0.
///
/// ShellKit declared five Apple platforms in 0.19.0 and compiled on ONE of them. The declaration
/// was true for resolution and false for everything else: 16 source files named `Process`, none
/// carried a platform guard, and a consumer that linked ShellKit for iOS could not build. Nothing
/// caught it because nothing recompiled off macOS — the per-platform proof that cleared the
/// release was run by hand and was wrong.
///
/// These tests cannot run off macOS (nothing runs a test bundle on a watch here), so they do not
/// prove the refusal FIRES. What they pin is the half that a wrong guard would silently undo: the
/// error case exists, it is readable, and the types a caller compiles against are still there.
/// The other half — that each platform COMPILES — is the per-platform build in CI, which is the
/// only thing that would have caught 0.19.0.
@Suite("ShellKit refuses off macOS and Linux rather than pretending")
struct UnsupportedPlatformRefusalTests {

    @Test("the refusal names the command and the platform it was refused on")
    func refusalNamesCommandAndPlatform() {
        let error = ShellError.unsupportedPlatform(args: ["git", "status"], platform: "watchOS")
        let text = error.errorDescription ?? ""
        #expect(text.contains("git status"), "a refusal must name the command: \(text)")
        #expect(text.contains("watchOS"), "a refusal must name the platform: \(text)")
    }

    /// A refusal that cannot be read is a refusal that gets retried blind — this package's own
    /// rule, from `ShellErrorDescription.swift`, and the reason the case carries a description at
    /// all rather than falling through to the enum's default printing.
    @Test("the refusal explains WHY, so a caller does not retry it blind")
    func refusalExplainsWhy() {
        let text = ShellError.unsupportedPlatform(args: ["ls"], platform: "iOS").errorDescription ?? ""
        #expect(text.contains("no child processes") || text.contains("posix_spawn"),
            "the refusal must say why the platform cannot run it: \(text)")
        #expect(!text.isEmpty)
    }

    @Test("ShellPlatform names the platform the test is running on")
    func platformNameIsReal() {
        #if os(macOS)
            #expect(ShellPlatform.current == "macOS")
        #elseif os(Linux)
            #expect(ShellPlatform.current == "Linux")
        #else
            #expect(ShellPlatform.current != "this platform", "every declared platform must be named")
        #endif
    }

    /// The seam's whole point: a caller still COMPILES against these. A guard that removed the
    /// type instead of its behaviour would break consumers at build time, which is the defect
    /// 0.19.0 shipped — in the opposite direction.
    @Test("the process types a consumer compiles against exist on every platform")
    func typesSurviveEverywhere() {
        #expect(DetachedProcess.terminationGrace > 0)
        #expect(InteractiveProcess.stderrCapacity > 0)
        #expect(ProcessStopRequest.defaultGrace > 0)
        #expect(ProcessStopOutcome.alreadyExited.rawValue == "alreadyExited")
    }

    /// A stop request is useful off macOS precisely because it never had a child: it records the
    /// ask and reports no outcome, rather than claiming one it could not have observed.
    @Test("a stop request is honest about having no child")
    func stopRequestWithoutAChild() {
        let request = ProcessStopRequest()
        #expect(request.isRequested == false)
        request.stop()
        #expect(request.isRequested, "the ask is recorded on every platform")
        #expect(request.outcome == nil, "no child ran, so no outcome may be claimed")
    }
}
