import XCTest

final class SeriesManagementUITests: XCTestCase {
    private let source = "11111111-1111-1111-1111-111111111111"
    private let destination = "22222222-2222-2222-2222-222222222222"

    @MainActor private func launch(_ fixture: String = "groups", arguments: [String] = []) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"] + arguments
        app.launchEnvironment["LEAF_UI_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["LEAF_UI_ZLIB_MOCK"] = "1"
        if fixture == "single" {
            app.launchEnvironment["LEAF_UI_SERIES_BROWSE_FIXTURE"] = fixture
        } else {
            app.launchEnvironment["LEAF_UI_SERIES_MANAGEMENT"] = fixture
        }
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
        XCTAssertTrue(book.label.contains("Volume 2, Harbour"), book.label)
        capture("Picker joins destination series")
    }

    @MainActor func testPickerMoveDisclosesOldSeriesAndConfirmsLastMember() {
        let app = launch()
        menu("Harbour Vol. 3", app: app)
        app.buttons["Move to a series…"].tap()
        let row = app.buttons["pickSeries-\(source)"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        let alert = app.alerts["Move book?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        let message = alert.staticTexts.containing(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "from Harbour · Harbour Vol. 3", "no books remain")).firstMatch
        XCTAssertTrue(message.exists)
        capture("Move confirmation identifies the series that will end")
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(app.staticTexts["Currently in Harbour · Harbour Vol. 3"].exists)
        row.tap()
        alert.buttons["Move"].tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 5))
        let moved = app.buttons["book-Harbour Vol. 3"]
        XCTAssertTrue(moved.label.contains("Volume 3, Harbour"), moved.label)
    }

    @MainActor func testSameNameMergeCancelWritesNothingThenConfirmKeepsDestinationOrder() {
        let app = launch()
        app.buttons["openSeries"].tap()
        let sourceCard = app.buttons["series-\(source)"]
        XCTAssertTrue(sourceCard.waitForExistence(timeout: 5))
        pressVisibleCentre(of: sourceCard, in: app, duration: 1.2)
        app.buttons["Merge series…"].tap()
        XCTAssertTrue(app.buttons["confirmSeriesMerge"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["confirmSeriesMerge"].isEnabled, "Exactly one same-name partner is preselected")
        XCTAssertTrue(app.staticTexts["Harbour Vol. 3"].exists)
        capture("Same-name merge preview destination first")
        app.buttons["cancelSeriesMerge"].tap()
        XCTAssertTrue(sourceCard.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["series-\(destination)"].exists)
        sourceCard.tap()
        app.buttons["editSeries"].tap()
        XCTAssertTrue(app.textFields["seriesName"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["seriesVolume-1"].label.hasSuffix("Volume 1, Harbour Vol. 1"))
        for _ in 0..<4 where !app.buttons["mergeSeries"].isHittable { app.collectionViews.firstMatch.swipeUp() }
        app.buttons["mergeSeries"].tap()
        app.buttons["confirmSeriesMerge"].tap()
        XCTAssertTrue(app.buttons["series-\(destination)"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["series-\(source)"].exists)
        app.buttons["series-\(destination)"].tap()
        XCTAssertTrue(app.buttons["seriesOpenRow-Harbour Vol. 3"].waitForExistence(timeout: 5))
        capture("Merged series keeps destination UUID and order")
    }

    @MainActor func testEmptyStateCreatesSeriesOnlyAfterEditorSave() {
        let app = launch("ungrouped")
        app.buttons["openSeries"].tap()
        XCTAssertTrue(app.navigationBars.buttons["newSeries"].waitForExistence(timeout: 5))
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

    // MARK: Creating a series from the navigation bar

    @MainActor private func openPopulatedSeries(theme: String, largest: Bool = false, chinese: Bool = false) -> XCUIApplication {
        var arguments = ["-reader.theme", theme]
        if largest { arguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        arguments += ["-AppleLanguages", chinese ? "(zh-Hans)" : "(en)", "-AppleLocale", chinese ? "zh_CN" : "en_US"]
        let app = launch("single", arguments: arguments)
        let tile = app.buttons["openSeries"]
        revealTile(tile, in: app)
        tapVisibleCentre(of: tile, in: app)

        let id = "5E81E5F1-0000-4000-8000-000000000010"
        let card = app.buttons["series-\(id)"], options = app.buttons["seriesOptions-\(id)"]
        XCTAssertTrue(card.waitForExistence(timeout: 8))
        XCTAssertTrue(card.label.contains(chinese ? "港湾故事" : "Harbour Tales"), card.label)
        XCTAssertTrue(options.exists)
        XCTAssertEqual(options.label, chinese ? "“港湾故事”的系列选项" : "Series options for Harbour Tales")
        XCTAssertTrue(card.frame.contains(options.frame))
        XCTAssertGreaterThanOrEqual(options.frame.width, 44)
        let title = chinese ? "系列" : "Series"
        let navigationBar = app.navigationBars[title]
        let create = navigationBar.buttons["newSeries"]
        XCTAssertTrue(create.waitForExistence(timeout: 5))
        XCTAssertEqual(create.label, chinese ? "新建系列" : "New series")
        XCTAssertGreaterThan(create.frame.midX, navigationBar.frame.midX)
        XCTAssertFalse(create.frame.intersects(navigationBar.staticTexts[title].frame))
        let look = "\(theme) \(largest ? "largest" : "default") \(chinese ? "Chinese" : "English")"
        assertOnScreen(create, in: app, overBars: true, "New series button " + look)
        capture("Series plus button " + look)
        return app
    }

    @MainActor func testNewSeriesFromPopulatedListSavesOrderAndCancels() {
        let app = openPopulatedSeries(theme: "day")
        let create = app.navigationBars.buttons["newSeries"]
        let name = app.textFields["seriesName"]
        let cards = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "series-"))
        XCTAssertEqual(cards.count, 1)
        create.tap()
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["saveSeries"].isEnabled)
        let guide = app.buttons["addToSeries-A Field Guide to Slow Days"]
        let art = app.buttons["addToSeries-The Art of Noticing"]
        let grouped = app.buttons["addToSeries-Harbour, Vol. 1"]
        XCTAssertTrue(art.exists && grouped.exists)
        XCTAssertLessThan(art.frame.midY, grouped.frame.midY, "Ungrouped books precede the already-grouped Harbour volume")
        capture("New series sheet shows ungrouped books first")

        name.tap()
        name.typeText("Cancelled shelf\n")
        guide.tap()
        XCTAssertTrue(app.buttons["saveSeries"].isEnabled)
        app.buttons["cancelSeries"].tap()
        XCTAssertTrue(name.waitForNonExistence(timeout: 5))
        XCTAssertEqual(cards.count, 1)

        create.tap()
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["saveSeries"].isEnabled, "Cancel discarded the draft")
        name.tap()
        name.typeText("Weekend Reads\n")
        guide.tap()
        art.tap()
        let firstRow = app.descendants(matching: .any)["seriesVolume-1"]
        let handle = app.buttons["Reorder Volume 2, The Art of Noticing"]
        XCTAssertTrue(handle.waitForExistence(timeout: 5))
        handle.press(forDuration: 0.6, thenDragTo: firstRow, withVelocity: .slow, thenHoldForDuration: 0.4)
        expectation(for: NSPredicate(format: "label ENDSWITH %@", "Volume 1, The Art of Noticing"), evaluatedWith: firstRow)
        waitForExpectations(timeout: 3)
        app.buttons["saveSeries"].tap()
        XCTAssertTrue(name.waitForNonExistence(timeout: 5))
        let created = cards.matching(NSPredicate(format: "label CONTAINS %@", "Weekend Reads")).firstMatch
        XCTAssertTrue(created.waitForExistence(timeout: 5))
        XCTAssertTrue(created.label.contains("0 of 2 books finished"), created.label)
        XCTAssertTrue(cards.matching(NSPredicate(format: "label CONTAINS %@", "Harbour Tales")).firstMatch.exists)
        capture("Both series on the same page immediately after Done")
        tapVisibleCentre(of: created, in: app)
        XCTAssertTrue(app.staticTexts["seriesCounts"].waitForExistence(timeout: 5))
        let first = app.buttons["seriesOpenRow-The Art of Noticing"], second = app.buttons["seriesOpenRow-A Field Guide to Slow Days"]
        XCTAssertTrue(first.exists && second.exists)
        XCTAssertLessThan(first.frame.midY, second.frame.midY, "The saved series keeps the reordered volumes")
        app.terminate()

        _ = openPopulatedSeries(theme: "night")
    }

    @MainActor func testNewSeriesButtonEnglishLargest() {
        openPopulatedSeries(theme: "day", largest: true).terminate()
        _ = openPopulatedSeries(theme: "night", largest: true)
    }

    @MainActor func testNewSeriesButtonChineseDefault() {
        openPopulatedSeries(theme: "day", chinese: true).terminate()
        _ = openPopulatedSeries(theme: "night", chinese: true)
    }

    @MainActor func testNewSeriesButtonChineseLargest() {
        openPopulatedSeries(theme: "day", largest: true, chinese: true).terminate()
        _ = openPopulatedSeries(theme: "night", largest: true, chinese: true)
    }

    @MainActor func testGroupingSuggestionsRemainOptionalAndConfirmedInEditor() {
        let app = launch("ungrouped")
        app.buttons["openSeries"].tap()
        app.buttons["groupSeries-harbour"].tap()
        XCTAssertTrue(app.textFields["seriesName"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.textFields["seriesName"].value as? String, "Harbour")
        XCTAssertTrue(app.descendants(matching: .any)["seriesVolume-1"].label.hasSuffix("Volume 1, Harbour Vol. 1"))
        XCTAssertTrue(app.descendants(matching: .any)["seriesVolume-2"].label.hasSuffix("Volume 2, Harbour Vol. 3"))
        capture("Optional grouping suggestion opens ordered draft")
        app.buttons["cancelSeries"].tap()
        XCTAssertTrue(app.buttons["createSeries"].waitForExistence(timeout: 5))
        app.buttons["groupSeries-harbour"].tap()
        app.buttons["saveSeries"].tap()
        let created = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "series-", "Harbour")).firstMatch
        XCTAssertTrue(created.waitForExistence(timeout: 5))
        capture("Suggestion explicitly saved as a series")
    }

    // MARK: The Series list's options button

    @MainActor private func openOptions(_ id: String, app: XCUIApplication) {
        let button = app.buttons["seriesOptions-\(id)"]
        XCTAssertTrue(button.waitForExistence(timeout: 8))
        tapVisibleCentre(of: button, in: app)
        XCTAssertTrue(app.buttons["Edit series"].waitForExistence(timeout: 5), "The options button opens its menu")
        XCTAssertFalse(app.staticTexts["seriesPageName"].exists, "The options button does not open the series page")
    }

    /// The title after "Volume N, " in a reading-order row.
    @MainActor private func volumeTitle(_ place: Int, app: XCUIApplication) -> String {
        let label = app.descendants(matching: .any)["seriesVolume-\(place)"].label
        guard let range = label.range(of: "Volume \(place), ") else { XCTFail(label); return "" }
        return String(label[range.upperBound...])
    }

    /// Removes a row with its edit-mode delete control, then the trailing Delete button. The control is
    /// merged into the row's element ("Remove, Volume 2, …"), so it is tapped at the row's leading edge.
    @MainActor private func removeVolume(_ title: String, app: XCUIApplication) {
        let confirm = app.buttons.matching(NSPredicate(format: "label == %@", "Delete")).firstMatch
        if !confirm.exists {
            let row = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label ENDSWITH %@",
                                                                             "seriesVolume-", ", " + title)).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5), "No row for \(title)")
            XCTAssertTrue(row.label.hasPrefix("Remove, "), row.label)
            row.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 26, dy: 0)).tap()
        }
        if !confirm.waitForExistence(timeout: 5) {
            let tree = XCTAttachment(string: app.debugDescription); tree.lifetime = .keepAlways; add(tree)
            XCTFail("No Delete button for \(title)")
        }
        confirm.tap()
    }

    @MainActor func testOptionsButtonEditsRenameAddRemoveAndReorderWhileTheCardStillOpensThePage() {
        let app = launch()
        app.buttons["openSeries"].tap()
        let card = app.buttons["series-\(source)"], options = app.buttons["seriesOptions-\(source)"]
        XCTAssertTrue(card.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["seriesOptions-\(destination)"].exists, "Every card has its options button")
        XCTAssertEqual(options.label, "Series options for Harbour")
        XCTAssertTrue(card.frame.contains(options.frame), "The button sits on its own card: \(card.frame) \(options.frame)")
        XCTAssertGreaterThanOrEqual(options.frame.width, 44); XCTAssertGreaterThanOrEqual(options.frame.height, 44)
        capture("Day two same-named series with options buttons")
        openOptions(source, app: app)
        XCTAssertTrue(app.buttons["Merge series…"].exists, "A same-named series can be merged")
        XCTAssertTrue(app.buttons["End series"].exists)
        capture("Day options menu with Merge")
        app.buttons["Edit series"].tap()

        let name = app.textFields["seriesName"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertEqual(name.value as? String, "Harbour")
        name.tap()
        name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 12)); name.typeText("Harbour Shelf")
        XCTAssertEqual(name.value as? String, "Harbour Shelf")
        name.typeText("\n")
        _ = app.keyboards.firstMatch.waitForNonExistence(timeout: 3)
        let second = volumeTitle(2, app: app)
        app.buttons["addToSeries-A Field Guide to Slow Days"].tap()
        let third = app.descendants(matching: .any)["seriesVolume-3"]
        XCTAssertTrue(third.waitForExistence(timeout: 3))
        XCTAssertTrue(third.label.hasSuffix("Volume 3, A Field Guide to Slow Days"), third.label)
        removeVolume(second, app: app)
        XCTAssertTrue(third.waitForNonExistence(timeout: 5), "Removing a volume renumbers the rest")
        XCTAssertTrue(app.descendants(matching: .any)["seriesVolume-2"].label.hasSuffix("Volume 2, A Field Guide to Slow Days"))
        let handle = app.buttons["Reorder Volume 2, A Field Guide to Slow Days"]
        XCTAssertTrue(handle.waitForExistence(timeout: 5), "Rows show their reorder control")
        handle.press(forDuration: 0.6, thenDragTo: app.descendants(matching: .any)["seriesVolume-1"], withVelocity: .slow, thenHoldForDuration: 0.4)
        expectation(for: NSPredicate(format: "label ENDSWITH %@", "Volume 1, A Field Guide to Slow Days"),
                    evaluatedWith: app.descendants(matching: .any)["seriesVolume-1"])
        waitForExpectations(timeout: 3)
        capture("Editor from the options button after rename, add, remove and reorder")
        app.buttons["saveSeries"].tap()
        XCTAssertTrue(name.waitForNonExistence(timeout: 5))

        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertTrue(card.label.contains("Harbour Shelf"), card.label)
        XCTAssertFalse(app.staticTexts["seriesPageName"].exists, "Saving returns to the Series list")
        capture("Renamed series on the Series list")
        tapVisibleCentre(of: card, in: app)
        XCTAssertTrue(app.staticTexts["seriesPageName"].waitForExistence(timeout: 8), "Tapping the card still opens the page")
        XCTAssertEqual(app.staticTexts["seriesPageName"].label, "Harbour Shelf")
        let guide = app.buttons["seriesOpenRow-A Field Guide to Slow Days"], first = app.buttons["seriesOpenRow-Harbour Vol. 1"]
        XCTAssertTrue(guide.waitForExistence(timeout: 5) && first.exists)
        XCTAssertLessThan(guide.frame.minY, first.frame.minY, "The saved order puts the moved book first")
        XCTAssertFalse(app.buttons["seriesOpenRow-\(second)"].exists, "The removed book left the series")
        capture("Series page in the edited order")
    }

    @MainActor func testLongPressAndOptionsEndTheSeriesAndRemoveTheLastMemberOnlyAfterConfirming() {
        let app = launch()
        app.buttons["openSeries"].tap()
        let sourceCard = app.buttons["series-\(source)"], destinationCard = app.buttons["series-\(destination)"]
        XCTAssertTrue(sourceCard.waitForExistence(timeout: 8))

        // Long-press keeps working as a shortcut with the same items.
        pressVisibleCentre(of: sourceCard, in: app, duration: 1.2)
        XCTAssertTrue(app.buttons["Edit series"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Merge series…"].exists)
        XCTAssertTrue(app.buttons["End series"].exists)
        capture("Long-press menu has the same items")
        app.buttons["Edit series"].tap()
        XCTAssertTrue(app.textFields["seriesName"].waitForExistence(timeout: 5))
        app.buttons["cancelSeries"].tap()
        XCTAssertTrue(app.textFields["seriesName"].waitForNonExistence(timeout: 5))

        // End series: Cancel keeps it, End series removes only the group.
        openOptions(destination, app: app)
        app.buttons["End series"].tap()
        let end = app.alerts["End series?"]
        XCTAssertTrue(end.waitForExistence(timeout: 5))
        capture("End series confirmation")
        end.buttons["Cancel"].tap()
        XCTAssertTrue(end.waitForNonExistence(timeout: 5))
        XCTAssertTrue(destinationCard.exists, "Cancel keeps the series")
        openOptions(destination, app: app)
        app.buttons["End series"].tap()
        XCTAssertTrue(end.waitForExistence(timeout: 5))
        end.buttons["End series"].tap()
        XCTAssertTrue(destinationCard.waitForNonExistence(timeout: 5), "Confirming ends the series")
        XCTAssertTrue(sourceCard.exists)

        // With one series left there is nothing to merge with.
        openOptions(source, app: app)
        XCTAssertFalse(app.buttons["Merge series…"].exists)
        capture("One series: options without Merge")
        app.buttons["Edit series"].tap()
        XCTAssertTrue(app.textFields["seriesName"].waitForExistence(timeout: 5))
        let first = volumeTitle(1, app: app), second = volumeTitle(2, app: app)
        removeVolume(second, app: app)
        XCTAssertTrue(app.descendants(matching: .any)["seriesVolume-2"].waitForNonExistence(timeout: 5))
        removeVolume(first, app: app)
        let last = app.alerts["Remove the last member?"]
        XCTAssertTrue(last.waitForExistence(timeout: 5))
        capture("Remove the last member confirmation")
        last.buttons["Cancel"].tap()
        XCTAssertTrue(last.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["seriesVolume-1"].exists, "Cancel keeps the last member")
        removeVolume(first, app: app)
        XCTAssertTrue(last.waitForExistence(timeout: 5))
        last.buttons["Remove"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["seriesVolume-1"].waitForNonExistence(timeout: 5))
        app.buttons["saveSeries"].tap()
        XCTAssertTrue(sourceCard.waitForNonExistence(timeout: 5), "Saving without members ends the series")
        XCTAssertTrue(app.buttons["createSeries"].waitForExistence(timeout: 5), "The books stay; the list offers a new series")
        capture("Last series ended")
    }
}
