// ShellQuoting.swift — ShellKit
//
// The fleet spelled this algorithm nine times. Eight of those copies were
// byte-identical POSIX single-quote wrapping differing only in the parameter
// name; the ninth escaped backslashes and newlines instead, which is a
// different quoting context and is NOT what this type does. Centralising the
// eight removes the only shell-safety primitive a caller previously had to
// re-derive, and `TimedShellExecutor` callers that build a `/bin/sh -c` string
// now have one door to it.

/// Renders a string as a single shell word that `/bin/sh` passes through
/// unchanged.
///
/// Prefer passing arguments as an array — `TimedShellExecutor` does, and an
/// array needs no quoting at all. Reach for this type only when the command
/// genuinely goes through a shell: a pipeline, a redirection, or `sh -c`.
///
/// ## Why single quotes
///
/// Inside POSIX single quotes every byte is literal — `$VAR`, backticks,
/// `;`, `|`, `&&`, backslashes and newlines all lose their meaning. The one
/// byte that cannot appear is the single quote itself, so a quote is emitted
/// by closing the literal, escaping one quote outside it, and reopening:
/// `'` becomes `'\''`. Backslash escaping inside double quotes is the common
/// alternative and it is weaker: `$` and a backtick keep their meaning there,
/// so a value containing `$(rm -rf …)` would still be expanded by the shell.
///
/// ```swift
/// let word = ShellQuoting.singleQuoted("it's $HOME")
/// // 'it'\''s $HOME'  —  echoed back by sh as:  it's $HOME
/// ```
///
/// The algorithm is pure text, so it behaves identically on every platform
/// ShellKit builds for, including Linux — it has no process, no file system
/// and no Foundation dependency.
public enum ShellQuoting: Sendable {

    /// The quote character a POSIX shell treats as "everything until the next
    /// one is literal".
    private static let quote: Character = "'"

    /// What a literal single quote becomes: close, escaped quote, reopen.
    private static let escapedQuote = "'\\''"

    /// Wraps `value` in single quotes so a POSIX shell reads it as exactly one
    /// word with exactly these bytes.
    ///
    /// The empty string is quoted too, as `''`, because an unquoted empty
    /// string would vanish from the command line rather than arrive as an
    /// empty argument.
    ///
    /// - Parameter value: The text to pass through a shell untouched.
    /// - Returns: One shell word, always quoted, safe to concatenate into a
    ///   command string.
    public static func singleQuoted(_ value: String) -> String {
        let literals = value.split(separator: quote, omittingEmptySubsequences: false)
        return String(quote) + literals.joined(separator: escapedQuote) + String(quote)
    }
}
