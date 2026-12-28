import XCTest

final class CompareBooksUITests: XCTestCase {
    @MainActor func testFullComparisonKeepsDraftAndAttributesBothExcerpts() {
        let app = launch()
        let input = app.textViews["readerChatInput"].exists ? app.textViews["readerChatInput"] : app.textFields["readerChatInput"]
        input.tap()
        input.typeText("Keep my draft")
        if app.buttons["Hide keyboard"].exists { app.buttons["Hide keyboard"].tap() }
        openComparison(app)
        XCTAssertFalse(app.buttons["sendBookComparison"].isEnabled)
        app.buttons["Cancel"].tap()
        XCTAssertEqual(input.value as? String, "Keep my draft")

        openComparison(app)
        XCTAssertTrue(app.staticTexts["comparisonScope"].label.contains("Later pages"))
        enterTopic(app)
        select("A Short History of Stars", app: app)
        XCTAssertFalse(app.buttons["sendBookComparison"].isEnabled)
        select("The Art of Noticing", app: app)
        XCTAssertTrue(app.buttons["sendBookComparison"].isEnabled)
        XCTAssertTrue(app.buttons["comparisonBook-The Art of Noticing"].isSelected)
        capture("Compare books picker, two selections")
        app.buttons["sendBookComparison"].tap()
        XCTAssertEqual(input.value as? String, "Keep my draft")
        expandChat(app)
        XCTAssertTrue(app.staticTexts["We can practice attention by returning to a familiar place."].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Patient attention brings the motion of a star into view."].exists)
        XCTAssertTrue(app.staticTexts["A Habit of Attention"].exists)
        XCTAssertTrue(app.staticTexts["To Look Again"].exists)
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Prepared through 100%")).count, 2)
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "UNREAD")).firstMatch.exists)
        let response = app.textViews.matching(NSPredicate(format: "label CONTAINS %@", "Both passages treat attention as a practice.")).firstMatch
        XCTAssertTrue(response.exists)
        capture("Comparison with both books’ excerpts and coverage")

        app.buttons["closeReaderChat"].tap()
        app.buttons["openLibraryChat"].tap()
        XCTAssertEqual(input.value as? String, "Keep my draft")
        XCTAssertTrue(app.staticTexts["A Habit of Attention"].exists)
    }

    @MainActor func testUnavailableBookInLargeTypeAndLandscape() {
        let app = launch(largeType: true)
        registerSceneGeometryCleanup(app: app)
        setReaderOrientation(.landscapeLeft, app: app)
        openComparison(app)
        capture("Comparison picker in landscape at accessibility text size")
        app.buttons["Cancel"].tap()
        setReaderOrientation(.portrait, app: app)

        openComparison(app)
        enterTopic(app)
        select("A Short History of Stars", app: app)
        select("Notes from the Coast", app: app)
        app.buttons["sendBookComparison"].tap()
        expandChat(app)
        let missing = app.staticTexts["No searchable text prepared on this device for your current reading position."]
        XCTAssertTrue(missing.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["To Look Again"].exists)
        let noComparison = app.textViews.matching(NSPredicate(format: "label CONTAINS %@", "A comparison needs a relevant excerpt from each book.")).firstMatch
        XCTAssertTrue(noComparison.exists)
        capture("Comparison coverage when one book is unavailable")
    }

    @MainActor func testSharingOffBlocksComparisonEvenWithTwoEligibleBooks() {
        let app = launch()
        app.buttons["chatOptions"].tap()
        app.buttons["AI settings"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["AI settings"].waitForExistence(timeout: 5))
        let toggle = app.switches["aiSharePage"]
        revealSettingsRow(toggle, app: app)
        assertOnScreen(toggle, in: app, "Include current passage")
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertEqual(toggle.value as? String, "0")
        let metadata = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "saved-item details such as chapter, date and position")).firstMatch
        revealSettingsRow(metadata, app: app)
        XCTAssertTrue(metadata.exists)
        capture("Reading context metadata with passage sharing off")
        let save = app.buttons["saveAISettings"]
        revealSettingsRow(save, app: app)
        tapVisibleCentre(of: save, in: app)
        XCTAssertTrue(app.staticTexts["AI settings saved"].waitForExistence(timeout: 5))
        app.navigationBars["AI settings"].buttons["Close"].tap()
        openComparison(app)
        let disclosure = app.staticTexts["comparisonSharingOff"]
        XCTAssertTrue(disclosure.exists)
        XCTAssertTrue(disclosure.label.contains("Include current passage"))
        XCTAssertTrue(disclosure.label.contains("Save AI settings"))
        capture("Comparison blocked by passage sharing")
        enterTopic(app)
        select("A Short History of Stars", app: app)
        select("The Art of Noticing", app: app)
        XCTAssertFalse(app.buttons["sendBookComparison"].isEnabled)
    }

    /// A fresh Leaf, nothing connected: the comparison stays asked and leads to ChatGPT's sign-in.
    @MainActor func testTheFirstComparisonLeadsToChatGPT() {
        let app = launch(mock: false)
        openComparison(app); enterTopic(app)
        select("A Short History of Stars", app: app); select("The Art of Noticing", app: app)
        app.buttons["sendBookComparison"].tap()
        let error = app.staticTexts["readerChatError"], settings = app.buttons["chatErrorSettings"]
        XCTAssertTrue(error.waitForExistence(timeout: 10))
        XCTAssertEqual(error.label, Self.connectChatGPT)
        assertOnScreen(settings, in: app, overBars: true, "AI settings button")
        capture("First comparison")
        settings.tap()
        assertChatGPTSignInShows(app, "First comparison, AI settings")
        app.navigationBars["AI settings"].buttons["Close"].tap()
        XCTAssertTrue(app.navigationBars["AI settings"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Retry"].firstMatch.waitForExistence(timeout: 5), "The comparison can be asked again")
        expandChat(app)
        XCTAssertTrue(app.textViews["chatQuestion"].firstMatch.exists, "The question stays in the conversation")
        capture("First comparison kept for Retry")
    }

    @MainActor private func launch(largeType: Bool = false, mock: Bool = true) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        if largeType { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityM"] }
        app.launchEnvironment = ["LEAF_UI_TEST_ID": UUID().uuidString, "LEAF_UI_CHAT_MOCK": mock ? "1" : "0",
            "LEAF_UI_CHAT_COMPARISON": "1", "LEAF_UI_SCENE_GEOMETRY_FIXTURE": "1"]
        app.launch()
        let launcher = app.buttons["openLibraryChat"]
        XCTAssertTrue(launcher.waitForExistence(timeout: 10))
        launcher.tap()
        return app
    }

    @MainActor private func openComparison(_ app: XCUIApplication) {
        XCTAssertTrue(app.buttons["chatOptions"].waitForExistence(timeout: 5))
        app.buttons["chatOptions"].tap()
        app.buttons["compareBooks"].tap()
        XCTAssertTrue(app.navigationBars["Compare two books"].waitForExistence(timeout: 5))
    }

    @MainActor private func enterTopic(_ app: XCUIApplication) {
        let topic = app.textFields["comparisonTopic"], form = app.collectionViews["comparisonForm"]
        for _ in 0..<4 where !topic.isHittable { form.swipeUp() }
        topic.tap()
        topic.typeText("attention\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
    }

    @MainActor private func select(_ title: String, app: XCUIApplication) {
        let button = app.buttons["comparisonBook-\(title)"]
        let form = app.collectionViews["comparisonForm"]
        for _ in 0..<5 where !button.isHittable { form.swipeUp() }
        button.tap()
    }

    @MainActor private func expandChat(_ app: XCUIApplication) {
        let handle = app.descendants(matching: .any)["readerChatDragHandle"].firstMatch
        XCTAssertTrue(handle.waitForExistence(timeout: 5))
        handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.18)))
    }
}
