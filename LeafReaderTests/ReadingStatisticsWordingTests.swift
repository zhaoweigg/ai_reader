import XCTest
@testable import LeafReader

final class ReadingStatisticsWordingTests: XCTestCase {
    func testTimeAndActivityWording() {
        XCTAssertEqual(HistoryText.duration(135), "2 h 15 min")
        XCTAssertEqual(HistoryText.duration(90), "1 h 30 min")
        XCTAssertEqual(HistoryText.duration(60), "1 h")
        XCTAssertEqual(HistoryText.duration(0), "0 min")
        XCTAssertEqual(HistoryText.activeDays(5, outOf: 7), "on 5 of 7 days")
        XCTAssertEqual(HistoryText.activeDays(1), "on 1 day")
        XCTAssertEqual(HistoryText.activeDays(4), "on 4 days")
    }

    func testCountsAndNoTokenReport() {
        XCTAssertEqual(HistoryText.questions(1), "1 question")
        XCTAssertEqual(HistoryText.questions(9), "9 questions")
        XCTAssertEqual(HistoryText.books(1), "1 book")
        XCTAssertEqual(HistoryText.books(2), "2 books")
        XCTAssertEqual(HistoryText.tokens(nil), "Not reported")
        XCTAssertEqual(HistoryText.tokens(0), "0")
    }

    func testDeviceName() {
        XCTAssertEqual(HistoryText.device(.phone), "this iPhone")
        XCTAssertEqual(HistoryText.device(.pad), "this iPad")
        XCTAssertEqual(HistoryText.device(.unspecified), "this device")
    }
}
