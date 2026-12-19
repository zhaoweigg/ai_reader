import UIKit
import XCTest

/// Quote of the day: the Library's top, the details and the setting. The lines are invented;
/// the books are the sync fixture's, two on this device and one only in iCloud.
final class DailyQuoteUITests: XCTestCase {
    /// With Both: 1 January English 1, 2 January Chinese 1, 3 January English 2, and so on.
    private static let quotes = """
    {"version": 1, "quotes": [
      {"id": "ui-noticing", "language": "en", "slot": 1, "words": "This line is invented, and it runs over two lines at least.",
       "person": {"name": "Invented Writer", "years": "1901–1980"}, "speaker": "The Tester", "work": "The Art of Noticing", "kind": "book",
       "place": "Chapter One", "date": {"means": "firstPublished", "year": 1950}, "edition": {"title": "An invented first edition", "page": "12"},
       "meaning": "Said about the test itself.", "book": {"title": "The Art of Noticing", "author": "Leaf Editions"}},
      {"id": "ui-poem", "language": "zh-Hans", "slot": 1, "words": "编出一行诗，测试它的字。", "person": {"name": "虚构诗人", "years": "1900—1970"},
       "work": "虚构诗", "kind": "poem", "place": "全诗", "date": {"means": "written", "year": 1076}, "edition": {"title": "虚构诗集"}},
      {"id": "ui-almanac", "language": "en", "slot": 2, "words": "A book in iCloud only has no row.", "person": {"name": "Leaf Editions"},
       "work": "Harbour Almanac", "kind": "book", "book": {"title": "Harbour Almanac", "author": "Leaf Editions", "findInDiscover": true}},
      {"id": "ui-speech", "language": "zh-Hans", "slot": 2, "words": "这句话是为测试编的，从来没有人在任何地方说过。", "person": {"name": "虚构讲者"},
       "work": "在虚构学院毕业典礼上的讲话", "kind": "speech", "venue": "虚构学院2012年毕业典礼", "date": {"means": "spoken", "year": 2012, "month": 12, "day": 7},
       "edition": {"title": "虚构学院刊载的全文", "time": "12:30"}},
      {"id": "ui-found", "language": "en", "slot": 3, "words": "Nobody has this book yet.", "person": {"name": "Ina Garten"},
       "work": "Simply Ina", "kind": "book", "book": {"title": "Simply Ina", "author": "Ina Garten", "findInDiscover": true}}
    ]}
    """

    @MainActor private func launch(day: String = "2027-01-01T10:00:00", theme: String = "day", largest: Bool = false, chinese: Bool = false,
                                   id: UUID = UUID(), quotes: String? = DailyQuoteUITests.quotes, cloudBook: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "-reader.theme", theme]
        app.launchArguments += chinese ? ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"] : ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if largest { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launchEnvironment = ["LEAF_UI_TEST_ID": id.uuidString, "LEAF_UI_SYNC_FIXTURE": "1", "LEAF_UI_BESTSELLERS_MOCK": "1", "LEAF_UI_CHAT_MOCK": "1",
                                 "LEAF_UI_DAILY_QUOTE_CLOCK": day]
        app.launchEnvironment["LEAF_UI_DAILY_QUOTES"] = quotes
        // Puts Harbour Almanac in iCloud Drive only.
        if cloudBook { app.launchEnvironment["LEAF_UI_SAVED_SEARCH_FIXTURE"] = "1" }
        app.launch()
        XCTAssertTrue(app.buttons["openSeries"].waitForExistence(timeout: 15))
        return app
    }

    @MainActor private func quote(_ app: XCUIApplication) -> XCUIElement { app.buttons["dailyQuote"] }
    @MainActor private func greeting(_ app: XCUIApplication) -> XCUIElement { app.staticTexts["Your books. Your pace."] }
    @MainActor private func text(_ id: String, _ app: XCUIApplication) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    @MainActor private func open(_ app: XCUIApplication) {
        XCTAssertTrue(quote(app).waitForExistence(timeout: 5))
        quote(app).tap()
        XCTAssertTrue(app.buttons["closeDailyQuote"].waitForExistence(timeout: 5))
    }
    /// A choice in the menu, by its own name in each language.
    @MainActor private func choose(_ choice: String, from menu: String, in app: XCUIApplication) {
        // In a Form only the value at the row's end opens the menu.
        if menu == "dailyQuoteSetting" { text(menu, app).coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap() }
        else { tapVisibleCentre(of: text(menu, app), in: app) }
        let item = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != %@", choice, menu)).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), choice)
        item.tap()
    }
    @MainActor private func frames(_ app: XCUIApplication) -> [CGRect] {
        [app.buttons["openReadingPlaces"], app.buttons["openSeries"], app.buttons["featuredBook"]].map(\.frame)
    }

    // MARK: The Library

    @MainActor func testTheQuoteAndTheGreetingLeaveTheBooksAtTheSameHeight() {
        let id = UUID()
        let app = launch(id: id)
        XCTAssertTrue(quote(app).label.hasPrefix("Quote of the day. This line is invented"), quote(app).label)
        XCTAssertTrue(quote(app).label.hasSuffix("Invented Writer, The Art of Noticing"), quote(app).label)
        XCTAssertFalse(greeting(app).exists)
        let withQuote = frames(app)
        capture("Library with a quote")
        open(app)
        choose("Off", from: "dailyQuoteChoice", in: app)
        XCTAssertTrue(app.buttons["closeDailyQuote"].waitForNonExistence(timeout: 5), "Off closes the details")
        XCTAssertTrue(greeting(app).waitForExistence(timeout: 5))
        XCTAssertFalse(quote(app).exists)
        capture("Library with Off")
        for (on, off) in zip(withQuote, frames(app)) { XCTAssertEqual(on.minY, off.minY, accuracy: 0.5); XCTAssertEqual(on.height, off.height, accuracy: 0.5) }
        app.terminate()
        // Off is kept, and Settings shows the same choice.
        let again = launch(id: id)
        XCTAssertTrue(greeting(again).waitForExistence(timeout: 5))
        again.selectTab("Settings")
        let setting = text("dailyQuoteSetting", again)
        revealSettingsRow(setting, app: again)
        capture("Settings")
        choose("English", from: "dailyQuoteSetting", in: again)
        capture("Settings with English")
        again.selectTab("Library")
        XCTAssertTrue(quote(again).waitForExistence(timeout: 5))
        XCTAssertTrue(quote(again).label.contains("This line is invented"))
    }

    @MainActor func testAMissingCollectionAndAnEmptyDayShowTheGreeting() {
        var app = launch(quotes: "none")
        XCTAssertTrue(greeting(app).waitForExistence(timeout: 5))
        XCTAssertFalse(quote(app).exists)
        app.terminate()
        app = launch(day: "2027-01-07T10:00:00")
        XCTAssertTrue(greeting(app).waitForExistence(timeout: 5), "No record in slot 4")
        XCTAssertFalse(quote(app).exists)
    }

    @MainActor func testTouchAndHoldOffersShareAndTurnOff() {
        let app = launch()
        XCTAssertTrue(quote(app).waitForExistence(timeout: 5))
        pressVisibleCentre(of: quote(app), in: app, duration: 1)
        XCTAssertTrue(app.buttons["Share quote"].waitForExistence(timeout: 5))
        capture("Touch and hold")
        app.buttons["Turn off"].tap()
        XCTAssertTrue(greeting(app).waitForExistence(timeout: 5))
    }

    // MARK: The details

    @MainActor func testDetailsShowTheSourceAndANewLanguageAtOnce() {
        let app = launch()
        open(app)
        XCTAssertEqual(text("dailyQuoteDate", app).label, "Friday, January 1")
        XCTAssertEqual(text("dailyQuotePerson", app).label, "Invented Writer 1901–1980")
        XCTAssertEqual(text("dailyQuoteMeaning", app).label, "Said about the test itself.")
        for (row, value) in ["speaker": "The Tester, a character", "from": "The Art of Noticing", "where": "Chapter One", "date": "1950", "edition": "An invented first edition, p. 12"] {
            XCTAssertTrue(text("dailyQuoteRow-\(row)", app).label.hasSuffix(value), text("dailyQuoteRow-\(row)", app).label)
        }
        capture("Details")
        choose("中文", from: "dailyQuoteChoice", in: app)
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS '编出一行诗'"), object: text("dailyQuoteWords", app))
        wait(for: [changed], timeout: 5)
        XCTAssertEqual(text("dailyQuoteDate", app).label, "Friday, January 1", "The same day")
        XCTAssertFalse(app.buttons["openDailyQuoteBook"].exists, "A single poem has no book")
        capture("Details after choosing Chinese")
        app.buttons["shareDailyQuote"].tap()
        XCTAssertTrue(app.otherElements["ActivityListView"].waitForExistence(timeout: 10) || app.buttons["Copy"].exists)
        capture("Share")
    }

    @MainActor func testMidnightChangesTheLibraryAndLeavesOpenDetailsAlone() {
        let app = launch(day: "2027-01-01T23:59:35")
        open(app)
        let words = text("dailyQuoteWords", app)
        XCTAssertTrue(words.label.hasPrefix("This line is invented"))
        RunLoop.current.run(until: Date().addingTimeInterval(32))
        XCTAssertTrue(words.label.hasPrefix("This line is invented"), "Open details keep their quote")
        XCTAssertEqual(text("dailyQuoteDate", app).label, "Friday, January 1")
        app.buttons["closeDailyQuote"].tap()
        XCTAssertTrue(words.waitForNonExistence(timeout: 5))
        XCTAssertTrue(quote(app).label.contains("编出一行诗"), quote(app).label)
        capture("Library after midnight")
    }

    @MainActor func testMidnightChangesAnOpenLibrary() {
        let app = launch(day: "2027-01-01T23:59:40")
        XCTAssertTrue(quote(app).label.contains("This line is invented"))
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS '编出一行诗'"), object: quote(app))
        wait(for: [changed], timeout: 30)
    }

    // MARK: The way to the book

    @MainActor func testTheWayToTheBook() {
        var app = launch(day: "2027-01-03T10:00:00", cloudBook: true)
        let cloud = app.descendants(matching: .any)["book-Harbour Almanac"].firstMatch
        for _ in 0..<6 where !cloud.exists { app.swipeUp() }
        XCTAssertTrue(cloud.exists, "Synced before the details open")
        app.selectTab("Library") // a tap on the open tab scrolls to its top
        app.swipeDown(); app.swipeDown(); app.swipeDown()
        open(app)
        XCTAssertTrue(app.buttons["shareDailyQuote"].exists)
        XCTAssertFalse(app.buttons["findDailyQuoteBook"].exists, "In iCloud only: no row, also not to Discover")
        XCTAssertFalse(app.buttons["openDailyQuoteBook"].exists)
        capture("No row for a book in iCloud")
        app.terminate()

        app = launch(day: "2027-01-05T10:00:00")
        open(app)
        let find = app.buttons["findDailyQuoteBook"]
        XCTAssertTrue(find.label.contains("Searches Z-Library for Simply Ina and Ina Garten"), find.label)
        capture("Find in Discover")
        tapVisibleCentre(of: find, in: app)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'catalogBook-'")).firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(app.textFields["zlibrarySearchField"].value as? String, "Simply Ina Ina Garten")
        capture("Discover")
        app.terminate()

        app = launch()
        open(app)
        tapVisibleCentre(of: app.buttons["openDailyQuoteBook"], in: app)
        XCTAssertTrue(app.buttons["closeBook"].waitForExistence(timeout: 20) || app.webViews["bookWebView"].exists)
        capture("The book")
    }

    // MARK: Large text, themes and languages

    @MainActor func testLargestText() {
        let app = launch(largest: true)
        XCTAssertTrue(quote(app).label.contains("This line is invented"), "VoiceOver still reads the whole line")
        capture("Library, largest text")
        open(app)
        capture("Details, largest text")
        for id in ["dailyQuoteRow-edition", "shareDailyQuote", "openDailyQuoteBook", "dailyQuoteChoice"] {
            let row = text(id, app)
            for _ in 0..<12 where !(row.exists && row.frame.midY < app.frame.maxY - 60 && row.frame.midY > 120) {
                let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
                from.press(forDuration: 0, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)))
            }
            XCTAssertTrue(row.exists && row.frame.midY < app.frame.maxY, id)
            capture("Largest text, \(id)")
        }
        choose("Off", from: "dailyQuoteChoice", in: app)
        XCTAssertTrue(greeting(app).waitForExistence(timeout: 5))
    }

    @MainActor func testChineseControls() {
        let app = launch(day: "2027-01-04T10:00:00", theme: "night", chinese: true)
        XCTAssertTrue(quote(app).label.hasPrefix("每日名言. 这句话是为测试编的"), quote(app).label)
        capture("Chinese, Library")
        open(app)
        XCTAssertEqual(text("dailyQuoteDate", app).label, "1月4日 星期一")
        XCTAssertTrue(text("dailyQuoteRow-date", app).label.contains("2012年12月7日"))
        XCTAssertEqual(app.buttons["shareDailyQuote"].label, "分享名言")
        capture("Chinese, details")
        tapVisibleCentre(of: text("dailyQuoteChoice", app), in: app)
        XCTAssertTrue(app.buttons["关闭"].waitForExistence(timeout: 5))
        capture("Chinese, the four choices")
        app.buttons["中英文交替"].firstMatch.tap()
        XCTAssertTrue(app.buttons["English"].waitForNonExistence(timeout: 5), "The menu is closed")
        app.buttons["closeDailyQuote"].tap()
        app.selectTab("Settings")
        revealSettingsRow(text("dailyQuoteSetting", app), app: app)
        capture("Chinese, Settings")
    }

    /// The longest lines of the real collection, whole in the Library and in the details.
    @MainActor func testTheLongestLinesOfTheCollection() {
        for day in ["2027-05-01", "2027-06-04", "2027-06-16", "2027-07-27", "2027-09-23", "2027-01-22"] {
            let app = launch(day: "\(day)T10:00:00", theme: "paper", quotes: nil)
            XCTAssertTrue(quote(app).waitForExistence(timeout: 5), day)
            capture("Collection \(day), Library")
            open(app)
            capture("Collection \(day), details")
            app.terminate()
        }
    }

    @MainActor func testEveryTheme() {
        for theme in ["day", "paper", "night", "sepia", "sage", "dusk", "black"] {
            let app = launch(theme: theme)
            XCTAssertTrue(quote(app).waitForExistence(timeout: 5), theme)
            capture("\(theme), Library")
            open(app)
            capture("\(theme), details")
            app.terminate()
        }
    }
}
