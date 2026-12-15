import XCTest
@testable import LeafReader

/// A finish date: sharing what is left over the days left, and whether the reader is on track.
final class PortionShareTests: XCTestCase {
    private func day(_ year: Int, _ month: Int, _ day: Int) -> PortionDay { PortionDay(year: year, month: month, day: day) }

    func testTheSpecsPDFExample() {
        // 15 December, page 41 of 120, Finish by 18 December: 80 pages over 4 days.
        let today = day(2026, 12, 15), finishBy = day(2026, 12, 18)
        let days = PortionShare.daysLeft(today: today, finishBy: finishBy)
        XCTAssertEqual(days, 4)
        XCTAssertEqual(PortionShare.pdfThroughPage(firstUnread: 41, pageCount: 120, daysLeft: days), 60)
        // Stopped early: page 51 is the first unread page. 70 pages over 3 days is 24 today.
        XCTAssertEqual(PortionShare.pdfThroughPage(firstUnread: 51, pageCount: 120, daysLeft: 3), 74)
        // The later days are 23 and 23.
        XCTAssertEqual(PortionShare.pdfThroughPage(firstUnread: 75, pageCount: 120, daysLeft: 2), 97)
        XCTAssertEqual(PortionShare.pdfThroughPage(firstUnread: 98, pageCount: 120, daysLeft: 1), 120)
        // Read on through page 65: 55 pages over 3 days is 19.
        XCTAssertEqual(PortionShare.pdfThroughPage(firstUnread: 66, pageCount: 120, daysLeft: 3), 84)
        // Closed while still on page 50: the count starts there.
        XCTAssertEqual(PortionShare.pdfThroughPage(firstUnread: 50, pageCount: 120, daysLeft: 3), 73)
    }

    func testTheLastDayAndAOnePageBookRunToTheEnd() {
        XCTAssertEqual(PortionShare.pdfThroughPage(firstUnread: 41, pageCount: 120, daysLeft: 1), 120)
        XCTAssertEqual(PortionShare.pdfThroughPage(firstUnread: 1, pageCount: 1, daysLeft: 5), 1)
        XCTAssertEqual(PortionShare.pdfThroughPage(firstUnread: 41, pageCount: 120, daysLeft: 0), 120, "After the date: the rest")
        XCTAssertEqual(PortionShare.targetProgress(reached: 0.3, daysLeft: 1), 1)
        XCTAssertEqual(PortionShare.targetProgress(reached: 0.3, daysLeft: 0), 1)
        XCTAssertEqual(PortionShare.targetProgress(reached: 0.3, daysLeft: 4), 0.475, accuracy: 1e-12)
        XCTAssertEqual(PortionShare.targetProgress(reached: 1, daysLeft: 4), 1)
    }

    func testOnTrackAheadAndBehindCompareThroughYesterday() {
        // The PDF example: a share of 20 pages. On the second morning:
        func word(_ read: Double) -> PaceWord {
            PortionShare.pace(leftAtStart: 80, readSinceStart: read, planDays: 4, daysElapsed: 1)
        }
        XCTAssertEqual(word(10), .onTrack, "10 pages read against 20")
        XCTAssertEqual(word(0), .behind, "Still on page 41")
        XCTAssertEqual(word(40), .ahead)
        XCTAssertEqual(word(39), .onTrack)
        XCTAssertEqual(word(-21), .behind)
        // A jump to page 60 is not reading: the place reached does not move, so it reads as none.
        XCTAssertEqual(word(0), .behind)
        // Today is the reader's: on the first day nothing is behind yet.
        XCTAssertEqual(PortionShare.pace(leftAtStart: 80, readSinceStart: 0, planDays: 4, daysElapsed: 0), .onTrack)
        // Flowing text works in book fraction.
        XCTAssertEqual(PortionShare.pace(leftAtStart: 0.8, readSinceStart: 0.1, planDays: 4, daysElapsed: 1), .onTrack)
        XCTAssertEqual(PortionShare.pace(leftAtStart: 0.8, readSinceStart: 0.4, planDays: 4, daysElapsed: 1), .ahead)
        XCTAssertEqual(PortionShare.pace(leftAtStart: 0.8, readSinceStart: 0, planDays: 4, daysElapsed: 1), .behind)
    }

    func testDaysCountTodayAndTheDateAcrossAWeekAndTwentyNinthFebruary() {
        XCTAssertEqual(PortionShare.daysLeft(today: day(2026, 12, 15), finishBy: day(2026, 12, 22)), 8, "A week away")
        XCTAssertEqual(PortionShare.daysLeft(today: day(2026, 12, 15), finishBy: day(2026, 12, 15)), 1, "A date of today")
        XCTAssertEqual(PortionShare.daysLeft(today: day(2026, 12, 16), finishBy: day(2026, 12, 15)), 0, "The date has passed")
        XCTAssertEqual(PortionShare.daysLeft(today: day(2028, 2, 27), finishBy: day(2028, 3, 1)), 4, "27, 28, 29 February, 1 March")
        XCTAssertEqual(PortionShare.daysLeft(today: day(2027, 2, 27), finishBy: day(2027, 3, 1)), 3)
        XCTAssertEqual(PortionShare.daysLeft(today: day(2026, 12, 30), finishBy: day(2027, 1, 2)), 4, "Across the new year")
        XCTAssertEqual(day(2028, 2, 28).adding(days: 1), day(2028, 2, 29))
        XCTAssertEqual(day(2028, 2, 29).adding(days: 1), day(2028, 3, 1))
        XCTAssertEqual(PortionShare.planDays(startDay: day(2026, 12, 15), finishBy: day(2026, 12, 18)), 4)
        XCTAssertEqual(PortionShare.daysElapsed(startDay: day(2026, 12, 15), today: day(2026, 12, 16)), 1)
        XCTAssertEqual(PortionShare.daysElapsed(startDay: day(2026, 12, 15), today: day(2026, 12, 15)), 0)
    }

    func testAClockChangeNeverMovesADay() throws {
        let losAngeles = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = losAngeles
        // Clocks go forward on 8 March 2026 at 2:00 and back on 1 November 2026 at 2:00.
        let springEve = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 7, hour: 23, minute: 30)))
        XCTAssertEqual(PortionDay(springEve.addingTimeInterval(23 * 3600), in: losAngeles), day(2026, 3, 8),
                       "23 hours later is still the 8th: that day is 23 hours long")
        XCTAssertEqual(PortionDay(springEve.addingTimeInterval(24 * 3600), in: losAngeles), day(2026, 3, 9))
        let fallStart = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 0, minute: 30)))
        XCTAssertEqual(PortionDay(fallStart.addingTimeInterval(24 * 3600), in: losAngeles), day(2026, 11, 1),
                       "24 hours after half past midnight is still the 1st: that day is 25 hours long")
        XCTAssertEqual(day(2026, 3, 7).days(to: day(2026, 3, 9)), 2)
        XCTAssertEqual(day(2026, 10, 31).days(to: day(2026, 11, 2)), 2)
    }

    func testTheSameMomentIsADifferentDayInTwoTimeZones() throws {
        let moment = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-15T02:00:00Z"))
        XCTAssertEqual(PortionDay(moment, in: try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))), day(2026, 12, 14))
        XCTAssertEqual(PortionDay(moment, in: try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))), day(2026, 12, 15))
        // Calendar days compare by date alone.
        XCTAssertLessThan(day(2026, 12, 14), day(2026, 12, 15))
        XCTAssertLessThan(day(2026, 11, 30), day(2026, 12, 1))
        XCTAssertLessThan(day(2026, 12, 31), day(2027, 1, 1))
    }
}
