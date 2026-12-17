import Testing
@testable import ShellKitTerminal

// MARK: - Golden

/// Output captured from the predecessor, `TerminalTable.render(rows:an:)` run on the non-TTY path, as Swift literals.
/// They are the contract of the extraction; the last two deliberately differ and are kept as evidence of the fixed defect.
private enum Golden {
    static let ascii = [
        "┌──────────────────────────────┐",
        "│              Pool            │",
        "├──────────────────────────────┤",
        "│ NAME        STATUS    PID    │",
        "├──────────────────────────────┤",
        "│ alpha       running   123    │",
        "│ beta        idle      4567   │",
        "└──────────────────────────────┘",
    ]

    static let empty = [
        "┌──────────────────────────────┐",
        "│              Pool            │",
        "├──────────────────────────────┤",
        "│ NAME        STATUS    PID    │",
        "├──────────────────────────────┤",
        "│ no agents                    │",
        "└──────────────────────────────┘",
    ]

    static let overflow = [
        "┌──────────────────────────────┐",
        "│              Pool            │",
        "├──────────────────────────────┤",
        "│ NAME        STATUS    PID    │",
        "├──────────────────────────────┤",
        "│ a-very-lon  running   123    │",
        "└──────────────────────────────┘",
    ]

    static let singleColumn = [
        "┌────────────────┐",
        "│      Scopes    │",
        "├────────────────┤",
        "│ SCOPE          │",
        "├────────────────┤",
        "│ ShellKit       │",
        "│ ShellKitStop   │",
        "└────────────────┘",
    ]

    /// The defect: `日本語テスト` is 6 characters and 12 columns, padded to 10 characters, so the right edge sits 2 columns out.
    static let cjk = [
        "┌──────────────────────────────┐",
        "│              Pool            │",
        "├──────────────────────────────┤",
        "│ NAME        STATUS    PID    │",
        "├──────────────────────────────┤",
        "│ 日本語テスト      running   123    │",
        "└──────────────────────────────┘",
    ]

    /// The same defect, 3 columns out: `🚀🚀🚀` is 3 characters and 6 columns.
    static let emoji = [
        "┌──────────────────────────────┐",
        "│              Pool            │",
        "├──────────────────────────────┤",
        "│ NAME        STATUS    PID    │",
        "├──────────────────────────────┤",
        "│ 🚀🚀🚀         running   123    │",
        "└──────────────────────────────┘",
    ]
}

// MARK: - BoxedTableParityTests

/// The extraction preserves behaviour where the predecessor was right and differs where it was wrong; both halves are asserted.
@Suite("BoxedTable reproduces the renderer it extracts")
struct BoxedTableParityTests {

    /// The predecessor's own columns and empty message, from its callers.
    private func poolTable(ellipsis: String = "") -> BoxedTable {
        BoxedTable(
            title: "Pool",
            columns: [.init("NAME", width: 10), .init("STATUS", width: 8), .init("PID", width: 6)],
            emptyMessage: "no agents",
            ellipsis: ellipsis
        )
    }

    // MARK: - Byte-identical

    @Test("rows of ASCII render byte-identically to the predecessor")
    func asciiIsByteIdentical() {
        let rendered = poolTable().render(
            rows: [["alpha", "running", "123"], ["beta", "idle", "4567"]],
            theme: PlainTheme()
        )
        #expect(rendered == Golden.ascii)
    }

    @Test("an empty list renders byte-identically, dim message and all")
    func emptyIsByteIdentical() {
        #expect(poolTable().render(rows: [], theme: PlainTheme()) == Golden.empty)
    }

    @Test("a hard cut reproduces the predecessor's silent truncation")
    func overflowIsByteIdenticalWithoutAnEllipsis() {
        let rendered = poolTable().render(
            rows: [["a-very-long-name-here", "running", "123"]],
            theme: PlainTheme()
        )
        #expect(rendered == Golden.overflow)
    }

    @Test("a one-column table renders byte-identically")
    func singleColumnIsByteIdentical() {
        let table = BoxedTable(
            title: "Scopes",
            columns: [.init("SCOPE", width: 14)],
            emptyMessage: "none",
            ellipsis: ""
        )
        #expect(table.render(rows: [["ShellKit"], ["ShellKitStop"]], theme: PlainTheme()) == Golden.singleColumn)
    }

    // MARK: - Deliberate divergence

    @Test("a wide-character row closes where every other row closes, and the predecessor's did not")
    func wideCharactersNoLongerBreakTheBox() {
        let rendered = poolTable().render(rows: [["日本語テスト", "running", "123"]], theme: PlainTheme())

        #expect(rendered != Golden.cjk, "reproducing the defect would make the extraction pointless")
        #expect(
            DisplayWidth.of(Golden.cjk[5]) == DisplayWidth.of(Golden.cjk[0]) + 6,
            "the predecessor's row ran 6 columns past its own border"
        )
        #expect(rendered.map(DisplayWidth.of).allSatisfy { $0 == DisplayWidth.of(rendered[0]) })
        #expect(rendered[5] == "│ 日本語テス  running   123    │", "5 glyphs is exactly the 10 columns granted")

        let marked = poolTable(ellipsis: "…").render(rows: [["日本語テスト", "running", "123"]], theme: PlainTheme())
        #expect(marked[5] == "│ 日本語テ…   running   123    │", "4 glyphs and a marker, padded to 10")
        #expect(DisplayWidth.of(marked[5]) == DisplayWidth.of(marked[0]))
    }

    @Test("an emoji row closes where every other row closes")
    func emojiNoLongerBreaksTheBox() {
        let rendered = poolTable(ellipsis: "…").render(rows: [["🚀🚀🚀", "running", "123"]], theme: PlainTheme())

        #expect(rendered != Golden.emoji)
        #expect(
            DisplayWidth.of(Golden.emoji[5]) == DisplayWidth.of(Golden.emoji[0]) + 3,
            "the predecessor's row ran 3 columns past its own border"
        )
        #expect(rendered.map(DisplayWidth.of).allSatisfy { $0 == DisplayWidth.of(rendered[0]) })
    }

    // MARK: - Invariants

    @Test("every line of a box is exactly as wide as the box, whatever the content")
    func everyLineIsTheBoxWidth() {
        let table = poolTable(ellipsis: "…")
        let rows = [
            ["alpha", "running", "123"],
            ["日本語テスト", "停止", "9"],
            ["🚀 launch", "idle", "4567"],
            ["a-very-long-name-here", "running", "123"],
            ["e\u{0301}", "ok", "1"],
            [],
        ]
        for line in table.render(rows: rows, theme: PlainTheme()) {
            #expect(DisplayWidth.of(line) == table.boxWidth)
        }
    }

    @Test("a row with fewer cells than columns renders the rest empty rather than trapping")
    func shortRowsAreTolerated() {
        let rendered = poolTable().render(rows: [["alpha"]], theme: PlainTheme())
        #expect(rendered.count == Golden.ascii.count - 1)
        #expect(rendered[5] == "│ alpha                        │")
    }

    @Test("the plain theme emits no escape byte anywhere in the box")
    func plainThemeEmitsNoEscapes() {
        let rendered = poolTable().render(rows: [["alpha", "running", "123"]], theme: PlainTheme())
        #expect(!rendered.joined().contains("\u{1B}"))
    }

    @Test("a themed box styles the header and the empty message, and nothing else")
    func themedBoxStylesHeaderAndEmptyMessage() {
        let rendered = poolTable().render(rows: [["alpha", "running", "123"]], theme: ANSITheme())
        #expect(rendered[3].contains(ANSIStyle.bold), "the header is emphasised")
        #expect(!rendered[5].contains("\u{1B}"), "a data row is not")
        #expect(rendered.map(DisplayWidth.of).allSatisfy { $0 == poolTable().boxWidth })

        let blank = poolTable().render(rows: [], theme: ANSITheme())
        #expect(blank[5].contains(ANSIStyle.dim))
    }
}
