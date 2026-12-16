import CoreKit
import Testing
@testable import ShellKitTerminal

/// The degradation rule: a pipe, `NO_COLOR` and a dumb terminal see no escape
/// byte. Asserted on the device resolution and on the theme, because either
/// one getting it wrong puts colour into a log file.
@Suite("A terminal that cannot take colour is never sent any")
struct TerminalThemeTests {

    private func environment(_ pairs: [TerminalEnvKey: String] = [:]) -> TypedEnvironment {
        TypedEnvironment(Dictionary(uniqueKeysWithValues: pairs.map { ($0.key.rawValue, $0.value) }))
    }

    // MARK: - Device resolution

    @Test("a terminal takes colour and a pipe does not")
    func ttyTakesColourAndAPipeDoesNot() {
        #expect(TerminalInfo.detect(environment: environment(), isTTY: true).allowsColor)
        #expect(!TerminalInfo.detect(environment: environment(), isTTY: false).allowsColor)
    }

    @Test("NO_COLOR silences a real terminal, and outranks CLICOLOR_FORCE")
    func noColorWins() {
        #expect(!TerminalInfo.detect(environment: environment([.NO_COLOR: "1"]), isTTY: true).allowsColor)
        #expect(
            !TerminalInfo.detect(environment: environment([.NO_COLOR: "1", .CLICOLOR_FORCE: "1"]), isTTY: true)
                .allowsColor
        )
    }

    @Test("an empty NO_COLOR is not set, per the convention it follows")
    func emptyNoColorIsNotSet() {
        #expect(TerminalInfo.detect(environment: environment([.NO_COLOR: ""]), isTTY: true).allowsColor)
    }

    @Test("CLICOLOR_FORCE colours a pipe, which is what a CI log asks for")
    func clicolorForceColoursAPipe() {
        #expect(TerminalInfo.detect(environment: environment([.CLICOLOR_FORCE: "1"]), isTTY: false).allowsColor)
    }

    @Test("a dumb terminal takes no colour")
    func dumbTerminalTakesNoColour() {
        #expect(!TerminalInfo.detect(environment: environment([.TERM: "dumb"]), isTTY: true).allowsColor)
        #expect(TerminalInfo.detect(environment: environment([.TERM: "xterm-256color"]), isTTY: true).allowsColor)
    }

    @Test("being a terminal and taking colour are separate answers")
    func ttyAndColourAreSeparate() {
        let silenced = TerminalInfo.detect(environment: environment([.NO_COLOR: "1"]), isTTY: true)
        #expect(silenced.isTTY, "layout still gets the real width and the pager still works")
        #expect(!silenced.allowsColor)
    }

    // MARK: - Size

    @Test("COLUMNS and LINES outrank the window size")
    func environmentSizeWins() {
        let info = TerminalInfo.detect(
            environment: environment([.COLUMNS: "120", .LINES: "40"]),
            isTTY: true,
            windowSize: (columns: 80, rows: 24)
        )
        #expect(info.width == 120)
        #expect(info.height == 40)
    }

    @Test("the window size is used when the environment names none")
    func windowSizeIsTheFallback() {
        let info = TerminalInfo.detect(environment: environment(), isTTY: true, windowSize: (columns: 100, rows: 30))
        #expect(info.width == 100)
        #expect(info.height == 30)
    }

    @Test("with no size anywhere the answer is 80x24, never unbounded")
    func sizeFallsBackTo80x24() {
        let info = TerminalInfo.detect(environment: environment(), isTTY: false)
        #expect(info.width == 80)
        #expect(info.height == 24)
        #expect(info == TerminalInfo.fallback)
    }

    @Test("a non-numeric or zero size is ignored rather than believed")
    func nonsenseSizesAreIgnored() {
        let info = TerminalInfo.detect(
            environment: environment([.COLUMNS: "wide", .LINES: "0"]),
            isTTY: true,
            windowSize: (columns: 90, rows: 25)
        )
        #expect(info.width == 90)
        #expect(info.height == 25)
    }

    // MARK: - Themes

    @Test("the plain theme returns every role's text byte for byte")
    func plainThemeChangesNothing() {
        let theme = PlainTheme()
        for role in TerminalRole.allCases {
            #expect(theme.style("text", as: role) == "text")
        }
    }

    @Test("the ANSI theme wraps text and always closes what it opened")
    func ansiThemeWrapsAndResets() {
        let theme = ANSITheme()
        for role in TerminalRole.allCases {
            let styled = theme.style("text", as: role)
            #expect(styled.hasSuffix(ANSIStyle.reset), "\(role) left a sequence open")
            #expect(DisplayWidth.plain(styled) == "text")
            #expect(DisplayWidth.of(styled) == 4, "styling must not change the width layout already measured")
        }
    }

    @Test("styling an empty string emits nothing at all")
    func emptyTextIsNotStyled() {
        #expect(ANSITheme().style("", as: .error).isEmpty)
    }

    @Test("every role is distinguishable, so none is silently an alias of another")
    func rolesAreDistinct() {
        let theme = ANSITheme()
        let rendered = TerminalRole.allCases.map { theme.style("x", as: $0) }
        #expect(Set(rendered).count >= 7, "emphasis and header may share bold; the rest must differ")
    }

    @Test("resolution hands back the plain theme whenever colour is not allowed")
    func resolutionDegradesToPlain() {
        let piped = TerminalInfo.detect(environment: environment(), isTTY: false)
        let terminal = TerminalInfo.detect(environment: environment(), isTTY: true)

        #expect(PlainTheme.resolved(for: piped).style("x", as: .error) == "x")
        #expect(PlainTheme.resolved(for: terminal).style("x", as: .error) != "x")

        let silenced = TerminalInfo.detect(environment: environment([.NO_COLOR: "1"]), isTTY: true)
        #expect(PlainTheme.resolved(for: silenced).style("x", as: .error) == "x")
    }

    @Test("a whole table rendered for a piped device holds no escape byte")
    func pipedTableIsPlain() {
        let piped = TerminalInfo.detect(environment: environment(), isTTY: false)
        let theme = PlainTheme.resolved(for: piped)
        let layout = TerminalTableLayout(columns: [
            TerminalColumn("NAME", priority: 10),
            TerminalColumn("STATUS", priority: 5),
        ])
        let lines = layout.render(rows: [["alpha", "running"]], width: piped.width, theme: theme)
        #expect(!lines.joined().contains("\u{1B}"))
    }
}
