import XCTest

final class SeriesManagementUITests: XCTestCase {
    private let source = "11111111-1111-1111-1111-111111111111"
    private let destination = "22222222-2222-2222-2222-222222222222"

    @MainActor private func launch(_ fixture: String = "groups") -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launchEnvironment["LEAF_UI_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["LEAF_UI_ZLIB_MOCK"] = "1"
        app.launchEnvironment["LEAF_UI_SERIES_MANAGEMENT"] = fixture
        app.launchEnvironment["LEAF_UI_SCENE_GEOMETRY_FIXTURE"] = "1"
        app.launch()
        setReaderOrientation(.portrait, app: app)
        registerSceneGeometryCleanup(app: app)
        return app
    }

    @MainActor private func menu(_ title: String, app: XCUIApplication) {
        let card = app.buttons["book-\(title)"]
        for _ in 0..<5 where !card.exists || visibleLibraryCardFrame(card, app: app).height < 100 { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        pressVisibleCentre(of: card, in: app, duration: 1.2)
    }

    @MainActor func testPickerIdentifiesSameNameGroupsAndJoinsSelectedUUID() {
        let app = launch()
        menu("A Field Guide to Slow Days", app: app)
        app.buttons["Add to a series"].tap()
        let row = app.buttons["pickSeries-\(destination)"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("Harbour Vol. 3"), row.label)
        XCTAssertTrue(app.buttons["pickSeries-\(source)"].label.contains("Harbour Vol. 1"))
        capture("Picker distinguishes same-name series")
        row.tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 5))
        let book = app.buttons["book-A Field Guide to Slow Days"]
        XCTAssertTrue(book.label.contains("volume 2 of Harbour"), book.label)
        capture("Picker joins destination series")
    }

    // Entry points are supplied by PR 1; management itself stays in the shared editor.
    @MainActor private func openFirstSeriesEditor(_ app: XCUIApplication) {
        app.buttons["openSeries"].tap()
        app.buttons["series-\(source)"].tap()
        app.buttons["editSeries"].tap()
        XCTAssertTrue(app.textFields["seriesName"].waitForExistence(timeout: 5))
    }

    @MainActor func testSameNameMergeCancelWritesNothingThenConfirmKeepsDestinationOrder() {
        let app = launch()
        openFirstSeriesEditor(app)
        for _ in 0..<4 where !app.buttons["mergeSameNameSeries"].isHittable { app.collectionViews.firstMatch.swipeUp() }
        app.buttons["mergeSameNameSeries"].tap()
        XCTAssertTrue(app.buttons["confirmSeriesMerge"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["confirmSeriesMerge"].isEnabled, "Exactly one same-name partner is preselected")
        XCTAssertTrue(app.staticTexts["Harbour Vol. 3"].exists)
        capture("Same-name merge preview destination first")
        app.buttons["cancelSeriesMerge"].tap()
        XCTAssertTrue(app.textFields["seriesName"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.descendants(matching: .any)["seriesVolume-1"].label, "Volume 1, Harbour Vol. 1")
        app.buttons["mergeSameNameSeries"].tap()
        app.buttons["confirmSeriesMerge"].tap()
        XCTAssertTrue(app.buttons["series-\(destination)"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["series-\(source)"].exists)
        app.buttons["series-\(destination)"].tap()
        capture("Merged series keeps destination UUID and order")
    }

    @MainActor func testEmptyStateCreatesSeriesOnlyAfterEditorSave() {
        let app = launch("ungrouped")
        app.buttons["openSeries"].tap()
        app.buttons["createSeries"].tap()
        let name = app.textFields["seriesName"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["saveSeries"].isEnabled)
        name.tap(); name.typeText("My shelf\n")
        app.buttons["addToSeries-Harbour Vol. 1"].tap()
        capture("Create series draft from empty state")
        app.buttons["saveSeries"].tap()
        let created = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "series-", "My shelf")).firstMatch
        XCTAssertTrue(created.waitForExistence(timeout: 5))
    }

    @MainActor func testGroupingSuggestionsRemainOptionalAndConfirmedInEditor() {
        let app = launch("ungrouped")
        app.buttons["openSeries"].tap()
        app.buttons["groupSeries-harbour"].tap()
        XCTAssertTrue(app.textFields["seriesName"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.textFields["seriesName"].value as? String, "Harbour")
        XCTAssertEqual(app.descendants(matching: .any)["seriesVolume-1"].label, "Volume 1, Harbour Vol. 1")
        XCTAssertEqual(app.descendants(matching: .any)["seriesVolume-2"].label, "Volume 2, Harbour Vol. 3")
        capture("Optional grouping suggestion opens ordered draft")
        app.buttons["cancelSeries"].tap()
        XCTAssertTrue(app.buttons["createSeries"].waitForExistence(timeout: 5))
        app.buttons["groupSeries-harbour"].tap()
        app.buttons["saveSeries"].tap()
        let created = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "series-", "Harbour")).firstMatch
        XCTAssertTrue(created.waitForExistence(timeout: 5))
        capture("Suggestion explicitly saved as a series")
    }
}
