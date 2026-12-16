//
//  TerminalColumn.swift
//  ShellKitTerminal
//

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

/// One column of a list: what it is called, how important it is, and how its
/// cells behave when there is not enough room.
///
/// ## Priority, and why a column has one
///
/// The renderer this extracts gave every column a FIXED width and no notion of
/// importance, so a table wider than the terminal wrapped — each row spilling
/// onto the next line, the box edges interleaving with content, and the list
/// becoming unreadable precisely when it was longest. Narrowing is not
/// optional: an 80-column terminal is the common case and a table of six
/// columns rarely fits it.
///
/// A priority says what to give up first. The renderer drops the
/// LOWEST-priority columns until the rest fit, then truncates cells within
/// what remains — in that order, because a reader can work with a narrowed
/// name far better than with a column that is present but 3 characters wide.
public struct TerminalColumn: Sendable, Equatable {

    /// The header text.
    public let title: String

    /// How much this column is worth keeping. Higher survives longer.
    ///
    /// There is no default: the whole point is that the author states which
    /// column is the one the reader cannot lose. By convention the identifying
    /// column (a name, an id) is highest and a timestamp is lowest.
    public let priority: Int

    /// Where cells sit in the column.
    public let alignment: ColumnAlignment

    /// The narrowest this column may be squeezed to before it is dropped
    /// instead.
    ///
    /// A column squeezed below this is not worth its space; dropping it gives
    /// the width to a column that can still say something. Defaults to 3, the
    /// width at which a truncated cell is one character plus an ellipsis.
    public let minWidth: Int

    /// A ceiling on the column, whatever its content asks for. `nil` means the
    /// widest cell decides. Set it for a column of long free text that would
    /// otherwise starve every other column.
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
