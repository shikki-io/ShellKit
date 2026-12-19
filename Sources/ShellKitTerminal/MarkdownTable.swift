import Foundation

// MARK: - MarkdownTable

/// A GitHub-flavoured markdown table, for output that is read in a PR body, an issue or a report rather than in a
/// terminal.
///
/// ``BoxedTable`` is the terminal form: it pads every cell to a fixed display width and draws box-drawing borders,
/// which markdown neither needs nor tolerates. The two therefore differ in geometry rather than in style, so this
/// is a sibling type and not a theme — a markdown renderer that padded to display columns would emit the right
/// characters and the wrong table.
///
/// Callers that hand-build `"| \(a) | \(b) |"` get three things here they usually forget: a cell containing `|`
/// is escaped instead of silently adding a column, a newline inside a cell becomes `<br>` instead of ending the
/// row, and a ragged row is padded rather than shifting every later cell one column left.
public struct MarkdownTable: Sendable, Equatable {

    // MARK: - Alignment

    /// How a column's cells sit, rendered as markdown's own colon markers.
    public enum Alignment: String, Sendable, Equatable, CaseIterable {
        case leading, center, trailing

        /// The separator cell that declares this alignment.
        var marker: String {
            switch self {
            case .leading: "---"
            case .center: ":---:"
            case .trailing: "---:"
            }
        }
    }

    // MARK: - Column

    /// One column: its header, and how its cells sit.
    public struct Column: Sendable, Equatable {
        public let title: String
        public let alignment: Alignment

        public init(_ title: String, alignment: Alignment = .leading) {
            self.title = title
            self.alignment = alignment
        }
    }

    /// Left to right.
    public let columns: [Column]

    /// Rendered above the table when it is not empty.
    public let caption: String?

    public init(columns: [Column], caption: String? = nil) {
        self.columns = columns
        self.caption = caption
    }

    // MARK: - Rendering

    /// The table as markdown lines: caption, header, separator, then one line per row.
    ///
    /// A row with fewer cells than there are columns is padded with empty cells; a row with more is cut, because a
    /// wider row would silently invent a column that has no header.
    public func render(rows: [[String]]) -> [String] {
        guard !columns.isEmpty else { return [] }
        let header = "| " + columns.map { Self.escape($0.title) }.joined(separator: " | ") + " |"
        let separator = "|" + columns.map { " \($0.alignment.marker) " }.joined(separator: "|") + "|"
        let body = rows.map { row in
            let cells = (0..<columns.count).map { index in
                index < row.count ? Self.escape(row[index]) : ""
            }
            return "| " + cells.joined(separator: " | ") + " |"
        }
        return (caption.map { [$0, ""] } ?? []) + [header, separator] + body
    }

    /// The same table as one string.
    public func rendered(rows: [[String]]) -> String {
        render(rows: rows).joined(separator: "\n")
    }

    /// Makes a cell safe to sit between two pipes.
    ///
    /// A literal `|` would end the cell, and a newline would end the row — both turn one wrong value into a
    /// malformed table rather than a visible error, which is why this is not the caller's job.
    static func escape(_ cell: String) -> String {
        cell
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "|", with: "\\|")
            .replacingOccurrences(of: "\r\n", with: "<br>")
            .replacingOccurrences(of: "\n", with: "<br>")
    }
}
