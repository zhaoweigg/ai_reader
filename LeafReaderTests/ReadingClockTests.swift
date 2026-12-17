import Combine
import XCTest
@testable import LeafReader

/// A history that keeps what the clock writes, with its gates set by the test.
@MainActor
final class RecordingHistory: ReadingHistoryWriting {
    let install = UUID()
    var epoch = 0
    var enabled = true, paused = false, leftOut: Set<String> = []
    private let subject = PassthroughSubject<Void, Never>()
    var changes: AnyPublisher<Void, Never> { subject.eraseToAnyPublisher() }
    private(set) var spans: [ReadingSpan] = []
    private(set) var checkpoints: [ReadingSpan] = []
    private(set) var cards: [HistoryBookCard] = []
    private(set) var finishes: [(book: String, kind: FinishEvent.Kind)] = []

    func records(_ book: String?) -> Bool { enabled && !paused && !(book.map(leftOut.contains) ?? false) }
    func noteBook(_ card: HistoryBookCard) { cards.append(card) }
    func checkpoint(_ open: ReadingSpan, epoch: Int) { if epoch == self.epoch { checkpoints.append(open) } }
    func close(_ span: ReadingSpan, epoch: Int) { if epoch == self.epoch { spans.append(span) } }
    func logFinish(book: String, kind: FinishEvent.Kind, at: Date, zone: TimeZone) { finishes.append((book, kind)) }
    func beginQuestion(_ record: QuestionRecord) -> Bool { false }
    func updateQuestion(_ id: UUID, epoch: Int, _ change: (inout QuestionRecord) -> Void) {}
    func noteRecap(book: String?, day: LocalDay, epoch: Int) {}
    func changed() { subject.send() }
    func clear() { spans = []; checkpoints = []; epoch += 1; subject.send() }
}

/// Reading statistics, the clock: confirmed reading, actual listening, sittings, midnight and the gates.
/// Time is injected; `shown` applies the counting rule (plan section 3.3) to what was stored.
@MainActor
final class ReadingClockTests: XCTestCase {
    private var steady = 1_000.0
    private var wall = Date(timeIntervalSince1970: 1_797_000_000)
    private var zone = TimeZone(identifier: "America/Los_Angeles")!
    private var history: RecordingHistory!
    private var clock: ReadingClock!
    private let card = HistoryBookCard(fingerprint: "night-ferry", title: "Night Ferry", author: "A", format: .epub,
                                       language: nil, firstRecorded: LocalDay(year: 2026, month: 12, day: 16), startedHere: false)

    override func setUp() async throws {
        history = RecordingHistory()
        clock = ReadingClock(store: history) { [unowned self] in ClockTime(steady: steady, wall: wall, zone: zone) }
    }
    private func advance(_ seconds: Double) { steady += seconds; wall = wall.addingTimeInterval(seconds) }
    private func at(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone
        wall = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }
    private func place(_ progress: Double) -> HistoryPlace { HistoryPlace(progress: progress, locator: nil, page: nil) }
    /// Reads `pages` pages of `seconds` each.
    private func read(_ pages: Int, of seconds: Double) {
        for index in 0..<pages { advance(seconds); clock.turned(to: place(Double(index + 1) / 100)) }
    }

    /// The counting rule: a read span shows its seconds minus the part of each quiet interval over the cap,
    /// minus Ask Leaf time, plus the bounded last page. A listened span shows its seconds.
    private func shown(_ span: ReadingSpan, rule: HistoryRule = HistoryRule()) -> Double {
        guard span.mode == .read else { return span.seconds }
        let over = span.quiet.reduce(0) { $0 + max(0, $1.length - rule.pageCapSeconds) }
        var last = 0.0
        if let page = span.lastPage, [.closed, .background].contains(span.end), page.sittingTurns >= rule.lastPageMinimumTurns {
            last = min(page.visibleSeconds, rule.pageCapSeconds, page.medianPageSeconds ?? 0)
        }
        return span.seconds - over - span.askLeafSeconds + last
    }
    /// Minutes by mode and day, each cell rounded once.
    private func minutes(_ mode: HistoryMode, on day: LocalDay? = nil) -> Int {
        Int((history.spans.filter { $0.mode == mode && (day == nil || $0.day == day) }.reduce(0) { $0 + shown($1) } / 60).rounded())
    }

    // MARK: The checks before it ships

    func testOpeningSearchingAndLeavingEarnsNothing() {
        clock.opened(card, at: place(0.4))
        advance(40); clock.jumped()           // a search result
        advance(20); clock.closed()
        XCTAssertEqual(history.spans.reduce(0) { $0 + shown($1) }, 0)
        XCTAssertTrue(history.spans.isEmpty, "Nothing worth a record: \(history.spans)")
        XCTAssertEqual(history.cards.map(\.fingerprint), ["night-ferry"])
    }

    func testATurnAtSixtySecondsThenThirtyMinutesOpenIsOneMinute() {
        clock.opened(card, at: place(0.4))
        advance(60); clock.turned(to: place(0.41))
        advance(30 * 60); clock.closed()
        XCTAssertEqual(history.spans.count, 1)
        XCTAssertEqual(history.spans[0].seconds, 60)
        XCTAssertNil(history.spans[0].lastPage, "A page left past the idle limit is not a last page")
        XCTAssertEqual(minutes(.read), 1)
    }

    func testTenMinutesReadThenFiveListenedAtDoubleSpeedIsFifteen() {
        clock.opened(card, at: place(0.1))
        read(10, of: 60)
        clock.listen(.speaking, at: nil)
        // Double speed covers more text, not more time: ten spoken stretches over five minutes.
        for _ in 0..<10 { advance(30); clock.spoke(at: place(0.3)) }
        clock.listen(.paused, at: nil)
        clock.closed()
        XCTAssertEqual(minutes(.read), 10)
        XCTAssertEqual(minutes(.listened), 5)
        XCTAssertEqual(history.spans.map(\.end), [.listenStarted, .listenStopped])
        XCTAssertEqual(Set(history.spans.map(\.sitting)).count, 1, "One sitting")
    }

    func testPlaybackFrom2358To0003IsTwoMinutesYesterdayAndThreeTodayInOneSitting() {
        at(2026, 12, 16, 23, 58)
        clock.opened(card, at: place(0.2))
        clock.listen(.speaking, at: nil)
        for _ in 0..<10 { advance(30); clock.spoke(at: place(0.25)) }
        clock.listen(.paused, at: nil)
        let days = history.spans.map(\.day)
        XCTAssertEqual(days, [LocalDay(year: 2026, month: 12, day: 16), LocalDay(year: 2026, month: 12, day: 17)])
        XCTAssertEqual(history.spans.map(\.end), [.midnight, .listenStopped])
        XCTAssertEqual(history.spans[0].seconds, 120, accuracy: 0.001)
        XCTAssertEqual(history.spans[1].seconds, 180, accuracy: 0.001)
        XCTAssertEqual(Set(history.spans.map(\.sitting)).count, 1)
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone
        XCTAssertEqual(calendar.dateComponents([.hour, .minute], from: history.spans[1].start), DateComponents(hour: 0, minute: 0))
    }

    func testClosingTenSecondsAfterTheLastTurnWithAOneMinuteMiddleCountsTenSecondsAtMost() {
        clock.opened(card, at: place(0.1))
        read(4, of: 60)
        advance(10); clock.closed()
        let span = history.spans[0]
        XCTAssertEqual(span.lastPage, LastPage(visibleSeconds: 10, sittingTurns: 4, medianPageSeconds: 60))
        XCTAssertEqual(shown(span), 250, accuracy: 0.001)
    }

    func testAManualFinishAndItsUndoAreTwoEventsAndNoMinutes() throws {
        let root = try temporaryFolder()
        var book = Book(id: UUID(), title: "Night Ferry", author: "A", fileName: "n.epub", format: .epub, fingerprint: "night-ferry")
        book.progress = 0.4; book.lastOpenedAt = Date()
        let disk = try LibraryDisk(root: root)
        try disk.save([book])
        try Data().write(to: root.appendingPathComponent(".continue-reading-v1"))
        let library = LibraryStore(root: root, seedSamples: false)
        library.clock = clock
        let undo = try XCTUnwrap(library.markFinished(book.id))
        library.undo(undo)
        library.markFinished(book.id); library.readAgain(book.id)
        XCTAssertEqual(history.finishes.map(\.kind), [.byHand, .undone, .byHand, .readAgain])
        XCTAssertTrue(history.spans.isEmpty)
        // Turned off: nothing is logged.
        history.enabled = false
        library.markFinished(book.id)
        XCTAssertEqual(history.finishes.count, 4)
    }

    func testAHalfReadBookIsFirstRecordedAndGetsNoMinutesForEarlierReading() {
        var book = Book(id: UUID(), title: "Night Ferry", author: "A", fileName: "n.epub", format: .epub, fingerprint: "night-ferry")
        book.progress = 0.5; book.lastReadAt = Date(timeIntervalSince1970: 1_700_000_000)
        let today = LocalDay(year: 2026, month: 12, day: 16)
        let card = ReadingClock.card(for: book, on: today)
        XCTAssertFalse(card.startedHere)
        XCTAssertEqual(card.firstRecorded, today)
        clock.opened(card, at: place(0.5)); advance(1); clock.closed()
        XCTAssertTrue(history.spans.isEmpty)
        var fresh = book; fresh.progress = 0; fresh.lastReadAt = nil
        XCTAssertTrue(ReadingClock.card(for: fresh, on: today).startedHere)
    }

    // MARK: Reading

    func testAJumpDropsTheOpenPageAndClosesTheSpan() {
        clock.opened(card, at: place(0.1))
        read(3, of: 30)
        advance(50); clock.jumped()
        read(2, of: 40)
        clock.closed()
        XCTAssertEqual(history.spans.map(\.end), [.jump, .closed])
        XCTAssertEqual(history.spans[0].seconds, 90)
        XCTAssertNil(history.spans[0].lastPage, "A jump never leaves a last page")
        XCTAssertNil(history.spans[1].from, "Where a jump lands is not known")
        XCTAssertEqual(history.spans[1].seconds, 80)
    }

    func testACoveringSheetAndBeingInactiveStopThePageClock() {
        clock.opened(card, at: place(0.1))
        advance(20); clock.setCovered(true)
        advance(600); clock.setCovered(false)
        advance(10); clock.setActive(false)
        advance(100); clock.setActive(true)
        advance(10); clock.turned(to: place(0.2))
        XCTAssertEqual(history.checkpoints.last?.seconds ?? -1, 40, accuracy: 0.001)
        XCTAssertEqual(history.checkpoints.last?.quiet, [])
    }

    func testTimeWithAskLeafOpenIsKeptApartAndCountsNothing() {
        clock.opened(card, at: place(0.1))
        read(3, of: 60)
        clock.setAskLeafOpen(true)
        read(2, of: 30)
        clock.setAskLeafOpen(false)
        read(1, of: 60)
        clock.closed()
        let span = history.spans[0]
        XCTAssertEqual(span.seconds, 300)
        XCTAssertEqual(span.askLeafSeconds, 60)
        XCTAssertEqual(span.turns, 6)
        XCTAssertEqual(shown(span), 240, accuracy: 0.001)
    }

    func testALongPageIsAQuietIntervalCappedWhenShown() {
        clock.opened(card, at: place(0.1))
        read(2, of: 60)
        advance(250); clock.turned(to: place(0.3))
        clock.closed()
        let span = history.spans[0]
        XCTAssertEqual(span.quiet, [QuietInterval(offset: 120, length: 250)])
        XCTAssertEqual(shown(span), 300, accuracy: 0.001)
        XCTAssertEqual(shown(span, rule: HistoryRule(pageCapSeconds: 240)), 360, accuracy: 0.001, "The cap is applied when shown")
    }

    func testATurnAfterFiveQuietMinutesStartsANewSittingWithThatPage() {
        clock.opened(card, at: place(0.1))
        read(3, of: 60)
        advance(400); clock.turned(to: place(0.5))
        clock.closed()
        XCTAssertEqual(history.spans.map(\.end), [.idle, .closed])
        XCTAssertNil(history.spans[0].lastPage)
        XCTAssertNotEqual(history.spans[0].sitting, history.spans[1].sitting)
        XCTAssertEqual(history.spans[1].seconds, 400)
        XCTAssertEqual(history.spans[1].quiet.map(\.length), [400])
    }

    func testBackgroundEndsReadingWithTheOpenPageAndReturningStartsAPage() {
        clock.opened(card, at: place(0.1))
        read(3, of: 60)
        advance(15); clock.setActive(false); clock.enteredBackground()
        XCTAssertEqual(history.spans.last?.end, .background)
        XCTAssertEqual(history.spans.last?.lastPage?.visibleSeconds, 15)
        advance(30); clock.setActive(true)
        advance(45); clock.turned(to: place(0.5))
        clock.closed()
        XCTAssertEqual(history.spans.count, 2)
        XCTAssertEqual(history.spans[1].seconds, 45)
        XCTAssertEqual(history.spans[0].sitting, history.spans[1].sitting, "Back within five minutes: the same sitting")
    }

    func testAnotherBookEndsTheSitting() {
        clock.opened(card, at: place(0.1))
        read(3, of: 60)
        var other = card; other.fingerprint = "garden-notes"
        advance(5); clock.opened(other, at: nil)
        read(1, of: 30); clock.closed()
        XCTAssertEqual(history.spans.map(\.book), ["night-ferry", "garden-notes"])
        XCTAssertNotEqual(history.spans[0].sitting, history.spans[1].sitting)
        XCTAssertEqual(history.spans[0].end, .closed)
    }

    // MARK: Listening

    func testAShortPassageChangeKeepsOneSpanAndEarnsNothing() {
        clock.opened(card, at: place(0.1))
        clock.listen(.speaking, at: nil)
        advance(60); clock.spoke(at: place(0.11))
        clock.listen(.loading, at: nil)
        advance(3); clock.listen(.speaking, at: nil)
        advance(60); clock.spoke(at: place(0.12))
        clock.listen(.loading, at: nil)
        advance(8); clock.listen(.speaking, at: nil)       // too long: a new span
        advance(30); clock.listen(.paused, at: nil)
        XCTAssertEqual(history.spans.map(\.seconds), [120, 30])
        XCTAssertEqual(history.spans.map(\.end), [.listenStopped, .listenStopped])
    }

    func testTurnsWhileSpeakingAreIgnoredAndPausingStartsReadingAgain() {
        clock.opened(card, at: place(0.1))
        read(1, of: 40)
        clock.listen(.speaking, at: nil)
        advance(60); clock.turned(to: place(0.2)); clock.spoke(at: place(0.2))
        clock.listen(.paused, at: nil)
        advance(30); clock.turned(to: place(0.3))
        clock.closed()
        XCTAssertEqual(history.spans.map(\.mode), [.read, .listened, .read])
        XCTAssertEqual(history.spans.map(\.seconds), [40, 60, 30])
        XCTAssertEqual(history.spans[1].turns, 0)
    }

    func testListeningGoesOnInTheBackgroundWithCheckpoints() {
        clock.opened(card, at: place(0.1))
        clock.listen(.speaking, at: nil)
        advance(20); clock.setActive(false); clock.enteredBackground()
        for _ in 0..<6 { advance(30); clock.spoke(at: place(0.2)) }
        clock.listen(.paused, at: nil)
        XCTAssertEqual(history.spans.map(\.seconds), [200])
        XCTAssertGreaterThanOrEqual(history.checkpoints.count, 2, "Checkpoints while locked")
    }

    func testANarrationJumpClosesTheSpanAndSpeechGoesOnInANewOne() {
        clock.opened(card, at: place(0.1))
        clock.listen(.speaking, at: nil)
        advance(50); clock.listenJumped()
        advance(20); clock.listen(.paused, at: nil)
        XCTAssertEqual(history.spans.map(\.seconds), [50, 20])
    }

    // MARK: Gates

    func testNothingIsRecordedWhileOffPausedOrLeftOut() {
        history.enabled = false
        clock.opened(card, at: place(0.1)); read(3, of: 60); clock.closed()
        history.enabled = true; history.leftOut = ["night-ferry"]
        clock.opened(card, at: place(0.1)); read(3, of: 60); clock.closed()
        XCTAssertTrue(history.spans.isEmpty)
        XCTAssertTrue(history.cards.isEmpty)
    }

    func testPausingMidSpanFilesWhatCameBeforeAndClearingDiscardsIt() {
        clock.opened(card, at: place(0.1))
        read(2, of: 60)
        history.paused = true; history.changed()
        read(2, of: 60)
        XCTAssertEqual(history.spans.map(\.end), [.stopped])
        XCTAssertEqual(history.spans.map(\.seconds), [120])
        history.paused = false; history.changed()
        read(2, of: 60)
        history.clear()
        read(1, of: 60); clock.closed()
        XCTAssertEqual(history.spans.map(\.seconds), [60], "What was open at the clear is never written")
    }

    func testListeningPausedByTheReaderStopsAtTheGate() {
        clock.opened(card, at: place(0.1))
        clock.listen(.speaking, at: nil)
        advance(40)
        history.paused = true; history.changed()
        advance(40); clock.spoke(at: place(0.2)); clock.listen(.paused, at: nil)
        XCTAssertEqual(history.spans.map(\.seconds), [40])
        XCTAssertEqual(history.spans.map(\.end), [.stopped])
    }

    // MARK: Days and zones

    func testATimeZoneChangeKeepsTheDayTheSpanStartedOn() {
        at(2026, 12, 16, 22, 0)
        clock.opened(card, at: place(0.1))
        read(2, of: 60)
        zone = TimeZone(identifier: "Asia/Tokyo")!      // already the 17th there
        read(2, of: 60); clock.closed()
        XCTAssertEqual(history.spans.map(\.day), [LocalDay(year: 2026, month: 12, day: 16)])
        XCTAssertEqual(history.spans[0].seconds, 240)
        XCTAssertEqual(history.spans[0].utcOffset, -8 * 3600)
    }

    func testAPageAcrossMidnightIsSplitThere() {
        at(2026, 12, 16, 23, 58)
        clock.opened(card, at: place(0.1))
        read(1, of: 60)
        advance(90); clock.turned(to: place(0.2))      // 23:59 to 00:00:30
        clock.closed()
        XCTAssertEqual(history.spans.map(\.end), [.midnight, .closed])
        XCTAssertEqual(history.spans[0].seconds, 120, accuracy: 0.001)
        XCTAssertEqual(history.spans[1].seconds, 30, accuracy: 0.001)
        XCTAssertEqual(history.spans[1].turns, 1)
        XCTAssertEqual(history.spans[1].day, LocalDay(year: 2026, month: 12, day: 17))
    }

    func testADaylightSavingNightStillSplitsAtLocalMidnight() {
        at(2026, 11, 1, 0, 30)                          // the clocks go back at 02:00 this night
        clock.opened(card, at: place(0.1))
        clock.listen(.speaking, at: nil)
        advance(3 * 3600); clock.spoke(at: nil); clock.listen(.paused, at: nil)
        XCTAssertEqual(history.spans.count, 1, "No midnight crossed")
        XCTAssertEqual(history.spans[0].seconds, 3 * 3600)
    }
}
