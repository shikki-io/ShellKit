import CoreKit
import Foundation
import Testing
@testable import ShellKitTerminal

/// Paging, including the two cases a list verb gets wrong most often: the page
/// past the end, and the difference between "the list is empty" and "this page
/// is empty".
@Suite("Page slices a list and says where the slice sits")
struct TerminalPageTests {

    private let items = Array(1...135)

    @Test("page 1 is the first slice and page 2 follows it with no gap or overlap")
    func pagesSliceInOrder() {
        let first = Page.of(items, PageRequest(number: 1, size: 20))
        let second = Page.of(items, PageRequest(number: 2, size: 20))
        #expect(first.items == Array(1...20))
        #expect(second.items == Array(21...40))
    }

    @Test("the page count rounds up, so a partial last page still counts")
    func pageCountRoundsUp() {
        let page = Page.of(items, PageRequest(number: 1, size: 20))
        #expect(page.pageCount == 7, "135 over 20 is 6.75")
        #expect(page.total == 135)
    }

    @Test("the last page holds the remainder and offers no next")
    func lastPageHoldsTheRemainder() {
        let last = Page.of(items, PageRequest(number: 7, size: 20))
        #expect(last.items == Array(121...135), "15 items, not 20")
        #expect(last.next == nil)
        #expect(last.previous == 6)
    }

    @Test("--all ignores the page and returns everything as one page")
    func allBypassesPaging() {
        let page = Page.of(items, PageRequest(number: 4, size: 20, all: true))
        #expect(page.items.count == 135)
        #expect(page.pageCount == 1)
        #expect(page.number == 1)
        #expect(page.next == nil)
        #expect(page.isComplete)
    }

    @Test("a page past the end is an empty page that reports where it is, not an error")
    func pastTheEndIsAStatedEmptyPage() {
        let page = Page.of(items, PageRequest(number: 9, size: 20))
        #expect(page.items.isEmpty)
        #expect(page.number == 9, "the number asked for, not clamped to 7")
        #expect(page.pageCount == 7)
        #expect(page.isPastEnd)
        #expect(page.next == nil)
        #expect(page.emptyReason == .pastEnd)
        #expect(page.footer() == "page 9 of 7, 135 items — past the end")
    }

    @Test("an empty list is one empty page, and says so differently")
    func emptyListIsOneEmptyPage() {
        let page = Page.of([Int](), PageRequest(number: 1, size: 20))
        #expect(page.pageCount == 1)
        #expect(!page.isPastEnd)
        #expect(page.emptyReason == .listIsEmpty)
        #expect(page.footer() == nil, "nothing to page through, so no footer")
    }

    @Test("the footer names the flag that reaches the next page")
    func footerNamesTheNextFlag() {
        #expect(Page.of(items, PageRequest(number: 2, size: 20)).footer() == "page 2 of 7, 135 items, next: --page 3")
        #expect(
            Page.of(items, PageRequest(number: 2, size: 20)).footer(nextFlag: "--offset") ==
                "page 2 of 7, 135 items, next: --offset 3"
        )
    }

    @Test("a list that fits on one page gets no footer")
    func oneFittingPageGetsNoFooter() {
        #expect(Page.of(Array(1...5), PageRequest(number: 1, size: 20)).footer() == nil)
    }

    @Test("the last page's footer states the position and offers no next")
    func lastPageFooterOffersNoNext() {
        #expect(Page.of(items, PageRequest(number: 7, size: 20)).footer() == "page 7 of 7, 135 items")
    }

    @Test("one item is counted in the singular")
    func singularItemCount() {
        #expect(Page.of([1], PageRequest(number: 3, size: 1)).footer() == "page 3 of 1, 1 item — past the end")
    }

    @Test("a page number or size below one is read as one rather than trapping")
    func nonPositiveRequestsAreClamped() {
        let request = PageRequest(number: 0, size: 0)
        #expect(request.number == 1)
        #expect(request.size == 1)
        #expect(Page.of(items, request).items == [1])
    }

    @Test("every item appears exactly once across the pages")
    func pagesPartitionTheList() {
        let gathered = (1...7).flatMap { Page.of(items, PageRequest(number: $0, size: 20)).items }
        #expect(gathered == items)
    }

    // MARK: - Envelope

    @Test("the envelope carries the position a script needs, under snake_case keys")
    func envelopeIsEncodable() throws {
        let envelope = Page.of(items, PageRequest(number: 2, size: 20)).envelope
        #expect(envelope == PageEnvelope(number: 2, size: 20, total: 135, pageCount: 7, next: 3))

        let encoded = try JSONCodec(flavour: .standard).encode(envelope)
        let json = try #require(String(bytes: encoded, encoding: .utf8))
        #expect(json == #"{"next":3,"number":2,"page_count":7,"size":20,"total":135}"#)
    }

    @Test("the last page's envelope carries a null next")
    func lastEnvelopeHasNoNext() {
        #expect(Page.of(items, PageRequest(number: 7, size: 20)).envelope.next == nil)
    }
}
