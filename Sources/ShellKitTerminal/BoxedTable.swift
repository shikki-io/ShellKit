
import Foundation

// MARK: - BoxedTable

/// The bordered, titled table the fleet's CLI list verbs draw, extracted from shikki's `TerminalTable` with its box geometry unchanged.
/// Widths are display columns and cuts keep escapes; for columns that narrow and drop by importance, use ``TerminalTableLayout``.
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

    /// The whole box, one string per line, no trailing newlines; a short row renders its missing cells empty.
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

    /// The title row, one column left of true centre, byte-identical to what the predecessor drew.
    private func titleLine() -> String {
        let span = boxWidth - 2
        let titleWidth = DisplayWidth.of(title)
        let leading = max(0, (span - titleWidth) / 2)
        let trailing = max(0, span - leading - titleWidth - 2)
        return "│ " + DisplayWidth.spaces(leading) + title + DisplayWidth.spaces(trailing) + " │"
    }
}
