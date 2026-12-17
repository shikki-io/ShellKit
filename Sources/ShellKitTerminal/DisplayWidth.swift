
import Foundation

// MARK: - TruncationSide

/// Which part of an over-long cell is sacrificed.
public enum TruncationSide: Sendable, Equatable, CaseIterable {
    /// Keep the head, drop the tail (`a-very-long-name` becomes `a-very-lo…`); the default, since the left is what distinguishes.
    case tail

    /// Keep both ends, drop the middle (`a-ve…name`), for values whose tail carries the meaning, such as a path or a ref.
    case middle
}

// MARK: - DisplayWidth

/// How many terminal columns a string occupies, and the padding and truncation that follow from it.
/// Wide East Asian characters and emoji take 2 columns, controls and marks 0, and ANSI escapes are never counted or cut.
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

    /// `string` cut to at most `width` columns, escapes preserved and never counted; unchanged when it already fits.
    /// `ellipsis` marks the cut and counts against `width`; a reset is appended only when the kept text opened an escape.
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

    /// Split `string` into escape sequences (CSI, OSC and two-character escapes) and visible clusters.
    /// A trailing lone `ESC` is kept as a visible width-0 cluster, so no byte disappears.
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

    /// East Asian Wide and Fullwidth ranges, sorted and disjoint so a lookup is a binary search.
    /// Ambiguous is absent and counted as 1: its width depends on the font, and guessing 2 would misalign Western locales.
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
