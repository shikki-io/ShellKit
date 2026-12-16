//
//  TerminalPage.swift
//  ShellKitTerminal
//

import Foundation

// MARK: - PageRequest

/// Which slice of a list the caller asked for.
///
/// Built from the `--page`, `--page-size` and `--all` flags a list verb
/// declares. A value, so the same request can be answered by the terminal
/// renderer and serialised into a machine payload without the two disagreeing
/// about what page 2 is.
public struct PageRequest: Sendable, Equatable {

    /// 1-based. A number below 1 is read as 1: page 0 is a typo, not an error
    /// worth failing a list verb over.
    public let number: Int

    /// Items per page.
    public let size: Int

    /// Ignore ``number`` and ``size`` and return everything — `--all`.
    public let all: Bool

    public init(number: Int = 1, size: Int = 20, all: Bool = false) {
        self.number = max(1, number)
        self.size = max(1, size)
        self.all = all
    }

    /// Everything, in one page.
    public static let unpaged = PageRequest(all: true)
}

// MARK: - Page

/// One slice of a list, and everything needed to say where it sits.
public struct Page<Item: Sendable>: Sendable {

    /// The items on this page. Empty when the request ran past the end.
    public let items: [Item]

    /// 1-based page number, as asked for — NOT clamped to ``pageCount``.
    ///
    /// Asking for page 9 of 3 reports 9 with no items, because clamping would
    /// answer a different question than the one asked and a script paging in a
    /// loop would never see the end.
    public let number: Int

    /// Items per page.
    public let size: Int

    /// Items across every page.
    public let total: Int

    /// Pages the list divides into. `1` for an empty list: there is one page
    /// and it is empty, which is simpler for a caller than a zero-page list.
    public let pageCount: Int

    /// The next page's number, or `nil` on the last page or past the end.
    public var next: Int? { number < pageCount ? number + 1 : nil }

    /// The previous page's number, or `nil` on the first.
    public var previous: Int? { number > 1 ? min(number - 1, pageCount) : nil }

    /// Whether the request asked for more than exists.
    public var isPastEnd: Bool { number > pageCount }

    /// Whether every item is on this page — the list fit, or `--all` was given.
    public var isComplete: Bool { items.count == total }

    /// Slice `items` for `request`.
    public static func of(_ items: [Item], _ request: PageRequest) -> Page<Item> {
        let total = items.count

        if request.all {
            return Page(items: items, number: 1, size: max(1, total), total: total, pageCount: 1)
        }

        let pageCount = max(1, Int(ceil(Double(total) / Double(request.size))))
        let start = (request.number - 1) * request.size
        let slice = start < total ? Array(items[start..<min(start + request.size, total)]) : []

        return Page(
            items: slice,
            number: request.number,
            size: request.size,
            total: total,
            pageCount: pageCount
        )
    }

    /// The line printed under a page, or `nil` when there is nothing to say —
    /// the list fit on one page, so a footer would be noise.
    ///
    /// Names the flag that reaches the next page rather than describing it, so
    /// the operator can copy it:
    /// `page 2 of 7, 135 items, next: --page 3`.
    ///
    /// Past the end it states that instead of pretending to be a page:
    /// `page 9 of 3, 135 items — past the end`.
    public func footer(nextFlag: String = "--page") -> String? {
        guard pageCount > 1 || isPastEnd else { return nil }
        let head = "page \(number) of \(pageCount), \(total) item\(total == 1 ? "" : "s")"
        if isPastEnd { return head + " — past the end" }
        guard let next else { return head }
        return head + ", next: \(nextFlag) \(next)"
    }

    /// What a page reports when it holds nothing, which is not the same as a
    /// list that holds nothing: `nil` here means "there are items, just not on
    /// this page" and the caller should print ``footer(nextFlag:)`` instead of
    /// an empty-list message.
    public var emptyReason: EmptyReason? {
        guard items.isEmpty else { return nil }
        return total == 0 ? .listIsEmpty : .pastEnd
    }

    /// Why a page came back with no items.
    public enum EmptyReason: Sendable, Equatable {
        /// The list itself is empty.
        case listIsEmpty
        /// The list has items; this page is beyond the last one.
        case pastEnd
    }
}

// MARK: - Codable payload

/// The `page` object a machine-readable list carries beside its items, so a
/// script pages without parsing ``Page/footer(nextFlag:)``.
public struct PageEnvelope: Sendable, Equatable, Codable {
    public let number: Int
    public let size: Int
    public let total: Int
    public let pageCount: Int
    public let next: Int?

    public init(number: Int, size: Int, total: Int, pageCount: Int, next: Int?) {
        self.number = number
        self.size = size
        self.total = total
        self.pageCount = pageCount
        self.next = next
    }

    private enum CodingKeys: String, CodingKey {
        case number, size, total, next
        case pageCount = "page_count"
    }
}

public extension Page {
    /// This page's position, without its items.
    var envelope: PageEnvelope {
        PageEnvelope(number: number, size: size, total: total, pageCount: pageCount, next: next)
    }
}
