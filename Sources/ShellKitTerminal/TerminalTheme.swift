
import Foundation

// MARK: - TerminalRole

/// What a piece of text means, never what colour it is: eight closed roles, so no call site invents its own colour.
/// A caller says `.warn`; whether that is yellow, bold or nothing is the theme's business.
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

/// Turns a role into styled text; a protocol because the host owns the operator's palette and injects it.
/// A conformer must be pure and may only wrap text in escapes, never change its display width, as layout measured it first.
public protocol TerminalTheme: Sendable {
    /// `text` dressed for `role`, with its display width unchanged.
    func style(_ text: String, as role: TerminalRole) -> String
}

// MARK: - PlainTheme

/// Returns every string exactly as given: the fallback for a pipe, `NO_COLOR`, a dumb terminal or a theme that failed to resolve.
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

/// A minimal 8-colour theme for a caller with no host palette; plain ANSI, the floor every terminal supports.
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
    /// The theme a terminal is allowed to use: `preferred` when it accepts colour, ``PlainTheme`` otherwise.
    /// Every caller resolves through here, so a pipe and `NO_COLOR` seeing no escape byte is enforced in one place.
    static func resolved(
        for terminal: TerminalInfo,
        preferred: @autoclosure () -> any TerminalTheme = ANSITheme()
    ) -> any TerminalTheme {
        terminal.allowsColor ? preferred() : PlainTheme()
    }
}
