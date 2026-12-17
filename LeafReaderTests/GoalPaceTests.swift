import XCTest
@testable import LeafReader

final class GoalPaceTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return calendar
    }

    func testFebruaryComparisonAndWholeBookThresholds() {
        let today = day(2, 11)
        let three = pace(3, today: today)
        XCTAssertEqual(three.word, .ahead)
        XCTAssertEqual(three.even, 492.0 / 365, accuracy: 0.00001)
        XCTAssertEqual(three.wholeBooksApart, 1)
        XCTAssertEqual(three.daysLeft, 324)
        XCTAssertEqual(three.halfWeeksEach, 5)
        XCTAssertEqual(pace(2, today: today).word, .onTrack)
        XCTAssertEqual(pace(1, today: today).word, .onTrack)
        XCTAssertEqual(pace(0, today: today).word, .behind)
        XCTAssertEqual(pace(0, today: day(1, 31)).word, .onTrack)
        XCTAssertEqual(pace(0, today: day(2, 1)).word, .behind)
        // 73 days at five books per year is exactly one book.
        let exact = day(3, 15)
        XCTAssertEqual(pace(0, target: 5, today: exact).word, .behind)
        XCTAssertEqual(pace(2, target: 5, today: exact).word, .ahead)
    }

    func testJuneEditKeepsTheStartAndReversesCleanly() {
        let today = day(6, 20)
        let four = pace(4, today: today)
        XCTAssertEqual(four.word, .behind)
        XCTAssertEqual(four.wholeBooksApart, 1)
        XCTAssertEqual(four.toGo, 8)
        XCTAssertEqual(four.daysLeft, 195)
        XCTAssertEqual(four.halfWeeksEach, 3.5)
        var goal = summary(count: 6)
        let original = GoalPace.books(goal, today: today, calendar: calendar)
        XCTAssertEqual(original.word, .onTrack)
        goal.target = 20
        XCTAssertEqual(GoalPace.books(goal, today: today, calendar: calendar).word, .behind)
        goal.target = 12
        XCTAssertEqual(GoalPace.books(goal, today: today, calendar: calendar), original)
    }

    func testMidyearStartUsesSurvivingEarlyBooksAndIgnoresWaiting() {
        let start = day(7, 1)
        var goal = summary(count: 4)
        goal.paceStart = start
        goal.countedBeforeStart = 4
        let original = GoalPace.books(goal, today: start, calendar: calendar)
        XCTAssertEqual(original.word, .onTrack)
        XCTAssertEqual(original.even, 4)
        XCTAssertEqual(original.daysLeft, 184)
        goal.waiting = [FinishCandidate(book: "waiting", title: "Waiting", author: "", at: Date(),
                                       day: start, uncertain: false)]
        XCTAssertEqual(GoalPace.books(goal, today: start, calendar: calendar), original)

        let later = day(9, 1)
        let before = GoalPace.books(goal, today: later, calendar: calendar)
        let removed = goal.counted.removeLast()
        goal.countedBeforeStart -= 1
        let after = GoalPace.books(goal, today: later, calendar: calendar)
        XCTAssertLessThan(after.even, before.even)
        goal.counted.append(removed)
        goal.countedBeforeStart += 1
        XCTAssertEqual(GoalPace.books(goal, today: later, calendar: calendar), before)
    }

    func testMetCorrectionUpcomingClosedLeapAndFinalDays() {
        let met = pace(12, today: day(1, 1))
        XCTAssertTrue(met.met)
        XCTAssertNil(met.word)
        XCTAssertNil(met.halfWeeksEach)
        XCTAssertEqual(pace(11, today: day(1, 1)).word, .ahead)

        var upcoming = summary(count: 0)
        upcoming.phase = .upcoming
        XCTAssertNil(GoalPace.books(upcoming, today: day(12, 31, year: 2026), calendar: calendar).word)
        upcoming.phase = .open
        XCTAssertEqual(GoalPace.books(upcoming, today: day(1, 1), calendar: calendar).word, .onTrack)
        upcoming.phase = .closed
        XCTAssertNil(GoalPace.books(upcoming, today: day(1, 1, year: 2028), calendar: calendar).word)

        let leap = GoalPace.books(summary(count: 0, year: 2028), today: day(2, 29, year: 2028), calendar: calendar)
        XCTAssertEqual(leap.even, 12.0 * 59 / 366, accuracy: 0.00001)
        XCTAssertEqual(leap.daysLeft, 307)

        let lastDays = pace(9, today: day(12, 27))
        XCTAssertNil(lastDays.halfWeeksEach)
        XCTAssertEqual(lastDays.daysLeft, 5)
        XCTAssertEqual(lastDays.toGo, 3)
    }

    private func day(_ month: Int, _ day: Int, year: Int = 2027) -> LocalDay {
        LocalDay(year: year, month: month, day: day)
    }

    private func pace(_ count: Int, target: Int = 12, today: LocalDay) -> BooksPace {
        GoalPace.books(summary(count: count, target: target), today: today, calendar: calendar)
    }

    private func summary(count: Int, target: Int = 12, year: Int = 2027) -> BooksGoalSummary {
        let first = day(1, 1, year: year)
        return BooksGoalSummary(year: year, generation: 0, target: target, paceStart: first, phase: .open,
                                counted: (0..<count).map {
                                    CountedBook(book: String($0), title: "", author: "", day: first, kind: .byHand, uncertain: false)
                                }, waiting: [], countedBeforeStart: 0)
    }
}
