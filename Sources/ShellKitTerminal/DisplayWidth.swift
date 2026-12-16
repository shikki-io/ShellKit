//
//  DisplayWidth.swift
//  ShellKitTerminal
//

import Foundation

// MARK: - TruncationSide

/// Which part of an over-long cell is sacrificed.
public enum TruncationSide: Sendable, Equatable, CaseIterable {
    /// Keep the head, drop the tail: `"a-very-long-name" -> "a-very-lo…"`. The
    /// default, because the left of a name, a path segment or an id is the part
    /// that distinguishes it.
    case tail

    /// Keep both ends, drop the middle: `"a-very-long-name" -> "a-ve…name"`.
    /// For values whose tail carries the meaning — a file path, a git ref, a
    /// UUID whose suffix is how the operator recognises it.
    case middle
}

// MARK: - DisplayWidth

/// How many terminal COLUMNS a string occupies, and the padding and truncation
/// that follow from it.
///
/// ## Why this type exists
///
/// A terminal lays out by column, and a column is not a `Character`. Three
/// kinds of text break the equivalence, and all three appear in this fleet's
/// own output:
///
/// - **East Asian wide characters.** `日本語テスト` is 6 `Character`s and 12
///   columns.
/// - **Emoji.** `🚀` is 1 `Character` and 2 columns; a ZWJ sequence like
///   `👩‍💻` is 1 `Character` (Swift's grapheme clustering is already right
///   here) and 2 columns.
/// - **ANSI escapes.** `"\u{1B}[1mNAME\u{1B}[0m"` is 12 `Character`s, 4
///   columns, and 0 of the escape bytes may be counted or cut.
///
/// Measured against the renderer this one extracts: shikki's
/// `ShiKit/TUI/TerminalTable.swift` counted ANSI correctly (its
/// `TerminalOutput.visibleLength` strips escapes) but counted WIDTH as
/// `Character` count, and truncated with `String.prefix(_:)`, which counts
/// `Character`s including escape bytes. Rendering a 10-column cell holding
/// `日本語テスト` padded it to 10 "characters" = 12 columns and pushed the box's
/// right edge 2 columns out; `🚀🚀🚀` pushed it 3. Both are reproduced as
/// fixtures in `BoxedTableParityTests`.
///
/// Width is therefore written ONCE, here, and every other type in this module
/// measures through it.
///
/// ## The width rule
///
/// Per grapheme cluster, deciding from the cluster's first scalar unless an
/// emoji presentation selector overrides it:
///
/// | Cluster                                   | Columns |
/// |-------------------------------------------|---------|
/// | control, or a cluster opening with a mark | 0       |
/// | East Asian Wide or Fullwidth              | 2       |
/// | emoji presentation (incl. `U+FE0F`)       | 2       |
/// | text presentation (`U+FE0E`)              | 1       |
/// | everything else                           | 1       |
///
/// This is the `wcwidth(3)` convention every terminal emulator implements. It
/// is a convention, not a measurement of the operator's font: a terminal using
/// a font that draws an ambiguous-width character at some other size will
/// disagree, and no in-process rule can know that.
public enum DisplayWidth {

    // MARK: - Measuring

    /// The columns `string` occupies, ignoring ANSI escape sequences entirely.
    public static func of(_ string: String) -> Int {
        tokens(of: string).reduce(0) { total, token in
            switch token {
            case .escape: total
            case .character(let character): total + of(character)
            }
        }
    }

    /// The columns one grapheme cluster occupies.
    public static func of(_ character: Character) -> Int {
        let scalars = character.unicodeScalars
        guard let first = scalars.first else { return 0 }

        if scalars.contains(where: { $0.value == 0xFE0E }) { return 1 }
        if scalars.contains(where: { $0.value == 0xFE0F }) { return 2 }

        switch first.properties.generalCategory {
        case .control, .format, .nonspacingMark, .enclosingMark, .surrogate, .unassigned:
            return 0
        default:
            break
        }

        if first.properties.isEmojiPresentation { return 2 }
        return isWide(first.value) ? 2 : 1
    }

    /// `string` with every ANSI escape sequence removed — what the operator
    /// actually sees, and the form a test asserts on when it means "no colour".
    public static func plain(_ string: String) -> String {
        var out = ""
        for token in tokens(of: string) {
            if case .character(let character) = token { out.append(character) }
        }
        return out
    }

    // MARK: - Fitting

    /// `string` cut to at most `width` columns, escapes preserved and never
    /// counted.
    ///
    /// Returns `string` unchanged when it already fits, so a caller cannot tell
    /// a fitting cell from an untouched one — which is what makes the extracted
    /// renderer byte-identical to its predecessor on text that fits.
    ///
    /// - Parameters:
    ///   - ellipsis: appended (or inserted, for ``TruncationSide/middle``) to
    ///     mark the cut, and counted against `width`. Pass `""` for a hard cut
    ///     with no marker. When the ellipsis alone is as wide as `width` there
    ///     is no room to mark anything and the cut is hard.
    ///   - side: which part survives.
    /// - Returns: a string of at most `width` columns. A reset (`ESC[0m`) is
    ///   appended only when the kept text actually opened an escape, so colour
    ///   cannot bleed past a cut cell and a plain cell stays byte-for-byte plain.
    public static func truncate(
        _ string: String,
        to width: Int,
        ellipsis: String = "…",
        side: TruncationSide = .tail
    ) -> String {
        guard width > 0 else { return "" }
        let all = tokens(of: string)
        let total = all.reduce(0) { $0 + $1.width }
        guard total > width else { return string }

        let marker = of(ellipsis) < width ? ellipsis : ""
        let room = width - of(marker)

        let kept: String
        switch side {
        case .tail:
            kept = take(all, columns: room) + marker
        case .middle:
            let head = (room + 1) / 2
            kept = take(all, columns: head) + marker + takeLast(all, columns: room - head)
        }
        return kept + (opensEscape(kept) ? ANSIStyle.reset : "")
    }

    /// `string` padded with spaces to exactly `width` columns, or returned
    /// unchanged when it is already at least that wide.
    public static func pad(
        _ string: String,
        to width: Int,
        alignment: ColumnAlignment = .leading
    ) -> String {
        let slack = width - of(string)
        guard slack > 0 else { return string }
        switch alignment {
        case .leading:
            return string + spaces(slack)
        case .trailing:
            return spaces(slack) + string
        case .center:
            let left = slack / 2
            return spaces(left) + string + spaces(slack - left)
        }
    }

    /// Truncate then pad: `string` occupying EXACTLY `width` columns.
    public static func fit(
        _ string: String,
        to width: Int,
        alignment: ColumnAlignment = .leading,
        ellipsis: String = "…",
        side: TruncationSide = .tail
    ) -> String {
        pad(
            truncate(string, to: width, ellipsis: ellipsis, side: side),
            to: width,
            alignment: alignment
        )
    }

    static func spaces(_ count: Int) -> String {
        count > 0 ? String(repeating: " ", count: count) : ""
    }

    // MARK: - Taking

    private static func take(_ tokens: [Token], columns: Int) -> String {
        var out = ""
        var used = 0
        for token in tokens {
            if case .character = token {
                guard used + token.width <= columns else { break }
                used += token.width
            }
            out += token.text
        }
        return out
    }

    private static func takeLast(_ tokens: [Token], columns: Int) -> String {
        guard columns > 0 else { return "" }
        var out: [Token] = []
        var used = 0
        for token in tokens.reversed() {
            if case .character = token {
                guard used + token.width <= columns else { break }
                used += token.width
            }
            out.append(token)
        }
        return out.reversed().map(\.text).joined()
    }

    private static func opensEscape(_ string: String) -> Bool {
        tokens(of: string).contains { if case .escape = $0 { true } else { false } }
    }

    // MARK: - Scanning

    /// One escape sequence, or one grapheme cluster.
    enum Token {
        case escape(String)
        case character(Character)

        var text: String {
            switch self {
            case .escape(let sequence): sequence
            case .character(let character): String(character)
            }
        }

        var width: Int {
            switch self {
            case .escape: 0
            case .character(let character): DisplayWidth.of(character)
            }
        }
    }

    /// Split `string` into escape sequences and visible clusters.
    ///
    /// `ESC` is a control character, so Unicode grapheme breaking always ends a
    /// cluster at it — which is why this can scan `Character`s rather than
    /// scalars and still never split an escape across two tokens.
    ///
    /// Recognised: CSI (`ESC [` … final byte `0x40...0x7E`, the form every SGR
    /// colour takes), OSC (`ESC ]` … `BEL` or `ESC \`, used for hyperlinks and
    /// window titles), and the two-character escapes. An `ESC` at the very end
    /// of the string is treated as a visible character of width 0 rather than
    /// dropped, so no byte disappears.
    static func tokens(of string: String) -> [Token] {
        let characters = Array(string)
        var out: [Token] = []
        var index = 0

        while index < characters.count {
            guard characters[index] == "\u{1B}", index + 1 < characters.count else {
                out.append(.character(characters[index]))
                index += 1
                continue
            }

            switch characters[index + 1] {
            case "[":
                var end = index + 2
                while end < characters.count, !isFinalByte(characters[end]) { end += 1 }
                if end < characters.count { end += 1 }
                out.append(.escape(String(characters[index..<end])))
                index = end
            case "]":
                var end = index + 2
                while end < characters.count {
                    if characters[end] == "\u{07}" { end += 1; break }
                    if characters[end] == "\u{1B}", end + 1 < characters.count, characters[end + 1] == "\\" {
                        end += 2
                        break
                    }
                    end += 1
                }
                out.append(.escape(String(characters[index..<end])))
                index = end
            default:
                out.append(.escape(String(characters[index...index + 1])))
                index += 2
            }
        }
        return out
    }

    private static func isFinalByte(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first, character.unicodeScalars.count == 1 else { return false }
        return (0x40...0x7E).contains(scalar.value)
    }

    // MARK: - East Asian width

    /// East Asian Wide (W) and Fullwidth (F) ranges, sorted and disjoint so a
    /// lookup is a binary search rather than a 20-way comparison per character.
    ///
    /// Ambiguous (A) is deliberately absent and counted as 1: its width depends
    /// on the operator's font and locale, and the only two defensible answers
    /// are "1" or "ask the terminal". Guessing 2 would misalign every box drawn
    /// in a Western locale, which is the common case here.
    private static let wideRanges: [ClosedRange<UInt32>] = [
        0x1100...0x115F,
        0x2E80...0x303E,
        0x3041...0x33FF,
        0x3400...0x4DBF,
        0x4E00...0x9FFF,
        0xA000...0xA4CF,
        0xA960...0xA97F,
        0xAC00...0xD7A3,
        0xF900...0xFAFF,
        0xFE10...0xFE19,
        0xFE30...0xFE6F,
        0xFF00...0xFF60,
        0xFFE0...0xFFE6,
        0x1_7000...0x1_87F7,
        0x1_8800...0x1_8CD5,
        0x1_B000...0x1_B12F,
        0x1_F200...0x1_F2FF,
        0x2_0000...0x2_FFFD,
        0x3_0000...0x3_FFFD,
    ]

    private static func isWide(_ value: UInt32) -> Bool {
        var low = 0
        var high = wideRanges.count - 1
        while low <= high {
            let mid = (low + high) / 2
            let range = wideRanges[mid]
            if value < range.lowerBound {
                high = mid - 1
            } else if value > range.upperBound {
                low = mid + 1
            } else {
                return true
            }
        }
        return false
    }
}
