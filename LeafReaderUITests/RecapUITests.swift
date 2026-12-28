import XCTest

/// “Recap the last scene”: the offer when a book reopens after days away, the request from
/// Ask Leaf, and the finished recap with the book text under each point.
final class RecapUITests: XCTestCase {
    private static let noStop = "Leaf has no reliable reading stop for this book yet. Read on a page or two and Recap will know where you stopped."
    private static let unsourced = "Leaf couldn’t tie the recap to the pages it read, so it isn’t shown."

    @MainActor private func launchApp(textSize: String? = nil, mock: Bool = true) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        if let textSize { app.launchArguments += ["-UIPreferredContentSizeCategoryName", textSize] }
        app.launchEnvironment["LEAF_UI_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["LEAF_UI_ZLIB_MOCK"] = "1"
        app.launchEnvironment["LEAF_UI_CHAT_MOCK"] = mock ? "1" : "0"
        app.launchEnvironment["LEAF_UI_SCENE_GEOMETRY_FIXTURE"] = "1"
        app.launch()
        setReaderOrientation(.portrait, app: app)
        addTeardownBlock { @MainActor in
            if app.state == .runningForeground { self.setReaderOrientation(.portrait, app: app) }
            app.terminate()
        }
        return app
    }
    /// Comes back to the app four days later, with the scripted provider set as asked.
    @MainActor private func returnDaysLater(_ app: XCUIApplication, slow: Bool = false, unsourcedFirst: Bool = false) {
        app.terminate()
        app.launchEnvironment["LEAF_UI_RECAP_CLOCK"] = "\(4 * 24 * 60 * 60)"
        app.launchEnvironment["LEAF_UI_CHAT_SLOW"] = slow ? "1" : "0"
        app.launchEnvironment["LEAF_UI_RECAP_UNSOURCED_FIRST"] = unsourcedFirst ? "1" : "0"
        app.launch()
        setReaderOrientation(.portrait, app: app)
        XCTAssertTrue(app.buttons["featuredBook"].waitForExistence(timeout: 10))
        app.buttons["featuredBook"].tap(); waitForBook(app)
    }
    @MainActor private func readingSurface(_ app: XCUIApplication) -> XCUIElement {
        let web = app.webViews["bookWebView"]
        if web.waitForExistence(timeout: 2) { return web }
        return app.descendants(matching: .any)["bookPDFView"].firstMatch
    }
    @MainActor private func waitForBook(_ app: XCUIApplication) {
        let surface = readingSurface(app)
        XCTAssertTrue(surface.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Opening your book…"].waitForNonExistence(timeout: 60))
        XCTAssertFalse(app.otherElements["readerError"].exists)
        if surface.elementType == .webView { XCTAssertTrue(surface.staticTexts.firstMatch.waitForExistence(timeout: 10)) }
    }
    @MainActor private func showReaderControls(_ app: XCUIApplication) {
        if !app.buttons["closeBook"].exists {
            let surface = readingSurface(app)
            surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            if !app.buttons["closeBook"].waitForExistence(timeout: 2) { surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap() }
        }
        XCTAssertTrue(app.buttons["closeBook"].waitForExistence(timeout: 5))
        let appearance = app.buttons["Appearance"]
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in appearance.exists && appearance.isHittable }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed)
    }
    /// Opens the sample book in the given flow (nil: as it opens, in Pages).
    @MainActor private func openBook(_ app: XCUIApplication, flow: String?) {
        XCTAssertTrue(app.buttons["featuredBook"].waitForExistence(timeout: 10))
        app.buttons["featuredBook"].tap(); waitForBook(app)
        guard let flow else { return }
        showReaderControls(app)
        app.buttons["Appearance"].tap()
        XCTAssertTrue(app.segmentedControls["appearanceTabs"].waitForExistence(timeout: 10))
        app.segmentedControls["appearanceTabs"].buttons["Layout"].tap()
        app.segmentedControls["readingFlow"].buttons[flow].tap()
        app.navigationBars["Appearance"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)))
        XCTAssertTrue(app.segmentedControls["appearanceTabs"].waitForNonExistence(timeout: 5))
        waitForBook(app)
    }
    /// How far into the book the reader is, as the progress bar says it; shows the controls.
    @MainActor private func progress(_ app: XCUIApplication) -> String {
        showReaderControls(app)
        return app.sliders["readingProgress"].value as? String ?? "?"
    }
    /// Reads on with the Next page control, as far as `count` pages or screens.
    @MainActor private func readOn(_ count: Int, _ app: XCUIApplication) {
        for _ in 0..<count {
            let before = progress(app)
            app.buttons["nextPage"].tap()
            let slider = app.sliders["readingProgress"]
            let moved = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in !slider.exists || (slider.value as? String) != before }, object: nil)
            _ = XCTWaiter.wait(for: [moved], timeout: 5)
        }
    }
    @MainActor private func closeBook(_ app: XCUIApplication) {
        showReaderControls(app)
        app.buttons["closeBook"].tap()
        XCTAssertTrue(app.buttons["featuredBook"].waitForExistence(timeout: 10))
    }
    @MainActor private func openChat(_ app: XCUIApplication) -> XCUIElement {
        XCTAssertTrue(app.buttons["openReaderChat"].waitForExistence(timeout: 10))
        app.buttons["openReaderChat"].tap()
        let input = app.textFields["readerChatInput"].exists ? app.textFields["readerChatInput"] : app.textViews["readerChatInput"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        return input
    }
    @MainActor private func hideKeyboard(_ app: XCUIApplication) {
        if app.buttons["Hide keyboard"].waitForExistence(timeout: 2) { app.buttons["Hide keyboard"].tap() }
        _ = app.keyboards.firstMatch.waitForNonExistence(timeout: 3)
    }
    @MainActor private func history(_ app: XCUIApplication) -> XCUIElement { app.scrollViews["chatMessageHistory"] }
    /// Brings an element of the history into the part of it a reader can see, by sliding the history.
    @MainActor private func reveal(_ element: XCUIElement, in app: XCUIApplication, far: Bool = false) {
        let history = history(app)
        for _ in 0..<(far ? 40 : 8) {
            let frame = element.frame, view = history.frame
            if element.exists, frame.height > 0, frame.midY > view.minY + 12, frame.midY < view.maxY - 12 { return }
            let up = !element.exists || frame.midY >= view.maxY - 12
            let distant = far && element.exists && abs(frame.midY - view.midY) > view.height
            let from = history.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? (distant ? 0.9 : 0.75) : (distant ? 0.1 : 0.25)))
            let to = history.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? (distant ? 0.1 : 0.3) : (distant ? 0.9 : 0.7)))
            from.press(forDuration: 0.02, thenDragTo: to, withVelocity: distant ? .default : .slow, thenHoldForDuration: 0.2)
        }
        XCTFail("\(element.identifier) did not come into view")
    }
    @MainActor private func tap(_ element: XCUIElement, in app: XCUIApplication, far: Bool = false) {
        reveal(element, in: app, far: far)
        // Geometry, not XCUITest's own hit point: iOS 27.2 reports controls inside the frosted panel as unhittable.
        let frame = element.frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY)).tap()
    }
    /// The short reading height of the panel holds little history; enlarge it as a reader would.
    @MainActor private func enlargeChat(_ app: XCUIApplication, by distance: CGFloat) {
        let edge = app.descendants(matching: .any)["readerChatDragHandle"].firstMatch
        let start = edge.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.01, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -distance)), withVelocity: .slow, thenHoldForDuration: 0.1)
        XCTAssertTrue(app.buttons["closeReaderChat"].exists, "Resizing must never dismiss chat")
    }
    @MainActor private func point(_ index: Int, _ app: XCUIApplication) -> XCUIElement { app.staticTexts["chatRecapPoint-\(index)"] }
    @MainActor private func recaps(_ app: XCUIApplication) -> Int { app.staticTexts.matching(identifier: "chatRecapCoverage").count }

    // MARK: Back after days away: the offer, one tap, the recap and its excerpts.

    @MainActor func testOfferedRecapShowsCheckedPointsWithTheirExcerptsInPages() throws { try verifyOfferedRecap(flow: "Pages") }
    @MainActor func testOfferedRecapShowsCheckedPointsWithTheirExcerptsInScrollLandscape() throws { try verifyOfferedRecap(flow: "Scroll") }

    @MainActor func testScrollNextPageSavesTheChapterOnScreen() {
        continueAfterFailure = false
        let app = launchApp()
        openBook(app, flow: "Scroll")
        let destination = "A practice of looking"
        let surface = readingSurface(app)
        let heading = surface.staticTexts[destination].firstMatch
        let previousText = surface.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH %@", "A familiar street")
        )
        let chapter = app.staticTexts["readerChapterTitle"]

        func startsInDestination() -> Bool {
            let viewport = surface.frame.intersection(app.frame)
            guard heading.exists, viewport.height > 0 else { return false }
            let top = CGRect(x: viewport.minX, y: viewport.minY, width: viewport.width, height: viewport.height / 3)
            return heading.frame.intersects(top) && !previousText.allElementsBoundByIndex.contains {
                $0.frame.intersects(viewport)
            }
        }

        // The number of screen steps to this boundary depends on the phone's viewport.
        for _ in 0..<12 {
            readOn(1, app)
            showReaderControls(app)
            if startsInDestination() { break }
        }
        XCTAssertTrue(startsInDestination(), "The new chapter should be at the top of the rendered book")
        capture("Scroll after stepping into the next chapter")
        XCTAssertEqual(chapter.label, destination, "The reported chapter must agree with the text already on screen")
        closeBook(app)
        app.buttons["featuredBook"].tap()
        waitForBook(app)
        showReaderControls(app)
        XCTAssertEqual(chapter.label, destination)
        let reopenedSurface = readingSurface(app)
        let viewport = reopenedSurface.frame.intersection(app.frame)
        let openingText = reopenedSurface.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Choose one thing and stay with it.")
        )
        XCTAssertTrue(openingText.allElementsBoundByIndex.contains { $0.frame.intersects(viewport) },
                      "Reopening must restore the passage that was visible after the step")
        capture("Scroll reopens the visible chapter")
    }

    @MainActor private func verifyOfferedRecap(flow: String) throws {
        continueAfterFailure = false
        let app = launchApp()
        openBook(app, flow: flow)
        let offer = app.buttons["recapLastScene"]
        XCTAssertFalse(offer.exists, "A book opened for the first time has nothing to recap")
        // Stop inside the chapter so the preceding text supplies an excerpt from it.
        // On a tall Scroll viewport, the fourth step lands at the chapter heading.
        readOn(flow == "Scroll" ? 5 : 4, app)
        let stoppedAt = progress(app), chapter = app.staticTexts["readerChapterTitle"].label
        XCTAssertFalse(offer.exists, "No offer while reading")
        closeBook(app)

        returnDaysLater(app, slow: true)
        XCTAssertTrue(offer.waitForExistence(timeout: 10), "Back at the reading stop after four days")
        XCTAssertTrue(offer.label.hasPrefix("Recap the last scene, up to \(chapter) · "), offer.label)
        XCTAssertTrue(app.buttons["dismissRecapOffer"].exists)
        XCTAssertFalse(app.buttons["closeReaderChat"].exists, "The offer sends nothing and opens nothing by itself")
        XCTAssertEqual(progress(app), stoppedAt, "The book reopens where reading stopped")
        capture(flow + " recap offer with the reader controls")
        try captureReaderFrames("\(flow) portrait recap with controls up", app: app)
        readingSurface(app).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap()
        XCTAssertTrue(app.buttons["closeBook"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(offer.exists, "The offer stays when the controls hide")
        let bookFrame = readingSurface(app).frame
        capture(flow + " recap offer")
        try captureReaderFrames("\(flow) portrait recap with controls down", app: app)
        if flow == "Scroll" {
            setReaderOrientation(.landscapeLeft, app: app)
            XCTAssertTrue(offer.waitForExistence(timeout: 5))
            capture("Scroll Recap offer in landscape with controls down")
            try captureReaderFrames("Scroll landscape recap with controls down", app: app)
            showReaderControls(app)
            capture("Scroll Recap offer in landscape with controls up")
            try captureReaderFrames("Scroll landscape recap with controls up", app: app)
            setReaderOrientation(.portrait, app: app)
            readingSurface(app).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap()
            XCTAssertTrue(app.buttons["closeBook"].waitForNonExistence(timeout: 5))
        }

        // One tap asks for it: the panel opens on the running card with Cancel.
        offer.tap()
        let running = app.descendants(matching: .any)["recapRunning"].firstMatch
        XCTAssertTrue(running.waitForExistence(timeout: 5))
        XCTAssertEqual(running.label, "Reading the last pages…")
        XCTAssertTrue(app.buttons["cancelRecap"].exists)
        XCTAssertTrue(app.staticTexts["recapNote"].label.contains("ending where you stopped (\(chapter) · "), app.staticTexts["recapNote"].label)
        XCTAssertEqual(recaps(app), 0, "Nothing joins the conversation before the recap is complete")
        XCTAssertFalse(offer.exists)
        capture(flow + " reading the last pages")

        let coverage = app.staticTexts["chatRecapCoverage"]
        XCTAssertTrue(coverage.waitForExistence(timeout: 30), app.debugDescription)
        XCTAssertFalse(running.exists)
        XCTAssertTrue(coverage.label.hasPrefix("Recap up to \(chapter) · "), coverage.label)
        // The scripted answer has three points; the one citing a block that was never sent is gone.
        XCTAssertEqual(point(0, app).label, "The stretch Leaf read opens here.")
        XCTAssertEqual(point(1, app).label, "This is where you stopped reading.")
        XCTAssertFalse(point(2, app).exists)
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "not in the pages")).firstMatch.exists)
        XCTAssertFalse(app.buttons["toggleChatPassages"].exists, "A recap shows its excerpts under its points, not in a second list")
        XCTAssertEqual(readingSurface(app).frame, bookFrame, "The book keeps its size")
        reveal(coverage, in: app)
        capture(flow + " recap complete")

        // Each point opens the exact book text it rests on.
        let first = app.buttons["toggleRecapSource-0"], last = app.buttons["toggleRecapSource-1"]
        XCTAssertEqual(first.value as? String, "Collapsed")
        XCTAssertTrue(first.label.hasPrefix("From the book for point 1, "), first.label)
        XCTAssertGreaterThanOrEqual(first.frame.height, 44)
        tap(last, in: app)
        let lastSource = app.staticTexts["chatRecapSource-1"]
        XCTAssertTrue(lastSource.waitForExistence(timeout: 5))
        XCTAssertEqual(last.value as? String, "Expanded")
        XCTAssertTrue(last.label.hasSuffix(chapter), "The last pages before the stop are in the chapter the reader stopped in: \(last.label)")
        XCTAssertGreaterThan(lastSource.label.count, 20)
        tap(first, in: app)
        let firstSource = app.staticTexts["chatRecapSource-0"]
        XCTAssertTrue(firstSource.waitForExistence(timeout: 5))
        XCTAssertNotEqual(firstSource.label, lastSource.label)
        reveal(firstSource, in: app)
        capture(flow + " recap excerpts open")

        tap(first, in: app)
        XCTAssertTrue(firstSource.waitForNonExistence(timeout: 5))

        // A draft survives closing the panel; the book is on the line it was on, and the offer is spent.
        let input = app.textFields["readerChatInput"].exists ? app.textFields["readerChatInput"] : app.textViews["readerChatInput"]
        input.tap(); input.typeText("Half a thought")
        hideKeyboard(app)
        app.buttons["closeReaderChat"].tap()
        XCTAssertEqual(progress(app), stoppedAt, "Asking for a recap must not move the book")
        XCTAssertFalse(offer.exists)

        // Reopened from an earlier place, the recap waits behind its coverage label.
        app.sliders["readingProgress"].adjust(toNormalizedSliderPosition: 0)
        XCTAssertTrue(app.buttons["returnToReading"].waitForExistence(timeout: 5))
        let reopened = openChat(app)
        XCTAssertEqual(reopened.value as? String, "Half a thought")
        hideKeyboard(app)
        let show = app.buttons["revealChatRecap"]
        XCTAssertTrue(show.waitForExistence(timeout: 10), "At an earlier place the recap's points are closed")
        XCTAssertTrue(coverage.exists)
        XCTAssertFalse(point(0, app).exists)
        XCTAssertEqual(app.staticTexts["chatRecapAhead"].label, "This recap goes further into the book than the page you are on.")
        reveal(show, in: app)
        capture(flow + " recap closed at an earlier place")
        tap(show, in: app)
        XCTAssertTrue(point(0, app).waitForExistence(timeout: 5))
        XCTAssertEqual(point(1, app).label, "This is where you stopped reading.")
        XCTAssertEqual(recaps(app), 1)

        if flow == "Scroll" {
            // Check rotation separately from the progress comparison, because reflow changes
            // which line starts the viewport and can round the progress to another percent.
            tap(first, in: app)
            XCTAssertTrue(firstSource.waitForExistence(timeout: 5))
            setReaderOrientation(.landscapeLeft, app: app)
            XCTAssertTrue(coverage.waitForExistence(timeout: 5))
            enlargeChat(app, by: 200)
            reveal(point(0, app), in: app)
            XCTAssertTrue(firstSource.exists, "Rotation keeps the excerpt open")
            capture("Scroll recap in landscape")
            setReaderOrientation(.portrait, app: app)
        }
    }

    // MARK: The offer dismissed; asked for from Ask Leaf; cancelled, failed and tried again.

    @MainActor func testManualRecapCanBeCancelledFailsInItsOwnWordsRetriesOnceAndStopsWhenThePlaceChanges() {
        continueAfterFailure = false
        let app = launchApp()
        openBook(app, flow: nil)
        readOn(4, app)
        let stoppedAt = progress(app)
        closeBook(app)

        returnDaysLater(app, slow: true, unsourcedFirst: true)
        let offer = app.buttons["recapLastScene"]
        XCTAssertTrue(offer.waitForExistence(timeout: 10))
        app.buttons["dismissRecapOffer"].tap()
        XCTAssertTrue(offer.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.buttons["closeReaderChat"].exists, "Dismissing the offer sends nothing")

        // An empty conversation offers the same action; a draft in progress is left alone.
        let input = openChat(app)
        input.tap(); input.typeText("Half a thought")
        hideKeyboard(app)
        let ask = app.buttons["recapFromEmptyChat"]
        XCTAssertTrue(ask.waitForExistence(timeout: 5))
        capture("Empty Ask Leaf with the recap action")
        tap(ask, in: app)
        let running = app.descendants(matching: .any)["recapRunning"].firstMatch, card = app.otherElements["chatRecapCard"]
        XCTAssertTrue(running.waitForExistence(timeout: 5))
        tap(app.buttons["cancelRecap"], in: app)
        XCTAssertTrue(running.waitForNonExistence(timeout: 5))
        XCTAssertFalse(card.exists, "A cancelled recap leaves nothing behind")
        XCTAssertEqual(input.value as? String, "Half a thought")
        XCTAssertTrue(ask.waitForExistence(timeout: 5), "The conversation is still empty")

        // From the chat's menu. The first scripted answer cites nothing that was sent.
        app.buttons["chatOptions"].tap()
        XCTAssertTrue(app.buttons["recapFromChatOptions"].waitForExistence(timeout: 5))
        capture("Chat options with Recap the last scene")
        app.buttons["recapFromChatOptions"].tap()
        XCTAssertTrue(running.waitForExistence(timeout: 5))
        let message = app.staticTexts["recapMessage"]
        XCTAssertTrue(message.waitForExistence(timeout: 30))
        XCTAssertEqual(message.label, Self.unsourced)
        XCTAssertEqual(app.staticTexts["recapNote"].label, "Trying again sends the same pages, nothing more.")
        XCTAssertTrue(app.buttons["retryRecap"].exists); XCTAssertTrue(app.buttons["recapKeepReading"].exists)
        XCTAssertEqual(recaps(app), 0, "An answer that cannot be tied to the text is never shown")
        XCTAssertFalse(app.staticTexts["readerChatError"].exists, "The failure is not an ordinary chat error")
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "no page behind it")).firstMatch.exists)
        capture("Recap failed: not tied to the pages")

        tap(app.buttons["retryRecap"], in: app)
        XCTAssertTrue(running.waitForExistence(timeout: 5))
        let coverage = app.staticTexts["chatRecapCoverage"]
        XCTAssertTrue(coverage.waitForExistence(timeout: 30))
        XCTAssertFalse(card.exists)
        XCTAssertEqual(recaps(app), 1, "One completed recap, however many tries it took")
        XCTAssertEqual(point(0, app).label, "The stretch Leaf read opens here.")
        XCTAssertEqual(input.value as? String, "Half a thought")

        // Turning the page while a recap is being written abandons it: its stop is no longer the reader's.
        app.buttons["chatOptions"].tap()
        XCTAssertTrue(app.buttons["recapFromChatOptions"].waitForExistence(timeout: 5))
        app.buttons["recapFromChatOptions"].tap()
        XCTAssertTrue(running.waitForExistence(timeout: 5))
        let surface = readingSurface(app)
        surface.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.2))
            .press(forDuration: 0.05, thenDragTo: surface.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.2)), withVelocity: .fast, thenHoldForDuration: 0.05)
        XCTAssertTrue(running.waitForNonExistence(timeout: 8), "The recap should stop when the page turns")
        XCTAssertTrue(app.staticTexts["Recap stopped because your reading place changed."].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["closeReaderChat"].exists, "Ask Leaf stays open")
        capture("Recap stopped by a page turn")
        // Longer than the scripted answer takes: nothing arrives late.
        XCTAssertFalse(app.staticTexts.matching(identifier: "chatRecapCoverage").element(boundBy: 1).waitForExistence(timeout: 10))
        XCTAssertEqual(recaps(app), 1)
        app.buttons["closeReaderChat"].tap()
        XCTAssertNotEqual(progress(app), stoppedAt, "The page did turn")
    }

    /// A fresh Leaf, nothing connected: Recap says so and leads to ChatGPT's sign-in.
    @MainActor func testTheFirstRecapLeadsToChatGPT() {
        continueAfterFailure = false
        let app = launchApp(mock: false)
        openBook(app, flow: nil); readOn(2, app); closeBook(app)
        returnDaysLater(app)
        XCTAssertFalse(app.buttons["recapLastScene"].waitForExistence(timeout: 3), "No offer that cannot be kept")
        _ = openChat(app)
        hideKeyboard(app)
        let ask = app.buttons["recapFromEmptyChat"]
        XCTAssertTrue(ask.waitForExistence(timeout: 5))
        tap(ask, in: app)
        let message = app.staticTexts["recapMessage"]
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        XCTAssertEqual(message.label, Self.connectChatGPT)
        reveal(app.buttons["recapSettings"], in: app)
        capture("First recap")
        tap(app.buttons["recapSettings"], in: app)
        assertChatGPTSignInShows(app, "First recap, AI settings")
    }

    // MARK: No reading stop yet, and a book Recap does not cover.

    @MainActor func testWithoutAReadingStopTheManualActionExplainsAndAPDFOffersNone() {
        continueAfterFailure = false
        let app = launchApp()
        openBook(app, flow: nil)
        _ = openChat(app)
        hideKeyboard(app)
        let ask = app.buttons["recapFromEmptyChat"]
        XCTAssertTrue(ask.waitForExistence(timeout: 5))
        tap(ask, in: app)
        let message = app.staticTexts["recapMessage"]
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        XCTAssertEqual(message.label, Self.noStop)
        XCTAssertFalse(app.buttons["recapSettings"].exists, "Nothing in AI settings would help")
        XCTAssertFalse(app.buttons["retryRecap"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["recapRunning"].firstMatch.exists, "Nothing was sent")
        reveal(message, in: app)
        capture("Recap without a reading stop")
        tap(app.buttons["recapKeepReading"], in: app)
        XCTAssertTrue(app.buttons["closeReaderChat"].waitForNonExistence(timeout: 5), "Keep reading closes the panel")
        XCTAssertTrue(app.buttons["openReaderChat"].waitForExistence(timeout: 5))
        closeBook(app)

        // A PDF: no offer, and Ask Leaf has no recap action.
        let search = app.textFields["librarySearch"]
        XCTAssertTrue(search.waitForExistence(timeout: 10)); search.tap(); search.typeText("Coast")
        app.buttons["book-Notes from the Coast"].tap()
        waitForBook(app)
        _ = openChat(app)
        hideKeyboard(app)
        XCTAssertTrue(app.buttons["chatOptions"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["recapFromEmptyChat"].exists)
        app.buttons["chatOptions"].tap()
        XCTAssertTrue(app.buttons["requestClearConversation"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["recapFromChatOptions"].exists)
        capture("PDF chat options without Recap")
    }

    // MARK: Every recap screen at the largest text size.

    @MainActor func testRecapScreensAtTheLargestTextSize() throws {
        continueAfterFailure = false
        let app = launchApp(textSize: "UICTContentSizeCategoryAccessibilityXXXL")
        openBook(app, flow: nil)
        readOn(4, app)
        closeBook(app)
        returnDaysLater(app, slow: true, unsourcedFirst: true)

        let offer = app.buttons["recapLastScene"], launcher = app.buttons["openReaderChat"]
        XCTAssertTrue(offer.waitForExistence(timeout: 10))
        XCTAssertGreaterThanOrEqual(offer.frame.minX, app.frame.minX); XCTAssertLessThanOrEqual(app.buttons["dismissRecapOffer"].frame.maxX, app.frame.maxX)
        XCTAssertGreaterThanOrEqual(offer.frame.height, 44); XCTAssertGreaterThanOrEqual(app.buttons["dismissRecapOffer"].frame.height, 44)
        XCTAssertFalse(offer.frame.union(app.buttons["dismissRecapOffer"].frame).intersects(launcher.frame), "The offer must not sit under the Ask Leaf button")
        capture("Largest text: recap offer")
        try captureReaderFrames("Largest text recap with controls down", app: app)
        showReaderControls(app)
        capture("Largest text recap offer with reader controls")
        try captureReaderFrames("Largest text recap with controls up", app: app)

        offer.tap()
        let running = app.descendants(matching: .any)["recapRunning"].firstMatch, panel = app.otherElements["readerChatPanel"]
        XCTAssertTrue(running.waitForExistence(timeout: 5))
        enlargeChat(app, by: 380)
        let cancel = app.buttons["cancelRecap"]
        if cancel.exists {
            XCTAssertGreaterThanOrEqual(cancel.frame.height, 44)
            XCTAssertGreaterThanOrEqual(cancel.frame.minY, app.staticTexts["recapNote"].frame.maxY - 1, "Cancel sits below the note, not over it")
            capture("Largest text: reading the last pages")
        }
        // The first scripted answer fails: the card with two actions.
        let message = app.staticTexts["recapMessage"], retry = app.buttons["retryRecap"], keep = app.buttons["recapKeepReading"]
        XCTAssertTrue(message.waitForExistence(timeout: 30))
        reveal(retry, in: app, far: true)
        for element in [message, app.staticTexts["recapNote"], retry, keep] {
            XCTAssertGreaterThanOrEqual(element.frame.minX, panel.frame.minX - 1, element.identifier)
            XCTAssertLessThanOrEqual(element.frame.maxX, panel.frame.maxX + 1, element.identifier)
        }
        XCTAssertGreaterThanOrEqual(retry.frame.minY, app.staticTexts["recapNote"].frame.maxY - 1)
        XCTAssertFalse(retry.frame.intersects(keep.frame), "The two actions must not overlap")
        capture("Largest text: recap failed")

        tap(retry, in: app, far: true)
        let coverage = app.staticTexts["chatRecapCoverage"]
        XCTAssertTrue(coverage.waitForExistence(timeout: 40))
        reveal(coverage, in: app, far: true)
        capture("Largest text: recap complete")
        let toggle = app.buttons["toggleRecapSource-0"]
        tap(toggle, in: app, far: true)
        let source = app.staticTexts["chatRecapSource-0"]
        XCTAssertTrue(source.waitForExistence(timeout: 5))
        for element in [coverage, point(0, app), toggle, source, point(1, app)] {
            XCTAssertGreaterThanOrEqual(element.frame.minX, panel.frame.minX - 1, element.identifier)
            XCTAssertLessThanOrEqual(element.frame.maxX, panel.frame.maxX + 1, element.identifier)
        }
        // Stacked, never drawn over one another.
        XCTAssertGreaterThanOrEqual(toggle.frame.height, 44)
        XCTAssertGreaterThanOrEqual(point(0, app).frame.minY, coverage.frame.maxY - 1)
        XCTAssertGreaterThanOrEqual(toggle.frame.minY, point(0, app).frame.maxY - 1)
        XCTAssertGreaterThanOrEqual(source.frame.minY, toggle.frame.maxY - 1)
        XCTAssertGreaterThanOrEqual(point(1, app).frame.minY, source.frame.maxY - 1)
        reveal(toggle, in: app, far: true)
        capture("Largest text: recap excerpt open")
    }
}
