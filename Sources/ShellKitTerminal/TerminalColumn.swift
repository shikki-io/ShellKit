
import Foundation

// MARK: - ColumnAlignment

/// Where a cell's text sits inside its column.
public enum ColumnAlignment: Sendable, Equatable, CaseIterable {
    /// Left, for names and free text.
    case leading
    /// Right, for numbers — a right-aligned column is how a reader compares
    /// magnitudes down a list without reading any of them.
    case trailing
    /// Centred, for a short status or a glyph.
    case center
}

// MARK: - TerminalColumn

/// One column of a list: its title, its priority, and how its cells behave when there is not enough room.
/// The renderer drops the lowest-priority columns until the rest fit, then truncates cells within what remains.
public struct TerminalColumn: Sendable, Equatable {

    /// The header text.
    public let title: String

    /// How much this column is worth keeping; higher survives longer, and there is no default so the author must choose.
    public let priority: Int

    /// Where cells sit in the column.
    public let alignment: ColumnAlignment

    /// The narrowest this column may be squeezed to before it is dropped instead; defaults to 3, one character plus an ellipsis.
    public let minWidth: Int

    /// A ceiling on the column whatever its content asks for; `nil` means the widest cell decides.
    public let maxWidth: Int?

    /// Which part of an over-long cell survives.
    public let truncation: TruncationSide

    public init(
        _ title: String,
        priority: Int,
        alignment: ColumnAlignment = .leading,
        minWidth: Int = 3,
        maxWidth: Int? = nil,
        truncation: TruncationSide = .tail
    ) {
        self.title = title
        self.priority = priority
        self.alignment = alignment
        self.minWidth = max(1, minWidth)
        self.maxWidth = maxWidth
        self.truncation = truncation
    }
}
