import XCTest
@testable import LeafReader

@MainActor
final class WeekGoalPaceTests: XCTestCase {
    private var calendar: Calendar { UITestHistoryFixture.calendar }
    private var days: [LocalDay] { (7...13).map { day($0) } }
    private func day(_ number: Int) -> LocalDay { LocalDay(year: 2026, month: 12, day: number) }

    private func pace(on today: Int, total: Double, target: Int = 150, start: Int = 7, baseline: Double = 0,
                      recording: [Int] = Array(7...13), showPace: Bool = true) throws -> WeekGoalPace {
        let goal = WeekGoal(minutes: target, started: day(start))
        // The baseline is recorded on Thursday for the Friday setup example.
        var recorded = [day(today): total - baseline]
        if baseline > 0 { recorded[day(10)] = baseline }
        return try XCTUnwrap(WeekGoalPace.evaluate(goal: goal, days: days, recordingDays: recording.map { day($0) },
                                                  today: day(today), recordedSeconds: recorded, showPace: showPace))
    }

    func testExampleWeekAndMet() throws {
        XCTAssertEqual(try pace(on: 7, total: 30 * 60).word, .ahead)
        let friday = try pace(on: 11, total: 65 * 60)
        XCTAssertEqual(friday.word, .behind)
        XCTAssertEqual(friday.behindMinutes, 21)
        XCTAssertEqual(friday.daysLeft, 3)
        let sunday = try pace(on: 13, total: 135 * 60)
        XCTAssertEqual(sunday.word, .onTrack)
        XCTAssertEqual(try XCTUnwrap(sunday.yesterdaySeconds) / (150 * 60), 6.0 / 7, accuracy: 0.000001)
        XCTAssertEqual(sunday.daysLeft, 1)
        let stillShort = try pace(on: 13, total: 149 * 60 + 40)
        XCTAssertEqual(stillShort.word, .onTrack)
        XCTAssertFalse(stillShort.met, "The unrounded seconds calculation leaves 20 seconds to go")
        let met = try pace(on: 13, total: 155 * 60)
        XCTAssertTrue(met.met)
        XCTAssertNil(met.word)
        XCTAssertNil(met.yesterdaySeconds)
    }

    func testPaceBoundariesWithinOneSecondAndMetWinsAtTheTarget() throws {
        // At 140 minutes each day's mark is an exact multiple of 20 minutes.
        let expected: [(Double, PaceWord)] = [(4_799, .behind), (4_800, .onTrack), (4_801, .onTrack),
                                             (5_999, .onTrack), (6_000, .ahead), (6_001, .ahead)]
        for (seconds, word) in expected {
            XCTAssertEqual(try pace(on: 11, total: seconds, target: 140).word, word, "\(seconds) s")
        }
        let exactlyMet = try pace(on: 13, total: 9_000)
        XCTAssertTrue(exactlyMet.met)
        XCTAssertNil(exactlyMet.word)
        XCTAssertNil(exactlyMet.yesterdaySeconds)
    }

    func testFridaySetupUsesAndRecalculatesTheBaseline() throws {
        let friday = try pace(on: 11, total: 20 * 60, start: 11, baseline: 20 * 60)
        XCTAssertEqual(friday.word, .onTrack)
        XCTAssertEqual(friday.yesterdaySeconds, 20 * 60)
        let saturday = try pace(on: 12, total: 20 * 60, start: 11, baseline: 20 * 60)
        XCTAssertEqual(saturday.word, .behind)
        XCTAssertEqual(saturday.yesterdaySeconds, 3_800)
        XCTAssertEqual(saturday.behindMinutes, 44)
        let afterClear = try pace(on: 12, total: 0, start: 11)
        XCTAssertEqual(afterClear.yesterdaySeconds, 50 * 60)
        XCTAssertEqual(afterClear.behindMinutes, 50)
    }

    func testUnrecordedDaysAreOmittedButRecordedZeroDaysCount() throws {
        let fullWeek = try pace(on: 11, total: 72 * 60)
        let sinceWednesday = try pace(on: 11, total: 72 * 60, recording: [9, 10, 11, 12, 13])
        let pausedFriday = try pace(on: 13, total: 100 * 60, recording: [7, 8, 9, 10, 12, 13])
        XCTAssertEqual(fullWeek.word, .behind)
        XCTAssertEqual(sinceWednesday.word, .onTrack)
        XCTAssertEqual(sinceWednesday.yesterdaySeconds, 60 * 60)
        XCTAssertEqual(pausedFriday.yesterdaySeconds, 125 * 60)
        let none = try pace(on: 13, total: 100 * 60, recording: [])
        XCTAssertNil(none.word)
        XCTAssertNil(none.yesterdaySeconds)
    }

    func testShowPaceOnlyHidesPaceAndTheNextWeekStartsFresh() throws {
        let hidden = try pace(on: 11, total: 65 * 60, showPace: false)
        XCTAssertNil(hidden.word)
        XCTAssertNil(hidden.yesterdaySeconds)
        XCTAssertEqual(hidden.behindMinutes, 0)
        XCTAssertEqual(hidden.daysLeft, 3)
        XCTAssertTrue(try pace(on: 13, total: 155 * 60, showPace: false).met)
        let goal = WeekGoal(minutes: 150, started: day(11))
        XCTAssertNil(WeekGoalPace.evaluate(goal: goal, days: days, recordingDays: days,
                                           today: day(14), recordedSeconds: [day(13): 135 * 60]))
        let newWeek = (14...20).map { day($0) }
        let restarted = try XCTUnwrap(WeekGoalPace.evaluate(goal: goal, days: newWeek, recordingDays: newWeek,
                                                          today: day(14), recordedSeconds: [:]))
        XCTAssertEqual(restarted.word, .onTrack)
        XCTAssertEqual(restarted.yesterdaySeconds, 0)
        XCTAssertEqual(restarted.daysLeft, 7)
        XCTAssertFalse(restarted.met)
    }

    func testSavingAndEditingPreservesTheFirstDay() throws {
        let initial = try XCTUnwrap(WeekGoal.save(minutes: 150, editing: nil, today: day(11)))
        let goal = try XCTUnwrap(WeekGoal.load(initial))
        XCTAssertEqual(goal, WeekGoal(minutes: 150, started: day(11)))
        let edited = try XCTUnwrap(WeekGoal.save(minutes: 180, editing: goal, today: day(13)))
        XCTAssertEqual(WeekGoal.load(edited), WeekGoal(minutes: 180, started: day(11)))
        XCTAssertNil(WeekGoal.save(minutes: 0, editing: goal, today: day(13)))
        XCTAssertNil(WeekGoal.load(nil))
        XCTAssertNil(WeekGoal.load(Data("malformed".utf8)))
    }

    func testThisWeekFixtureFeedsTheGoalAndUsesActualListeningTime() throws {
        var wall = try XCTUnwrap(day(13).date(in: calendar))
        var steady = 100.0
        let history = ReadingHistoryStore(calendar: calendar, now: { wall })
        let records = UITestHistoryFixture.week(install: history.install, calendar: calendar)
        history.seed(settings: records.settings, cards: records.cards, spans: records.spans,
                     questions: records.questions, recaps: records.recaps)
        let rule = HistoryRule()
        let before = history.week(containing: day(13), rule: rule)
        XCTAssertEqual(before.read, 90)
        XCTAssertEqual(before.listened, 45)
        XCTAssertEqual(before.questions, 9)
        XCTAssertEqual(150 - before.total, 15)

        let clock = ReadingClock(store: history) { ClockTime(steady: steady, wall: wall, zone: self.calendar.timeZone) }
        let place = HistoryPlace(progress: 0.1, locator: nil, page: nil)
        clock.opened(try XCTUnwrap(records.cards.first), at: place)
        clock.listen(.speaking, at: nil)
        // At double speed the place advances twice as far. The clock receives elapsed time.
        for index in 1...40 {
            steady += 30
            wall = wall.addingTimeInterval(30)
            clock.spoke(at: HistoryPlace(progress: 0.1 + Double(index) * 0.02, locator: nil, page: nil))
        }
        clock.listen(.paused, at: nil)
        let after = history.week(containing: day(13), rule: rule)
        XCTAssertEqual(after.read, 90)
        XCTAssertEqual(after.listened, 65)
        XCTAssertEqual(after.questions, 9)
        XCTAssertEqual(after.total, 155)
        XCTAssertTrue(try pace(on: 13, total: Double(after.total) * 60).met)

        let ferry = try XCTUnwrap(records.cards.first?.fingerprint)
        try history.clear(book: ferry)
        XCTAssertEqual(history.week(containing: day(13), rule: rule).total, 65)
        try history.clearAll()
        XCTAssertEqual(history.week(containing: day(13), rule: rule).total, 0)
    }

    func testListeningAcrossSundayMidnightUsesBothStatisticsWeeks() throws {
        var wall = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 23, minute: 58)))
        var steady = 100.0
        let history = ReadingHistoryStore(calendar: calendar, now: { wall })
        history.setEnabled(true)
        let clock = ReadingClock(store: history) { ClockTime(steady: steady, wall: wall, zone: self.calendar.timeZone) }
        let card = HistoryBookCard(fingerprint: "book", title: "A book", author: "Author", format: .epub,
                                   language: nil, firstRecorded: day(13), startedHere: true)
        clock.opened(card, at: HistoryPlace(progress: 0.1, locator: nil, page: nil))
        clock.listen(.speaking, at: nil)
        for _ in 0..<10 {
            steady += 30
            wall = wall.addingTimeInterval(30)
            clock.spoke(at: nil)
        }
        clock.listen(.paused, at: nil)
        XCTAssertEqual(history.week(containing: day(13), rule: HistoryRule()).total, 2)
        XCTAssertEqual(history.week(containing: day(14), rule: HistoryRule()).total, 3)
    }

    func testRoundingMatchesThisWeekAtTwoHoursTwentyNineMinutesFortySeconds() throws {
        let now = try XCTUnwrap(day(13).date(in: calendar))
        let history = ReadingHistoryStore(calendar: calendar, now: { now })
        history.setEnabled(true)
        let span = ReadingSpan(id: UUID(), sitting: UUID(), book: "book", mode: .listened, install: history.install,
                               start: now, day: day(13), utcOffset: 0, seconds: 149 * 60 + 40, askLeafSeconds: 0,
                               turns: 0, quiet: [], lastPage: nil, from: nil, to: nil, end: .listenStopped)
        history.close(span, epoch: history.epoch)
        let week = history.week(containing: day(13), rule: HistoryRule())
        XCTAssertEqual(week.total, 150)
        XCTAssertTrue(try pace(on: 13, total: Double(week.total) * 60).met)
    }
}
