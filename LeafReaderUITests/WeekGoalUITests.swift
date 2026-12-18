import XCTest

@MainActor
final class WeekGoalUITests: XCTestCase {
    func testCustomTargetEditRelaunchAndEnd() {
        let app = launch(theme: "night")
        openStatistics(app)
        setCustom(150, in: app)
        expect("historyTotal", "2 h 15 min", in: app)
        expect("weekGoalTotal", "2 h 15 min of 2 h 30 min", in: app)
        expect("weekGoalPace", "Weekly goal · On track", in: app)
        XCTAssertTrue(app.staticTexts["15 min to go · today left"].exists)
        // The target was set on this fixture's Sunday. Monday through Saturday
        // contributed 105 of the 150 minutes, so yesterday's mark is at 70%.
        assertMark(at: "70%", in: app)
        capture("Night - This week with a weekly goal")

        setCustom(180, in: app)
        expect("weekGoalTotal", "2 h 15 min of 3 h", in: app)
        assertMark(at: "58%", in: app)
        app.terminate()
        app.launch()
        openStatistics(app)
        expect("weekGoalTotal", "2 h 15 min of 3 h", in: app)
        assertMark(at: "58%", in: app)

        tapVisibleCentre(of: app.buttons["weekGoalEdit"], in: app)
        let end = app.buttons["End goal"].firstMatch
        reveal(end, in: app)
        tapVisibleCentre(of: end, in: app)
        app.buttons.matching(identifier: "weekGoalConfirmEnd").firstMatch.tap()
        XCTAssertTrue(element("weekGoalCard", in: app).waitForNonExistence(timeout: 5))
        expect("historyTotal", "2 h 15 min", in: app)
    }

    func testMetPauseClearOneAndClearAll() {
        let app = launch(theme: "day")
        openStatistics(app)
        tapVisibleCentre(of: app.buttons["weekGoalEdit"], in: app)
        app.buttons["2 h"].tap()
        app.buttons["weekGoalSave"].tap()
        XCTAssertTrue(app.staticTexts["Goal met"].waitForExistence(timeout: 5))
        expect("historyTotal", "2 h 15 min", in: app)
        XCTAssertFalse(element("weekGoalPace", in: app).exists)
        XCTAssertFalse(progress(in: app).contains("Even pace"))
        capture("Day - Goal met keeps the actual total")

        setCustom(150, in: app)
        openHistorySettings(app)
        tapRevealed(app.buttons["openHistoryPause"], in: app)
        flip(app.switches["historyPaused"], to: "1")
        back(from: "Pause reading history", in: app)
        back(from: "Reading history", in: app)
        openStatistics(app)
        XCTAssertTrue(app.staticTexts["History paused"].waitForExistence(timeout: 5))
        XCTAssertFalse(element("weekGoalProgress", in: app).exists)
        XCTAssertFalse(element("weekGoalPace", in: app).exists)
        capture("Day - Paused weekly goal")

        openHistorySettings(app)
        tapRevealed(app.buttons["openHistoryPause"], in: app)
        flip(app.switches["historyPaused"], to: "0")
        back(from: "Pause reading history", in: app)
        tapRevealed(app.buttons["openHistoryLeftOut"], in: app)
        tapRevealed(app.buttons["historyClearBook-Night Ferry"], in: app)
        app.buttons.matching(identifier: "confirmBookHistoryClear").firstMatch.tap()
        XCTAssertTrue(app.buttons["historyClearBook-Night Ferry"].waitForNonExistence(timeout: 5))
        back(from: "Books left out", in: app)
        back(from: "Reading history", in: app)
        openStatistics(app)
        expect("weekGoalTotal", "1 h 5 min of 2 h 30 min", in: app)

        openHistorySettings(app)
        tapRevealed(app.buttons["historyClear"], in: app)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Your weekly target stays")).firstMatch.exists)
        capture("Day - Clear history keeps the target")
        app.buttons.matching(identifier: "confirmHistoryClear").firstMatch.tap()
        expect("historyReceipt", "Since 13 Dec · 0 min", in: app)
        back(from: "Reading history", in: app)
        openStatistics(app)
        expect("weekGoalTotal", "0 min of 2 h 30 min", in: app)
        XCTAssertTrue(app.staticTexts["Recording days this week: Sun"].exists)
    }

    func testShowPaceAndHistoryOffThroughReadingGoals() {
        let app = launch(theme: "paper", withYearGoal: true)
        openStatistics(app)
        setCustom(150, in: app)
        XCTAssertTrue(element("weekGoalPace", in: app).exists)
        openReadingGoals(app)
        let pace = app.switches["goalShowPace"]
        reveal(pace, in: app)
        flip(pace, to: "0")
        app.navigationBars["Reading goals"].buttons["Cancel"].tap()
        XCTAssertTrue(app.navigationBars["Reading goals"].waitForNonExistence(timeout: 5))
        openStatistics(app)
        expect("weekGoalTotal", "2 h 15 min of 2 h 30 min", in: app)
        XCTAssertFalse(element("weekGoalPace", in: app).exists)
        XCTAssertFalse(progress(in: app).contains("Even pace"))
        XCTAssertTrue(app.staticTexts["15 min to go · today left"].exists)

        openHistorySettings(app)
        flip(app.switches["historyEnabled"], to: "0")
        back(from: "Reading history", in: app)
        openStatistics(app)
        XCTAssertTrue(app.buttons["enableHistoryFromStatistics"].exists)
        XCTAssertFalse(element("weekGoalEdit", in: app).exists)
        XCTAssertFalse(app.staticTexts["historyTotal"].exists)
        openReadingGoals(app)
        let row = app.buttons["goalWeekRow"]
        reveal(row, in: app)
        XCTAssertTrue(row.label.contains("Minutes need reading history"), row.label)
        XCTAssertFalse(row.label.contains("2 h 30 min"), row.label)
        tapVisibleCentre(of: row, in: app)
        XCTAssertTrue(app.staticTexts["Minutes need reading history."].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["This turns reading history on now, whatever you do with the goal."].exists)
        capture("Paper - Time each week with history off")
        app.navigationBars["Time each week"].buttons["Cancel"].tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        tapVisibleCentre(of: row, in: app)
        app.buttons["weekGoalEnableHistory"].tap()
        app.navigationBars["Time each week"].buttons["Cancel"].tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("2 h 30 min"), row.label)
        app.navigationBars["Reading goals"].buttons["Cancel"].tap()
        openStatistics(app)
        expect("weekGoalTotal", "2 h 15 min of 2 h 30 min", in: app)
    }

    private func launch(theme: String, withYearGoal: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "-reader.theme", theme, "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment = [
            "LEAF_UI_TEST_ID": UUID().uuidString,
            "LEAF_UI_HISTORY_FIXTURE": "week",
            "LEAF_UI_PLACES_FIXTURE": "1",
            "LEAF_UI_CHAT_MOCK": "1"
        ]
        if withYearGoal {
            app.launchEnvironment["LEAF_UI_GOAL_FIXTURE"] = "feb"
        } else {
            app.launchEnvironment["LEAF_UI_COVER_FIXTURE"] = "1"
        }
        app.launch()
        return app
    }

    private func setCustom(_ minutes: Int, in app: XCUIApplication) {
        let edit = app.buttons["weekGoalEdit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(visibleFrame(of: edit, in: app).height, 44, "Weekly goal control needs a 44-point tap target.")
        tapVisibleCentre(of: edit, in: app)
        let save = app.buttons["weekGoalSave"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        app.buttons["Custom"].tap()
        let field = app.textFields["weekGoalMinutes"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        let previous = (field.value as? String) ?? ""
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: previous.count) + String(minutes))
        XCTAssertEqual(field.value as? String, String(minutes))
        if minutes == 150 { capture("Time each week - Custom target") }
        save.tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: 5))
    }

    private func openStatistics(_ app: XCUIApplication) {
        app.selectTab("Library")
        let tiles = app.scrollViews["libraryTiles"]
        XCTAssertTrue(tiles.waitForExistence(timeout: 10))
        for _ in 0..<5 where visibleFrame(of: tiles, in: app).height < 28 { app.swipeDown() }
        let tile = app.buttons["openReadingStatistics"]
        for _ in 0..<6 where visibleFrame(of: tile, in: app).width < 60 {
            let start = tiles.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.5))
            start.press(forDuration: 0, thenDragTo: tiles.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.5)))
        }
        tapVisibleCentre(of: tile, in: app)
        XCTAssertTrue(app.navigationBars["Reading statistics"].waitForExistence(timeout: 5))
    }

    private func openHistorySettings(_ app: XCUIApplication) {
        openSettings(app)
        let row = element("openReadingHistory", in: app)
        revealSettingsRow(row, app: app)
        tapVisibleCentre(of: row, in: app)
    }

    private func openReadingGoals(_ app: XCUIApplication) {
        openSettings(app)
        let row = element("openReadingGoals", in: app)
        revealSettingsRow(row, app: app)
        tapVisibleCentre(of: row, in: app)
        XCTAssertTrue(app.navigationBars["Reading goals"].waitForExistence(timeout: 5))
    }

    private func openSettings(_ app: XCUIApplication) {
        if app.navigationBars["Reading statistics"].exists {
            back(from: "Reading statistics", in: app)
        }
        app.selectTab("Settings")
    }

    private func element(_ id: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func expect(_ id: String, _ label: String, in app: XCUIApplication) {
        let text = app.staticTexts[id]
        XCTAssertTrue(text.waitForExistence(timeout: 5), id)
        XCTAssertEqual(text.label, label)
    }

    private func progress(in app: XCUIApplication) -> String {
        let bar = element("weekGoalProgress", in: app)
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        return bar.value as? String ?? ""
    }

    private func assertMark(at percent: String, in app: XCUIApplication) {
        let value = progress(in: app)
        XCTAssertTrue(value.contains("Even pace through yesterday: \(percent)"), value)
    }

    private func back(from title: String, in app: XCUIApplication) {
        app.navigationBars[title].buttons.firstMatch.tap()
    }

    private func tapRevealed(_ row: XCUIElement, in app: XCUIApplication) {
        reveal(row, in: app)
        tapVisibleCentre(of: row, in: app)
    }

    private func reveal(_ row: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<10 {
            let visible = visibleFrame(of: row, in: app)
            if row.exists, visible.height >= min(row.frame.height, 44), visible.width >= 20 { return }
            let isBelow = !row.exists || row.frame.midY >= app.navigationBars.firstMatch.frame.maxY
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.83, dy: isBelow ? 0.77 : 0.47))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.83, dy: isBelow ? 0.47 : 0.77))
            start.press(forDuration: 0, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0)
        }
        capture("Could not reveal \(row.identifier)")
        XCTAssertGreaterThanOrEqual(visibleFrame(of: row, in: app).height, 20, row.identifier)
    }

    private func flip(_ toggle: XCUIElement, to value: String) {
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: toggle)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed)
    }
}
