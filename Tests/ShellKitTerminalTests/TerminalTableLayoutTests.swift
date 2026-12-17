import Testing
@testable import ShellKitTerminal

/// The fit rules, each asserted from a literal width so none of them depends
/// on the terminal the suite happens to run in.
@Suite("TerminalTableLayout drops by priority, then squeezes, then truncates")
struct TerminalTableLayoutTests {

    private let columns = [
        TerminalColumn("NAME", priority: 100),
        TerminalColumn("STATUS", priority: 50),
        TerminalColumn("UPDATED", priority: 10),
    ]

    private let rows = [
        ["alpha", "running", "2026-12-16"],
        ["beta", "idle", "2026-12-15"],
    ]

    private func layout() -> TerminalTableLayout { TerminalTableLayout(columns: columns) }

    // MARK: - Natural width

    @Test("a column is as wide as its widest cell or its header, whichever is wider")
    func naturalWidthIsTheWidestCell() {
        let resolved = layout().resolve(rows: rows, width: 200)
        #expect(resolved.map(\.column.title) == ["NAME", "STATUS", "UPDATED"])
        #expect(resolved[0].width == 5, "NAME is 4, alpha is 5")
        #expect(resolved[1].width == 7, "STATUS is 6, running is 7")
        #expect(resolved[2].width == 10, "the dates are 10, the header 7")
    }

    @Test("maxWidth caps a column however long its content is")
    func maxWidthCaps() {
        let wide = TerminalTableLayout(columns: [TerminalColumn("NOTE", priority: 1, maxWidth: 8)])
        let resolved = wide.resolve(rows: [["a note far longer than eight columns"]], width: 200)
        #expect(resolved[0].width == 8)
    }

    // MARK: - Dropping

    @Test("the lowest-priority column is dropped first when the table will not fit")
    func lowestPriorityDropsFirst() {
        let resolved = layout().resolve(rows: rows, width: 20)
        #expect(resolved.map(\.column.title) == ["NAME", "STATUS"], "UPDATED, priority 10, goes first")
    }

    @Test("dropping continues until the rest fit, highest priority last to go")
    func droppingContinuesUntilItFits() {
        #expect(layout().resolve(rows: rows, width: 8).map(\.column.title) == ["NAME"])
    }

    @Test("at least one column always survives, narrowed to its minimum")
    func oneColumnAlwaysSurvives() {
        let resolved = layout().resolve(rows: rows, width: 1)
        #expect(resolved.count == 1)
        #expect(resolved[0].column.title == "NAME", "the highest priority is the one kept")
        #expect(resolved[0].width >= 1)
    }

    @Test("a tie in priority is broken by position, the rightmost going first")
    func tiesBreakRightmostFirst() {
        let tied = TerminalTableLayout(columns: [
            TerminalColumn("A", priority: 1),
            TerminalColumn("B", priority: 1),
            TerminalColumn("C", priority: 1),
        ])
        let resolved = tied.resolve(rows: [["aaaa", "bbbb", "cccc"]], width: 10)
        #expect(resolved.map(\.column.title) == ["A", "B"])
    }

    @Test("a column that would fall below its minWidth is dropped instead of squeezed to nothing")
    func minWidthIsAFloor() {
        let resolved = layout().resolve(rows: rows, width: 16)
        for column in resolved {
            #expect(column.width >= column.column.minWidth)
        }
    }

    // MARK: - Squeezing

    @Test("the widest column pays for the overflow first")
    func widestColumnSqueezesFirst() {
        let resolved = layout().resolve(rows: rows, width: 24)
        let byTitle = Dictionary(uniqueKeysWithValues: resolved.map { ($0.column.title, $0.width) })
        #expect(byTitle["UPDATED"] ?? 0 < 10, "the 10-wide column gave ground")
        #expect(byTitle["NAME"] == 5, "the 5-wide column was not touched while a wider one could pay")
    }

    @Test("a resolved table never exceeds the width it was given")
    func resolvedTableFits() {
        for width in 1...40 {
            let resolved = layout().resolve(rows: rows, width: width)
            let used = resolved.reduce(0) { $0 + $1.width } + max(0, resolved.count - 1) * 2
            #expect(used <= max(width, resolved[0].column.minWidth), "width \(width) produced \(used) columns")
        }
    }

    // MARK: - Rendering

    @Test("every rendered line is the same width, whatever the content")
    func everyLineIsTheSameWidth() {
        let mixed = [
            ["alpha", "running", "2026-12-16"],
            ["日本語テスト", "停止中", "2026-12-15"],
            ["🚀 launcher", "idle", "2026-12-14"],
        ]
        for width in [12, 20, 30, 60] {
            let lines = layout().render(rows: mixed, width: width, theme: PlainTheme())
            let widths = Set(lines.map(DisplayWidth.of))
            #expect(widths.count == 1, "at width \(width) the lines differed: \(widths.sorted())")
        }
    }

    @Test("a dropped column takes its cells with it, and the rest stay in their own columns")
    func droppedColumnsTakeTheirCells() {
        let resolved = layout().resolve(rows: rows, width: 20)
        let line = layout().row(["alpha", "running", "2026-12-16"], resolved: resolved)
        #expect(DisplayWidth.plain(line).contains("alpha"))
        #expect(DisplayWidth.plain(line).contains("running"))
        #expect(!DisplayWidth.plain(line).contains("2026"), "the dropped column's cell is not rendered")
    }

    @Test("a trailing column is right-aligned when it asks to be")
    func alignmentIsHonoured() {
        let numeric = TerminalTableLayout(columns: [
            TerminalColumn("COUNT", priority: 1, alignment: .trailing),
        ])
        let resolved = numeric.resolve(rows: [["7"], ["1234"]], width: 20)
        #expect(resolved[0].width == 5, "the header COUNT is the widest thing in the column")
        #expect(numeric.row(["7"], resolved: resolved) == "    7")
        #expect(numeric.row(["1234"], resolved: resolved) == " 1234", "the digits line up on the right")
    }

    @Test("the header is styled as a header and the rows are not")
    func headerIsStyled() {
        let resolved = layout().resolve(rows: rows, width: 60)
        #expect(layout().header(resolved, theme: ANSITheme()).contains(ANSIStyle.bold))
        #expect(!layout().row(rows[0], resolved: resolved).contains("\u{1B}"))
        #expect(!layout().header(resolved, theme: PlainTheme()).contains("\u{1B}"))
    }

    @Test("no columns renders nothing rather than an empty box")
    func noColumnsRendersNothing() {
        #expect(TerminalTableLayout(columns: []).render(rows: rows, width: 40, theme: PlainTheme()).isEmpty)
    }

    @Test("a row shorter than the column list renders its missing cells empty")
    func shortRowsAreTolerated() {
        let resolved = layout().resolve(rows: rows, width: 60)
        let line = layout().row(["alpha"], resolved: resolved)
        #expect(DisplayWidth.of(line) == DisplayWidth.of(layout().row(rows[0], resolved: resolved)))
    }
}
