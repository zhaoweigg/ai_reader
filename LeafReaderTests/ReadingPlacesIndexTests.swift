import XCTest
@testable import LeafReader

@MainActor
final class ReadingPlacesIndexTests: XCTestCase {
    private func index(_ journal: ReadingPlaceJournal, year: Int? = nil, query: String = "", language: String = "en") -> ReadingPlacesIndex {
        ReadingPlacesIndex(journal: journal, year: year, query: query, locale: Locale(identifier: language))
    }

    private func fixtures() throws -> (ReadingPlaceJournal, [Book]) {
        let disk = try LibraryDisk(root: try temporaryFolder("LeafPlacesIndex"))
        let books = try UITestPlacesFixture.books([], disk: disk)
        let journal = ReadingPlaceJournal()
        UITestPlacesFixture.seed(journal, books: books)
        return (journal, books)
    }

    func testKyotoCountsDistinctEditionsAndKeepsDisjointRanges() throws {
        let (journal, _) = try fixtures()
        let snapshot = journal.contents
        let all = index(journal)
        let kyoto = try XCTUnwrap(all.groups.first { $0.title == "Kyoto" })
        XCTAssertEqual(all.bookCount, 2)
        XCTAssertEqual(kyoto.books.count, 2)
        XCTAssertEqual(kyoto.visits.count, 4)
        XCTAssertEqual(Set(kyoto.children.map(\.title)), ["Café by the river", "Hotel"])
        let ferry = try XCTUnwrap(kyoto.books.first { $0.edition.title == "Night Ferry" })
        XCTAssertEqual(ferry.visits.map(\.range.display), ["Chapter 4, 31–35%", "Chapter 4, 35–41%"])
        XCTAssertEqual(ferry.modes, [.read, .listened])
        XCTAssertEqual(ferry.highlightCount, 2)
        let garden = try XCTUnwrap(kyoto.books.first { $0.edition.title == "Garden Notes" })
        XCTAssertEqual(garden.visits.map(\.range.display), ["pp. 48–51", "pp. 60–72"])
        XCTAssertEqual(garden.highlightCount, 1)
        XCTAssertEqual(journal.contents, snapshot, "Browsing must leave the journal untouched.")
    }

    func testSearchInEitherLanguageAndByVisitNameUsesTheVisibleScope() throws {
        let (journal, _) = try fixtures()
        let english = index(journal, query: " KYOTO ", language: "zh-Hans")
        let chinese = index(journal, query: "京", language: "en")
        XCTAssertTrue(english.groups.contains { $0.title == "京都市" && $0.books.count == 2 })
        XCTAssertTrue(chinese.groups.contains { $0.title == "Kyoto" && $0.books.count == 2 })
        // The name of one visit in the same coarse area does not add another venue's books.
        XCTAssertEqual(index(journal, query: "Train").groups.first?.books.map(\.edition.title), ["Garden Notes"])
        XCTAssertEqual(index(journal, query: "cafe river").groups.first?.children.map(\.title), ["Café by the river"])
        journal.setHidden(true, area: UITestPlacesFixture.kyotoCafe)
        XCTAssertTrue(index(journal, query: "café").areas.isEmpty)
        XCTAssertEqual(index(journal, query: "Kyoto").groups.first?.visits.count, 2)
    }

    func testABroadAreaIsNamedAfterALargeTownAndUnmappedYearsAreNoGroup() throws {
        let (journal, _) = try fixtures()
        let base = try XCTUnwrap(journal.visits(for: journal.editions[0].id).first)
        let unavailable = PlaceEdition(fingerprint: "missing", title: "渡河笔记", author: "林舟", format: .epub)
        journal.save(unavailable)
        // As 1.61 recorded a region-sized area: its country only.
        journal.save(ReadingArea(id: "broad", latitude: 35.01, longitude: 135.77, radius: 12_000, precision: .region,
                                 label: AreaLabel(country: "Japan"), personalName: "近郊"))
        var mapped = base
        mapped.id = UUID(); mapped.edition = unavailable.id; mapped.areaID = "broad"
        mapped.day = LocalDay(year: 2025, month: 12, day: 31)
        journal.record(mapped)
        var noPlace = mapped
        noPlace.id = UUID(); noPlace.areaID = nil; noPlace.day = LocalDay(year: 2024, month: 12, day: 31)
        journal.record(noPlace)

        let wide = index(journal, year: 2025, query: "近郊", language: "zh-Hans")
        XCTAssertEqual(wide.years, [2026, 2025])
        XCTAssertEqual(wide.groups.map(\.title), ["京都市"], "Named after the town, never the country")
        XCTAssertEqual(wide.groups.first?.children.map(\.title), ["近郊"])
        XCTAssertEqual(wide.groups.first?.books.first?.edition.title, "渡河笔记")
        XCTAssertEqual(wide.groups.first?.books.first?.days, [mapped.day])
        XCTAssertEqual(index(journal, year: 2025, query: "Kyoto").groups.map(\.title), ["Kyoto"])
        XCTAssertTrue(index(journal, year: 2024).areas.isEmpty, "A year read with no place has no group")
    }
}
