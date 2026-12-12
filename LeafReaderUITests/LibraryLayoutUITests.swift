import UIKit
import XCTest

/// The top of Library: the shortcut tiles in one sideways row (each label on one line, equal
/// heights, the next tile peeking in) and the filter tabs, which stay put on screen when a tab
/// or a search changes the grid below them. The tabs cases use a 13-book Library, four in
/// progress, one favourite and two finished, with the Z-Library and bestseller shelves above.
final class LibraryLayoutUITests: XCTestCase {
    @MainActor private func launch(theme: String = "day", largest: Bool = false, chinese: Bool = false,
                                   extraTiles: Bool = false, books: Int? = nil) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "-reader.theme", theme]
        if largest { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        if chinese { app.launchArguments += ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"] }
        app.launchEnvironment = ["LEAF_UI_TEST_ID": UUID().uuidString, "LEAF_UI_ZLIB_MOCK": "1", "LEAF_UI_ZLIB_SHELF": "1",
                                 "LEAF_UI_BESTSELLERS_MOCK": "1", "LEAF_UI_CHAT_MOCK": "1", "LEAF_UI_SCENE_GEOMETRY_FIXTURE": "1"]
        if extraTiles { app.launchEnvironment["LEAF_UI_LIBRARY_EXTRA_TILES"] = "1" }
        if let books { app.launchEnvironment["LEAF_UI_LIBRARY_BOOKS"] = "\(books)" }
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
        let ids = ["openReadingPlaces", "openSeries", "libraryExtraTile-1", "libraryExtraTile-2"]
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
        let last = tiles[3]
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
