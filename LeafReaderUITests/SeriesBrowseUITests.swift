import XCTest

final class SeriesBrowseUITests: XCTestCase {
    @MainActor private func launch(_ state: String? = "active", theme: String = "day", largest: Bool = false,
                                   chinese: Bool = false, empty: Bool = false, cloud: Bool = false, scroll: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "-reader.theme", theme, "-reader.scrolling", scroll ? "YES" : "NO"]
        if largest { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        if chinese { app.launchArguments += ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"] }
        app.launchEnvironment = ["LEAF_UI_TEST_ID": UUID().uuidString, "LEAF_UI_ZLIB_MOCK": "1",
                                 "LEAF_UI_CHAT_MOCK": "1", "LEAF_UI_SCENE_GEOMETRY_FIXTURE": "1"]
        if let state { app.launchEnvironment["LEAF_UI_SERIES_BROWSE_FIXTURE"] = state }
        if empty { app.launchEnvironment["LEAF_UI_EMPTY_LIBRARY"] = "1" }
        if cloud {
            app.launchEnvironment["LEAF_UI_SYNC_FIXTURE"] = "1"
            app.launchEnvironment["LEAF_UI_SERIES_FIXTURE"] = "1"
            app.launchEnvironment["LEAF_UI_SERIES_DOWNLOAD_RETRY"] = "1"
        }
        app.launch()
        setReaderOrientation(.portrait, app: app)
        registerSceneGeometryCleanup(app: app)
        XCTAssertTrue(app.buttons["openSeries"].waitForExistence(timeout: 15))
        return app
    }

    @MainActor private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<14 {
            if element.exists, visibleFrame(of: element, in: app).height >= min(element.frame.height, 44) { return }
            app.scrollViews.firstMatch.swipeUp()
        }
        XCTAssertTrue(element.exists, element.identifier)
    }
    @MainActor private func tap(_ element: XCUIElement, in app: XCUIApplication) {
        // A tile past the side edge has no visible height: slide the row before scrolling the page.
        if ["openSeries", "openReadingPlaces"].contains(element.identifier) { revealTile(element, in: app) }
        reveal(element, in: app)
        tapVisibleCentre(of: element, in: app)
    }
    @MainActor private func openSeries(_ app: XCUIApplication, id: String = "5E81E5F1-0000-4000-8000-000000000010") {
        tap(app.buttons["openSeries"], in: app)
        let card = app.buttons["series-\(id)"]
        XCTAssertTrue(card.waitForExistence(timeout: 8))
        capture("Series list")
        tap(card, in: app)
        XCTAssertTrue(app.staticTexts["seriesPageName"].waitForExistence(timeout: 8))
    }
    @MainActor private func assertReader(_ title: String, in app: XCUIApplication) {
        let web = app.webViews["bookWebView"]
        XCTAssertTrue(web.waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["Opening your book…"].waitForNonExistence(timeout: 45))
        XCTAssertTrue(web.staticTexts.firstMatch.waitForExistence(timeout: 15))
        if !app.buttons["closeBook"].exists { web.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
        XCTAssertTrue(app.staticTexts["readerBookTitle"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["readerBookTitle"].label, title)
        capture("Series opened " + title)
    }

    @MainActor func testRegularTextTilesShareARowAndReadingPlacesOpens() {
        let app = launch("single")
        let series = app.buttons["openSeries"], places = app.buttons["openReadingPlaces"]
        XCTAssertTrue(places.waitForExistence(timeout: 5))
        XCTAssertEqual(places.frame.midY, series.frame.midY, accuracy: 1)
        XCTAssertLessThan(places.frame.maxX, series.frame.minX)
        XCTAssertLessThan(series.frame.maxY, app.buttons["featuredBook"].frame.minY)
        capture("Regular text Library tiles side by side")
        tap(places, in: app)
        XCTAssertTrue(app.navigationBars["Reading places"].waitForExistence(timeout: 8))
    }

    @MainActor func testLargestDayTileListPageAndEveryStatus() {
        let app = launch(largest: true)
        let tile = app.buttons["openSeries"], places = app.buttons["openReadingPlaces"]
        XCTAssertEqual(tile.label, "Series · 1")
        XCTAssertEqual(tile.frame.midY, places.frame.midY, accuracy: 1, "Large text keeps the tiles in one row")
        XCTAssertEqual(tile.frame.height, places.frame.height, accuracy: 1)
        XCTAssertGreaterThan(tile.frame.minX, places.frame.maxX)
        capture("Day largest Library tiles")
        revealTile(tile, in: app)
        assertOnScreen(tile, in: app, "Series tile at largest text after sliding the row")
        capture("Day largest Library tiles slid to Series")
        openSeries(app)
        XCTAssertEqual(app.staticTexts["seriesReadingActionKind"].label, "Continue")
        XCTAssertTrue(app.buttons["seriesOpenPrimary-Harbour, Vol. 3"].exists)
        capture("Day largest Series reading action")
        for (volume, status) in [(1, "Unread"), (2, "Finished"), (3, "42% read"), (4, "Unread"), (5, "Almost done"), (6, "Just started")] {
            let row = app.buttons["seriesOpenRow-Harbour, Vol. \(volume)"]
            reveal(row, in: app)
            XCTAssertTrue(row.label.contains(status) || row.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", status)).count > 0,
                          "Volume \(volume): \(row.debugDescription)")
            capture("Day largest Series status " + status)
        }
    }

    @MainActor func testLargestNightChineseTileListPageStatusesAndEdit() {
        let app = launch(theme: "night", largest: true, chinese: true)
        XCTAssertEqual(app.buttons["openSeries"].label, "系列 · 1")
        XCTAssertEqual(app.buttons["openSeries"].frame.midY, app.buttons["openReadingPlaces"].frame.midY, accuracy: 1)
        capture("Night Chinese largest tiles")
        openSeries(app)
        XCTAssertEqual(app.staticTexts["seriesReadingActionKind"].label, "继续阅读")
        XCTAssertTrue(app.buttons["seriesOpenPrimary-港湾 第3卷"].label.contains("打开"))
        capture("Night Chinese largest Series page")
        for (volume, status) in [(1, "未读"), (2, "已读完"), (3, "已读 42%"), (5, "快读完了"), (6, "刚开始阅读")] {
            let row = app.buttons["seriesOpenRow-港湾 第\(volume)卷"]
            reveal(row, in: app)
            XCTAssertTrue(row.label.contains(status) || row.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", status)).count > 0)
            capture("Chinese status " + status)
        }
        app.buttons["editSeries"].tap()
        XCTAssertTrue(app.textFields["seriesName"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.textFields["seriesName"].value as? String, "港湾故事")
        capture("Series Edit reuses the editor")
        app.buttons["cancelSeries"].tap()
        XCTAssertTrue(app.buttons["editSeries"].waitForExistence(timeout: 8))
        // Cancellation preserves the scrolled position, so the top of the lazy page may be offscreen.
        let name = app.staticTexts["seriesPageName"]
        for _ in 0..<8 {
            if name.exists { break }
            app.scrollViews.firstMatch.swipeDown()
        }
        XCTAssertEqual(name.label, "港湾故事")
    }

    @MainActor func testFinishingThreeOffersFourWithOneUnreadInPages() { finishVolumeThree(scroll: false) }
    @MainActor func testFinishingThreeOffersFourWithOneUnreadInScroll() { finishVolumeThree(scroll: true) }

    @MainActor private func finishVolumeThree(scroll: Bool) {
        let app = launch("acceptance", theme: scroll ? "night" : "day", scroll: scroll)
        openSeries(app)
        tap(app.buttons["seriesOpenPrimary-Harbour, Vol. 3"], in: app)
        assertReader("Harbour, Vol. 3", in: app)
        let web = app.webViews["bookWebView"]
        let chapter = app.staticTexts["readerChapterTitle"]
        let resumed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "A quiet crossing"), object: chapter)
        XCTAssertEqual(XCTWaiter.wait(for: [resumed], timeout: 10), .completed, "Continue resumes at the saved passage")
        app.sliders["readingProgress"].adjust(toNormalizedSliderPosition: 0.85)
        if app.buttons["closeBook"].exists { web.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
        let card = app.descendants(matching: .any)["nextVolume"].firstMatch
        for _ in 0..<14 {
            if card.waitForExistence(timeout: 1.5) { break }
            if scroll {
                let start = web.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
                start.press(forDuration: 0, thenDragTo: web.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)),
                            withVelocity: .fast, thenHoldForDuration: 0)
            } else {
                web.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
            }
        }
        XCTAssertTrue(card.waitForExistence(timeout: 8), "Reading to the end triggers the in-reader offer")
        XCTAssertEqual(app.buttons["openNextVolume"].label, "Open Harbour, Vol. 4")
        capture("Reader offers Vol 4")
        if !app.buttons["closeBook"].exists { web.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
        XCTAssertTrue(app.buttons["closeBook"].waitForExistence(timeout: 5))
        app.buttons["closeBook"].tap()
        XCTAssertTrue(app.staticTexts["seriesPageName"].waitForExistence(timeout: 8))
        XCTAssertEqual(app.staticTexts["seriesReadingActionKind"].label, "Read next")
        let next = app.buttons["seriesOpenPrimary-Harbour, Vol. 4"]
        XCTAssertTrue(next.exists)
        XCTAssertEqual(app.staticTexts["seriesCounts"].label, "3 owned books · 1 finished")
        capture("Finish Vol 3 offers Vol 4 while Vol 1 is unread")
        let gap = app.staticTexts["seriesGap-1-3"]
        reveal(gap, in: app)
        XCTAssertTrue(gap.label.contains("Vol. 1 to Vol. 3"))
        XCTAssertTrue(app.buttons["seriesOpenRow-Harbour, Vol. 1"].label.contains("Unread"))
        capture("Title gap without invented volume totals")
        for _ in 0..<8 where visibleFrame(of: next, in: app).height < 30 { app.scrollViews.firstMatch.swipeDown() }
        tap(next, in: app)
        assertReader("Harbour, Vol. 4", in: app)
    }

    @MainActor func testContinueReadingMenuViewsTheGroupAndContinueOpensThree() {
        let app = launch("acceptance")
        let featured = app.buttons["featuredBook"]
        reveal(featured, in: app)
        pressVisibleCentre(of: featured, in: app, duration: 1.2)
        XCTAssertTrue(app.buttons["View series"].waitForExistence(timeout: 5))
        app.buttons["View series"].tap()
        XCTAssertTrue(app.staticTexts["seriesPageName"].waitForExistence(timeout: 8))
        XCTAssertEqual(app.staticTexts["seriesReadingActionKind"].label, "Continue")
        tap(app.buttons["seriesOpenPrimary-Harbour, Vol. 3"], in: app)
        assertReader("Harbour, Vol. 3", in: app)
    }

    @MainActor func testLibrarySearchBySeriesNameAndBookMenuAndAboutEntryPoints() {
        let app = launch("acceptance")
        let search = app.textFields["librarySearch"]
        tap(search, in: app); search.typeText("Harbour Tales")
        let book = app.buttons["book-Harbour, Vol. 1"]
        reveal(book, in: app)
        XCTAssertTrue(book.exists)
        XCTAssertFalse(app.buttons["book-The Art of Noticing"].exists)
        capture("Library search finds series members")
        pressVisibleCentre(of: book, in: app, duration: 1.2)
        XCTAssertTrue(app.buttons["View series"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Series"].exists)
        app.buttons["View series"].tap()
        XCTAssertTrue(app.staticTexts["seriesPageName"].waitForExistence(timeout: 6))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        reveal(book, in: app)
        pressVisibleCentre(of: book, in: app, duration: 1.2)
        app.buttons["About this book"].tap()
        let view = app.buttons["aboutViewSeries"]
        XCTAssertTrue(view.waitForExistence(timeout: 8)); tap(view, in: app)
        XCTAssertTrue(app.staticTexts["seriesPageName"].waitForExistence(timeout: 6))
        capture("About this book View series")
        tap(app.buttons["seriesOpenPrimary-Harbour, Vol. 3"], in: app)
        assertReader("Harbour, Vol. 3", in: app)
    }

    @MainActor func testEmptyLibraryAndUngroupedGuidanceAtLargestText() {
        var app = launch(nil, largest: true, empty: true)
        XCTAssertEqual(app.buttons["openSeries"].label, "Series · 0")
        tap(app.buttons["openSeries"], in: app)
        XCTAssertTrue(app.buttons["seriesImportBooks"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.navigationBars.buttons["newSeries"].exists)
        capture("No books Series guidance")
        app.terminate()
        app = launch(nil, theme: "night", largest: true)
        tap(app.buttons["openSeries"], in: app)
        XCTAssertTrue(app.staticTexts["Touch and hold a book in Library, then choose Add to a series."].waitForExistence(timeout: 6))
        capture("Books without series guidance")
    }

    @MainActor func testAllFinishedSingleVolumeAndRemovedShelfMembers() {
        var app = launch("finished", theme: "night")
        openSeries(app)
        XCTAssertTrue(app.descendants(matching: .any)["seriesAllFinished"].firstMatch.exists)
        XCTAssertFalse(app.descendants(matching: .any)["seriesReadingAction"].firstMatch.exists)
        capture("All owned books finished")
        app.terminate()
        app = launch("single")
        openSeries(app)
        XCTAssertEqual(app.staticTexts["seriesCounts"].label, "1 owned book · 0 finished")
        tap(app.buttons["seriesAddVolumes"], in: app)
        XCTAssertTrue(app.textFields["seriesName"].waitForExistence(timeout: 5))
        app.buttons["cancelSeries"].tap()
        app.terminate()
        app = launch("removed")
        openSeries(app)
        XCTAssertFalse(app.descendants(matching: .any)["seriesReadingAction"].firstMatch.exists)
        XCTAssertTrue(app.buttons["seriesOpenRow-Harbour, Vol. 1"].exists)
        capture("Removed shelf members keep tappable rows")
    }

    @MainActor func testCloudCountDownloadFailureRetryAndOpen() {
        let app = launch(nil, theme: "night", empty: true, cloud: true)
        for _ in 0..<10 where app.buttons["openSeries"].label != "Series · 1" { RunLoop.current.run(until: Date().addingTimeInterval(0.5)) }
        openSeries(app, id: "5E81E5F1-0000-4000-8000-000000000001")
        XCTAssertTrue(app.staticTexts["seriesCounts"].label.contains("2 owned books"))
        let download = app.buttons["seriesDownloadRow-A Second Field Guide"]
        tap(download, in: app)
        let retry = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Retry"), object: download)
        XCTAssertEqual(XCTWaiter.wait(for: [retry], timeout: 10), .completed)
        capture("Series cloud retry")
        tap(download, in: app)
        let open = app.buttons["seriesOpenRow-A Second Field Guide"]
        XCTAssertTrue(open.waitForExistence(timeout: 15))
        capture("Downloaded volume offers Open")
        tap(open, in: app)
        assertReader("A Second Field Guide", in: app)
    }

    @MainActor func testMissingSeriesVolumeNamesThisDevice() {
        let app = launch("missing", largest: true)
        openSeries(app)
        let missing = app.staticTexts["The file isn’t on this device."].firstMatch
        reveal(missing, in: app)
        XCTAssertTrue(missing.exists)
        capture("Series with a volume missing on this device")
    }

    // MARK: The Series list's options button

    /// The options button and its menu, the editor it opens, and the page's own Edit, in one appearance.
    @MainActor private func checkOptions(theme: String, largest: Bool, chinese: Bool) {
        let app = launch(theme: theme, largest: largest, chinese: chinese)
        let look = "\(theme) \(largest ? "largest" : "default") \(chinese ? "Chinese" : "English")"
        let id = "5E81E5F1-0000-4000-8000-000000000010", name = chinese ? "港湾故事" : "Harbour Tales"
        tap(app.buttons["openSeries"], in: app)
        let card = app.buttons["series-\(id)"], options = app.buttons["seriesOptions-\(id)"]
        XCTAssertTrue(card.waitForExistence(timeout: 8))
        XCTAssertTrue(options.exists)
        XCTAssertEqual(options.label, chinese ? "“港湾故事”的系列选项" : "Series options for Harbour Tales")
        assertOnScreen(options, in: app, "Options button " + look)
        XCTAssertTrue(card.frame.contains(options.frame), "\(card.frame) \(options.frame)")
        XCTAssertGreaterThanOrEqual(options.frame.width, 44)
        capture("Series list options button " + look)
        tapVisibleCentre(of: options, in: app)
        let edit = app.buttons[chinese ? "编辑系列" : "Edit series"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons[chinese ? "结束系列" : "End series"].exists)
        XCTAssertFalse(app.buttons[chinese ? "合并系列…" : "Merge series…"].exists, "One series has nothing to merge with")
        XCTAssertFalse(app.staticTexts["seriesPageName"].exists)
        capture("Series options menu " + look)
        edit.tap()
        XCTAssertTrue(app.textFields["seriesName"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.textFields["seriesName"].value as? String, name)
        if chinese { XCTAssertTrue(app.staticTexts["阅读顺序"].exists, "The editor is in Chinese") }
        capture("Series editor from options " + look)
        app.buttons["cancelSeries"].tap()
        XCTAssertTrue(app.textFields["seriesName"].waitForNonExistence(timeout: 5))
        tapVisibleCentre(of: card, in: app)
        XCTAssertTrue(app.staticTexts["seriesPageName"].waitForExistence(timeout: 8))
        let pageEdit = app.buttons["editSeries"]
        XCTAssertTrue(pageEdit.exists)
        XCTAssertEqual(pageEdit.label, chinese ? "编辑" : "Edit")
        assertOnScreen(pageEdit, in: app, overBars: true, "Series page Edit " + look)
        capture("Series page Edit button " + look)
    }

    @MainActor func testOptionsButtonDayDefaultEnglish() { checkOptions(theme: "day", largest: false, chinese: false) }
    @MainActor func testOptionsButtonNightDefaultEnglish() { checkOptions(theme: "night", largest: false, chinese: false) }
    @MainActor func testOptionsButtonDayLargestChinese() { checkOptions(theme: "day", largest: true, chinese: true) }
    @MainActor func testOptionsButtonNightLargestChinese() { checkOptions(theme: "night", largest: true, chinese: true) }
}
