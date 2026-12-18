import XCTest

/// A contents page in a PDF: iOS takes it for a table and loses the lines of its text about half a
/// second after it shows. Highlights, Mark, the selection menu, search and Ask Leaf on such a page.
final class PDFTablePageUITests: XCTestCase {
    private static let names = ["The sea wall", "A lamp still lit", "Two old boats", "The ferry stops", "Bread and salt", "The long sand", "Blue doors", "A quiet street",
                                "The ladder lent", "Gulls at noon", "Rain by night", "The north rocks", "A letter home", "The last cart", "White paint", "Before breakfast"]
    /// iOS does not look for tables in a PDF made by Calendar: with that name on it, the same page keeps its lines.
    private static func book(kept: Bool) -> Data {
        let contents = [PlainPDF.Line(text: "Contents", x: 40, y: 60, size: 22)] + names.enumerated().flatMap { index, name in
            [PlainPDF.Line(text: "Chapter \(index + 1)  \(name)", x: 40, y: 110 + CGFloat(index) * 28, size: 12),
             PlainPDF.Line(text: "\(index * 13 + 1)", x: 360, y: 110 + CGFloat(index) * 28, size: 12)] }
        let prose = (1...3).map { page in PlainPDF.prose(page: page, lines: 14, width: 34).enumerated().map { PlainPDF.Line(text: $0.element, y: 60 + CGFloat($0.offset) * 34, size: 16) } }
        return PlainPDF.data([contents] + prose, info: kept ? "/Creator (Calendar) /Producer (iOS Version 27.3)" : "")
    }
    @MainActor private func launch(kept: Bool = false, speech: Bool = false, probe: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "-reader.theme", "day", "-audio.speed.times", "0.75", "-audio.followsText", "YES"]
        app.launchEnvironment["LEAF_UI_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["LEAF_UI_CHAT_MOCK"] = "1"
        if probe { app.launchEnvironment["LEAF_UI_CHAT_CONTEXT_PROBE"] = "1" }
        if speech { app.launchEnvironment["LEAF_UI_APPLE_SPEECH"] = "1" }
        app.launchEnvironment["LEAF_UI_CONTENTS_BOOK"] = Self.book(kept: kept).base64EncodedString()
        app.launchEnvironment["LEAF_UI_CONTENTS_FORMAT"] = "pdf"
        app.launchEnvironment["LEAF_UI_CONTENTS_LOCATOR"] = "pdf:0"
        app.launch()
        addTeardownBlock { @MainActor in app.terminate() }
        openBook(app)
        return app
    }
    @MainActor private func openBook(_ app: XCUIApplication) {
        tapVisibleLibraryCard(app.buttons["book-Contents Location"], app: app)
        XCTAssertTrue(surface(app).waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Opening your book…"].waitForNonExistence(timeout: 60))
        Thread.sleep(forTimeInterval: 4) // iOS has looked at the page by now.
    }
    @MainActor private func surface(_ app: XCUIApplication) -> XCUIElement { app.descendants(matching: .any)["bookPDFView"].firstMatch }
    @MainActor private func controls(_ shown: Bool, _ app: XCUIApplication) {
        let close = app.buttons["closeBook"]
        for _ in 0..<3 where close.exists != shown {
            surface(app).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            _ = shown ? close.waitForExistence(timeout: 2) : close.waitForNonExistence(timeout: 2)
        }
        XCTAssertEqual(close.exists, shown)
        Thread.sleep(forTimeInterval: 0.5)
    }
    /// A point of the paper (420 x 595, fitted to the width) on the screen; the page stands in the middle of the book.
    @MainActor private func point(_ x: CGFloat, row: Int, _ app: XCUIApplication) -> XCUICoordinate {
        let book = surface(app).frame, report = (surface(app).value as? String).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        let scale = CGFloat((report?["scale"] as? [Double])?.first ?? Double(book.width / 420)), offset = CGFloat((report?["offset"] as? [Double])?.last ?? 0)
        let y = 110 + CGFloat(row) * 28 - 4
        print("PLACE scale \(scale) offset \(offset) book \(book)")
        return app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: book.minX + (book.width - 420 * scale) / 2 + x * scale - app.frame.minX, dy: book.minY - offset + y * scale - app.frame.minY))
    }
    @MainActor private func report(_ what: String, _ app: XCUIApplication) {
        let ask = app.buttons["selection-ask"]
        print("TABLE \(what): surface \(surface(app).value ?? "nil"); menu \(ask.exists ? "\(ask.frame) \(ask.value ?? "")" : "none")")
        capture(what)
    }

    @MainActor func testHighlightOfALine() { highlightOfALine(kept: false) }
    @MainActor func testHighlightOfALineKept() { highlightOfALine(kept: true) }
    @MainActor private func highlightOfALine(kept: Bool) {
        continueAfterFailure = true
        let app = launch(kept: kept)
        report("The page", app)
        point(50, row: 6, app).press(forDuration: 1.2, thenDragTo: point(165, row: 6, app), withVelocity: .slow, thenHoldForDuration: 0.4)
        report("Line 7 selected", app)
        let highlight = app.buttons["selection-highlight"]
        XCTAssertTrue(highlight.waitForExistence(timeout: 5)); guard highlight.exists else { return }
        highlight.tap(); Thread.sleep(forTimeInterval: 1)
        report("Line 7 highlighted", app)
        reopen(app)
        print("TABLE \(kept ? "kept" : "as today"), notes: \(app.buttons.allElementsBoundByIndex.map(\.label).filter { $0.contains("Chapter 7") })")
    }
    /// Closes the app, opens the book again and goes to its first page.
    @MainActor private func reopen(_ app: XCUIApplication) {
        Thread.sleep(forTimeInterval: 1)
        app.terminate(); app.launch(); openBook(app)
        report("Reopened where it was", app)
        controls(true, app)
        for _ in 0..<4 where app.buttons["previousPage"].isEnabled { app.buttons["previousPage"].tap(); Thread.sleep(forTimeInterval: 0.7) }
        controls(false, app); Thread.sleep(forTimeInterval: 3)
        report("Reopened, page 1", app)
        controls(true, app); app.buttons["closeBook"].tap(); app.selectTab("Bookmarks")
        app.segmentedControls["librarySavedPassageFilter"].buttons["Highlights & notes"].tap(); Thread.sleep(forTimeInterval: 1)
        capture("Highlights in Bookmarks")
    }
    @MainActor func testSelectionMenuAndAskLeaf() { selectionMenuAndAskLeaf(kept: false) }
    @MainActor func testSelectionMenuAndAskLeafKept() { selectionMenuAndAskLeaf(kept: true) }
    @MainActor private func selectionMenuAndAskLeaf(kept: Bool) {
        continueAfterFailure = true
        let app = launch(kept: kept, probe: true)
        point(130, row: 12, app).press(forDuration: 1.2)
        report("A word selected in line 13", app)
        let ask = app.buttons["selection-ask"]
        XCTAssertTrue(ask.waitForExistence(timeout: 5)); guard ask.exists else { return }
        ask.tap()
        let passage = app.staticTexts["chatSelectedPassage"]
        XCTAssertTrue(passage.waitForExistence(timeout: 5)); print("TABLE quoted \(passage.label)")
        let input = app.textFields["readerChatInput"].exists ? app.textFields["readerChatInput"] : app.textViews["readerChatInput"]
        input.tap(); input.typeText("What is this?"); capture("The word quoted in Ask Leaf")
        app.buttons["sendReaderChat"].tap(); Thread.sleep(forTimeInterval: 4)
        capture("Ask Leaf's reply")
        print("TABLE reply \(app.textViews.allElementsBoundByIndex.map(\.label).joined(separator: " / ").prefix(3000))")
    }
    @MainActor func testSearch() {
        continueAfterFailure = true
        let app = launch()
        controls(true, app); app.buttons["Contents"].tap()
        let search = app.searchFields["Search this book"]
        if !search.waitForExistence(timeout: 4) { print("TABLE contents \(app.debugDescription)") }
        capture("Contents"); guard search.exists else { XCTFail("no search field"); return }
        search.tap(); search.typeText("doors\n"); Thread.sleep(forTimeInterval: 1.5)
        capture("Search results")
        print("TABLE results \(app.buttons.allElementsBoundByIndex.map(\.label).filter { $0.contains("doors") || $0.contains("Page") })")
        let result = app.buttons.matching(identifier: "contentsSearchResult").firstMatch
        if result.exists { result.tap(); Thread.sleep(forTimeInterval: 2); capture("At the search result") }
    }
    @MainActor func testMarkInListen() { markInListen(kept: false) }
    @MainActor func testMarkInListenKept() { markInListen(kept: true) }
    @MainActor private func markInListen(kept: Bool) {
        continueAfterFailure = true
        let app = launch(kept: kept, speech: true)
        controls(true, app); app.buttons["Listen"].tap()
        XCTAssertTrue(app.buttons["listenFromPage"].waitForExistence(timeout: 5)); app.buttons["listenFromPage"].tap()
        let mark = app.buttons["markSpokenSentence"], pause = app.buttons["audioPlayPause"]
        let playing = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in mark.exists && mark.isEnabled && pause.label == "Pause listening" }, object: app)
        XCTAssertEqual(XCTWaiter.wait(for: [playing], timeout: 30), .completed)
        Thread.sleep(forTimeInterval: 8)
        report("Listening", app)
        mark.tap(); let feedback = app.staticTexts["spokenMarkFeedback"]
        _ = feedback.waitForExistence(timeout: 5); print("TABLE mark said \(feedback.exists ? feedback.label : "nothing"); spoken \(app.staticTexts["spokenPassage"].exists ? app.staticTexts["spokenPassage"].label : "")")
        pause.tap(); Thread.sleep(forTimeInterval: 1)
        report("Marked while listening", app)
        app.buttons["audioStop"].exists ? app.buttons["audioStop"].tap() : ()
        reopen(app)
    }
}
