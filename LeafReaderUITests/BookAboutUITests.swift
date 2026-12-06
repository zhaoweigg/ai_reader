import XCTest

/// About this book in Library: the book's own description, attributed scores with how they
/// were matched, and for a finished book a private verdict with one favorite passage.
final class BookAboutUITests: XCTestCase {
    @MainActor private func launch(finishedFixture: Bool = false, reviewsFailure: Bool = false, largeType: Bool = false,
                                   theme: String? = nil, testID: String = UUID().uuidString) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        if largeType { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityM"] }
        if let theme { app.launchArguments += ["-reader.theme", theme] }
        app.launchEnvironment["LEAF_UI_TEST_ID"] = testID
        app.launchEnvironment["LEAF_UI_CHAT_MOCK"] = "1"
        app.launchEnvironment["LEAF_UI_ZLIB_MOCK"] = "1"
        app.launchEnvironment["LEAF_UI_SCENE_GEOMETRY_FIXTURE"] = "1"
        if finishedFixture {
            let fixture = Bundle(for: BookAboutUITests.self).url(forResource: "AboutBook", withExtension: "epub")!
            app.launchEnvironment["LEAF_UI_CONTENTS_BOOK"] = try! Data(contentsOf: fixture).base64EncodedString()
            app.launchEnvironment["LEAF_UI_CONTENTS_LOCATOR"] = "section:0"
            app.launchEnvironment["LEAF_UI_ABOUT_FINISHED"] = "1"
        }
        if reviewsFailure { app.launchEnvironment["LEAF_UI_BOOK_REVIEWS_FAILURE"] = "1" }
        app.launch()
        XCTAssertTrue(app.buttons["openLibraryChat"].waitForExistence(timeout: 10))
        registerSceneGeometryCleanup(app: app)
        return app
    }

    @MainActor private func chatInput(_ app: XCUIApplication) -> XCUIElement {
        app.textFields["readerChatInput"].exists ? app.textFields["readerChatInput"] : app.textViews["readerChatInput"]
    }

    /// Long-presses a Library card and chooses About this book from its menu.
    @MainActor private func openAbout(_ title: String, app: XCUIApplication) {
        let card = app.buttons["book-\(title)"]
        for _ in 0..<4 where !card.waitForExistence(timeout: 3) { app.scrollViews.firstMatch.swipeUp() }
        for _ in 0..<6 where visibleLibraryCardFrame(card, app: app).height < 120 { app.scrollViews.firstMatch.swipeUp() }
        pressVisibleCentre(of: card, in: app, duration: 1.2)
        let action = app.buttons["About this book"]
        XCTAssertTrue(action.waitForExistence(timeout: 5), "The book's menu offers About this book")
        action.tap()
        XCTAssertTrue(app.otherElements["bookAbout"].waitForExistence(timeout: 5) || app.scrollViews["bookAbout"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.navigationBars["About this book"].waitForExistence(timeout: 5))
    }

    @MainActor private func closeAbout(_ app: XCUIApplication) {
        app.buttons["closeBookAbout"].tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.navigationBars["About this book"])
        waitForExpectations(timeout: 5)
    }

    /// Scrolls the sheet until `element` is fully visible below its navigation bar.
    @MainActor private func reveal(_ element: XCUIElement, app: XCUIApplication) {
        XCTAssertTrue(element.waitForExistence(timeout: 8), "Missing \(element.identifier)")
        let sheet = app.scrollViews.firstMatch
        for _ in 0..<8 where visibleFrame(of: element, in: app).height < min(element.frame.height, 30) {
            let start = sheet.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
            start.press(forDuration: 0, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -220)), withVelocity: .default, thenHoldForDuration: 0.1)
        }
    }

    @MainActor func testAboutAFinishedBookShowsItsDescriptionAndScoresAndKeepsAPrivateVerdict() {
        continueAfterFailure = false
        let testID = UUID().uuidString
        var app = launch(finishedFixture: true, testID: testID)

        // A Library chat draft survives About being opened, closed and reopened.
        app.buttons["openLibraryChat"].tap()
        XCTAssertTrue(chatInput(app).waitForExistence(timeout: 5))
        chatInput(app).tap(); chatInput(app).typeText("Keep this Library draft")
        app.buttons["closeReaderChat"].tap()

        openAbout("The Keeper's Log", app: app)
        XCTAssertEqual(app.descendants(matching: .any)["aboutHeader"].label, "The Keeper's Log, Leaf Fixtures, Finished")
        let description = app.staticTexts["aboutDescription"]
        XCTAssertTrue(description.waitForExistence(timeout: 10))
        XCTAssertTrue(description.label.hasPrefix("A lighthouse keeper’s daughter"), description.label)
        XCTAssertEqual(app.staticTexts["aboutDescriptionSource"].label, "From the book’s own file")
        let collapsed = description.frame.height
        let more = app.buttons["aboutDescriptionMore"]
        XCTAssertEqual(more.label, "Show the whole description")
        more.tap()
        expectation(for: NSPredicate { _, _ in description.frame.height > collapsed + 40 }, evaluatedWith: description)
        waitForExpectations(timeout: 3)
        XCTAssertEqual(more.label, "Show less of the description")
        capture("About finished book, description expanded, portrait")
        more.tap()

        // Scores carry their site and how they were matched; reviews and critics stay out.
        let rating = app.descendants(matching: .any)["bookRating-openLibrary"]
        reveal(rating, app: app)
        XCTAssertTrue(rating.label.hasPrefix("Open Library, 4.3 out of 5"), rating.label)
        XCTAssertTrue(app.descendants(matching: .any)["aboutScoresMatch"].label.contains("Matched by this edition’s ISBN, 9780306406157"))
        XCTAssertFalse(app.staticTexts["A quiet, generous novel about paying attention."].exists, "Critics' reviews are not shown")
        XCTAssertFalse(app.descendants(matching: .any)["bookReaderReview-0"].exists, "Reader reviews are not shown")

        // The verdict and the favorite passage.
        let verdict = app.textFields["verdictText"].exists ? app.textFields["verdictText"] : app.textViews["verdictText"]
        reveal(verdict, app: app)
        XCTAssertEqual(verdict.label, "My verdict")
        XCTAssertTrue(app.staticTexts["verdictPrivacy"].label.hasPrefix("Private."))
        verdict.tap(); verdict.typeText("Slow, then unforgettable.")
        let choose = app.buttons["chooseVerdictPassage"]
        reveal(choose, app: app)
        XCTAssertEqual(choose.label, "Choose a favorite passage")
        choose.tap()
        let option = app.buttons["Calling to each other across the shining mud."]
        XCTAssertTrue(option.waitForExistence(timeout: 5))
        option.tap()
        let passage = app.descendants(matching: .any)["verdictPassage"]
        XCTAssertTrue(passage.waitForExistence(timeout: 5))
        XCTAssertEqual(passage.label, "Favorite passage: Calling to each other across the shining mud., Chapter Three")
        XCTAssertEqual(choose.label, "Change the favorite passage")
        reveal(passage, app: app)
        capture("About finished book, verdict and favorite passage, portrait")

        // Close, reopen: the verdict and passage are kept.
        closeAbout(app)
        openAbout("The Keeper's Log", app: app)
        let reopened = app.textFields["verdictText"].exists ? app.textFields["verdictText"] : app.textViews["verdictText"]
        reveal(reopened, app: app)
        XCTAssertEqual(reopened.value as? String, "Slow, then unforgettable.")
        XCTAssertTrue(app.descendants(matching: .any)["verdictPassage"].exists)

        setReaderOrientation(.landscapeLeft, app: app)
        reveal(app.descendants(matching: .any)["verdictPassage"], app: app)
        XCTAssertEqual((app.textFields["verdictText"].exists ? app.textFields["verdictText"] : app.textViews["verdictText"]).value as? String,
                       "Slow, then unforgettable.")
        capture("About finished book, verdict, landscape")
        setReaderOrientation(.portrait, app: app)
        closeAbout(app)

        app.buttons["openLibraryChat"].tap()
        XCTAssertEqual(chatInput(app).value as? String, "Keep this Library draft", "About does not disturb the Library chat draft")
        app.buttons["closeReaderChat"].tap()

        // The verdict was saved with the book: it is there after a relaunch.
        app.terminate()
        app = launch(finishedFixture: true, testID: testID)
        openAbout("The Keeper's Log", app: app)
        let relaunched = app.textFields["verdictText"].exists ? app.textFields["verdictText"] : app.textViews["verdictText"]
        reveal(relaunched, app: app)
        XCTAssertEqual(relaunched.value as? String, "Slow, then unforgettable.")
        XCTAssertTrue(app.descendants(matching: .any)["verdictPassage"].exists)
    }

    @MainActor func testAboutSaysWhatIsMissingAndOffersNoVerdictBeforeTheEndAtLargeTextInNight() {
        continueAfterFailure = false
        let app = launch(reviewsFailure: true, largeType: true, theme: "night")

        // A plain-text sample: no description, and no site knows it.
        openAbout("A Field Guide to Slow Days", app: app)
        let missing = app.staticTexts["aboutDescriptionMissing"]
        XCTAssertTrue(missing.waitForExistence(timeout: 10))
        XCTAssertEqual(missing.label, "This book’s file carries no description.")
        let empty = app.staticTexts["aboutScoresEmpty"]
        reveal(empty, app: app)
        XCTAssertEqual(empty.label, "No site has scores for this title and author.")
        XCTAssertFalse(app.descendants(matching: .any)["verdictSection"].exists, "An unfinished book offers no verdict")
        capture("About with no description or scores, large text, Night")
        closeAbout(app)

        // A site that does not answer says so and can be asked again; a title match says it may be another edition.
        openAbout("The Art of Noticing", app: app)
        let unavailable = app.staticTexts["aboutScoresUnavailable"]
        reveal(unavailable, app: app)
        XCTAssertEqual(unavailable.label, "Open Library didn’t answer this time.")
        capture("About with a site that did not answer, large text, Night")
        let retry = app.buttons["retryAboutScores"]
        reveal(retry, app: app)
        retry.tap()
        let rating = app.descendants(matching: .any)["bookRating-openLibrary"]
        XCTAssertTrue(rating.waitForExistence(timeout: 10))
        let match = app.descendants(matching: .any)["aboutScoresMatch"]
        reveal(match, app: app)
        XCTAssertTrue(match.label.contains("Matched by title and author only"), match.label)
        XCTAssertFalse(app.descendants(matching: .any)["verdictSection"].exists)
        capture("About with title-matched scores, large text, Night")
    }
}
