import XCTest

/// Today's portion, minutes in flowing text (TP-4): the line above the slider, the sheet,
/// the stroke and "Today's stop" at the stop, passing it, and "Another 10 min", in Pages and
/// Scroll. The sample book is The Art of Noticing (four chapters of about 350 words); reading
/// estimates are set to 30 words a minute so ten minutes stay inside a chapter.
final class TodaysPortionUITests: XCTestCase {
    struct Setup {
        var flow = "Pages"
        var theme = "day"
        var fontSize: Double = 19
        var landscape = false
        var verticalMargin: Double?
        var textSize: String?
        var chat = true
        var speech = false
        var fixture: String?
        var pace: Double? = 30
    }

    @MainActor private func launch(_ setup: Setup) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "-reader.scrolling", setup.flow == "Scroll" ? "YES" : "NO", "-reader.theme", setup.theme,
                               "-reader.fontSize", String(setup.fontSize)]
        if let pace = setup.pace { app.launchArguments += ["-reading.pace.latin", String(pace)] }
        if let margin = setup.verticalMargin { app.launchArguments += ["-reader.verticalMargin", String(margin)] }
        if let textSize = setup.textSize { app.launchArguments += ["-UIPreferredContentSizeCategoryName", textSize] }
        app.launchEnvironment["LEAF_UI_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["LEAF_UI_PORTION_PROBE"] = "1"
        app.launchEnvironment["LEAF_UI_SCENE_GEOMETRY_FIXTURE"] = "1"
        if setup.chat { app.launchEnvironment["LEAF_UI_CHAT_MOCK"] = "1" }
        if setup.speech { app.launchEnvironment["LEAF_UI_APPLE_SPEECH"] = "1" }
        if let fixture = setup.fixture { app.launchEnvironment["LEAF_UI_PORTION_FIXTURE"] = fixture }
        app.launch()
        setReaderOrientation(setup.landscape ? .landscapeLeft : .portrait, app: app)
        addTeardownBlock { @MainActor in
            if app.state == .runningForeground { self.setReaderOrientation(.portrait, app: app) }
            app.terminate()
        }
        return app
    }

    // MARK: Helpers

    @MainActor private func surface(_ app: XCUIApplication) -> XCUIElement { app.webViews["bookWebView"] }
    @MainActor private func openBook(_ app: XCUIApplication) {
        XCTAssertTrue(app.buttons["featuredBook"].waitForExistence(timeout: 10))
        app.buttons["featuredBook"].tap()
        XCTAssertTrue(surface(app).waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Opening your book…"].waitForNonExistence(timeout: 60))
        XCTAssertTrue(surface(app).staticTexts.firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(waitProbe(app, timeout: 10) { $0["state"] != nil })
    }
    @MainActor private func closeBook(_ app: XCUIApplication) {
        showControls(app)
        app.buttons["closeBook"].tap()
        XCTAssertTrue(app.buttons["featuredBook"].waitForExistence(timeout: 10))
    }
    @MainActor private func showControls(_ app: XCUIApplication) {
        if !app.buttons["closeBook"].exists {
            surface(app).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            if !app.buttons["closeBook"].waitForExistence(timeout: 2) { surface(app).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap() }
        }
        XCTAssertTrue(app.buttons["closeBook"].waitForExistence(timeout: 5))
        let appearance = app.buttons["Appearance"]
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in appearance.exists && appearance.isHittable }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed)
    }
    @MainActor private func hideControls(_ app: XCUIApplication) {
        guard app.buttons["closeBook"].exists else { return }
        surface(app).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        _ = app.buttons["closeBook"].waitForNonExistence(timeout: 3)
    }
    /// The portion probe's report: state, foot, unmatched, passed, announced, basis, stop, from, section, painted, stroke.
    @MainActor private func probe(_ app: XCUIApplication) -> [String: String] {
        let element = app.otherElements["portionProbe"].exists ? app.otherElements["portionProbe"] : app.descendants(matching: .any)["portionProbe"].firstMatch
        guard element.exists, let value = element.value as? String else { return [:] }
        var result: [String: String] = [:]
        for pair in value.split(separator: ";") {
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            if parts.count == 2 { result[parts[0]] = parts[1] }
        }
        return result
    }
    @MainActor @discardableResult
    private func waitProbe(_ app: XCUIApplication, timeout: TimeInterval = 8, _ condition: @escaping ([String: String]) -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition(probe(app)) { return true }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return condition(probe(app))
    }
    @MainActor private func strokeFrame(_ app: XCUIApplication) -> CGRect? {
        guard let text = probe(app)["stroke"], text != "none" else { return nil }
        let numbers = text.split(separator: ",").compactMap { Double($0) }
        guard numbers.count == 4 else { return nil }
        return CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
    }
    @MainActor private func line(_ app: XCUIApplication) -> XCUIElement { app.buttons["portionLine"] }
    @MainActor private func lineText(_ app: XCUIApplication) -> String {
        showControls(app)
        XCTAssertTrue(line(app).waitForExistence(timeout: 5), "The line above the slider")
        return line(app).label
    }
    @MainActor private func openSheet(_ app: XCUIApplication) {
        showControls(app)
        XCTAssertTrue(line(app).waitForExistence(timeout: 5))
        tapVisibleCentre(of: line(app), in: app)
        XCTAssertTrue(app.buttons["portionMark"].waitForExistence(timeout: 5), "The sheet opens from the line")
    }
    @MainActor private func element(_ id: String, _ app: XCUIApplication) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    @MainActor private func waitForPreview(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let header = app.staticTexts["portionPreviewMinutes"]
        XCTAssertTrue(header.waitForExistence(timeout: 15), "The preview: \(element("portionPreviewError", app).label)", file: file, line: line)
    }
    /// Waits for the preview of `amount` minutes and returns its estimate. The stop goes at a
    /// break inside the amount (a paragraph end in its last tenth, else a sentence end), so the
    /// estimate is the amount or a little under it.
    @MainActor @discardableResult
    private func waitForPreview(_ app: XCUIApplication, about amount: Int, file: StaticString = #filePath, line: UInt = #line) -> Int {
        waitForPreview(app, file: file, line: line)
        let header = app.staticTexts["portionPreviewMinutes"]
        let low = min(amount - 1, Int((Double(amount) * 0.8).rounded(.down)))
        let labels = Set((max(1, low)...amount).map { "About \($0) min" })
        let expected = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in labels.contains(header.label) }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [expected], timeout: 10), .completed, "\(amount) min: the preview says \(header.label)", file: file, line: line)
        return Int(header.label.split(separator: " ").dropFirst().first ?? "") ?? -1
    }
    @MainActor private func markStop(_ app: XCUIApplication, confirm: Bool = false) {
        let mark = app.buttons["portionMark"]
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: mark)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 10), .completed)
        mark.tap()
        if confirm {
            let replace = app.buttons["portionConfirmReplace"]
            XCTAssertTrue(replace.waitForExistence(timeout: 5)); replace.tap()
        }
        XCTAssertTrue(mark.waitForNonExistence(timeout: 5), "Mark my stop closes the sheet")
        XCTAssertTrue(waitProbe(app) { $0["painted"] == "1" && $0["state"] != "none" }, "The stop is painted: \(probe(app))")
    }
    /// Turns pages with the Next control until the probe says so.
    @MainActor private func readUntil(_ app: XCUIApplication, limit: Int = 20, _ what: String, _ condition: @escaping ([String: String]) -> Bool) {
        for _ in 0..<limit {
            if condition(probe(app)) { return }
            showControls(app)
            let before = app.sliders["readingProgress"].value as? String
            app.buttons["nextPage"].tap()
            let slider = app.sliders["readingProgress"]
            _ = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in !slider.exists || slider.value as? String != before }, object: nil)], timeout: 4)
            waitProbe(app, timeout: 1.5, condition)
        }
        XCTAssertTrue(condition(probe(app)), "\(what): \(probe(app))")
    }
    @MainActor private func turnBack(_ app: XCUIApplication) {
        showControls(app)
        app.buttons["Previous page"].tap()
        Thread.sleep(forTimeInterval: 1)
    }
    /// The stroke stands inside the reading surface, beside text in the margin, clear of the given frames.
    @MainActor private func assertStrokeOnScreen(_ app: XCUIApplication, clearOf others: [CGRect] = [], _ context: String,
                                                 file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(waitProbe(app) { $0["stroke"] != "none" && $0["stroke"] != nil }, "\(context): stroke on screen \(probe(app))", file: file, line: line)
        guard let stroke = strokeFrame(app) else { return }
        // Scroll can leave the stop's line part-way under the screen's bottom edge: its middle is on the book.
        let book = surface(app).frame
        XCTAssertTrue(book.insetBy(dx: -1, dy: -1).contains(CGPoint(x: stroke.midX, y: stroke.midY)) && stroke.minX >= book.minX - 1 && stroke.maxX <= book.maxX + 1,
                      "\(context): stroke \(stroke) on the book \(book)", file: file, line: line)
        for other in others where !other.isEmpty {
            XCTAssertFalse(stroke.intersects(other), "\(context): stroke \(stroke) clear of \(other)", file: file, line: line)
        }
    }
    /// The line's row, and every control that floats near it, by frame.
    /// `movedOver` names controls the test itself dragged over the line (the floating Ask Leaf button may float over anything).
    @MainActor private func assertLineClear(_ app: XCUIApplication, _ context: String, movedOver: Set<String> = [],
                                            file: StaticString = #filePath, line: UInt = #line) {
        showControls(app)
        let row = element("portionLineRow", app)
        XCTAssertTrue(row.waitForExistence(timeout: 5), context, file: file, line: line)
        assertOnScreen(row, in: app, overBars: true, "\(context): the line", file: file, line: line)
        let floating: [(String, XCUIElement)] = [("Ask Leaf", app.buttons["openReaderChat"]), ("player", app.otherElements["readerAudioPlayer"]),
                                                 ("way back", app.buttons["returnToReading"]), ("slider", app.sliders["readingProgress"]),
                                                 ("Contents", app.buttons["Contents"]), ("Appearance", app.buttons["Appearance"])]
        for (name, other) in floating where !movedOver.contains(name) && other.exists && !other.frame.isEmpty {
            XCTAssertFalse(row.frame.intersects(other.frame), "\(context): the line \(row.frame) overlaps \(name) \(other.frame)", file: file, line: line)
        }
        try? captureReaderFrames(context, app: app)
    }
    @MainActor private func firstTextTop(_ app: XCUIApplication) -> CGFloat {
        let book = surface(app).frame
        return surface(app).staticTexts.allElementsBoundByIndex.lazy.map(\.frame).first { $0.intersects(book) && $0.height > 0 }?.minY ?? -1
    }

    // MARK: Ten minutes, the stop, past it, another, the next chapter, reopening

    @MainActor func testTenMinutesInPagesNight() { verifyMinutes(Setup(flow: "Pages", theme: "night")) }
    @MainActor func testTenMinutesInScrollDay() { verifyMinutes(Setup(flow: "Scroll", theme: "day")) }

    @MainActor private func verifyMinutes(_ setup: Setup) {
        continueAfterFailure = false
        let app = launch(setup)
        let name = "\(setup.flow) \(setup.theme)"
        openBook(app)
        // The way in: one slim line above the slider; the passage does not move when the controls come up.
        hideControls(app)
        let top = firstTextTop(app)
        XCTAssertEqual(lineText(app), "Today's portion")
        XCTAssertEqual(firstTextTop(app), top, accuracy: 1, "\(name): the controls come up without moving the passage")
        assertLineClear(app, "\(name) way in")
        capture("\(name) 1 the way in")

        // The sheet: ten minutes from where you are. Cancel changes nothing.
        let progress = app.sliders["readingProgress"].value as? String
        openSheet(app)
        let estimate = waitForPreview(app, about: 10)
        XCTAssertTrue(app.buttons["portionMinutes-10"].isSelected)
        XCTAssertTrue(element("portionPreviewFrom", app).label.hasPrefix("From, where you are · "), element("portionPreviewFrom", app).label)
        XCTAssertTrue(element("portionPreviewTo", app).label.hasPrefix("To, about "))
        XCTAssertEqual(app.staticTexts["portionPreviewNote"].label, "Stops at the end of a paragraph. For today only. Keep reading if you like.")
        XCTAssertEqual(app.staticTexts["portionPaceNote"].label, "Based on 30 words a minute")
        XCTAssertTrue(element("portionSyncStatus", app).label.contains("On this iPhone"))
        capture("\(name) 2 the sheet, minutes")
        app.buttons["portionMinutes-5"].tap(); waitForPreview(app, about: 5)
        app.buttons["portionMinutes-10"].tap(); XCTAssertEqual(waitForPreview(app, about: 10), estimate)
        app.buttons["portionCancel"].tap()
        XCTAssertTrue(app.buttons["portionMark"].waitForNonExistence(timeout: 5))
        XCTAssertEqual(probe(app)["painted"], "0", "\(name): Cancel marks nothing")
        XCTAssertEqual(probe(app)["basis"], "none")
        XCTAssertEqual(lineText(app), "Today's portion")
        XCTAssertEqual(app.sliders["readingProgress"].value as? String, progress, "\(name): Cancel leaves the page")

        // Mark my stop: the line counts down to it; the tick on the slider.
        openSheet(app)
        XCTAssertEqual(waitForPreview(app, about: 10), estimate)
        markStop(app)
        XCTAssertEqual(lineText(app), "Today · about \(estimate) min to your stop")
        assertLineClear(app, "\(name) before the stop")
        capture("\(name) 4 the controls before the stop")
        let first = probe(app)

        // Reading to the stop: the stroke, and in Pages "Today's stop" in the foot margin. Announced once.
        readUntil(app, "\(name): the stop shows") { $0["state"] == "showing" }
        hideControls(app)
        assertStrokeOnScreen(app, "\(name) at the stop")
        if setup.flow == "Pages" {
            XCTAssertTrue(element("portionFoot", app).waitForExistence(timeout: 3), "\(name): Today's stop in the foot margin")
            let foot = element("portionFoot", app).frame, book = surface(app).frame
            XCTAssertGreaterThan(foot.midY, book.maxY - 16, "\(name): the words sit in the foot margin, under the text: \(foot) \(book)")
            if let stroke = strokeFrame(app) { XCTAssertFalse(foot.intersects(stroke)) }
        }
        XCTAssertEqual(probe(app)["announced"], "1")
        capture("\(name) 3 the stop in the text")
        showControls(app)
        XCTAssertTrue(line(app).label.hasPrefix("Today · about "), line(app).label)
        XCTAssertFalse(element("portionFoot", app).exists, "The controls carry it while they are up")

        // Past it: the line changes once; "Another 10 min".
        readUntil(app, "\(name): past the stop") { $0["passed"] == "1" }
        XCTAssertEqual(lineText(app), "Past today's stop")
        XCTAssertEqual(app.buttons["portionLineAction"].label, "Another 10 min")
        assertLineClear(app, "\(name) past the stop")
        capture("\(name) 5 past the stop")
        turnBack(app); turnBack(app)
        readUntil(app, "\(name): forward again") { $0["state"] == "past" }
        XCTAssertEqual(lineText(app), "Past today's stop", "Reading back and forward again changes nothing")
        XCTAssertEqual(probe(app)["announced"], "1", "Announced once per portion")

        // Another 10 min, from the page where the stop shows: it starts at the last stop, never at
        // the top of the page, and reaches the next chapter.
        for _ in 0..<4 where probe(app)["state"] != "showing" { turnBack(app) }
        XCTAssertEqual(probe(app)["state"], "showing")
        XCTAssertEqual(lineText(app), "Past today's stop")
        tapVisibleCentre(of: app.buttons["portionLineAction"], in: app)
        XCTAssertTrue(app.buttons["portionMark"].waitForExistence(timeout: 5))
        waitForPreview(app, about: 10)
        let stopPercent = Int((Double(first["stop"] ?? "0") ?? 0) * 100 + 1e-9)
        XCTAssertEqual(element("portionPreviewFrom", app).label, "From, today's stop · \(stopPercent)%")
        capture("\(name) another 10 min")
        markStop(app)
        let second = probe(app)
        XCTAssertEqual(second["basis"], "another")
        XCTAssertEqual(second["from"], first["stop"], "\(name): another portion starts at the last stop")
        XCTAssertGreaterThan(Int(second["section"] ?? "") ?? -1, Int(first["section"] ?? "") ?? 99, "\(name): the new stop is in the next chapter")
        XCTAssertTrue(lineText(app).hasPrefix("Today · about"))

        // Across the chapter boundary to the stop and back again.
        let chapter = app.staticTexts["readerChapterTitle"]
        readUntil(app, "\(name): the stop in the next chapter") { $0["state"] == "showing" }
        assertStrokeOnScreen(app, "\(name) next chapter")
        showControls(app) // The chapter's name is in the controls.
        XCTAssertTrue(chapter.waitForExistence(timeout: 5))
        let stopChapter = chapter.label
        // Scroll hides the controls as the page moves: bring them up to read the chapter's name.
        for _ in 0..<12 {
            turnBack(app); showControls(app)
            if chapter.waitForExistence(timeout: 3), chapter.label != stopChapter { break }
        }
        XCTAssertNotEqual(chapter.label, stopChapter, "\(name): back into the chapter before")
        XCTAssertTrue(waitProbe(app) { $0["state"] == "ahead" && $0["stroke"] == "none" }, "\(probe(app))")
        readUntil(app, "\(name): forward to the stop again") { $0["state"] == "showing" }
        XCTAssertEqual(probe(app)["passed"], "0")

        // Close and open the book: the same stop, painted.
        closeBook(app)
        app.buttons["featuredBook"].tap()
        XCTAssertTrue(waitProbe(app, timeout: 30) { $0["painted"] == "1" && $0["unmatched"] == "0" && $0["state"] == "showing" }, "\(probe(app))")
        XCTAssertEqual(probe(app)["stop"], second["stop"])
        hideControls(app)
        assertStrokeOnScreen(app, "\(name) reopened")
        XCTAssertTrue(lineText(app).hasPrefix("Today · about"))
        capture("\(name) reopened at the stop")
    }

    // MARK: Sizes, themes and rotation

    @MainActor func testPagesPaperAt12PointInLandscape() { verifyLayout(Setup(flow: "Pages", theme: "paper", fontSize: 12, landscape: true)) }
    @MainActor func testScrollNightAt32PointRotated() { verifyLayout(Setup(flow: "Scroll", theme: "night", fontSize: 32)) }
    @MainActor func testPagesDayAt32Point() { verifyLayout(Setup(flow: "Pages", theme: "day", fontSize: 32)) }
    @MainActor func testScrollPaperAt12PointInLandscape() { verifyLayout(Setup(flow: "Scroll", theme: "paper", fontSize: 12, landscape: true)) }

    @MainActor private func verifyLayout(_ setup: Setup) {
        continueAfterFailure = false
        let app = launch(setup)
        let name = "\(setup.flow) \(setup.theme) \(Int(setup.fontSize)) pt \(setup.landscape ? "landscape" : "portrait")"
        openBook(app)
        assertLineClear(app, "\(name) way in")
        openSheet(app)
        app.buttons["portionMinutes-5"].tap()
        let estimate = waitForPreview(app, about: 5)
        capture("\(name) sheet")
        markStop(app)
        let marked = probe(app)
        XCTAssertEqual(lineText(app), "Today · about \(estimate) min to your stop")
        assertLineClear(app, "\(name) before the stop")
        capture("\(name) controls before the stop")
        readUntil(app, "\(name): the stop shows") { $0["state"] == "showing" }
        hideControls(app)
        assertStrokeOnScreen(app, name)
        capture("\(name) the stop")
        // Rotating keeps the same stop: still painted at the same place.
        setReaderOrientation(setup.landscape ? .portrait : .landscapeLeft, app: app)
        XCTAssertTrue(waitProbe(app, timeout: 10) { $0["painted"] == "1" && $0["stop"] == marked["stop"] && $0["unmatched"] == "0" })
        XCTAssertEqual(probe(app)["passed"], "0", "A rotation never passes the stop")
        readUntil(app, "\(name) rotated: the stop shows") { $0["state"] == "showing" }
        hideControls(app)
        assertStrokeOnScreen(app, "\(name) rotated")
        capture("\(name) the stop, rotated")
        assertLineClear(app, "\(name) rotated")
    }

    // MARK: The end of the book, and the way back

    @MainActor func testTheLastPageRunsToTheEndAndAWayBackOffersTwoStartsInPages() { verifyEnd(Setup(flow: "Pages")) }
    @MainActor func testTheLastPageRunsToTheEndAndAWayBackOffersTwoStartsInScroll() { verifyEnd(Setup(flow: "Scroll", theme: "night")) }

    @MainActor private func verifyEnd(_ setup: Setup) {
        continueAfterFailure = false
        let app = launch(setup)
        openBook(app)
        showControls(app)
        app.sliders["readingProgress"].adjust(toNormalizedSliderPosition: 0.97)
        XCTAssertTrue(app.buttons["returnToReading"].waitForExistence(timeout: 5), "A slider jump offers the way back")
        Thread.sleep(forTimeInterval: 1)
        showControls(app)
        assertLineClear(app, "\(setup.flow) way-back pill up")
        openSheet(app)
        let starts = app.segmentedControls["portionStart"]
        XCTAssertTrue(starts.waitForExistence(timeout: 5), "While a way back shows, the sheet offers two starts")
        XCTAssertTrue(starts.buttons["Your reading place"].isSelected)
        waitForPreview(app)
        XCTAssertEqual(element("portionPreviewFrom", app).label, "From, your reading place · 0%")
        capture("\(setup.flow) from your reading place")
        starts.buttons["Start here"].tap()
        let to = element("portionPreviewTo", app)
        let ended = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "To, the end of the book"), object: to)
        XCTAssertEqual(XCTWaiter.wait(for: [ended], timeout: 15), .completed, to.label)
        // Where the screen starts, inside the last chapter (Scroll cannot put the book's last screen's top at 97%).
        let here = element("portionPreviewFrom", app).label
        XCTAssertTrue(here.hasPrefix("From, where you are · "), here)
        XCTAssertGreaterThanOrEqual(Int(here.split(separator: "·").last?.trimmingCharacters(in: .whitespaces).dropLast() ?? "") ?? -1, 75, here)
        XCTAssertEqual(app.staticTexts["portionPreviewNote"].label, "Stops at the end of the book. For today only. Keep reading if you like.")
        capture("\(setup.flow) to the end of the book")
        markStop(app)
        XCTAssertTrue(lineText(app).hasPrefix("Today · about"))
    }

    // MARK: No foot margin

    @MainActor func testWithNoFootMarginTheStrokeShowsWithoutWords() {
        continueAfterFailure = false
        let app = launch(Setup(flow: "Pages", theme: "night", verticalMargin: 0))
        openBook(app)
        openSheet(app); waitForPreview(app, about: 10); markStop(app)
        readUntil(app, "the stop shows") { $0["state"] == "showing" }
        hideControls(app)
        assertStrokeOnScreen(app, "vertical margin 0")
        XCTAssertEqual(probe(app)["foot"], "0")
        XCTAssertFalse(element("portionFoot", app).exists, "No words over the text")
        capture("Pages no foot margin: the stroke alone")
    }

    // MARK: Ask Leaf, the floating button, the player

    @MainActor func testAskLeafTheFloatingButtonAndThePlayerKeepClearOfTheLineInPages() { verifyNeighbours(Setup(flow: "Pages", theme: "night", speech: true)) }
    @MainActor func testAskLeafTheFloatingButtonAndThePlayerKeepClearOfTheLineInScroll() { verifyNeighbours(Setup(flow: "Scroll", speech: true)) }

    @MainActor private func verifyNeighbours(_ setup: Setup) {
        continueAfterFailure = false
        let app = launch(setup)
        let name = setup.flow
        openBook(app)
        openSheet(app); waitForPreview(app, about: 10); markStop(app)
        assertLineClear(app, "\(name) default Ask Leaf place")

        // Ask Leaf open while reading through the stop: the stroke shows above the panel, and passing counts.
        hideControls(app)
        XCTAssertTrue(app.buttons["openReaderChat"].waitForExistence(timeout: 5))
        app.buttons["openReaderChat"].tap()
        let panel = app.otherElements["readerChatPanel"]
        XCTAssertTrue(app.buttons["closeReaderChat"].waitForExistence(timeout: 5))
        var showed = false
        for _ in 0..<20 where probe(app)["passed"] != "1" {
            let book = surface(app).frame, chat = panel.frame
            let top = book.minY + 40, bottom = chat.minY - 16
            let origin = app.coordinate(withNormalizedOffset: .zero)
            let start = setup.flow == "Scroll" ? CGPoint(x: book.midX, y: bottom) : CGPoint(x: book.width * 0.85, y: (top + bottom) / 2)
            let end = setup.flow == "Scroll" ? CGPoint(x: book.midX, y: max(top, bottom - 160)) : CGPoint(x: book.width * 0.15, y: (top + bottom) / 2)
            origin.withOffset(CGVector(dx: start.x, dy: start.y)).press(forDuration: 0.01, thenDragTo: origin.withOffset(CGVector(dx: end.x, dy: end.y)),
                                                                     withVelocity: .fast, thenHoldForDuration: 0)
            Thread.sleep(forTimeInterval: 1)
            if probe(app)["state"] == "showing", let stroke = strokeFrame(app), !showed {
                showed = true
                if stroke.maxY < chat.minY { capture("\(name) the stop above Ask Leaf") }
            }
            XCTAssertTrue(app.buttons["closeReaderChat"].exists, "Ask Leaf stays open while reading")
        }
        XCTAssertTrue(showed, "\(name): the stop showed while Ask Leaf was open")
        XCTAssertEqual(probe(app)["passed"], "1", "\(name): reading through with Ask Leaf open passes the stop")
        app.buttons["closeReaderChat"].tap()
        XCTAssertEqual(lineText(app), "Past today's stop")

        // The floating button dragged over the line: the line still shows and still opens the sheet.
        hideControls(app)
        let launcher = app.buttons["openReaderChat"]
        showControls(app)
        let row = element("portionLineRow", app).frame
        launcher.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.65,
            thenDragTo: app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: row.maxX - 40, dy: row.midY)))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
        showControls(app)
        capture("\(name) Ask Leaf dragged over the line")
        XCTAssertTrue(line(app).exists)
        let label = line(app).frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: label.minX + 30, dy: label.midY)).tap()
        XCTAssertTrue(app.buttons["portionMark"].waitForExistence(timeout: 5), "The line under a moved button still opens the sheet")
        app.buttons["portionCancel"].tap()

        // The player up: the line and the player do not overlap.
        showControls(app)
        app.buttons["Listen"].tap()
        XCTAssertTrue(app.buttons["listenFromPage"].waitForExistence(timeout: 5))
        app.buttons["listenFromPage"].tap()
        let player = app.otherElements["readerAudioPlayer"]
        XCTAssertTrue(player.waitForExistence(timeout: 15))
        let pause = app.buttons["audioPlayPause"]
        if pause.waitForExistence(timeout: 5), pause.label == "Pause listening" { pause.tap() }
        showControls(app)
        assertLineClear(app, "\(name) player up", movedOver: ["Ask Leaf"])
        capture("\(name) the player with the line")
        setReaderOrientation(.landscapeLeft, app: app)
        showControls(app)
        assertLineClear(app, "\(name) player up landscape", movedOver: ["Ask Leaf"])
        capture("\(name) the player with the line, landscape")
    }

    // MARK: Largest text, Other, privacy, a stop that cannot be placed, a new day

    @MainActor func testLargestAccessibilitySize() {
        continueAfterFailure = false
        let app = launch(Setup(flow: "Pages", theme: "night", fontSize: 32, textSize: "UICTContentSizeCategoryAccessibilityXXXL"))
        openBook(app)
        assertLineClear(app, "Largest text way in")
        openSheet(app)
        let estimate = waitForPreview(app, about: 10)
        capture("Largest text sheet")
        let mark = app.buttons["portionMark"]
        // The whole button is inside the window and takes taps. (assertOnScreen would count the
        // library's tab bar, still in the hierarchy behind the reader and the sheet, as covering it.)
        XCTAssertTrue(app.frame.contains(mark.frame), "Mark my stop at the largest size: \(mark.frame) in \(app.frame)")
        XCTAssertTrue(mark.isHittable, "Mark my stop at the largest size takes taps")
        markStop(app)
        XCTAssertEqual(lineText(app), "Today · about \(estimate) min to your stop")
        assertLineClear(app, "Largest text before the stop")
        capture("Largest text line")
        readUntil(app, "the stop shows") { $0["state"] == "showing" }
        hideControls(app)
        assertStrokeOnScreen(app, "largest text")
        XCTAssertEqual(probe(app)["announced"], "1")
        capture("Largest text stop")
    }

    /// With sync, reading history and Ask Leaf all off: Other minutes from the keyboard, the
    /// sheet says the portion stays on this iPhone, and nothing asks for notifications.
    @MainActor func testOtherMinutesWithSyncHistoryAndAskLeafOff() {
        continueAfterFailure = false
        let app = launch(Setup(flow: "Scroll", theme: "paper", chat: false))
        openBook(app)
        openSheet(app)
        waitForPreview(app, about: 10)
        app.buttons["portionMinutesOther"].tap()
        let field = app.textFields["portionOtherMinutes"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "Other needs the software keyboard")
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 3) + "3")
        waitForPreview(app, about: 3)
        capture("Other minutes")
        field.typeText(XCUIKeyboardKey.delete.rawValue + "900")
        XCTAssertTrue(element("portionPreviewError", app).waitForExistence(timeout: 5))
        XCTAssertEqual(element("portionPreviewError", app).label, "Choose 1 to 180 minutes.")
        XCTAssertFalse(app.buttons["portionMark"].isEnabled)
        for _ in 0..<3 { field.typeText(XCUIKeyboardKey.delete.rawValue) }
        field.typeText("4")
        let estimate = waitForPreview(app, about: 4)
        XCTAssertTrue(element("portionSyncStatus", app).label.contains("On this iPhone"))
        markStop(app)
        XCTAssertEqual(lineText(app), "Today · about \(estimate) min to your stop")
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        XCTAssertFalse(springboard.alerts.firstMatch.waitForExistence(timeout: 2), "No permission is asked for")
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }

    @MainActor func testReadingPaceChangesThePreviewAndAsksOnlyThreeTimes() throws {
        continueAfterFailure = false
        let app = launch(Setup(theme: "night", chat: false, pace: nil))
        openBook(app)
        openSheet(app)
        waitForPreview(app)
        let paceNote = app.staticTexts["portionPaceNote"]
        let question = app.staticTexts["portionFeedbackQuestion"]
        XCTAssertFalse(question.exists, "The question only follows a completed portion")
        XCTAssertEqual(paceNote.label, "Based on 200 words a minute")

        app.buttons["portionHowIRead"].tap()
        let latin = app.textFields["portionLatinPace"]
        let cjk = app.textFields["portionCJKPace"]
        enterPace("64", in: latin, app: app)
        enterPace("360", in: cjk, app: app)
        let showPace = app.switches["portionShowPace"]
        XCTAssertEqual(showPace.value as? String, "1")
        // In a SwiftUI Form the switch's accessibility frame also includes its label.
        showPace.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertEqual(showPace.value as? String, "0")
        capture("TP-8 How I read")
        app.buttons["portionHowIReadDone"].tap()
        waitForPreview(app)
        XCTAssertEqual(paceNote.label, "Based on 64 words a minute")

        app.buttons["portionMinutes-5"].tap()
        waitForPreview(app, about: 5)
        for occurrence in 1...4 {
            XCTAssertTrue(element("portionPreviewTo", app).label.hasPrefix("To, about "), "The book continues past portion \(occurrence)")
            markStop(app)
            readUntil(app, "portion \(occurrence) was read through") { $0["passed"] == "1" }
            openSheet(app)
            waitForPreview(app)
            switch occurrence {
            case 1:
                XCTAssertEqual(question.label, "For the same 5 minutes next time?")
                app.buttons["portionMinutes-5"].tap()
                waitForPreview(app, about: 5)
                let stop = element("portionPreviewTo", app)
                let oldStop = try XCTUnwrap(stop.label.split(separator: " ").last.flatMap { Int($0.dropLast()) })
                capture("TP-8 First correction question")
                app.buttons["portionFeedbackLess"].tap()
                waitForPreview(app, about: 5)
                XCTAssertEqual(paceNote.label, "Based on 54 words a minute")
                let newStop = try XCTUnwrap(stop.label.split(separator: " ").last.flatMap { Int($0.dropLast()) })
                XCTAssertLessThan(newStop, oldStop, "The new pace should put the preview stop sooner")
                XCTAssertFalse(question.exists)
                capture("TP-8 Preview after Less text")
            case 2:
                XCTAssertEqual(question.label, "For the same 2 minutes next time?")
                app.buttons["portionFeedbackDismiss"].tap()
                XCTAssertTrue(question.waitForNonExistence(timeout: 5))
                XCTAssertEqual(paceNote.label, "Based on 54 words a minute")
            case 3:
                XCTAssertEqual(question.label, "For the same 2 minutes next time?")
                app.buttons["portionFeedbackAboutRight"].tap()
                XCTAssertTrue(question.waitForNonExistence(timeout: 5))
                XCTAssertEqual(paceNote.label, "Based on 54 words a minute")
            default:
                XCTAssertFalse(question.exists, "The fourth completed English portion does not prompt")
                capture("TP-8 Fourth portion without a question")
            }
            if occurrence < 4 {
                app.buttons["portionMinutesOther"].tap()
                let minutes = app.textFields["portionOtherMinutes"]
                XCTAssertTrue(minutes.waitForExistence(timeout: 5))
                minutes.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 3) + "2")
                waitForPreview(app, about: 2)
            }
        }

        app.buttons["portionHowIRead"].tap()
        XCTAssertTrue(latin.waitForExistence(timeout: 5))
        XCTAssertEqual(latin.value as? String, "54.4")
        XCTAssertEqual(cjk.value as? String, "360")
        XCTAssertEqual(showPace.value as? String, "0")
    }

    @MainActor private func enterPace(_ value: String, in field: XCUIElement, app: XCUIApplication) {
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let oldValue = field.value as? String ?? ""
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: oldValue.count) + value)
        XCTAssertEqual(field.value as? String, value)
    }

    @MainActor func testAStopThatCannotBePlacedOffersRetryAndEndPlan() {
        continueAfterFailure = false
        let app = launch(Setup(flow: "Pages", theme: "night", fixture: "plan=minutes:10|stop=epubcfi(/6/40!/4/2/1:0)@0.3"))
        openBook(app)
        XCTAssertTrue(waitProbe(app) { $0["unmatched"] == "1" }, "\(probe(app))")
        XCTAssertEqual(lineText(app), "Today's stop couldn't be placed")
        XCTAssertEqual(app.buttons["portionLineAction"].label, "Retry")
        XCTAssertEqual(probe(app)["stroke"], "none")
        capture("Unmatched stop with Retry")
        tapVisibleCentre(of: app.buttons["portionLineAction"], in: app)
        XCTAssertTrue(waitProbe(app) { $0["unmatched"] == "1" })
        openSheet(app)
        XCTAssertTrue(element("portionToday", app).waitForExistence(timeout: 5))
        app.buttons["portionEndPlan"].tap()
        XCTAssertTrue(app.buttons["portionMark"].waitForNonExistence(timeout: 5))
        XCTAssertEqual(lineText(app), "Today's portion")
        XCTAssertEqual(probe(app)["basis"], "none")
    }

    @MainActor func testAMinutesPortionFromYesterdayIsGoneOnOpening() {
        continueAfterFailure = false
        let app = launch(Setup(flow: "Scroll", fixture: "plan=minutes:10|startDay=-1|day=-1|stop=epubcfi(/6/4!/4/2/1:0)@0.05"))
        openBook(app)
        XCTAssertEqual(lineText(app), "Today's portion")
        XCTAssertEqual(probe(app)["basis"], "none")
        XCTAssertEqual(probe(app)["painted"], "0")
    }
}
