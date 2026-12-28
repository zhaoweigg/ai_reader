import XCTest

/// Continue to the next volume: grouping owned books into a series in Library, and the
/// end-of-volume offer in the reader, in Pages and Scroll and both orientations.
final class NextVolumeUITests: XCTestCase {
    @MainActor private func launch(seriesFixture: Bool = true, contentsBook: Bool = true, sync: Bool = false,
                                   flow: String? = nil, theme: String? = nil, largeType: Bool = false,
                                   unavailable: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        if largeType { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityM"] }
        if let flow { app.launchArguments += ["-reader.scrolling", flow == "Scroll" ? "YES" : "NO"] }
        if let theme { app.launchArguments += ["-reader.theme", theme] }
        app.launchEnvironment["LEAF_UI_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["LEAF_UI_ZLIB_MOCK"] = "1"
        app.launchEnvironment["LEAF_UI_CHAT_MOCK"] = "1"
        app.launchEnvironment["LEAF_UI_SCENE_GEOMETRY_FIXTURE"] = "1"
        if seriesFixture { app.launchEnvironment["LEAF_UI_SERIES_FIXTURE"] = "1" }
        if unavailable { app.launchEnvironment["LEAF_UI_SERIES_UNAVAILABLE"] = "1" }
        if contentsBook {
            let fixture = Bundle(for: NextVolumeUITests.self).url(forResource: "AboutBook", withExtension: "epub")!
            app.launchEnvironment["LEAF_UI_CONTENTS_BOOK"] = try! Data(contentsOf: fixture).base64EncodedString()
            app.launchEnvironment["LEAF_UI_CONTENTS_LOCATOR"] = "section:0"
        }
        if sync { app.launchEnvironment["LEAF_UI_SYNC_FIXTURE"] = "1"; app.launchEnvironment["LEAF_UI_EMPTY_LIBRARY"] = "1" }
        app.launch()
        setReaderOrientation(.portrait, app: app)
        registerSceneGeometryCleanup(app: app)
        return app
    }

    // MARK: Reader helpers

    @MainActor private func readingSurface(_ app: XCUIApplication) -> XCUIElement { app.webViews["bookWebView"] }
    @MainActor private func waitForBook(_ app: XCUIApplication) {
        XCTAssertTrue(readingSurface(app).waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["Opening your book…"].waitForNonExistence(timeout: 60))
        XCTAssertFalse(app.otherElements["readerError"].exists)
        XCTAssertTrue(readingSurface(app).staticTexts.firstMatch.waitForExistence(timeout: 10))
    }
    @MainActor private func showReaderControls(_ app: XCUIApplication) {
        if !app.buttons["closeBook"].exists {
            let surface = readingSurface(app)
            surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            if !app.buttons["closeBook"].waitForExistence(timeout: 2) { surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap() }
        }
        XCTAssertTrue(app.buttons["closeBook"].waitForExistence(timeout: 5))
    }
    @MainActor private func hideReaderControls(_ app: XCUIApplication) {
        guard app.buttons["closeBook"].exists else { return }
        readingSurface(app).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        _ = app.buttons["closeBook"].waitForNonExistence(timeout: 3)
    }
    /// Reads to the end of the book: the slider jumps near it (a jump finishes nothing), then the
    /// reader turns pages in Pages or scrolls in Scroll, as a person would, until the offer shows.
    @MainActor private func goToEnd(_ app: XCUIApplication, scroll: Bool = false) {
        showReaderControls(app)
        app.sliders["readingProgress"].adjust(toNormalizedSliderPosition: 0.8)
        hideReaderControls(app)
        let card = app.descendants(matching: .any)["nextVolume"]
        for _ in 0..<16 where !card.waitForExistence(timeout: 1.5) {
            let surface = readingSurface(app)
            if scroll {
                let start = surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
                start.press(forDuration: 0, thenDragTo: surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)), withVelocity: .fast, thenHoldForDuration: 0)
            } else {
                surface.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
            }
        }
    }
    @MainActor private func openLibraryBook(_ title: String, app: XCUIApplication) {
        // The book just read moves to the front of the grid, which can leave its card above the screen.
        let card = app.buttons["book-\(title)"]
        if card.waitForExistence(timeout: 5) { for _ in 0..<6 where card.frame.minY < 120 { app.scrollViews.firstMatch.swipeDown() } }
        tapVisibleLibraryCard(card, app: app)
        waitForBook(app)
    }
    /// The title in the reader's header, the book now open.
    @MainActor private func openBookTitle(_ app: XCUIApplication, is title: String) -> Bool {
        // Opening another book replaces the reader; ask until the new one answers.
        let header = app.staticTexts["readerBookTitle"]
        for _ in 0..<6 {
            showReaderControls(app)
            let matched = header.waitForExistence(timeout: 3) && header.label == title
            hideReaderControls(app)
            if matched { return true }
            sleep(1)
        }
        return false
    }

    // MARK: End-of-volume offer

    @MainActor func testTheEndOfAVolumeOffersTheNextInPagesAndOpensItOnlyWhenTapped() throws { try endOfVolume(flow: "Pages", theme: "night") }
    @MainActor func testTheEndOfAVolumeOffersTheNextInScrollAndOpensItOnlyWhenTapped() throws { try endOfVolume(flow: "Scroll", theme: "paper") }
    @MainActor func testUnavailableNextVolumeUsesDeviceWording() {
        continueAfterFailure = false
        let app = launch(unavailable: true)
        openLibraryBook("The Keeper's Log", app: app)
        goToEnd(app)
        let title = app.descendants(matching: .any)["nextVolumeTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        XCTAssertTrue(title.label.contains("The file isn’t on this device."), title.label)
        XCTAssertFalse(app.buttons["openNextVolume"].exists)
        capture("Next volume is unavailable on this device")
    }

    @MainActor private func endOfVolume(flow: String, theme: String) throws {
        continueAfterFailure = false
        let app = launch(flow: flow, theme: theme)
        openLibraryBook("The Keeper's Log", app: app)
        let card = app.descendants(matching: .any)["nextVolume"]
        XCTAssertFalse(card.exists, "Nothing is offered before the end")
        let surface = readingSurface(app)
        let width = surface.frame.width

        goToEnd(app, scroll: flow == "Scroll")
        XCTAssertTrue(card.waitForExistence(timeout: 8), "The end of the volume offers the next")
        let title = app.descendants(matching: .any)["nextVolumeTitle"]
        XCTAssertTrue(title.label.contains("Next in Harbour Tales"), title.label)
        XCTAssertTrue(title.label.contains("2. The Art of Noticing"), title.label)
        XCTAssertEqual(app.buttons["openNextVolume"].label, "Open The Art of Noticing")
        XCTAssertEqual(surface.frame.width, width, accuracy: 0.5, "The card floats: the text keeps its width")
        assertOnScreen(card, in: app, overBars: true, "Next-volume card in portrait")
        capture("\(flow) end of volume offers the next, portrait")
        try captureReaderFrames("\(flow) portrait next volume with controls down", app: app)
        showReaderControls(app)
        try captureReaderFrames("\(flow) portrait next volume with controls up", app: app)
        hideReaderControls(app)

        // Never opened on its own.
        sleep(3)
        XCTAssertTrue(openBookTitle(app, is: "The Keeper's Log"))
        XCTAssertTrue(card.waitForExistence(timeout: 3))

        // Ask Leaf covers the card while open; a draft is kept, and the card is back after closing.
        app.buttons["openReaderChat"].tap()
        let input = app.textFields["readerChatInput"].exists ? app.textFields["readerChatInput"] : app.textViews["readerChatInput"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        XCTAssertFalse(card.exists, "The card steps aside for Ask Leaf")
        input.tap(); input.typeText("Keep this draft at the end")
        app.buttons["closeReaderChat"].tap()
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        app.buttons["openReaderChat"].tap()
        XCTAssertEqual((app.textFields["readerChatInput"].exists ? app.textFields["readerChatInput"] : app.textViews["readerChatInput"]).value as? String,
                       "Keep this draft at the end")
        app.buttons["closeReaderChat"].tap()

        setReaderOrientation(.landscapeLeft, app: app)
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        assertOnScreen(card, in: app, overBars: true, "Next-volume card in landscape")
        XCTAssertLessThanOrEqual(card.frame.width, 361, "The card does not span a landscape page")
        capture("\(flow) end of volume offers the next, landscape")
        try captureReaderFrames("\(flow) landscape next volume with controls down", app: app)
        showReaderControls(app)
        try captureReaderFrames("\(flow) landscape next volume with controls up", app: app)
        hideReaderControls(app)
        setReaderOrientation(.portrait, app: app)

        // A seek away from the end leaves the card and adds the way back above it.
        func seekAwayWithTheCardKept() throws {
            XCTAssertTrue(app.buttons["openNextVolume"].waitForExistence(timeout: 3))
            showReaderControls(app)
            app.sliders["readingProgress"].adjust(toNormalizedSliderPosition: 0.35)
            XCTAssertTrue(app.buttons["returnToReading"].waitForExistence(timeout: 5))
            XCTAssertTrue(card.exists, "The card stays for the reading that finished the volume")
            showReaderControls(app)
            try captureReaderFrames("\(flow) portrait next volume with way back and controls up", app: app)
            capture("\(flow) next volume above way back")
            hideReaderControls(app)
            try captureReaderFrames("\(flow) portrait next volume with way back and controls down", app: app)
            // The way back's close button reaches up to the card and no further.
            let close = app.buttons["dismissReturnPoint"], area = close.frame
            XCTAssertGreaterThanOrEqual(area.height, 56)
            XCTAssertGreaterThanOrEqual(area.minY, card.frame.maxY - 0.5, "\(area) under \(card.frame)")
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: area.midX - app.frame.minX, dy: area.minY + 2 - app.frame.minY)).tap()
            XCTAssertTrue(close.waitForNonExistence(timeout: 4), "Its top edge closes the way back")
            XCTAssertTrue(card.exists, "and leaves the card")
        }

        if flow == "Scroll" {
            // Rotating reflows Scroll around its top line, which leaves the end below the screen;
            // read down to the end again so the place saved on closing is the end.
            let surface = readingSurface(app)
            func readToTheEnd() {
                for _ in 0..<4 {
                    surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
                        .press(forDuration: 0, thenDragTo: surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)), withVelocity: .fast, thenHoldForDuration: 0)
                }
                sleep(1)
            }
            readToTheEnd()
            // A finished volume reopened offers the next only at its end, so seek in this reading.
            try seekAwayWithTheCardKept()
            // Back to the end with the slider: the way back can point at an earlier place
            // (it read "Back to 0%" here), and the place saved on closing must be the end.
            showReaderControls(app)
            app.sliders["readingProgress"].adjust(toNormalizedSliderPosition: 1)
            hideReaderControls(app)
            readToTheEnd()
            // Dismissed, it stays away for this reading; reopening the volume offers it again.
            app.buttons["dismissNextVolume"].tap()
            XCTAssertTrue(card.waitForNonExistence(timeout: 3))
            showReaderControls(app); app.buttons["closeBook"].tap()
            openLibraryBook("The Keeper's Log", app: app)
            XCTAssertTrue(card.waitForExistence(timeout: 8), "A finished volume offers the next when reopened")
        }

        if flow != "Scroll" { try seekAwayWithTheCardKept() }
        XCTAssertTrue(app.buttons["openNextVolume"].waitForExistence(timeout: 3))
        app.buttons["openNextVolume"].tap()
        waitForBook(app)
        XCTAssertTrue(openBookTitle(app, is: "The Art of Noticing"), "Open goes to the next volume")
        XCTAssertFalse(card.exists, "The next volume, not finished, offers nothing")
        capture("\(flow) next volume opened")
        showReaderControls(app); app.buttons["closeBook"].tap()
        XCTAssertTrue(app.buttons["openLibraryChat"].waitForExistence(timeout: 10))
    }

    @MainActor func testANextVolumeStillInICloudDownloadsWhileTheReaderKeepsReading() {
        continueAfterFailure = false
        let app = launch(contentsBook: false, sync: true)
        // The synced library lists the first volume; opening it downloads it.
        openLibraryBook("A Field Guide to Slow Days", app: app)
        goToEnd(app)
        let card = app.descendants(matching: .any)["nextVolume"]
        XCTAssertTrue(card.waitForExistence(timeout: 8))
        XCTAssertTrue(app.descendants(matching: .any)["nextVolumeTitle"].label.contains("In iCloud Drive"))
        XCTAssertFalse(app.buttons["openNextVolume"].exists, "A file not yet here cannot be opened")
        capture("Next volume in iCloud Drive")
        app.buttons["downloadNextVolume"].tap()
        XCTAssertTrue(app.buttons["openNextVolume"].waitForExistence(timeout: 20), "Once downloaded, it can be opened")
        // Downloading neither closed nor replaced the open volume.
        XCTAssertTrue(openBookTitle(app, is: "A Field Guide to Slow Days"))
        XCTAssertTrue(card.exists)
        capture("Next volume downloaded, still reading the first")
        app.buttons["openNextVolume"].tap()
        waitForBook(app)
        XCTAssertTrue(openBookTitle(app, is: "A Second Field Guide"))
        XCTAssertTrue(readingSurface(app).staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "second volume begins")).firstMatch.waitForExistence(timeout: 5))
    }

    // MARK: Grouping in Library

    @MainActor func testGroupingASeriesInLibraryTakesAFewTapsAndAReorderOrRemovalKeepsTheOrder() {
        continueAfterFailure = false
        let app = launch(seriesFixture: false, contentsBook: false)
        let card = app.buttons["book-The Art of Noticing"]
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        for _ in 0..<6 where visibleLibraryCardFrame(card, app: app).height < 120 { app.scrollViews.firstMatch.swipeUp() }
        pressVisibleCentre(of: card, in: app, duration: 1.2)
        XCTAssertTrue(app.buttons["Add to a series"].waitForExistence(timeout: 5))
        app.buttons["Add to a series"].tap()
        XCTAssertTrue(app.buttons["newSeries"].waitForExistence(timeout: 5))
        app.buttons["newSeries"].tap()
        let name = app.textFields["seriesName"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertEqual(name.value as? String, "The Art of Noticing", "A new series is named after the book")
        XCTAssertTrue(app.buttons["saveSeries"].isEnabled, "One volume is enough to save")
        name.tap()
        name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 24)); name.typeText("Leaf Samples")
        XCTAssertEqual(name.value as? String, "Leaf Samples")
        name.typeText("\n") // Done on the keyboard ends editing the name.
        app.buttons["addToSeries-A Short History of Stars"].tap()
        app.buttons["addToSeries-A Field Guide to Slow Days"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["seriesVolume-3"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.descendants(matching: .any)["seriesVolume-2"].label.hasSuffix("Volume 2, A Short History of Stars"))
        capture("Series editor with three volumes")

        // Reorder: drag volume 3 above volume 2 with its reorder control ("Reorder Volume 3, …").
        _ = app.keyboards.firstMatch.waitForNonExistence(timeout: 3)
        let handle = app.buttons["Reorder Volume 3, A Field Guide to Slow Days"]
        XCTAssertTrue(handle.waitForExistence(timeout: 5), "Rows show their reorder control")
        handle.press(forDuration: 0.6, thenDragTo: app.descendants(matching: .any)["seriesVolume-2"], withVelocity: .slow, thenHoldForDuration: 0.4)
        expectation(for: NSPredicate(format: "label ENDSWITH %@", "Volume 2, A Field Guide to Slow Days"), evaluatedWith: app.descendants(matching: .any)["seriesVolume-2"])
        waitForExpectations(timeout: 3)
        app.buttons["saveSeries"].tap()
        XCTAssertTrue(app.textFields["seriesName"].waitForNonExistence(timeout: 5))

        XCTAssertEqual(card.label, "The Art of Noticing, Leaf Editions, EPUB, Volume 1, Leaf Samples")
        let stars = app.buttons["book-A Short History of Stars"]
        XCTAssertTrue(stars.label.contains("Volume 3, Leaf Samples"), stars.label)
        capture("Library cards show their series")

        // Removing volume 2 from the library renumbers the rest.
        let guide = app.buttons["book-A Field Guide to Slow Days"]
        for _ in 0..<6 where visibleLibraryCardFrame(guide, app: app).height < 120 { app.scrollViews.firstMatch.swipeUp() }
        pressVisibleCentre(of: guide, in: app, duration: 1.2)
        XCTAssertTrue(app.buttons["Remove book"].waitForExistence(timeout: 5))
        app.buttons["Remove book"].tap()
        app.buttons["Remove from library"].tap()
        XCTAssertTrue(guide.waitForNonExistence(timeout: 5))
        expectation(for: NSPredicate(format: "label CONTAINS %@", "Volume 2, Leaf Samples"), evaluatedWith: stars)
        waitForExpectations(timeout: 5)
    }
}
