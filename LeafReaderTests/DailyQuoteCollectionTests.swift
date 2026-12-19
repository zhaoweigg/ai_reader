import XCTest
@testable import LeafReader

/// Reading the quotes Leaf carries. The people and lines are invented; `scripts/test_check_quotes.py`
/// runs the check script on the same file.
final class DailyQuoteCollectionTests: XCTestCase {
    private func fixture() throws -> Data {
        let url = Bundle(for: Self.self).url(forResource: "invented.json", withExtension: nil, subdirectory: "Fixtures/DailyQuotes")
        return try Data(contentsOf: XCTUnwrap(url))
    }

    /// The fixture with one record changed.
    private func collection(_ id: String = "invented-speech", changing change: (inout [String: Any]) -> Void) throws -> DailyQuoteCollection {
        var file = try XCTUnwrap(JSONSerialization.jsonObject(with: fixture()) as? [String: Any])
        var quotes = try XCTUnwrap(file["quotes"] as? [[String: Any]])
        let index = try XCTUnwrap(quotes.firstIndex { $0["id"] as? String == id })
        change(&quotes[index])
        file["quotes"] = quotes
        return DailyQuoteCollection(data: try JSONSerialization.data(withJSONObject: file))
    }

    private func pick(_ language: DailyQuoteLanguage, _ slot: Int) -> DailyQuotePick { DailyQuotePick(language: language, slot: slot) }

    func testReadsEveryFieldOfTheFixture() throws {
        let quotes = DailyQuoteCollection(data: try fixture())
        XCTAssertEqual(quotes.quotes.count, 6)
        let character = try XCTUnwrap(quotes[pick(.english, 1)])
        XCTAssertEqual(character.id, "invented-character")
        XCTAssertEqual(character.words, "This line is invented for a test. So is the person who says it.")
        XCTAssertEqual(character.person, .init(name: "Invented Writer", years: "1901–1980"))
        XCTAssertEqual(character.speaker, "The Tester")
        XCTAssertEqual(character.work, "The Invented Novel")
        XCTAssertEqual(character.kind, .book)
        XCTAssertEqual(character.place, "Chapter One")
        XCTAssertEqual(character.date, .init(means: .firstPublished, year: 1950, month: nil, day: nil, about: nil))
        XCTAssertEqual(character.edition, .init(title: "An invented first edition", link: URL(string: "https://example.com/invented-character"), page: nil, time: nil))
        XCTAssertEqual(character.meaning, "Said about the test itself.")
        XCTAssertEqual(character.book, .init(title: "The Invented Novel", author: "Invented Writer", findInDiscover: false), "Off unless it says so")
        XCTAssertNil(character.venue)

        let speech = try XCTUnwrap(quotes[pick(.english, 2)])
        XCTAssertEqual(speech.kind, .speech)
        XCTAssertEqual(speech.venue, "The opening of an invented library")
        XCTAssertNil(speech.place)
        XCTAssertEqual(speech.edition?.time, "1:05")
        XCTAssertEqual(speech.date, .init(means: .spoken, year: 2024, month: 2, day: 29, about: nil))
        XCTAssertNil(speech.person.years)
        XCTAssertNil(speech.speaker)
        XCTAssertNil(speech.meaning)
        XCTAssertNil(speech.book)

        let essay = try XCTUnwrap(quotes[pick(.chinese, 1)])
        XCTAssertEqual(essay.words, "这句话是为测试编的，没有人说过。")
        XCTAssertEqual(essay.date, .init(means: .written, year: -80, month: nil, day: nil, about: true))
        XCTAssertEqual(essay.book?.findInDiscover, true)

        let letter = try XCTUnwrap(quotes[pick(.english, 3)])
        XCTAssertEqual(letter.date, .init(means: .published, year: 1999, month: 12, day: nil, about: nil))
        XCTAssertEqual(letter.edition, .init(title: "An invented collection of letters", link: nil, page: "12", time: nil))
        XCTAssertEqual(quotes[pick(.chinese, 2)]?.venue, "虚构电台")
        XCTAssertEqual(quotes[pick(.chinese, 2)]?.date?.means, .broadcast)
        XCTAssertNil(quotes[pick(.english, 4)])
    }

    func testACreditedLineNeedsNothingElse() throws {
        let quotes = try collection { record in
            for name in ["kind", "venue", "date", "edition"] { record[name] = nil }
        }
        let quote = try XCTUnwrap(quotes[pick(.english, 2)])
        XCTAssertEqual(quote.person.name, "Invented Speaker")
        XCTAssertNil(quote.kind)
        XCTAssertNil(quote.venue)
        XCTAssertNil(quote.date)
        XCTAssertNil(quote.edition)
    }

    func testUnknownFieldsAndKindsKeepTheQuote() throws {
        let quotes = try collection { record in
            record["kind"] = "broadsheet"
            record["occasion"] = ["place": "Nowhere", "guests": 0]
            record["person"] = ["name": "Invented Speaker", "living": true] as [String: Any]
            record["date"] = ["means": "overheard", "year": 2024, "clock": "noon"] as [String: Any]
        }
        let quote = try XCTUnwrap(quotes[pick(.english, 2)])
        XCTAssertEqual(quote.kind?.rawValue, "broadsheet")
        XCTAssertEqual(quote.date?.means.rawValue, "overheard")
        XCTAssertEqual(quotes.quotes.count, 6)
    }

    func testABadRecordEmptiesOnlyItsOwnSlot() throws {
        let whole = DailyQuoteCollection(data: try fixture()).quotes
        let damages: [(String, (inout [String: Any]) -> Void)] = [
            ("no words", { $0["words"] = nil }),
            ("blank words", { $0["words"] = " \n" }),
            ("words are a number", { $0["words"] = 3 }),
            ("no ID", { $0["id"] = nil }),
            ("no person", { $0["person"] = nil }),
            ("person without a name", { $0["person"] = ["years": "1901–1980"] }),
            ("no work", { $0["work"] = nil }),
            ("unknown language", { $0["language"] = "fr" }),
            ("slot 0", { $0["slot"] = 0 }),
            ("slot 184", { $0["slot"] = 184 }),
            ("slot in words", { $0["slot"] = "2" }),
            // What is there but broken must not be dropped in silence: this line would be credited to the writer.
            ("damaged speaker", { $0["speaker"] = ["name": "The Tester"] }),
            ("blank speaker", { $0["speaker"] = "" }),
            ("month 13", { $0["date"] = ["means": "spoken", "year": 2024, "month": 13] as [String: Any] }),
            ("year 0", { $0["date"] = ["means": "spoken", "year": 0] as [String: Any] }),
            ("a day without its month", { $0["date"] = ["means": "spoken", "year": 2024, "day": 2] as [String: Any] }),
            ("link to a file", { $0["edition"] = ["title": "A file", "link": "file:///etc/hosts"] }),
            ("blank venue", { $0["venue"] = "" }),
            ("damaged time", { $0["edition"] = ["title": "A recording", "time": 65] as [String: Any] }),
            ("damaged Discover choice", { $0["book"] = ["title": "A", "author": "B", "findInDiscover": "no"] }),
            ("book without an author", { $0["book"] = ["title": "The Invented Novel"] }),
        ]
        for (name, damage) in damages {
            let quotes = try collection(changing: damage)
            XCTAssertNil(quotes[pick(.english, 2)], name)
            XCTAssertEqual(quotes.quotes, whole.filter { $0.key != pick(.english, 2) }, name)
        }
    }

    func testARecordThatIsNotARecordLeavesTheOthers() throws {
        let text = try XCTUnwrap(String(data: fixture(), encoding: .utf8))
        for junk in ["null", "7", "\"a line\"", "[]", "{}"] {
            let data = Data(text.replacingOccurrences(of: "\"quotes\": [", with: "\"quotes\": [\(junk), ").utf8)
            XCTAssertEqual(DailyQuoteCollection(data: data).quotes.count, 6, junk)
        }
    }

    func testTwoQuotesInOneSlotEmptyIt() throws {
        let quotes = try collection { $0["slot"] = 3 }
        XCTAssertNil(quotes[pick(.english, 3)])
        XCTAssertNil(quotes[pick(.english, 2)])
        XCTAssertEqual(quotes.quotes.count, 4)
        XCTAssertNotNil(quotes[pick(.chinese, 3)])
    }

    func testAMissingOrBrokenFileEmptiesEverySlot() throws {
        let text = try XCTUnwrap(String(data: fixture(), encoding: .utf8))
        let broken: [(String, Data?)] = [
            ("no file", nil), ("empty", Data()), ("cut off", Data(text.dropLast(40).utf8)), ("not JSON", Data("quotes".utf8)),
            ("no quotes", Data(#"{"version": 1}"#.utf8)), ("no version", Data(#"{"quotes": []}"#.utf8)),
            ("later version", Data(text.replacingOccurrences(of: "\"version\": 1", with: "\"version\": 2").utf8)),
        ]
        for (name, data) in broken { XCTAssertTrue(DailyQuoteCollection(data: data).quotes.isEmpty, name) }
        XCTAssertTrue(DailyQuoteCollection(contentsOf: nil).quotes.isEmpty)
        XCTAssertTrue(DailyQuoteCollection(contentsOf: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)).quotes.isEmpty)
    }
}
