import XCTest

/// The provider in AI settings: ChatGPT unless another was saved, Anthropic beside it, and
/// nothing else. A real ChatGPT sign-in cannot run here.
final class ChatProviderUITests: XCTestCase {
    @MainActor private func openAISettings(setup: String? = nil, arguments: [String] = []) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"] + arguments
        app.launchEnvironment = ["LEAF_UI_TEST_ID": UUID().uuidString, "LEAF_UI_ZLIB_MOCK": "1", "LEAF_UI_SCENE_GEOMETRY_FIXTURE": "1"]
        if let setup { app.launchEnvironment["LEAF_UI_AI_SETUP"] = setup }
        app.launch()
        setReaderOrientation(.portrait, app: app)
        addTeardownBlock { @MainActor in app.terminate() }
        openAISettings(in: app)
        return app
    }
    @MainActor private func openAISettings(in app: XCUIApplication) {
        app.selectTab("Settings")
        let row = app.buttons["openAISettings"]
        // At accessibility sizes the row is many screens down, and the Form has not made it yet.
        for _ in 0..<12 where !row.exists { app.swipeUp() }
        revealSettingsRow(row, app: app)
        tapVisibleCentre(of: row, in: app)
        XCTAssertTrue(app.navigationBars["AI settings"].waitForExistence(timeout: 6))
    }
    @MainActor private func provider(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["aiProvider"].firstMatch
    }

    @MainActor func testAFreshLeafOffersChatGPTFirstThenAnthropicAndNothingElse() {
        let app = openAISettings()
        assertChatGPTSignInShows(app, "Fresh AI settings")
        let row = provider(app)
        XCTAssertTrue(row.label.contains("ChatGPT subscription") || (row.value as? String)?.contains("ChatGPT subscription") == true, row.debugDescription)
        XCTAssertFalse(app.staticTexts["chatGPTConnectionError"].exists)

        row.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        let anthropic = app.buttons["Anthropic"].firstMatch
        XCTAssertTrue(anthropic.waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 0.6)
        capture("Provider menu")
        let names = app.buttons.matching(NSPredicate(format: "label IN %@", ["ChatGPT subscription", "Anthropic", "Chat Completions compatible"]))
        XCTAssertFalse(app.buttons["Chat Completions compatible"].exists)
        XCTAssertGreaterThanOrEqual(names.count, 2)
        let chatGPT = app.buttons.matching(NSPredicate(format: "label == %@", "ChatGPT subscription")).allElementsBoundByIndex
        XCTAssertTrue(chatGPT.contains { $0.frame.minY < anthropic.frame.minY && abs($0.frame.minX - anthropic.frame.minX) < 4 }, "ChatGPT is listed first")
        anthropic.tap()
        XCTAssertTrue(app.textFields["aiModel"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["continueWithChatGPT"].exists)
        capture("Anthropic chosen on a fresh Leaf")
    }

    /// What an older Leaf saved for Chat Completions: ChatGPT now, not connected; the rest stays.
    @MainActor func testASavedChatCompletionsSetupOpensAsChatGPTAndKeepsTheOtherSettings() {
        let app = openAISettings(setup: "retired")
        for stage in ["Moved from Chat Completions", "Moved setup after a relaunch"] {
            assertChatGPTSignInShows(app, stage)
            let sharing = app.switches["aiSharePage"]
            revealSettingsRow(sharing, app: app)
            XCTAssertEqual(sharing.value as? String, "0", "Passage sharing stays off")
            capture(stage + ", reading context")
            if stage.hasPrefix("Moved from") { app.terminate(); app.launch(); openAISettings(in: app) }
        }
    }

    @MainActor func testAISettingsOnAFreshLeafInNight() {
        let app = openAISettings(arguments: ["-reader.theme", "night"])
        assertChatGPTSignInShows(app, "Fresh AI settings in Night")
    }

    @MainActor func testAISettingsOnAFreshLeafAtAnAccessibilityTextSize() {
        let app = openAISettings(arguments: ["-reader.theme", "night", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
        let row = provider(app), sign = app.buttons["continueWithChatGPT"]
        XCTAssertTrue(row.waitForExistence(timeout: 6))
        capture("Accessibility size - provider")
        assertOnScreen(row, in: app, "The provider row fits")
        revealSettingsRow(sign, app: app)
        capture("Accessibility size - ChatGPT sign-in")
        assertOnScreen(sign, in: app, "The sign-in button fits")
        XCTAssertLessThanOrEqual(sign.frame.maxX, app.frame.maxX)
    }
}
