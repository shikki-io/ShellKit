import Foundation
import Testing
@testable import ShellKit

/// A `ShellError` names the command and the limit, because a refusal that
/// cannot be read is a refusal that gets retried blind.
@Suite("ShellError — the refusal says what timed out")
struct ShellErrorDescriptionTests {
    @Test("a timeout names the command and its limit")
    func timeoutNamesBoth() throws {
        let target = FileManager.default.temporaryDirectory
            .appending(path: "w", directoryHint: .isDirectory).path(percentEncoded: false)
        let error = ShellError.timeout(args: ["git", "worktree", "add", target], limit: 30)
        let text = try #require(error.errorDescription)
        #expect(text.contains("git worktree add \(target)"))
        #expect(text.contains("30 s"))
        #expect(!text.contains("error 0"))
    }

    @Test("a launch failure carries the underlying reason")
    func launchFailureCarriesUnderlying() throws {
        let error = ShellError.launchFailed(args: ["swift", "build"], underlying: "ENOENT")
        let text = try #require(error.errorDescription)
        #expect(text.contains("swift build"))
        #expect(text.contains("ENOENT"))
    }

    @Test("localizedDescription no longer renders Foundation's fallback")
    func localizedDescriptionIsTheSentence() {
        let error = ShellError.timeout(args: ["sleep", "100"], limit: 5)
        #expect(error.localizedDescription.contains("sleep 100"))
        #expect(!error.localizedDescription.contains("ShellError error"))
    }

    @Test("a long command keeps both its verb and its target")
    func longCommandIsElidedInTheMiddle() {
        let deepPath = (0..<14).reduce(FileManager.default.temporaryDirectory) { url, index in
            url.appending(path: "deep\(index)", directoryHint: .isDirectory)
        }.path(percentEncoded: false)
        let target = FileManager.default.temporaryDirectory
            .appending(path: "flow", directoryHint: .isDirectory)
            .appending(path: "work", directoryHint: .notDirectory).path(percentEncoded: false)
        let args = ["git", "-C", deepPath, "worktree", "add", target]
        let text = ShellError.command(args)
        #expect(text.hasPrefix("git -C"))
        #expect(text.hasSuffix(String(target.suffix(10))))
        #expect(text.count < 130)
        #expect(text.contains("…"))
    }

    @Test("a fractional limit keeps one decimal")
    func fractionalLimitReadsAsDuration() {
        #expect(ShellError.seconds(2.5) == "2.5 s")
        #expect(ShellError.seconds(30) == "30 s")
    }
}
