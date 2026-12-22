import CoreLocation
import PDFKit
import XCTest
@testable import LeafReader

/// Where I read: the journal's queries (chapter timelines, counts by distinct book,
/// hiding, search), what it writes to disk, and the fixture the screens are built on.
@MainActor
final class ReadingPlacesTests: XCTestCase {
    private func day(_ day: Int, month: Int = 11, year: Int = 2026) -> LocalDay { LocalDay(year: year, month: month, day: day) }
    private func area(_ id: String, city: String? = nil, name: String? = nil) -> ReadingArea {
        ReadingArea(id: id, latitude: 35, longitude: 135.7, radius: 1000, precision: .neighbourhood,
                    label: city.map { AreaLabel(city: $0, country: "Japan") }, personalName: name)
    }
    /// Ten chapters of a tenth each, ids "c0"…"c9".
    private func outline(_ count: Int = 10) -> [PlaceChapter] {
        (0..<count).map { PlaceChapter(id: "c\($0)", label: "Chapter \($0 + 1)", start: Double($0) / Double(count)) }
    }
    private func visit(_ from: Double, _ to: Double, day: Int = 1, mode: PlaceVisit.Mode = .read, area: String? = nil, chapters: (String, String)? = nil) -> PlaceVisit {
        visit("book", from, to, day: day, mode: mode, area: area, chapters: chapters)
    }
    private func visit(_ edition: String, _ from: Double, _ to: Double, day: Int = 1, year: Int = 2026, mode: PlaceVisit.Mode = .read,
                       area: String? = nil, chapters: (String, String)? = nil, highlights: [UUID] = []) -> PlaceVisit {
        let first = chapters?.0 ?? "c\(min(9, Int(from * 10)))", last = chapters?.1 ?? "c\(min(9, Int(max(from, to - 0.0001) * 10)))"
        return PlaceVisit(edition: edition, day: self.day(day, year: year), mode: mode,
                          range: VisitRange(start: "a", end: "b", startFraction: from, endFraction: to, chapterID: first, endChapterID: last, chapter: "Chapter"),
                          areaID: area, highlightIDs: highlights)
    }
    private func journal(_ editions: [String] = ["book"]) -> ReadingPlaceJournal {
        let journal = ReadingPlaceJournal()
        for edition in editions {
            journal.save(PlaceEdition(fingerprint: edition, title: edition.capitalized, author: "Author", format: .epub, chapters: outline()))
        }
        return journal
    }

    func testFoldingKeepsTheBestPositionRegardlessOfJoinOrder() throws {
        let stamp = Date(timeIntervalSinceReferenceDate: 800_100_200)
        var first = visit(0.05, 0.06, area: "kyoto")
        var later = visit(0.065, 0.075, area: "kyoto")
        first.position = PlaceFix(latitude: 35.00521, longitude: 135.77161, accuracy: 8, timestamp: stamp)
        later.position = PlaceFix(latitude: 35.00522, longitude: 135.77162, accuracy: 8, timestamp: stamp + 20)
        XCTAssertEqual(first.joined(with: later).position, first.position)
        XCTAssertEqual(later.joined(with: first).position, first.position)
        later.position?.accuracy = 4
        XCTAssertEqual(first.joined(with: later).position, later.position)
        XCTAssertEqual(later.joined(with: first).position, later.position)

        let journal = journal()
        journal.save(area("kyoto", city: "Kyoto"))
        journal.record(first)
        journal.record(later)
        var snapshot = journal.contents
        XCTAssertTrue(snapshot.mergeResumedVisits())
        XCTAssertEqual(snapshot.visits.map(\.id), [first.id])
        XCTAssertEqual(snapshot.visits.first?.position, later.position)
        later.areaID = "other-side"
        XCTAssertEqual(first.joined(with: later).position, first.position)
        XCTAssertEqual(later.joined(with: first).position, later.position)
    }

    func testFirstPositionRenamesANeighbourhoodWithoutFoldingAnotherBookDayOrMode() throws {
        let journal = journal(["book", "other"])
        let original = area("border", city: "Old Town")
        journal.save(original)
        let previous = [visit("other", 0.05, 0.09, day: 4, area: original.id),
                        visit(0.05, 0.08, day: 2, area: original.id),
                        visit(0.06, 0.07, day: 5, mode: .listened, area: original.id)]
        for item in previous { journal.record(item) }
        var first = visit(0.05, 0.09, area: original.id)
        let coordinate = PlaceFix(latitude: 35.00521, longitude: 135.77161, accuracy: 5,
                                  timestamp: Date(timeIntervalSinceReferenceDate: 800_100_200))
        first.position = coordinate
        let name: (CLLocationCoordinate2D, Double) -> AreaLabel? = { point, accuracy in
            AreaLabel(city: point.latitude == coordinate.latitude && accuracy == coordinate.accuracy ? "Kyoto" : "Old Town", country: "Japan")
        }
        journal.record(first, namer: name)
        let updated = try XCTUnwrap(journal.area(original.id))
        XCTAssertEqual(updated.title, "Kyoto")
        XCTAssertEqual(updated.latitude, original.latitude)
        XCTAssertEqual(updated.longitude, original.longitude)
        XCTAssertEqual(updated.radius, original.radius)

        var otherTown = area("other-side", city: "Kyoto")
        otherTown.longitude += 1
        journal.save(otherTown)
        let other = [visit("other", 0.05, 0.09, area: otherTown.id),
                     visit(0.05, 0.09, day: 3, area: otherTown.id),
                     visit(0.05, 0.09, mode: .listened, area: otherTown.id)]
        for item in other { journal.record(item) }
        var snapshot = journal.contents
        XCTAssertTrue(snapshot.samePlace(original.id, otherTown.id))
        XCTAssertFalse(snapshot.mergeResumedVisits())
        XCTAssertEqual(Set(snapshot.visits.map(\.id)), Set((previous + [first] + other).map(\.id)))
        journal.setPersonalName("My reading place", area: original.id)
        var better = visit(0.11, 0.15, day: 4, area: original.id)
        better.position = PlaceFix(latitude: 35.00523, longitude: 135.77163, accuracy: 2, timestamp: coordinate.timestamp + 100)
        journal.record(better, namer: name)
        XCTAssertEqual(journal.area(original.id)?.title, "My reading place")
        XCTAssertEqual(journal.area(original.id)?.label?.city, "Kyoto")
    }

    func testPositionsRoundTripInTheJournalAndRecoveryAndAreRemovedByDeletion() throws {
        let root = try temporaryFolder("LeafPositionFiles")
        let directory = ReadingPlaceJournal.directory(in: root)
        let original = ReadingPlaceJournal(directory: directory)
        original.save(PlaceEdition(fingerprint: "book", title: "Test book", author: "", format: .epub))
        original.save(area("kyoto", city: "Kyoto"))
        let device = UUID()
        let journalFile = directory.appendingPathComponent("journal.json")
        let recoveryFile = root.appendingPathComponent("recovery.json")
        let timestamp = Date(timeIntervalSinceReferenceDate: 800_100_200)
        var item = visit(0.05, 0.09, area: "kyoto")
        original.record(item)
        XCTAssertNil(ReadingPlaceJournal(directory: directory).contents.visits.first?.position)
        let oldCopy = try original.recoveryCopy(device: device, now: timestamp)
        let restoredOld = ReadingPlaceJournal()
        try restoredOld.restore(oldCopy, localDevice: UUID())
        XCTAssertNil(restoredOld.contents.visits.first?.position)

        let position = PlaceFix(latitude: 35.00521, longitude: 135.77161, accuracy: 8, timestamp: timestamp)
        item.position = position
        func filesContainPosition(_ expected: Bool, source: ReadingPlaceJournal) throws {
            let copy = try source.recoveryCopy(device: device, now: timestamp)
            try JSONEncoder().encode(copy).write(to: recoveryFile, options: .atomic)
            for file in [journalFile, recoveryFile] {
                let text = try String(contentsOf: file, encoding: .utf8)
                XCTAssertEqual(text.contains("35.00521"), expected, file.lastPathComponent)
                XCTAssertEqual(text.contains("135.77161"), expected, file.lastPathComponent)
            }
        }
        original.record(item)
        try filesContainPosition(true, source: original)
        let copy = try JSONDecoder().decode(ReadingPlacesRecoveryCopy.self, from: Data(contentsOf: recoveryFile))
        let restored = ReadingPlaceJournal()
        try restored.restore(copy, localDevice: UUID())
        XCTAssertEqual(restored.contents.visits.first?.position, position)
        let reopened = ReadingPlaceJournal(directory: directory)
        XCTAssertEqual(reopened.contents.visits.first?.position, position)

        original.setHidden(true, area: "kyoto")
        try filesContainPosition(true, source: original)
        XCTAssertTrue(original.visits(for: "book").isEmpty)
        XCTAssertTrue(original.books(at: ["kyoto"]).isEmpty)
        XCTAssertTrue(original.search("Kyoto").isEmpty)
        XCTAssertTrue(original.contents.namingPositions().isEmpty)
        original.setHidden(false, area: "kyoto")
        try filesContainPosition(true, source: original)
        XCTAssertEqual(original.visits(for: "book").count, 1)
        XCTAssertNil(original.visits(for: "book").first?.position)

        let deletions: [(ReadingPlaceJournal, UUID) -> Bool] = [
            { $0.delete(visit: $1) }, { journal, _ in journal.delete(area: "kyoto") },
            { journal, _ in journal.deleteHistory(edition: "book") }, { journal, _ in journal.reset() },
        ]
        for delete in deletions {
            let fresh = ReadingPlaceJournal(directory: directory)
            try fresh.restore(copy, localDevice: UUID())
            XCTAssertTrue(delete(fresh, item.id))
            try filesContainPosition(false, source: fresh)
            // Subsequent restore checks are isolated from the earlier deletion ledger.
            try FileManager.default.removeItem(at: journalFile)
        }
    }

    func testRecoveryValidationRejectsInvalidPositionAndPositionWithoutAnArea() throws {
        let journal = journal()
        journal.save(area("kyoto"))
        journal.record(visit(0.05, 0.09, area: "kyoto"))
        let device = UUID()
        let timestamp = Date(timeIntervalSinceReferenceDate: 800_100_200)
        let copy = try journal.recoveryCopy(device: device, now: timestamp)
        for position in [
            PlaceFix(latitude: 91, longitude: 135.77, accuracy: 8, timestamp: timestamp),
            PlaceFix(latitude: 35, longitude: 181, accuracy: 8, timestamp: timestamp),
            PlaceFix(latitude: 35, longitude: 135.77, accuracy: -1, timestamp: timestamp),
            PlaceFix(latitude: 35, longitude: 135.77, accuracy: .infinity, timestamp: timestamp),
            PlaceFix(latitude: 35, longitude: 135.77, accuracy: 8, timestamp: Date(timeIntervalSinceReferenceDate: .infinity)),
        ] {
            var damaged = copy
            damaged.snapshot.visits[0].position = position
            XCTAssertThrowsError(try damaged.validated(for: device)) { XCTAssertEqual($0 as? ReadingPlacesRecoveryCopy.Failure, .invalid) }
        }
        var orphan = copy
        orphan.snapshot.visits[0].areaID = nil
        orphan.snapshot.visits[0].position = PlaceFix(latitude: 35, longitude: 135.77, accuracy: 0, timestamp: timestamp)
        XCTAssertThrowsError(try orphan.validated(for: device)) { XCTAssertEqual($0 as? ReadingPlacesRecoveryCopy.Failure, .invalid) }
    }
    /// The fixture's two books in a temporary library, and a journal seeded for them.
    private func fixture(directory: URL? = nil) throws -> (journal: ReadingPlaceJournal, ferry: Book, garden: Book, disk: LibraryDisk) {
        let disk = try LibraryDisk(root: try temporaryFolder("LeafPlaces"))
        let books = try UITestPlacesFixture.books([], disk: disk)
        let journal = ReadingPlaceJournal(directory: directory)
        UITestPlacesFixture.seed(journal, books: books)
        return (journal, try XCTUnwrap(books.first { $0.title == "Night Ferry" }), try XCTUnwrap(books.first { $0.title == "Garden Notes" }), disk)
    }

    // MARK: Timeline

    func testTimelineSaysMappedWitnessedOrNoRecordForEachChapter() {
        let journal = journal()
        journal.save(area("kyoto", city: "Kyoto"))
        let mapped = visit(0.02, 0.08, area: "kyoto"), heard = visit(0.12, 0.18, day: 2, mode: .listened)
        // Chapter 4 has both: a place wins for the chapter, and each part keeps its own state.
        let first = visit(0.30, 0.34, day: 3, area: "kyoto"), second = visit(0.34, 0.38, day: 4, mode: .listened)
        for visit in [mapped, heard, first, second] { journal.record(visit) }
        let timeline = journal.timeline(for: "book")
        XCTAssertEqual(timeline.map(\.chapter.id), (0..<10).map { "c\($0)" })
        XCTAssertEqual(timeline.map(\.state), [.mapped, .witnessed, .noRecord, .mapped, .noRecord, .noRecord, .noRecord, .noRecord, .noRecord, .noRecord])
        XCTAssertEqual(timeline[0].stretches.map(\.visitIDs), [[mapped.id]])
        XCTAssertEqual(timeline[0].stretches[0].start, 0.02, accuracy: 0.0001)
        XCTAssertEqual(timeline[0].stretches[0].end, 0.08, accuracy: 0.0001)
        XCTAssertEqual(timeline[0].areaIDs, ["kyoto"])
        XCTAssertEqual(timeline[0].end, 0.1, accuracy: 0.0001)
        XCTAssertEqual(timeline[1].stretches.map(\.state), [.witnessed])
        XCTAssertEqual(timeline[1].stretches.map(\.visitIDs), [[heard.id]])
        XCTAssertEqual(timeline[1].areaIDs, [])
        XCTAssertEqual(timeline[3].stretches.map(\.state), [.mapped, .witnessed])
        XCTAssertEqual(timeline[3].stretches.map(\.visitIDs), [[first.id], [second.id]])
        XCTAssertTrue(timeline[2].stretches.isEmpty, "A chapter nobody recorded stays empty; it is never filled in from its neighbours")
        XCTAssertEqual(timeline[9].end, 1)
    }

    func testTimelineKeepsRereadingAsSeparateVisitsOnTheSameStretch() {
        let journal = journal()
        journal.save(area("kyoto", city: "Kyoto")); journal.save(area("tokyo", city: "Tokyo"))
        let first = visit(0.10, 0.16, day: 1, area: "kyoto"), again = visit(0.13, 0.19, day: 9, mode: .listened, area: "tokyo")
        journal.record(first); journal.record(again)
        let chapter = journal.timeline(for: "book")[1]
        XCTAssertEqual(chapter.stretches.map(\.visitIDs), [[first.id], [first.id, again.id], [again.id]], "The overlap lists both visits, in the order they happened")
        XCTAssertEqual(chapter.stretches.map { ($0.start * 100).rounded() }, [10, 13, 16])
        XCTAssertEqual(chapter.stretches[1].areaIDs, ["kyoto", "tokyo"])
        XCTAssertEqual(chapter.areaIDs, ["kyoto", "tokyo"])
        XCTAssertEqual(journal.visits(for: "book").count, 2, "Reading the same pages again is another visit, not a merged one")
    }

    func testTimelineFollowsChapterIDsAndStopsAtAChapterBoundary() {
        let journal = journal()
        journal.save(area("kyoto", city: "Kyoto"))
        // Ends exactly where chapter 3 starts: chapter 3 has no record.
        journal.record(visit(0.10, 0.20, area: "kyoto"))
        // The reader named chapters 6 to 8, whatever the rounded fractions say.
        journal.record(visit(0.49, 0.71, day: 2, area: "kyoto", chapters: ("c5", "c7")))
        var states = journal.timeline(for: "book").map(\.state)
        XCTAssertEqual(states, [.noRecord, .mapped, .noRecord, .noRecord, .noRecord, .mapped, .mapped, .mapped, .noRecord, .noRecord])
        // An outline the visits' ids do not belong to places them by their fractions.
        let halves = [PlaceChapter(id: "first", label: "Part one", start: 0), PlaceChapter(id: "second", label: "Part two", start: 0.5)]
        states = journal.timeline(for: "book", chapters: halves).map(\.state)
        XCTAssertEqual(states, [.mapped, .mapped])
        // A single page still has a stretch to show.
        journal.record(visit(0.85, 0.85, day: 3, mode: .listened))
        let page = journal.timeline(for: "book")[8]
        XCTAssertEqual(page.state, .witnessed)
        XCTAssertEqual(page.stretches.count, 1)
        XCTAssertGreaterThan(page.stretches[0].end, page.stretches[0].start)
    }

    func testTimelineShowsAVisitInAContentsEntryThatSharesItsStartWithTheNext() {
        // Two headings in one file: both entries start at 20 %, and the first has no width.
        let journal = ReadingPlaceJournal()
        let chapters = [PlaceChapter(id: "a", label: "One", start: 0), PlaceChapter(id: "b", label: "Two", start: 0.2),
                        PlaceChapter(id: "b1", label: "Two, part one", depth: 1, start: 0.2), PlaceChapter(id: "c", label: "Three", start: 0.5)]
        journal.save(ReadingArea(id: "home", latitude: 0, longitude: 0, radius: 750, precision: .neighbourhood))
        let read = try? XCTUnwrap(journal.record(visit(0.2, 0.2, area: "home", chapters: ("b", "b"))))
        let timeline = journal.timeline(for: "book", chapters: chapters)
        XCTAssertEqual(timeline.map(\.state), [.noRecord, .mapped, .noRecord, .noRecord])
        XCTAssertEqual(timeline[1].stretches.map(\.visitIDs), [[read?.id].compactMap { $0 }])
        XCTAssertEqual(timeline[1].stretches.first?.start, 0.2)
        XCTAssertEqual(timeline[1].stretches.first?.end, 0.2)
        XCTAssertEqual(timeline[1].areaIDs, ["home"])
    }
    func testTimelineWithoutAnOutlineIsOneEntryForTheWholeBook() {
        let journal = ReadingPlaceJournal()
        XCTAssertEqual(journal.timeline(for: "unknown").map(\.state), [.noRecord])
        journal.save(area("kyoto", city: "Kyoto"))
        journal.record(visit("plain", 0.2, 0.4, area: "kyoto", chapters: ("", "")))
        let timeline = journal.timeline(for: "plain")
        XCTAssertEqual(timeline.count, 1)
        XCTAssertEqual(timeline[0].state, .mapped)
        XCTAssertEqual(timeline[0].end, 1)
        XCTAssertEqual(timeline[0].stretches.count, 1)
    }

    // MARK: Counts

    func testAreasCountDistinctBooksAndACityCountsEachBookOnce() throws {
        let journal = journal(["ferry", "garden", "atlas"])
        journal.save(area("cafe", city: "Kyoto", name: "Café")); journal.save(area("hotel", city: "Kyoto", name: "Hotel")); journal.save(area("tokyo", city: "Tokyo"))
        // Three visits to one book at the café are one book.
        journal.record(visit("ferry", 0.1, 0.2, day: 1, area: "cafe"))
        journal.record(visit("ferry", 0.2, 0.3, day: 2, area: "cafe"))
        journal.record(visit("ferry", 0.1, 0.2, day: 3, area: "cafe"))
        journal.record(visit("garden", 0.1, 0.2, day: 4, area: "cafe"))
        journal.record(visit("ferry", 0.3, 0.4, day: 5, mode: .listened, area: "hotel"))
        journal.record(visit("atlas", 0.3, 0.4, day: 6, area: "tokyo"))
        journal.record(visit("atlas", 0.4, 0.5, day: 7))
        let areas = journal.areas()
        XCTAssertEqual(areas.map(\.id), ["tokyo", "hotel", "cafe"], "The latest visit first")
        let cafe = try XCTUnwrap(areas.first { $0.id == "cafe" })
        XCTAssertEqual(cafe.bookCount, 2)
        XCTAssertEqual(cafe.editions, ["garden", "ferry"])
        XCTAssertEqual(cafe.visitCount, 4)
        XCTAssertEqual(cafe.firstDay, day(1)); XCTAssertEqual(cafe.lastDay, day(4))
        let kyoto = areas.filter { $0.area.cityKey == "Kyoto||Japan" }
        XCTAssertEqual(kyoto.map(\.bookCount).reduce(0, +), 3)
        XCTAssertEqual(kyoto.distinctEditions.count, 2, "Night Ferry at the café and at the hotel is one Kyoto book")
        XCTAssertEqual(kyoto.map(\.visitCount).reduce(0, +), 5)
        let books = journal.books(at: ["cafe", "hotel"])
        XCTAssertEqual(books.map(\.edition.fingerprint), ["ferry", "garden"])
        XCTAssertEqual(books[0].visits.count, 4)
        XCTAssertEqual(books[0].modes, [.read, .listened])
        XCTAssertEqual(books[0].days, [day(1), day(2), day(3), day(5)])
        XCTAssertEqual(journal.books(at: ["tokyo"]).map(\.visits.count), [1], "A visit with no place belongs to no area")
        XCTAssertEqual(journal.visits(for: "atlas").count, 2)
    }

    func testAYearNarrowsAreasBooksAndSearch() {
        let journal = journal(["ferry", "garden"])
        journal.save(area("kyoto", city: "Kyoto")); journal.save(area("tokyo", city: "Tokyo"))
        journal.record(visit("ferry", 0.1, 0.2, day: 3, year: 2025, area: "kyoto"))
        journal.record(visit("garden", 0.1, 0.2, day: 4, year: 2026, area: "kyoto"))
        journal.record(visit("ferry", 0.2, 0.3, day: 5, year: 2026, area: "tokyo"))
        XCTAssertEqual(journal.years, [2026, 2025])
        XCTAssertEqual(journal.areas(year: 2025).map(\.id), ["kyoto"])
        XCTAssertEqual(journal.areas(year: 2025).first?.editions, ["ferry"])
        XCTAssertEqual(journal.areas(year: 2026).first { $0.id == "kyoto" }?.editions, ["garden"])
        XCTAssertEqual(journal.areas().first { $0.id == "kyoto" }?.bookCount, 2)
        XCTAssertEqual(journal.books(at: ["kyoto"], year: 2025).map(\.edition.fingerprint), ["ferry"])
        XCTAssertEqual(journal.search("ferry", year: 2025).map(\.id), ["kyoto"])
        XCTAssertEqual(journal.search("ferry").map(\.id), ["tokyo", "kyoto"])
        XCTAssertTrue(journal.areas(year: 2024).isEmpty)
    }

    func testSearchMatchesPlaceNamesVisitNamesAndBooksInEnglishAndChinese() {
        let journal = ReadingPlaceJournal()
        journal.save(PlaceEdition(fingerprint: "ferry", title: "Night Ferry", author: "Aiko Maren", format: .epub))
        journal.save(PlaceEdition(fingerprint: "dream", title: "红楼梦", author: "曹雪芹", format: .epub))
        journal.save(ReadingArea(id: "cafe", latitude: 35, longitude: 135.7, radius: 150, precision: .spot, label: AreaLabel(city: "Kyoto", region: "Kyoto", country: "Japan"), personalName: "Café by the river"))
        journal.save(ReadingArea(id: "hangzhou", latitude: 30.25, longitude: 120.15, radius: 1000, precision: .neighbourhood, label: AreaLabel(city: "杭州", region: "浙江", country: "中国"), personalName: "西湖边"))
        var train = visit("ferry", 0.1, 0.2, day: 1, area: "cafe"); train.label = "Window seat"
        journal.record(train)
        journal.record(visit("dream", 0.1, 0.2, day: 2, area: "hangzhou"))
        XCTAssertEqual(journal.search("cafe").map(\.id), ["cafe"], "Accents and case are ignored")
        XCTAssertEqual(journal.search("japan").map(\.id), ["cafe"])
        XCTAssertEqual(journal.search("window").map(\.id), ["cafe"])
        XCTAssertEqual(journal.search("night kyoto").map(\.id), ["cafe"], "Every word has to match something about the place")
        XCTAssertEqual(journal.search("杭州").map(\.id), ["hangzhou"])
        XCTAssertEqual(journal.search("西湖").map(\.id), ["hangzhou"])
        XCTAssertEqual(journal.search("红楼").map(\.id), ["hangzhou"])
        XCTAssertTrue(journal.search("osaka").isEmpty)
        XCTAssertEqual(journal.search("  ").count, 2)
    }

    // MARK: Hiding, deleting, changing

    func testAHiddenAreaLeavesEveryQueryIncludingItsLaterVisits() {
        let journal = journal(["ferry", "garden"])
        journal.save(area("cafe", city: "Kyoto", name: "Café")); journal.save(area("hotel", city: "Kyoto"))
        journal.record(visit("ferry", 0.1, 0.2, day: 1, area: "cafe"))
        journal.record(visit("garden", 0.1, 0.2, day: 2, area: "cafe"))
        journal.record(visit("ferry", 0.2, 0.3, day: 3, area: "hotel"))
        journal.setHidden(true, area: "cafe")
        XCTAssertEqual(journal.areas().map(\.id), ["hotel"])
        XCTAssertNil(journal.area("cafe"))
        XCTAssertEqual(journal.hiddenAreas.map(\.id), ["cafe"])
        XCTAssertEqual(journal.areas().distinctEditions, ["ferry"], "The same book still appears at the place that is not hidden")
        XCTAssertTrue(journal.books(at: ["cafe"]).isEmpty)
        XCTAssertTrue(journal.search("Café").isEmpty)
        XCTAssertTrue(journal.search("garden").isEmpty)
        XCTAssertTrue(journal.visits(for: "garden").isEmpty)
        XCTAssertEqual(journal.timeline(for: "ferry").map(\.state).prefix(3), [.noRecord, .noRecord, .mapped])
        XCTAssertEqual(journal.timeline(for: "garden").map(\.state).prefix(2), [.noRecord, .noRecord])
        // Capture saves the area again on a later visit; it stays hidden and keeps its name.
        journal.save(area("cafe", city: "Kyoto"))
        journal.record(visit("garden", 0.2, 0.3, day: 9, area: "cafe"))
        XCTAssertEqual(journal.areas().map(\.id), ["hotel"])
        XCTAssertEqual(journal.years, [2026])
        journal.setHidden(false, area: "cafe")
        XCTAssertEqual(journal.areas().map(\.id), ["cafe", "hotel"])
        XCTAssertEqual(journal.area("cafe")?.personalName, "Café")
        XCTAssertEqual(journal.areas().first?.visitCount, 3)
        XCTAssertTrue(journal.hiddenAreas.isEmpty)
    }

    func testDeletingAVisitAPlaceABookOrEverything() {
        let journal = journal(["ferry", "garden"])
        journal.save(area("cafe", city: "Kyoto")); journal.save(area("hotel", city: "Kyoto"))
        let highlight = UUID()
        let first = visit("ferry", 0.1, 0.2, day: 1, area: "cafe", highlights: [highlight, UUID()])
        journal.record(first)
        journal.record(visit("garden", 0.1, 0.2, day: 2, area: "cafe"))
        journal.record(visit("ferry", 0.2, 0.3, day: 3, area: "hotel"))
        journal.record(visit("ferry", 0.3, 0.4, day: 4))
        journal.unlinkHighlight(highlight)
        XCTAssertEqual(journal.visits(for: "ferry").first?.highlightIDs.count, 1, "A removed highlight takes its link with it")
        journal.setLabel("  Window seat ", visit: first.id)
        XCTAssertEqual(journal.visits(for: "ferry").first?.label, "Window seat")
        journal.setPersonalName("River café", area: "cafe")
        XCTAssertEqual(journal.area("cafe")?.title, "River café")
        journal.setPersonalName(" ", area: "cafe")
        XCTAssertEqual(journal.area("cafe")?.title, "Kyoto", "Without the reader's name the offline label names the place")
        journal.delete(visit: first.id)
        XCTAssertEqual(journal.areas().first { $0.id == "cafe" }?.editions, ["garden"])
        journal.delete(area: "cafe")
        XCTAssertEqual(journal.areas().map(\.id), ["hotel"])
        XCTAssertTrue(journal.visits(for: "garden").isEmpty, "A deleted place takes its visits with it")
        XCTAssertNotNil(journal.edition("garden"), "The book's own record stays")
        journal.deleteHistory(edition: "ferry")
        XCTAssertTrue(journal.areas().isEmpty)
        XCTAssertNil(journal.edition("ferry"))
        journal.record(visit("garden", 0.1, 0.2, day: 5, area: "hotel"))
        journal.reset()
        let reset = journal.contents
        XCTAssertTrue(reset.areas.isEmpty && reset.visits.isEmpty && reset.editions.isEmpty)
        XCTAssertEqual(reset.nextOrder, 1)
        XCTAssertEqual(journal.recoveryHistory.resetVersion, 1)
    }

    func testAVisitKeepsItsOrderWhenItGrowsAndDaysOrderBeforeSequence() {
        let journal = journal()
        var first = visit(0.1, 0.12, day: 5)
        XCTAssertEqual([journal.record(first)?.order, journal.record(visit(0.5, 0.52, day: 5))?.order], [1, 2])
        // The sitting goes on: the same visit, a longer range.
        first.range.endFraction = 0.19
        XCTAssertEqual(journal.record(first)?.order, 1)
        XCTAssertEqual(journal.visits(for: "book").map(\.order), [1, 2])
        XCTAssertEqual(journal.visits(for: "book").first?.range.endFraction, 0.19)
        // A visit written later for an earlier day (a restored copy) still sorts by its day.
        let earlier = journal.record(visit(0.7, 0.72, day: 2))
        XCTAssertEqual(earlier?.order, 3)
        XCTAssertEqual(journal.visits(for: "book").map(\.order), [3, 1, 2])
    }

    // MARK: What is displayed

    func testRangesReadAsChapterAndPercentRoundedDownAsTheReaderCountsOrAsPDFPages() {
        var range = VisitRange(start: "a", end: "b", startFraction: 0.306, endFraction: 0.354, chapterID: "3", endChapterID: "3", chapter: "Chapter 4")
        XCTAssertEqual(range.display, "Chapter 4, 30–35%")
        range.chapter = "第四回"
        XCTAssertEqual(range.display, "第四回, 30–35%")
        range.isApproximate = true
        XCTAssertEqual(range.display, "第四回, about 30–35%")
        range.chapter = ""; range.isApproximate = false; range.endFraction = 0.308
        XCTAssertEqual(range.display, "30%")
        // The owner's The Steps: the book at 5.8% read "5% read"; its visit there said "6%".
        range.startFraction = 0.0565; range.endFraction = 0.058
        XCTAssertEqual(range.display, "5%")
        XCTAssertEqual(ReadingStatus.percent(0.058, finished: false), 5)
        // Exact hundredths are not one less (0.29 × 100 is 28.999…).
        range.startFraction = 0.29; range.endFraction = 0.57
        XCTAssertEqual(range.display, "29–57%")
        range.pages = 48...51
        XCTAssertEqual(range.display, "pp. 48–51")
        range.pages = 7...7
        XCTAssertEqual(range.display, "p. 7")
        XCTAssertEqual(ReadingArea(id: "x", latitude: 0, longitude: 0, radius: 30_000, precision: .region, label: AreaLabel(region: "Hokkaido", country: "Japan")).title, "Hokkaido")
        XCTAssertNil(ReadingArea(id: "x", latitude: 0, longitude: 0, radius: 30_000, precision: .region, label: AreaLabel(region: "Hokkaido")).cityKey, "Too uncertain for a city: it joins no city group")
        XCTAssertNil(ReadingArea(id: "x", latitude: 0, longitude: 0, radius: 1000, precision: .neighbourhood).title)
    }

    func testADayIsTheLocalCalendarDayAndShowsInTheReadersLocale() throws {
        var tokyo = Calendar(identifier: .gregorian)
        tokyo.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        var pacific = Calendar(identifier: .gregorian)
        pacific.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        // 12 Nov 2026 00:30 in Tokyo is still the 11th on the Pacific coast.
        let moment = try XCTUnwrap(tokyo.date(from: DateComponents(year: 2026, month: 11, day: 12, hour: 0, minute: 30)))
        XCTAssertEqual(LocalDay(moment, calendar: tokyo), LocalDay(year: 2026, month: 11, day: 12))
        XCTAssertEqual(LocalDay(moment, calendar: pacific), LocalDay(year: 2026, month: 11, day: 11))
        XCTAssertLessThan(LocalDay(year: 2026, month: 2, day: 28), LocalDay(year: 2026, month: 11, day: 1))
        let formatter = DateFormatter()
        formatter.calendar = tokyo; formatter.timeZone = tokyo.timeZone
        formatter.locale = Locale(identifier: "zh_CN"); formatter.setLocalizedDateFormatFromTemplate("MMMd")
        XCTAssertEqual(formatter.string(from: try XCTUnwrap(LocalDay(year: 2026, month: 11, day: 12).date(in: tokyo))), "11月12日")
        formatter.locale = Locale(identifier: "en_GB"); formatter.setLocalizedDateFormatFromTemplate("MMMd")
        XCTAssertEqual(formatter.string(from: try XCTUnwrap(LocalDay(year: 2026, month: 11, day: 12).date(in: tokyo))), "12 Nov")
    }

    // MARK: The file

    func testTheJournalIsKeptOutOfBackupsAndHoldsNoTimesOrText() throws {
        let directory = ReadingPlaceJournal.directory(in: try temporaryFolder("LeafPlaces"))
        let seeded = try fixture(directory: directory)
        let file = directory.appendingPathComponent("journal.json")
        XCTAssertEqual(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        let reopened = ReadingPlaceJournal(directory: directory)
        XCTAssertEqual(reopened.contents, seeded.journal.contents)
        XCTAssertEqual(reopened.contents.visits.count, 9)
        // A visit is a day, an order and a range: no clock time, no coordinates, no words from the book.
        let stored = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let visits = try XCTUnwrap(stored["visits"] as? [[String: Any]])
        var keys = Set<String>()
        for visit in visits { keys.formUnion(visit.keys) }
        XCTAssertEqual(keys, ["id", "edition", "day", "order", "mode", "range", "areaID", "label", "highlightIDs", "finishedHere"])
        XCTAssertEqual(Set(try XCTUnwrap(visits.first?["day"] as? [String: Any]).keys), ["year", "month", "day"])
        let ranges = visits.compactMap { $0["range"] as? [String: Any] }
        XCTAssertTrue(Set(ranges.flatMap(\.keys)).isSubset(of: ["start", "end", "startFraction", "endFraction", "chapterID", "endChapterID", "chapter", "pages", "isApproximate"]))
        let text = String(decoding: try Data(contentsOf: file), as: UTF8.self)
        for highlight in seeded.ferry.annotations + seeded.garden.annotations {
            XCTAssertFalse(text.contains(highlight.text), "A highlight is linked by its id; its words stay in the library")
        }
        XCTAssertFalse(text.contains("The ferry left the quay"))
        let areas = try XCTUnwrap(stored["areas"] as? [String: [String: Any]])
        XCTAssertEqual(Set(areas.values.flatMap(\.keys)), ["id", "latitude", "longitude", "radius", "precision", "label", "personalName", "isHidden"])
    }

    func testAJournalThatCannotBeReadIsNeverReplacedAndADamagedOneIsSetAside() throws {
        let directory = ReadingPlaceJournal.directory(in: try temporaryFolder("LeafPlaces"))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("journal.json")
        // Unreadable, as a protected file is while the phone is locked: here, a folder in its place.
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        let locked = ReadingPlaceJournal(directory: directory)
        XCTAssertFalse(locked.isAvailable)
        XCTAssertNil(locked.record(visit(0.1, 0.2)), "Nothing is recorded over a journal that could not be read")
        XCTAssertFalse(locked.reset())
        var isDirectory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path, isDirectory: &isDirectory) && isDirectory.boolValue)
        // It opens: the journal is read and writing works again.
        try FileManager.default.removeItem(at: file)
        let other = ReadingPlaceJournal(directory: directory)
        other.record(visit(0.3, 0.4))
        XCTAssertNotNil(locked.record(visit(0.1, 0.2)))
        XCTAssertTrue(locked.isAvailable)
        XCTAssertEqual(ReadingPlaceJournal(directory: directory).contents.visits.count, 2, "The visit written meanwhile was read before the new one was added")
        // Damaged: set aside, not deleted, and a new journal starts.
        try Data("{ not a journal".utf8).write(to: file)
        let fresh = ReadingPlaceJournal(directory: directory)
        XCTAssertTrue(fresh.isAvailable)
        XCTAssertTrue(fresh.contents.visits.isEmpty)
        XCTAssertEqual(try String(contentsOf: directory.appendingPathComponent("journal.unreadable.json"), encoding: .utf8), "{ not a journal")
    }

    // MARK: The fixture

    func testTheFixtureMatchesTheBookAndPlaceScreens() throws {
        let (journal, ferry, garden, disk) = try fixture()
        // Night Ferry: three places, seven visits, read to 64 % in chapter 9.
        let visits = journal.visits(for: ferry.fingerprint)
        XCTAssertEqual(visits.count, 7)
        XCTAssertEqual(visits.map(\.range.display), ["Chapter 1, 0–17%", "Chapter 3, 17–24%", "Chapter 4, 31–35%", "Chapter 4, 35–41%", "Chapter 4, 41–44%", "Chapter 5, 45–52%", "Chapter 9, 60–64%"])
        XCTAssertEqual(visits.map(\.range.endChapterID), ["1", "2", "3", "3", "3", "4", "8"], "The first visit runs through chapters 1 and 2")
        XCTAssertEqual(visits.map(\.mode), [.read, .listened, .read, .listened, .listened, .read, .read])
        XCTAssertEqual(visits.map(\.day.day), [8, 10, 12, 14, 15, 20, 28])
        XCTAssertEqual(visits.map(\.areaID), ["fixture-home", "fixture-tokyo", "fixture-kyoto-cafe", "fixture-kyoto-hotel", nil, "fixture-home", "fixture-home"])
        XCTAssertEqual(visits[4].label, "Train to Osaka")
        XCTAssertEqual(visits[2].highlightIDs, ferry.annotations.map(\.id))
        XCTAssertEqual(ferry.annotations.count, 2)
        XCTAssertTrue(ferry.annotations.allSatisfy(\.valid))
        XCTAssertEqual(ferry.progress, 0.64)
        let places = Set(visits.compactMap(\.areaID).compactMap { journal.area($0)?.cityKey })
        XCTAssertEqual(places.count, 3, "Home, Tokyo and Kyoto")
        let timeline = journal.timeline(for: ferry.fingerprint)
        XCTAssertEqual(timeline.map(\.chapter.label), (1...12).map { "Chapter \($0)" })
        XCTAssertEqual(timeline.map(\.chapter.id), (0..<12).map(String.init), "Contents ids as the reader numbers them")
        XCTAssertEqual(timeline.map(\.state), [.mapped, .mapped, .mapped, .mapped, .mapped, .noRecord, .noRecord, .noRecord, .mapped, .noRecord, .noRecord, .noRecord])
        XCTAssertEqual(timeline[3].stretches.map(\.state), [.mapped, .mapped, .witnessed], "Chapter 4: the café, the return visit, then the train with no place")
        XCTAssertEqual(timeline[3].areaIDs, ["fixture-kyoto-cafe", "fixture-kyoto-hotel"])
        XCTAssertEqual(timeline[3].chapter.start, 0.30, accuracy: 0.000_001)
        XCTAssertEqual(timeline[8].chapter.start, 0.60, accuracy: 0.000_001)
        XCTAssertEqual(timeline.filter { $0.areaIDs.contains("fixture-home") }.map(\.chapter.label), ["Chapter 1", "Chapter 2", "Chapter 5", "Chapter 9"])
        XCTAssertEqual(timeline[2].stretches.map { ($0.end * 100).rounded() }, [24], "The rest of chapter 3 has no record")
        // Kyoto: two books, four visits, 12–15 November.
        let kyoto = journal.areas().filter { $0.area.label?.city == "Kyoto" }
        XCTAssertEqual(kyoto.map(\.id), ["fixture-kyoto-hotel", "fixture-kyoto-cafe"])
        XCTAssertEqual(kyoto.distinctEditions.count, 2)
        XCTAssertEqual(kyoto.map(\.visitCount).reduce(0, +), 4)
        XCTAssertEqual(kyoto.map(\.firstDay).min(), day(12)); XCTAssertEqual(kyoto.map(\.lastDay).max(), day(15))
        XCTAssertEqual(kyoto.compactMap(\.area.personalName).sorted(), ["Café by the river", "Hotel"])
        let books = journal.books(at: kyoto.map(\.id))
        XCTAssertEqual(books.map(\.edition.title), ["Garden Notes", "Night Ferry"])
        XCTAssertEqual(books[0].visits.map(\.range.display), ["pp. 48–51", "pp. 60–72"])
        XCTAssertEqual(books[0].days, [day(13), day(15)])
        XCTAssertEqual(books[0].highlightCount, 1)
        XCTAssertEqual(books[0].visits.last?.label, "Train")
        XCTAssertEqual(books[1].visits.map(\.range.display), ["Chapter 4, 31–35%", "Chapter 4, 35–41%"])
        XCTAssertEqual(books[1].modes, [.read, .listened])
        XCTAssertEqual(books[1].highlightCount, 2)
        XCTAssertEqual(journal.areas().count, 4)
        XCTAssertEqual(journal.areas().first { $0.id == "fixture-home" }?.visitCount, 3)
        XCTAssertEqual(journal.search("garden").map(\.id), ["fixture-kyoto-hotel", "fixture-kyoto-cafe"])
        XCTAssertEqual(journal.search("train").map(\.id), ["fixture-kyoto-hotel"], "A visit with no place is found at no place")
        XCTAssertEqual(journal.years, [2026])
        XCTAssertTrue(journal.hiddenAreas.isEmpty)
        // Garden Notes is a real 80-page PDF whose highlight is the start of page 49.
        let document = try XCTUnwrap(PDFDocument(url: disk.fileURL(garden)))
        XCTAssertEqual(document.pageCount, 80)
        XCTAssertEqual(journal.edition(garden.fingerprint)?.pageCount, 80)
        let highlight = try XCTUnwrap(garden.annotations.first)
        XCTAssertTrue(highlight.valid)
        XCTAssertEqual(highlight.locator, "pdf:48")
        let page = try XCTUnwrap(document.page(at: 48)?.string)
        XCTAssertTrue(page.hasPrefix(highlight.text), "Page 49 starts: \(page.prefix(80))")
        XCTAssertEqual(garden.locator, "pdf:71")
        // Seeding again changes nothing.
        let before = journal.contents
        UITestPlacesFixture.seed(journal, books: [ferry, garden])
        XCTAssertEqual(journal.contents, before)
    }
}
