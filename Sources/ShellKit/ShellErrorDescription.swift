import Foundation

/// What a `ShellError` says when something prints it.
///
/// Without this, `localizedDescription` renders Foundation's fallback for an
/// `Error` with no description — *"The operation couldn't be completed.
/// (ShellKit.ShellError error 0.)"* — which names neither the command nor the
/// limit. Measured 2026-12-19: shikki's flow dispatcher refused two waves with
/// exactly that sentence (`worktree creation failed … (ShellKit.ShellError
/// error 0.)`), and the cause — `git worktree add` passing its timeout while
/// 44 compiler jobs fought over the disk — could only be found by reading this
/// enum's source to learn that case 0 is `.timeout`.
///
/// A refusal that cannot be read is a refusal that gets retried blind.
extension ShellError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .timeout(let args, let limit):
            return "`\(Self.command(args))` exceeded its \(Self.seconds(limit)) limit and was killed"
        case .launchFailed(let args, let underlying):
            return "`\(Self.command(args))` failed to launch: \(underlying)"
        case .unsupportedPlatform(let args, let platform):
            return
                "`\(Self.command(args))` cannot run on \(platform): it has no child processes "
                + "(no Process, no posix_spawn, no shell). ShellKit refused rather than report a "
                + "success that never happened."
        }
    }

    /// The command, short enough to sit inside a one-line refusal: the
    /// executable plus its arguments, elided in the middle past 120 characters
    /// so the verb AND the target both survive the cut.
    static func command(_ args: [String]) -> String {
        let joined = args.joined(separator: " ")
        guard joined.count > 120 else { return joined }
        let head = joined.prefix(70)
        let tail = joined.suffix(45)
        return "\(head)…\(tail)"
    }

    /// A limit reads as a duration, not as a float: `30 s`, `2.5 s`.
    static func seconds(_ limit: TimeInterval) -> String {
        limit == limit.rounded()
            ? "\(Int(limit)) s"
            : String(format: "%.1f s", limit)
    }
}
