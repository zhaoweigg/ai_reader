import XCTest
@testable import LeafReader

/// Which quote a date shows: section 5 of the Quote of the day plan.
final class DailyQuotePickTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    private let losAngeles = TimeZone(identifier: "America/Los_Angeles")!
    private let tokyo = TimeZone(identifier: "Asia/Tokyo")!

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0, in zone: TimeZone? = nil,
                      calendar identifier: Calendar.Identifier = .gregorian, era: Int? = nil) -> Date {
        var calendar = Calendar(identifier: identifier)
        calendar.timeZone = zone ?? utc
        return calendar.date(from: DateComponents(era: era, year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    /// "EN 5" or "ZH 5", as the plan writes it.
    private func label(_ choice: DailyQuoteChoice, _ date: Date, in zone: TimeZone? = nil) -> String {
        guard let pick = DailyQuotePick(choice, on: date, in: zone ?? utc) else { return "none" }
        return "\(pick.language == .english ? "EN" : "ZH") \(pick.slot)"
    }

    func testTheTableOfThePlan() {
        let table: [(Int, Int, Int, both: String, english: String, chinese: String)] = [
            (2026, 12, 31, "ZH 183", "EN 183", "ZH 183"),
            (2027, 1, 1, "EN 1", "EN 1", "ZH 1"),
            (2027, 1, 2, "ZH 1", "EN 2", "ZH 2"),
            (2027, 7, 3, "ZH 92", "EN 1", "ZH 1"),
            (2028, 1, 1, "ZH 183", "EN 183", "ZH 183"),
            (2028, 1, 2, "EN 1", "EN 1", "ZH 1"),
        ]
        for row in table {
            let day = date(row.0, row.1, row.2)
            XCTAssertEqual(label(.both, day), row.both, "\(day)")
            XCTAssertEqual(label(.english, day), row.english, "\(day)")
            XCTAssertEqual(label(.chinese, day), row.chinese, "\(day)")
            XCTAssertNil(DailyQuotePick(.off, on: day, in: utc))
        }
    }

    /// Two cycles from the first day, and two that end the day before it.
    func testEverySlotComesOnceInEachCycle() {
        let start = date(2027, 1, 1)
        let english = (1...183).map { "EN \($0)" }, chinese = (1...183).map { "ZH \($0)" }
        let inTurn = zip(english, chinese).flatMap { [$0, $1] }
        for (choice, expected) in [(DailyQuoteChoice.english, english), (.chinese, chinese), (.both, inTurn)] {
            for cycle in -2..<2 {
                let shown = expected.indices.map { label(choice, start.addingTimeInterval(Double(cycle * expected.count + $0) * 86_400)) }
                XCTAssertEqual(shown, expected, "\(choice), cycle \(cycle)")
                XCTAssertEqual(Set(shown).count, choice == .both ? 366 : 183)
            }
        }
    }

    func testAShortAndALongDayEachHaveOneQuote() {
        for (month, day, hours) in [(3, 14, 23), (11, 7, 25)] {
            let midnight = date(2027, month, day, 0, in: losAngeles), next = date(2027, month, day + 1, 0, in: losAngeles)
            XCTAssertEqual(next.timeIntervalSince(midnight), Double(hours) * 3600)
            for choice in [DailyQuoteChoice.both, .english, .chinese] {
                let shown = Set(stride(from: 0, to: Double(hours) * 3600, by: 900).map { label(choice, midnight.addingTimeInterval($0), in: losAngeles) })
                XCTAssertEqual(shown, [label(choice, date(2027, month, day))], "\(choice), \(hours) hours")
                XCTAssertFalse(shown.contains(label(choice, midnight.addingTimeInterval(-1), in: losAngeles)))
                XCTAssertFalse(shown.contains(label(choice, next, in: losAngeles)))
            }
        }
    }

    func testTheLeapDayHasItsOwnSlot() {
        // 29 February 2028 is 424 days after 1 January 2027.
        XCTAssertEqual([28, 29].map { label(.both, date(2028, 2, $0)) } + [label(.both, date(2028, 3, 1))], ["ZH 29", "EN 30", "ZH 30"])
        XCTAssertEqual([28, 29].map { label(.english, date(2028, 2, $0)) } + [label(.english, date(2028, 3, 1))], ["EN 58", "EN 59", "EN 60"])
    }

    func testEachPlaceFollowsItsOwnDate() {
        // One moment: the evening of 5 January in Los Angeles, the afternoon of the 6th in Tokyo.
        let moment = date(2027, 1, 5, 21, in: losAngeles)
        XCTAssertEqual(label(.both, moment, in: losAngeles), "EN 3")
        XCTAssertEqual(label(.both, moment, in: tokyo), "ZH 3")
        // Back over the date line: landing before midnight brings the 5th's line back.
        let landed = moment.addingTimeInterval(2 * 3600)
        XCTAssertEqual(label(.both, landed, in: losAngeles), "EN 3")
        XCTAssertEqual(label(.both, landed.addingTimeInterval(3600), in: losAngeles), "ZH 3")
    }

    /// The same day written in other calendars. A device set to them is checked outside this test,
    /// because a running process keeps the calendar it started with.
    func testOtherCalendarsNameTheSameDay() {
        XCTAssertEqual(label(.both, date(2570, 1, 1, calendar: .buddhist)), "EN 1")
        XCTAssertEqual(label(.both, date(2569, 12, 31, calendar: .buddhist)), "ZH 183")
        let era = Calendar(identifier: .japanese).component(.era, from: date(2027, 1, 1))
        XCTAssertEqual(label(.both, date(9, 1, 1, calendar: .japanese, era: era)), "EN 1")
        XCTAssertEqual(label(.english, date(9, 7, 3, calendar: .japanese, era: era)), "EN 1")
    }

    func testDatesLongBefore2027() {
        // 46,386 days before 1 January 2027: 46,386 = 126 × 366 + 270, so position 96 of 366.
        XCTAssertEqual(label(.both, date(1900, 1, 1)), "EN 49")
        XCTAssertEqual(label(.english, date(1900, 1, 1)), "EN 97")
        // A clock that was never set: 20,819 days before, position 43 of 366.
        XCTAssertEqual(label(.both, Date(timeIntervalSince1970: 0)), "ZH 22")
        for day in -200_000 ..< -199_000 {
            let moment = date(2027, 1, 1).addingTimeInterval(Double(day) * 86_400)
            for choice in [DailyQuoteChoice.both, .english, .chinese] {
                let slot = DailyQuotePick(choice, on: moment, in: utc)?.slot ?? 0
                XCTAssertTrue((1...183).contains(slot), "\(moment)")
            }
        }
    }
}
