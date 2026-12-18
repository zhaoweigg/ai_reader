import XCTest

final class LibraryPortionUITests: XCTestCase {
    private let epub = "The Art of Noticing"
    private let pdf = "Notes from the Coast"
    private let cloudBook = "A Field Guide to Slow Days"
    private let plan = "plan=finishBy:2026-12-20"

    @MainActor private func launch(_ fixture: String, cloud: Bool = false, largest: Bool = false,
                                   showPace: Bool = true) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if largest {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL", "-reader.theme", "night"]
        }
        if !showPace { app.launchArguments += ["-reading.showPace", "NO"] }
        // December 18 at noon UTC, independent of the test Mac's calendar day.
        let testDate = Date(timeIntervalSince1970: 1_797_595_200)
        app.launchEnvironment = [
            "LEAF_UI_TEST_ID": UUID().uuidString, "LEAF_UI_ZLIB_MOCK": "1", "LEAF_UI_CHAT_MOCK": "1",
            "LEAF_UI_SCENE_GEOMETRY_FIXTURE": "1", "LEAF_UI_PORTION_CLOCK": "\(testDate.timeIntervalSinceNow)@UTC",
        ]
        if cloud {
            app.launchEnvironment["LEAF_UI_SYNC_FIXTURE"] = "1"
            app.launchEnvironment["LEAF_UI_EMPTY_LIBRARY"] = "1"
            app.launchEnvironment["LEAF_UI_PORTION_OTHER_DEVICE"] = fixture
        } else {
            app.launchEnvironment["LEAF_UI_PORTION_FIXTURE"] = fixture
            app.launchEnvironment["LEAF_UI_SHELF_BOOKS"] = "3"
        }
        app.launch()
        XCTAssertTrue(app.buttons["featuredBook"].waitForExistence(timeout: 15))
        setReaderOrientation(.portrait, app: app)
        registerSceneGeometryCleanup(app: app)
        return app
    }

    @MainActor private func element(_ id: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    @MainActor private func hasLabel(_ fragment: String, _ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 5), element.identifier)
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", fragment), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 5), .completed, "Expected \(fragment) in \(element.label)")
    }

    @MainActor private func assertShelfGeometry(_ app: XCUIApplication) {
        let titles = [epub, "A Short History of Stars", pdf]
        let frames = titles.map { element("shelfCard-\($0)", in: app).frame }
        for frame in frames.dropFirst() { XCTAssertEqual(frame.height, frames[0].height, accuracy: 1) }
        let peek = app.frame.maxX - frames[1].minX
        XCTAssertGreaterThanOrEqual(peek, 10)
        XCTAssertLessThanOrEqual(peek, 40)
        let evidence = XCTAttachment(string: "Window \(app.frame)\n\(zip(titles, frames).map { "\($0): \($1)" }.joined(separator: "\n"))")
        evidence.name = "Portion shelf geometry"
        evidence.lifetime = .keepAlways
        add(evidence)
    }

    @MainActor private func revealShelf(_ app: XCUIApplication) {
        // The landscape header or larger Library text can put the shelf below the tab bar.
        let shelf = app.scrollViews["continueReadingShelf"]
        for _ in 0..<4 where visibleFrame(of: shelf, in: app).height < shelf.frame.height - 1 {
            let top = app.navigationBars.firstMatch.frame.maxY
            let bottom = app.tabBars.firstMatch.frame.minY
            let target = (top + bottom) / 2
            let delta = target - shelf.frame.midY
            // A shorter drag can end before the scroll view recognises it.
            let distance = min(app.frame.height * 0.42, max(26, abs(delta))) * (delta < 0 ? -1 : 1)
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.76, dy: distance < 0 ? 0.68 : 0.32))
            start.press(forDuration: 0, thenDragTo: start.withOffset(CGVector(dx: 0, dy: distance)),
                        withVelocity: .slow, thenHoldForDuration: 0.1)
        }
        XCTAssertEqual(visibleFrame(of: shelf, in: app).height, shelf.frame.height, accuracy: 1)
    }

    @MainActor private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        XCTAssertTrue(element.waitForExistence(timeout: 5), element.identifier)
        let scroll = app.scrollViews["bookAbout"]
        for _ in 0..<6 where visibleFrame(of: element, in: app).height < element.frame.height - 1 {
            let height = scroll.frame.height
            let start = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.72))
            start.press(forDuration: 0, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -height * 0.35)),
                        withVelocity: .slow, thenHoldForDuration: 0.1)
        }
    }

    @MainActor private func openAbout(_ app: XCUIApplication, card: XCUIElement? = nil) {
        pressVisibleCentre(of: card ?? app.buttons["featuredBook"], in: app, duration: 1.2)
        let about = app.buttons["About this book"]
        XCTAssertTrue(about.waitForExistence(timeout: 5))
        about.tap()
        XCTAssertTrue(app.navigationBars["About this book"].waitForExistence(timeout: 5))
    }

    @MainActor func testPercentShelfAndAboutAcrossOrientations() {
        let app = launch("\(plan)|stop=@0.54|startDay=-1|from=@0.25|reached=@0.75")
        for (direction, name): (UIDeviceOrientation, String) in [(.portrait, "portrait"), (.landscapeLeft, "landscape")] {
            if direction.isLandscape {
                setReaderOrientation(direction, app: app)
                revealShelf(app)
            }
            hasLabel("To 54%", app.buttons["featuredBook"])
            assertShelfGeometry(app)
            assertOnScreen(app.buttons["featuredBook"].staticTexts["To 54%"], in: app, "Percent caption, \(name)")
            capture("Percent shelf, \(name)")
        }
        setReaderOrientation(.portrait, app: app)
        openAbout(app)
        hasLabel("20 Dec · On track", element("aboutPortionDate", in: app))
        hasLabel("To 54%", element("aboutPortionToday", in: app))
        hasLabel("3 days", element("aboutPortionLeft", in: app))
        let localStatus = element("aboutPortionSync", in: app)
        hasLabel("On this device", localStatus)
        reveal(localStatus, in: app)
        capture("Local date plan on this device, portrait")
    }

    @MainActor func testPDFStopShelfAcrossOrientations() {
        let app = launch("book=\(pdf)|\(plan)|startDay=-1|start=pdf:0@0|from=pdf:2@0.67|reached=pdf:3@1|stop=pdf:3@1")
        let card = app.buttons["continueReading-\(pdf)"]
        let shelf = app.scrollViews["continueReadingShelf"]
        for (direction, name): (UIDeviceOrientation, String) in [(.portrait, "portrait"), (.landscapeLeft, "landscape")] {
            if direction.isLandscape {
                setReaderOrientation(direction, app: app)
                revealShelf(app)
            }
            assertShelfGeometry(app)
            for _ in 0..<3 where visibleFrame(of: card, in: app).width < card.frame.width - 2 {
                let start = shelf.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.3))
                start.press(forDuration: 0, thenDragTo: shelf.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.3)))
            }
            XCTAssertEqual(visibleFrame(of: card, in: app).width, card.frame.width, accuracy: 2)
            hasLabel("Through p. 4", card)
            assertOnScreen(card.staticTexts["Through p. 4"], in: app, "PDF caption, \(name)")
            capture("PDF page shelf, \(name)")
            if direction.isLandscape { break }
            for _ in 0..<3 where app.buttons["featuredBook"].frame.minX < 23 {
                let start = shelf.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.3))
                start.press(forDuration: 0, thenDragTo: shelf.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.3)))
            }
        }
        openAbout(app, card: card)
        let date = element("aboutPortionDate", in: app)
        reveal(date, in: app)
        hasLabel("20 Dec · Ahead", date)
        let today = element("aboutPortionToday", in: app)
        reveal(today, in: app)
        hasLabel("Through p. 4", today)
        capture("PDF date plan, landscape")
    }

    @MainActor func testShelfGeometryWithoutAPortionInLandscape() {
        let app = launch("plan=none")
        setReaderOrientation(.landscapeLeft, app: app)
        assertShelfGeometry(app)
        let shelf = app.scrollViews["continueReadingShelf"]
        let top = app.navigationBars.firstMatch.frame.maxY
        let bottom = app.tabBars.firstMatch.frame.minY
        let evidence = XCTAttachment(string: "Shelf height: \(shelf.frame.height)\nViewport between bars: \(bottom - top)\n"
            + "Toolbar bottom: \(top) · Tab bar top: \(bottom)\nShelf frame: \(shelf.frame)")
        evidence.name = "Landscape viewport without a plan"
        evidence.lifetime = .keepAlways
        add(evidence)
    }

    @MainActor func testPassedStopAtLargestTextWithPaceHidden() {
        let app = launch("\(plan)|stop=@0.54|passed=-20", largest: true, showPace: false)
        revealShelf(app)
        hasLabel("Past today's stop", app.buttons["featuredBook"])
        assertShelfGeometry(app)
        assertOnScreen(app.buttons["featuredBook"].staticTexts["Past today's stop"], in: app, "Passed caption at largest text")
        capture("Passed shelf, largest text, Night")
        openAbout(app)
        let date = element("aboutPortionDate", in: app)
        hasLabel("20 Dec", date)
        XCTAssertFalse(date.label.contains("On track"))
        let today = element("aboutPortionToday", in: app)
        reveal(today, in: app)
        hasLabel("Past today's stop", today)
        assertOnScreen(today, in: app, "Today's row at largest text")
        capture("Date plan, largest text, Night")
    }

    @MainActor func testDateChangeDropsSavedStopAndEndPlanRemovesCaption() {
        let app = launch("\(plan)|stop=@0.54")
        hasLabel("To 54%", app.buttons["featuredBook"])
        openAbout(app)
        let change = app.buttons["aboutPortionChangeDate"]
        reveal(change, in: app)
        tapVisibleCentre(of: change, in: app)
        XCTAssertTrue(app.navigationBars["Change date"].waitForExistence(timeout: 5))
        let day = app.pickerWheels.matching(NSPredicate(format: "value == %@", "20")).firstMatch
        XCTAssertTrue(day.waitForExistence(timeout: 5))
        day.adjust(toPickerWheelValue: "22")
        capture("Change date editor")
        app.buttons["aboutPortionSaveDate"].tap()
        XCTAssertTrue(app.navigationBars["Change date"].waitForNonExistence(timeout: 5))
        hasLabel("22 Dec", element("aboutPortionDate", in: app))
        hasLabel("Worked out when you open the book", element("aboutPortionToday", in: app))
        hasLabel("5 days", element("aboutPortionLeft", in: app))
        app.buttons["closeBookAbout"].tap()
        hasLabel("Finish by 22 Dec", app.buttons["featuredBook"])
        capture("Finish date shelf after changing date")

        openAbout(app)
        endPlan(app)
        app.buttons["closeBookAbout"].tap()
        XCTAssertFalse(app.buttons["featuredBook"].label.contains("Finish by"))
        XCTAssertTrue(app.buttons["featuredBook"].label.contains("42% read"))
    }

    @MainActor private func endPlan(_ app: XCUIApplication) {
        let end = app.buttons["aboutPortionEndPlan"]
        reveal(end, in: app)
        tapVisibleCentre(of: end, in: app)
        let alert = app.alerts["End plan?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["End plan"].tap()
        XCTAssertTrue(element("aboutPortionDate", in: app).waitForNonExistence(timeout: 5))
    }

    @MainActor func testStaleStopAndMinutesStayOutOfLibrary() {
        for fixture in ["\(plan)|day=-1", "\(plan)|day=1", "\(plan)|today=justForToday|amount=minutes:10|passed=-20", "plan=minutes:10"] {
            let app = launch(fixture + "|stop=@0.54")
            let featured = app.buttons["featuredBook"]
            XCTAssertFalse(featured.label.contains("54%"))
            XCTAssertFalse(featured.label.contains("Past today's stop"))
            if fixture.hasPrefix("plan=minutes") {
                XCTAssertFalse(featured.label.contains("Finish by"))
                openAbout(app)
                XCTAssertFalse(element("aboutPortionDate", in: app).exists)
            } else {
                hasLabel("Finish by 20 Dec", featured)
            }
            app.terminate()
        }
    }

    @MainActor func testCloudOnlyOffersDateEndPlanAndDownload() {
        let fixture = "book=\(cloudBook)|\(plan)|stop=@0.54"
        let app = launch(fixture, cloud: true)
        let featured = app.buttons["featuredBook"]
        hasLabel("Finish by 20 Dec", featured)
        XCTAssertFalse(featured.label.contains("To 54%"))
        openAbout(app)
        hasLabel("20 Dec", element("aboutPortionDate", in: app))
        XCTAssertFalse(element("aboutPortionToday", in: app).exists)
        XCTAssertFalse(element("aboutPortionLeft", in: app).exists)
        XCTAssertFalse(app.buttons["aboutPortionChangeDate"].exists)
        XCTAssertTrue(app.buttons["aboutPortionDownload"].exists)
        capture("iCloud-only date plan")
        let description = app.staticTexts["aboutDescriptionMissing"]
        XCTAssertTrue(description.label.contains("not on this device yet"))
        for _ in 0..<4 where !description.isHittable { app.scrollViews["bookAbout"].swipeDown() }
        capture("About a book in iCloud Drive")

        endPlan(app)
        app.terminate()

        let downloadApp = launch(fixture, cloud: true)
        openAbout(downloadApp)
        let download = downloadApp.buttons["aboutPortionDownload"]
        reveal(download, in: downloadApp)
        tapVisibleCentre(of: download, in: downloadApp)
        let web = downloadApp.webViews["bookWebView"]
        XCTAssertTrue(web.staticTexts.firstMatch.waitForExistence(timeout: 15), "Download renders the book in the reader")
        capture("Reader opened from iCloud-only plan")
        let close = downloadApp.buttons["closeBook"]
        for y in [0.5, 0.4] where !close.waitForExistence(timeout: 2) {
            web.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: y)).tap()
        }
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.tap()
        XCTAssertTrue(downloadApp.buttons["featuredBook"].waitForExistence(timeout: 5))
        openAbout(downloadApp)
        hasLabel("Syncs with your Leaf folder in iCloud Drive", element("aboutPortionSync", in: downloadApp))
        capture("Downloaded date plan with sync status")
    }
}
