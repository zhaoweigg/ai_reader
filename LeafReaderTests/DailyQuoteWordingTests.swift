import SwiftUI
import XCTest
@testable import LeafReader

/// What the details, Share and VoiceOver say about a quote, in both languages. The people and
/// the lines are invented.
final class DailyQuoteWordingTests: XCTestCase {
    private let quotes: DailyQuoteCollection = {
        let url = Bundle(for: DailyQuoteWordingTests.self).url(forResource: "invented.json", withExtension: nil, subdirectory: "Fixtures/DailyQuotes")
        return DailyQuoteCollection(contentsOf: url)
    }()
    private func quote(_ language: DailyQuoteLanguage, _ slot: Int) throws -> DailyQuote {
        try XCTUnwrap(quotes[DailyQuotePick(language: language, slot: slot)])
    }
    private func record(_ json: String) throws -> DailyQuote { try JSONDecoder().decode(DailyQuote.self, from: Data(json.utf8)) }

    private func wording(_ quote: DailyQuote, in language: String) throws -> DailyQuoteWording {
        let bundle = try XCTUnwrap(Bundle.main.url(forResource: language, withExtension: "lproj").flatMap(Bundle.init))
        return DailyQuoteWording(quote: quote, bundle: bundle, locale: Locale(identifier: language == "en" ? "en_US" : "zh-Hans"))
    }
    private func rows(_ quote: DailyQuote, in language: String = "en") throws -> [String] {
        try wording(quote, in: language).rows.map { "\($0.label): \($0.value)" }
    }

    func testEachKindOfSourceHasItsRows() throws {
        XCTAssertEqual(try rows(quote(.english, 1)),
                       ["Said by: The Tester, a character", "From: The Invented Novel", "Where: Chapter One", "First published: 1950",
                        "Checked against: An invented first edition"])
        XCTAssertEqual(try rows(quote(.english, 2)),
                       ["From: Speech to an empty room", "Where: The opening of an invented library", "Delivered: February 29, 2024",
                        "Checked against: An invented recording, at 1:05"])
        XCTAssertEqual(try rows(quote(.english, 3)),
                       ["From: Letter to no one", "Where: Opening lines", "Published: December 1999",
                        "Checked against: An invented collection of letters, p. 12"])
        XCTAssertEqual(try rows(quote(.chinese, 1)),
                       ["From: 《虚构文集》", "Where: 第一篇", "Written: about 80 BC", "Checked against: 虚构的旧刻本"])
        XCTAssertEqual(try rows(quote(.chinese, 2)),
                       ["From: 虚构访谈，虚构电台", "Where: 虚构记者提问", "Broadcast: June 1, 2025", "Checked against: 虚构电台的录音，at 12:30"])
    }

    func testLabelsAndDatesFollowTheDeviceAndTheRecordDoesNot() throws {
        XCTAssertEqual(try rows(quote(.english, 1), in: "zh-Hans"),
                       ["说话人: The Tester（书中人物）", "出处: The Invented Novel", "位置: Chapter One", "首次发表: 1950年", "核对版本: An invented first edition"])
        XCTAssertEqual(try rows(quote(.chinese, 1), in: "zh-Hans"),
                       ["出处: 《虚构文集》", "位置: 第一篇", "写作时间: 约公元前80年", "核对版本: 虚构的旧刻本"])
        XCTAssertEqual(try rows(quote(.english, 2), in: "zh-Hans")[2], "发表演讲: 2024年2月29日")
    }

    func testTitlesAreWrittenAsTheirLanguageWritesThem() throws {
        let novel = DailyQuoteWording(quote: try quote(.english, 1)), speech = DailyQuoteWording(quote: try quote(.english, 2))
        XCTAssertTrue(novel.isItalic)
        XCTAssertFalse(speech.isItalic, "An occasion is not a title")
        XCTAssertEqual(DailyQuoteWording(quote: try quote(.chinese, 1)).work, "《虚构文集》")
        XCTAssertEqual(DailyQuoteWording(quote: try quote(.chinese, 2)).work, "虚构访谈", "Nor is an interview")
        XCTAssertEqual(DailyQuoteWording(quote: try quote(.chinese, 3)).work, "《虚构诗》", "Never twice")
        XCTAssertFalse(DailyQuoteWording(quote: try quote(.chinese, 1)).isItalic)
    }

    func testSharedTextKeepsTheCreditInTheQuotesLanguage() throws {
        XCTAssertEqual(DailyQuoteWording.shared(try quote(.english, 1)),
                       "This line is invented for a test. So is the person who says it.\n— The Tester in The Invented Novel by Invented Writer (first published 1950)")
        XCTAssertEqual(DailyQuoteWording.shared(try quote(.english, 2)),
                       "Nobody ever gave the speech this invented line comes from.\n— Invented Speaker, Speech to an empty room, The opening of an invented library (delivered February 29, 2024)")
        XCTAssertEqual(DailyQuoteWording.shared(try quote(.chinese, 1)), "这句话是为测试编的，没有人说过。\n——虚构作者《虚构文集》（写于约公元前80年）")
        XCTAssertEqual(DailyQuoteWording.shared(try quote(.chinese, 2)), "这次采访是编的，这句话也是。\n——虚构客人，虚构访谈，虚构电台（播出于2025年6月1日）")
        XCTAssertEqual(DailyQuoteWording.shared(try quote(.chinese, 3)), "编出一行诗，测试它的字。\n——虚构诗人《虚构诗》（首次发表于1930年）")
    }

    func testAnOccasionIsNamedOnceAndAMissingFieldLeavesNoTrace() throws {
        let speech = try record(#"{"id":"a","language":"en","slot":1,"words":"Invented.","person":{"name":"No One"},"work":"Remarks at Invented College","kind":"speech","venue":"Invented College","date":{"means":"spoken","year":1963}}"#)
        XCTAssertEqual(DailyQuoteWording.shared(speech), "Invented.\n— No One, Remarks at Invented College (delivered 1963)")
        let bare = try record(#"{"id":"b","language":"en","slot":1,"words":"Invented.","person":{"name":"No One"},"work":"Nothing","kind":"broadsheet"}"#)
        XCTAssertEqual(DailyQuoteWording.shared(bare), "Invented.\n— No One, Nothing")
        XCTAssertEqual(try rows(bare), ["From: Nothing"])
        let later = try record(#"{"id":"c","language":"en","slot":1,"words":"Invented.","person":{"name":"No One"},"work":"Nothing","date":{"means":"carved","year":1900}}"#)
        XCTAssertEqual(try rows(later), ["From: Nothing", "Date: 1900"], "A date that means something new is still a date")
        let spokenBy = try record(#"{"id":"d","language":"zh-Hans","slot":1,"words":"编的。","person":{"name":"虚构作者"},"speaker":"虚构将军","work":"虚构史","kind":"book"}"#)
        XCTAssertEqual(try rows(spokenBy).first, "Said by: 虚构将军", "A history quotes real people")
        XCTAssertEqual(DailyQuoteWording.shared(spokenBy), "编的。\n——虚构作者《虚构史》中的虚构将军")
    }

    func testVoiceOverReadsTheWholeLineInItsOwnLanguage() throws {
        let spoken = try wording(quote(.chinese, 3), in: "en").spoken
        XCTAssertEqual(String(spoken.characters), "Quote of the day. 编出一行诗，测试它的字。 虚构诗人, 《虚构诗》")
        XCTAssertEqual(spoken.runs.map(\.languageIdentifier), [nil, "zh-Hans"])
        XCTAssertEqual(try wording(quote(.english, 1), in: "zh-Hans").spoken.runs.map(\.languageIdentifier), [nil, "en"])
    }

    // MARK: The day

    func testTheDayEndsAtLocalMidnight() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let formatter = ISO8601DateFormatter()
        func moment(_ text: String) throws -> DailyQuoteMoment { DailyQuoteMoment(try XCTUnwrap(formatter.date(from: text)), in: zone) }
        // A day of 23 hours, one of 25, and the last of the year.
        XCTAssertEqual(try moment("2027-03-14T12:00:00-07:00").end, formatter.date(from: "2027-03-15T00:00:00-07:00"))
        XCTAssertEqual(try moment("2027-11-07T00:30:00-07:00").end, formatter.date(from: "2027-11-08T00:00:00-08:00"))
        XCTAssertEqual(try moment("2026-12-31T23:59:59-08:00").end, formatter.date(from: "2027-01-01T00:00:00-08:00"))
        XCTAssertEqual(try moment("2027-01-19T01:00:00-08:00"), try moment("2027-01-19T23:00:00-08:00"), "The same day")
        XCTAssertNotEqual(try moment("2027-01-19T23:59:59-08:00"), try moment("2027-01-20T00:00:00-08:00"))
        XCTAssertEqual(DailyQuoteWording.heading(try moment("2027-01-19T23:00:00-08:00").day, locale: Locale(identifier: "en_US")), "Tuesday, January 19")
        XCTAssertEqual(DailyQuoteWording.heading(try moment("2027-01-20T23:00:00-08:00").day, locale: Locale(identifier: "zh-Hans")), "1月20日 星期三")
    }

    func testOffAndAnEmptySlotHaveNoQuote() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        func moment(_ day: Int) -> DailyQuoteMoment { DailyQuoteMoment(PortionDay(year: 2027, month: 1, day: day).noon, in: zone) }
        let today = DailyQuotes(collection: quotes)
        XCTAssertEqual(today.quote(.both, on: moment(1))?.id, "invented-character")
        XCTAssertEqual(today.quote(.both, on: moment(2))?.id, "invented-essay")
        XCTAssertEqual(today.quote(.chinese, on: moment(2))?.id, "invented-interview", "Another language, the same day")
        XCTAssertNil(today.quote(.off, on: moment(1)))
        XCTAssertNil(today.quote(.both, on: moment(7)), "Slot 4 is empty")
        XCTAssertNil(DailyQuotes(collection: DailyQuoteCollection(data: nil)).quote(.both, on: moment(1)))
        XCTAssertNil(DailyQuotes(collection: DailyQuoteCollection(data: Data("{".utf8))).quote(.both, on: moment(1)))
    }

    // MARK: The way to the book

    private func book(_ title: String, _ author: String) -> Book {
        Book(id: UUID(), title: title, author: author, fileName: UUID().uuidString, format: .epub, fingerprint: UUID().uuidString)
    }

    func testTheBookRowNeedsOneClearDownloadedMatch() throws {
        let quote = try quote(.english, 1)
        let mine = book("The Invented Novel: A Story", "Writer, Invented"), cloud = book("The Invented Novel", "Invented Writer")
        func row(_ books: [Book], downloaded: [Book]) -> DailyQuoteBook? {
            DailyQuoteBook.row(for: quote, in: books) { book in downloaded.contains { $0.id == book.id } }
        }
        let other = book("The Invented Novel", "Somebody Else"), nameless = book("The Invented Novel", "")
        XCTAssertEqual(row([mine, book("Walden", "Henry David Thoreau")], downloaded: [mine]), .open(mine.id))
        XCTAssertNil(row([mine, cloud], downloaded: [mine]), "Two copies, one of them in iCloud")
        XCTAssertNil(row([cloud], downloaded: []), "Only in iCloud")
        XCTAssertNil(row([], downloaded: []), "The record does not allow Find in Discover")
        XCTAssertNil(row([other], downloaded: [other]), "Another writer's book of that name")
        XCTAssertNil(row([mine, nameless], downloaded: [mine, nameless]), "It may be this book too")
    }

    func testFindInDiscoverNeedsTheRecordsLeave() throws {
        let essay = try record(#"{"id":"c","language":"zh-Hans","slot":1,"words":"编的。","person":{"name":"虚构诗人"},"work":"虚构散文","kind":"essay","book":{"title":"虚构文集","author":"虚构诗人","findInDiscover":true}}"#)
        XCTAssertEqual(DailyQuoteBook.row(for: essay, in: [], isDownloaded: { _ in true }), .find(query: "虚构文集 虚构诗人"))
        let traditional = book("《虛構文集》", "虛構詩人")
        XCTAssertEqual(DailyQuoteBook.row(for: essay, in: [traditional], isDownloaded: { _ in true }), .open(traditional.id))
        XCTAssertNil(DailyQuoteBook.row(for: essay, in: [traditional], isDownloaded: { _ in false }), "An owned book is never looked for elsewhere")
        XCTAssertNil(DailyQuoteBook.row(for: try quote(.chinese, 3), in: [], isDownloaded: { _ in true }), "A single poem")
        XCTAssertNil(DailyQuoteBook.row(for: try quote(.english, 2), in: [], isDownloaded: { _ in true }), "A speech")
        let interview = try record(#"{"id":"e","language":"en","slot":1,"words":"Invented.","person":{"name":"No One"},"work":"A talk","kind":"interview","book":{"title":"A Book","author":"No One","findInDiscover":true}}"#)
        XCTAssertNil(DailyQuoteBook.row(for: interview, in: [], isDownloaded: { _ in true }), "Even when the record names a book")
    }
}
