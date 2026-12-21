import MapKit
import XCTest
@testable import LeafReader

/// Book journey, part 4: the fancier playback. What each visit shows once settled (arcs, the
/// camera, the glow, the turning tiles), the timing inside the 3-second frame, and the player
/// dropping every effect the moment anything interrupts it. Timers never run here.
@MainActor final class BookJourneyMotionTests: XCTestCase {
    private let ferry = "fixture-ferry"

    /// Waits until cancelled, so nothing fires unless the test says so.
    private let never: @Sendable (TimeInterval) async throws -> Void = { _ in try await Task.sleep(for: .seconds(3600)) }

    private func emptyLibrary() throws -> LibraryStore {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("BookJourneyMotionTests-" + UUID().uuidString)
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
    private func journey(_ edition: String, _ journal: ReadingPlaceJournal? = nil) throws -> BookJourney {
        try XCTUnwrap(BookJourney.load(edition: edition, journal: journal ?? fixture(), library: emptyLibrary()))
    }
    private func pin(_ journey: BookJourney, area: String) throws -> String {
        try XCTUnwrap(journey.pins.first { $0.areaIDs.contains(area) }).id
    }
    private func names(_ arcs: [BookJourneyMotion.Arc], _ journey: BookJourney) -> [String] {
        let titles = Dictionary(uniqueKeysWithValues: journey.pins.map { ($0.id, $0.title) })
        return arcs.map { (titles[$0.from] ?? "?") + ">" + (titles[$0.to] ?? "?") }
    }

    // MARK: Night Ferry, settled

    /// Nov 10 Tokyo; Nov 12 glides to Kyoto and draws Tokyo → Kyoto; Nov 15 listening resets the
    /// camera behind the panel; Nov 20 returns to Kyoto with no new link and warms again; Nov 28
    /// draws Kyoto → Tokyo and pulls back to every pin. Exactly two arcs.
    func testNightFerryScenes() throws {
        let journey = try journey(ferry)
        let tokyo = try pin(journey, area: UITestJourneyFixture.tokyo)
        let kyoto = try pin(journey, area: UITestJourneyFixture.kyotoCafe)
        let scenes = (0..<5).map { BookJourneyMotion.scene(journey, at: .frame($0), calm: false) }

        XCTAssertEqual(scenes.map(\.travel), [false, true, false, false, true])
        XCTAssertEqual(scenes.map(\.glowPin), [tokyo, kyoto, nil, kyoto, tokyo], "Warms on each change of pin, and when the map comes back")
        XCTAssertEqual(scenes.map(\.view), [.overview, .glide(from: tokyo, to: kyoto), .overview, .overview, .overview])
        XCTAssertEqual(scenes.map { $0.arcs.count }, [0, 1, 1, 1, 2])
        XCTAssertEqual(names(scenes[4].arcs, journey), ["Tokyo>Kyoto", "Kyoto>Tokyo"])
        XCTAssertEqual(scenes.map { $0.newest.map { self.names([$0], journey)[0] } }, [nil, "Tokyo>Kyoto", nil, nil, "Kyoto>Tokyo"])
        XCTAssertEqual(scenes.map(\.isLast), [false, false, false, false, true])
        for (index, scene) in scenes.enumerated() {
            XCTAssertEqual(scene.turning, Set(journey.frames[index].tiles.filter(\.isActive).map(\.id)), "The page turns in this visit's tiles only")
        }
        XCTAssertEqual(BookJourneyMotion.arcs(journey, timer: true), BookJourneyMotion.arcs(journey, timer: false))
    }

    /// Stepping back from visit 5 removes the Kyoto → Tokyo arc; stepping shows the same arcs as
    /// the timer did for the same visit.
    func testSteppingBackRemovesLaterArcs() throws {
        let journey = try journey(ferry)
        XCTAssertEqual(names(BookJourneyMotion.scene(journey, at: .step(4), calm: false).arcs, journey), ["Tokyo>Kyoto", "Kyoto>Tokyo"])
        XCTAssertEqual(names(BookJourneyMotion.scene(journey, at: .step(3), calm: false).arcs, journey), ["Tokyo>Kyoto"])
        XCTAssertEqual(BookJourneyMotion.scene(journey, at: .step(0), calm: false).arcs, [])
    }

    /// The way back bows the other way: each direction is its own curve, mirrored.
    func testTheReturnArcBowsTheOtherWay() throws {
        let journey = try journey(ferry)
        let arcs = BookJourneyMotion.arcs(journey, timer: true)
        let places = Dictionary(uniqueKeysWithValues: journey.pins.map { ($0.id, CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)) })
        let lines = arcs.map { ReadingMapCanvas.ArcLine.curve(ReadingMapArc(id: $0.id, from: places[$0.from]!, to: places[$0.to]!, strong: true, draw: nil)) }
        XCTAssertEqual(lines.count, 2)
        func middle(_ line: MKPolyline) -> MKMapPoint { line.points()[line.pointCount / 2] }
        let straight = MKMapPoint(x: (lines[0].points()[0].x + lines[0].points()[lines[0].pointCount - 1].x) / 2,
                                  y: (lines[0].points()[0].y + lines[0].points()[lines[0].pointCount - 1].y) / 2)
        // The two middles sit on opposite sides of the straight line.
        let out = (middle(lines[0]).y - straight.y), back = (middle(lines[1]).y - straight.y)
        XCTAssertLessThan(out * back, 0, "\(out) \(back)")
        XCTAssertEqual(lines[0].arcID, arcs[0].id)
    }

    /// Calm playback stays at the overview with the arcs so far, and has no glow or page turn.
    func testCalmPlaybackHasNoEffects() throws {
        let journey = try journey(ferry)
        for index in 0..<5 {
            let scene = BookJourneyMotion.scene(journey, at: .step(index), calm: true)
            XCTAssertEqual(scene.view, .overview); XCTAssertNil(scene.glowPin); XCTAssertTrue(scene.turning.isEmpty)
            XCTAssertFalse(scene.travel)
            XCTAssertEqual(scene.arcs, BookJourneyMotion.scene(journey, at: .step(index), calm: false).arcs, "The arcs so far are drawn")
        }
    }

    /// Hiding both Kyoto areas leaves no Kyoto glow, arc or glide.
    func testHidingKyotoLeavesNoKyotoEffect() throws {
        let journal = fixture()
        let kyoto = try pin(journey(ferry, journal), area: UITestJourneyFixture.kyotoCafe)
        XCTAssertTrue(journal.setHidden(true, area: UITestJourneyFixture.kyotoCafe))
        XCTAssertTrue(journal.setHidden(true, area: UITestJourneyFixture.kyotoHotel))
        let journey = try journey(ferry, journal)
        XCTAssertEqual(BookJourneyMotion.arcs(journey, timer: true), [])
        XCTAssertEqual(BookJourneyMotion.arcs(journey, timer: false), [])
        for index in journey.frames.indices {
            let scene = BookJourneyMotion.scene(journey, at: .frame(index), calm: false)
            XCTAssertNotEqual(scene.glowPin, kyoto)
            XCTAssertEqual(scene.view, .overview)
            XCTAssertFalse(scene.travel)
        }
    }

    // MARK: Other books

    /// One place: no glide and no arc; the glow on the first visit only; the tiles turn each visit.
    func testOnePlaceWarmsOnceAndTurnsEachVisit() throws {
        let journey = try journey("fixture-" + UITestJourneyFixture.window)
        let scenes = journey.frames.indices.map { BookJourneyMotion.scene(journey, at: .frame($0), calm: false) }
        XCTAssertEqual(scenes.count, 3)
        XCTAssertEqual(scenes.map { $0.glowPin != nil }, [true, false, false])
        XCTAssertTrue(scenes.allSatisfy { !$0.travel && $0.arcs.isEmpty && $0.view == .overview })
        XCTAssertTrue(scenes.allSatisfy { !$0.turning.isEmpty })
    }

    /// A long book: groups stay at the overview with no glow, page turn or arc, and a group never
    /// draws a sequence; stepping draws each direction at most once.
    func testGroupsDrawNoSequence() throws {
        let journey = try journey("fixture-" + UITestJourneyFixture.hundred)
        XCTAssertEqual(journey.frames.count, 8)
        XCTAssertEqual(BookJourneyMotion.arcs(journey, timer: true), [], "First and last play alone but are not adjacent")
        for index in 1..<7 {
            let scene = BookJourneyMotion.scene(journey, at: .frame(index), calm: false)
            XCTAssertNil(scene.glowPin); XCTAssertTrue(scene.turning.isEmpty); XCTAssertEqual(scene.view, .overview)
            XCTAssertNil(scene.newest)
        }
        let stepped = BookJourneyMotion.arcs(journey, timer: false)
        XCTAssertEqual(stepped.count, 2, "Each direction once")
        XCTAssertEqual(Set(stepped.map(\.id)).count, stepped.count)
    }

    // MARK: Camera

    /// A glide keeps both cities in view, comes no closer than half the overview and keeps the
    /// 27 km a fit keeps; it leans toward the arriving city.
    func testGlideCamera() throws {
        let journey = try journey(ferry)
        let overview = ReadingMapCamera.fit(journey.pins.map { BookJourneyMapPins.pin($0) })
        let tokyo = try pin(journey, area: UITestJourneyFixture.tokyo), kyoto = try pin(journey, area: UITestJourneyFixture.kyotoCafe)
        let camera = BookJourneyMotion.camera(.glide(from: tokyo, to: kyoto), journey: journey, overview: overview)
        XCTAssertGreaterThanOrEqual(camera.longitudeDelta, overview.longitudeDelta / BookJourneyMotion.closestGlide)
        XCTAssertGreaterThanOrEqual(camera.latitudeDelta, overview.latitudeDelta / BookJourneyMotion.closestGlide)
        XCTAssertGreaterThanOrEqual(camera.longitudeDelta * 111_319 * cos(camera.center.latitude * .pi / 180), ReadingMapCamera.detailWidth * 0.99)
        for place in journey.pins {
            XCTAssertLessThan(abs(place.longitude - camera.center.longitude), camera.longitudeDelta / 2, place.title)
            XCTAssertLessThan(abs(place.latitude - camera.center.latitude), camera.latitudeDelta / 2, place.title)
        }
        let kyotoPlace = try XCTUnwrap(journey.pins.first { $0.id == kyoto })
        let middle = ReadingMapCamera.fit(journey.pins.map { BookJourneyMapPins.pin($0) })
        XCTAssertLessThan(abs(camera.center.longitude - kyotoPlace.longitude), abs(middle.center.longitude - kyotoPlace.longitude), "Leans toward Kyoto")
        XCTAssertEqual(BookJourneyMotion.camera(.overview, journey: journey, overview: overview), overview)
    }

    // MARK: Timing

    /// Inside the existing 3 s frame: with a glide, the glow starts at 0.6 s, peaks on arrival at
    /// 0.8 s, and the tile settles by 1.2 s; without, the glow peaks at 0.2 s and is gone by 0.5 s
    /// and the page turns 0.06–0.6 s.
    func testTimingInsideTheFrame() {
        let glide = BookJourneyMotion.beat(travel: true)
        XCTAssertEqual(glide.travel, .init(start: 0, end: 0.8))
        XCTAssertEqual(glide.glow, .init(start: 0.6, end: 1.2)); XCTAssertEqual(glide.glowPeak, 0.8)
        XCTAssertEqual(glide.turn, .init(start: 0.6, end: 1.2))
        XCTAssertEqual(glide.end, 1.2, accuracy: 0.0001)
        XCTAssertEqual(glide.glowLevel(0.5), 0); XCTAssertEqual(glide.glowLevel(0.8), 1, accuracy: 0.0001)
        XCTAssertEqual(glide.glowLevel(1.2), 0)
        let still = BookJourneyMotion.beat(travel: false)
        XCTAssertNil(still.travel)
        XCTAssertEqual(still.glowPeak, 0.2); XCTAssertEqual(still.glow.end, 0.5)
        XCTAssertEqual(still.turn, .init(start: 0.06, end: 0.6))
        XCTAssertLessThan(max(glide.end, still.end), BookJourney.Rules.secondsPerFrame)
        XCTAssertEqual(still.turn.progress(0), 0); XCTAssertEqual(still.turn.progress(0.6), 1)
    }

    /// The page turns from how the tile looked before: Chapter 4 from the faint outline; a visit
    /// with no place shows its stripes at once.
    func testTheTurnStartsFromTheEarlierLook() throws {
        let journey = try journey(ferry)
        let chapter4 = try XCTUnwrap(journey.cells.firstIndex { $0.number == "4" })
        let first = BookJourneyMotion.before(journey, frame: 1)
        XCTAssertTrue(try XCTUnwrap(first[chapter4]).isUpcoming)
        let listening = BookJourneyMotion.before(journey, frame: 2)
        XCTAssertEqual(listening[chapter4]?.state, .noPlace)
        XCTAssertEqual(listening[chapter4]?.badge, "2×")
    }

    /// Chapter 4 reads solid, then striped with 2×, then solid with 2×; chapters 6–8 never fill.
    func testChapterTilesThroughNightFerry() throws {
        let journey = try journey(ferry)
        let chapter4 = try XCTUnwrap(journey.cells.firstIndex { $0.number == "4" })
        let looks: [BookJourney.Tile] = (1...3).map { journey.frames[$0].tiles[chapter4] }
        XCTAssertEqual(looks.map(\.state), [TimelineCell.State.mapped, .noPlace, .mapped])
        XCTAssertEqual(looks.map(\.badge), [nil, "2×", "2×"])
        for number in 6...8 {
            let cell = try XCTUnwrap(journey.cells.firstIndex { $0.number == String(number) })
            XCTAssertTrue(journey.frames.allSatisfy { $0.tiles[cell].visitsSoFar == 0 }, "Chapter \(number)")
        }
    }

    /// The totals line: distinct local days, visits and pins, with no place count with no pins.
    func testTotals() throws {
        try XCTSkipUnless(OfflineMapLanguage.preferred.locale.language.languageCode?.identifier == "en", "English test host")
        XCTAssertEqual(BookJourneyText.totals(try journey(ferry)), "5 days · 5 visits · 2 places")
        XCTAssertEqual(BookJourneyText.totals(try journey("fixture-" + UITestJourneyFixture.lantern)), "3 days · 3 visits")
        XCTAssertEqual(BookJourneyText.totals(try journey("fixture-" + UITestJourneyFixture.window)), "3 days · 3 visits · 1 place")
        XCTAssertTrue(BookJourneyText.withTotals("Visit 5 of 5. Last recorded.", try journey(ferry)).hasSuffix("Last recorded. 5 days, 5 visits, 2 places."))
    }

    // MARK: The player

    /// Effects play only as a visit arrives on the timer. Pause, step, Calm playback, a changed
    /// journal and Close each drop them at once, and resuming does not replay them.
    func testThePlayerDropsEveryEffectAtOnce() throws {
        let journal = fixture(), library = try emptyLibrary()
        let player = BookJourneyPlayer(journey: try XCTUnwrap(BookJourney.load(edition: ferry, journal: journal, library: library)),
                                       manual: false, sleep: never)
        player.mapEvent(.created); player.mapEvent(.loaded)
        let tokyo = try pin(player.journey, area: UITestJourneyFixture.tokyo), kyoto = try pin(player.journey, area: UITestJourneyFixture.kyotoCafe)
        player.start()
        XCTAssertEqual(player.effect?.glowPin, tokyo, "The first visit warms its pin")
        XCTAssertNil(player.effect?.arc)
        player.timerFired(frame: 0)
        XCTAssertEqual(player.effect?.glowPin, kyoto)
        XCTAssertEqual(player.effect?.arc?.id, "\(tokyo)>\(kyoto)")
        XCTAssertEqual(player.shownView, .glide(from: tokyo, to: kyoto))
        XCTAssertNotNil(player.move?.deadline, "A glide")
        XCTAssertEqual(player.glides, 1)

        // Pause mid-glide: settled at once, where the glide ends.
        player.pause()
        XCTAssertNil(player.effect)
        XCTAssertEqual(player.shownView, .glide(from: tokyo, to: kyoto))
        XCTAssertEqual(player.scene.arcs.count, 1)
        // Resume: no replay.
        player.play()
        XCTAssertTrue(player.isPlaying)
        XCTAssertNil(player.effect, "Resume does not repeat the effect")
        // Next while playing: settled, the camera reset behind the listening panel at once.
        player.next()
        XCTAssertNil(player.effect)
        XCTAssertEqual(player.shownView, .overview)
        XCTAssertNil(player.move?.deadline)
        player.timerFired(frame: 2)
        XCTAssertEqual(player.effect?.glowPin, kyoto, "The map comes back after a visit with no place")
        XCTAssertNil(player.effect?.arc)
        XCTAssertEqual(player.glides, 1)

        // A changed journal drops the effect before another frame can show.
        XCTAssertTrue(journal.setPersonalName("Riverside", area: UITestJourneyFixture.kyotoHotel))
        player.update(BookJourney.load(edition: ferry, journal: journal, library: library))
        XCTAssertNil(player.effect)

        // Last visit: pulls back to every pin.
        player.timerFired(frame: 3)
        XCTAssertEqual(player.shownView, .overview)
        XCTAssertEqual(player.scene.arcs.count, 2)
        XCTAssertTrue(player.scene.isLast)
        XCTAssertEqual(player.effect?.arc?.id, "\(kyoto)>\(tokyo)")
        player.stop()
        XCTAssertNil(player.effect, "Close cancels every pending effect")
    }

    /// Reduce Motion mid-turn: the effect stops at once, the visit shows settled at the
    /// overview, and nothing resumes by itself.
    func testCalmMidEffectSettlesAndWaits() throws {
        let player = BookJourneyPlayer(journey: try journey(ferry), manual: false, sleep: never)
        player.mapEvent(.loaded)
        player.start()
        player.timerFired(frame: 0)
        XCTAssertNotNil(player.effect)
        player.setManual(true)
        XCTAssertNil(player.effect)
        XCTAssertFalse(player.isPlaying)
        XCTAssertEqual(player.position, .step(1))
        XCTAssertEqual(player.shownView, .overview)
        XCTAssertEqual(player.scene.arcs.count, 1, "The arcs so far stay drawn")
        player.next(); player.next()
        XCTAssertNil(player.effect, "Next changes the visit instantly")
        player.stop()
    }

    /// The privacy cover pauses and drops the effect.
    func testTheCoverDropsTheEffect() throws {
        let player = BookJourneyPlayer(journey: try journey(ferry), manual: false, sleep: never)
        player.mapEvent(.loaded)
        player.start()
        player.timerFired(frame: 0)
        XCTAssertNotNil(player.effect)
        player.cover()
        XCTAssertNil(player.effect)
        XCTAssertFalse(player.isPlaying)
        player.stop()
    }

    /// The map not ready, or slow: the glide stays at the overview, never late; the arc still draws.
    func testAMapNotReadyStaysAtTheOverview() throws {
        let loading = BookJourneyPlayer(journey: try journey(ferry), manual: false, sleep: never)
        loading.start()
        loading.timerFired(frame: 0)
        XCTAssertEqual(loading.shownView, .overview)
        XCTAssertEqual(loading.glides, 0)
        XCTAssertNotNil(loading.effect?.arc)
        // Ready later: the current frame does not zoom late.
        loading.mapEvent(.loaded)
        XCTAssertEqual(loading.shownView, .overview)
        loading.stop()

        let slow = BookJourneyPlayer(journey: try journey(ferry), manual: false, sleep: never)
        slow.mapIsSlow()
        slow.mapEvent(.loaded)
        slow.start()
        slow.timerFired(frame: 0)
        XCTAssertEqual(slow.shownView, .overview)
        XCTAssertEqual(slow.glides, 0)
        slow.stop()

        let busy = BookJourneyPlayer(journey: try journey(ferry), manual: false, sleep: never)
        busy.mapEvent(.loaded); busy.mapEvent(.loading)
        busy.start()
        busy.timerFired(frame: 0)
        XCTAssertEqual(busy.shownView, .overview, "Still loading tiles: no glide")
        busy.stop()

        let unavailable = BookJourneyPlayer(journey: try journey(ferry), manual: false, sleep: never)
        unavailable.mapUnavailable()
        unavailable.start()
        unavailable.timerFired(frame: 0)
        XCTAssertNil(unavailable.effect?.glowPin); XCTAssertNil(unavailable.effect?.arc)
        XCTAssertFalse(unavailable.effect?.turning.isEmpty ?? true, "The tiles still turn")
        unavailable.stop()
    }
}
