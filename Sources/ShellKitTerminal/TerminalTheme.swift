//
//  TerminalTheme.swift
//  ShellKitTerminal
//

import Foundation

// MARK: - TerminalRole

/// What a piece of text MEANS, never what colour it is.
///
/// The eight roles are not a new vocabulary: they are the semantic API the
/// fleet's validated command-output-styler specification already names, moved
/// to the layer that renders. A caller says `.warn`; whether that is yellow,
/// bold, or nothing at all is the theme's business and the operator's choice.
///
/// Roles are closed on purpose. An open set (`style(_:ansiCode:)`) would let
/// every call site invent its own colour again, which is the state this module
/// replaces — four renderers in one repository, each with its own constants.
public enum TerminalRole: String, Sendable, Equatable, CaseIterable {
    /// An operation that succeeded.
    case success
    /// Something the operator should look at, which did not fail.
    case warn
    /// A failure.
    case error
    /// Neutral commentary.
    case info
    /// Present but secondary — an empty-list message, a hint, a timestamp.
    case dim
    /// The one word in a line that carries it.
    case emphasis
    /// A column header or a section title.
    case header
    /// The key half of a `key: value` pair.
    case keyValue
}

// MARK: - TerminalTheme

/// Turns a role into styled text.
///
/// ShellKit depends on CoreKit alone, so this is a PROTOCOL and not an
/// implementation of the fleet's real palette: the host owns the operator's
/// theme (shikki resolves a base16 scheme from the operator's configuration)
/// and injects it here. Two implementations ship with the renderer —
/// ``PlainTheme``, which is also the safe answer whenever colour is in doubt,
/// and ``ANSITheme`` for a caller with no host theme at all.
///
/// A conformer must be pure: ``style(_:as:)`` is called once per cell during
/// layout and must not read the environment, the terminal or a clock. It must
/// also never change the text's display width — it may only wrap it in escape
/// sequences — because layout has already measured the unstyled string.
public protocol TerminalTheme: Sendable {
    /// `text` dressed for `role`, with its display width unchanged.
    func style(_ text: String, as role: TerminalRole) -> String
}

// MARK: - PlainTheme

/// Returns every string exactly as given.
///
/// The fallback for a pipe, for `NO_COLOR`, for a dumb terminal, and for a
/// host whose theme failed to resolve. Returning the input unchanged (rather
/// than stripping, or emitting an empty escape) is what lets a test assert
/// byte-equality between piped output and a hand-written fixture.
public struct PlainTheme: TerminalTheme {
    public init() {}

    public func style(_ text: String, as _: TerminalRole) -> String { text }
}

// MARK: - ANSIStyle

/// The SGR sequences ``ANSITheme`` emits, and the reset ``DisplayWidth`` closes
/// a cut cell with.
public enum ANSIStyle {
    public static let reset = "\u{1B}[0m"
    public static let bold = "\u{1B}[1m"
    public static let dim = "\u{1B}[2m"
    public static let red = "\u{1B}[31m"
    public static let green = "\u{1B}[32m"
    public static let yellow = "\u{1B}[33m"
    public static let blue = "\u{1B}[34m"
    public static let cyan = "\u{1B}[36m"
}

// MARK: - ANSITheme

/// A minimal 8-colour theme, for a caller with no host palette to inject.
///
/// Deliberately plain ANSI rather than 256-colour or truecolour: this is the
/// floor every terminal supports, and anything richer is the host's to provide
/// through its own ``TerminalTheme``.
public struct ANSITheme: TerminalTheme {
    public init() {}

    public func style(_ text: String, as role: TerminalRole) -> String {
        guard !text.isEmpty else { return text }
        return code(for: role) + text + ANSIStyle.reset
    }

    private func code(for role: TerminalRole) -> String {
        switch role {
        case .success: ANSIStyle.green
        case .warn: ANSIStyle.yellow
        case .error: ANSIStyle.red
        case .info: ANSIStyle.blue
        case .dim: ANSIStyle.dim
        case .emphasis: ANSIStyle.bold
        case .header: ANSIStyle.bold
        case .keyValue: ANSIStyle.cyan
        }
    }
}

// MARK: - Resolution

public extension TerminalTheme where Self == PlainTheme {
    /// The theme a given terminal is allowed to use: `preferred` when the
    /// terminal accepts colour at all, ``PlainTheme`` otherwise.
    ///
    /// Every caller resolves through here rather than testing `isTTY` itself,
    /// so the rule that a pipe and `NO_COLOR` see no escape byte is enforced in
    /// one place. ``TerminalInfo/allowsColor`` is where that decision is made.
    static func resolved(
        for terminal: TerminalInfo,
        preferred: @autoclosure () -> any TerminalTheme = ANSITheme()
    ) -> any TerminalTheme {
        terminal.allowsColor ? preferred() : PlainTheme()
    }
}
