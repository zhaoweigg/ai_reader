import XCTest

final class LibraryReadingPlacesUITests: XCTestCase {
    @MainActor private func launch(chinese: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        if chinese { app.launchArguments += ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"] }
        app.launchEnvironment["LEAF_UI_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["LEAF_UI_ZLIB_MOCK"] = "1"
        app.launchEnvironment["LEAF_UI_CHAT_MOCK"] = "1"
        app.launchEnvironment["LEAF_UI_SCENE_GEOMETRY_FIXTURE"] = "1"
        app.launchEnvironment["LEAF_UI_PLACES_FIXTURE"] = "1"
        if chinese { app.launchEnvironment["LEAF_UI_PLACES_LIBRARY_FIXTURE"] = "1" }
        app.launch()
        setReaderOrientation(.portrait, app: app)
        registerSceneGeometryCleanup(app: app)
        return app
    }

    @MainActor private func openPlaces(_ app: XCUIApplication) {
        let entry = app.buttons["openReadingPlaces"]
        XCTAssertTrue(entry.waitForExistence(timeout: 10))
        XCTAssertEqual(entry.label, "Reading places")
        XCTAssertFalse(app.buttons["offlineMapPin-Kyoto"].exists)
        entry.tap()
        XCTAssertTrue(app.navigationBars["Reading places"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["openLibraryChat"].exists)
    }

    @MainActor private func chooseYear(_ year: String, in app: XCUIApplication) {
        let picker = app.descendants(matching: .any)["readingPlacesYear"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 6))
        XCTAssertEqual(picker.label, "Year")
        picker.tap()
        let option = app.buttons[year].firstMatch
        XCTAssertTrue(option.waitForExistence(timeout: 5))
        option.tap()
        XCTAssertEqual(picker.value as? String, year)
    }

    @MainActor private func audit(_ app: XCUIApplication) throws {
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .trait, .textClipped])
    }

    @MainActor func testMapFindsTwoKyotoBooksAndReturnsToTheSameYear() throws {
        continueAfterFailure = false
        let app = launch()
        let featured = app.buttons["featuredBook"]
        XCTAssertTrue(featured.waitForExistence(timeout: 10))
        let initialShelfLabel = featured.label
        openPlaces(app)
        chooseYear("2026", in: app)

        let kyoto = app.buttons["offlineMapPin-Kyoto"]
        XCTAssertTrue(kyoto.waitForExistence(timeout: 8))
        XCTAssertEqual(kyoto.label, "Kyoto")
        XCTAssertEqual(kyoto.value as? String, "2 books")
        XCTAssertFalse(kyoto.isSelected)
        try audit(app)
        capture("Reading places map with two distinct Kyoto books")
        kyoto.tap()

        let title = app.staticTexts["readingPlaceSheetTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 6))
        XCTAssertEqual(title.label, "Kyoto")
        XCTAssertTrue(app.staticTexts["readingPlaceSheetSummary"].label.contains("2 books · 4 visits"))
        let ferry = app.buttons["readingPlaceBook-Night Ferry"]
        let garden = app.buttons["readingPlaceBook-Garden Notes"]
        XCTAssertEqual(ferry.label, "Night Ferry")
        XCTAssertEqual(garden.label, "Garden Notes")
        let ferryValue = try XCTUnwrap(ferry.value as? String)
        XCTAssertTrue(ferryValue.contains("31–35%"))
        XCTAssertTrue(ferryValue.contains("35–41%"))
        XCTAssertTrue(ferryValue.contains("Read and Listened"))
        XCTAssertTrue(ferryValue.contains("2 highlights"))
        let gardenValue = try XCTUnwrap(garden.value as? String)
        XCTAssertTrue(gardenValue.contains("pp. 48–51"))
        XCTAssertTrue(gardenValue.contains("pp. 60–72"))
        XCTAssertTrue(gardenValue.contains("1 highlight"))
        try audit(app)
        capture("Kyoto sheet with Night Ferry and Garden Notes")

        ferry.tap()
        let bookNavigation = app.navigationBars["Where I read"]
        XCTAssertTrue(bookNavigation.waitForExistence(timeout: 8))
        let focusedPin = app.buttons["offlineMapPin-Kyoto"]
        XCTAssertTrue(focusedPin.waitForExistence(timeout: 6))
        XCTAssertTrue(focusedPin.isSelected)
        bookNavigation.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(title.waitForExistence(timeout: 6))
        XCTAssertEqual(title.label, "Kyoto")
        XCTAssertTrue(ferry.exists)
        app.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(kyoto.waitForExistence(timeout: 6))
        XCTAssertTrue(kyoto.isSelected)
        XCTAssertEqual(app.descendants(matching: .any)["readingPlacesYear"].firstMatch.value as? String, "2026")

        let search = app.textFields["readingPlacesSearch"]
        search.tap()
        search.typeText("Kyoto\n")
        XCTAssertTrue(kyoto.waitForExistence(timeout: 6))
        app.buttons["offlineMapZoomIn"].tap()
        let cafePin = app.buttons["offlineMapPin-Café by the river"]
        XCTAssertTrue(cafePin.waitForExistence(timeout: 6))
        XCTAssertEqual(cafePin.value as? String, "2 books")
        XCTAssertFalse(kyoto.exists)
        app.buttons["offlineMapZoomOut"].tap()
        XCTAssertTrue(kyoto.waitForExistence(timeout: 6))

        let list = app.buttons["Places list"]
        list.tap()
        XCTAssertTrue(list.isSelected)
        let kyotoRow = app.buttons.matching(NSPredicate(format: "label == %@", "Kyoto")).firstMatch
        XCTAssertTrue(kyotoRow.waitForExistence(timeout: 6))
        XCTAssertEqual(kyotoRow.value as? String, "2 books")
        try audit(app)
        app.navigationBars["Reading places"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(featured.waitForExistence(timeout: 6))
        XCTAssertEqual(featured.label, initialShelfLabel)
        featured.tap()
        let chapter = app.staticTexts["readerChapterTitle"]
        XCTAssertTrue(chapter.waitForExistence(timeout: 20))
        XCTAssertEqual(chapter.label, "Chapter 9")
    }

    @MainActor func testChinesePlacesListSearchAndMissingBookPreview() throws {
        continueAfterFailure = false
        let app = launch(chinese: true)
        openPlaces(app)
        let pin = app.buttons["offlineMapPin-京都"]
        XCTAssertTrue(pin.waitForExistence(timeout: 8))
        XCTAssertEqual(pin.label, "京都")
        XCTAssertEqual(pin.value as? String, "3 books")
        XCTAssertFalse(pin.isSelected)
        try audit(app)

        let list = app.buttons["Places list"]
        list.tap()
        XCTAssertTrue(list.isSelected)
        chooseYear("2025", in: app)
        let search = app.textFields["readingPlacesSearch"]
        search.tap()
        search.typeText("咖啡馆\n")
        let row = app.buttons["readingPlacesRow-area:fixture-kyoto-cafe"]
        XCTAssertTrue(row.waitForExistence(timeout: 6))
        XCTAssertEqual(row.label, "河畔咖啡馆")
        XCTAssertEqual(row.value as? String, "1 book")
        try audit(app)
        capture("Chinese place name in the English Places list")
        row.tap()

        let title = app.staticTexts["readingPlaceSheetTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 6))
        XCTAssertEqual(title.label, "河畔咖啡馆")
        XCTAssertTrue(app.staticTexts["readingPlaceSheetSummary"].label.contains("11月"))
        let remembered = app.buttons["readingPlaceBook-渡河笔记"]
        XCTAssertEqual(remembered.label, "渡河笔记")
        let metadata = try XCTUnwrap(remembered.value as? String)
        XCTAssertTrue(metadata.contains("第四章"))
        XCTAssertTrue(metadata.contains("31–34%"))
        XCTAssertTrue(metadata.contains("11月"))
        try audit(app)
        capture("Chinese book ranges and local date without a book file")
        remembered.tap()

        let bookNavigation = app.navigationBars["Where I read"]
        XCTAssertTrue(bookNavigation.waitForExistence(timeout: 8))
        let visit = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "visitRow-")).firstMatch
        if !visit.isHittable { app.swipeUp() }
        XCTAssertTrue(visit.waitForExistence(timeout: 6))
        visit.tap()
        let preview = app.buttons["visitPreview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 6))
        preview.tap()
        XCTAssertTrue(app.descendants(matching: .any)["placePreviewUnavailable"].firstMatch.waitForExistence(timeout: 6))
        capture("Book preview explains that the file is needed")
    }
}
