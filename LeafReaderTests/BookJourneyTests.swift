import XCTest
@testable import LeafReader

/// Book journey, part 1: the visible visits of one book as frames, tiles, a card summary and
/// city candidates, built from the Where I read journal. The data rows of the write-up's
/// "Checks before shipping", on the made-up books of `UITestJourneyFixture`.
@MainActor final class BookJourneyTests: XCTestCase {
    private let ferry = "fixture-ferry"

    private func emptyLibrary() throws -> LibraryStore {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("BookJourneyTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return LibraryStore(root: root, seedSamples: false)
    }
    /// The fixture's journal, every book known by a made-up fingerprint and none in the library.
    private func fixture() -> ReadingPlaceJournal {
        let journal = ReadingPlaceJournal()
        var prints = [UITestJourneyFixture.nightFerry: ferry]
        for book in UITestJourneyFixture.others { prints[book.title] = "fixture-" + book.title }
        UITestJourneyFixture.seed(journal, fingerprints: prints)
        return journal
    }
    private func journey(_ edition: String, _ journal: ReadingPlaceJournal, library: LibraryStore? = nil) throws -> BookJourney {
        try XCTUnwrap(BookJourney.load(edition: edition, journal: journal, library: library ?? emptyLibrary()))
    }
    private func day(_ month: Int, _ day: Int) -> LocalDay { LocalDay(year: 2026, month: month, day: day) }

    /// A journal for one made-up book: `visits` are (day, from, to, mode, area), recorded in order.
    private func journal(_ edition: PlaceEdition, areas: [ReadingArea] = [],
                         visits: [(LocalDay, Double, Double, PlaceVisit.Mode, String?)]) -> ReadingPlaceJournal {
        let journal = ReadingPlaceJournal()
        for area in areas { journal.save(area) }
        journal.save(edition)
        let outline = edition.chapters.sorted { $0.start < $1.start }
        func chapter(_ fraction: Double) -> PlaceChapter? { outline.last { $0.start <= fraction + 0.000_001 } }
        for (day, from, to, mode, area) in visits {
            var range = VisitRange(start: "a", end: "b", startFraction: from, endFraction: to, chapterID: chapter(from)?.id ?? "",
                                   endChapterID: chapter(max(from, to - 0.000_01))?.id ?? "", chapter: chapter(from)?.label ?? "")
            if edition.format == .pdf, let count = edition.pageCount {
                let first = Int((from * Double(count - 1)).rounded()) + 1, last = Int((to * Double(count - 1)).rounded()) + 1
                range = VisitRange(start: PDFLocator.page(first - 1), end: PDFLocator.page(last - 1), startFraction: from, endFraction: to,
                                   chapterID: PDFLocator.page(first - 1), endChapterID: PDFLocator.page(last - 1), chapter: "Page \(first)", pages: first...last)
            }
            journal.record(PlaceVisit(edition: edition.fingerprint, day: day, mode: mode, range: range, areaID: area))
        }
        return journal
    }
    private func chapters(_ names: [String]) -> [PlaceChapter] {
        names.enumerated().map { PlaceChapter(id: String($0), label: $1, start: Double($0) / Double(names.count)) }
    }
    private func area(_ id: String, city: String?, region: String? = nil, neighbourhood: String? = nil, name: String? = nil, hidden: Bool = false,
                      latitude: Double = 35, longitude: Double = 135) -> ReadingArea {
        ReadingArea(id: id, latitude: latitude, longitude: longitude, radius: 1000, precision: .neighbourhood,
                    label: AreaLabel(neighbourhood: neighbourhood, city: city, region: region ?? city, country: "Japan", countryCode: "JP"),
                    personalName: name, isHidden: hidden)
    }

    // MARK: Night Ferry

    /// Mocks 02–05: five visits in 15 s, the two Kyoto areas on one pin, visit 3 striped with no
    /// pin, chapter 4 ending solid with 2×, Chapter 1 blank and 6–8 blank.
    func testNightFerryPlaysFiveVisitsInFifteenSecondsAsThePageShowsThem() throws {
        let journal = fixture(), journey = try journey(ferry, journal)
        XCTAssertEqual(journey.pacing, .perVisit)
        XCTAssertEqual(journey.frames.map(\.steps), [0...0, 1...1, 2...2, 3...3, 4...4])
        XCTAssertEqual(journey.totalDuration, 15)
        XCTAssertEqual(journey.title, "Night Ferry"); XCTAssertEqual(journey.author, "Aiko Maren")
        XCTAssertNil(journey.bookID, "Not in this library: the stored title and outline, no cover")

        let page = try XCTUnwrap(BookPlaces.load(edition: ferry, journal: journal, library: emptyLibrary()))
        XCTAssertEqual(journey.steps.map(\.id), page.orderedVisits.map(\.id), "The page's order")
        XCTAssertEqual(journey.pins.map(\.id), page.places.map(\.id), "The map fits every visible pin")
        XCTAssertTrue(journey.hasPlaces)
        let kyoto = try XCTUnwrap(journey.pins.first { $0.areaIDs.contains(UITestJourneyFixture.kyotoCafe) })
        XCTAssertEqual(kyoto.areaIDs.sorted(), [UITestJourneyFixture.kyotoCafe, UITestJourneyFixture.kyotoHotel].sorted())
        XCTAssertEqual(journey.pins.count, 2)

        let s = journey.steps
        XCTAssertEqual(s.map(\.day), [day(11, 10), day(11, 12), day(11, 15), day(11, 20), day(11, 28)])
        XCTAssertEqual(s.map(\.mode), [.read, .read, .listened, .read, .read])
        XCTAssertEqual(s.map(\.placeTitle), ["Tokyo", "Café by the river", nil, "Hotel", "Tokyo"])
        XCTAssertEqual(s.map(\.placeLocation), ["Japan", "Kyoto · Japan", nil, "Kyoto · Japan", "Japan"])
        XCTAssertEqual(s.map(\.rangeName), ["Chapter 2 – Chapter 3", "Chapter 4", "Chapter 4", "Chapter 5", "Chapter 9"])
        XCTAssertEqual(s.map(\.percent), ["10–24%", "31–35%", "36–44%", "45–52%", "60–64%"])
        XCTAssertEqual(s.map(\.pinID), [s[0].pinID, kyoto.id, nil, kyoto.id, s[0].pinID])
        XCTAssertEqual(s.map(\.mark), [nil, nil, nil, nil, .lastRecorded])
        XCTAssertEqual(journey.frames.map(\.pinIDs), [[s[0].pinID!], [kyoto.id], [], [kyoto.id], [s[0].pinID!]])

        // 02: Chapters 2–3 filled and outlined, 4, 5 and 9 waiting, 1 and 6–8 blank.
        let start = journey.frames[0].tiles
        XCTAssertEqual(start[1].state, .mapped); XCTAssertTrue(start[1].isActive); XCTAssertTrue(start[2].isActive)
        XCTAssertEqual(start[0].state, .noRecord); XCTAssertFalse(start[0].isUpcoming)
        XCTAssertEqual(start[3].laterSteps, [1, 2]); XCTAssertTrue(start[3].isUpcoming)
        XCTAssertEqual(start[4].laterSteps, [3]); XCTAssertEqual(start[8].laterSteps, [4])
        XCTAssertTrue((5...7).allSatisfy { !start[$0].isUpcoming && start[$0].state == .noRecord })
        // 04: listening with no place: chapter 4's stripes win while it plays, with 2×.
        let listening = journey.frames[2].tiles[3]
        XCTAssertEqual(listening.state, .noPlace); XCTAssertEqual(listening.badge, "2×"); XCTAssertTrue(listening.isActive)
        // Afterwards the page's rule returns: the café made it solid.
        XCTAssertEqual(journey.frames[3].tiles[3].state, .mapped); XCTAssertFalse(journey.frames[3].tiles[3].isActive)
        XCTAssertEqual(journey.finalTiles[3].state, .mapped); XCTAssertEqual(journey.finalTiles[3].badge, "2×")
        // Over, the row is the page's row.
        XCTAssertEqual(journey.finalTiles.map(\.state), page.timeline.map(\.state))
        XCTAssertEqual(journey.finalTiles.map(\.visitsSoFar), page.timeline.map(\.visits))
        XCTAssertTrue(journey.finalTiles.allSatisfy { !$0.isActive && $0.laterSteps.isEmpty })
        XCTAssertFalse(journey.cells.contains { $0.isCurrent }, "▲ you are here is only on the page")
    }

    /// Stepping back rebuilds the earlier state exactly: a step's tiles depend on it alone.
    func testSteppingBackRebuildsTheEarlierRowExactly() throws {
        let journal = fixture(), journey = try journey(ferry, journal)
        XCTAssertEqual(journey.steps[1].tiles[3].state, .mapped, "Before the listening, chapter 4 is the café's")
        XCTAssertEqual(journey.steps[1].tiles[3].visitsSoFar, 1)
        XCTAssertNil(journey.steps[1].tiles[3].badge)
        XCTAssertEqual(journey.steps.map(\.tiles), journey.frames.map(\.tiles), "One frame per visit: the same rows")
        let again = try self.journey(ferry, journal)
        for index in journey.steps.indices.reversed() { XCTAssertEqual(again.steps[index].tiles, journey.steps[index].tiles) }
        XCTAssertEqual(again, journey)
        XCTAssertEqual(again.fingerprint, journey.fingerprint)
    }

    /// Hide the café, then the hotel: four days and two pins, then three days and Tokyo only.
    /// A hidden visit is gone, never relabelled as one with no place, and the Kyoto pin is
    /// rebuilt from the area left.
    func testHidingTheCafeThenTheHotelLeavesNoStalePinDayOrCity() throws {
        let journal = fixture(), library = try emptyLibrary()
        let before = try journey(ferry, journal, library: library)
        let cafeVisit = before.steps[1].id
        XCTAssertEqual(before.cityCandidates.map(\.name), ["Kyoto", "Tokyo"])

        journal.setHidden(true, area: UITestJourneyFixture.kyotoCafe)
        XCTAssertFalse(before.isCurrent(journal: journal, library: library), "A hide makes what was built stale at once")
        let one = try journey(ferry, journal, library: library)
        XCTAssertEqual(one.steps.count, 4); XCTAssertEqual(one.card.days, 4)
        XCTAssertFalse(one.steps.contains { $0.id == cafeVisit }, "Never relabelled as no place")
        XCTAssertEqual(one.steps.filter { !$0.isPlaced }.count, 1, "The unplaced listening stays")
        XCTAssertEqual(one.pins.count, 2)
        let hotel = try XCTUnwrap(one.pins.first { $0.areaIDs == [UITestJourneyFixture.kyotoHotel] }, "The pin is rebuilt from the other area")
        XCTAssertEqual(hotel.latitude, 34.987, accuracy: 0.000_1)
        XCTAssertEqual(one.steps.first { $0.placeTitle == "Hotel" }?.pinID, hotel.id)
        XCTAssertEqual(one.cityCandidates.map(\.name), ["Kyoto", "Tokyo"])
        XCTAssertEqual(one.totalDuration, 12)

        journal.setHidden(true, area: UITestJourneyFixture.kyotoHotel)
        let two = try journey(ferry, journal, library: library)
        XCTAssertEqual(two.steps.count, 3); XCTAssertEqual(two.card.days, 3)
        XCTAssertEqual(two.pins.map(\.title), ["Tokyo"])
        XCTAssertEqual(two.cityCandidates.map(\.name), ["Tokyo"])
        XCTAssertEqual(two.steps.map(\.placeTitle), ["Tokyo", nil, "Tokyo"])
        XCTAssertEqual(two.totalDuration, 9, "One pin: three visits in nine seconds")
        XCTAssertFalse(two.frames.contains { !$0.pinIDs.allSatisfy { $0 == two.pins[0].id } })

        // Revealing both again gives back exactly the first journey.
        journal.setHidden(false, area: UITestJourneyFixture.kyotoCafe)
        journal.setHidden(false, area: UITestJourneyFixture.kyotoHotel)
        XCTAssertTrue(before.isCurrent(journal: journal, library: library))
    }

    /// Deleting a visit and renaming a place each change the fingerprint, so parts 2 and 3
    /// drop stale frames and images.
    func testDeleteAndRenameChangeTheFingerprint() throws {
        let journal = fixture(), library = try emptyLibrary()
        let first = try journey(ferry, journal, library: library)
        journal.setPersonalName("Riverside café", area: UITestJourneyFixture.kyotoCafe)
        let renamed = try journey(ferry, journal, library: library)
        XCTAssertNotEqual(renamed.fingerprint, first.fingerprint)
        XCTAssertEqual(renamed.steps[1].placeTitle, "Riverside café")
        journal.setLabel("Train to Osaka", visit: try XCTUnwrap(UUID(uuidString: renamed.steps[2].id)))
        let labelled = try journey(ferry, journal, library: library)
        XCTAssertNotEqual(labelled.fingerprint, renamed.fingerprint)
        XCTAssertEqual(labelled.steps[2].visitLabel, "Train to Osaka"); XCTAssertNil(labelled.steps[2].placeTitle)
        journal.delete(visit: try XCTUnwrap(UUID(uuidString: labelled.steps[4].id)))
        let deleted = try journey(ferry, journal, library: library)
        XCTAssertEqual(deleted.steps.count, 4)
        XCTAssertEqual(deleted.steps.last?.mark, .lastRecorded, "The new last visit")
        XCTAssertNotEqual(deleted.fingerprint, labelled.fingerprint)
    }

    /// A journal that cannot be read shows nothing and guesses nothing; a book with no visible
    /// visit offers neither action.
    func testAnUnreadableJournalOrNoVisibleVisitGivesNoJourney() throws {
        let library = try emptyLibrary()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("BookJourneyJournal-" + UUID().uuidString)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.appendingPathComponent("journal.json").path)
            try? FileManager.default.removeItem(at: directory)
        }
        let written = ReadingPlaceJournal(directory: directory)
        UITestJourneyFixture.seed(written, fingerprints: [UITestJourneyFixture.nightFerry: ferry])
        XCTAssertNotNil(BookJourney.load(edition: ferry, journal: ReadingPlaceJournal(directory: directory), library: library))
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: directory.appendingPathComponent("journal.json").path)
        let locked = ReadingPlaceJournal(directory: directory)
        XCTAssertFalse(locked.isAvailable)
        XCTAssertNil(BookJourney.load(edition: ferry, journal: locked, library: library))

        let journal = fixture()
        for area in [UITestJourneyFixture.home] { journal.setHidden(true, area: area) }
        XCTAssertNil(BookJourney.load(edition: "fixture-" + UITestJourneyFixture.window, journal: journal, library: library),
                     "Every visit hidden: no Play journey, no Share card")
        XCTAssertNil(BookJourney.load(edition: "no-such-book", journal: journal, library: library))
    }

    /// A visit whose area the journal cannot find shows on the page with no place. The journey
    /// leaves it out instead: it may be a hidden place's.
    func testAVisitWhoseAreaIsMissingIsLeftOutNotShownUnplaced() throws {
        let edition = PlaceEdition(fingerprint: "ghost-book", title: "Ghost", author: "", format: .epub, chapters: chapters(["One", "Two"]))
        let journal = journal(edition, areas: [area("kept", city: "Nara")],
                              visits: [(day(12, 1), 0.1, 0.2, .read, "kept"), (day(12, 2), 0.6, 0.7, .read, "ghost-area")])
        let page = try XCTUnwrap(BookPlaces.load(edition: "ghost-book", journal: journal, library: emptyLibrary()))
        XCTAssertEqual(page.visits.count, 2)
        let journey = try journey("ghost-book", journal)
        XCTAssertEqual(journey.steps.count, 1)
        XCTAssertNil(journey.author, "A missing author works")
        XCTAssertEqual(journey.card.cells.map(\.mark), [.read, .noRecord])
        XCTAssertEqual(journey.pacing, .still)
    }

    // MARK: Pacing

    func testPacingRules() {
        func sizes(_ visits: Int, _ pins: Int) -> [Int] { BookJourney.pace(visits: visits, pins: pins).1.map(\.count) }
        func seconds(_ visits: Int, _ pins: Int) -> Double {
            let (_, frames, each) = BookJourney.pace(visits: visits, pins: pins)
            return Double(frames.count) * each
        }
        XCTAssertEqual(BookJourney.pace(visits: 1, pins: 3).0, .still); XCTAssertEqual(seconds(1, 3), 0)
        XCTAssertEqual(BookJourney.pace(visits: 0, pins: 0).1, [])
        // Two or more pins: up to eight visits one frame each, 3 s.
        XCTAssertEqual(sizes(8, 2), Array(repeating: 1, count: 8)); XCTAssertEqual(seconds(8, 2), 24)
        XCTAssertEqual(sizes(2, 2), [1, 1]); XCTAssertEqual(seconds(2, 2), 6)
        XCTAssertEqual(sizes(9, 2), [1, 2, 1, 1, 1, 1, 1, 1])
        XCTAssertEqual(sizes(100, 2), [1, 17, 17, 16, 16, 16, 16, 1]); XCTAssertEqual(seconds(100, 2), 24)
        XCTAssertEqual(sizes(20, 5), [1, 3, 3, 3, 3, 3, 3, 1], "Mock 17: visits 2–4 of 20 are frame 2 of 8")
        // None or one pin: up to five visits one frame each, at most 10 s in all.
        XCTAssertEqual(seconds(3, 1), 9); XCTAssertEqual(seconds(3, 0), 9)
        XCTAssertEqual(sizes(5, 1), [1, 1, 1, 1, 1]); XCTAssertEqual(seconds(5, 1), 10)
        XCTAssertEqual(sizes(6, 1), [1, 2, 1, 1, 1]); XCTAssertEqual(seconds(6, 0), 10)
        XCTAssertEqual(sizes(8, 1), [1, 2, 2, 2, 1], "Six to eight visits with one pin follow the few-places rule")
        XCTAssertEqual(sizes(100, 1), [1, 33, 33, 32, 1]); XCTAssertEqual(seconds(100, 1), 10, accuracy: 0.000_1)
        XCTAssertEqual(seconds(2, 0), 6)
        XCTAssertEqual(BookJourney.evenSplit(98, into: 6), [17, 17, 16, 16, 16, 16])
        XCTAssertEqual(BookJourney.evenSplit(2, into: 3), [1, 1])
    }

    /// 100 visits play as 1/17/17/16/16/16/16/1 in 24 s; every visit can still be reached one at
    /// a time, and a group lists three rows with "+ N more".
    func testAHundredVisitsGroupButEveryVisitCanBeReached() throws {
        let journey = try journey("fixture-" + UITestJourneyFixture.hundred, fixture())
        XCTAssertEqual(journey.steps.count, 100)
        XCTAssertEqual(journey.pacing, .grouped)
        XCTAssertEqual(journey.frames.map(\.steps.count), [1, 17, 17, 16, 16, 16, 16, 1])
        XCTAssertEqual(journey.totalDuration, 24)
        XCTAssertEqual(journey.steps.map(\.index), Array(0..<100))
        XCTAssertEqual((0..<100).compactMap(journey.frameIndex(ofStep:)).count, 100)
        let group = journey.frames[1]
        XCTAssertTrue(group.isGroup); XCTAssertEqual(group.firstStep, 1, "Pausing opens its first visit")
        let rows = journey.rows(of: group)
        XCTAssertEqual(rows.shown.map(\.index), [1, 2]); XCTAssertEqual(rows.more, 15)
        XCTAssertEqual(group.modes, [.read, .listened])
        XCTAssertEqual(Set(group.pinIDs), Set(journey.pins.map(\.id)))
        XCTAssertEqual(journey.frames.last?.mark, .finishedHere, "The last visit reached the end")
        XCTAssertEqual(journey.steps.last?.mark, .finishedHere)
        XCTAssertFalse(journey.steps.contains { $0.mark == .lastRecorded })
        XCTAssertEqual(journey.card.days, 67, "Two visits on one day count once")
        XCTAssertTrue(journey.card.isBySection)
        XCTAssertEqual(journey.card.cells.count, 24)
        XCTAssertEqual(journey.card.cells.map(\.units.count), BookJourney.evenSplit(30, into: 24))
        XCTAssertEqual(journey.card.ends, .chapters(first: 1, last: 30))
        // A group frame's row: its visits active, later ones waiting.
        let tiles = group.tiles
        XCTAssertTrue(tiles.contains { $0.isActive })
        XCTAssertTrue(tiles.contains { $0.isUpcoming })
        let three = BookJourney.pace(visits: 3, pins: 2)
        XCTAssertEqual(three.1.count, 3)
    }

    // MARK: One place, no place

    /// Mock 07: 窗边的树, an area the reader named 家, three visits in nine seconds. The pin
    /// keeps the reader's name; the card may offer the town, never 家.
    func testOneNamedPlacePlaysInNineSeconds() throws {
        let journey = try journey("fixture-" + UITestJourneyFixture.window, fixture())
        XCTAssertEqual(journey.pins.map(\.title), ["家"])
        XCTAssertEqual(journey.totalDuration, 9)
        XCTAssertEqual(journey.steps.map(\.placeTitle), ["家", "家", "家"])
        XCTAssertTrue(journey.steps.allSatisfy { $0.placeLocation?.hasPrefix("博塞尔 · ") == true }, "\(journey.steps.map(\.placeLocation))")
        XCTAssertEqual(journey.steps[1].rangeName, "第3章"); XCTAssertEqual(journey.steps[1].percent, "38–49%")
        XCTAssertEqual(journey.cityCandidates.map(\.name), ["博塞尔"])
        XCTAssertEqual(journey.card.ends, .chapters(first: 1, last: 6))
        XCTAssertEqual(journey.card.cells.map(\.mark), [.read, .read, .read, .listened, .noRecord, .noRecord])
    }

    /// A book with only unplaced visits needs no map at all.
    func testOnlyUnplacedVisitsNeedNoMap() throws {
        let journey = try journey("fixture-" + UITestJourneyFixture.lantern, fixture())
        XCTAssertFalse(journey.hasPlaces); XCTAssertTrue(journey.pins.isEmpty)
        XCTAssertTrue(journey.steps.allSatisfy { $0.pinID == nil && $0.placeTitle == nil && $0.placeLocation == nil })
        XCTAssertTrue(journey.frames.allSatisfy(\.pinIDs.isEmpty))
        XCTAssertEqual(journey.totalDuration, 9)
        XCTAssertEqual(journey.finalTiles.map(\.state).prefix(4), [.noPlace, .noPlace, .noPlace, .noPlace])
        XCTAssertTrue(journey.cityCandidates.isEmpty)
        XCTAssertEqual(journey.card.days, 3)
    }

    // MARK: The card

    /// Night Ferry's row: chapters 2, 3, 5 and 9 read, 4 both, the rest no record; Ch. 1 to Ch. 12.
    func testTheCardRowMarksModesOnly() throws {
        let card = try journey(ferry, fixture()).card
        XCTAssertEqual(card.title, "Night Ferry"); XCTAssertEqual(card.author, "Aiko Maren")
        XCTAssertEqual(card.days, 5)
        XCTAssertEqual(card.cells.map(\.mark), [.noRecord, .read, .read, .both, .read, .noRecord, .noRecord, .noRecord, .read,
                                                .noRecord, .noRecord, .noRecord])
        XCTAssertFalse(card.isBySection)
        XCTAssertEqual(card.ends, .chapters(first: 1, last: 12))
    }

    /// The invariant: turning mapped visits into ones with no place leaves a city-free card identical.
    func testTurningAMappedVisitIntoAnUnplacedOneLeavesTheCardIdentical() throws {
        let journal = fixture(), library = try emptyLibrary()
        let before = try journey(ferry, journal, library: library)
        for visit in journal.visits(for: ferry) where visit.areaID == UITestJourneyFixture.tokyo {
            var unplaced = visit
            unplaced.areaID = nil
            journal.record(unplaced)
        }
        let after = try journey(ferry, journal, library: library)
        XCTAssertEqual(after.steps.filter(\.isPlaced).count, 2)
        XCTAssertNotEqual(after.fingerprint, before.fingerprint)
        XCTAssertEqual(after.card, before.card)
        XCTAssertEqual(after.cityCandidates.map(\.name), ["Kyoto"], "Cities are kept apart from the card")
    }

    /// Named Chinese chapters read Start and End on the card; the caption keeps them in full.
    func testNamedChineseChaptersReadStartAndEndAndCaptionsKeepFullNames() throws {
        let river = try journey("fixture-" + UITestJourneyFixture.river, fixture())
        XCTAssertEqual(river.card.ends, .startEnd)
        XCTAssertEqual(river.steps.map(\.rangeName), ["晨雾", "灯塔"])
        XCTAssertEqual(river.card.cells.map(\.mark), [.read, .noRecord, .noRecord, .listened, .noRecord])
        XCTAssertEqual(river.cityCandidates.map(\.name), ["京都"])

        let names = ["老槐树", "去看海", "雨后", "旧照片", "花落了"]
        let edition = PlaceEdition(fingerprint: "south", title: "城南", author: "", format: .epub, chapters: chapters(names))
        let south = try journey("south", journal(edition, visits: [(day(12, 1), 0.1, 0.3, .read, nil)]))
        XCTAssertEqual(south.steps[0].rangeName, "老槐树 – 去看海", "A Chinese book on an English phone keeps the full names")
        XCTAssertEqual(south.card.ends, .startEnd)
    }

    func testExplicitChapterNumbers() {
        let numbered = ["Chapter 12": 12, "CHAPTER 3: The Kid": 3, "Ch. 7": 7, "chap. 2": 2, "Chapter12": 12, "12. Title": 12, "1": 1,
                        "第12章": 12, "第十二章": 12, "第三回": 3, "第二十章 归来": 20, "第一百零五节": 105, "第 4 章": 4]
        for (label, number) in numbered { XCTAssertEqual(BookJourney.explicitChapterNumber(label), number, label) }
        for label in ["Prologue", "Chapter Seven", "Chapter IV", "老槐树", "Part One", "Whole book", "", "Cover", "1st Light", "Chapters"] {
            XCTAssertNil(BookJourney.explicitChapterNumber(label), label)
        }
    }

    // MARK: Edge cases

    /// Same day twice, the date line, a skipped chapter and a reread: days count once, the order
    /// and the gaps are the page's.
    func testSameDayDateLineSkippedChapterAndReread() throws {
        let edition = PlaceEdition(fingerprint: "trip", title: "Trip", author: "A. Writer", format: .epub,
                                   chapters: chapters(["Chapter 1", "Chapter 2", "Chapter 3", "Chapter 4"]))
        // Read in Tokyo on the 11th, flown east over the date line and read again on the 10th
        // in Seattle, then listened that same day with no place; chapter 2 skipped; chapter 3 reread.
        let journal = journal(edition, areas: [area("tokyo", city: "Tokyo"), area("seattle", city: "Seattle", region: "Washington", latitude: 47.6, longitude: -122.3)],
                              visits: [(day(11, 11), 0.05, 0.2, .read, "tokyo"), (day(11, 10), 0.55, 0.6, .read, "seattle"),
                                       (day(11, 10), 0.62, 0.7, .listened, nil), (day(11, 12), 0.52, 0.58, .read, "tokyo")])
        let page = try XCTUnwrap(BookPlaces.load(edition: "trip", journal: journal, library: emptyLibrary()))
        let journey = try journey("trip", journal)
        XCTAssertEqual(journey.steps.map(\.id), page.orderedVisits.map(\.id))
        XCTAssertEqual(journey.steps.map(\.day), [day(11, 10), day(11, 10), day(11, 11), day(11, 12)])
        XCTAssertEqual(journey.card.days, 3)
        XCTAssertEqual(journey.finalTiles[1].state, .noRecord, "The skipped chapter stays blank")
        XCTAssertTrue(journey.steps.allSatisfy { $0.tiles[1].state == .noRecord && !$0.tiles[1].isUpcoming })
        XCTAssertEqual(journey.finalTiles[2].badge, "3×", "Reread: the page's badge")
        XCTAssertEqual(journey.steps[1].tiles[2].state, .noPlace, "The listening's stripes while it plays")
        XCTAssertEqual(journey.steps[2].tiles[2].state, .mapped, "Then the page's rule")
        XCTAssertEqual(journey.card.cells.map(\.mark), [.read, .noRecord, .both, .noRecord])
        XCTAssertEqual(journey.card.ends, .chapters(first: 1, last: 4))
    }

    /// Finished set by hand earns no Finished here: the last frame says Last recorded.
    func testAManualFinishedDoesNotEarnFinishedHere() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("BookJourneyLibrary-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        var book = Book(id: UUID(), title: "Done by Hand", author: "", fileName: "book.epub", format: .epub, fingerprint: "done")
        book.progress = 1; book.finishedAt = Date(); book.finishedUpdatedAt = Date()
        try LibraryDisk(root: root).save([book])
        let library = LibraryStore(root: root, seedSamples: false)
        let edition = PlaceEdition(fingerprint: "done", title: "Stored title", author: "", format: .epub, chapters: chapters(["Chapter 1", "Chapter 2"]))
        let journal = journal(edition, visits: [(day(12, 1), 0.1, 0.4, .read, nil), (day(12, 2), 0.6, 0.9, .read, nil)])
        let journey = try journey("done", journal, library: library)
        XCTAssertEqual(journey.bookID, book.id, "In the library: its cover can show")
        XCTAssertEqual(journey.title, "Done by Hand", "The library's title, as the page header")
        XCTAssertEqual(journey.steps.map(\.mark), [nil, .lastRecorded])
        XCTAssertEqual(journey.frames.last?.mark, .lastRecorded)
    }

    /// A Finished here on an earlier visit (a reread after it) marks that visit only.
    func testFinishedHereMarksOnlyTheVisitThatCarriesIt() throws {
        let edition = PlaceEdition(fingerprint: "again", title: "Again", author: "", format: .epub, chapters: chapters(["Chapter 1", "Chapter 2"]))
        let journal = journal(edition, visits: [(day(12, 1), 0.8, 1, .read, nil), (day(12, 3), 0.1, 0.2, .read, nil)])
        var first = try XCTUnwrap(journal.visits(for: "again").first)
        first.finishedHere = true
        journal.record(first)
        XCTAssertEqual(try journey("again", journal).steps.map(\.mark), [.finishedHere, .lastRecorded])
    }

    /// A memoir's front matter: the page's tiles and the book's own names; Start and End on the card.
    func testFrontMatterKeepsTheBooksNames() throws {
        let outline = UITestPlacesFixture.frontMatterOutline(chinese: false)
        let edition = PlaceEdition(fingerprint: "memoir", title: "Memoir", author: "", format: .epub, chapters: outline)
        let journey = try journey("memoir", journal(edition, visits: [(day(12, 13), 0.0565, 0.25, .read, nil)]))
        XCTAssertEqual(journey.cells.map(\.caption).prefix(8), ["Cover", "Title Page", "Copyright", "Dedication", "Epigraph", "Contents", "Ch. 1", "Ch. 2"])
        XCTAssertEqual(journey.steps[0].rangeName, "Chapter 1 – Chapter 2")
        XCTAssertEqual(journey.card.ends, .startEnd, "The row starts at the Cover, which carries no number")
        XCTAssertEqual(journey.card.cells.count, 12)
    }

    /// A TXT file without an outline has one tile, Whole book.
    func testATextFileWithoutAnOutlineIsOneWholeBookTile() throws {
        let edition = PlaceEdition(fingerprint: "notes", title: "Notes", author: "", format: .txt)
        let journey = try journey("notes", journal(edition, visits: [(day(12, 1), 0.1, 0.3, .read, nil), (day(12, 2), 0.3, 0.5, .listened, nil)]))
        XCTAssertEqual(journey.cells.map(\.title), ["Whole book"])
        XCTAssertEqual(journey.steps.map(\.rangeName), ["Whole book", "Whole book"])
        XCTAssertEqual(journey.steps.map(\.percent), ["10–30%", "30–50%"])
        XCTAssertEqual(journey.card.cells.map(\.mark), [.both])
        XCTAssertEqual(journey.card.ends, .startEnd)
    }

    /// PDF bands match the page: 40, 41 and 80 pages give bands 1, 3 and 4 pages wide; the card
    /// says p. 1 and p. N.
    func testPDFBandsMatchThePage() throws {
        for (pages, width, count) in [(40, 1, 40), (41, 3, 14), (80, 4, 20)] {
            let edition = PlaceEdition(fingerprint: "pdf\(pages)", title: "Garden", author: "", format: .pdf, pageCount: pages)
            let journal = journal(edition, areas: [area("cafe", city: "Kyoto", name: "Café")],
                                  visits: [(day(11, 13), 0.6, 0.65, .read, "cafe")])
            let journey = try journey("pdf\(pages)", journal)
            let page = try XCTUnwrap(BookPlaces.load(edition: "pdf\(pages)", journal: journal, library: emptyLibrary()))
            XCTAssertEqual(journey.cells.count, count, "\(pages) pages")
            XCTAssertEqual(journey.cells.first?.units.count, width, "\(pages) pages")
            XCTAssertEqual(journey.cells.map(\.units), page.timeline.map(\.units))
            XCTAssertTrue(journey.isPDF)
            XCTAssertNil(journey.steps[0].percent)
            XCTAssertTrue(journey.steps[0].rangeName.hasPrefix("pp. "), journey.steps[0].rangeName)
            XCTAssertEqual(journey.card.ends, .pages(first: 1, last: pages))
            XCTAssertEqual(journey.card.cells.count, min(pages, BookJourney.Rules.cardCellLimit))
            XCTAssertEqual(journey.card.isBySection, pages > BookJourney.Rules.cardCellLimit)
            XCTAssertEqual(journey.card.cells.map(\.units.count).reduce(0, +), pages)
        }
    }

    // MARK: Cities

    func testCityCandidatesComeOnlyFromOfflineCityNames() {
        let areas = [
            area("cafe", city: "Kyoto", name: "Café by the river"), area("hotel", city: "Kyoto", name: "Hotel"),
            area("tokyo", city: "Tokyo", neighbourhood: "Shibuya"),
            area("home", city: "博塞尔", region: "Washington", name: "家"),
            area("hill", city: nil, region: "Washington", neighbourhood: "Capitol Hill"),
            area("region", city: nil, region: "Hokkaido"),
            area("hidden", city: "Osaka", hidden: true),
            area("springfield-il", city: "Springfield", region: "Illinois"), area("springfield-ma", city: "Springfield", region: "Massachusetts"),
            area("paris", city: "Paris", region: "Ile-de-France"), area("paris-shout", city: "PARIS", region: "Texas")
        ]
        let candidates = BookJourney.cityCandidates(areas: areas)
        XCTAssertEqual(Set(candidates.map(\.name)), ["Kyoto", "Tokyo", "博塞尔"])
        XCTAssertEqual(candidates.map(\.name), candidates.map(\.name).sorted { $0.localizedStandardCompare($1) == .orderedAscending })
        XCTAssertEqual(candidates.first { $0.name == "Kyoto" }?.id, areas[0].cityKey, "One Kyoto, by the map's city key")
        for word in ["Café by the river", "Hotel", "家", "Shibuya", "Capitol Hill", "Washington", "Hokkaido", "Japan", "Osaka", "Springfield"] {
            XCTAssertFalse(candidates.contains { $0.name == word }, word)
        }
    }

    func testAtMostTwoCitiesCanBeChosenAndNoneAtFirst() {
        let candidates = BookJourney.cityCandidates(areas: [area("a", city: "Kyoto"), area("b", city: "Tokyo"), area("c", city: "Nara")])
        var choice = BookJourney.CityChoice()
        XCTAssertTrue(choice.chosen.isEmpty)
        let ids = candidates.map(\.id)
        XCTAssertTrue(choice.toggle(ids[0], among: candidates)); XCTAssertTrue(choice.toggle(ids[1], among: candidates))
        XCTAssertFalse(choice.canChoose(ids[2]))
        XCTAssertFalse(choice.toggle(ids[2], among: candidates), "A third is refused")
        XCTAssertFalse(choice.toggle("Home|x|y", among: candidates), "Only an offered city")
        XCTAssertEqual(choice.names(among: candidates), [candidates[0].name, candidates[1].name])
        XCTAssertTrue(choice.toggle(ids[0], among: candidates))
        XCTAssertTrue(choice.toggle(ids[2], among: candidates))
        XCTAssertEqual(choice.chosen, [ids[1], ids[2]])
        XCTAssertEqual(choice.names(among: Array(candidates.prefix(2))), [candidates[1].name], "A city no longer offered drops out")
    }
}
