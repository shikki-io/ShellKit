//
//  TerminalInfo.swift
//  ShellKitTerminal
//

import CoreKit
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// MARK: - TerminalEnvKey

/// Every environment variable this module reads, declared.
///
/// Read through CoreKit's `TypedEnvironment`, which is the fleet's single
/// sanctioned touch of `ProcessInfo.processInfo.environment`: a raw read here
/// would be invisible to a doctor's env-surface audit and untestable without
/// `setenv`.
public enum TerminalEnvKey: String, EnvironmentKey {
    /// Set to any non-empty value: emit no colour. The `no-color.org`
    /// convention, and it outranks every other signal including
    /// ``CLICOLOR_FORCE``.
    case NO_COLOR
    /// Set to any non-empty value: emit colour even when stdout is not a
    /// terminal. What a CI job that renders coloured logs sets.
    case CLICOLOR_FORCE
    /// Terminal type. `dumb` means no colour.
    case TERM
    /// Column count, overriding the `ioctl`. Honoured because it is how a test,
    /// a CI log and `watch` state a width when no terminal can be asked.
    case COLUMNS
    /// Row count, overriding the `ioctl`.
    case LINES
    /// The pager to spawn. Falls back to `less -FRX`, then `more`.
    case PAGER
}

// MARK: - TerminalInfo

/// What the output device is: how wide, how tall, whether it is a terminal at
/// all, and whether it accepts colour.
///
/// A VALUE, resolved once at the edge of a command and passed down. Nothing
/// below the edge calls `isatty` or reads the environment, which is what makes
/// every layout decision in this module reproducible from a literal in a test.
public struct TerminalInfo: Sendable, Equatable {

    /// Usable columns.
    public let width: Int

    /// Usable rows. Only the pager decision reads this.
    public let height: Int

    /// Whether the result stream is a terminal, as opposed to a pipe or a file.
    public let isTTY: Bool

    /// Whether escape sequences may be emitted.
    ///
    /// Separate from ``isTTY`` because the two answer different questions and
    /// disagree in both directions: `NO_COLOR` on a real terminal is a TTY that
    /// takes no colour, and `CLICOLOR_FORCE` in a CI job is colour with no TTY.
    /// Layout asks ``isTTY``; themes ask this.
    public let allowsColor: Bool

    public init(width: Int, height: Int, isTTY: Bool, allowsColor: Bool) {
        self.width = width
        self.height = height
        self.isTTY = isTTY
        self.allowsColor = allowsColor
    }

    /// The fallback device: 80x24, no terminal, no colour.
    ///
    /// 80x24 is the VT100 default every tool falls back to, and the width a
    /// piped run should assume — not "unlimited", which would let a table
    /// render 400 columns wide into a log file nobody can read.
    public static let fallback = TerminalInfo(width: 80, height: 24, isTTY: false, allowsColor: false)

    // MARK: - Detection

    /// Resolve from an explicit environment and TTY answer.
    ///
    /// The testable half of ``detect()``: no global state is read, so a suite
    /// can state the exact device it means. `windowSize` supplies the `ioctl`
    /// answer and is consulted only when the environment names no size.
    ///
    /// Precedence, highest first — `COLUMNS`/`LINES`, then the window size,
    /// then 80x24. For colour: `NO_COLOR`, then `TERM=dumb`,
    /// then `CLICOLOR_FORCE`, then whether this is a terminal.
    public static func detect(
        environment: TypedEnvironment,
        isTTY: Bool,
        windowSize: (columns: Int, rows: Int)? = nil
    ) -> TerminalInfo {
        let columns = positive(environment[TerminalEnvKey.COLUMNS])
            ?? windowSize.map(\.columns).flatMap { $0 > 0 ? $0 : nil }
            ?? fallback.width
        let rows = positive(environment[TerminalEnvKey.LINES])
            ?? windowSize.map(\.rows).flatMap { $0 > 0 ? $0 : nil }
            ?? fallback.height

        let allowsColor: Bool
        if environment[TerminalEnvKey.NO_COLOR] != nil {
            allowsColor = false
        } else if environment[TerminalEnvKey.TERM]?.lowercased() == "dumb" {
            allowsColor = false
        } else if environment[TerminalEnvKey.CLICOLOR_FORCE] != nil {
            allowsColor = true
        } else {
            allowsColor = isTTY
        }

        return TerminalInfo(width: columns, height: rows, isTTY: isTTY, allowsColor: allowsColor)
    }

    /// Resolve from this process's real standard output.
    public static func detect() -> TerminalInfo {
        detect(
            environment: .current(),
            isTTY: isatty(STDOUT_FILENO) == 1,
            windowSize: currentWindowSize()
        )
    }

    private static func positive(_ raw: String?) -> Int? {
        guard let raw, let value = Int(raw), value > 0 else { return nil }
        return value
    }

    /// The window size from the terminal itself, or `nil` when it cannot be
    /// asked — which is the answer whenever stdout is not a terminal.
    ///
    /// There is no `TIOCGWINSZ` off POSIX. The Windows answer is
    /// `GetConsoleScreenBufferInfo`, which needs a `WinSDK` import this
    /// package has never compiled, so that platform reports "cannot ask" and
    /// falls back to `COLUMNS`/`LINES` and then to 80x24.
    /// STATUS: compiles by inspection, unproven on Windows (backlog afb8cd83)
    private static func currentWindowSize() -> (columns: Int, rows: Int)? {
        #if canImport(Darwin) || canImport(Glibc)
        var size = winsize()
        guard ioctl(STDOUT_FILENO, UInt(TIOCGWINSZ), &size) == 0 else { return nil }
        return (Int(size.ws_col), Int(size.ws_row))
        #else
        return nil
        #endif
    }
}
