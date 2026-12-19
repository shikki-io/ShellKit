import Foundation
import Testing

@testable import ShellKitTerminal

@Suite("markdown table")
struct MarkdownTableTests {
    static let columns = [
        MarkdownTable.Column("candidate"),
        MarkdownTable.Column("verdict", alignment: .center),
        MarkdownTable.Column("margin", alignment: .trailing),
    ]

    @Test("a table renders a header, its alignment markers and one line per row")
    func rendersHeaderAndRows() {
        let table = MarkdownTable(columns: Self.columns)
        let text = table.rendered(rows: [["nio", "streams", "12 ms"], ["urlsession", "buffers", "480 ms"]])
        #expect(text == """
            | candidate | verdict | margin |
            | --- | :---: | ---: |
            | nio | streams | 12 ms |
            | urlsession | buffers | 480 ms |
            """)
    }

    @Test("a caption sits above the table, separated by a blank line")
    func captionLeadsTheTable() {
        let table = MarkdownTable(columns: [MarkdownTable.Column("a")], caption: "macOS, events 50 ms apart")
        #expect(table.render(rows: [["1"]]).prefix(2) == ["macOS, events 50 ms apart", ""])
    }

    @Test("a pipe inside a cell is escaped, so it cannot invent a column")
    func pipeInACellIsEscaped() {
        let table = MarkdownTable(columns: [MarkdownTable.Column("cmd"), MarkdownTable.Column("note")])
        let rendered = table.rendered(rows: [["ls | wc", "piped"]])
        #expect(rendered.hasSuffix("| ls \\| wc | piped |"))
        // WHY: the row must still hold exactly two cells — an unescaped pipe would make three.
        let lastRow = try? #require(rendered.split(separator: "\n").last)
        #expect(lastRow?.components(separatedBy: " | ").count == 2)
    }

    @Test("a newline inside a cell becomes <br>, so it cannot end the row")
    func newlineInACellBecomesBreak() {
        let table = MarkdownTable(columns: [MarkdownTable.Column("detail")])
        let rendered = table.rendered(rows: [["first\nsecond"], ["crlf\r\nrow"]])
        #expect(rendered.contains("| first<br>second |"))
        #expect(rendered.contains("| crlf<br>row |"))
        #expect(rendered.split(separator: "\n").count == 4, "header, separator and exactly two body rows")
    }

    @Test("a short row is padded and a long one is cut, so columns never shift")
    func raggedRowsKeepTheirColumns() {
        let table = MarkdownTable(columns: [MarkdownTable.Column("a"), MarkdownTable.Column("b")])
        let rendered = table.rendered(rows: [["only"], ["one", "two", "three"]])
        #expect(rendered.contains("| only |  |"))
        #expect(rendered.contains("| one | two |"))
        #expect(!rendered.contains("three"), "a cell with no header would be invented, not rendered")
    }

    @Test("a table with no columns renders nothing rather than an empty frame")
    func noColumnsRendersNothing() {
        #expect(MarkdownTable(columns: []).render(rows: [["x"]]).isEmpty)
    }
}
