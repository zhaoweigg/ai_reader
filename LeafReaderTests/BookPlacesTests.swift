import XCTest
@testable import LeafReader

/// Where I read for one book: the timeline's three states and counts, PDF page bands,
/// and what a chapter or a place selection lights up.
final class BookPlacesTests: XCTestCase {
    private func day(_ n: Int) -> Date { Date(timeIntervalSince1970: Double(n) * 86_400) }
    private let home = BookPlaces.Place(id: "home", title: "Home", areaLabel: "Portland", latitude: 45.5, longitude: -122.7, radius: 1000)
    private let kyoto = BookPlaces.Place(id: "kyoto", title: "Café by the river", areaLabel: "Kyoto", latitude: 35.0, longitude: 135.8, radius: 1000)
    private func visit(_ id: String, day d: Int, order: Int = 0, mode: BookPlaces.Mode = .read, place: String?, unit: Int, last: Int? = nil) -> BookPlaces.Visit {
        BookPlaces.Visit(id: id, day: day(d), order: order, mode: mode, placeID: place, unit: unit, lastUnit: last,
                         chapterLabel: "Chapter \(unit + 1)", range: "Ch. \(unit + 1)", locator: "loc-\(id)")
    }
    private var nightFerry: BookPlaces {
        BookPlaces(places: [home, kyoto], visits: [
            visit("a", day: 1, place: "home", unit: 0),
            visit("b", day: 2, place: "home", unit: 1),
            visit("c", day: 3, mode: .listened, place: nil, unit: 2),
            visit("d", day: 12, place: "kyoto", unit: 3),
            visit("e", day: 14, mode: .listened, place: "kyoto", unit: 3),
            visit("f", day: 15, mode: .listened, place: nil, unit: 3),
            visit("g", day: 20, place: "kyoto", unit: 8)
        ], units: .chapters((1...12).map { "Chapter \($0)" }), current: 8)
    }

    func testEveryChapterHasACellWithItsStateCountAndPlaces() {
        let cells = nightFerry.timeline
        XCTAssertEqual(cells.count, 12, "Unrecorded chapters still show")
        XCTAssertEqual(cells[0].state, .mapped)
        XCTAssertEqual(cells[2].state, .noPlace, "Listened with no place recorded")
        XCTAssertEqual(cells[5].state, .noRecord)
        XCTAssertEqual(cells[3].visits, 3, "Return visits and a no-place stretch all count")
        XCTAssertEqual(cells[3].placeIDs, ["kyoto"])
        XCTAssertTrue(cells[8].isCurrent); XCTAssertFalse(cells[3].isCurrent)
        XCTAssertEqual(nightFerry.countsLabel, "2 places · 7 visits")
    }

    /// The owner read a tile showing "3" over "1" as two unexplained numbers. The chapter is
    /// named under the tile ("Ch. 4", "p. 12"), the visits in it are counted as visits, and
    /// VoiceOver says which is which.
    func testATimelineCellNamesItsChapterAndCountsItsVisitsUnmistakably() {
        let cells = nightFerry.timeline
        XCTAssertEqual(cells[3].caption, "Ch. 4")
        XCTAssertEqual(cells[3].visitBadge, "3×")
        XCTAssertNil(cells[1].visitBadge, "One visit needs no count")
        XCTAssertEqual(cells[3].accessibilityLabel, "Chapter 4, 3 visits, mapped")
        XCTAssertEqual(cells[8].accessibilityLabel, "Chapter 9, 1 visit, mapped, you are here")
        XCTAssertEqual(cells[5].accessibilityLabel, "Chapter 6, no reading record")
        let pdf = BookPlaces(places: [home], visits: [visit("p", day: 1, place: "home", unit: 11)], units: .pages(20), current: 0)
        XCTAssertEqual(pdf.timeline[11].caption, "p. 12")
        let long = BookPlaces(places: [home], visits: [], units: .pages(80), current: 0)
        XCTAssertEqual(long.timeline[1].caption, "p. 5", "A band is named by its first page")
    }

    /// The owner's "ou are here": the words were centred under the first tile and ran off the row.
    func testYouAreHereReachesInwardsAtEitherEndOfTheRow() {
        let cells = nightFerry.timeline
        XCTAssertEqual(TimelineCell.hereEdge(of: 0, in: cells), .leading)
        XCTAssertEqual(TimelineCell.hereEdge(of: 5, in: cells), .centre)
        XCTAssertEqual(TimelineCell.hereEdge(of: 11, in: cells), .trailing)
        let single = BookPlaces(places: [home], visits: [visit("a", day: 1, place: "home", unit: 0)], units: .chapters(["Chapter 1"]), current: 0).timeline
        XCTAssertEqual(TimelineCell.hereEdge(of: 0, in: single), .leading, "One chapter, as in the owner's screenshot")
    }

    /// The owner's tile said "4×" while Bothell was selected, over three Bothell rows and a
    /// callout of "3 visits": the fourth was a stretch with no place. With a place selected a
    /// tile counts the visits there, which are the rows shown; otherwise every visit in it.
    func testATileCountsTheVisitsTheListShows() {
        let places = nightFerry, cells = places.timeline
        for selection in [PlacesSelection.none, .place("kyoto"), .place("home")] {
            let rows = places.visits(for: selection, cells: cells)
            for cell in cells {
                let shown = rows.filter { cell.units.overlaps($0.unit...($0.lastUnit ?? $0.unit)) }.count
                XCTAssertEqual(cell.visitCount(for: selection), shown, "\(cell.caption) with \(selection)")
            }
        }
        XCTAssertEqual(cells[3].visitBadge(for: .place("kyoto")), "2×", "Not the no-place stretch read in the same chapter")
        XCTAssertNil(cells[3].visitBadge(for: .place("home")))
        XCTAssertEqual(cells[3].visitBadge(for: .cell(3)), "3×", "A selected chapter lists all three")
        XCTAssertEqual(cells[3].visitBadge(for: .none), "3×")
        XCTAssertEqual(cells[3].accessibilityLabel(for: .place("kyoto")), "Chapter 4, 2 visits, mapped")
        // The callout counts the place's visits: the tile it rings agrees when it is the only one.
        let owner = BookPlaces(places: [home], visits: [
            visit("a", day: 1, order: 1, place: "home", unit: 0), visit("b", day: 1, order: 2, place: nil, unit: 0),
            visit("c", day: 1, order: 3, place: "home", unit: 0), visit("d", day: 1, order: 4, place: "home", unit: 0)
        ], units: .chapters(["Chapter 1"]), current: 0)
        let tile = owner.timeline[0]
        XCTAssertEqual(tile.visitBadge(for: .none), "4×")
        XCTAssertEqual(tile.visitBadge(for: .place("home")), "3×")
        XCTAssertEqual(owner.visits(at: "home").count, 3)
    }

    func testAHiddenOrUnknownPlaceCountsAsNoPlace() {
        var places = nightFerry
        places.places = [home] // Kyoto hidden: the journal leaves it out
        XCTAssertEqual(places.timeline[3].state, .noPlace)
        XCTAssertEqual(places.timeline[8].state, .noPlace)
        XCTAssertEqual(places.countsLabel, "1 place · 7 visits")
    }

    func testAChapterLightsItsPlacesAndAPlaceLightsEveryPartReadThere() {
        let places = nightFerry, cells = places.timeline
        XCTAssertEqual(places.emphasizedPlaces(for: .cell(3), cells: cells), ["kyoto"])
        XCTAssertEqual(places.visits(for: .cell(3), cells: cells).map(\.id), ["d", "e", "f"])
        XCTAssertEqual(places.ringedCells(for: .place("kyoto"), cells: cells), [3, 8], "The return visit in chapter 9 too")
        XCTAssertEqual(places.visits(for: .place("kyoto"), cells: cells).map(\.id), ["d", "e", "g"])
        XCTAssertEqual(places.visits(for: .none, cells: cells).count, 7)
        XCTAssertEqual(places.announcement(for: .place("kyoto"), cells: cells), "Café by the river: chapter 4 and chapter 9")
    }

    func testAShortPDFHasACellPerPageAndALongOneHasBands() {
        let short = BookPlaces(places: [home], visits: [visit("p", day: 1, place: "home", unit: 47, last: 50)], units: .pages(60), current: 0)
        let cells = short.timeline
        XCTAssertEqual(cells.count, 20, "60 pages in bands of 3")
        XCTAssertEqual(cells.first?.title, "Pages 1 to 3")
        XCTAssertEqual(cells.filter { $0.state == .mapped }.map(\.number), ["46", "49"], "pp. 48–51 touch two bands")
        let tiny = BookPlaces(places: [], visits: [], units: .pages(4), current: 2)
        XCTAssertEqual(tiny.timeline.map(\.title), ["Page 1", "Page 2", "Page 3", "Page 4"])
        XCTAssertTrue(tiny.timeline[2].isCurrent)
    }

    // MARK: From the journal

    /// The fixture's journal read for each book: areas in one city share a pin, hidden areas drop out,
    /// chapters come from the recorded outline, pages from the PDF's count, and Continue reading's place is the tick.
    @MainActor func testTheFixtureJournalReadsAsTheMocksShowIt() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let disk = try LibraryDisk(root: root)
        let books = try UITestPlacesFixture.books([], disk: disk)
        try disk.save(books)
        let library = LibraryStore(root: root, seedSamples: false)
        let journal = ReadingPlaceJournal()
        UITestPlacesFixture.seed(journal, books: books)
        let ferry = try XCTUnwrap(books.first { $0.title == UITestPlacesFixture.nightFerry })
        let garden = try XCTUnwrap(books.first { $0.title == UITestPlacesFixture.gardenNotes })

        let places = try XCTUnwrap(BookPlaces.load(edition: ferry.fingerprint, journal: journal, library: library))
        XCTAssertEqual(places.title, "Night Ferry")
        XCTAssertEqual(places.places.map(\.title), ["Home", "Tokyo", "Kyoto"])
        // Each place says where in the world it is; a region named like its city is said once.
        XCTAssertEqual(places.places.map(\.wider), ["Oregon, United States", "Japan", "Japan"])
        XCTAssertEqual(places.places.first?.areaLabel, "Portland")
        XCTAssertEqual(places.countsLabel, "3 places · 7 visits")
        let kyoto = try XCTUnwrap(places.places.first { $0.title == "Kyoto" })
        XCTAssertEqual(Set(kyoto.areaIDs), [UITestPlacesFixture.kyotoCafe, UITestPlacesFixture.kyotoHotel])
        XCTAssertEqual(places.timeline.count, 12)
        XCTAssertEqual(places.current, 8, "Continue reading is in chapter 9")
        XCTAssertEqual(places.timeline.first { $0.isCurrent }?.number, "9")

        let cafe = try XCTUnwrap(places.orderedVisits.first { $0.areaTitle == "Café by the river" })
        XCTAssertEqual(cafe.placeID, kyoto.id)
        XCTAssertEqual(cafe.highlightIDs.count, 2)
        XCTAssertTrue(cafe.range.hasPrefix("Ch. 4, "), cafe.range)
        XCTAssertTrue(cafe.range.hasSuffix("31–35%"), cafe.range)
        let train = try XCTUnwrap(places.orderedVisits.first { $0.label == "Train to Osaka" })
        XCTAssertNil(train.placeID)
        // Every chapter with a visit at a place is mapped; one with only the train ride is not.
        for cell in places.timeline {
            let here = places.visits(in: cell), atPlaces = here.contains { $0.placeID != nil }
            XCTAssertEqual(cell.state, atPlaces ? .mapped : here.isEmpty ? .noRecord : .noPlace, cell.title)
        }
        XCTAssertTrue(places.ringedCells(for: .place(kyoto.id), cells: places.timeline).contains(3), "Kyoto lights chapter 4")

        // Hiding the café leaves the hotel as Kyoto's only area: its own pin, and the café visit has no place.
        _ = journal.setHidden(true, area: UITestPlacesFixture.kyotoCafe)
        let hidden = try XCTUnwrap(BookPlaces.load(edition: ferry.fingerprint, journal: journal, library: library))
        XCTAssertEqual(hidden.places.map(\.title), ["Home", "Tokyo", "Hotel"])
        XCTAssertFalse(hidden.orderedVisits.contains { $0.areaTitle == "Café by the river" })
        _ = journal.setHidden(false, area: UITestPlacesFixture.kyotoCafe)

        let pdf = try XCTUnwrap(BookPlaces.load(edition: garden.fingerprint, journal: journal, library: library))
        XCTAssertEqual(pdf.timeline.count, 20, "80 pages in bands of 4")
        XCTAssertEqual(pdf.orderedVisits.map(\.range), ["pp. 48–51", "pp. 60–72"])
        XCTAssertEqual(pdf.current, 71)
        XCTAssertEqual(pdf.places.map(\.title), ["Kyoto"])
    }
}
