import XCTest

/// Today's portion, Finish by a date: setting a date, the next day's stop, a sitting across
/// midnight, the date passing, Just for today, a change of date, Finish/Undo/Read again from
/// the Library, and another device's copy through the sync fixture. "Today" is moved with
/// `LEAF_UI_PORTION_CLOCK`, in UTC, from 15 December 2026.
final class TodaysPortionDateUITests: XCTestCase {
    private var book = "The Art of Noticing"
    /// The book the sync fixture's other device has in progress, so it is the one Continue reading features.
    private let syncedBook = "A Field Guide to Slow Days"
    /// 15 December 2026 at noon UTC.
    private static let december15 = Date(timeIntervalSince1970: 1_797_336_000)
    private var testID = UUID().uuidString

    // MARK: Launching

    /// Launches with "today" `days` after 15 December (plus `seconds`), keeping this test's data across relaunches.
    @MainActor private func launch(days: Int = 0, seconds: TimeInterval = 0, fixture: String? = nil, otherDevice: String? = nil,
                                   night: Bool = false, app existing: XCUIApplication? = nil) -> XCUIApplication {
        continueAfterFailure = false
        let app = existing ?? XCUIApplication()
        if app.state != .notRunning { app.terminate() }
        app.launchArguments = ["--ui-testing", "-AppleLanguages", "(en)", "-AppleLocale", "en_GB"]
        if night { app.launchArguments += ["-reader.theme", "night"] }
        let today = Self.december15.addingTimeInterval(Double(days) * 86_400 + seconds)
        var environment = [
            "LEAF_UI_TEST_ID": testID, "LEAF_UI_ZLIB_MOCK": "1", "LEAF_UI_CHAT_MOCK": "1",
            "LEAF_UI_SCENE_GEOMETRY_FIXTURE": "1", "LEAF_UI_PORTION_CLOCK": "\(today.timeIntervalSinceNow)@UTC",
        ]
        if let fixture { environment["LEAF_UI_PORTION_FIXTURE"] = "book=\(book)|" + fixture }
        if let otherDevice {
            environment["LEAF_UI_SYNC_FIXTURE"] = "1"
            environment["LEAF_UI_PORTION_OTHER_DEVICE"] = "book=\(book)|" + otherDevice
        }
        app.launchEnvironment = environment
        app.launch()
        XCTAssertTrue(app.buttons["featuredBook"].waitForExistence(timeout: 15))
        setReaderOrientation(.portrait, app: app)
        registerSceneGeometryCleanup(app: app)
        return app
    }

    // MARK: The reader

    @MainActor private func element(_ id: String, _ app: XCUIApplication) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    @MainActor private func waitForBook(_ app: XCUIApplication) {
        let web = app.webViews["bookWebView"]
        XCTAssertTrue(web.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Opening your book…"].waitForNonExistence(timeout: 60))
        XCTAssertTrue(web.staticTexts.firstMatch.waitForExistence(timeout: 10))
    }

    @MainActor private func openBook(_ app: XCUIApplication, flow: String? = nil) {
        app.buttons["featuredBook"].tap()
        waitForBook(app)
        guard let flow else { return }
        showControls(app)
        app.buttons["Appearance"].tap()
        XCTAssertTrue(app.segmentedControls["appearanceTabs"].waitForExistence(timeout: 10))
        app.segmentedControls["appearanceTabs"].buttons["Layout"].tap()
        app.segmentedControls["readingFlow"].buttons[flow].tap()
        app.navigationBars["Appearance"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)))
        XCTAssertTrue(app.segmentedControls["appearanceTabs"].waitForNonExistence(timeout: 5))
        waitForBook(app)
    }

    @MainActor private func showControls(_ app: XCUIApplication) {
        if !app.buttons["closeBook"].exists {
            let web = app.webViews["bookWebView"]
            web.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            if !app.buttons["closeBook"].waitForExistence(timeout: 2) { web.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap() }
        }
        XCTAssertTrue(app.buttons["closeBook"].waitForExistence(timeout: 5))
    }

    @MainActor private func closeBook(_ app: XCUIApplication) {
        showControls(app)
        app.buttons["closeBook"].tap()
        XCTAssertTrue(app.buttons["featuredBook"].waitForExistence(timeout: 10))
    }

    /// The line above the slider, once it says what is expected.
    @MainActor private func line(_ app: XCUIApplication, contains fragment: String, file: StaticString = #filePath, line: UInt = #line) -> String {
        showControls(app)
        let row = app.buttons["portionLine"]
        XCTAssertTrue(row.waitForExistence(timeout: 10), file: file, line: line)
        let said = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", fragment), object: row)
        XCTAssertEqual(XCTWaiter.wait(for: [said], timeout: 20), .completed, "Line: \(row.label), expected \(fragment)", file: file, line: line)
        return row.label
    }

    /// The percent the line's "Today · to N%" names.
    @MainActor private func stopPercent(_ app: XCUIApplication) -> Int {
        let label = line(app, contains: "Today · to ")
        return Int(label.components(separatedBy: "to ").last?.replacingOccurrences(of: "%", with: "") ?? "") ?? -1
    }

    @MainActor private func lineDate(_ app: XCUIApplication, _ text: String) {
        showControls(app)
        let date = app.staticTexts["portionLineDate"]
        XCTAssertTrue(date.waitForExistence(timeout: 10))
        XCTAssertEqual(date.label, text)
    }

    @MainActor private func openSheet(_ app: XCUIApplication) {
        showControls(app)
        tapVisibleCentre(of: app.buttons["portionLine"], in: app)
        XCTAssertTrue(app.navigationBars["Today's portion"].waitForExistence(timeout: 10))
    }

    @MainActor private func closeSheet(_ app: XCUIApplication) {
        let cancel = app.buttons["portionCancel"]
        if cancel.exists { cancel.tap() }
        XCTAssertTrue(app.navigationBars["Today's portion"].waitForNonExistence(timeout: 5))
    }

    @MainActor private func has(_ fragment: String, _ id: String, _ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let item = element(id, app)
        XCTAssertTrue(item.waitForExistence(timeout: 15), "\(id) is missing", file: file, line: line)
        let said = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", fragment), object: item)
        XCTAssertEqual(XCTWaiter.wait(for: [said], timeout: 15), .completed, "\(id): \(item.label), expected \(fragment)", file: file, line: line)
    }

    /// Book text is painted on screen, not only present in the accessibility tree: counts dark
    /// ink in the reading area above where the sheet's top sits (Day theme).
    @MainActor private func assertBookTextShows(_ what: String, _ app: XCUIApplication,
                                                file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(5)
        var ink = 0, area = 1
        repeat {
            guard let image = app.screenshot().image.cgImage else { return XCTFail("Missing screenshot", file: file, line: line) }
            let scale = CGFloat(image.width) / app.frame.width
            let rect = CGRect(x: 24 * scale, y: app.frame.height * 0.14 * scale,
                              width: (app.frame.width - 48) * scale, height: app.frame.height * 0.3 * scale)
            guard let crop = image.cropping(to: rect) else { return XCTFail("Missing crop", file: file, line: line) }
            area = crop.width * crop.height
            ink = darkPixels(in: crop)
            if ink > area / 150 { return }
            Thread.sleep(forTimeInterval: 0.5)
        } while Date() < deadline
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "No book text: \(what)"; shot.lifetime = .keepAlways; add(shot)
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = "Hierarchy, no book text: \(what)"; tree.lifetime = .keepAlways; add(tree)
        XCTFail("\(what): book text should show in the reading area (dark ink \(ink) of \(area) pixels)", file: file, line: line)
    }

    private func darkPixels(in image: CGImage) -> Int {
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        return pixels.withUnsafeMutableBytes { buffer -> Int in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return 0 }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            let bytes = buffer.bindMemory(to: UInt8.self)
            return stride(from: 0, to: bytes.count, by: 4).reduce(0) { count, index in
                count + (bytes[index] < 110 && bytes[index + 1] < 110 && bytes[index + 2] < 110 ? 1 : 0)
            }
        }
    }

    @MainActor private func readOn(_ pages: Int, _ app: XCUIApplication) {
        for _ in 0..<pages {
            showControls(app)
            let slider = app.sliders["readingProgress"], before = slider.value as? String
            app.buttons["nextPage"].tap()
            let moved = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in !slider.exists || (slider.value as? String) != before }, object: nil)
            _ = XCTWaiter.wait(for: [moved], timeout: 5)
        }
    }

    @MainActor private func readBack(_ pages: Int, _ app: XCUIApplication) {
        for _ in 0..<pages {
            showControls(app)
            let slider = app.sliders["readingProgress"], before = slider.value as? String
            app.buttons["Previous page"].tap()
            let moved = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in !slider.exists || (slider.value as? String) != before }, object: nil)
            _ = XCTWaiter.wait(for: [moved], timeout: 5)
        }
    }

    @MainActor private func progress(_ app: XCUIApplication) -> String {
        showControls(app)
        return app.sliders["readingProgress"].value as? String ?? "?"
    }

    /// Chooses a day in the compact date picker's calendar.
    @MainActor private func chooseDay(_ day: Int, _ app: XCUIApplication) {
        let picker = element("portionFinishByDate", app)
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        let frame = visibleFrame(of: picker, in: app)
        XCTAssertGreaterThanOrEqual(frame.width, 20)
        XCTAssertGreaterThanOrEqual(frame.height, 20)
        let anchor = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY))
        anchor.tap()
        let button = app.datePickers.collectionViews.buttons.matching(NSPredicate(format: "label CONTAINS %@", " \(day) ")).firstMatch
        let fallback = app.collectionViews.buttons.matching(NSPredicate(format: "label ENDSWITH %@", " \(day)")).firstMatch
        let target = button.waitForExistence(timeout: 5) ? button : fallback
        XCTAssertTrue(target.waitForExistence(timeout: 5), "Day \(day) in the calendar")
        target.tap()
        // Tapping outside Today's portion can dismiss the reader on a compact iPhone.
        // Use the calendar's anchor inside the sheet if the calendar stays open after selection.
        let nextMonth = app.buttons["DatePicker.NextMonth"]
        if !nextMonth.waitForNonExistence(timeout: 2) {
            anchor.tap()
        }
        XCTAssertTrue(nextMonth.waitForNonExistence(timeout: 8), "The calendar closes before anything else is tapped")
        XCTAssertTrue(app.navigationBars["Today's portion"].exists, "The portion sheet stays open after choosing a date")
        XCTAssertTrue(app.buttons["portionSaveDate"].waitForExistence(timeout: 5))
    }

    // MARK: Setting a date, and the next day

    @MainActor func testSetADateAndTheNextDayWorksOutANewStopInPages() { verifyNextDay(flow: "Pages") }
    @MainActor func testSetADateAndTheNextDayWorksOutANewStopInScroll() { verifyNextDay(flow: "Scroll") }

    @MainActor private func verifyNextDay(flow: String) {
        var app = launch()
        openBook(app, flow: flow)
        openSheet(app)
        app.segmentedControls["portionTab"].buttons["Finish by"].tap()
        // A week from today is suggested: 21 December, seven days today included.
        has("7, today included", "portionFinishByDays", app)
        has("about 1/7 of what's left", "portionFinishByShare", app)
        has("Today · to", "portionPreviewShare", app)
        has("worked out from where you stop", "portionPreviewTomorrow", app)
        capture("Finish by, \(flow)")
        app.buttons["portionMark"].tap()
        XCTAssertTrue(app.navigationBars["Today's portion"].waitForNonExistence(timeout: 5))
        let first = stopPercent(app)
        lineDate(app, "Finish by 21 Dec")
        capture("Date plan line, \(flow)")

        // Stop early: a page on, then the book closes for the day. (Two pages reach the chapter's
        // last page on a Pro Max, whose one line sits under the controls, so nothing would be
        // left to check the painting with.)
        readOn(1, app)
        assertBookTextShows("first day, \(flow), a page on", app)
        closeBook(app)
        app = launch(days: 1, app: app)
        openBook(app)
        let second = stopPercent(app)
        lineDate(app, "Finish by 21 Dec")
        assertBookTextShows("second day, \(flow), reopened", app)
        XCTAssertGreaterThan(second, first, "The second day's share runs on from where reading reached")
        openSheet(app)
        has("6 days", "portionPlanNumbers", app)
        has("Mon 21 Dec", "portionPlanFinishBy", app)
        let finishBy = element("portionPlanFinishBy", app).label
        XCTAssertTrue(["Ahead", "On track", "Behind"].contains { finishBy.contains($0) }, finishBy)
        has("To about \(second)%", "portionToday", app)
        assertBookTextShows("second day, \(flow), behind the sheet", app)
        capture("Plan section, second day, \(flow)")
        closeSheet(app)
    }

    // MARK: A sitting across midnight

    @MainActor func testASittingAcrossMidnightKeepsItsMarkAndTheNextOpeningWorksTheDayOut() {
        // 23:59 on 15 December, a plan from yesterday whose stop is yesterday's.
        var app = launch(seconds: 12 * 3600 - 60, fixture: "plan=finishBy:+3|startDay=-1|start=@0|day=-1")
        openBook(app)
        let before = stopPercent(app)
        lineDate(app, "Finish by 18 Dec")
        // Midnight passes while the book is open.
        Thread.sleep(forTimeInterval: 65)
        XCTAssertEqual(stopPercent(app), before, "The mark stays until the book is closed")
        readOn(1, app)
        closeBook(app)
        app = launch(days: 1, seconds: 60, app: app)
        openBook(app)
        let after = stopPercent(app)
        XCTAssertGreaterThan(after, before, "The next opening works out 16 December's share")
        lineDate(app, "Finish by 18 Dec")
    }

    // MARK: The date has passed

    @MainActor func testTheDatePassesAndANewDateStartsAgainDayAndNight() {
        for night in [false, true] {
            testID = UUID().uuidString
            let app = launch(fixture: "plan=finishBy:-1|startDay=-5|start=@0|day=-2|reached=@0.4", night: night)
            openBook(app)
            _ = line(app, contains: "Today's portion")
            openSheet(app)
            has("The date has passed", "portionDatePassed", app)
            has("Mon 14 Dec", "portionPlanned", app)
            has("60%", "portionLeft", app)
            XCTAssertFalse(element("portionPlanFinishBy", app).exists, "No pace word once the date has passed")
            XCTAssertFalse(app.buttons["portionMark"].exists)
            XCTAssertTrue(app.buttons["portionEndPlan"].exists)
            capture("The date has passed, \(night ? "Night" : "Day")")
            guard !night else { closeSheet(app); continue }

            app.buttons["portionChooseNewDate"].tap()
            XCTAssertTrue(app.buttons["portionSaveDate"].waitForExistence(timeout: 5))
            app.buttons["portionSaveDate"].tap()
            XCTAssertTrue(app.navigationBars["Today's portion"].waitForNonExistence(timeout: 10))
            _ = stopPercent(app)
            lineDate(app, "Finish by 21 Dec")
        }
    }

    // MARK: Just for today

    @MainActor func testJustForTodayLeavesTheDayCountAlone() {
        let app = launch(fixture: "plan=finishBy:+3|startDay=-1|start=@0|day=-1")
        openBook(app)
        _ = stopPercent(app)
        openSheet(app)
        has("4 days", "portionPlanNumbers", app)
        let numbers = element("portionPlanNumbers", app).label
        has("Just for today", "portionJustForToday", app)
        has("Finish by 18 Dec stays set. Tomorrow adjusts.", "portionJustForTodayNote", app)
        has("About", "portionPreviewMinutes", app)
        capture("Just for today")
        app.buttons["portionMark"].tap()
        // iOS lists a dialog's buttons twice in a sheet: take the first.
        let confirm = app.buttons.matching(identifier: "portionConfirmReplace").firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Replacing today's stop asks first")
        confirm.tap()
        XCTAssertTrue(app.navigationBars["Today's portion"].waitForNonExistence(timeout: 5))
        _ = line(app, contains: "min to your stop")
        lineDate(app, "Finish by 18 Dec")
        openSheet(app)
        XCTAssertEqual(element("portionPlanNumbers", app).label.components(separatedBy: ".").first,
                       numbers.components(separatedBy: ".").first, "The day count and what is left are untouched")
        // The sample book is short: ten minutes from 0% may reach its end.
        has("10 min · To", "portionToday", app)
        closeSheet(app)
    }

    // MARK: Changing the date

    @MainActor func testAConfirmedChangeOfDateKeepsTheStart() {
        // Set on 13 December at 16%, Finish by 17 December: an even share of 17% (16.8) a day.
        let app = launch(fixture: "plan=finishBy:+2|startDay=-2|start=@0.16|day=-1|reached=@0.2")
        openBook(app)
        _ = stopPercent(app)
        openSheet(app)
        has("up from 17% at the start", "portionPlanNumbers", app)
        app.buttons["portionChangeDate"].tap()
        chooseDay(24, app)
        tapVisibleCentre(of: app.buttons["portionSaveDate"], in: app)
        let confirm = app.buttons.matching(identifier: "portionConfirmChangeDate").firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Today's stop is replaced only after a confirmation")
        confirm.tap()
        XCTAssertTrue(app.navigationBars["Today's portion"].waitForNonExistence(timeout: 10))
        lineDate(app, "Finish by 24 Dec")
        openSheet(app)
        // The start stays 13 December at 16%: twelve days now, 84% over 12 is 7% a day, and
        // today's share from 20% over ten days is at least 8%.
        has("up from 7% at the start", "portionPlanNumbers", app)
        has("Thu 24 Dec", "portionPlanFinishBy", app)
        closeSheet(app)
    }

    // MARK: The Library

    @MainActor func testFinishUndoAndReadAgainFromTheLibrary() {
        let app = launch(fixture: "plan=finishBy:+3|startDay=-1|start=@0|day=-1")
        let card = app.buttons["book-\(book)"]
        // On a smaller phone the grid card starts under the fold: drag the Library up a little at a time.
        func reveal() {
            XCTAssertTrue(card.waitForExistence(timeout: 10))
            for _ in 0..<5 where visibleFrame(of: card, in: app).height < 120 {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
                    .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)))
            }
        }
        func menu(_ item: String) {
            reveal()
            pressVisibleCentre(of: card, in: app, duration: 1.2)
            XCTAssertTrue(app.buttons[item].waitForExistence(timeout: 5), item)
            app.buttons[item].tap()
        }
        func openFromLibrary() {
            reveal()
            tapVisibleCentre(of: card, in: app)
            waitForBook(app)
        }
        menu("Mark as finished")
        XCTAssertTrue(app.buttons["undoContinueReading"].waitForExistence(timeout: 5))
        app.buttons["undoContinueReading"].tap()
        // Undo brings the same plan back; its stop is worked out on opening.
        openFromLibrary()
        _ = stopPercent(app)
        lineDate(app, "Finish by 18 Dec")
        closeBook(app)

        // Finished again, then Read again: no plan.
        menu("Mark as finished")
        menu("Read again")
        openFromLibrary()
        _ = line(app, contains: "Today's portion")
        XCTAssertFalse(app.staticTexts["portionLineDate"].exists)
        openSheet(app)
        XCTAssertTrue(app.segmentedControls["portionTab"].waitForExistence(timeout: 5), "No plan: Minutes and Finish by to choose from")
        closeSheet(app)
    }

    // MARK: Another device

    @MainActor func testAnotherDevicesChangeWinsAndAMergeWhileReadingMovesNothing() {
        book = syncedBook
        // This device: Finish by 18 December. The other device moved it to 24 December an
        // hour later, and its copy arrives while the book is open.
        let app = launch(fixture: "plan=finishBy:+3|startDay=-1|start=@0|day=-1|edited=-7200",
                         otherDevice: "plan=finishBy:+9|startDay=-1|start=@0|revision=2|edited=-60|today=none|when=background")
        openBook(app)
        _ = stopPercent(app)
        // Read a page back from the synced place (40%), not on: in this short book a page on is
        // the last page on an iPhone 17e, and reaching the end finishes the book and its plan.
        let opened = progress(app)
        readBack(1, app)
        let place = progress(app)
        XCTAssertNotEqual(place, opened, "A page was read before the other device's copy arrives")
        lineDate(app, "Finish by 18 Dec")
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 2)
        app.activate()
        waitForBook(app)
        openSheet(app)
        has("Thu 24 Dec", "portionPlanFinishBy", app)
        closeSheet(app)
        XCTAssertEqual(progress(app), place, "A merge never moves the page")
    }

    @MainActor func testAPlanEndedOnAnotherDeviceStaysEnded() {
        book = syncedBook
        let app = launch(fixture: "plan=finishBy:+3|startDay=-1|start=@0|day=-1",
                         otherDevice: "plan=finishBy:+3|startDay=-1|start=@0|ended=1")
        openBook(app)
        showControls(app)
        XCTAssertTrue(app.staticTexts["readerBookTitle"].label.contains(syncedBook), "The book both devices' records are for")
        _ = line(app, contains: "Today's portion")
        openSheet(app)
        XCTAssertTrue(app.segmentedControls["portionTab"].waitForExistence(timeout: 5), "No plan: Minutes and Finish by to choose from")
        XCTAssertFalse(element("portionPlanFinishBy", app).exists)
        closeSheet(app)
    }

    // MARK: Landscape

    @MainActor func testTheDateLineInLandscapeInScroll() {
        let app = launch(fixture: "plan=finishBy:+3|startDay=-1|start=@0|day=-1")
        openBook(app, flow: "Scroll")
        setReaderOrientation(.landscapeLeft, app: app)
        waitForBook(app)
        _ = stopPercent(app)
        lineDate(app, "Finish by 18 Dec")
        assertOnScreen(app.staticTexts["portionLineDate"], in: app, "The date beside the line, landscape")
        capture("Date plan line, landscape, Scroll")
        openSheet(app)
        has("4 days", "portionPlanNumbers", app)
        capture("Plan section, landscape")
        closeSheet(app)
        setReaderOrientation(.portrait, app: app)
    }
}
