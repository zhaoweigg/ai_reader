import XCTest
@testable import LeafReader

final class ReadingStatisticsWordingTests: XCTestCase {
    func testTimeAndActivityWording() {
        XCTAssertEqual(ReadingHistoryWording.duration(minutes: 135), "2 h 15 min")
        XCTAssertEqual(ReadingHistoryWording.duration(minutes: 90), "1 h 30 min")
        XCTAssertEqual(ReadingHistoryWording.duration(minutes: 60), "1 h")
        XCTAssertEqual(ReadingHistoryWording.duration(minutes: 0), "0 min")
        XCTAssertEqual(ReadingHistoryWording.activeDays(5, outOf: 7), "on 5 of 7 days")
        XCTAssertEqual(ReadingHistoryWording.activeDays(1), "on 1 day")
        XCTAssertEqual(ReadingHistoryWording.activeDays(4), "on 4 days")
    }

    func testCountsAndNoTokenReport() {
        XCTAssertEqual(ReadingHistoryWording.questions(1), "1 question")
        XCTAssertEqual(ReadingHistoryWording.questions(9), "9 questions")
        XCTAssertEqual(ReadingHistoryWording.books(1), "1 book")
        XCTAssertEqual(ReadingHistoryWording.books(2), "2 books")
        XCTAssertEqual(ReadingHistoryWording.tokens(nil), "Not reported")
        XCTAssertEqual(ReadingHistoryWording.tokens(0), "0")
    }

    func testDeviceName() {
        XCTAssertEqual(ReadingHistoryWording.device(.phone), "this iPhone")
        XCTAssertEqual(ReadingHistoryWording.device(.pad), "this iPad")
        XCTAssertEqual(ReadingHistoryWording.device(.unspecified), "this device")
    }
}
