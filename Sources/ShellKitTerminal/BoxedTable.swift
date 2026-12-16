//
//  BoxedTable.swift
//  ShellKitTerminal
//

import Foundation

// MARK: - BoxedTable

/// The bordered, titled table the fleet's CLI list verbs draw.
///
/// ## What this is an extraction of
///
/// shikki's `ShiKit/TUI/TerminalTable.swift` is the one boxed-table renderer
/// its list verbs use, and this is its layout moved down into ShellKit so that
/// there is ONE implementation rather than a copy per repository. The box
/// geometry is reproduced exactly — the same `┌─┐ ├─┤ └─┘` characters, the
/// same `"│ "` and `" │"` margins, the same slightly-left-of-centre title, the
/// same bold header and dim empty message, the same two-space gap.
///
/// ## What changed in the move, and why
///
/// Widths are measured in DISPLAY COLUMNS (``DisplayWidth``) rather than in
/// `Character`s. On the text these tables actually carry — ASCII names,
/// statuses and pids — the two agree byte for byte, and
/// `BoxedTableParityTests` pins that against output captured from the original
/// renderer. They diverge on exactly the input the original got wrong:
///
/// - **Wide characters.** A 10-column cell holding `日本語テスト` was padded to
///   10 `Character`s, which is 12 columns, and the box's right edge moved 2
///   columns out on that row alone. `🚀🚀🚀` moved it 3. Here both rows close
///   where every other row closes.
/// - **Truncation.** The original cut with `String.prefix(_:)`, which counts
///   escape bytes as characters and so could cut a colour sequence in half,
///   leaving the rest of the line dyed. Here escapes are preserved, never
///   counted, and a cut cell is closed with a reset.
///
/// ``ellipsis`` exists for that second divergence: the default marks a cut
/// with `…`, and `""` reproduces the original's silent hard cut byte for byte.
///
/// ## Fixed widths, deliberately
///
/// Columns here are given a width rather than a priority, because this type's
/// job is to be the predecessor's replacement and the predecessor's callers
/// pass widths. A caller that wants columns to narrow and drop by importance
/// wants ``TerminalTableLayout``, which is the same module's answer for a
/// table that must fit an unknown terminal.
public struct BoxedTable: Sendable {

    // MARK: - Column

    /// One fixed-width column.
    public struct Column: Sendable, Equatable {
        /// Header text.
        public let title: String
        /// Display columns this column occupies on every row.
        public let width: Int

        public init(_ title: String, width: Int) {
            self.title = title
            self.width = width
        }
    }

    /// Centred above the header.
    public let title: String

    /// Left to right.
    public let columns: [Column]

    /// The single dim row shown when there are no rows.
    public let emptyMessage: String

    /// Rendered between two cells.
    public let gap: String

    /// Marks a cell that was cut. `""` cuts silently.
    public let ellipsis: String

    public init(
        title: String,
        columns: [Column],
        emptyMessage: String,
        gap: String = "  ",
        ellipsis: String = "…"
    ) {
        self.title = title
        self.columns = columns
        self.emptyMessage = emptyMessage
        self.gap = gap
        self.ellipsis = ellipsis
    }

    // MARK: - Geometry

    /// Columns between the box's `"│ "` and `" │"` margins: every column width
    /// plus a gap between each pair.
    public var innerWidth: Int {
        columns.reduce(0) { $0 + $1.width } + max(0, columns.count - 1) * DisplayWidth.of(gap)
    }

    /// Total columns the box occupies, borders included.
    public var boxWidth: Int { innerWidth + 4 }

    // MARK: - Rendering

    /// One row's cells fitted to the columns and joined by the gap, without
    /// the box's borders.
    public func line(cells: [String]) -> String {
        zip(columns, cells)
            .map { DisplayWidth.fit($1, to: $0.width, ellipsis: ellipsis) }
            .joined(separator: gap)
    }

    /// The whole box, one string per line, no trailing newlines.
    ///
    /// - Parameters:
    ///   - rows: each row's cells in column order. A row with fewer cells than
    ///     columns renders the missing ones empty.
    ///   - theme: supplies the header's emphasis and the empty message's
    ///     dimming. ``PlainTheme`` emits no escape byte, which is what a pipe,
    ///     `NO_COLOR` and every fixture in this module's tests use.
    public func render(rows: [[String]], theme: some TerminalTheme) -> [String] {
        let inner = innerWidth
        let rule = String(repeating: "─", count: boxWidth - 2)

        var out: [String] = ["┌" + rule + "┐"]
        out.append(titleLine())
        out.append("├" + rule + "┤")
        out.append("│ " + theme.style(line(cells: columns.map(\.title)), as: .header) + " │")
        out.append("├" + rule + "┤")

        if rows.isEmpty {
            let message = DisplayWidth.truncate(emptyMessage, to: inner, ellipsis: ellipsis)
            let padding = DisplayWidth.spaces(inner - DisplayWidth.of(message))
            out.append("│ " + theme.style(message, as: .dim) + padding + " │")
        } else {
            for row in rows {
                let cells = columns.indices.map { $0 < row.count ? row[$0] : "" }
                out.append("│ " + line(cells: cells) + " │")
            }
        }

        out.append("└" + rule + "┘")
        return out
    }

    /// The title row.
    ///
    /// The padding is computed against `boxWidth - 2` and then written inside
    /// the `"│ "` / `" │"` margins, which biases the title one column left of
    /// true centre. That is reproduced rather than corrected: it is what the
    /// predecessor drew, every fleet table already looks like this, and
    /// "centred" is a matter of taste where "byte-identical" is a property a
    /// test can hold.
    private func titleLine() -> String {
        let span = boxWidth - 2
        let titleWidth = DisplayWidth.of(title)
        let leading = max(0, (span - titleWidth) / 2)
        let trailing = max(0, span - leading - titleWidth - 2)
        return "│ " + DisplayWidth.spaces(leading) + title + DisplayWidth.spaces(trailing) + " │"
    }
}
