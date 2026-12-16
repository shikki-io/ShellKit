import CoreKit
import Foundation
import ShellKit
import Testing
@testable import ShellKitTerminal

/// The pager decision, and the spawn itself.
///
/// The decision tests pass their own `exists` answer so the verdict never
/// depends on which pagers happen to be installed. The spawn test runs the
/// real path — a real child, a real pipe, a real close — with `cat` standing
/// in for `less` and the child's output going to a file instead of the
/// screen, so the bytes can be asserted.
@Suite("TerminalPager pages only a terminal, only when there is too much")
struct TerminalPagerTests {

    private func environment(_ pairs: [TerminalEnvKey: String] = [:]) -> TypedEnvironment {
        TypedEnvironment(Dictionary(uniqueKeysWithValues: pairs.map { ($0.key.rawValue, $0.value) }))
    }

    private let terminal = TerminalInfo(width: 80, height: 24, isTTY: true, allowsColor: true)
    private let piped = TerminalInfo(width: 80, height: 24, isTTY: false, allowsColor: false)

    private let anythingExists: (String) -> Bool = { _ in true }
    private let nothingExists: (String) -> Bool = { _ in false }

    // MARK: - Deciding

    @Test("output taller than the terminal is paged")
    func tallOutputIsPaged() {
        let decision = TerminalPager.decide(
            contentLines: 100,
            terminal: terminal,
            environment: environment(),
            exists: anythingExists
        )
        #expect(decision == .page(command: ["less", "-F", "-R", "-X"]))
    }

    @Test("output that already fits is not paged")
    func fittingOutputIsNotPaged() {
        #expect(
            TerminalPager.decide(
                contentLines: 10,
                terminal: terminal,
                environment: environment(),
                exists: anythingExists
            ) == .fits
        )
    }

    @Test("output exactly as tall as the terminal is not paged")
    func exactlyFittingOutputIsNotPaged() {
        #expect(
            TerminalPager.decide(
                contentLines: 24,
                terminal: terminal,
                environment: environment(),
                exists: anythingExists
            ) == .fits
        )
    }

    @Test("a pipe is never paged, however much output there is")
    func aPipeIsNeverPaged() {
        #expect(
            TerminalPager.decide(
                contentLines: 10_000,
                terminal: piped,
                environment: environment(),
                exists: anythingExists
            ) == .notATerminal
        )
    }

    @Test("--no-pager suppresses paging on a real terminal")
    func noPagerSuppresses() {
        #expect(
            TerminalPager.decide(
                contentLines: 10_000,
                terminal: terminal,
                noPager: true,
                environment: environment(),
                exists: anythingExists
            ) == .suppressed
        )
    }

    @Test("not being a terminal is reported ahead of every other reason")
    func notATerminalIsCheckedFirst() {
        #expect(
            TerminalPager.decide(
                contentLines: 1,
                terminal: piped,
                noPager: true,
                environment: environment(),
                exists: nothingExists
            ) == .notATerminal
        )
    }

    @Test("PAGER is used, arguments and all")
    func pagerEnvironmentIsUsed() {
        #expect(
            TerminalPager.decide(
                contentLines: 100,
                terminal: terminal,
                environment: environment([.PAGER: "bat --plain"]),
                exists: anythingExists
            ) == .page(command: ["bat", "--plain"])
        )
    }

    @Test("a PAGER that is not installed is reported, not silently replaced")
    func missingPagerIsReported() {
        #expect(
            TerminalPager.decide(
                contentLines: 100,
                terminal: terminal,
                environment: environment([.PAGER: "nonexistent-pager"]),
                exists: nothingExists
            ) == .noPagerAvailable
        )
    }

    @Test("more is the fallback when less is absent")
    func moreIsTheSecondFallback() {
        #expect(
            TerminalPager.decide(
                contentLines: 100,
                terminal: terminal,
                environment: environment(),
                exists: { $0 == "more" }
            ) == .page(command: ["more"])
        )
    }

    @Test("with no pager at all the caller is told, and prints the output itself")
    func noPagerAvailableIsReported() {
        #expect(
            TerminalPager.decide(
                contentLines: 100,
                terminal: terminal,
                environment: environment(),
                exists: nothingExists
            ) == .noPagerAvailable
        )
    }

    @Test("less is asked to quit on a short file, pass colour through and not clear the screen")
    func lessFlagsAreTheOnesACLIWants() {
        #expect(TerminalPager.fallbacks[0] == ["less", "-F", "-R", "-X"])
    }

    // MARK: - Running

    @Test("the pager really receives every line, and the pipe is closed so it can exit")
    func pagerReceivesTheContentAndTheStreamEnds() async throws {
        let sink = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "shellkit-pager-\(UUID().uuidString).txt")
        FileManager.default.createFile(atPath: sink.path, contents: nil)
        let handle = try FileHandle(forWritingTo: sink)
        defer {
            try? handle.close()
            try? FileManager.default.removeItem(at: sink)
        }

        let lines = (1...500).map { "line \($0)" }
        let result = try await TerminalPager.run([HostPath.cat], lines: lines, output: handle)

        #expect(result.exitCode == 0, "a child still waiting on an unclosed pipe would never reach an exit code")

        let written = try String(contentsOf: sink, encoding: .utf8)
        #expect(written == lines.joined(separator: "\n") + "\n")
    }

    @Test("pageOrReturn hands the lines back when the device must not be paged")
    func pageOrReturnGivesBackUnpagedLines() async throws {
        let lines = ["one", "two"]
        let returned = try await TerminalPager.pageOrReturn(lines, terminal: piped, environment: environment())
        #expect(returned == lines, "a pipe prints for itself")

        let suppressed = try await TerminalPager.pageOrReturn(
            lines,
            terminal: terminal,
            noPager: true,
            environment: environment()
        )
        #expect(suppressed == lines)
    }
}
