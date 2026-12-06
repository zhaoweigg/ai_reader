import XCTest
@testable import LeafReader

final class SavedPassageSearchTests: XCTestCase {
    private func book(_ title: String, annotations: [BookAnnotation] = [], bookmarks: [BookBookmark] = [], format: BookFormat = .epub) -> Book {
        Book(id: UUID(), title: title, author: "Sample", fileName: "offloaded.\(format.rawValue)", format: format,
             fingerprint: title, bookmarks: bookmarks, annotations: annotations)
    }

    private func annotation(_ quote: String, note: String = "", chapter: String = "Chapter Two",
                            locator: String = "epubcfi(/6/4!/4/4/1:8)", date: TimeInterval = 0) -> BookAnnotation {
        BookAnnotation(text: quote, locator: locator, chapter: chapter, fraction: 0.3, note: note,
                       createdAt: Date(timeIntervalSince1970: date))
    }

    func testEnglishPhrasesIgnoreCaseAccentsAndWrappedLinesAndKeepTheAnchor() throws {
        let quote = annotation("Café\n  street at dusk.")
        let noted = annotation("An unrelated passage", note: "Before \(String(repeating: "word ", count: 25))a CAFE street of my own")
        let search = try XCTUnwrap(SavedPassageSearch("  cafe  STREET  "))
        let hits = try XCTUnwrap(search.groups(in: [book("Book", annotations: [quote, noted])]).first).hits
        let quoteHit = try XCTUnwrap(hits.first { $0.id == .annotation(quote.id) })
        let noteHit = try XCTUnwrap(hits.first { $0.id == .annotation(noted.id) })
        XCTAssertEqual(quoteHit.excerpt.match, "Café street")
        XCTAssertEqual(quoteHit.location, "Chapter Two")
        XCTAssertEqual(quoteHit.locator, quote.locator)
        XCTAssertEqual(noteHit.source, .note)
        XCTAssertEqual(noteHit.excerpt.match, "CAFE street")
        XCTAssertTrue(noteHit.excerpt.before.hasPrefix("…"))
        XCTAssertEqual(noteHit.excerpt.after, " of my own")
    }

    func testChineseSubstringsMatchQuotesAndTypedNotesWithoutWordBoundaries() throws {
        let first = annotation("海洋總讓我放慢腳步。", date: 1)
        let second = annotation("日記", note: "她聽見海洋的聲音。", date: 2)
        let noMatch = annotation("海風", note: "山與河")
        let search = try XCTUnwrap(SavedPassageSearch("海洋"))
        let groups = search.groups(in: [book("海邊", annotations: [first]), book("日記", annotations: [second, noMatch])])
        let hits = groups.flatMap(\.hits)
        XCTAssertEqual(hits.count, 2)
        XCTAssertEqual(Set(hits.map(\.source)), [.note, .quote])
        XCTAssertTrue(hits.allSatisfy { $0.excerpt.match == "海洋" })
        XCTAssertTrue(groups.contains { $0.book.title == "日記" && $0.hits.first?.excerpt.before == "她聽見" })
    }

    func testGroupsByBookAndPrioritizesTextMatchesOverTitleOnlyMatches() throws {
        let first = annotation("harbour over time", date: 1)
        let recent = annotation("Return", note: "At the harbour", date: 8)
        let place = BookBookmark(label: "A bookmark near the end", locator: "section:2", fraction: 0.8)
        let containing = book("Zed", annotations: [first, recent])
        let titleOnly = book("A Harbour Almanac", annotations: [annotation("Saved passage")], bookmarks: [place])
        let search = try XCTUnwrap(SavedPassageSearch("harbour"))
        let groups = search.groups(in: [titleOnly, book("Harbour but nothing saved"), containing])
        XCTAssertEqual(groups.map(\.id), [containing.id, titleOnly.id])
        XCTAssertEqual(groups[0].hits.map(\.id), [.annotation(recent.id), .annotation(first.id)])
        XCTAssertEqual(groups[1].title.match, "Harbour")
        let storedBookmark = try XCTUnwrap(groups[1].hits.first { $0.id == .bookmark(place.id) })
        XCTAssertEqual(storedBookmark.locator, place.locator)
        XCTAssertEqual(storedBookmark.excerpt.before, place.label)
    }

    func testEmptySearchAndPDFLocators() throws {
        XCTAssertNil(SavedPassageSearch(" \n "))
        let pdf = book("Coast", annotations: [annotation("Look beyond the pier", chapter: "", locator: "pdf:4")], format: .pdf)
        let miss = try XCTUnwrap(SavedPassageSearch("mountain"))
        XCTAssertTrue(miss.groups(in: [pdf]).isEmpty)
        let match = try XCTUnwrap(SavedPassageSearch("BEYOND the pier"))
        let result = try XCTUnwrap(match.groups(in: [pdf]).first?.hits.first)
        XCTAssertEqual(result.location, "Page 5")
        XCTAssertEqual(result.locator, "pdf:4")
        XCTAssertEqual(result.excerpt.match, "beyond the pier")
    }
}
