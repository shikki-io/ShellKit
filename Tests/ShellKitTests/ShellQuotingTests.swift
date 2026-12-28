import Foundation
import ShellKit
import XCTest

// MARK: - ShellQuotingTests
///
/// Scope: ShellKitQuoting
/// `ShellQuoting.singleQuoted` — the primitive the fleet had spelled nine times.
///
/// The shape assertions below are necessary but NOT sufficient: they only say
/// the string looks right. The round-trip cases run the quoted word through a
/// real `/bin/sh` and compare what the shell hands back with what went in,
/// which is the only evidence that the quoting does its job. The injection
/// cases then assert the shell did NOT act on metacharacters it was given.
final class ShellQuotingTests: XCTestCase {

    /// `ShellCommandResult.stdoutString` trims whitespace and newlines, so it
    /// cannot prove an exact round trip — it would pass a quoting bug that lost
    /// a trailing space, which is precisely what these tests exist to catch.
    /// Compare the bytes the shell actually wrote.
    static func exactStdout(_ result: ShellCommandResult) -> String {
        String(data: result.stdout, encoding: .utf8) ?? ""
    }

    /// The child runs somewhere disposable. A redirection in a test input is
    /// inert while the quoting works — but when it does NOT, an unquoted `a>b`
    /// creates a file, and it must not land in the repository. (It did, once,
    /// during the red phase of this suite.)
    static let scratch = NSTemporaryDirectory()

    // MARK: - Shape

    /// Unquoted, an empty argument disappears from the command line
    /// entirely; '' is how a shell is told "one argument, no bytes".
    func testQuotesTheEmptyStringRatherThanVanishing() {
        XCTAssertEqual(ShellQuoting.singleQuoted(""), "''")
    }

    func testWrapsOrdinaryTextInSingleQuotes() {
        XCTAssertEqual(ShellQuoting.singleQuoted("abc"), "'abc'")
        XCTAssertEqual(ShellQuoting.singleQuoted("a b"), "'a b'")
    }

    func testClosesAndReopensAroundAnEmbeddedQuote() {
        XCTAssertEqual(ShellQuoting.singleQuoted("it's"), "'it'\\''s'")
    }

    func testQuoteOnlyInputIsAllEscapeAndNoContent() {
        XCTAssertEqual(ShellQuoting.singleQuoted("'"), "''\\'''")
    }

    func testEveryResultIsOneQuotedWord() {
        for input in Self.hostileInputs {
            let quoted = ShellQuoting.singleQuoted(input)
            XCTAssertTrue(quoted.hasPrefix("'"), "missing opening quote for \(input.debugDescription)")
            XCTAssertTrue(quoted.hasSuffix("'"), "missing closing quote for \(input.debugDescription)")
        }
    }

    // MARK: - Round trip through a real shell

    /// Values chosen because each one is a different way a shell can misread a
    /// word: expansion, substitution, command separation, globbing, escaping,
    /// line breaks, and the quote character itself.
    static let hostileInputs: [String] = [
        "",
        "plain",
        "with space",
        "it's",
        "'",
        "''",
        "$HOME",
        "${HOME}",
        "$(echo substituted)",
        "`echo substituted`",
        "a;b",
        "a&&b",
        "a|b",
        "a>b",
        "*",
        "?",
        "back\\slash",
        "tab\tseparated",
        "line\nbreak",
        "héllo ünicode 日本語",
        "trailing ",
    ]

    func testShellHandsBackExactlyWhatWentIn() throws {
        for input in Self.hostileInputs {
            let script = "printf %s " + ShellQuoting.singleQuoted(input)
            let result = try TimedShellExecutor.runBlocking([HostPath.sh, "-c", script], cwd: Self.scratch, timeout: 10)
            XCTAssertEqual(result.exitCode, 0, "sh failed for \(input.debugDescription)")
            XCTAssertEqual(
                Self.exactStdout(result), input,
                "round trip changed \(input.debugDescription) into \(Self.exactStdout(result).debugDescription)"
            )
        }
    }

    // MARK: - The shell must not ACT on what it was handed

    /// `contains("pwned")` would be self-defeating here: the un-executed literal
    /// `$(echo pwned)` contains that word too, so the check would fail even when
    /// the quoting worked. What must not happen is the shell REDUCING the word to
    /// the substitution's result, so the assertion compares against that result.
    func testCommandSubstitutionIsNotExecuted() throws {
        let input = "$(echo pwned)"
        let script = "printf %s " + ShellQuoting.singleQuoted(input)
        let result = try TimedShellExecutor.runBlocking([HostPath.sh, "-c", script], cwd: Self.scratch, timeout: 10)
        XCTAssertEqual(Self.exactStdout(result), input)
        XCTAssertNotEqual(
            Self.exactStdout(result), "pwned",
            "the shell executed a substitution it was given as data"
        )
    }

    /// Unquoted, `; echo second` would run as its own command and the output
    /// would carry both words.
    func testSemicolonDoesNotStartASecondCommand() throws {
        let input = "first; echo second"
        let script = "printf %s " + ShellQuoting.singleQuoted(input)
        let result = try TimedShellExecutor.runBlocking([HostPath.sh, "-c", script], cwd: Self.scratch, timeout: 10)
        XCTAssertEqual(Self.exactStdout(result), input)
    }
}
