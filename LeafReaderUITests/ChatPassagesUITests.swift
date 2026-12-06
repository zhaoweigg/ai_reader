import XCTest

/// “Passages Leaf read”: the row under a completed reply that opens the book text sent for it.
final class ChatPassagesUITests: XCTestCase {
    @MainActor private func launchApp(savedPassages: Bool = false, textSize: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        if let textSize { app.launchArguments += ["-UIPreferredContentSizeCategoryName", textSize] }
        app.launchEnvironment["LEAF_UI_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["LEAF_UI_ZLIB_MOCK"] = "1"
        app.launchEnvironment["LEAF_UI_CHAT_MOCK"] = "1"
        app.launchEnvironment["LEAF_UI_CHAT_AGENT"] = "1"
        app.launchEnvironment["LEAF_UI_CHAT_PASSAGES"] = savedPassages ? "1" : "0"
        app.launchEnvironment["LEAF_UI_SCENE_GEOMETRY_FIXTURE"] = "1"
        app.launch()
        setReaderOrientation(.portrait, app: app)
        addTeardownBlock { @MainActor in
            if app.state == .runningForeground { self.setReaderOrientation(.portrait, app: app) }
            app.terminate()
        }
        return app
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
    /// Opens the sample book in the given flow (nil: as it opens, in Pages), or the sample PDF.
    @MainActor private func openBook(_ app: XCUIApplication, flow: String?) {
        if flow == "PDF" {
            let search = app.textFields["librarySearch"]
            XCTAssertTrue(search.waitForExistence(timeout: 10)); search.tap(); search.typeText("Coast")
            app.buttons["book-Notes from the Coast"].tap()
            waitForBook(app); showReaderControls(app)
            app.buttons["nextPage"].tap()
            return
        }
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
    /// The first words of the book the reader has on screen: where they are in it.
    @MainActor private func readingPlace(_ app: XCUIApplication) -> String {
        let surface = readingSurface(app)
        return surface.elementType == .webView ? surface.staticTexts.firstMatch.label : "\(surface.frame)"
    }
    @MainActor private func history(_ app: XCUIApplication) -> XCUIElement { app.scrollViews["chatMessageHistory"] }
    /// Brings an element of the history into the part of it a reader can see, by sliding the history.
    /// At the largest text sizes a list is many screens long: `far` lets the slides cover that distance.
    @MainActor private func reveal(_ element: XCUIElement, in app: XCUIApplication, far: Bool = false) {
        let history = history(app)
        for _ in 0..<(far ? 40 : 8) {
            let frame = element.frame, view = history.frame
            if element.exists, frame.height > 0, frame.midY > view.minY + 12, frame.midY < view.maxY - 12 { return }
            let up = !element.exists || frame.midY >= view.maxY - 12
            // More than a screen away: cover most of a screen at a time, without a fling that could pass it.
            let distant = far && element.exists && abs(frame.midY - view.midY) > view.height
            let from = history.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? (distant ? 0.9 : 0.75) : (distant ? 0.1 : 0.25)))
            let to = history.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? (distant ? 0.1 : 0.3) : (distant ? 0.9 : 0.7)))
            from.press(forDuration: 0.02, thenDragTo: to, withVelocity: distant ? .default : .slow, thenHoldForDuration: 0.2)
        }
        XCTFail("\(element.identifier) did not come into view")
    }
    @MainActor private func tap(_ element: XCUIElement, in app: XCUIApplication) {
        reveal(element, in: app)
        // Geometry, not XCUITest's own hit point: iOS 27.2 reports controls inside the frosted panel as unhittable.
        let frame = element.frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY)).tap()
    }
    /// The row the reader tapped is still in view, and what it opened shows under it.
    @MainActor private func assertOpenedInView(_ toggle: XCUIElement, _ app: XCUIApplication, _ stage: String = "", file: StaticString = #filePath, line: UInt = #line) {
        let view = history(app).frame, row = toggle.frame
        let note = XCTAttachment(string: "history \(view); row \(row); heading \(app.staticTexts["chatPassagesHeading"].frame)")
        note.name = "Opened passages geometry" + (stage.isEmpty ? "" : ", " + stage); note.lifetime = .keepAlways; add(note)
        XCTAssertGreaterThanOrEqual(row.minY, view.minY - 2, "The row stays in view " + stage, file: file, line: line)
        XCTAssertLessThanOrEqual(row.maxY, view.maxY + 2, "The row stays in view " + stage, file: file, line: line)
        XCTAssertLessThan(app.staticTexts["chatPassagesHeading"].frame.minY, view.maxY - 8, "The list shows under its row " + stage, file: file, line: line)
    }
    @MainActor private func passageText(_ index: Int, _ app: XCUIApplication) -> XCUIElement {
        app.staticTexts["chatPassageText-\(index)"]
    }

    // MARK: A reply asked now: what the agent was sent is what the row shows, also after a restart.

    @MainActor func testPassagesOfANewReplyInPages() { verifyNewReply(flow: "Pages") }
    @MainActor func testPassagesOfANewReplyInScrollLandscape() { verifyNewReply(flow: "Scroll") }

    @MainActor private func verifyNewReply(flow: String) {
        continueAfterFailure = false
        let app = launchApp()
        openBook(app, flow: flow)
        let surface = readingSurface(app), bookFrame = surface.frame, place = readingPlace(app)
        var input = openChat(app)
        input.tap(); input.typeText("Remind me then read about attention")
        app.buttons["sendReaderChat"].tap()
        hideKeyboard(app)
        let reply = app.textViews.containing(NSPredicate(format: "label BEGINSWITH %@", "Agent reply: read")).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 30), app.debugDescription)
        let toggle = app.buttons["toggleChatPassages"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), "A completed reply that used book text offers its passages")
        XCTAssertEqual(toggle.value as? String, "Collapsed")
        XCTAssertTrue(toggle.label.hasPrefix("Passages Leaf read, "), toggle.label)
        XCTAssertFalse(app.otherElements["chatPassages"].exists, "The list starts closed")
        capture(flow + " reply with its passages row closed")

        tap(toggle, in: app)
        XCTAssertTrue(passageText(0, app).waitForExistence(timeout: 5))
        XCTAssertEqual(toggle.value as? String, "Expanded")
        assertOpenedInView(toggle, app)
        XCTAssertEqual(readingSurface(app).frame, bookFrame, "The book keeps its size")
        XCTAssertEqual(readingPlace(app), place, "The book keeps its page")
        XCTAssertTrue(app.staticTexts["chatPassagesHeading"].label.hasPrefix("Book passages shared for this reply"), app.staticTexts["chatPassagesHeading"].label)
        // What the model read comes first, then what the search found.
        XCTAssertTrue(app.staticTexts["chatPassageLabel-0"].label.hasSuffix("· Read by Leaf"), app.staticTexts["chatPassageLabel-0"].label)
        XCTAssertTrue(app.staticTexts["chatPassageLabel-1"].label.hasSuffix("· Search result"), app.staticTexts["chatPassageLabel-1"].label)
        let read = passageText(0, app).label, found = passageText(1, app).label
        XCTAssertFalse(read.isEmpty)
        XCTAssertTrue(found.localizedCaseInsensitiveContains("attention"), found)
        capture(flow + " passages open")

        if flow == "Scroll" {
            setReaderOrientation(.landscapeLeft, app: app)
            XCTAssertTrue(toggle.waitForExistence(timeout: 5))
            XCTAssertEqual(toggle.value as? String, "Expanded", "Rotation keeps the list open")
            // The short landscape panel has little room for history; enlarge it as a reader would.
            let edge = app.descendants(matching: .any)["readerChatDragHandle"].firstMatch
            let start = edge.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            start.press(forDuration: 0.01, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -200)), withVelocity: .slow, thenHoldForDuration: 0.1)
            XCTAssertTrue(app.buttons["closeReaderChat"].exists, "Resizing must never dismiss chat")
            reveal(passageText(0, app), in: app)
            XCTAssertEqual(passageText(0, app).label, read)
            capture("Scroll passages open in landscape")
            setReaderOrientation(.portrait, app: app)
        }
        tap(toggle, in: app)
        XCTAssertTrue(passageText(0, app).waitForNonExistence(timeout: 5))
        XCTAssertEqual(toggle.value as? String, "Collapsed")
        XCTAssertEqual(readingPlace(app), place)

        // A draft survives closing the chat, and the reply keeps its passages across a restart.
        input.tap(); input.typeText("Half a thought")
        hideKeyboard(app)
        app.buttons["closeReaderChat"].tap()
        app.terminate(); app.launch()
        setReaderOrientation(.portrait, app: app)
        XCTAssertTrue(app.buttons["featuredBook"].waitForExistence(timeout: 10))
        app.buttons["featuredBook"].tap(); waitForBook(app)
        input = openChat(app)
        XCTAssertEqual(input.value as? String, "Half a thought")
        hideKeyboard(app)
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), "The saved reply still offers its passages")
        XCTAssertEqual(toggle.value as? String, "Collapsed", "It opens closed again")
        tap(toggle, in: app)
        XCTAssertTrue(passageText(0, app).waitForExistence(timeout: 5))
        XCTAssertEqual(passageText(0, app).label, read, "The same text, from the saved reply")
        XCTAssertEqual(passageText(1, app).label, found)
        capture(flow + " passages after a restart")
    }

    /// Replies keep passages for EPUB books first; a PDF reply shows its steps as before.
    @MainActor func testAPDFReplyHasNoPassagesRow() {
        continueAfterFailure = false
        let app = launchApp()
        openBook(app, flow: "PDF")
        let input = openChat(app)
        input.tap(); input.typeText("Remind me about town")
        app.buttons["sendReaderChat"].tap()
        hideKeyboard(app)
        XCTAssertTrue(app.textViews.containing(NSPredicate(format: "label BEGINSWITH %@", "Agent reply: found")).firstMatch.waitForExistence(timeout: 30))
        XCTAssertTrue(app.descendants(matching: .any)["chatReplyTrace"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["toggleChatPassages"].exists)
        capture("PDF reply without a passages row")
    }

    // MARK: A reply saved earlier, with every kind of passage.

    @MainActor func testSavedPassagesListPreviewsShowMoreCountsAndClear() {
        continueAfterFailure = false
        let app = launchApp(savedPassages: true)
        openBook(app, flow: "Pages")
        let place = readingPlace(app)
        let input = openChat(app)
        input.tap(); input.typeText("Half a thought")
        hideKeyboard(app)
        let toggle = app.buttons["toggleChatPassages"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertEqual(toggle.label, "Passages Leaf read, 6 of 9")
        XCTAssertEqual(toggle.value as? String, "Collapsed")
        XCTAssertGreaterThanOrEqual(toggle.frame.height, 44)
        capture("Saved reply with its passages row closed")

        tap(toggle, in: app)
        XCTAssertTrue(passageText(0, app).waitForExistence(timeout: 5))
        assertOpenedInView(toggle, app)
        XCTAssertEqual(readingPlace(app), place)
        XCTAssertEqual(app.staticTexts["chatPassagesHeading"].label, "Book passages shared for this reply, from the book up to your place then (42%).")
        // Three previews; a long passage shows its first 400 characters, marked as cut short.
        XCTAssertEqual(app.staticTexts["chatPassageLabel-0"].label, "Chapter 2: The Lamp Room · Read by Leaf")
        let long = passageText(0, app)
        XCTAssertEqual(long.label.count, 401); XCTAssertTrue(long.label.hasPrefix("Sentence 1 of the lamp room passage.") && long.label.hasSuffix("…"))
        XCTAssertFalse(app.staticTexts["chatPassageShortened-0"].exists, "The note belongs to the end of the saved text")
        XCTAssertEqual(app.staticTexts["chatPassageLabel-1"].label, "Section 5 · Read by Leaf", "A section without a chapter label is named by its number")
        XCTAssertEqual(app.staticTexts["chatPassageShortened-1"].label, "Shortened: the result Leaf sent ended here, so no more of this passage was shared.")
        XCTAssertEqual(app.staticTexts["chatPassageLabel-2"].label, "第三章 归航 · Search result")
        XCTAssertTrue(passageText(2, app).label.hasPrefix("船队在黄昏时分回到港口"))
        XCTAssertFalse(passageText(3, app).exists)
        XCTAssertEqual(app.buttons["showAllChatPassages"].label, "Show 3 more passages")
        XCTAssertEqual(app.staticTexts["chatPassagesCoverage"].label, "Leaf shared 9 passages for this reply and saved these 6.")
        capture("Saved passages open: three previews")

        let more = app.buttons["toggleChatPassage-0"]
        XCTAssertEqual(more.label, "Show more of passage 1")
        tap(more, in: app)
        let shortened = app.staticTexts["chatPassageShortened-0"]
        XCTAssertTrue(shortened.waitForExistence(timeout: 5))
        XCTAssertEqual(long.label.count, 800); XCTAssertFalse(long.label.hasSuffix("…"))
        XCTAssertEqual(shortened.label, "Shortened: Leaf shared more of this passage than is saved here.")
        XCTAssertEqual(more.label, "Show less of passage 1")
        reveal(shortened, in: app)
        capture("Saved passage shown in full with its shortening note")

        tap(app.buttons["showAllChatPassages"], in: app)
        XCTAssertTrue(passageText(5, app).waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["showAllChatPassages"].exists)
        XCTAssertEqual(app.staticTexts["chatPassageLabel-5"].label, "Chapter 6: The Logbook · Search result")
        reveal(passageText(5, app), in: app)
        capture("Saved passages: all six")

        // Landscape keeps the list and the book's place.
        setReaderOrientation(.landscapeLeft, app: app)
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertTrue(passageText(5, app).exists, "Rotation keeps the list open")
        capture("Saved passages in landscape")
        setReaderOrientation(.portrait, app: app)
        XCTAssertEqual(readingPlace(app), place)

        // Closing and reopening the chat keeps the draft; the list is closed again.
        app.buttons["closeReaderChat"].tap()
        let reopened = openChat(app)
        XCTAssertEqual(reopened.value as? String, "Half a thought")
        hideKeyboard(app)
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertEqual(toggle.value as? String, "Collapsed")

        // Clearing the conversation removes the passages with their reply.
        app.buttons["chatOptions"].tap()
        app.buttons["requestClearConversation"].tap()
        app.buttons["confirmClearConversation"].firstMatch.tap()
        XCTAssertTrue(toggle.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.textViews.containing(NSPredicate(format: "label BEGINSWITH %@", "Saved reply")).firstMatch.exists)
        capture("Conversation cleared: no reply, no passages")
    }

    // MARK: The opened row stays in view at every height of the panel.

    @MainActor func testOpenedPassagesRowStaysInViewInPages() { verifyOpenedRowStaysInView(flow: "Pages") }
    @MainActor func testOpenedPassagesRowStaysInViewInScroll() { verifyOpenedRowStaysInView(flow: "Scroll") }

    /// A conversation shorter than the history sits at the bottom of it, with empty room
    /// above. A long list that opened then carried its row up by that room and out of
    /// view: by a few points in the short panel of the widest iPhone, by more in a tall panel.
    @MainActor private func verifyOpenedRowStaysInView(flow: String) {
        continueAfterFailure = false
        let app = launchApp(savedPassages: true)
        openBook(app, flow: flow)
        let place = readingPlace(app)
        _ = openChat(app)
        hideKeyboard(app)
        let toggle = app.buttons["toggleChatPassages"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        func openAndClose(_ stage: String) {
            XCTAssertEqual(toggle.value as? String, "Collapsed", stage)
            tap(toggle, in: app)
            XCTAssertTrue(passageText(0, app).waitForExistence(timeout: 5), stage)
            assertOpenedInView(toggle, app, "in the " + stage)
            // The history keeps that place once its layout has settled.
            Thread.sleep(forTimeInterval: 0.8)
            assertOpenedInView(toggle, app, "in the " + stage + ", settled")
            capture(flow + " passages opened in the " + stage)
            tap(toggle, in: app)
            XCTAssertTrue(passageText(0, app).waitForNonExistence(timeout: 5), stage)
        }
        /// Drags the panel's top edge, as a reader does, and reports how tall the history then is.
        func enlarge(by distance: CGFloat) -> CGFloat {
            let edge = app.descendants(matching: .any)["readerChatDragHandle"].firstMatch
            let start = edge.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            start.press(forDuration: 0.01, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -distance)), withVelocity: .slow, thenHoldForDuration: 0.1)
            XCTAssertTrue(app.buttons["closeReaderChat"].exists, "Resizing must never dismiss chat")
            XCTAssertTrue(toggle.waitForExistence(timeout: 5))
            return history(app).frame.height
        }
        let short = history(app).frame.height
        openAndClose("short panel")
        XCTAssertGreaterThan(enlarge(by: 280), short + 150, "The panel is tall")
        openAndClose("tall panel")

        setReaderOrientation(.landscapeLeft, app: app)
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        // The short landscape panel has no room for a row and its list; enlarge it as a reader would.
        XCTAssertGreaterThan(enlarge(by: 200), 100, "The landscape panel has room for the row and its list")
        openAndClose("landscape panel")
        setReaderOrientation(.portrait, app: app)
        XCTAssertEqual(readingPlace(app), place, "The book keeps its page")
    }

    @MainActor func testSavedPassagesAtTheLargestTextSize() {
        continueAfterFailure = false
        let app = launchApp(savedPassages: true, textSize: "UICTContentSizeCategoryAccessibilityXXXL")
        openBook(app, flow: nil)
        _ = openChat(app)
        hideKeyboard(app)
        // At this size the panel's reading height holds a line or two; enlarge it as a reader would.
        let edge = app.descendants(matching: .any)["readerChatDragHandle"].firstMatch
        let start = edge.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.01, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -380)), withVelocity: .slow, thenHoldForDuration: 0.1)
        XCTAssertTrue(app.buttons["closeReaderChat"].exists, "Resizing must never dismiss chat")
        let toggle = app.buttons["toggleChatPassages"], panel = app.otherElements["readerChatPanel"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        reveal(toggle, in: app)
        XCTAssertGreaterThanOrEqual(toggle.frame.height, 44)
        XCTAssertGreaterThanOrEqual(toggle.frame.minX, panel.frame.minX - 1); XCTAssertLessThanOrEqual(toggle.frame.maxX, panel.frame.maxX + 1)
        capture("Largest text: passages row closed")
        tap(toggle, in: app)
        XCTAssertTrue(passageText(0, app).waitForExistence(timeout: 5))
        for identifier in ["chatPassagesHeading", "chatPassageLabel-0", "chatPassageText-0", "chatPassageLabel-2", "chatPassageText-2", "chatPassagesCoverage"] {
            let frame = app.staticTexts[identifier].frame
            XCTAssertGreaterThanOrEqual(frame.minX, panel.frame.minX - 1, identifier); XCTAssertLessThanOrEqual(frame.maxX, panel.frame.maxX + 1, identifier)
        }
        reveal(app.staticTexts["chatPassagesHeading"], in: app)
        capture("Largest text: passages open")
        reveal(app.buttons["showAllChatPassages"], in: app, far: true)
        let showAll = app.buttons["showAllChatPassages"]
        XCTAssertGreaterThanOrEqual(showAll.frame.height, 44)
        // On an iPhone this wide its title needs two lines at this size, and the button must be laid out
        // that tall: one measured as a single line was drawn over the passage above it.
        if panel.frame.width < 420 {
            XCTAssertGreaterThan(showAll.frame.height, app.buttons["toggleChatPassage-0"].frame.height * 1.5, "The button is as tall as its wrapped title")
        }
        XCTAssertGreaterThanOrEqual(showAll.frame.minY, passageText(2, app).frame.maxY - 1, "The button starts below the passage above it")
        capture("Largest text: more passages and the count")
    }
}
