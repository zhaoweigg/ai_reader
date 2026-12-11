import XCTest
@testable import LeafReader

/// Leaf 1.61 named reading areas around Seattle "United States of America". The journal
/// renames them from their saved centres when it opens, and the Places list groups and
/// finds them by their towns and neighbourhoods.
@MainActor
final class PlaceNamesMigrationTests: XCTestCase {
    private let country = AreaLabel(country: "United States of America")

    private func area(_ id: String, _ latitude: Double, _ longitude: Double, precision: ReadingArea.Precision = .neighbourhood,
                      name: String? = nil, hidden: Bool = false) -> ReadingArea {
        var area = ReadingArea(id: id, latitude: latitude, longitude: longitude, radius: PlaceAreaGrid.radius(precision),
                               precision: precision, label: country, personalName: name)
        area.isHidden = hidden
        return area
    }

    private func visit(_ area: String, edition: String = "book", day: Int = 1) -> PlaceVisit {
        PlaceVisit(edition: edition, day: LocalDay(year: 2026, month: 12, day: day), mode: .read,
                   range: VisitRange(start: "a", end: "b", startFraction: 0.1, endFraction: 0.2, chapterID: "c0", endChapterID: "c0", chapter: "Chapter 1"),
                   areaID: area)
    }

    /// A journal file as Leaf 1.61 wrote it: no place-name revision, country-only labels.
    private func journalFrom161(_ areas: [ReadingArea]) throws -> URL {
        let directory = ReadingPlaceJournal.directory(in: try temporaryFolder("LeafPlaceNames"))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var contents = ReadingPlaceJournal.Contents()
        contents.placeNames = nil
        contents.editions["book"] = PlaceEdition(fingerprint: "book", title: "Harbour Lights", author: "Author", format: .epub)
        for area in areas { contents.areas[area.id] = area }
        contents.visits = areas.enumerated().map { index, area in
            var visit = visit(area.id, day: index + 1)
            visit.order = index + 1
            return visit
        }
        contents.nextOrder = areas.count + 1
        let data = try JSONEncoder().encode(contents)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("placeNames"))
        try data.write(to: directory.appendingPathComponent("journal.json"))
        return directory
    }

    private func seattleArea() -> [ReadingArea] {
        [area("redmond", 47.674, -122.121), area("redmond-2", 47.668, -122.110, precision: .spot),
         area("capitol-hill", 47.623, -122.319), area("greenwood", 47.690, -122.355),
         area("bothell", 47.760, -122.205, name: "Office"), area("kent", 47.380, -122.235, hidden: true)]
    }

    func testCountryOnlyAreasFrom161AreRenamedOnTheDeviceWhenTheJournalOpens() throws {
        let directory = try journalFrom161(seattleArea())
        let journal = ReadingPlaceJournal(directory: directory)
        let areas = journal.contents.areas
        XCTAssertEqual(journal.contents.placeNames, ReadingPlaceJournal.placeNamesRevision)
        XCTAssertEqual(areas["redmond"]?.label?.city, "Redmond")
        XCTAssertEqual(areas["redmond-2"]?.label?.city, "Redmond")
        XCTAssertEqual(areas["capitol-hill"]?.label?.city, "Seattle")
        XCTAssertEqual(areas["capitol-hill"]?.label?.neighbourhood, "Capitol Hill")
        XCTAssertEqual(areas["capitol-hill"]?.title, "Capitol Hill, Seattle")
        XCTAssertEqual(areas["greenwood"]?.title, "Greenwood, Seattle")
        // The reader's own name, hiding and every visit are kept.
        XCTAssertEqual(areas["bothell"]?.label?.city, "Bothell")
        XCTAssertEqual(areas["bothell"]?.title, "Office")
        XCTAssertEqual(areas["kent"]?.isHidden, true)
        XCTAssertEqual(areas["kent"]?.label?.city, "Kent")
        XCTAssertEqual(journal.contents.visits.count, 6)
        for area in areas.values {
            XCTAssertNotEqual(area.title, "United States of America", area.id)
            XCTAssertEqual(area.label?.country, "United States", area.id)
        }
        // Written back once; opening again changes nothing.
        let reopened = ReadingPlaceJournal(directory: directory)
        XCTAssertEqual(reopened.contents, journal.contents)
        XCTAssertTrue(String(decoding: try Data(contentsOf: directory.appendingPathComponent("journal.json")), as: UTF8.self)
            .contains("\"placeNames\":1"))
    }

    func testRenamedAreasGroupByTownAndAreFoundByTheirNewNamesInEitherLanguage() throws {
        let journal = ReadingPlaceJournal(directory: try journalFrom161(seattleArea()))
        let places = ReadingPlacesIndex(journal: journal, year: nil, query: "", locale: Locale(identifier: "en"))
        XCTAssertEqual(places.groups.map(\.title), ["Bothell", "Redmond", "Seattle"], "The hidden Kent area stays out")
        let redmond = try XCTUnwrap(places.groups.first { $0.title == "Redmond" })
        XCTAssertEqual(Set(redmond.areas.map(\.id)), ["redmond", "redmond-2"])
        let seattle = try XCTUnwrap(places.groups.first { $0.title == "Seattle" })
        XCTAssertEqual(Set(seattle.children.map(\.title)), ["Capitol Hill, Seattle", "Greenwood, Seattle"])
        XCTAssertFalse(places.groups.contains { $0.title.contains("United States") })

        func found(_ query: String, _ language: String = "en") -> [String] {
            ReadingPlacesIndex(journal: journal, year: nil, query: query, locale: Locale(identifier: language)).groups.map(\.title)
        }
        XCTAssertEqual(found("redmond"), ["Redmond"])
        XCTAssertEqual(found("capitol hill"), ["Seattle"])
        XCTAssertEqual(found("雷德蒙德"), ["Redmond"])
        XCTAssertEqual(found("Redmond", "zh-Hans"), ["雷德蒙德"])
        XCTAssertEqual(found("西雅图", "zh-Hans"), ["西雅图"])
        XCTAssertEqual(journal.search("Capitol").map(\.id), ["capitol-hill"])
        XCTAssertEqual(Set(journal.search("Redmond").map(\.id)), ["redmond", "redmond-2"])
    }

    func testARestoredRecoveryCopyFrom161IsRenamedToo() throws {
        let original = ReadingPlaceJournal()
        XCTAssertTrue(original.save(PlaceEdition(fingerprint: "book", title: "Harbour Lights", author: "Author", format: .epub)))
        XCTAssertTrue(original.save(area("redmond", 47.674, -122.121)))
        XCTAssertNotNil(original.record(visit("redmond")))
        var copy = try original.recoveryCopy(device: UUID(), now: Date())
        copy.snapshot.placeNames = nil
        XCTAssertEqual(copy.snapshot.areas["redmond"]?.label, country)
        let restored = ReadingPlaceJournal()
        try restored.restore(copy, localDevice: UUID())
        XCTAssertEqual(restored.contents.areas["redmond"]?.label?.city, "Redmond")
        XCTAssertEqual(restored.contents.placeNames, ReadingPlaceJournal.placeNamesRevision)
        XCTAssertEqual(restored.contents.visits.map(\.id), original.contents.visits.map(\.id))

        // An area the data cannot name keeps the label it had.
        var atSea = ReadingPlaceJournal.Contents()
        atSea.areas["sea"] = area("sea", 10, -135)
        atSea.renamePlaces(namer: ReadingPlaceJournal.namer)
        XCTAssertEqual(atSea.areas["sea"]?.label, country)
    }
}
