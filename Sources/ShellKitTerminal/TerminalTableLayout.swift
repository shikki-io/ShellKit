//
//  TerminalTableLayout.swift
//  ShellKitTerminal
//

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

/// Decides which columns fit and how wide each one is, then renders rows.
///
/// Pure: it is handed the cells and a width, reads nothing, and returns
/// strings. Every fit rule in this module is therefore assertable from a
/// literal, which is the only reason the CJK and emoji cases below can be
/// pinned as fixtures.
///
/// ## The fit, in order
///
/// 1. **Natural width** per column: the widest of its header and its cells, in
///    display columns, capped by ``TerminalColumn/maxWidth``.
/// 2. **Drop**, while the total exceeds the available width: remove the
///    lowest-priority column still present (ties broken by the rightmost, so
///    column order is the author's second vote). At least one column always
///    survives — a table with no columns says nothing, and a 1-column table
///    narrowed to its minimum still names the rows.
/// 3. **Squeeze** the remainder proportionally, no column below its
///    ``TerminalColumn/minWidth``, taking from the widest first so one long
///    free-text column pays before four short ones.
/// 4. **Truncate** each cell to its column's final width, by display width and
///    on the side the column asked for.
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

    /// Which columns survive `width`, and how wide each is.
    ///
    /// - Parameters:
    ///   - rows: every row's cells, in author column order. Rows shorter than
    ///     the column list are read as having empty trailing cells rather than
    ///     trapping, because a caller assembling rows from optional fields will
    ///     produce them.
    ///   - width: the columns available to the whole table, gaps included.
    /// - Returns: the surviving columns, left to right in author order.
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

    /// Take the overflow out of the widest columns first, never below their
    /// minimum. A column already at its minimum is skipped, so a pass that can
    /// free nothing ends rather than spinning.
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

    /// The header line, each title fitted to its resolved column.
    ///
    /// The theme is applied to the WHOLE line rather than per cell so that a
    /// theme emitting a reset cannot land between two columns and leave the
    /// padding unstyled — and so the line's display width is the sum of the
    /// column widths whatever the theme does.
    public func header(_ resolved: [ResolvedColumn], theme: some TerminalTheme) -> String {
        theme.style(line(resolved.map(\.column.title), resolved: resolved), as: .header)
    }

    /// One row's cells, fitted to the resolved columns.
    public func row(_ cells: [String], resolved: [ResolvedColumn]) -> String {
        line(resolved.map { cell(cells, $0.sourceIndex) }, resolved: resolved)
    }

    /// The whole table: a header line followed by one line per row.
    ///
    /// Returns the empty array for no columns. A caller with no rows gets just
    /// the header, and decides for itself what an empty list should say —
    /// ``BoxedTable`` is the type that has an opinion about that.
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
