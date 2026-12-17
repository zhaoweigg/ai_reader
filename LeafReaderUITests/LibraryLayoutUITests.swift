import UIKit
import XCTest

/// The top of Library: the shortcut tiles in one sideways row (each label on one line, equal
/// heights, the next tile peeking in) and the filter tabs, which stay put on screen when a tab
/// or a search changes the grid below them. The tabs cases use a 13-book Library, four in
/// progress, one favourite and two finished, with the Z-Library and bestseller shelves above.
final class LibraryLayoutUITests: XCTestCase {
    @MainActor private func launch(theme: String = "day", largest: Bool = false, chinese: Bool = false,
                                   extraTiles: Bool = false, books: Int? = nil, gridFixture: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "-reader.theme", theme]
        if largest { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        if chinese { app.launchArguments += ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"] }
        app.launchEnvironment = ["LEAF_UI_TEST_ID": UUID().uuidString, "LEAF_UI_ZLIB_MOCK": "1", "LEAF_UI_ZLIB_SHELF": "1",
                                 "LEAF_UI_BESTSELLERS_MOCK": "1", "LEAF_UI_CHAT_MOCK": "1", "LEAF_UI_SCENE_GEOMETRY_FIXTURE": "1"]
        if extraTiles { app.launchEnvironment["LEAF_UI_LIBRARY_EXTRA_TILES"] = "1" }
        if let books { app.launchEnvironment["LEAF_UI_LIBRARY_BOOKS"] = "\(books)" }
        if gridFixture {
            app.launchEnvironment["LEAF_UI_LIBRARY_GRID_FIXTURE"] = "1"
            app.launchEnvironment["LEAF_UI_SYNC_FIXTURE"] = "1"
        }
        app.launch()
        setReaderOrientation(.portrait, app: app)
        registerSceneGeometryCleanup(app: app)
        XCTAssertTrue(app.buttons["openSeries"].waitForExistence(timeout: 15))
        return app
    }

    // MARK: Shortcut tiles

    /// One line of the tiles' font at the launch's text size, as the app sees it.
    private func lineHeight(largest: Bool) -> CGFloat {
        let size: UIContentSizeCategory = largest ? .accessibilityExtraExtraExtraLarge : .large
        return UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: UITraitCollection(preferredContentSizeCategory: size)).lineHeight
    }

    @MainActor private func checkTileRow(theme: String, largest: Bool, chinese: Bool = false) {
        let app = launch(theme: theme, largest: largest, chinese: chinese, extraTiles: true)
        let ids = ["openReadingPlaces", "openSeries", "openReadingStatistics", "libraryExtraTile-1", "libraryExtraTile-2"]
        let tiles = ids.map { app.buttons[$0] }
        for tile in tiles { XCTAssertTrue(tile.waitForExistence(timeout: 5), tile.identifier) }
        XCTAssertEqual(app.buttons["openReadingPlaces"].label, chinese ? "阅读地点" : "Reading places")
        let row = app.scrollViews["libraryTiles"]
        XCTAssertTrue(row.exists)
        capture("Tile row \(theme) \(largest ? "largest" : "default")\(chinese ? " Chinese" : "") before sliding")
        // One line each: 13 pt padding above and below a single line, never a second line.
        let line = lineHeight(largest: largest)
        let first = tiles[0].frame
        let note = XCTAttachment(string: tiles.map { "\($0.identifier): \($0.frame)" }.joined(separator: "\n") + "\nline height \(line)")
        note.name = "Tile frames"; note.lifetime = .keepAlways; add(note)
        for tile in tiles {
            XCTAssertEqual(tile.frame.height, first.height, accuracy: 1, "Equal heights: \(tile.identifier)")
            XCTAssertEqual(tile.frame.midY, first.midY, accuracy: 1, "One row: \(tile.identifier)")
            XCTAssertLessThan(tile.frame.height, 26 + line * 1.6, "One line: \(tile.identifier)")
        }
        for (left, right) in zip(tiles, tiles.dropFirst()) { XCTAssertLessThan(left.frame.maxX, right.frame.minX) }
        // The last tile is past the edge, and the one at the edge shows part of itself.
        let last = tiles[tiles.count - 1]
        XCTAssertLessThan(visibleFrame(of: last, in: app).width, last.frame.width - 1, "The last tile starts past the edge")
        XCTAssertTrue(tiles.contains { let w = visibleFrame(of: $0, in: app).width; return w > 8 && w < $0.frame.width - 1 },
                      "A tile peeks in at the edge")
        // Sliding the row moves neither the Library nor Continue reading.
        let card = app.buttons["featuredBook"]
        let cardFrame = card.frame
        for _ in 0..<10 where last.frame.maxX > app.frame.maxX + 1 {
            let from = row.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
            from.press(forDuration: 0, thenDragTo: row.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5)))
        }
        // The row's end is on screen: all of the last tile, or as much as the screen holds.
        XCTAssertLessThanOrEqual(last.frame.maxX, app.frame.maxX + 1, "The row slides to its last tile")
        XCTAssertGreaterThanOrEqual(visibleFrame(of: last, in: app).width, min(last.frame.width, app.frame.width - 48) - 1)
        XCTAssertEqual(tiles[0].frame.midY, first.midY, accuracy: 1, "The row stays where it was")
        XCTAssertEqual(card.frame.minY, cardFrame.minY, accuracy: 1, "Sliding the row does not scroll the Library")
        XCTAssertEqual(card.frame.minX, cardFrame.minX, accuracy: 1, "Sliding the row does not move Continue reading")
        capture("Tile row \(theme) \(largest ? "largest" : "default")\(chinese ? " Chinese" : "") slid to the end")
        // A vertical drag that starts on the row still scrolls the Library.
        let start = row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -160)))
        XCTAssertLessThan(card.frame.minY, cardFrame.minY - 60, "A vertical drag on the row scrolls the Library")
    }

    @MainActor func testTileRowAtDefaultTextInDay() { checkTileRow(theme: "day", largest: false) }
    @MainActor func testTileRowAtDefaultTextInNight() { checkTileRow(theme: "night", largest: false) }
    @MainActor func testTileRowAtLargestTextInDay() { checkTileRow(theme: "day", largest: true) }
    @MainActor func testTileRowAtLargestTextInNight() { checkTileRow(theme: "night", largest: true) }
    @MainActor func testTileRowInChineseAtDefaultAndLargestText() {
        checkTileRow(theme: "night", largest: false, chinese: true)
        XCUIApplication().terminate()
        checkTileRow(theme: "day", largest: true, chinese: true)
    }

    // MARK: Filter tabs

    @MainActor private func tabs(_ app: XCUIApplication) -> XCUIElement { app.segmentedControls["libraryFilter"] }

    /// Scrolls until the tabs sit in the upper part of the screen with Continue reading out of view,
    /// as in the owner's recording.
    @MainActor private func bringTabsNearTop(_ app: XCUIApplication) {
        let tabs = tabs(app)
        for _ in 0..<14 where !(tabs.exists && tabs.frame.minY < app.frame.height * 0.55) {
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
            from.press(forDuration: 0, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -220)))
        }
        XCTAssertTrue(tabs.exists)
        // Settle near 40 % of the screen height, like the recording.
        let target = app.frame.height * 0.4
        if tabs.frame.minY < target - 40 {
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
            from.press(forDuration: 0, thenDragTo: from.withOffset(CGVector(dx: 0, dy: target - tabs.frame.minY)))
        }
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(visibleFrame(of: app.buttons["featuredBook"], in: app).height, 0, "Continue reading is out of view")
    }

    /// Where the tabs are each 0.3 s for 2.4 s after a change: a later jump shows up too.
    @MainActor private func trackTabs(_ app: XCUIApplication) -> [CGFloat] {
        (0..<8).map { _ in Thread.sleep(forTimeInterval: 0.3); return tabs(app).frame.minY }
    }

    @MainActor private func checkTabsStayPut(theme: String, chinese: Bool = false) {
        let app = launch(theme: theme, chinese: chinese, books: 13)
        bringTabsNearTop(app)
        let tabs = tabs(app)
        let home = tabs.frame.minY
        capture("Tabs near the top, All books")
        var log: [String] = []
        // All four, forward and back, and the long jump both ways.
        for index in [1, 2, 3, 2, 1, 0, 3, 0] {
            let segment = tabs.buttons.element(boundBy: index)
            tapVisibleCentre(of: segment, in: app)
            let track = trackTabs(app)
            let back = visibleFrame(of: app.buttons["featuredBook"], in: app).height > 0
            log.append("tab \(index) \(segment.label): selected \(segment.isSelected), tabs y \(track.map { Int($0) }), Continue reading in view \(back)")
            XCTAssertTrue(segment.isSelected, "Tab \(index) is selected: " + log.joined(separator: "\n"))
            for y in track { XCTAssertEqual(y, home, accuracy: 2, "Tabs stay put after tab \(index):\n" + log.joined(separator: "\n")) }
            XCTAssertFalse(back, "Continue reading stays out of view after tab \(index)")
            capture("Tab \(index) \(segment.label)")
        }
        let note = XCTAttachment(string: "home \(home)\n" + log.joined(separator: "\n")); note.name = "Tab positions"; note.lifetime = .keepAlways; add(note)
    }

    @MainActor func testSwitchingTabsKeepsThemInPlaceInDay() { checkTabsStayPut(theme: "day") }
    @MainActor func testSwitchingTabsKeepsThemInPlaceInNightChinese() { checkTabsStayPut(theme: "night", chinese: true) }

    /// Typing keeps the search field in view; clearing it leaves the tabs where they were.
    @MainActor func testSearchingAndClearingKeepsTabsInPlace() {
        let app = launch(books: 13)
        bringTabsNearTop(app)
        let field = app.textFields["librarySearch"]
        tapVisibleCentre(of: field, in: app)
        field.typeText("Library Book 1")
        Thread.sleep(forTimeInterval: 1.5)
        assertOnScreen(field, in: app, "Search field while typing")
        let typed = tabs(app).frame.minY
        capture("Searching")
        // The clear button is a 19 pt glyph, under tapVisibleCentre's 20 pt floor.
        let clear = app.buttons["libraryClearSearch"]
        XCTAssertTrue(clear.waitForExistence(timeout: 5))
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: clear.frame.midX - app.frame.minX, dy: clear.frame.midY - app.frame.minY)).tap()
        XCTAssertTrue(clear.waitForNonExistence(timeout: 5), "Search cleared")
        let track = trackTabs(app)
        for y in track { XCTAssertEqual(y, typed, accuracy: 2, "Tabs stay put after clearing: \(track)") }
        XCTAssertEqual(visibleFrame(of: app.buttons["featuredBook"], in: app).height, 0, "Continue reading stays out of view")
        assertOnScreen(field, in: app, "Search field after clearing")
        capture("Search cleared")
    }

    // MARK: Cover sizes

    @MainActor private func layoutMenu(_ app: XCUIApplication) -> XCUIElement { app.buttons["libraryLayout"] }

    @MainActor private func chooseCovers(_ title: String, in app: XCUIApplication, captureMenu: String? = nil) {
        let menu = layoutMenu(app)
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        menu.tap()
        let item = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), app.debugDescription)
        if let captureMenu { capture(captureMenu) }
        item.tap()
        XCTAssertTrue(item.waitForNonExistence(timeout: 5), "Choosing a size closes the menu")
        XCTAssertEqual(menu.value as? String, title)
    }

    @MainActor private func onscreenCards(_ app: XCUIApplication) -> [(element: XCUIElement, frame: CGRect)] {
        let window = app.frame
        let top = app.navigationBars.firstMatch.frame.maxY
        let tabBar = app.tabBars.firstMatch
        var bottom = tabBar.exists && tabBar.frame.minY > window.midY ? tabBar.frame.minY : window.maxY
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists { bottom = min(bottom, keyboard.frame.minY) }
        return app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "book-")).allElementsBoundByIndex
            .map { ($0, $0.frame) }
            .filter { $0.1.maxY > top + 1 && $0.1.minY < bottom - 1 && !$0.1.isEmpty }
            .sorted { first, second in
                let a = first.1, b = second.1
                return a.minY == b.minY ? a.minX < b.minX : a.minY < b.minY
            }
    }

    @MainActor private func firstVisibleRow(_ app: XCUIApplication) throws -> [XCUIElement] {
        // A row cut by the navigation bar shows only its taller cards (ones with a progress
        // line), so count the first row that starts below the bar when there is one.
        let top = app.navigationBars.firstMatch.frame.maxY
        let onscreen = onscreenCards(app), whole = onscreen.filter { $0.frame.minY >= top - 1 }
        let cards = whole.isEmpty ? onscreen : whole
        let first = try XCTUnwrap(cards.first, "At least one row of the local Library grid is visible")
        return cards.filter { abs($0.frame.minY - first.frame.minY) < 2 }.map(\.element)
    }

    @MainActor private func assertColumns(_ count: Int, in app: XCUIApplication) throws {
        let row = try firstVisibleRow(app)
        XCTAssertEqual(row.count, count, "First visible row: \(row.map(\.identifier))")
    }

    @MainActor private func scrollLibrary(_ app: XCUIApplication, by points: CGFloat) {
        var start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.42, dy: points > 0 ? 0.78 : 0.30))
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists, keyboard.frame.minY > app.frame.midY - 100 {
            // A drag that starts on the software keyboard types ("Ft") instead of scrolling:
            // drag in the strip between the bar and the keyboard, never further than it is tall.
            let top = app.navigationBars.firstMatch.frame.maxY, room = keyboard.frame.minY - top
            let y = top + room * (points > 0 ? 0.85 : 0.15)
            start = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: app.frame.width * 0.42, dy: y - app.frame.minY))
            let distance = min(abs(points), room * 0.7) * (points > 0 ? 1 : -1)
            start.press(forDuration: 0, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -distance)),
                        withVelocity: XCUIGestureVelocity(400), thenHoldForDuration: 0.25)
            return
        }
        start.press(forDuration: 0, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -points)),
                    withVelocity: XCUIGestureVelocity(400), thenHoldForDuration: 0.25)
    }

    @MainActor private func showGrid(_ app: XCUIApplication, belowSort: Bool = false) {
        let sortButton = app.buttons["Sort and filter books"]
        for _ in 0..<14 {
            if !onscreenCards(app).isEmpty, !belowSort || visibleFrame(of: sortButton, in: app).height == 0 { return }
            scrollLibrary(app, by: 175)
        }
        XCTFail("Could not bring the Library cards into view")
    }

    @MainActor private func showCoversForCapture(_ app: XCUIApplication) throws {
        showGrid(app)
        let top = app.navigationBars.firstMatch.frame.maxY
        for _ in 0..<5 {
            let first = try XCTUnwrap(onscreenCards(app).first)
            let gap = first.frame.minY - top
            if gap < 36 { return }
            scrollLibrary(app, by: min(220, gap - 20))
        }
    }

    @MainActor func testGridSizeKeepsScrolledBookAndPersists() throws {
        let app = launch(books: 16)
        let menu = layoutMenu(app)
        XCTAssertEqual(menu.label, "Library layout")
        XCTAssertEqual(menu.value as? String, "Large covers")
        XCTAssertGreaterThanOrEqual(menu.frame.height, 44)
        XCTAssertGreaterThanOrEqual(menu.frame.width, 44)
        XCTAssertLessThan(menu.frame.midX, app.buttons["importBooks"].frame.midX)
        let sort = app.buttons["Sort and filter books"]
        showGrid(app, belowSort: true)
        XCTAssertEqual(visibleFrame(of: sort, in: app).height, 0)
        scrollLibrary(app, by: 275)
        for (choice, columns) in [("Medium covers", 3), ("Small covers", 4)] {
            let first = try XCTUnwrap(onscreenCards(app).first?.element)
            chooseCovers(choice, in: app, captureMenu: columns == 3 ? "Layout menu past Sort and Filter" : nil)
            XCTAssertGreaterThan(visibleFrame(of: first, in: app).height, 0, "Preserves \(first.identifier)")
            try assertColumns(columns, in: app)
        }

        let before = try XCTUnwrap(onscreenCards(app).first?.element)
        let beforeFrame = before.frame
        chooseCovers("Small covers", in: app)
        XCTAssertEqual(before.frame.minY, beforeFrame.minY, accuracy: 1)
        menu.tap()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.10, dy: 0.45)).tap()
        XCTAssertEqual(menu.value as? String, "Small covers")
        XCTAssertEqual(before.frame.minY, beforeFrame.minY, accuracy: 1)

        app.terminate()
        app.launch() // Same test ID, just as the same phone keeps its own defaults.
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        XCTAssertEqual(menu.value as? String, "Small covers")
        chooseCovers("Large covers", in: app)
        let header = app.staticTexts["Your library"]
        XCTAssertGreaterThan(visibleFrame(of: header, in: app).height, 0, "The offscreen grid brings Your library into view")
        try assertColumns(2, in: app)
    }

    @MainActor func testGridSizePreservesFilteredSearchAndWorksWithEmptyResults() throws {
        let app = launch(books: 16)
        bringTabsNearTop(app)
        let sort = app.buttons["Sort and filter books"]
        tapVisibleCentre(of: sort, in: app)
        let titleSort = app.buttons["Title"]
        XCTAssertTrue(titleSort.waitForExistence(timeout: 5))
        titleSort.tap()
        tapVisibleCentre(of: sort, in: app)
        let txt = app.buttons["TXT"]
        XCTAssertTrue(txt.waitForExistence(timeout: 5))
        txt.tap()

        let search = app.textFields["librarySearch"]
        tapVisibleCentre(of: search, in: app)
        search.typeText("Library Book")
        showGrid(app, belowSort: true)
        let first = try XCTUnwrap(onscreenCards(app).first?.element)
        chooseCovers("Medium covers", in: app)
        XCTAssertGreaterThan(visibleFrame(of: first, in: app).height, 0)
        try assertColumns(3, in: app)
        let titles = onscreenCards(app).map { $0.element.identifier }
        XCTAssertEqual(titles, titles.sorted { $0.localizedStandardCompare($1) == .orderedAscending })

        for _ in 0..<10 where visibleFrame(of: search, in: app).height < 25 {
            scrollLibrary(app, by: -140)
        }
        XCTAssertEqual(search.value as? String, "Library Book")
        XCTAssertTrue(app.buttons["TXT only"].exists)

        tapVisibleCentre(of: search, in: app)
        search.typeText(" impossible query")
        XCTAssertTrue(app.staticTexts["No books here yet"].waitForExistence(timeout: 5))
        chooseCovers("Small covers", in: app)
        XCTAssertEqual(search.value as? String, "Library Book impossible query")
        XCTAssertTrue(app.buttons["TXT only"].exists)
        XCTAssertTrue(app.staticTexts["No books here yet"].exists)
    }

    @MainActor private func checkCompactCovers(theme: String, chinese: Bool) throws {
        let app = launch(theme: theme, chinese: chinese, books: 16, gridFixture: true)
        let language = chinese ? "zh-Hans" : "English"
        let favorite = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@",
                                                       chinese ? "book-留意日常" : "book-The Art of Noticing:")).firstMatch
        let cloud = app.buttons[chinese ? "book-城南旧事" : "book-Evening Light"]
        XCTAssertEqual(layoutMenu(app).label, chinese ? "书库布局" : "Library layout")
        XCTAssertTrue(cloud.waitForExistence(timeout: 10))
        for (choice, columns) in [(chinese ? "中封面" : "Medium covers", 3), (chinese ? "小封面" : "Small covers", 4)] {
            chooseCovers(choice, in: app, captureMenu: columns == 3 ? "Layout menu \(theme) \(language)" : nil)
            showGrid(app)
            try assertColumns(columns, in: app)
            capture("\(choice) \(theme) \(language)")
            XCTAssertTrue(favorite.label.contains(chinese ? "已收藏" : "Favorite"))
            XCTAssertTrue(favorite.label.contains(chinese ? "日常之书" : "Everyday Library"))
            XCTAssertTrue(favorite.label.contains("EPUB"))
            XCTAssertTrue(favorite.label.contains("Leaf Editions"))
            XCTAssertTrue((favorite.value as? String)?.contains("42%") == true)
            XCTAssertEqual(cloud.value as? String, chinese ? "已读完, 在 iCloud 云盘中" : "Finished, In iCloud Drive")
        }
        app.terminate()
    }

    @MainActor func testCoverSizesInDayInEnglishAndChinese() throws {
        try checkCompactCovers(theme: "day", chinese: false)
        try checkCompactCovers(theme: "day", chinese: true)
    }

    @MainActor func testCoverSizesInNightInEnglishAndChinese() throws {
        try checkCompactCovers(theme: "night", chinese: false)
        try checkCompactCovers(theme: "night", chinese: true)
    }

    @MainActor func testCoverSizesAtLargestTextAndInLandscape() throws {
        let largeText = launch(theme: "day", largest: true, books: 16, gridFixture: true)
        chooseCovers("Medium covers", in: largeText)
        try showCoversForCapture(largeText)
        try assertColumns(1, in: largeText)
        capture("Medium at largest text")
        chooseCovers("Small covers", in: largeText)
        try showCoversForCapture(largeText)
        try assertColumns(2, in: largeText)
        capture("Small at largest text")
        largeText.terminate()

        let app = launch(theme: "night", books: 16, gridFixture: true)
        chooseCovers("Medium covers", in: app)
        setReaderOrientation(.landscapeLeft, app: app)
        try showCoversForCapture(app)
        XCTAssertGreaterThan(try firstVisibleRow(app).count, 3)
        capture("Medium landscape")
        chooseCovers("Small covers", in: app, captureMenu: "Layout menu landscape")
        try showCoversForCapture(app)
        XCTAssertGreaterThan(try firstVisibleRow(app).count, 4)
        capture("Small landscape")
    }

    @MainActor func testSmallCoversKeepFavoritesAndCloudBookActions() throws {
        let app = launch(books: 16, gridFixture: true)
        let cloud = app.buttons["book-Evening Light"]
        XCTAssertTrue(cloud.waitForExistence(timeout: 10))
        chooseCovers("Small covers", in: app)
        let favorites = tabs(app).buttons.element(boundBy: 2)
        tapVisibleCentre(of: favorites, in: app)
        XCTAssertTrue(favorites.isSelected)
        XCTAssertTrue(try firstVisibleRow(app).allSatisfy { $0.label.contains("Favorite") })
        XCTAssertEqual(layoutMenu(app).value as? String, "Small covers")

        let finished = tabs(app).buttons.element(boundBy: 3)
        tapVisibleCentre(of: finished, in: app)
        XCTAssertTrue(finished.isSelected)
        pressVisibleCentre(of: cloud, in: app, duration: 0.8)
        let mark = app.buttons["Mark as unfinished"]
        XCTAssertTrue(mark.waitForExistence(timeout: 5), "The compact card has its existing book menu")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.16)).tap()
        XCTAssertTrue(mark.waitForNonExistence(timeout: 5))
        tapVisibleCentre(of: cloud, in: app)
        XCTAssertTrue(app.webViews["bookWebView"].waitForExistence(timeout: 20), "Tap downloads and opens the cloud book")
    }
}

extension XCTestCase {
    /// Slides the Library shortcut row until `tile` is on screen: all of it, or as much as the
    /// screen holds less its margins for a tile wider than that. Each drag moves the row only as
    /// far as needed and holds before lifting, so the row does not coast past the tile.
    @MainActor func revealTile(_ tile: XCUIElement, in app: XCUIApplication) {
        XCTAssertTrue(tile.waitForExistence(timeout: 5))
        let row = app.scrollViews["libraryTiles"]
        let margin: CGFloat = 16
        for _ in 0..<8 {
            let frame = tile.frame, screen = app.frame
            let shift: CGFloat
            if frame.width > screen.width - 2 * margin { shift = frame.minX - margin }          // wide: bring its start in
            else if frame.maxX > screen.maxX - 1 { shift = frame.maxX - (screen.maxX - margin) }
            else if frame.minX < screen.minX + 1 { shift = frame.minX - margin }
            else { return }
            if abs(shift) < 2 { return }
            let step = max(-screen.width * 0.6, min(screen.width * 0.6, shift))
            let start = row.coordinate(withNormalizedOffset: CGVector(dx: step > 0 ? 0.8 : 0.2, dy: 0.5))
            start.press(forDuration: 0, thenDragTo: start.withOffset(CGVector(dx: -step, dy: 0)),
                        withVelocity: XCUIGestureVelocity(300), thenHoldForDuration: 0.4)
        }
    }
}
