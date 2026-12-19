import XCTest
@testable import LeafReader

/// The collection that ships in the app. `scripts/check_quotes.py` checks what is in it; this checks that Leaf can read all of it.
final class DailyQuoteBundleTests: XCTestCase {
    func testEverySlotHasAQuoteAndNoneIsLost() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "quotes", withExtension: "json", subdirectory: "DailyQuotes"))
        let collection = DailyQuoteCollection(contentsOf: url)
        for language in DailyQuoteLanguage.allCases {
            let empty = (1...DailyQuotePick.slotsPerLanguage).filter { collection[DailyQuotePick(language: language, slot: $0)] == nil }
            XCTAssertEqual(empty, [], "\(language) has slots without a quote")
        }
        let file = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let records = try XCTUnwrap(file["quotes"] as? [[String: Any]])
        XCTAssertEqual(records.count, DailyQuoteLanguage.allCases.count * DailyQuotePick.slotsPerLanguage)
        XCTAssertEqual(collection.quotes.count, records.count)
        XCTAssertEqual(Set(collection.quotes.values.map(\.id)).count, records.count, "An ID is used twice")
    }
}
