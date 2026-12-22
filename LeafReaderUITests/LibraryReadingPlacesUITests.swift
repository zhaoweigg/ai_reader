import XCTest

final class LibraryReadingPlacesUITests: XCTestCase {
    @MainActor private func launch(chinese: Bool = false, seattle161: Bool = false, frontMatter: Bool = false, remote: Bool = false, largestText: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        if chinese { app.launchArguments += ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"] }
        app.launchEnvironment["LEAF_UI_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["LEAF_UI_ZLIB_MOCK"] = "1"
        app.launchEnvironment["LEAF_UI_CHAT_MOCK"] = "1"
        app.launchEnvironment["LEAF_UI_SCENE_GEOMETRY_FIXTURE"] = "1"
        app.launchEnvironment["LEAF_UI_PLACES_FIXTURE"] = "1"
        if chinese { app.launchEnvironment["LEAF_UI_PLACES_LIBRARY_FIXTURE"] = "1" }
        if frontMatter {
            app.launchEnvironment["LEAF_UI_PLACES_FRONT_MATTER"] = "1"
            if chinese { app.launchEnvironment["LEAF_UI_PLACES_LANGUAGE"] = "zh" }
        }
        if remote { app.launchEnvironment["LEAF_UI_PLACES_REMOTE"] = "1" }
        if largestText { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        if seattle161 {
            app.launchEnvironment["LEAF_UI_PLACES_FIXTURE"] = nil
            app.launchEnvironment["LEAF_UI_PLACES_SEATTLE_161"] = "1"
        }
        app.launch()
        setReaderOrientation(.portrait, app: app)
        registerSceneGeometryCleanup(app: app)
        return app
    }

    /// Since Series (#196) the entry and the screen title are localized.
    @MainActor private func openPlaces(_ app: XCUIApplication, chinese: Bool = false, largestText: Bool = false) {
        let title = chinese ? "阅读地点" : "Reading places"
        let entry = app.buttons["openReadingPlaces"]
        XCTAssertTrue(entry.waitForExistence(timeout: 10))
        XCTAssertEqual(entry.label, title)
        XCTAssertFalse(app.buttons["readingMapPin-Kyoto"].exists)
        // At the largest text the tile is wider than the screen and XCUITest calls it not hittable.
        if largestText { entry.leafTapVisible(in: app) } else { entry.tap() }
        XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["openLibraryChat"].exists)
    }

    @MainActor private func chooseYear(_ year: String, in app: XCUIApplication) {
        let picker = app.descendants(matching: .any)["readingPlacesYear"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 6))
        XCTAssertEqual(picker.elementType, .button)
        // Chinese joins the parts of a label with "、" since the app has Chinese strings (#196).
        func spoken(_ label: String) -> String { label.replacingOccurrences(of: "、", with: ", ") }
        XCTAssertEqual(spoken(picker.label), "Year, All time")
        picker.tap()
        let option = app.buttons[year].firstMatch
        XCTAssertTrue(option.waitForExistence(timeout: 5))
        option.tap()
        XCTAssertEqual(spoken(picker.label), "Year, \(year)")
    }

    @MainActor private func audit(_ app: XCUIApplication) throws {
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .trait, .textClipped])
    }

    @MainActor func testDraggingJustAboveTheMapScrollsReadingPlacesWithoutPanning() throws {
        continueAfterFailure = false
        let app = launch()
        openPlaces(app)
        // Landscape guarantees the page has room to scroll even on the tallest iPhone.
        setReaderOrientation(.landscapeRight, app: app)
        let landscape = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in app.frame.width > app.frame.height }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [landscape], timeout: 8), .completed)

        let map = app.descendants(matching: .any)["readingMap"].firstMatch
        let pin = app.buttons["readingMapPin-Kyoto"]
        let scale = app.descendants(matching: .any)["readingMapScale"].firstMatch
        XCTAssertTrue(map.waitForExistence(timeout: 8))
        XCTAssertTrue(pin.waitForExistence(timeout: 8))
        // The page settles after the rotation; read the map where it stays.
        var settledMap = map.frame
        for _ in 0..<10 {
            Thread.sleep(forTimeInterval: 0.3)
            if map.frame == settledMap { break }
            settledMap = map.frame
        }
        let originalMap = map.frame
        let originalPin = pin.frame
        let originalScale = try XCTUnwrap(scale.value as? String)

        let start = map.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0))
            .withOffset(CGVector(dx: 0, dy: -7))
        XCTAssertGreaterThan(start.screenPoint.y, app.navigationBars["Reading places"].frame.maxY)
        XCTAssertLessThan(start.screenPoint.y, originalMap.minY)
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -95)),
                    withVelocity: .slow, thenHoldForDuration: 0.1)

        let scrolled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in map.frame.minY < originalMap.minY - 24 }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [scrolled], timeout: 6), .completed, "The page must move when the drag starts above the map.")
        XCTAssertEqual(scale.value as? String, originalScale)
        XCTAssertEqual(pin.frame.midX - map.frame.minX, originalPin.midX - originalMap.minX, accuracy: 3)
        XCTAssertEqual(pin.frame.midY - map.frame.minY, originalPin.midY - originalMap.minY, accuracy: 3)
        capture("Reading places scrolled past the unchanged map")
    }

    @MainActor func testMapFindsTwoKyotoBooksAndKeepsTheYear() throws {
        continueAfterFailure = false
        let app = launch()
        let featured = app.buttons["featuredBook"]
        XCTAssertTrue(featured.waitForExistence(timeout: 10))
        let initialShelfLabel = featured.label
        openPlaces(app)
        app.buttons["openReadingPlacesSettings"].tap()
        let settings = app.navigationBars["Where I read"]
        XCTAssertTrue(settings.waitForExistence(timeout: 6))
        let enabled = app.switches["placesEnabled"]
        XCTAssertTrue(enabled.waitForExistence(timeout: 6))
        XCTAssertEqual(enabled.value as? String, "0", "Viewing places and setup leaves capture off.")
        settings.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["Reading places"].waitForExistence(timeout: 6))
        chooseYear("2026", in: app)

        let kyoto = app.buttons["readingMapPin-Kyoto"]
        XCTAssertTrue(kyoto.waitForExistence(timeout: 8))
        XCTAssertEqual(kyoto.label, "Kyoto")
        XCTAssertEqual(kyoto.value as? String, "2 books")
        XCTAssertFalse(kyoto.isSelected)
        try audit(app)
        capture("Reading places map with two distinct Kyoto books")
        let search = app.textFields["readingPlacesSearch"]
        search.tap()
        search.typeText("Kyoto")
        app.buttons["readingPlacesSearchDone"].tap()
        XCTAssertTrue(kyoto.waitForExistence(timeout: 6))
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

        let area = app.buttons["readingPlaceSheetArea"]
        area.tap()
        app.buttons["Café by the river"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["readingPlaceSheetSummary"].label.contains("2 books · 2 visits"))
        ferry.tap()
        let bookMap = app.navigationBars["Where I read"]
        XCTAssertTrue(bookMap.waitForExistence(timeout: 8))
        let focused = app.buttons["readingMapPin-Kyoto"].firstMatch
        XCTAssertTrue(focused.waitForExistence(timeout: 6))
        XCTAssertTrue(focused.isSelected)
        XCTAssertTrue(app.staticTexts["Kyoto selected"].exists)
        capture("Night Ferry opens with Kyoto selected")
        bookMap.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(title.waitForExistence(timeout: 6))
        XCTAssertEqual(title.label, "Kyoto")
        XCTAssertTrue(area.label.contains("Café by the river"))
        XCTAssertTrue(app.staticTexts["readingPlaceSheetSummary"].label.contains("2 books · 2 visits"))
        capture("Back restores the same Kyoto sheet and its café filter")

        app.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(kyoto.waitForExistence(timeout: 6))
        XCTAssertTrue(kyoto.isSelected)
        XCTAssertEqual(search.value as? String, "Kyoto")
        XCTAssertEqual(app.descendants(matching: .any)["readingPlacesYear"].firstMatch.label, "Year, 2026")

        app.buttons["readingMapZoomIn"].tap()
        let cafePin = app.buttons["readingMapPin-Café by the river"]
        XCTAssertTrue(cafePin.waitForExistence(timeout: 6))
        XCTAssertEqual(cafePin.value as? String, "2 books")
        XCTAssertFalse(kyoto.exists)
        capture("Zooming in reveals the named Kyoto areas")
        app.buttons["readingMapZoomOut"].tap()
        XCTAssertTrue(kyoto.waitForExistence(timeout: 6))

        let list = app.buttons["Places list"]
        list.tap()
        XCTAssertTrue(list.isSelected)
        // The row says where the town is: Kyoto's region is Kyoto, so the country alone.
        let kyotoRow = app.buttons.matching(NSPredicate(format: "label == %@", "Kyoto, Japan")).firstMatch
        XCTAssertTrue(kyotoRow.waitForExistence(timeout: 6))
        XCTAssertEqual(kyotoRow.value as? String, "2 books")
        try audit(app)
        app.navigationBars["Reading places"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(featured.waitForExistence(timeout: 6))
        XCTAssertEqual(featured.label, initialShelfLabel)
        featured.tap()
        let surface = app.webViews["bookWebView"]
        XCTAssertTrue(surface.waitForExistence(timeout: 15))
        XCTAssertTrue(surface.staticTexts.firstMatch.waitForExistence(timeout: 15))
        let controls = app.buttons["closeBook"]
        if !controls.exists { surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
        XCTAssertTrue(controls.waitForExistence(timeout: 6))
        let chapter = app.staticTexts["readerChapterTitle"]
        let resumed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND label == %@", "Chapter 9"),
                                                 object: chapter)
        XCTAssertEqual(XCTWaiter.wait(for: [resumed], timeout: 25), .completed)
        capture("Night Ferry resumes at Chapter 9 after browsing places")
    }

    @MainActor func testChinesePlacesListSearchAndMissingFile() throws {
        continueAfterFailure = false
        let app = launch(chinese: true)
        openPlaces(app, chinese: true)
        let pin = app.buttons["readingMapPin-京都市"]
        XCTAssertTrue(pin.waitForExistence(timeout: 8))
        XCTAssertEqual(pin.label, "京都市")
        XCTAssertEqual(pin.value as? String, "3 books")
        XCTAssertFalse(pin.isSelected)
        try audit(app)

        let list = app.buttons["Places list"]
        list.tap()
        XCTAssertTrue(list.isSelected)
        chooseYear("2025", in: app)
        let search = app.textFields["readingPlacesSearch"]
        search.tap()
        search.typeText("咖啡馆")
        app.buttons["readingPlacesSearchDone"].tap()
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
        let summary = app.staticTexts["readingPlaceSheetSummary"].label
        XCTAssertTrue(summary.contains("11月"), summary)
        let remembered = app.buttons["readingPlaceBook-渡河笔记"]
        XCTAssertEqual(remembered.label, "渡河笔记")
        let metadata = try XCTUnwrap(remembered.value as? String)
        XCTAssertTrue(metadata.contains("第四章"))
        XCTAssertTrue(metadata.contains("31–34%"))
        XCTAssertTrue(metadata.contains("11月"), metadata)
        XCTAssertTrue(metadata.contains("Book file needed for preview"))
        try audit(app)
        capture("Chinese book ranges and local date without a book file")

        remembered.tap()
        XCTAssertTrue(app.navigationBars["Where I read"].waitForExistence(timeout: 8))
        let focused = app.buttons["readingMapPin-河畔咖啡馆"].firstMatch
        XCTAssertTrue(focused.waitForExistence(timeout: 6))
        XCTAssertTrue(focused.isSelected)
        let visit = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "visitRow-")).firstMatch
        tapBelowFold(visit, in: app)
        // The book is gone: what was recorded is a number, and nothing that could be opened.
        let note = app.staticTexts["visitHighlightsUnavailable"]
        XCTAssertTrue(note.waitForExistence(timeout: 6))
        XCTAssertTrue(note.label.hasPrefix("2 highlights were recorded here."), note.label)
        XCTAssertFalse(app.buttons["visitHighlight"].exists)
        XCTAssertTrue(app.buttons["visitPreview"].exists)
        XCTAssertFalse(app.buttons["visitReadFromHere"].exists)
        capture("A visit whose book is gone says how many highlights were recorded")
        tapBelowFold(app.buttons["visitPreview"], in: app)
        XCTAssertTrue(app.descendants(matching: .any)["placePreviewUnavailable"].firstMatch.waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["Book file needed"].exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "文件不在此设备上")).firstMatch.exists)
        capture("Missing-file preview keeps the recorded reading memory")
    }

    /// Leaf 1.61 named every area around Seattle "United States of America". Opening the
    /// journal names them by town and neighbourhood, in the list, the search and the map.
    @MainActor func testSeattleAreasFrom161AreNamedByTownAndNeighbourhoodNotCountry() throws {
        continueAfterFailure = false
        let app = launch(seattle161: true)
        openPlaces(app)
        let list = app.buttons["Places list"]
        list.tap()
        // Each town says where it is, after its name; no place is named by its country.
        func row(_ town: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label == %@", town + ", Washington, United States")).firstMatch
        }
        for town in ["Bothell", "Redmond", "Seattle"] { XCTAssertTrue(row(town).waitForExistence(timeout: 6), town) }
        XCTAssertEqual(row("Redmond").value as? String, "1 book")
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "United States")).firstMatch.exists)
        capture("Seattle-area places named by town, from a 1.61 journal")

        row("Seattle").tap()
        let title = app.staticTexts["readingPlaceSheetTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 6))
        XCTAssertEqual(title.label, "Seattle")
        XCTAssertEqual(app.staticTexts["readingPlaceSheetWhere"].label, "Washington, United States")
        let area = app.buttons["readingPlaceSheetArea"]
        XCTAssertTrue(area.waitForExistence(timeout: 5))
        area.tap()
        XCTAssertTrue(app.buttons["Capitol Hill, Seattle"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Greenwood, Seattle"].firstMatch.exists)
        capture("Seattle sheet lists Capitol Hill and Greenwood")
        app.buttons["Capitol Hill, Seattle"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["readingPlaceSheetSummary"].label.hasPrefix("1 book · 1 visit"), app.staticTexts["readingPlaceSheetSummary"].label)
        app.buttons["Close"].firstMatch.tap()

        let search = app.textFields["readingPlacesSearch"]
        search.tap()
        search.typeText("Capitol")
        app.buttons["readingPlacesSearchDone"].tap()
        XCTAssertTrue(row("Seattle").waitForExistence(timeout: 6))
        XCTAssertFalse(row("Redmond").exists)

        app.buttons["Map"].tap()
        XCTAssertTrue(app.buttons["readingMapPin-Seattle"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "readingMapPin-United")).firstMatch.exists)
        capture("Map at city zoom names Seattle, not the country")
    }

    @MainActor func testSeattleAreasFrom161InChinese() throws {
        continueAfterFailure = false
        let app = launch(chinese: true, seattle161: true)
        openPlaces(app, chinese: true)
        app.buttons["Places list"].tap()
        // The region and country in Chinese too: 美国华盛顿州. No place is named by its country.
        func row(_ town: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "label == %@", town + ", 美国华盛顿州")).firstMatch }
        XCTAssertTrue(row("西雅图").waitForExistence(timeout: 6))
        XCTAssertTrue(row("雷德蒙德").exists)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "美国")).firstMatch.exists)
        let search = app.textFields["readingPlacesSearch"]
        search.tap()
        search.typeText("华盛顿")
        app.buttons["readingPlacesSearchDone"].tap()
        XCTAssertTrue(row("西雅图").waitForExistence(timeout: 6), "The region finds its towns")
        app.buttons["Clear search"].tap()
        search.tap()
        search.typeText("Redmond")
        app.buttons["readingPlacesSearchDone"].tap()
        XCTAssertTrue(row("雷德蒙德").waitForExistence(timeout: 6))
        XCTAssertFalse(row("西雅图").exists)
        capture("Seattle-area places in Chinese, found by their English name")
    }

    /// Places far from towns, from a journal 1.85 left unnamed: each is its own row, found by its
    /// name in either language, and by its region and country.
    @MainActor func testRemotePlacesAreListedAndFound() throws {
        continueAfterFailure = false
        let app = launch(remote: true)
        openPlaces(app)
        app.buttons["Places list"].tap()
        func row(_ label: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch }
        let near = "Near Alice Springs, Northern Territory, Australia", park = "Furnace Creek, Death Valley National Park, California, United States"
        let birdsville = "Birdsville, Queensland, Australia"
        XCTAssertTrue(row(near).waitForExistence(timeout: 6))
        XCTAssertTrue(row(birdsville).exists)
        XCTAssertTrue(row(park).exists)
        capture("Remote places in the list")
        try audit(app)
        let search = app.textFields["readingPlacesSearch"]
        for (word, found, hidden) in [("Alice", near, birdsville), ("附近", near, park), ("Death Valley", park, near), ("Queensland", birdsville, near)] {
            search.tap()
            search.typeText(word)
            app.buttons["readingPlacesSearchDone"].tap()
            XCTAssertTrue(row(found).waitForExistence(timeout: 6), word)
            XCTAssertTrue(row(hidden).waitForNonExistence(timeout: 3), word)
            capture("Remote places, search \(word)")
            app.buttons["Clear search"].tap()
        }
        row(near).tap()
        let title = app.staticTexts["readingPlaceSheetTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 6))
        XCTAssertEqual(title.label, "Near Alice Springs")
        XCTAssertEqual(app.staticTexts["readingPlaceSheetWhere"].label, "Northern Territory, Australia")
        capture("Remote place sheet")
        app.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 5))

        // The same card from the place's pin; the search leaves only that pin on the map.
        search.tap()
        search.typeText("Death Valley")
        app.buttons["readingPlacesSearchDone"].tap()
        XCTAssertTrue(row(near).waitForNonExistence(timeout: 3))
        app.buttons["Map"].firstMatch.tap()
        let pin = app.buttons["readingMapPin-Furnace Creek, Death Valley National Park"].firstMatch
        XCTAssertTrue(pin.waitForExistence(timeout: 8))
        capture("Remote pin on the map")
        pin.tap()
        XCTAssertTrue(title.waitForExistence(timeout: 6))
        XCTAssertEqual(title.label, "Furnace Creek, Death Valley National Park")
        XCTAssertEqual(app.staticTexts["readingPlaceSheetWhere"].label, "California, United States")
        capture("Remote place card from its pin")
    }

    /// GeoNames' licence asks for credit where its names are used.
    @MainActor func testAcknowledgmentsCreditGeoNamesForPlaceNames() {
        continueAfterFailure = false
        let app = launch()
        app.selectTab("Settings")
        let link = app.buttons["Open-source acknowledgments"]
        // The last section of a long form: fast drags along its edge, clear of the sliders, to the end.
        for _ in 0..<20 where !(link.exists && link.frame.maxY < app.frame.maxY - 120) {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.8))
            start.press(forDuration: 0, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.2)), withVelocity: .fast, thenHoldForDuration: 0)
        }
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        link.leafTapVisible(in: app)
        // The first section, ahead of the long licence texts.
        let credit = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Where I read names places")).firstMatch
        XCTAssertTrue(credit.waitForExistence(timeout: 8))
        XCTAssertTrue(credit.label.contains("GeoNames") && credit.label.contains("Creative Commons Attribution 4.0"), credit.label)
        XCTAssertTrue(credit.label.contains("Wikidata"), credit.label)
        XCTAssertTrue(credit.label.contains("Commonwealth of Australia"), credit.label)
        capture("Acknowledgments credit GeoNames and Wikidata")
    }

    @MainActor func testLibraryPlaceActionsRenameHideRevealAndDeleteAnArea() {
        continueAfterFailure = false
        let app = launch()
        openPlaces(app)
        app.buttons["Places list"].tap()
        let cafe = app.buttons["readingPlacesRow-area:fixture-kyoto-cafe"]
        let hotel = app.buttons["readingPlacesRow-area:fixture-kyoto-hotel"]
        tapBelowFold(cafe, in: app)
        let title = app.staticTexts["readingPlaceSheetTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        let actions = app.buttons["readingPlaceActions"]
        actions.tap()
        app.buttons["Rename place"].tap()
        let name = app.textFields["readingPlacePersonalName"]
        XCTAssertTrue(name.waitForExistence(timeout: 6))
        XCTAssertEqual(name.value as? String, "Café by the river")
        name.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.5)).tap()
        name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "Café by the river".count) + "Oak Bench")
        app.buttons["saveReadingPlaceName"].tap()
        XCTAssertTrue(app.staticTexts["Oak Bench"].waitForExistence(timeout: 6))
        capture("Library place sheet after a personal rename")

        actions.tap()
        app.buttons["Hide place"].tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 6))
        XCTAssertFalse(cafe.exists)
        XCTAssertTrue(hotel.exists)
        let search = app.textFields["readingPlacesSearch"]
        tapBelowFold(search, in: app)
        search.typeText("Oak Bench")
        app.buttons["readingPlacesSearchDone"].tap()
        XCTAssertTrue(app.staticTexts["No matching places"].waitForExistence(timeout: 6))
        app.buttons["Clear filters"].tap()

        app.buttons["openReadingPlacesSettings"].tap()
        let hidden = app.descendants(matching: .any)["readingPlacesHidden"].firstMatch
        for _ in 0..<3 where !hidden.exists || hidden.frame.maxY > app.frame.height * 0.87 { app.swipeUp() }
        tapBelowFold(hidden, in: app)
        let reveal = app.buttons["revealHiddenReadingPlace"]
        XCTAssertTrue(reveal.waitForExistence(timeout: 6))
        XCTAssertTrue(reveal.label.contains("Oak Bench") || (reveal.value as? String)?.contains("Oak Bench") == true)
        capture("Hidden places offers to reveal the renamed area")
        reveal.tap()
        XCTAssertTrue(app.staticTexts["There are no hidden reading places."].waitForExistence(timeout: 6))
        app.navigationBars["Hidden places"].buttons.firstMatch.tap()
        app.navigationBars["Where I read"].buttons.firstMatch.tap()
        XCTAssertTrue(cafe.waitForExistence(timeout: 6))
        XCTAssertEqual(cafe.label, "Oak Bench")

        tapBelowFold(cafe, in: app)
        XCTAssertTrue(actions.waitForExistence(timeout: 5))
        actions.tap()
        app.buttons["Delete place"].tap()
        app.buttons["Delete this place and its visits"].tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 6))
        XCTAssertFalse(cafe.exists)
        XCTAssertTrue(hotel.exists)
        capture("Deleting the café leaves the neighboring Kyoto area")
    }

    @MainActor private func tapBelowFold(_ element: XCUIElement, in app: XCUIApplication) {
        XCTAssertTrue(element.waitForExistence(timeout: 8))
        // The trailing margin is outside the book map, so this scrolls the page.
        for _ in 0..<5 where element.frame.maxY > app.frame.maxY - 40 {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.87))
            start.press(forDuration: 0, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -140)),
                        withVelocity: .slow, thenHoldForDuration: 0)
        }
        element.leafTapVisible(in: app)
    }

    /// The owner's memoir (1.65.2): its one Bothell visit, at the start of Chapter 1 after six
    /// entries of front matter, reads in the place's sheet as the reader names it, with the
    /// percent as the reader counts it, in English and Chinese, at the default and the largest text.
    @MainActor func testAMemoirsVisitReadsAsTheReaderNamesItsChapter() throws {
        for (chinese, largest) in [(false, false), (false, true), (true, false), (true, true)] {
            let name = "\(chinese ? "Chinese" : "English"), \(largest ? "largest" : "default")"
            let app = launch(chinese: chinese, frontMatter: true, largestText: largest)
            openPlaces(app, chinese: chinese, largestText: largest)
            let pin = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'readingMapPin-'")).firstMatch
            XCTAssertTrue(pin.waitForExistence(timeout: 8), name)
            capture("Reading places, a town's pin, \(name)")
            pin.tap()
            let book = app.buttons["readingPlaceBook-Night Ferry"]
            XCTAssertTrue(book.waitForExistence(timeout: 6), name)
            let value = try XCTUnwrap(book.value as? String)
            XCTAssertTrue(value.contains(chinese ? "第一章, 5%" : "Chapter 1, 5%"), "\(name): \(value)")
            capture("Reading places, the memoir's visit, \(name)")
            app.terminate()
        }
    }
}
