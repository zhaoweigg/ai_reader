import XCTest

/// Continue reading in Library: every book in progress in a row swiped sideways, the long-press
/// menu with Undo, Almost done with its own Mark as finished, and the row at the largest text
/// in Day, Paper and Night and in landscape. The fixture opens `books` books at staggered times:
/// The Art of Noticing 42%, A Short History of Stars 97%, Notes from the Coast 18%, A Field Guide
/// to Slow Days opened only, then made-up Shelf Books.
final class ContinueReadingUITests: XCTestCase {
    @MainActor private func launch(books: Int, theme: String? = nil, largestText: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        if largestText { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        if let theme { app.launchArguments += ["-reader.theme", theme] }
        app.launchEnvironment["LEAF_UI_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["LEAF_UI_ZLIB_MOCK"] = "1"
        app.launchEnvironment["LEAF_UI_CHAT_MOCK"] = "1"
        app.launchEnvironment["LEAF_UI_SCENE_GEOMETRY_FIXTURE"] = "1"
        app.launchEnvironment["LEAF_UI_SHELF_BOOKS"] = "\(books)"
        app.launch()
        setReaderOrientation(.portrait, app: app)
        registerSceneGeometryCleanup(app: app)
        XCTAssertTrue(app.buttons["featuredBook"].waitForExistence(timeout: 15))
        return app
    }

    @MainActor private func card(_ title: String, _ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["shelfCard-\(title)"].firstMatch
    }
    @MainActor private func longPress(_ element: XCUIElement, _ app: XCUIApplication) {
        XCTAssertTrue(element.waitForExistence(timeout: 5))
        pressVisibleCentre(of: element, in: app, duration: 1.2)
    }
    @MainActor private func swipeShelf(_ app: XCUIApplication, left: Bool = true) {
        let shelf = app.scrollViews["continueReadingShelf"]
        let from = shelf.coordinate(withNormalizedOffset: CGVector(dx: left ? 0.85 : 0.15, dy: 0.3))
        from.press(forDuration: 0, thenDragTo: shelf.coordinate(withNormalizedOffset: CGVector(dx: left ? 0.15 : 0.85, dy: 0.3)))
    }
    @MainActor private func waitFor(_ element: XCUIElement, label: String) -> Bool {
        let match = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", label), object: element)
        return XCTWaiter.wait(for: [match], timeout: 5) == .completed
    }
    /// Swipes the row until `element` is fully in view.
    @MainActor private func reveal(_ element: XCUIElement, _ app: XCUIApplication) {
        XCTAssertTrue(element.waitForExistence(timeout: 5))
        for _ in 0..<5 where visibleFrame(of: element, in: app).width < element.frame.width - 1 {
            swipeShelf(app, left: element.frame.midX > app.frame.midX)
        }
    }
    /// The row keeps one height: every card as tall as the tallest, the next card's edge in view.
    @MainActor private func assertRow(_ titles: [String], _ app: XCUIApplication, _ note: String) {
        let frames = titles.map { card($0, app).frame }
        let evidence = XCTAttachment(string: "\(note): app \(app.frame)\n" + zip(titles, frames).map { "\($0): \($1)" }.joined(separator: "\n"))
        evidence.name = "Shelf geometry \(note)"; evidence.lifetime = .keepAlways; add(evidence)
        for frame in frames.dropFirst() { XCTAssertEqual(frame.height, frames[0].height, accuracy: 1, "\(note): every card as tall as the tallest") }
        // The row scrolls to the screen edge, under the landscape safe area too; the first card keeps the page margin.
        let peek = app.frame.maxX - frames[1].minX
        XCTAssertGreaterThanOrEqual(peek, 10, "\(note): the next card's edge shows")
        XCTAssertLessThanOrEqual(peek, 40, "\(note): only the next card's edge shows")
        XCTAssertGreaterThanOrEqual(frames[0].minX, 24, "\(note): the first card keeps its margin")
    }

    @MainActor func testOneBookInProgressIsTodaysSingleCard() {
        let app = launch(books: 1)
        let featured = app.buttons["featuredBook"]
        XCTAssertTrue(featured.label.contains("The Art of Noticing"), featured.label)
        XCTAssertTrue(featured.label.contains("42% read"), featured.label)
        XCTAssertFalse(app.scrollViews["continueReadingShelf"].exists, "One book is not a row")
        let frame = card("The Art of Noticing", app).frame
        XCTAssertEqual(frame.width, app.frame.width - 48, accuracy: 2, "Full width inside the page margins, as before")
        capture("Continue reading, one book")
    }

    @MainActor func testSeveralBooksMostRecentFirstWithPeekAlmostDoneAndSeeAll() {
        let app = launch(books: 7)
        let featured = app.buttons["featuredBook"]
        XCTAssertTrue(featured.label.contains("The Art of Noticing"), "Most recently read first: \(featured.label)")
        XCTAssertTrue(featured.label.contains("Continue reading"), featured.label)
        let stars = app.buttons["continueReading-A Short History of Stars"]
        XCTAssertTrue(stars.exists)
        XCTAssertTrue(stars.label.contains("Almost done"), stars.label)
        XCTAssertTrue(stars.label.contains("Read "), "Later cards say when they were read: \(stars.label)")
        XCTAssertTrue(app.buttons["markFinished-A Short History of Stars"].exists, "Almost done offers Mark as finished on the card")
        XCTAssertTrue(app.buttons["continueReading-A Field Guide to Slow Days"].label.contains("Just started"))
        XCTAssertFalse(app.buttons["continueReading-A Field Guide to Slow Days"].label.contains("0%"))
        XCTAssertFalse(app.buttons["continueReading-Shelf Book 3"].exists, "At most six books")
        assertRow(["The Art of Noticing", "A Short History of Stars", "Notes from the Coast"], app, "portrait")
        capture("Continue reading, several books")

        swipeShelf(app)
        let starsCard = card("A Short History of Stars", app)
        XCTAssertLessThan(abs(starsCard.frame.minX - 24), 6, "Swiping snaps card by card: \(starsCard.frame)")
        capture("Continue reading, Almost done card")

        let seeAll = app.buttons["continueReadingSeeAll"]
        for _ in 0..<6 where visibleFrame(of: seeAll, in: app).width < 60 { swipeShelf(app) }
        XCTAssertTrue(seeAll.label.contains("7"), seeAll.label)
        capture("Continue reading, See all")
        seeAll.leafTapVisible(in: app)
        XCTAssertTrue(app.buttons["Reading"].waitForExistence(timeout: 5))
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isSelected == true"), object: app.buttons["Reading"])
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 5), .completed, "See all opens the books in progress")
        // The shelf stays above the tabs (switching a tab moves nothing above them); See all
        // scrolls the tabs into view instead.
        assertOnScreen(app.segmentedControls["libraryFilter"], in: app, "See all brings the Library tabs into view")
        XCTAssertTrue(app.buttons["book-Shelf Book 3"].waitForExistence(timeout: 5), "The seventh book is under Reading")
    }

    @MainActor func testLongPressMenuRemovesAndMarksFinishedWithUndoAndAboutMarksToo() {
        let app = launch(books: 3)
        let featured = app.buttons["featuredBook"]
        longPress(featured, app)
        XCTAssertTrue(app.buttons["Mark as finished"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Remove from Continue reading"].exists)
        XCTAssertTrue(app.buttons["About this book"].exists)
        XCTAssertFalse(app.buttons["Remove book"].exists, "Removing the book from the library is not on the shelf menu")
        capture("Continue reading, long-press menu")

        app.buttons["Remove from Continue reading"].tap()
        let undoBar = app.descendants(matching: .any)["continueReadingUndo"]
        XCTAssertTrue(undoBar.waitForExistence(timeout: 5))
        assertOnScreen(app.buttons["undoContinueReading"], in: app, overBars: true, "Undo shows in full")
        capture("Continue reading, removed with Undo")
        XCTAssertTrue(waitFor(featured, label: "A Short History of Stars"), "Off the shelf: \(featured.label)")
        app.buttons["undoContinueReading"].leafTapVisible(in: app)
        XCTAssertTrue(waitFor(featured, label: "The Art of Noticing"), "Undo puts it back: \(featured.label)")

        reveal(app.buttons["markFinished-A Short History of Stars"], app)
        app.buttons["markFinished-A Short History of Stars"].leafTapVisible(in: app)
        XCTAssertTrue(undoBar.waitForExistence(timeout: 5))
        XCTAssertTrue(undoBar.staticTexts.element(boundBy: 0).label.contains("finished"))
        XCTAssertTrue(app.buttons["continueReading-A Short History of Stars"].waitForNonExistence(timeout: 3), "A finished book leaves the shelf")
        app.buttons["undoContinueReading"].leafTapVisible(in: app)
        XCTAssertTrue(app.buttons["continueReading-A Short History of Stars"].waitForExistence(timeout: 5), "Undo un-finishes it")

        // About this book marks it too, from the shelf card's menu.
        reveal(app.buttons["continueReading-Notes from the Coast"], app)
        longPress(app.buttons["continueReading-Notes from the Coast"], app)
        app.buttons["About this book"].tap()
        let about = app.buttons["aboutFinished"]
        for _ in 0..<3 where !about.waitForExistence(timeout: 3) { app.swipeUp() }
        XCTAssertEqual(about.label, "Mark as finished")
        about.leafTapVisible(in: app)
        XCTAssertTrue(waitFor(about, label: "Mark as unfinished"), about.label)
        capture("About this book, finished by hand")
        app.buttons["closeBookAbout"].tap()
        XCTAssertTrue(app.buttons["continueReading-Notes from the Coast"].waitForNonExistence(timeout: 3), "Finished in About leaves the shelf")
    }

    @MainActor func testTheRowAtTheLargestTextInDayPaperNightAndInLandscape() {
        for theme in ["day", "paper", "night"] {
            let app = launch(books: 3, theme: theme, largestText: true)
            let featured = app.buttons["featuredBook"]
            XCTAssertTrue(featured.label.contains("The Art of Noticing"))
            assertRow(["The Art of Noticing", "A Short History of Stars", "Notes from the Coast"], app, "largest text \(theme)")
            XCTAssertTrue(app.buttons["markFinished-A Short History of Stars"].exists)
            capture("Continue reading, largest text, \(theme)")
            if theme == "night" {
                setReaderOrientation(.landscapeLeft, app: app)
                XCTAssertTrue(featured.waitForExistence(timeout: 5))
                assertRow(["The Art of Noticing", "A Short History of Stars", "Notes from the Coast"], app, "landscape \(theme)")
                capture("Continue reading, landscape, \(theme)")
                setReaderOrientation(.portrait, app: app)
            }
            app.terminate()
        }
    }
}
