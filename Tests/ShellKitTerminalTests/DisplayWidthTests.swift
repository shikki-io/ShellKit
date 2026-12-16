import Testing
@testable import ShellKitTerminal

/// The width rule everything else in the module measures through. CJK and
/// emoji are the two cases the renderer this extracts got wrong, so they are
/// asserted here as values before they are asserted as boxes in
/// `BoxedTableParityTests`.
@Suite("DisplayWidth counts terminal columns, not characters")
struct DisplayWidthTests {

    @Test("ASCII is one column per character")
    func asciiIsOnePerCharacter() {
        #expect(DisplayWidth.of("") == 0)
        #expect(DisplayWidth.of("alpha") == 5)
        #expect(DisplayWidth.of("a-very-long-name-here") == 21)
    }

    @Test("East Asian wide characters are two columns each")
    func wideCharactersAreTwoColumns() {
        #expect(DisplayWidth.of("日本語テスト") == 12, "6 characters, 12 columns")
        #expect("日本語テスト".count == 6, "the count that misled the predecessor")
        #expect(DisplayWidth.of("한글") == 4)
        #expect(DisplayWidth.of("ＡＢ") == 4, "fullwidth Latin")
        #expect(DisplayWidth.of("日a本") == 5, "mixed")
    }

    @Test("emoji are two columns, and a ZWJ sequence is still one glyph")
    func emojiAreTwoColumns() {
        #expect(DisplayWidth.of("🚀") == 2)
        #expect(DisplayWidth.of("🚀🚀🚀") == 6)
        #expect(DisplayWidth.of("👩‍💻") == 2, "one grapheme cluster, one glyph, two columns")
        #expect(DisplayWidth.of("🇯🇵") == 2, "a regional-indicator flag is one cluster")
    }

    @Test("a variation selector decides presentation, and so decides width")
    func variationSelectorsDecideWidth() {
        #expect(DisplayWidth.of("\u{2764}\u{FE0F}") == 2, "heart forced to emoji presentation")
        #expect(DisplayWidth.of("\u{2764}\u{FE0E}") == 1, "heart forced to text presentation")
    }

    @Test("combining marks and controls take no columns of their own")
    func zeroWidthScalars() {
        #expect(DisplayWidth.of("e\u{0301}") == 1, "e + combining acute is one cluster, one column")
        #expect(DisplayWidth.of("\u{200B}") == 0, "zero-width space")
        #expect(DisplayWidth.of("\u{0000}") == 0)
    }

    @Test("ANSI escape bytes are never counted and never shown")
    func ansiIsNotCounted() {
        let styled = "\u{1B}[1mNAME\u{1B}[0m"
        #expect(styled.count == 12)
        #expect(DisplayWidth.of(styled) == 4, "4 visible columns")
        #expect(DisplayWidth.plain(styled) == "NAME")
        #expect(DisplayWidth.of("\u{1B}[38;2;189;147;249mx\u{1B}[0m") == 1, "truecolour SGR")
        #expect(DisplayWidth.of("\u{1B}]8;;https://example.com\u{07}link\u{1B}]8;;\u{07}") == 4, "OSC hyperlink")
    }

    // MARK: - Truncation

    @Test("a string that fits is returned untouched, byte for byte")
    func fittingStringIsUntouched() {
        #expect(DisplayWidth.truncate("alpha", to: 10) == "alpha")
        #expect(DisplayWidth.truncate("alpha", to: 5) == "alpha", "exactly fitting is still fitting")
        #expect(DisplayWidth.truncate("日本", to: 4) == "日本")
    }

    @Test("a cut is marked with an ellipsis and never exceeds the width")
    func truncationMarksTheCut() {
        #expect(DisplayWidth.truncate("a-very-long-name-here", to: 10) == "a-very-lo…")
        #expect(DisplayWidth.of(DisplayWidth.truncate("a-very-long-name-here", to: 10)) == 10)
        #expect(DisplayWidth.truncate("abcdef", to: 0).isEmpty)
    }

    @Test("an empty ellipsis reproduces a silent hard cut")
    func emptyEllipsisCutsSilently() {
        #expect(DisplayWidth.truncate("a-very-long-name-here", to: 10, ellipsis: "") == "a-very-lon")
    }

    @Test("a cut never splits a wide character in half")
    func wideCharactersAreNotSplit() {
        let cut = DisplayWidth.truncate("日本語テスト", to: 5, ellipsis: "")
        #expect(cut == "日本", "a third 2-column glyph would make 6")
        #expect(DisplayWidth.of(cut) <= 5)
    }

    @Test("a cut keeps escapes whole and closes the colour it opened")
    func truncationPreservesEscapes() {
        let cut = DisplayWidth.truncate("\u{1B}[31mabcdefgh\u{1B}[0m", to: 4)
        #expect(DisplayWidth.of(cut) == 4)
        #expect(DisplayWidth.plain(cut) == "abc…")
        #expect(cut.hasPrefix("\u{1B}[31m"), "the colour it opened with survives")
        #expect(cut.hasSuffix(ANSIStyle.reset), "and is closed, so it cannot bleed into the next cell")
    }

    @Test("a plain cut gains no reset, so plain output stays byte-plain")
    func plainCutGainsNoReset() {
        #expect(!DisplayWidth.truncate("abcdefgh", to: 4).contains("\u{1B}"))
    }

    @Test("middle truncation keeps both ends")
    func middleTruncationKeepsBothEnds() {
        let cut = DisplayWidth.truncate("abcdefghij", to: 7, side: .middle)
        #expect(DisplayWidth.of(cut) == 7)
        #expect(cut.hasPrefix("abc"))
        #expect(cut.hasSuffix("ij"))
        #expect(cut.contains("…"))
    }

    @Test("an ellipsis as wide as the budget leaves no room to mark anything")
    func ellipsisWiderThanBudgetIsDropped() {
        #expect(DisplayWidth.truncate("abcdef", to: 1) == "a", "no room for both a character and a marker")
    }

    // MARK: - Padding

    @Test("padding reaches exactly the asked-for column count")
    func paddingIsByColumn() {
        #expect(DisplayWidth.pad("abc", to: 6) == "abc   ")
        #expect(DisplayWidth.pad("abc", to: 6, alignment: .trailing) == "   abc")
        #expect(DisplayWidth.pad("abc", to: 7, alignment: .center) == "  abc  ")
        #expect(DisplayWidth.pad("日本", to: 6) == "日本  ", "4 columns used, 2 added — not 4")
        #expect(DisplayWidth.pad("abcdef", to: 3) == "abcdef", "never truncates")
    }

    @Test("fit lands on the exact width whether it had to cut or to pad")
    func fitIsExact() {
        for text in ["", "a", "alpha", "日本語テスト", "🚀🚀🚀", "\u{1B}[1mbold\u{1B}[0m"] {
            for width in [1, 3, 6, 10, 20] {
                #expect(
                    DisplayWidth.of(DisplayWidth.fit(text, to: width)) == width,
                    "fit(\(text.debugDescription), to: \(width)) must occupy exactly \(width) columns"
                )
            }
        }
    }
}
