import XCTest

final class ReaderSeriesEntryUITests: XCTestCase {
    @MainActor private func launch(flow: String, theme: String, noContents: Bool = false) throws -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "-reader.scrolling", flow == "Scroll" ? "YES" : "NO", "-reader.theme", theme]
        app.launchEnvironment["LEAF_UI_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["LEAF_UI_SCENE_GEOMETRY_FIXTURE"] = "1"
        app.launchEnvironment["LEAF_UI_CHAT_MOCK"] = "1"
        app.launchEnvironment["LEAF_UI_ZLIB_MOCK"] = "1"
        app.launchEnvironment["LEAF_UI_APPLE_SPEECH"] = "1"
        app.launchEnvironment["LEAF_UI_SERIES_MANAGEMENT"] = noContents ? "readerNoContents" : "reader"
        if flow != "PDF" {
            let resource = noContents ? "SeriesWithoutContents" : "AboutBook"
            let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: resource, withExtension: "epub"))
            app.launchEnvironment["LEAF_UI_CONTENTS_BOOK"] = try Data(contentsOf: file).base64EncodedString()
            app.launchEnvironment["LEAF_UI_CONTENTS_LOCATOR"] = "section:1"
        }
        app.launch()
        setReaderOrientation(.portrait, app: app)
        registerSceneGeometryCleanup(app: app)
        return app
    }

    @MainActor private func surface(_ app: XCUIApplication, flow: String) -> XCUIElement {
        flow == "PDF" ? app.descendants(matching: .any)["bookPDFView"].firstMatch : app.webViews["bookWebView"]
    }

    @MainActor private func open(_ title: String, flow: String, app: XCUIApplication) {
        let featured = app.buttons["featuredBook"]
        if featured.waitForExistence(timeout: 5), featured.label.contains(title) { featured.tap() }
        else { tapVisibleLibraryCard(app.buttons["book-\(title)"], app: app) }
        let book = surface(app, flow: flow)
        XCTAssertTrue(book.waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["Opening your book…"].waitForNonExistence(timeout: 40))
        if flow != "PDF" { XCTAssertTrue(book.staticTexts.firstMatch.waitForExistence(timeout: 10)) }
        XCTAssertFalse(app.otherElements["readerError"].exists)
    }

    @MainActor private func controls(_ app: XCUIApplication, flow: String) {
        let book = surface(app, flow: flow)
        let close = app.buttons["closeBook"]
        if !close.exists {
            let chat = app.otherElements["readerChatPanel"]
            let y = chat.exists ? (book.frame.minY + 70 + chat.frame.minY) / 2 : book.frame.midY
            let point = app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: book.frame.midX - app.frame.minX, dy: y - app.frame.minY))
            point.tap()
            if !close.waitForExistence(timeout: 2) { point.tap() }
        }
        XCTAssertTrue(close.waitForExistence(timeout: 5))
    }

    @MainActor private func place(_ app: XCUIApplication, flow: String) -> [String] {
        controls(app, flow: flow)
        return [app.staticTexts["readerChapterTitle"].label, app.staticTexts["readerProgressLabel"].label,
                app.sliders["readingProgress"].value as? String ?? ""]
    }

    @MainActor private func roundTrip(_ app: XCUIApplication, title: String, flow: String,
                                      note: String, chat: Bool, noContents: Bool = false) {
        let before = place(app, flow: flow)
        let width = surface(app, flow: flow).frame.width
        let contents = app.buttons[chat ? "readerChatContents" : "Contents"]
        XCTAssertTrue(contents.waitForExistence(timeout: 5))
        contents.tap()
        let entry = app.buttons["readerViewSeries"]
        XCTAssertTrue(entry.waitForExistence(timeout: 8))
        XCTAssertTrue(entry.isHittable, "View series stays visible above the contents list")
        if noContents { XCTAssertTrue(app.staticTexts["No table of contents"].exists) }
        capture("\(note) Contents and View series")
        entry.tap()
        let name = app.staticTexts["seriesPageName"]
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        XCTAssertEqual(name.label, "Harbour")
        let current = app.buttons["seriesOpenRow-\(title)"]
        // Ask Leaf's history remains in the accessibility tree behind the sheet.
        // Scroll the sheet itself, just below its navigation bar.
        let window = app.frame
        let top = app.navigationBars["Series"].frame.maxY
        let height = window.maxY - top
        XCTAssertGreaterThan(height, 70)
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let start = origin.withOffset(CGVector(dx: window.width * 0.5, dy: top - window.minY + height * 0.8))
        let end = origin.withOffset(CGVector(dx: window.width * 0.5, dy: top - window.minY + height * 0.25))
        for _ in 0..<5 where !current.exists || !current.isHittable {
            start.press(forDuration: 0, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0)
        }
        XCTAssertTrue(current.exists, "The current volume is visible after scrolling the Series sheet")
        XCTAssertTrue(current.label.contains("Current volume") || app.staticTexts["Current volume"].exists)
        capture("\(note) open series marks current volume")
        app.buttons["readerSeriesDone"].tap()
        XCTAssertTrue(name.waitForNonExistence(timeout: 8))
        XCTAssertEqual(surface(app, flow: flow).frame.width, width, accuracy: 1)
        XCTAssertEqual(place(app, flow: flow), before, "Opening the series keeps the same reading position")
        if chat { XCTAssertTrue(app.buttons["closeReaderChat"].exists, "Ask Leaf stays open") }
        capture("\(note) return to the book")
    }

    @MainActor private func verify(flow: String, theme: String) throws {
        let app = try launch(flow: flow, theme: theme)
        let title = flow == "PDF" ? "Notes from the Coast" : "The Keeper's Log"
        open(title, flow: flow, app: app)
        controls(app, flow: flow)
        if flow == "PDF" {
            app.buttons["Contents"].tap()
            let page = app.buttons["Page 2"]
            XCTAssertTrue(page.waitForExistence(timeout: 5)); page.tap()
            controls(app, flow: flow)
        }
        app.buttons["Listen"].tap()
        let start = app.buttons["listenFromPage"]
        XCTAssertTrue(start.waitForExistence(timeout: 5)); start.tap()
        let pause = app.buttons["audioPlayPause"]
        expectation(for: NSPredicate(format: "label == %@", "Pause listening"), evaluatedWith: pause)
        waitForExpectations(timeout: 20)
        pause.tap()
        XCTAssertEqual(pause.label, "Resume listening")
        let spoken = app.buttons["listeningSettings"].value as? String ?? ""
        XCTAssertFalse(spoken.isEmpty)
        roundTrip(app, title: title, flow: flow, note: "\(flow) portrait", chat: false)
        XCTAssertEqual(pause.label, "Resume listening")
        XCTAssertEqual(app.buttons["listeningSettings"].value as? String, spoken)

        app.buttons["openReaderChat"].tap()
        let input = app.textViews["readerChatInput"].exists ? app.textViews["readerChatInput"] : app.textFields["readerChatInput"]
        XCTAssertTrue(input.waitForExistence(timeout: 5)); input.tap()
        input.typeText("Keep this series draft")
        let hideKeyboard = app.buttons["Hide keyboard"]
        XCTAssertTrue(hideKeyboard.waitForExistence(timeout: 5)); hideKeyboard.tap()

        setReaderOrientation(.landscapeLeft, app: app)
        roundTrip(app, title: title, flow: flow, note: "\(flow) landscape with Ask Leaf", chat: true)
        XCTAssertEqual(input.value as? String, "Keep this series draft")
        XCTAssertEqual(pause.label, "Resume listening")
        XCTAssertEqual(app.buttons["listeningSettings"].value as? String, spoken)
        app.buttons["closeReaderChat"].tap()
        setReaderOrientation(.portrait, app: app)
        let saved = place(app, flow: flow)
        app.buttons["closeBook"].tap()
        open(title, flow: flow, app: app)
        let reopened = place(app, flow: flow)
        XCTAssertEqual(reopened[0], saved[0])
        if flow == "PDF" { XCTAssertEqual(reopened[1], saved[1]) }
        else {
            let number: (String) -> Int? = { Int($0.prefix(while: \.isNumber)) }
            XCTAssertLessThanOrEqual(abs(try XCTUnwrap(number(reopened[1])) - XCTUnwrap(number(saved[1]))), 1)
        }
        app.buttons["Listen"].tap()
        XCTAssertTrue(app.buttons["resumeSavedListening"].waitForExistence(timeout: 5))
        capture("\(flow) saved listening cursor after reopening")
    }

    @MainActor func testPagesSeriesKeepsReadingListeningAndAskLeaf() throws { try verify(flow: "Pages", theme: "night") }
    @MainActor func testScrollSeriesKeepsReadingListeningAndAskLeaf() throws { try verify(flow: "Scroll", theme: "paper") }
    @MainActor func testPDFSeriesKeepsReadingListeningAndAskLeaf() throws { try verify(flow: "PDF", theme: "day") }

    @MainActor func testContentsWithNoChaptersStillOffersViewSeries() throws {
        let app = try launch(flow: "Pages", theme: "day", noContents: true)
        let title = "Harbour Without Contents"
        open(title, flow: "Pages", app: app)
        roundTrip(app, title: title, flow: "Pages", note: "EPUB without a table of contents", chat: false, noContents: true)
    }
}
