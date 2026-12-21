import XCTest
@testable import LeafReader

/// Book journey, part 2: the player's timer, manual mode, pausing, the still map, and what a
/// hide, delete or restore during play does. Timers never run here: each test fires them.
@MainActor final class BookJourneyPlayerTests: XCTestCase {
    private let ferry = "fixture-ferry"

    /// Records every wait the player asks for. A wait in `instant` returns at once; any other
    /// waits until cancelled, so the test decides when a frame's time is up.
    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var asked: [TimeInterval] = []
        let instant: Set<TimeInterval>
        init(instant: Set<TimeInterval> = []) { self.instant = instant }
        var waits: [TimeInterval] { lock.withLock { asked } }
        var sleep: @Sendable (TimeInterval) async throws -> Void {
            { [self] seconds in
                lock.withLock { asked.append(seconds) }
                if instant.contains(seconds) { return }
                try await Task.sleep(for: .seconds(3600))
            }
        }
    }

    private func emptyLibrary() throws -> LibraryStore {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("BookJourneyPlayerTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return LibraryStore(root: root, seedSamples: false)
    }
    private func fixture() -> ReadingPlaceJournal {
        let journal = ReadingPlaceJournal()
        var prints = [UITestJourneyFixture.nightFerry: ferry]
        for book in UITestJourneyFixture.others { prints[book.title] = "fixture-" + book.title }
        UITestJourneyFixture.seed(journal, fingerprints: prints)
        return journal
    }
    private func player(_ edition: String, _ journal: ReadingPlaceJournal, manual: Bool = false,
                        clock: Clock = Clock()) throws -> BookJourneyPlayer {
        let journey = try XCTUnwrap(BookJourney.load(edition: edition, journal: journal, library: emptyLibrary()))
        return BookJourneyPlayer(journey: journey, manual: manual, sleep: clock.sleep)
    }
    /// Lets the player's tasks run.
    private func settle() async { for _ in 0..<20 { await Task.yield() } }

    // MARK: Playing

    /// Replay Night Ferry twice: five frames of 3 s each, the run waits on the last one for
    /// Done, and Play starts it again from the first.
    func testNightFerryPlaysFiveFramesOfThreeSecondsTwice() async throws {
        let clock = Clock()
        let player = try player(ferry, fixture(), clock: clock)
        for _ in 0..<2 {
            if !player.isPlaying { player.start() }
            XCTAssertTrue(player.isPlaying)
            XCTAssertEqual(player.position, .frame(0))
            for index in 0..<5 {
                XCTAssertEqual(player.position, .frame(index))
                XCTAssertEqual(player.counter.index, index + 1); XCTAssertEqual(player.counter.count, 5)
                player.timerFired(frame: index)
            }
            XCTAssertFalse(player.isPlaying)
            XCTAssertTrue(player.reachedEnd)
            XCTAssertTrue(player.isAtEnd, "Done shows at the end")
            XCTAssertEqual(player.position, .frame(4), "No automatic close")
            player.play()
            XCTAssertFalse(player.reachedEnd)
        }
        await settle()
        let frameWaits = clock.waits.filter { $0 == BookJourney.Rules.secondsPerFrame }
        XCTAssertGreaterThanOrEqual(frameWaits.count, 10, "Every frame waits 3 s: \(clock.waits)")
        XCTAssertEqual(player.journey.totalDuration, 15)
        player.stop()
    }

    /// The listening visit lights no pin; the café and the hotel light the same Kyoto pin.
    func testLitPinsFollowTheVisit() throws {
        let player = try player(ferry, fixture())
        player.start()
        let pins = player.journey.pins
        let kyoto = try XCTUnwrap(pins.first { $0.areaIDs.contains(UITestJourneyFixture.kyotoCafe) }).id
        var lit: [Set<String>] = []
        for index in 0..<5 { lit.append(player.litPins); player.timerFired(frame: index) }
        XCTAssertEqual(lit[1], [kyoto]); XCTAssertEqual(lit[3], [kyoto])
        XCTAssertEqual(lit[2], [], "No place recorded lights no pin")
        XCTAssertNil(player.journey.steps[2].pinID)
        player.stop()
    }

    /// Pausing on a group opens its first visit; Next and Previous then step one visit at a
    /// time, and Play goes on from the group holding that visit.
    func testPausingOnAGroupOpensItsFirstVisit() throws {
        let player = try player("fixture-" + UITestJourneyFixture.hundred, fixture())
        player.start()
        player.timerFired(frame: 0)
        XCTAssertEqual(player.position, .frame(1))
        XCTAssertTrue(try XCTUnwrap(player.frame).isGroup)
        XCTAssertNil(player.step, "A group shows rows, not one visit")
        player.pause()
        XCTAssertEqual(player.position, .step(1))
        XCTAssertEqual(player.step?.index, 1)
        player.next(); player.next()
        XCTAssertEqual(player.position, .step(3))
        XCTAssertEqual(player.counter.count, 100, "Stepping counts visits")
        player.play()
        XCTAssertEqual(player.position, .frame(1), "Visit 4 is in the first middle group")
        XCTAssertTrue(player.isPlaying)
        player.stop()
    }

    /// Manual mode: starts on visit one, one visit per tap through all 100, no timer, no close.
    func testManualModeReachesEveryVisitWithNoTimer() async throws {
        let clock = Clock()
        let player = try player("fixture-" + UITestJourneyFixture.hundred, fixture(), manual: true, clock: clock)
        player.start()
        XCTAssertEqual(player.position, .step(0))
        XCTAssertFalse(player.isPlaying)
        player.play()
        XCTAssertFalse(player.isPlaying, "Play does nothing in manual mode")
        var seen: [Int] = []
        while true {
            seen.append(try XCTUnwrap(player.step).index)
            if player.isAtEnd { break }
            player.next()
        }
        XCTAssertEqual(seen, Array(0..<100))
        player.next()
        XCTAssertEqual(player.position, .step(99), "No automatic close or wrap")
        player.previous()
        XCTAssertEqual(player.position, .step(98))
        await settle()
        XCTAssertFalse(clock.waits.contains(BookJourney.Rules.secondsPerFrame), "No frame timer: \(clock.waits)")
        player.stop()
    }

    /// Turning on Reduce Motion or VoiceOver mid-play stops the timer for good.
    func testManualModeMidPlayStopsTheTimer() throws {
        let player = try player(ferry, fixture())
        player.start()
        player.timerFired(frame: 0)
        XCTAssertTrue(player.isPlaying)
        player.setManual(true)
        XCTAssertFalse(player.isPlaying)
        XCTAssertTrue(player.isManual)
        XCTAssertEqual(player.position, .step(1))
        player.timerFired(frame: 1)
        XCTAssertEqual(player.position, .step(1), "A late timer does nothing")
        player.setManual(false)
        XCTAssertTrue(player.isManual, "Turning the setting off again leaves it stepping")
        player.stop()
    }

    /// The privacy cover pauses the run.
    func testTheCoverPauses() throws {
        let player = try player(ferry, fixture())
        player.start()
        player.cover()
        XCTAssertFalse(player.isPlaying)
        XCTAssertEqual(player.position, .step(0))
        player.timerFired(frame: 0)
        XCTAssertEqual(player.position, .step(0))
        player.stop()
    }

    /// A single visit is a still with Done: no timer.
    func testASingleVisitIsAStill() throws {
        let edition = PlaceEdition(fingerprint: "one", title: "One Visit", author: "", format: .epub,
                                   chapters: [PlaceChapter(id: "0", label: "Chapter 1", start: 0)])
        let journal = ReadingPlaceJournal()
        journal.save(edition)
        journal.record(PlaceVisit(edition: "one", day: LocalDay(year: 2026, month: 12, day: 1), mode: .read,
                                  range: VisitRange(start: "a", end: "b", startFraction: 0, endFraction: 0.2, chapterID: "0", endChapterID: "0", chapter: "Chapter 1"),
                                  areaID: nil))
        let player = try player("one", journal)
        player.start()
        XCTAssertTrue(player.isStill)
        XCTAssertFalse(player.isPlaying)
        XCTAssertTrue(player.isAtEnd)
        player.play()
        XCTAssertFalse(player.isPlaying)
    }

    // MARK: The map

    /// The overview is fitted once to every visible pin and keeps those bounds across frames;
    /// the glides between cities (part 4, `BookJourneyMotionTests`) start and end from it.
    func testTheOverviewIsFittedOnce() throws {
        let player = try player(ferry, fixture())
        let fitted = try XCTUnwrap(player.overview)
        XCTAssertEqual(fitted, ReadingMapCamera.fit(player.journey.pins.map { BookJourneyMapPins.pin($0) }))
        XCTAssertEqual(player.camera, fitted, "The map opens on it")
        player.start()
        for index in 0..<5 { XCTAssertEqual(player.overview, fitted, "Frame \(index)"); player.timerFired(frame: index) }
        player.mapEvent(.created); player.mapEvent(.loaded)
        XCTAssertEqual(player.mapState, .ready)
        XCTAssertEqual(player.overview, fitted)
        player.stop()
    }

    /// A book whose visits have no place asks for no map at all.
    func testAPlaceFreeBookHasNoMap() throws {
        let player = try player("fixture-" + UITestJourneyFixture.lantern, fixture())
        XCTAssertEqual(player.mapState, .none)
        XCTAssertNil(player.camera)
        player.start()
        player.mapEvent(.failed); player.mapUnavailable()
        XCTAssertEqual(player.mapState, .none)
        XCTAssertEqual(player.mapsMade, 0)
        player.stop()
    }

    /// Not ready after 2 s, or failed: the panel for the rest of the run.
    func testTheMapGivesUpAfterTwoSecondsOrOnFailure() async throws {
        let slow = try player(ferry, fixture(), clock: Clock(instant: [BookJourneyMotion.mapPatience]))
        slow.start()
        await settle()
        XCTAssertEqual(slow.mapState, .unavailable)
        slow.mapEvent(.loaded)
        XCTAssertEqual(slow.mapState, .unavailable, "For the rest of the run")
        slow.stop()

        let failing = try player(ferry, fixture())
        failing.start()
        XCTAssertEqual(failing.mapState, .loading)
        failing.mapEvent(.failed)
        XCTAssertEqual(failing.mapState, .unavailable)
        failing.stop()

        let quick = try player(ferry, fixture(), clock: Clock(instant: [BookJourneyMotion.mapPatience]))
        quick.mapEvent(.loaded)
        quick.start()
        await settle()
        XCTAssertNotEqual(quick.mapState, .loading)
        quick.stop()
    }

    // MARK: Changes during play

    /// Hide the café, then the hotel, while playing: four visits and two pins, then three
    /// visits and Tokyo only. The listening stays, the run goes on from the next visit and
    /// the map is fitted again to the pins that are left.
    func testHidingTheCafeThenTheHotelDuringPlay() throws {
        let journal = fixture(), library = try emptyLibrary()
        let player = BookJourneyPlayer(journey: try XCTUnwrap(BookJourney.load(edition: ferry, journal: journal, library: library)),
                                       manual: false, sleep: Clock().sleep)
        player.start()
        player.timerFired(frame: 0)
        XCTAssertEqual(player.step?.placeTitle, "Café by the river")
        let before = player.camera
        XCTAssertTrue(journal.setHidden(true, area: UITestJourneyFixture.kyotoCafe))
        player.update(BookJourney.load(edition: ferry, journal: journal, library: library))
        XCTAssertEqual(player.journey.steps.count, 4)
        XCTAssertEqual(Set(player.journey.steps.map(\.day)).count, 4)
        XCTAssertEqual(player.journey.pins.count, 2)
        XCTAssertFalse(player.journey.steps.contains { $0.placeTitle == "Café by the river" })
        XCTAssertEqual(player.step?.mode, .listened, "On from the next visit: the listening")
        XCTAssertNil(player.step?.pinID)
        XCTAssertTrue(player.isPlaying)
        XCTAssertNotEqual(player.camera, before, "Fitted again to the pins left")

        XCTAssertTrue(journal.setHidden(true, area: UITestJourneyFixture.kyotoHotel))
        player.update(BookJourney.load(edition: ferry, journal: journal, library: library))
        XCTAssertEqual(player.journey.steps.count, 3)
        XCTAssertEqual(player.journey.pins.map(\.title), ["Tokyo"])
        XCTAssertEqual(player.journey.steps.filter { $0.pinID == nil }.count, 1, "The listening stays, unplaced")
        XCTAssertEqual(player.camera, ReadingMapCamera.fit(player.journey.pins.map { BookJourneyMapPins.pin($0) }))
        XCTAssertFalse(player.litPins.contains { id in !player.journey.pins.contains { $0.id == id } }, "No stale pin")

        // Restoring brings them back; deleting every visit closes the screen.
        XCTAssertTrue(journal.setHidden(false, area: UITestJourneyFixture.kyotoCafe))
        XCTAssertTrue(journal.setHidden(false, area: UITestJourneyFixture.kyotoHotel))
        player.update(BookJourney.load(edition: ferry, journal: journal, library: library))
        XCTAssertEqual(player.journey.steps.count, 5)
        XCTAssertTrue(journal.deleteHistory(edition: ferry))
        player.update(BookJourney.load(edition: ferry, journal: journal, library: library))
        XCTAssertTrue(player.isGone)
        XCTAssertFalse(player.isPlaying)
    }

    /// A rename changes the words at once and keeps the map where it was.
    func testARenameKeepsThePositionAndTheMap() throws {
        let journal = fixture(), library = try emptyLibrary()
        let player = BookJourneyPlayer(journey: try XCTUnwrap(BookJourney.load(edition: ferry, journal: journal, library: library)),
                                       manual: true, sleep: Clock().sleep)
        player.start()
        player.next()
        let camera = player.camera
        XCTAssertTrue(journal.setPersonalName("Riverside", area: UITestJourneyFixture.kyotoCafe))
        player.update(BookJourney.load(edition: ferry, journal: journal, library: library))
        XCTAssertEqual(player.position, .step(1))
        XCTAssertEqual(player.step?.placeTitle, "Riverside")
        XCTAssertEqual(player.camera, camera)
    }

    // MARK: Words

    /// VoiceOver reads one sentence per visit, in the write-up's words.
    func testVoiceOverReadsOneSentencePerVisit() throws {
        try XCTSkipUnless(OfflineMapLanguage.preferred.locale.language.languageCode?.identifier == "en", "English test host")
        let journey = try XCTUnwrap(BookJourney.load(edition: ferry, journal: fixture(), library: emptyLibrary()))
        XCTAssertEqual(BookJourneyText.sentence(journey.steps[2], of: journey),
                       "Visit 3 of 5. November 15. Listened. No place recorded. Chapter 4, 36 to 44 percent.")
        XCTAssertEqual(BookJourneyText.sentence(journey.steps[1], of: journey),
                       "Visit 2 of 5. November 12. Read. Café by the river, Kyoto, Japan. Chapter 4, 31 to 35 percent.")
        XCTAssertEqual(BookJourneyText.sentence(journey.steps[4], of: journey),
                       "Visit 5 of 5. November 28. Read. Tokyo, Japan. Chapter 9, 60 to 64 percent. Last recorded.")
        let river = try XCTUnwrap(BookJourney.load(edition: "fixture-" + UITestJourneyFixture.river, journal: fixture(), library: emptyLibrary()))
        XCTAssertTrue(BookJourneyText.sentence(river.steps[0], of: river).contains(river.steps[0].rangeName),
                      "A Chinese book keeps its chapter names in full")
    }
}
