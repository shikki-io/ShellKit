
import Foundation

// MARK: - ResolvedColumn

/// A column that survived the fit, with the width it was actually given.
public struct ResolvedColumn: Sendable, Equatable {
    /// The column as declared.
    public let column: TerminalColumn
    /// Its index in the ORIGINAL column list, so a caller can pick the matching
    /// cell out of a row after some columns were dropped.
    public let sourceIndex: Int
    /// Columns granted.
    public let width: Int
}

// MARK: - TerminalTableLayout

/// Decides which columns fit and how wide each is, then renders rows; pure, so every fit rule is assertable from a literal.
/// Order: natural width, drop the lowest-priority column while too wide, squeeze the widest first, truncate each cell.
public struct TerminalTableLayout: Sendable {

    /// The columns, in author order.
    public let columns: [TerminalColumn]

    /// Separator rendered between two cells.
    public let gap: String

    public init(columns: [TerminalColumn], gap: String = "  ") {
        self.columns = columns
        self.gap = gap
    }

    // MARK: - Fitting

    /// Which columns survive `width`, and how wide each is; a short row is read as having empty trailing cells.
    public func resolve(rows: [[String]], width: Int) -> [ResolvedColumn] {
        guard !columns.isEmpty else { return [] }

        var natural = columns.indices.map { index in
            let cells = rows.map { cell($0, index) }
            let widest = ([columns[index].title] + cells).map(DisplayWidth.of).max() ?? 0
            return min(widest, columns[index].maxWidth ?? Int.max)
        }

        var surviving = Array(columns.indices)
        let gapWidth = DisplayWidth.of(gap)

        func total(_ indices: [Int]) -> Int {
            indices.reduce(0) { $0 + natural[$1] } + max(0, indices.count - 1) * gapWidth
        }

        while surviving.count > 1, total(surviving) > width {
            let victim = surviving.enumerated().min { left, right in
                let leftPriority = columns[left.element].priority
                let rightPriority = columns[right.element].priority
                if leftPriority != rightPriority { return leftPriority < rightPriority }
                return left.element > right.element
            }
            guard let victim else { break }
            surviving.remove(at: victim.offset)
        }

        squeeze(&natural, surviving: surviving, width: width, gapWidth: gapWidth)

        return surviving.map {
            ResolvedColumn(column: columns[$0], sourceIndex: $0, width: max(1, natural[$0]))
        }
    }

    /// Take the overflow out of the widest columns first, never below their minimum; a column at its minimum is skipped.
    private func squeeze(_ natural: inout [Int], surviving: [Int], width: Int, gapWidth: Int) {
        func overflow() -> Int {
            surviving.reduce(0) { $0 + natural[$1] } + max(0, surviving.count - 1) * gapWidth - width
        }

        while overflow() > 0 {
            let shrinkable = surviving.filter { natural[$0] > columns[$0].minWidth }
            guard let widest = shrinkable.max(by: { natural[$0] < natural[$1] }) else { return }
            natural[widest] -= 1
        }
    }

    // MARK: - Rendering

    /// The header line, each title fitted to its column, with the theme applied to the whole line so no reset splits two columns.
    public func header(_ resolved: [ResolvedColumn], theme: some TerminalTheme) -> String {
        theme.style(line(resolved.map(\.column.title), resolved: resolved), as: .header)
    }

    /// One row's cells, fitted to the resolved columns.
    public func row(_ cells: [String], resolved: [ResolvedColumn]) -> String {
        line(resolved.map { cell(cells, $0.sourceIndex) }, resolved: resolved)
    }

    /// The whole table: a header line then one line per row; no columns gives the empty array, no rows just the header.
    public func render(
        rows: [[String]],
        width: Int,
        theme: some TerminalTheme
    ) -> [String] {
        let resolved = resolve(rows: rows, width: width)
        guard !resolved.isEmpty else { return [] }
        return [header(resolved, theme: theme)] + rows.map { row($0, resolved: resolved) }
    }

    private func line(_ cells: [String], resolved: [ResolvedColumn]) -> String {
        zip(cells, resolved).map { cell, column in
            DisplayWidth.fit(
                cell,
                to: column.width,
                alignment: column.column.alignment,
                side: column.column.truncation
            )
        }
        .joined(separator: gap)
    }

    private func cell(_ cells: [String], _ index: Int) -> String {
        index < cells.count ? cells[index] : ""
    }
}
