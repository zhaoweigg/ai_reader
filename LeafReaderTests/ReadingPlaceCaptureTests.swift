import CoreLocation
import XCTest
@testable import LeafReader

/// Location fixes from a script, with every request counted.
@MainActor
final class ScriptedPlaceLocator: PlaceLocating {
    var authorization: PlaceAuthorization = .allowed
    var onAuthorizationChange: (() -> Void)?
    private(set) var permissionRequests = 0
    private(set) var cancels = 0
    /// When each request was made.
    private(set) var requests: [Date] = []
    /// Answers a request at once; nil leaves it waiting in `waiting`.
    var answer: (() -> PlaceFix?)?
    private(set) var waiting: [(PlaceFix?) -> Void] = []
    var clock: () -> Date = Date.init

    func requestPermission() { permissionRequests += 1 }
    func requestFix(_ completion: @escaping (PlaceFix?) -> Void) {
        requests.append(clock())
        if let answer { completion(answer()) } else { waiting.append(completion) }
    }
    func cancel() { cancels += 1 }
    func setAuthorization(_ value: PlaceAuthorization) { authorization = value; onAuthorizationChange?() }
}

/// Where I read, capture: what earns a place on the map. Sessions, checkpoints and proven
/// ranges; the request budget; listening with the phone locked; highlights; Finished here;
/// and the reader's switches.
@MainActor
final class ReadingPlaceCaptureTests: XCTestCase {
    private final class Clock { var now = Date(timeIntervalSince1970: 1_797_000_000) }
    private struct Rig {
        let capture: ReadingPlaceCapture
        let journal: ReadingPlaceJournal
        let locator: ScriptedPlaceLocator
        let clock: Clock
        let defaults: UserDefaults
    }
    static let kyoto = (latitude: 35.0052, longitude: 135.7716), tokyo = (latitude: 35.681, longitude: 139.767)

    private func rig(enabled: Bool = true, schedule: ReadingPlaceCapture.Schedule = .init(), at place: (latitude: Double, longitude: Double)? = ReadingPlaceCaptureTests.kyoto,
                     journal stored: ReadingPlaceJournal? = nil,
                     namer: ((CLLocationCoordinate2D, Double) -> AreaLabel?)? = nil) -> Rig {
        let journal = stored ?? ReadingPlaceJournal()
        let name = "LeafPlaces-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        defaults.set(enabled, forKey: ReadingPlaceCapture.Keys.enabled)
        let clock = Clock(), locator = ScriptedPlaceLocator()
        locator.clock = { clock.now }
        if let place { locator.answer = { PlaceFix(latitude: place.latitude, longitude: place.longitude, accuracy: 20, timestamp: clock.now) } }
        let capture = ReadingPlaceCapture(journal: journal, locator: locator, defaults: defaults, schedule: schedule, clock: { clock.now },
                                          namer: namer ?? { coordinate, _ in
                                              coordinate.longitude < 0 ? AreaLabel(city: "Bothell", region: "Washington", country: "United States")
                                                  : AreaLabel(city: coordinate.longitude > 138 ? "Tokyo" : "Kyoto", country: "Japan") }, observesApp: false)
        return Rig(capture: capture, journal: journal, locator: locator, clock: clock, defaults: defaults)
    }
    private func at(_ fraction: Double) -> CapturePosition {
        CapturePosition(locator: "epubcfi(/6/\(Int(fraction * 10) * 2 + 2)!/4/\(Int((fraction * 10_000).rounded())))", fraction: fraction,
                        chapterID: "c\(Int(fraction * 10))", chapter: "Chapter \(Int(fraction * 10) + 1)")
    }
    /// Reads on: a page every `step` seconds, `pages` times, each `size` of the book further.
    private func read(_ rig: Rig, _ book: String = "ferry", from start: Double, pages: Int, every step: TimeInterval = 30, size: Double = 0.002, mode: PlaceVisit.Mode = .read) {
        for page in 0..<pages {
            if page > 0 { rig.clock.now += step }
            rig.capture.activity(edition: book, mode: mode, at: at(start + Double(page) * size))
        }
    }
    private func fix(_ rig: Rig, _ place: (latitude: Double, longitude: Double), accuracy: Double = 20, age: TimeInterval = 0) -> PlaceFix {
        PlaceFix(latitude: place.latitude, longitude: place.longitude, accuracy: accuracy, timestamp: rig.clock.now - age)
    }
    private func spans(_ visits: [PlaceVisit]) -> [String] {
        visits.map { "\(percent($0.range.startFraction))–\(percent($0.range.endFraction)) \($0.areaID == nil ? "no place" : "place")" }
    }
    private func percent(_ fraction: Double) -> String { String(format: "%.1f", fraction * 100) }

    // MARK: Short and long sittings

    func testAShortReadWithOneCheckpointPlacesOnlyItsPage() throws {
        let rig = rig()
        read(rig, from: 0.10, pages: 3)
        rig.capture.stop()
        XCTAssertEqual(rig.locator.requests.count, 1, "One fix at the first page turned; the second needs two minutes")
        let visits = rig.journal.visits(for: "ferry")
        XCTAssertEqual(spans(visits), ["10.0–10.4 place"], "One observation places the sitting, the pages read after it too")
        let area = try XCTUnwrap(rig.journal.areas().first)
        XCTAssertEqual(area.area.label?.city, "Kyoto")
        XCTAssertEqual(area.area.precision, .neighbourhood)
        XCTAssertEqual(visits.map(\.mode), [.read])
        XCTAssertEqual(visits[0].range.chapter, "Chapter 2")
    }

    func testALongSittingProvesTheRangeBetweenCheckpointsInOneArea() {
        let rig = rig()
        // Twenty-five minutes, a page every thirty seconds.
        read(rig, from: 0.10, pages: 51)
        let start = rig.locator.requests[0]
        XCTAssertEqual(rig.locator.requests.map { $0.timeIntervalSince(start) }, [0, 120, 720, 1_320],
                       "At the first page, after two minutes, then every ten")
        rig.capture.stop()
        XCTAssertEqual(spans(rig.journal.visits(for: "ferry")), ["10.0–20.0 place"],
                       "Checkpoints in one area hold what was read between them, and what follows the last is part of its visit")
        XCTAssertEqual(rig.journal.areas().count, 1)
        XCTAssertEqual(rig.journal.areas().first?.visitCount, 1, "One sitting in one place is one visit")
    }

    func testIdleTimeOnOnePageAsksForNothingAndEndsTheSittingButNotTheVisit() {
        let rig = rig()
        read(rig, from: 0.10, pages: 2)
        XCTAssertEqual(rig.locator.requests.count, 1)
        // Forty minutes on the same page: nothing runs on a timer.
        rig.clock.now += 2_400
        XCTAssertEqual(rig.locator.requests.count, 1)
        // Reading on after more than five idle minutes is a new sitting, with its own first fix.
        read(rig, from: 0.104, pages: 2)
        XCTAssertEqual(rig.locator.requests.count, 2)
        rig.capture.stop()
        // The same place the same day: the visit goes on, with the stretch between the fixes.
        XCTAssertEqual(spans(rig.journal.visits(for: "ferry")), ["10.0–10.6 place"])
        XCTAssertEqual(rig.journal.areas().first?.visitCount, 1)
    }

    func testThirtyMinutesOfRapidSwitchesStayInsideTheBudgetErrorsIncluded() {
        // Every request fails, and the reader changes book every twenty seconds for an hour.
        let rig = rig(at: nil)
        rig.locator.answer = { nil }
        for turn in 0..<180 {
            rig.capture.activity(edition: turn.isMultiple(of: 2) ? "ferry" : "garden", mode: .read, at: at(0.10 + Double(turn) * 0.001))
            rig.clock.now += 20
        }
        let times = rig.locator.requests
        XCTAssertEqual(times.count, 10, "Five in the first half hour, five in the second")
        for time in times {
            XCTAssertLessThanOrEqual(times.filter { $0 >= time && $0.timeIntervalSince(time) < 1_800 }.count, 5, "Never more than five in any half hour")
        }
        XCTAssertEqual(rig.capture.requestLog.count, 5, "The log keeps the last half hour")
        XCTAssertEqual((rig.defaults.array(forKey: ReadingPlaceCapture.Keys.requests) as? [Double])?.count, 5, "And survives a relaunch")
        XCTAssertTrue(rig.journal.areas().isEmpty, "A failed request places nothing")
        XCTAssertFalse(rig.journal.visits(for: "ferry").isEmpty, "What was read is still kept, with no place")
        XCTAssertTrue(rig.journal.contents.visits.allSatisfy { $0.areaID == nil })

        // With fixes that succeed, a switch inside a minute leans on the last observation.
        let other = self.rig()
        for turn in 0..<9 {
            other.capture.activity(edition: turn.isMultiple(of: 2) ? "ferry" : "garden", mode: .read, at: at(0.10 + Double(turn) * 0.001))
            other.clock.now += 20
        }
        XCTAssertEqual(other.locator.requests.count, 3, "Three minutes of switching: one request a minute, not one a switch")
        // Each return picks up a page on from where that book was left, in the same place:
        // one visit a book, every stretch of it placed.
        XCTAssertEqual(other.journal.contents.visits.filter { $0.areaID != nil }.count, 2)
        XCTAssertEqual(other.journal.visits(for: "ferry").count, 1)
    }

    // MARK: Evidence and continuity

    func testAJumpLeavesTheGapUnmappedAndRereadingElsewhereIsItsOwnVisit() {
        let rig = rig()
        // Chapter 2, five minutes: fixes at the start and after two minutes.
        read(rig, from: 0.10, pages: 11)
        XCTAssertEqual(rig.locator.requests.count, 2)
        // A contents jump to chapter 9, and reading on there for three minutes.
        rig.clock.now += 90
        rig.capture.jump()
        read(rig, from: 0.80, pages: 7)
        XCTAssertEqual(rig.locator.requests.count, 2, "A jump asks for nothing; the schedule is the sitting's")
        rig.capture.stop()
        XCTAssertEqual(spans(rig.journal.visits(for: "ferry")), ["10.0–12.0 place", "80.0–81.2 no place"])
        // Days later, chapter 2 again, in Tokyo.
        rig.clock.now += 3 * 86_400
        rig.locator.answer = { self.fix(rig, Self.tokyo) }
        read(rig, from: 0.10, pages: 11)
        rig.capture.stop()
        let visits = rig.journal.visits(for: "ferry")
        XCTAssertEqual(spans(visits), ["10.0–12.0 place", "80.0–81.2 no place", "10.0–12.0 place"])
        XCTAssertNotEqual(visits[0].areaID, visits[2].areaID)
        XCTAssertNotEqual(visits[0].day, visits[2].day)
        rig.journal.save(PlaceEdition(fingerprint: "ferry", title: "Night Ferry", author: "", format: .epub,
                                      chapters: (0..<10).map { PlaceChapter(id: "c\($0)", label: "Chapter \($0 + 1)", start: Double($0) / 10) }))
        let timeline = rig.journal.timeline(for: "ferry")
        XCTAssertEqual(timeline.map(\.state), [.noRecord, .mapped, .noRecord, .noRecord, .noRecord, .noRecord, .noRecord, .noRecord, .witnessed, .noRecord],
                       "Nothing between chapter 2 and chapter 9 is filled in")
        XCTAssertEqual(timeline[1].stretches.first?.visitIDs.count, 2, "Both readings of chapter 2 are kept")
        XCTAssertEqual(timeline[1].areaIDs.count, 2)
    }

    func testAnotherPlaceBoundsTheStretchButALateCheckpointOrAnUncertainFixThereDoNot() {
        // Kyoto at the first page, Tokyo two minutes on: nothing between them is placed.
        var rig = rig()
        read(rig, from: 0.10, pages: 4)
        rig.locator.answer = { self.fix(rig, Self.tokyo) }
        rig.clock.now += 30
        read(rig, from: 0.108, pages: 2)
        rig.capture.stop()
        var visits = rig.journal.visits(for: "ferry")
        XCTAssertEqual(spans(visits), ["10.0–10.8 place", "10.8–11.0 place"], "What was read before the Tokyo fix stays with Kyoto")
        XCTAssertNotEqual(visits[0].areaID, visits[1].areaID)

        // The same area thirteen minutes after the last checkpoint: one place, one visit.
        var slow = ReadingPlaceCapture.Schedule(); slow.spacing = 780
        rig = self.rig(schedule: slow)
        read(rig, from: 0.10, pages: 33)
        XCTAssertEqual(rig.locator.requests.count, 3)
        rig.capture.stop()
        XCTAssertEqual(spans(rig.journal.visits(for: "ferry")), ["10.0–16.4 place"])

        // A fix good only to three kilometres names a wider area around the neighbourhood: the
        // same place, so the visit goes on and keeps its neighbourhood.
        rig = self.rig()
        read(rig, from: 0.10, pages: 4)
        rig.locator.answer = { self.fix(rig, Self.kyoto, accuracy: 3_000) }
        rig.clock.now += 30
        read(rig, from: 0.108, pages: 2)
        rig.capture.stop()
        visits = rig.journal.visits(for: "ferry")
        XCTAssertEqual(spans(visits), ["10.0–11.0 place"])
        XCTAssertEqual(visits.compactMap(\.areaID).compactMap { rig.journal.area($0)?.precision }, [.neighbourhood])

        // Too uncertain to place at all, a stale fix and an invalid one: no checkpoint.
        for bad in [PlaceFix(latitude: 35, longitude: 135.7, accuracy: 80_000, timestamp: Date()), PlaceFix(latitude: 35, longitude: 135.7, accuracy: -1, timestamp: Date()),
                    PlaceFix(latitude: 35, longitude: 135.7, accuracy: 20, timestamp: Date(timeIntervalSince1970: 0))] {
            rig = self.rig(at: nil)
            rig.locator.answer = { [clock = rig.clock] in
                PlaceFix(latitude: bad.latitude, longitude: bad.longitude, accuracy: bad.accuracy, timestamp: bad.timestamp.timeIntervalSince1970 == 0 ? clock.now - 61 : clock.now)
            }
            read(rig, from: 0.10, pages: 2)
            rig.capture.stop()
            XCTAssertEqual(spans(rig.journal.visits(for: "ferry")), ["10.0–10.2 no place"])
            XCTAssertTrue(rig.journal.contents.areas.isEmpty)
        }
    }

    func testLookingBackInsideTheStretchKeepsOneVisitAndGoingBeforeItStartsAnother() {
        let rig = rig(at: nil)
        rig.locator.answer = { nil }
        read(rig, from: 0.10, pages: 5)
        // Two pages back, then on again past where reading had reached.
        rig.clock.now += 20; rig.capture.activity(edition: "ferry", mode: .read, at: at(0.104))
        rig.clock.now += 20; rig.capture.activity(edition: "ferry", mode: .read, at: at(0.110))
        // Back before the start of the stretch: that is another reading.
        rig.clock.now += 20; rig.capture.activity(edition: "ferry", mode: .read, at: at(0.05))
        rig.clock.now += 20; rig.capture.activity(edition: "ferry", mode: .read, at: at(0.052))
        rig.clock.now += 20; rig.capture.activity(edition: "ferry", mode: .read, at: at(0.054))
        rig.capture.stop()
        XCTAssertEqual(spans(rig.journal.visits(for: "ferry")), ["10.0–11.0 no place", "5.2–5.4 no place"])
        // Paging backwards is not reading: nothing is asked or written on the way back, and
        // the next stretch starts on the first page the reader turns forward to.
        let other = self.rig()
        read(other, from: 0.50, pages: 2)
        XCTAssertEqual(other.locator.requests.count, 1)
        for page in 1...4 { other.clock.now += 130; other.capture.activity(edition: "ferry", mode: .read, at: at(0.50 - Double(page) * 0.002)) }
        XCTAssertEqual(other.locator.requests.count, 1)
        XCTAssertEqual(spans(other.journal.visits(for: "ferry")), ["50.0–50.2 place"])
        other.clock.now += 130; other.capture.activity(edition: "ferry", mode: .read, at: at(0.494))
        XCTAssertEqual(other.locator.requests.count, 2, "Reading on from there is checked like any other stretch")
        other.capture.stop()
        XCTAssertEqual(spans(other.journal.visits(for: "ferry")), ["49.4–50.2 place"], "In the same place, the same visit, now from further back")
        // Further on in the book, and paging back before leaving.
        read(other, from: 0.70, pages: 2)
        other.clock.now += 20; other.capture.activity(edition: "ferry", mode: .read, at: at(0.69))
        other.capture.stop()
        XCTAssertEqual(spans(other.journal.visits(for: "ferry")), ["49.4–50.2 place", "70.0–70.2 place"], "Another part of the book is a row of its own")
    }

    /// The owner's three identical rows, "Bothell, Dec 11 · Ch. 1, 0% · Read": the book opened,
    /// closed and opened again in one place without reading on. Each opening is its own sitting
    /// with its own first fix; picking up where the last visit there ended goes on with it.
    func testReopeningWhereTheLastVisitEndedInTheSamePlaceGoesOnWithThatVisit() throws {
        let rig = rig()
        for _ in 0..<3 {
            read(rig, from: 0.0, pages: 1)
            rig.capture.stop()
            rig.clock.now += 120
        }
        XCTAssertEqual(rig.locator.requests.count, 3, "Each opening is its own sitting with its own fix")
        XCTAssertEqual(spans(rig.journal.visits(for: "ferry")), ["0.0–0.0 place"])
        // A sitting starts on the first page turned: opened again and read a page on, three times.
        // (Half an hour on, so the five-a-half-hour budget answers each of them.)
        rig.clock.now += 1_800
        for opening in 1...3 {
            read(rig, from: 0.002 * Double(opening), pages: 1)
            rig.capture.stop()
            rig.clock.now += 120
        }
        XCTAssertEqual(spans(rig.journal.visits(for: "ferry")), ["0.0–0.6 place"], "Page by page, one visit")
        // Reading on from there, later the same day: still that visit, now longer.
        rig.clock.now += 3_600
        read(rig, from: 0.006, pages: 11)
        rig.capture.stop()
        XCTAssertEqual(spans(rig.journal.visits(for: "ferry")), ["0.0–2.6 place"])
        // Back to the start of it: reading the same pages again, the same day in the same place,
        // is still that visit, with the stretch read with no place before it.
        rig.clock.now += 600
        read(rig, from: 0.0, pages: 1)
        rig.capture.stop()
        XCTAssertEqual(spans(rig.journal.visits(for: "ferry")), ["0.0–2.6 place"])
        // The next day is another visit, and so is another place.
        rig.clock.now += 86_400
        read(rig, from: 0.0, pages: 1)
        rig.capture.stop()
        rig.clock.now += 120
        rig.locator.answer = { self.fix(rig, Self.tokyo) }
        read(rig, from: 0.0, pages: 1)
        rig.capture.stop()
        XCTAssertEqual(rig.journal.visits(for: "ferry").count, 3)
    }
    /// Every sitting in one part of the book, in one place on one day, is one visit, wherever in
    /// that part the book opened. A jump or Read from here to another part is a row of its own,
    /// so no visit claims chapters that were not read; coming back later joins the first again.
    func testSittingsInOnePartOfTheBookInOnePlaceOnOneDayAreOneVisit() throws {
        let rig = rig()
        func sitting(turnedTo fraction: Double) {
            rig.capture.activity(edition: "ferry", mode: .read, at: at(fraction))
            rig.capture.stop()
            rig.clock.now += 120
        }
        sitting(turnedTo: 0.170)
        sitting(turnedTo: 0.175)
        sitting(turnedTo: 0.185)
        XCTAssertEqual(spans(rig.journal.visits(for: "ferry")), ["17.0–18.5 place"])
        // Read from here in chapter 5, then a jump to chapter 6: rows of their own.
        sitting(turnedTo: 0.43)
        rig.capture.jump()
        sitting(turnedTo: 0.52)
        XCTAssertEqual(spans(rig.journal.visits(for: "ferry")), ["17.0–18.5 place", "43.0–43.0 place", "52.0–52.0 place"])
        // Half an hour on (the five-a-half-hour budget answers again), back in chapter 2: the first visit.
        rig.clock.now += 1_800
        sitting(turnedTo: 0.12)
        XCTAssertEqual(spans(rig.journal.visits(for: "ferry")), ["12.0–18.5 place", "43.0–43.0 place", "52.0–52.0 place"])
        // A named visit keeps itself, and a sitting there starts a visit of its own.
        let named = try XCTUnwrap(rig.journal.visits(for: "ferry").first)
        rig.journal.setLabel("Porch", visit: named.id)
        sitting(turnedTo: 0.125)
        XCTAssertEqual(spans(rig.journal.visits(for: "ferry")), ["12.0–18.5 place", "43.0–43.0 place", "52.0–52.0 place", "12.5–12.5 place"])
        XCTAssertEqual(rig.journal.visits(for: "ferry").map(\.label), ["Porch", nil, nil, nil])
    }
    /// In a short book a page is a tenth of it: a book opened where its visit ended goes on with
    /// that visit however far the first page turned goes. Opened somewhere else (Read from here,
    /// another device's place) it is that part of the book's own row.
    func testABookOpenedWhereItsVisitEndedGoesOnWithItHoweverLongItsPages() throws {
        let rig = rig()
        func sitting(opened: Double?, turnedTo fraction: Double) {
            rig.capture.activity(edition: "ferry", mode: .read, at: at(fraction), resumedAt: opened)
            rig.capture.stop()
            rig.clock.now += 120
        }
        sitting(opened: nil, turnedTo: 0.17)
        sitting(opened: 0.17, turnedTo: 0.26)
        sitting(opened: 0.26, turnedTo: 0.34)
        XCTAssertEqual(spans(rig.journal.visits(for: "ferry")), ["17.0–34.0 place"])
        sitting(opened: 0.05, turnedTo: 0.43)
        XCTAssertEqual(spans(rig.journal.visits(for: "ferry")), ["17.0–34.0 place", "43.0–43.0 place"])
        // A jump before the first page turned: not reading on from where it opened.
        rig.capture.jump()
        sitting(opened: nil, turnedTo: 0.62)
        XCTAssertEqual(rig.journal.visits(for: "ferry").count, 3)
    }
    /// Journals written before this kept every opening as its own visit; they merge when the
    /// journal opens, by the same rule, and a named visit is never merged away.
    func testRepeatedOpeningsAlreadyInTheJournalMergeWhenItOpens() throws {
        let directory = ReadingPlaceJournal.directory(in: try temporaryFolder("LeafPlaces"))
        let day = LocalDay(year: 2026, month: 12, day: 11)
        func visit(_ start: Double, _ end: Double, order: Int, area: String? = "home", label: String? = nil, day: LocalDay = day,
                   highlight: UUID? = nil) -> PlaceVisit {
            PlaceVisit(edition: "ferry", day: day, order: order, mode: .read,
                       range: VisitRange(start: "s\(start)", end: "e\(end)", startFraction: start, endFraction: end,
                                         chapterID: "c0", endChapterID: "c0", chapter: "Chapter 1"),
                       areaID: area, label: label, highlightIDs: highlight.map { [$0] } ?? [])
        }
        let mark = UUID()
        var contents = ReadingPlaceJournal.Contents()
        contents.areas["home"] = ReadingArea(id: "home", latitude: 47.76, longitude: -122.2, radius: 750, precision: .neighbourhood,
                                             label: AreaLabel(city: "Bothell", region: "Washington", country: "United States", countryCode: "US"))
        contents.visits = [visit(0, 0, order: 1), visit(0, 0, order: 2), visit(0, 0.02, order: 3, highlight: mark),
                           visit(0.02, 0.02, order: 4, label: "Train"), visit(0.02, 0.02, order: 5),
                           visit(0.02, 0.02, order: 6, area: nil), visit(0.02, 0.02, order: 7, day: LocalDay(year: 2026, month: 12, day: 12))]
        contents.nextOrder = 8
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(contents).write(to: directory.appendingPathComponent("journal.json"))
        let journal = ReadingPlaceJournal(directory: directory)
        let visits = journal.visits(for: "ferry")
        XCTAssertEqual(visits.map(\.order), [1, 4, 5, 7], "The page after visit 5 is the rest of its sitting")
        XCTAssertEqual(visits[0].range.endFraction, 0.02)
        XCTAssertEqual(visits[0].highlightIDs, [mark])
        XCTAssertEqual(visits[1].label, "Train", "A named visit stays itself")
        // Read again from disk: the merge was written, and opening again changes nothing.
        XCTAssertEqual(ReadingPlaceJournal(directory: directory).visits(for: "ferry").map(\.order), [1, 4, 5, 7])
    }
    static let bothell = (latitude: 47.7623, longitude: -122.2054)

    /// The owner's journal on 1.64.0: one book opened again and again near the start of
    /// chapter 1, at home in Bothell, the same day, a page or two turned each time. A
    /// sitting's one fix places its first page; the page after it is read with no place.
    /// That stretch was the book's latest visit, so the next opening, in the same place
    /// where it ended, started a visit of its own: identical rows. GPS drift at one spot can
    /// also give the next fix a neighbouring or coarser area.
    func testOpeningsThatEachTurnAPageOrTwoInOnePlaceAreOneVisit() throws {
        let rig = rig(at: Self.bothell)
        let fixes: [(latitude: Double, longitude: Double, accuracy: Double)] = [
            (Self.bothell.latitude, Self.bothell.longitude, 20),
            (Self.bothell.latitude + 0.003, Self.bothell.longitude, 900),      // uncertain: a city-wide area
            (Self.bothell.latitude, Self.bothell.longitude + 0.013, 30),       // the next neighbourhood cell
            (Self.bothell.latitude + 0.02, Self.bothell.longitude, 20),        // two kilometres off, still Bothell
            (Self.bothell.latitude, Self.bothell.longitude, 20)
        ]
        var page = 0.001
        for fix in fixes {
            rig.locator.answer = { PlaceFix(latitude: fix.latitude, longitude: fix.longitude, accuracy: fix.accuracy, timestamp: rig.clock.now) }
            rig.capture.activity(edition: "ferry", mode: .read, at: at(page))
            rig.clock.now += 5
            page += 0.001
            rig.capture.activity(edition: "ferry", mode: .read, at: at(page))
            rig.capture.stop()
            page += 0.001
            rig.clock.now += 420
        }
        XCTAssertEqual(rig.locator.requests.count, 5, "Each opening asked once")
        XCTAssertEqual(spans(rig.journal.visits(for: "ferry")), ["0.1–1.0 place"],
                       "One visit in Bothell, with the last page, read after the last fix")
        let visits = rig.journal.visits(for: "ferry")
        XCTAssertEqual(Set(visits.compactMap(\.areaID)).count, 1, "The visit keeps its first area")
        // Somewhere else: not that visit.
        rig.locator.answer = { self.fix(rig, Self.kyoto) }
        rig.capture.activity(edition: "ferry", mode: .read, at: at(page))
        rig.capture.stop()
        XCTAssertEqual(spans(rig.journal.visits(for: "ferry")), ["0.1–1.0 place", "1.1–1.1 place"])
    }

    /// A fix can take seconds: pages turned before it arrives are this sitting's own stretch
    /// with no place, and the sitting still goes on with the visit it opened at.
    func testPagesTurnedBeforeASlowFixStillGoOnWithTheVisitTheBookOpenedAt() throws {
        let rig = rig(at: Self.bothell)
        rig.capture.activity(edition: "ferry", mode: .read, at: at(0.001))
        rig.clock.now += 5
        rig.capture.activity(edition: "ferry", mode: .read, at: at(0.002))
        rig.capture.stop()
        XCTAssertEqual(spans(rig.journal.visits(for: "ferry")), ["0.1–0.2 place"])
        rig.clock.now += 420
        rig.locator.answer = nil
        rig.capture.activity(edition: "ferry", mode: .read, at: at(0.003))
        rig.clock.now += 2
        rig.capture.activity(edition: "ferry", mode: .read, at: at(0.004))
        rig.clock.now += 2
        let respond = try XCTUnwrap(rig.locator.waiting.first)
        respond(fix(rig, Self.bothell))
        rig.capture.stop()
        XCTAssertEqual(spans(rig.journal.visits(for: "ferry")), ["0.1–0.4 place"])
    }

    /// The same journal as the owner's, part written by 1.63 (place names revision 1, each
    /// opening its own visit) and part by 1.64.0, merges when it opens and is saved merged.
    func testTheOwnersRepeatedOpeningsMergeWhenTheJournalOpens() throws {
        let directory = ReadingPlaceJournal.directory(in: try temporaryFolder("LeafPlaces"))
        let day = LocalDay(year: 2026, month: 12, day: 11)
        func visit(_ start: Double, _ end: Double, order: Int, area: String?) -> PlaceVisit {
            PlaceVisit(edition: "ferry", day: day, order: order, mode: .read,
                       range: VisitRange(start: "s\(start)", end: "e\(end)", startFraction: start, endFraction: end,
                                         chapterID: "c0", endChapterID: "c0", chapter: "Chapter 1"),
                       areaID: area)
        }
        let label = AreaLabel(city: "Bothell", region: "Washington", country: "United States", countryCode: "US")
        var contents = ReadingPlaceJournal.Contents()
        contents.placeNames = 1
        contents.areas["n1"] = ReadingArea(id: "n1", latitude: 47.7623, longitude: -122.2054, radius: 750, precision: .neighbourhood, label: label)
        contents.areas["n2"] = ReadingArea(id: "n2", latitude: 47.7623, longitude: -122.1924, radius: 750, precision: .neighbourhood, label: label)
        contents.areas["c1"] = ReadingArea(id: "c1", latitude: 47.75, longitude: -122.21, radius: 5_000, precision: .city, label: label)
        contents.areas["far"] = ReadingArea(id: "far", latitude: 47.61, longitude: -122.33, radius: 750, precision: .neighbourhood,
                                            label: AreaLabel(city: "Seattle", region: "Washington", country: "United States", countryCode: "US"))
        contents.visits = [
            visit(0.001, 0.001, order: 1, area: "n1"), visit(0.001, 0.002, order: 2, area: nil),   // 1.63
            visit(0.003, 0.003, order: 3, area: "n2"), visit(0.003, 0.004, order: 4, area: nil),   // 1.63, the next cell
            visit(0.005, 0.005, order: 5, area: "c1"), visit(0.005, 0.006, order: 6, area: nil),   // 1.64.0, an uncertain fix
            visit(0.007, 0.007, order: 7, area: "n1"),                                             // 1.64.0
            visit(0.007, 0.008, order: 8, area: nil), visit(0.009, 0.009, order: 9, area: "far")     // then Seattle
        ]
        contents.nextOrder = 10
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(contents).write(to: directory.appendingPathComponent("journal.json"))
        let journal = ReadingPlaceJournal(directory: directory)
        XCTAssertEqual(spans(journal.visits(for: "ferry")), ["0.1–0.8 place", "0.9–0.9 place"])
        XCTAssertEqual(journal.visits(for: "ferry").map(\.areaID), ["n1", "far"])
        XCTAssertEqual(journal.contents.placeNames, ReadingPlaceJournal.placeNamesRevision)
        // Saved merged, not only merged in memory.
        let stored = try JSONDecoder().decode(ReadingPlaceJournal.Contents.self, from: Data(contentsOf: directory.appendingPathComponent("journal.json")))
        XCTAssertEqual(stored.visits.map(\.order).sorted(), [1, 9])
    }

    func testAReturnVisitLandsOnTheSameAreaAndAHiddenAreaKeepsItsLaterVisits() throws {
        let rig = rig()
        read(rig, from: 0.10, pages: 2)
        rig.capture.stop()
        let first = try XCTUnwrap(rig.journal.areas().first)
        // The map uses the cell's centre and radius. The visit keeps its own fix.
        XCTAssertNotEqual(first.area.latitude, Self.kyoto.latitude)
        XCTAssertNotEqual(first.area.longitude, Self.kyoto.longitude)
        let centre = CLLocationCoordinate2D(latitude: first.area.latitude, longitude: first.area.longitude)
        XCTAssertLessThanOrEqual(OfflinePlaceNamer.distance(centre, CLLocationCoordinate2D(latitude: Self.kyoto.latitude, longitude: Self.kyoto.longitude)), first.area.radius)
        XCTAssertEqual(first.area.radius, 750)
        // Next week, four hundred metres away: the same neighbourhood, whichever cell that falls in.
        rig.clock.now += 7 * 86_400
        rig.locator.answer = { self.fix(rig, (Self.kyoto.latitude + 0.0036, Self.kyoto.longitude)) }
        read(rig, "garden", from: 0.30, pages: 2)
        rig.capture.stop()
        XCTAssertEqual(rig.journal.areas().map(\.id), [first.id])
        XCTAssertEqual(rig.journal.areas().first?.bookCount, 2)
        // Hidden: a later visit there is recorded, and stays out of every view.
        rig.journal.setHidden(true, area: first.id)
        rig.clock.now += 86_400
        read(rig, "atlas", from: 0.50, pages: 2)
        rig.capture.stop()
        XCTAssertTrue(rig.journal.areas().isEmpty)
        XCTAssertEqual(rig.journal.contents.areas.count, 1)
        XCTAssertTrue(rig.journal.visits(for: "atlas").isEmpty, "The whole sitting was there, and stays hidden")
        rig.journal.setHidden(false, area: first.id)
        XCTAssertEqual(rig.journal.areas().first?.bookCount, 3)
    }

    func testAreasAreRoundedCellsAtLeastAsBroadAsTheFixIsUncertain() {
        XCTAssertEqual(PlaceAreaGrid.precision(accuracy: 20, wanted: .spot), .spot)
        XCTAssertEqual(PlaceAreaGrid.precision(accuracy: 200, wanted: .spot), .neighbourhood)
        XCTAssertEqual(PlaceAreaGrid.precision(accuracy: 20, wanted: .neighbourhood), .neighbourhood, "No finer than the reader chose")
        XCTAssertEqual(PlaceAreaGrid.precision(accuracy: 2_000, wanted: .neighbourhood), .city)
        XCTAssertEqual(PlaceAreaGrid.precision(accuracy: 20_000, wanted: .spot), .region, "Reduced accuracy gives a broad area")
        XCTAssertNil(PlaceAreaGrid.precision(accuracy: 80_000, wanted: .neighbourhood))
        XCTAssertNil(PlaceAreaGrid.precision(accuracy: -1, wanted: .neighbourhood))
        XCTAssertNil(PlaceAreaGrid.precision(accuracy: .nan, wanted: .neighbourhood))
        for precision in ReadingArea.Precision.allCases {
            let cell = PlaceAreaGrid.cell(latitude: Self.kyoto.latitude, longitude: Self.kyoto.longitude, precision: precision)
            let again = PlaceAreaGrid.cell(latitude: Self.kyoto.latitude + 0.000_05, longitude: Self.kyoto.longitude + 0.000_05, precision: precision)
            XCTAssertEqual(cell.id, again.id, "A few metres away is the same cell")
            XCTAssertEqual(cell.latitude, again.latitude)
            let distance = OfflinePlaceNamer.distance(CLLocationCoordinate2D(latitude: cell.latitude, longitude: cell.longitude),
                                                      CLLocationCoordinate2D(latitude: Self.kyoto.latitude, longitude: Self.kyoto.longitude))
            XCTAssertLessThanOrEqual(distance, PlaceAreaGrid.radius(precision), "\(precision): the cell lies inside the radius it claims")
            XCTAssertTrue(cell.id.hasPrefix(String(precision.rawValue.prefix(1))))
        }
        // South and west of zero work the same way.
        let south = PlaceAreaGrid.cell(latitude: -33.8688, longitude: -70.6693, precision: .neighbourhood)
        XCTAssertEqual(south.latitude, -33.8688, accuracy: 0.01)
        XCTAssertEqual(south.longitude, -70.6693, accuracy: 0.01)
        // Nearby spot keeps a smaller rounded area.
        let rig = rig()
        rig.capture.setPrecision(.spot)
        read(rig, from: 0.10, pages: 1)
        rig.capture.stop()
        XCTAssertEqual(rig.locator.requests.count, 1)
        XCTAssertEqual(rig.journal.areas().first?.area.precision, .spot)
        XCTAssertEqual(rig.journal.areas().first?.area.radius, 150)
        XCTAssertEqual(rig.defaults.string(forKey: ReadingPlaceCapture.Keys.precision), "spot")
    }

    func testCheckpointsAndReturnVisitsKeepTheMostAccurateFixAndItsOriginalTime() throws {
        let rig = rig()
        let first = fix(rig, Self.kyoto, accuracy: 20)
        rig.locator.answer = { first }
        read(rig, from: 0.1, pages: 1)
        rig.locator.answer = { self.fix(rig, Self.kyoto, accuracy: 8, age: 5) }
        read(rig, from: 0.102, pages: 5)
        rig.capture.stop()
        let initialVisit = try XCTUnwrap(rig.journal.contents.visits.first)
        XCTAssertEqual(initialVisit.position, fix(rig, Self.kyoto, accuracy: 8, age: 5))

        rig.clock.now += 90
        rig.locator.answer = { self.fix(rig, Self.kyoto, accuracy: 8) }
        read(rig, from: 0.112, pages: 1)
        rig.capture.stop()
        XCTAssertEqual(rig.journal.contents.visits.map(\.id), [initialVisit.id])
        XCTAssertEqual(rig.journal.contents.visits.first?.position, initialVisit.position)

        rig.clock.now += 86_400
        rig.locator.answer = { self.fix(rig, Self.kyoto, accuracy: 3) }
        read(rig, from: 0.114, pages: 1)
        rig.capture.stop()
        XCTAssertEqual(rig.journal.contents.visits.count, 2)
        XCTAssertEqual(rig.journal.contents.visits.compactMap(\.areaID), [initialVisit.areaID, initialVisit.areaID].compactMap { $0 })
        XCTAssertEqual(rig.journal.contents.visits.last?.position, fix(rig, Self.kyoto, accuracy: 3))
    }

    func testReducedAccuracyKeepsThePositionIOSProvidedAndNamesFromTheRoundedArea() throws {
        let rig = rig()
        let fix = PlaceFix(latitude: Self.kyoto.latitude, longitude: Self.kyoto.longitude, accuracy: 3_200,
                           timestamp: rig.clock.now, isReducedAccuracy: true)
        rig.locator.answer = { fix }
        read(rig, from: 0.1, pages: 1)
        rig.capture.stop()
        let visit = try XCTUnwrap(rig.journal.contents.visits.first)
        XCTAssertEqual(visit.position, fix)
        XCTAssertEqual(visit.position?.isExact, false)
        XCTAssertTrue(rig.journal.contents.namingPositions().isEmpty)
        let area = try XCTUnwrap(rig.journal.areas().first?.area)
        let point = ReadingPlaceJournal.namingPoint(for: area, best: fix)
        XCTAssertEqual(area.precision, .city)
        XCTAssertEqual(point.coordinate.latitude, area.latitude)
        XCTAssertEqual(point.coordinate.longitude, area.longitude)
        XCTAssertEqual(point.uncertainty, area.radius)
    }

    func testMoreAccurateFixAcrossTownNeverReplacesTheVisitAreasPosition() throws {
        let shibuya = (latitude: 35.6580, longitude: 139.7016)
        let asakusa = (latitude: 35.7148, longitude: 139.7967)
        let rig = rig(at: shibuya, namer: { point, _ in
            AreaLabel(neighbourhood: point.longitude < 139.75 ? "Shibuya" : "Asakusa", city: "Tokyo", country: "Japan")
        })
        let first = fix(rig, shibuya, accuracy: 40)
        rig.locator.answer = { first }
        read(rig, from: 0.1, pages: 1)
        let original = try XCTUnwrap(rig.journal.contents.visits.first)
        let originalArea = try XCTUnwrap(original.areaID)
        rig.locator.answer = { self.fix(rig, asakusa, accuracy: 8) }
        read(rig, from: 0.102, pages: 5)
        rig.capture.stop()
        XCTAssertEqual(rig.locator.requests.count, 2)
        XCTAssertEqual(rig.journal.contents.visits.map(\.id), [original.id])
        XCTAssertEqual(rig.journal.contents.visits.first?.position, first)
        XCTAssertEqual(rig.journal.contents.visits.first?.areaID, originalArea)
        XCTAssertEqual(rig.journal.area(originalArea)?.title, "Shibuya, Tokyo")

        rig.clock.now += 90
        read(rig, from: 0.112, pages: 1)
        rig.capture.stop()
        XCTAssertEqual(rig.locator.requests.count, 3)
        XCTAssertEqual(rig.journal.contents.visits.map(\.id), [original.id])
        XCTAssertEqual(rig.journal.contents.visits.first?.position, first)
        XCTAssertEqual(rig.journal.contents.visits.first?.areaID, originalArea)
        XCTAssertEqual(rig.journal.area(originalArea)?.title, "Shibuya, Tokyo")
    }

    func testANameAlreadySavedSurvivesAnUnnameableBetterFix() throws {
        let rig = rig(namer: { _, accuracy in accuracy < 20 ? nil : AreaLabel(city: "Kyoto", country: "Japan") })
        read(rig, from: 0.1, pages: 1)
        let original = try XCTUnwrap(rig.journal.contents.visits.first)
        rig.locator.answer = { self.fix(rig, Self.kyoto, accuracy: 8) }
        read(rig, from: 0.102, pages: 5)
        rig.capture.stop()
        XCTAssertEqual(rig.locator.requests.count, 2)
        XCTAssertEqual(rig.journal.contents.visits.map(\.id), [original.id])
        XCTAssertEqual(rig.journal.contents.visits.first?.position?.accuracy, 8)
        XCTAssertEqual(rig.journal.areas().first?.area.title, "Kyoto")
    }

    // MARK: Listening and highlights

    func testListeningWithThePhoneLockedIsListenedWithNoPlaceAndAsksForNothing() {
        let rig = rig()
        // Narration starts at home, on screen.
        read(rig, from: 0.20, pages: 5, every: 30, size: 0.001, mode: .listened)
        XCTAssertEqual(rig.locator.requests.count, 2)
        // The phone locks; the narration goes on for forty minutes of travel.
        rig.clock.now += 5
        rig.capture.setActive(false)
        read(rig, from: 0.205, pages: 80, every: 30, size: 0.001, mode: .listened)
        XCTAssertEqual(rig.locator.requests.count, 2, "No location request is ever made while the app is not in front")
        // Back on screen in Tokyo, still playing.
        rig.clock.now += 5
        rig.locator.answer = { self.fix(rig, Self.tokyo) }
        rig.capture.setActive(true)
        read(rig, from: 0.285, pages: 3, every: 30, size: 0.001, mode: .listened)
        XCTAssertEqual(rig.locator.requests.count, 3, "A new checkpoint on return")
        rig.capture.stop()
        let visits = rig.journal.visits(for: "ferry")
        XCTAssertEqual(spans(visits), ["20.0–20.4 place", "20.5–28.4 no place", "28.5–28.7 place"],
                       "Only the two ends have places; the journey between them has none")
        XCTAssertTrue(visits.allSatisfy { $0.mode == .listened })
        XCTAssertNotEqual(visits[0].areaID, visits[2].areaID)
        XCTAssertEqual(rig.journal.areas().map { $0.area.label?.city }, ["Tokyo", "Kyoto"])
    }

    /// A sentence is a few ten-thousandths of a novel, so the first one heard after a lock starts
    /// where the visit at home ended. Opening the journal again took it for the rest of that visit
    /// and gave the whole journey the last place.
    func testWhatWasHeardWithThePhoneLockedKeepsNoPlaceWhenTheJournalIsOpenedAgain() throws {
        let directory = ReadingPlaceJournal.directory(in: try temporaryFolder("LeafPlaces"))
        let rig = rig(journal: ReadingPlaceJournal(directory: directory))
        rig.capture.noteEdition(PlaceEdition(fingerprint: "ferry", title: "Night Ferry", author: "", format: .epub))
        read(rig, from: 0.20, pages: 10, every: 8, size: 0.000_2, mode: .listened)
        rig.capture.setActive(false)
        rig.clock.now += 8
        read(rig, from: 0.202, pages: 190, every: 8, size: 0.000_2, mode: .listened)
        rig.capture.setActive(true)
        rig.capture.stop()
        let expected = ["20.0–20.2 place", "20.2–24.0 no place"]
        XCTAssertEqual(spans(rig.journal.visits(for: "ferry")), expected)
        XCTAssertEqual(rig.locator.requests.count, 1)

        // Opened again, twice, and restored from a recovery copy on another device.
        let reopened = ReadingPlaceJournal(directory: directory)
        XCTAssertEqual(spans(reopened.visits(for: "ferry")), expected, "The place before the lock is not the journey's")
        XCTAssertEqual(reopened.foldedOnOpening, 0)
        reopened.reload()
        XCTAssertEqual(spans(reopened.visits(for: "ferry")), expected)
        let copy = try reopened.recoveryCopy(device: UUID(), now: rig.clock.now)
        let carried = try JSONDecoder().decode(ReadingPlacesRecoveryCopy.self, from: JSONEncoder().encode(copy))
        let restored = ReadingPlaceJournal()
        try restored.restore(carried, localDevice: UUID())
        XCTAssertEqual(spans(restored.visits(for: "ferry")), expected)

        // Records without the mark, from before Leaf kept it, open and fold as they did.
        var older = reopened.contents
        for index in older.visits.indices { older.visits[index].inBackground = nil }
        let data = try JSONEncoder().encode(older)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("inBackground"))
        older = try JSONDecoder().decode(ReadingPlaceJournal.Contents.self, from: data)
        XCTAssertTrue(older.mergeResumedVisits())
        XCTAssertEqual(spans(older.visits), ["20.0–24.0 place"])
    }

    /// Back at the same place, listening on: still one visit there for that part of the book
    /// (#203). Somewhere else, the journey keeps no place. A pause in the background, and more
    /// heard in front without a fix, do not hand the journey to the place before it either.
    func testListeningOnAfterALockJoinsOnlyWhenAFixSaysTheSamePlace() throws {
        func journey(returningTo place: (latitude: Double, longitude: Double)?) throws -> ReadingPlaceJournal {
            let directory = ReadingPlaceJournal.directory(in: try temporaryFolder("LeafPlaces"))
            let rig = rig(journal: ReadingPlaceJournal(directory: directory))
            read(rig, from: 0.20, pages: 5, every: 8, size: 0.000_2, mode: .listened)
            rig.capture.setActive(false)
            rig.clock.now += 8
            read(rig, from: 0.201, pages: 20, every: 8, size: 0.000_2, mode: .listened)
            rig.capture.stop()
            read(rig, from: 0.205, pages: 20, every: 8, size: 0.000_2, mode: .listened)
            rig.locator.answer = { place.map { self.fix(rig, $0) } }
            rig.capture.setActive(true)
            rig.clock.now += 8
            read(rig, from: 0.209, pages: 5, every: 8, size: 0.000_2, mode: .listened)
            rig.capture.stop()
            return ReadingPlaceJournal(directory: directory)
        }
        XCTAssertEqual(spans(try journey(returningTo: Self.kyoto).visits(for: "ferry")), ["20.0–21.0 place"])
        XCTAssertEqual(spans(try journey(returningTo: Self.tokyo).visits(for: "ferry")), ["20.0–20.1 place", "20.1–20.9 no place", "20.9–21.0 place"])
        XCTAssertEqual(spans(try journey(returningTo: nil).visits(for: "ferry")), ["20.0–20.1 place", "20.1–21.0 no place"])
    }

    func testReadingAndListeningAreSeparateVisitsOfTheSamePages() {
        let rig = rig()
        read(rig, from: 0.30, pages: 2)
        rig.clock.now += 10
        read(rig, from: 0.30, pages: 3, mode: .listened)
        rig.capture.stop()
        let visits = rig.journal.visits(for: "ferry")
        XCTAssertEqual(visits.map(\.mode), [.read, .listened])
        XCTAssertEqual(rig.locator.requests.count, 1, "The second mode starts within a minute of the fix and uses it")
        XCTAssertEqual(Set(visits.compactMap(\.areaID)).count, 1)
    }

    func testAHighlightJoinsTheVisitItWasMadeInAndNothingElseDoes() throws {
        let rig = rig()
        let before = UUID(), during = UUID(), later = UUID(), other = UUID()
        rig.capture.highlightCreated(before, edition: "ferry", fraction: 0.10)
        // Five minutes in one place: mapped from 10.0 % to 10.8 %, then on to 12.0 %.
        read(rig, from: 0.10, pages: 11)
        rig.capture.highlightCreated(during, edition: "ferry", fraction: 0.104)
        rig.capture.highlightCreated(later, edition: "ferry", fraction: 0.119)
        rig.capture.highlightCreated(other, edition: "garden", fraction: 0.104)
        var visits = rig.journal.visits(for: "ferry")
        XCTAssertEqual(spans(visits), ["10.0–12.0 place"])
        XCTAssertEqual(visits[0].highlightIDs, [during, later], "Made in the sitting, after its fix")
        // Ten minutes later the next checkpoint proves the stretch, and the highlight with it.
        read(rig, from: 0.12, pages: 16)
        rig.capture.stop()
        visits = rig.journal.visits(for: "ferry")
        XCTAssertEqual(spans(visits), ["10.0–15.0 place"])
        XCTAssertEqual(visits[0].highlightIDs, [during, later])
        XCTAssertEqual(rig.journal.books(at: rig.journal.areas().map(\.id)).first?.highlightCount, 2)
        // A highlight made after the sitting, an edit, or one from another device adds nothing.
        rig.capture.highlightCreated(UUID(), edition: "ferry", fraction: 0.104)
        XCTAssertEqual(rig.journal.visits(for: "ferry").flatMap(\.highlightIDs), [during, later])
        // Removing a highlight removes its link, even with recording paused.
        rig.capture.setPaused(true)
        rig.capture.highlightRemoved(during)
        XCTAssertEqual(rig.journal.visits(for: "ferry").flatMap(\.highlightIDs), [later])
    }

    func testFinishedHereNeedsAFixTakenOnTheLastPage() {
        // Three minutes after the last fix, the reader turns to the last page.
        var rig = rig()
        read(rig, from: 0.95, pages: 11, size: 0.004)
        XCTAssertEqual(rig.locator.requests.count, 2)
        rig.clock.now += 30
        rig.capture.activity(edition: "ferry", mode: .read, at: at(1), finishing: true)
        XCTAssertEqual(rig.locator.requests.count, 3, "The end of the book asks once, inside the ten minutes")
        rig.capture.stop()
        var visits = rig.journal.visits(for: "ferry")
        XCTAssertEqual(spans(visits), ["95.0–100.0 place"])
        XCTAssertEqual(visits.map(\.finishedHere), [true])

        // The same, but that request fails: no place for the last page, so no Finished here.
        rig = self.rig()
        read(rig, from: 0.95, pages: 11, size: 0.004)
        rig.clock.now += 30
        rig.locator.answer = { nil }
        rig.capture.activity(edition: "ferry", mode: .read, at: at(1), finishing: true)
        rig.capture.stop()
        visits = rig.journal.visits(for: "ferry")
        XCTAssertEqual(spans(visits), ["95.0–100.0 place"])
        XCTAssertEqual(visits.map(\.finishedHere), [false])

        // The budget still holds: with five requests in the half hour, the end asks for nothing.
        rig = self.rig()
        for turn in 0..<5 { rig.capture.activity(edition: "book\(turn)", mode: .read, at: at(0.5)); rig.clock.now += 61 }
        XCTAssertEqual(rig.locator.requests.count, 5)
        rig.capture.activity(edition: "ferry", mode: .read, at: at(0.99)); rig.clock.now += 61
        rig.capture.activity(edition: "ferry", mode: .read, at: at(1), finishing: true)
        rig.capture.stop()
        XCTAssertEqual(rig.locator.requests.count, 5)
        XCTAssertFalse(rig.journal.visits(for: "ferry").contains(where: \.finishedHere))

        // Reaching the end while listening finishes nothing, and Finished by hand never reaches capture at all.
        rig = self.rig()
        read(rig, from: 0.99, pages: 2, size: 0.005, mode: .listened)
        rig.capture.activity(edition: "ferry", mode: .listened, at: at(1), finishing: true)
        rig.capture.stop()
        XCTAssertFalse(rig.journal.visits(for: "ferry").contains(where: \.finishedHere))
    }

    // MARK: The reader's switches

    func testDeletingHistoryDropsAnInFlightFix() throws {
        let rig = rig(at: nil)
        read(rig, from: 0.10, pages: 1)
        let oldFix = try XCTUnwrap(rig.locator.waiting.first)
        rig.capture.finishBeforeHistoryChange()
        XCTAssertTrue(rig.journal.deleteHistory(edition: "ferry"))

        read(rig, from: 0.30, pages: 1)
        XCTAssertEqual(rig.locator.requests.count, 2)
        oldFix(fix(rig, Self.kyoto))
        XCTAssertTrue(rig.journal.visits(for: "ferry").isEmpty)

        let freshFix = try XCTUnwrap(rig.locator.waiting.last)
        freshFix(fix(rig, Self.tokyo))
        XCTAssertEqual(rig.journal.areas().map(\.area.title), ["Tokyo"])
    }

    func testOffPausedOrWithoutPermissionNothingIsAskedOrWritten() {
        // Off: a fresh device.
        var rig = rig(enabled: false)
        rig.locator.authorization = .notDetermined
        read(rig, from: 0.10, pages: 5)
        rig.capture.highlightCreated(UUID(), edition: "ferry", fraction: 0.1)
        rig.capture.stop()
        XCTAssertEqual(rig.locator.requests.count, 0)
        XCTAssertEqual(rig.locator.permissionRequests, 0, "Nothing asks for location before the reader turns this on")
        XCTAssertEqual(rig.journal.contents, ReadingPlaceJournal.Contents())
        // Turning it on is what asks. Until the answer, nothing is recorded.
        rig.capture.setEnabled(true)
        XCTAssertEqual(rig.locator.permissionRequests, 1)
        XCTAssertFalse(rig.capture.isRecording)
        read(rig, from: 0.10, pages: 2)
        XCTAssertEqual(rig.locator.requests.count, 0)
        XCTAssertTrue(rig.journal.contents.visits.isEmpty)
        rig.locator.setAuthorization(.allowed)
        XCTAssertTrue(rig.capture.isRecording)
        read(rig, from: 0.10, pages: 2)
        XCTAssertEqual(rig.locator.requests.count, 1)
        // Denied later: recording stops, and what was recorded stays.
        rig.locator.setAuthorization(.denied)
        let kept = rig.journal.contents
        XCTAssertEqual(kept.visits.count, 1)
        rig.clock.now += 600
        read(rig, from: 0.20, pages: 3)
        XCTAssertEqual(rig.locator.requests.count, 1)
        XCTAssertEqual(rig.journal.contents, kept)
        XCTAssertTrue(rig.defaults.bool(forKey: ReadingPlaceCapture.Keys.enabled))
        // Already allowed: turning it on asks for nothing again.
        rig = self.rig(enabled: false)
        rig.capture.setEnabled(true)
        XCTAssertEqual(rig.locator.permissionRequests, 0)
        XCTAssertTrue(rig.capture.isRecording)
    }

    /// The switch came back with a phone backup, or iOS forgot its privacy answers: the switch is
    /// on and nobody was ever asked. Starting to read asks, once, and never from the background.
    func testASwitchThatIsOnWithoutAnAnswerAsksWhenReadingStarts() {
        let rig = rig()
        rig.locator.setAuthorization(.notDetermined)
        XCTAssertEqual(rig.locator.permissionRequests, 0, "Opening Leaf asks for nothing")
        rig.capture.setPaused(true)
        rig.capture.readingStarts()
        rig.capture.setPaused(false)
        rig.capture.setActive(false)
        rig.capture.readingStarts()
        XCTAssertEqual(rig.locator.permissionRequests, 0, "Not while paused, and not while Leaf is not in front")
        rig.capture.setActive(true)
        for _ in 0..<3 { rig.capture.readingStarts() }
        XCTAssertEqual(rig.locator.permissionRequests, 1, "One question, however many pages are turned")
        XCTAssertFalse(rig.capture.isRecording)
        rig.locator.setAuthorization(.allowed)
        rig.capture.readingStarts()
        read(rig, from: 0.10, pages: 2)
        XCTAssertEqual(rig.locator.requests.count, 1)
        XCTAssertEqual(rig.journal.areas().count, 1)
        // "Allow Once" runs out: the next reading asks again. An answer of no is never asked again.
        rig.locator.setAuthorization(.notDetermined)
        rig.capture.readingStarts()
        XCTAssertEqual(rig.locator.permissionRequests, 2)
        rig.locator.setAuthorization(.denied)
        rig.capture.readingStarts()
        XCTAssertEqual(rig.locator.permissionRequests, 2)
        // Off: never.
        let off = self.rig(enabled: false)
        off.locator.setAuthorization(.notDetermined)
        off.capture.readingStarts()
        XCTAssertEqual(off.locator.permissionRequests, 0)
        // Turning it on asks by itself, and reading behind the question does not ask twice.
        off.capture.setEnabled(true)
        off.capture.readingStarts()
        XCTAssertEqual(off.locator.permissionRequests, 1)
    }

    /// What iOS shows with the question, and how the setup screen describes the two sizes.
    func testTheLocationQuestionAndTheSizesSayWhatHappens() {
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "NSLocationWhenInUseUsageDescription") as? String,
                       "Leaf saves the position and time iOS provides while you read or listen, including exact positions when Precise Location is on. The map shows rounded areas. With recovery copy on, these positions and times are copied to your private iCloud Drive folder when available.")
        XCTAssertEqual(PlaceAreaGrid.edge(.neighbourhood), 1_000, accuracy: 0.001)
        XCTAssertEqual(PlaceAreaGrid.edge(.spot), 200, accuracy: 0.001)
        // "Up to five times per half hour"; a steady hour makes seven checks.
        let rig = rig()
        read(rig, from: 0.10, pages: 120)
        XCTAssertEqual(rig.locator.requests.count, 7)
        let times = rig.locator.requests
        for start in times { XCTAssertLessThanOrEqual(times.filter { $0 >= start && $0 < start + 1_800 }.count, 5) }
    }

    func testPausingDropsAFixInFlightAndResumingIsExplicit() {
        let rig = rig(at: nil)
        read(rig, from: 0.10, pages: 3)
        XCTAssertEqual(rig.locator.waiting.count, 1, "The first request is still out")
        rig.capture.setPaused(true)
        XCTAssertEqual(rig.locator.cancels, 1)
        let paused = rig.journal.contents
        XCTAssertEqual(spans(paused.visits), ["10.0–10.4 no place"], "What was read before the pause is kept")
        // The fix arrives anyway: it belongs to nothing now.
        rig.locator.waiting[0](fix(rig, Self.kyoto))
        read(rig, from: 0.11, pages: 5)
        rig.capture.highlightCreated(UUID(), edition: "ferry", fraction: 0.11)
        XCTAssertEqual(rig.journal.contents, paused, "Paused: no new entries")
        XCTAssertEqual(rig.locator.requests.count, 1, "Paused: no requests")
        XCTAssertTrue(rig.defaults.bool(forKey: ReadingPlaceCapture.Keys.paused))
        // A relaunch stays paused; only the reader resumes.
        let relaunched = ReadingPlaceCapture(journal: rig.journal, locator: rig.locator, defaults: rig.defaults, clock: { rig.clock.now }, observesApp: false)
        XCTAssertTrue(relaunched.isPaused)
        XCTAssertFalse(relaunched.isRecording)
        rig.capture.setPaused(false)
        rig.locator.answer = { self.fix(rig, Self.kyoto) }
        read(rig, from: 0.12, pages: 2)
        XCTAssertEqual(rig.locator.requests.count, 2)
        rig.capture.stop()
        XCTAssertEqual(rig.journal.areas().count, 1)
    }

    func testAFixThatArrivesAfterAnotherBookALockOrLeavingIsDropped() {
        let rig = rig(at: nil)
        read(rig, "ferry", from: 0.10, pages: 2)
        // Another book before the answer.
        rig.clock.now += 5
        read(rig, "garden", from: 0.40, pages: 2)
        XCTAssertEqual(rig.locator.waiting.count, 2)
        rig.locator.waiting[0](fix(rig, Self.kyoto))
        XCTAssertTrue(rig.journal.contents.areas.isEmpty, "The first book's answer is not the second book's place")
        // The phone locks before the second answer.
        rig.capture.setActive(false)
        rig.locator.waiting[1](fix(rig, Self.kyoto))
        rig.capture.setActive(true)
        // The reader is closed before a third.
        read(rig, "garden", from: 0.41, pages: 2)
        rig.capture.stop()
        rig.locator.waiting[2](fix(rig, Self.kyoto))
        XCTAssertTrue(rig.journal.contents.areas.isEmpty)
        XCTAssertTrue(rig.journal.contents.visits.allSatisfy { $0.areaID == nil })
        XCTAssertEqual(rig.journal.contents.visits.count, 3)
        // An answer in time, while the reader has read on, places the page they are on now.
        read(rig, "garden", from: 0.50, pages: 3)
        rig.locator.waiting[3](fix(rig, Self.kyoto))
        rig.capture.stop()
        XCTAssertEqual(spans(rig.journal.visits(for: "garden").suffix(2)), ["50.0–50.4 no place", "50.4–50.4 place"])
    }

    func testAfterALockThePlaceSeenBeforeItIsNotAssumed() {
        let rig = rig()
        read(rig, from: 0.10, pages: 1)
        // Ten seconds with the phone locked, and it is somewhere else.
        rig.capture.setActive(false)
        rig.clock.now += 10
        rig.locator.answer = { self.fix(rig, Self.tokyo) }
        rig.capture.setActive(true)
        rig.clock.now += 5
        read(rig, from: 0.102, pages: 1)
        rig.capture.stop()
        XCTAssertEqual(rig.locator.requests.count, 2, "Reading on after a lock asks again, however recent the last fix")
        XCTAssertEqual(rig.journal.areas().map { $0.area.label?.city }, ["Tokyo", "Kyoto"])
        XCTAssertEqual(spans(rig.journal.visits(for: "ferry")), ["10.0–10.0 place", "10.2–10.2 place"])
    }

    func testTheBooksTitleAndOutlineAreWrittenWithItsFirstVisitAndItsPosition() throws {
        let directory = ReadingPlaceJournal.directory(in: try temporaryFolder("LeafPlaces"))
        let rig = rig(journal: ReadingPlaceJournal(directory: directory))
        let edition = PlaceEdition(fingerprint: "ferry", title: "夜航船", author: "张岱", format: .epub,
                                   chapters: [PlaceChapter(id: "c0", label: "卷一", start: 0), PlaceChapter(id: "c1", label: "卷二", start: 0.1)])
        rig.capture.noteEdition(edition)
        XCTAssertNil(rig.journal.edition("ferry"), "Nothing is written about a book until a visit to it is")
        read(rig, from: 0.10, pages: 2)
        rig.capture.stop()
        XCTAssertEqual(rig.journal.edition("ferry"), edition)
        XCTAssertEqual(rig.journal.visits(for: "ferry").first?.day, LocalDay(rig.clock.now))
        let stored = try JSONDecoder().decode(ReadingPlaceJournal.Contents.self, from: Data(contentsOf: directory.appendingPathComponent("journal.json")))
        let visit = try XCTUnwrap(stored.visits.first)
        XCTAssertEqual(visit.position, PlaceFix(latitude: Self.kyoto.latitude, longitude: Self.kyoto.longitude,
                                                 accuracy: 20, timestamp: rig.clock.now - 30))
        let cell = PlaceAreaGrid.cell(latitude: Self.kyoto.latitude, longitude: Self.kyoto.longitude, precision: .neighbourhood)
        let area = try XCTUnwrap(visit.areaID.flatMap { stored.areas[$0] })
        XCTAssertEqual(area.id, cell.id)
        XCTAssertEqual(area.latitude, cell.latitude)
        XCTAssertEqual(area.longitude, cell.longitude)
        XCTAssertEqual(area.radius, PlaceAreaGrid.radius(.neighbourhood))
    }
}
