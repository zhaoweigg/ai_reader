import XCTest
@testable import LeafReader

/// Settings › Diagnostics › Where I read: visits kept apart. For each book, same-day visits at
/// one place (as its pin shows it) that stay separate rows, and why, without coordinates.
@MainActor
final class ReadingPlacesKeptApartTests: XCTestCase {
    private let day = LocalDay(year: 2026, month: 12, day: 11)
    private func area(_ id: String, _ latitude: Double, _ longitude: Double, city: String? = "Bothell", name: String? = nil) -> ReadingArea {
        ReadingArea(id: id, latitude: latitude, longitude: longitude, radius: 750, precision: .neighbourhood,
                    label: AreaLabel(city: city, region: "Washington", country: "United States", countryCode: "US"), personalName: name)
    }
    private func visit(_ book: String, _ order: Int, _ area: String?, at fraction: Double, label: String? = nil, mode: PlaceVisit.Mode = .read) -> PlaceVisit {
        PlaceVisit(edition: book, day: day, order: order, mode: mode,
                   range: VisitRange(start: "s", end: "e", startFraction: fraction, endFraction: fraction, chapterID: "c\(Int(fraction * 10))", endChapterID: "c\(Int(fraction * 10))", chapter: "Chapter"),
                   areaID: area, label: label)
    }

    func testEachSeparateSameDayVisitAtOnePlaceSaysWhy() {
        var contents = ReadingPlaceJournal.Contents()
        for area in [area("home", 47.7623, -122.2054), area("north", 47.7823, -122.2054), area("seattle", 47.61, -122.33, city: "Seattle"),
                     area("porch", 47.7623, -122.2054, name: "Porch"), area("office", 47.7823, -122.2054, name: "Office"),
                     area("east", 47.7, -121.5, city: nil), area("west", 47.7, -122.0, city: nil)] {
            contents.areas[area.id] = area
        }
        for (book, title) in [("drift", "Drift"), ("trip", "Trip"), ("named", "Named"), ("rooms", "Rooms"), ("wide", "Wide"), ("jump", "Jump")] {
            contents.editions[book] = PlaceEdition(fingerprint: book, title: title, author: "", format: .epub)
        }
        contents.visits = [
            // Drifted two kilometres, still Bothell, listening between: one visit.
            visit("drift", 1, "home", at: 0.01), visit("drift", 2, nil, at: 0.02), visit("drift", 3, "home", at: 0.01, mode: .listened),
            visit("drift", 4, "north", at: 0.03),
            // Seattle between two Bothell visits.
            visit("trip", 5, "home", at: 0.1), visit("trip", 6, "seattle", at: 0.2), visit("trip", 7, "home", at: 0.3),
            // A visit the reader named, then the same place.
            visit("named", 8, "home", at: 0.1, label: "Train"), visit("named", 9, "home", at: 0.2),
            // Two areas of one town the reader named differently.
            visit("rooms", 10, "porch", at: 0.1), visit("rooms", 11, "office", at: 0.2),
            // A jump to another part of the book, the same place.
            visit("jump", 14, "home", at: 0.1), visit("jump", 15, "home", at: 0.6),
            // Named after the region only, nearly forty kilometres apart.
            visit("wide", 12, "east", at: 0.1), visit("wide", 13, "west", at: 0.2)
        ]
        contents.nextOrder = 16
        XCTAssertTrue(contents.mergeResumedVisits())
        XCTAssertEqual(contents.visits.filter { $0.edition == "drift" }.map(\.order), [1, 3], "Bothell read once, listened once")
        let apart = contents.keptApart()
        XCTAssertEqual(apart.map(\.title), ["Jump", "Named", "Rooms", "Trip", "Wide"])
        XCTAssertEqual(apart.map(\.place), ["Bothell", "Bothell", "Bothell", "Bothell", "Washington"])
        XCTAssertEqual(apart.map { $0.pairs.map(\.reason) }, [[.elsewhereInBook], [.named], [.areasNamedDifferently], [.anotherPlace], [.apart(metres: 37_418)]])
        XCTAssertEqual(apart.first { $0.title == "Trip" }?.pairs.first.map { [$0.first, $0.second] }, [1, 3], "Rows as the book's list numbers them")
        for group in apart {
            for pair in group.pairs { XCTAssertFalse(ReadingPlacesKeptApartView.text(pair.reason).isEmpty) }
        }
    }
}
