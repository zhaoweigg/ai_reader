import UIKit
import XCTest

final class ReadingGoalsUITests: XCTestCase {
    @MainActor func testLargestGoalTileInEnglishAndChinese() {
        for chinese in [false, true] {
            let setup = launch(fixture: "feb", clock: "2027-02-11")
            enableLibraryTile(setup)
            setup.terminate()
            let app = launch(fixture: "feb", clock: "2027-02-11", largest: true, chinese: chinese,
                             testID: setup.launchEnvironment["LEAF_UI_TEST_ID"]!)
            let tile = app.buttons["openGoalBooks"]
            XCTAssertTrue(tile.waitForExistence(timeout: 10))
            XCTAssertEqual(tile.label, chinese
                           ? "今年的目标是 12 本，已读完 3 本，进度超前。查看计入的书籍。"
                           : "Books this year, 3 of 12, ahead of pace. Show counted books.")
            XCTAssertLessThanOrEqual(tile.frame.maxX, app.frame.maxX)
            XCTAssertEqual(tile.frame.minX, 24, accuracy: 1)
            XCTAssertGreaterThanOrEqual(tile.frame.height, UIFont.preferredFont(
                forTextStyle: .subheadline,
                compatibleWith: UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)
            ).lineHeight + 24)
            let next = app.buttons["openReadingPlaces"]
            XCTAssertGreaterThanOrEqual(app.frame.maxX - next.frame.minX, 30)
            capture(chinese ? "P6 Chinese largest text" : "P6 English largest text")
            app.terminate()
        }
    }

    @MainActor func testDecemberOfferSetupAndJanuaryActivation() {
        let app = launch(fixture: "december", clock: "2026-12-20")
        openFinished(app)
        let offer = app.buttons["goalOffer"]
        XCTAssertEqual(offer.label, "Set a goal for 2027")
        capture("Mock 1 Finished offer")
        tapVisibleCentre(of: offer, in: app)
        XCTAssertTrue(app.staticTexts["How many books would you like to finish in 2027?"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.switches["goalShowOnLibrary"].value as? String, "1")
        XCTAssertEqual(app.switches["goalShowPace"].value as? String, "1")
        XCTAssertEqual(app.buttons["goalSave"].label, "Set goal")
        capture("Mock 2 Reading goals sheet")
        app.buttons["goalSave"].tap()
        let line = app.buttons["goalLine"]
        XCTAssertTrue(line.waitForExistence(timeout: 5))
        XCTAssertEqual(line.label, "12 books in 2027 · Starts 1 Jan")
        XCTAssertFalse(app.buttons["openGoalBooks"].exists)
        let id = app.launchEnvironment["LEAF_UI_TEST_ID"]!
        app.terminate()

        let january = launch(fixture: "december", clock: "2027-01-01", testID: id)
        let tile = january.buttons["openGoalBooks"]
        XCTAssertTrue(tile.waitForExistence(timeout: 5))
        XCTAssertEqual(tile.label, "Books this year, 0 of 12, on track. Show counted books.")
        openFinished(january)
        XCTAssertEqual(january.buttons["goalLine"].label, "0 of 12 books in 2027 · On track")
    }

    @MainActor func testDecemberCanConfirmEarlierFinishes() {
        let app = launch(fixture: "december", clock: "2026-12-20")
        openFinished(app)
        tapVisibleCentre(of: app.buttons["goalOffer"], in: app)
        app.segmentedControls.buttons["2026"].tap()
        app.buttons["goalSave"].tap()
        let winter = app.buttons["goalCandidate-Winter Light"]
        XCTAssertTrue(winter.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["goalCandidate-Quiet Rivers"].label.contains("date uncertain"))
        XCTAssertTrue(app.buttons["goalCandidate-觉醒年代"].label.contains("date uncertain"))
        tapVisibleCentre(of: winter, in: app)
        XCTAssertTrue(winter.isSelected)
        capture("Mock 3 Earlier finishes")
        app.buttons["goalSave"].tap()
        let line = app.buttons["goalLine"]
        XCTAssertTrue(line.waitForExistence(timeout: 5))
        XCTAssertEqual(line.label, "1 of 12 books in 2026 · On track")
    }

    @MainActor func testFebruaryTileLineTakeOffUndoAndCountIt() {
        let app = launch(fixture: "feb", clock: "2027-02-11")
        enableLibraryTile(app)
        let tile = app.buttons["openGoalBooks"]
        XCTAssertTrue(tile.waitForExistence(timeout: 5))
        XCTAssertLessThan(tile.frame.maxX, app.buttons["openReadingPlaces"].frame.minX)
        XCTAssertEqual(tile.label, "Books this year, 3 of 12, ahead of pace. Show counted books.")
        capture("Mock 10 Library front tile")
        openFinished(app)
        let line = app.buttons["goalLine"]
        XCTAssertEqual(line.label, "3 of 12 books in 2027 · Ahead")
        capture("Mock 4 Finished tab with goal")
        tapVisibleCentre(of: line, in: app)
        expectCount("3 of 12", app)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Reading again now")).firstMatch.exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "No longer in your library")).firstMatch.exists)
        capture("Mock 5 The books that count")
        let help = app.buttons["goalPaceHelp"]
        XCTAssertGreaterThanOrEqual(help.frame.height, 44)
        tapVisibleCentre(of: help, in: app)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Through yesterday")).firstMatch.exists)
        tapVisibleCentre(of: help, in: app)
        let takeOff = app.buttons["goalTakeOff-The Glass Orchard"]
        reveal(takeOff, in: app)
        tapVisibleCentre(of: takeOff, in: app)
        expectCount("2 of 12", app)
        XCTAssertTrue(app.staticTexts["On track"].exists)
        let undo = app.buttons["goalUndo"]
        XCTAssertGreaterThanOrEqual(undo.frame.height, 44)
        undo.tap()
        expectCount("3 of 12", app)
        XCTAssertTrue(app.staticTexts["1 ahead of an even pace"].exists)

        let countIt = app.buttons["goalCountIt-平凡的世界"]
        reveal(countIt, in: app)
        tapVisibleCentre(of: countIt, in: app)
        XCTAssertTrue(countIt.waitForNonExistence(timeout: 5))
        app.swipeDown()
        expectCount("4 of 12", app)
    }

    @MainActor func testLeaveOutAndAppearanceChoicesSurviveRelaunch() {
        let app = launch(fixture: "feb", clock: "2027-02-11")
        enableLibraryTile(app)
        let tile = app.buttons["openGoalBooks"]
        tapVisibleCentre(of: tile, in: app)
        let countIt = app.buttons["goalCountIt-平凡的世界"]
        reveal(countIt, in: app)
        countIt.swipeLeft()
        let leaveOut = app.buttons["Leave out"]
        XCTAssertTrue(leaveOut.waitForExistence(timeout: 5))
        leaveOut.tap()
        XCTAssertTrue(countIt.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["goalCountAgain-平凡的世界"].waitForExistence(timeout: 5))
        app.navigationBars.buttons["Edit goal"].tap()
        XCTAssertEqual(app.buttons["goalSave"].label, "Save")
        setSwitch("goalShowOnLibrary", to: false, in: app)
        setSwitch("goalShowPace", to: false, in: app)
        app.buttons["goalSave"].tap()
        app.swipeDown()
        expectCount("3 of 12", app)
        XCTAssertFalse(app.staticTexts["goalEvenPaceMark"].exists)
        XCTAssertFalse(app.buttons["goalPaceHelp"].exists)
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["openReadingPlaces"].waitForExistence(timeout: 10))
        XCTAssertFalse(tile.exists)
        openFinished(app)
        let line = app.buttons["goalLine"]
        XCTAssertEqual(line.label, "3 of 12 books in 2027")
        tapVisibleCentre(of: line, in: app)
        expectCount("3 of 12", app)
        XCTAssertFalse(app.buttons["goalCountIt-平凡的世界"].exists)
        XCTAssertFalse(app.buttons["goalPaceHelp"].exists)
    }

    /// Left out and taken off, then counted again after a relaunch at the largest text size.
    @MainActor func testLeftOutBooksCanBeCountedAgain() {
        let app = launch(fixture: "feb", clock: "2027-02-11")
        enableLibraryTile(app)
        let tile = app.buttons["openGoalBooks"]
        XCTAssertTrue(tile.waitForExistence(timeout: 5))
        tapVisibleCentre(of: tile, in: app)
        expectCount("3 of 12", app)
        let countIt = app.buttons["goalCountIt-平凡的世界"]
        reveal(countIt, in: app)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Finished Feb 2 · not counted yet")).firstMatch.exists)
        capture("Books that count - not counted yet")
        countIt.swipeLeft()
        app.buttons["Leave out"].tap()
        let takeOff = app.buttons["goalTakeOff-Night Ferry"]
        reveal(takeOff, in: app)
        tapVisibleCentre(of: takeOff, in: app)
        let ferry = app.buttons["goalCountAgain-Night Ferry"], pingfan = app.buttons["goalCountAgain-平凡的世界"]
        XCTAssertTrue(ferry.waitForExistence(timeout: 5))
        reveal(pingfan, in: app)
        XCTAssertTrue(app.staticTexts["Left out"].exists)
        XCTAssertGreaterThanOrEqual(pingfan.frame.height, 44)
        capture("Books that count - Left out")
        setReaderOrientation(.landscapeLeft, app: app)
        // Short drags: a whole swipe carries the two rows past a landscape screen.
        for _ in 0..<12 where visibleFrame(of: pingfan, in: app).height < 44 {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
                .press(forDuration: 0, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
        }
        XCTAssertGreaterThanOrEqual(visibleFrame(of: pingfan, in: app).height, 44)
        capture("Books that count - Left out, landscape")
        setReaderOrientation(.portrait, app: app)
        app.terminate()

        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        XCTAssertTrue(tile.waitForExistence(timeout: 10))
        XCTAssertTrue(tile.label.contains("2 of 12"), tile.label)
        tapVisibleCentre(of: tile, in: app)
        expectCount("2 of 12", app)
        reveal(pingfan, in: app)
        capture("Books that count - Left out, largest text")
        for (button, count) in [(pingfan, "3 of 12"), (ferry, "4 of 12")] {
            reveal(button, in: app)
            tapVisibleCentre(of: button, in: app)
            XCTAssertTrue(button.waitForNonExistence(timeout: 5))
            for _ in 0..<5 where !app.staticTexts["goalBookCount"].exists { app.swipeDown() }
            expectCount(count, app)
        }
        XCTAssertFalse(app.staticTexts["Left out"].exists)
    }

    /// Set from the sheet with no goal yet, Show pace applies at once and Cancel leaves no goal behind.
    /// The switch reading goals once kept of their own starts it off here.
    @MainActor func testShowPaceAppliesWithoutSettingAGoal() {
        let app = launch(fixture: "december", clock: "2027-01-01") { $0.launchArguments += ["-goals.showPace", "NO"] }
        openFinished(app)
        tapVisibleCentre(of: app.buttons["goalOffer"], in: app)
        let pace = app.switches["goalShowPace"]
        XCTAssertTrue(pace.waitForExistence(timeout: 5))
        XCTAssertEqual(pace.value as? String, "0", "The earlier choice moved across")
        capture("Reading goals with no goal yet, Show pace off")
        setSwitch("goalShowPace", to: true, in: app)
        app.navigationBars["Reading goals"].buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["goalOffer"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["goalLine"].exists)
        app.terminate()
        app.launchArguments.removeLast(2)
        app.launch()
        openFinished(app)
        tapVisibleCentre(of: app.buttons["goalOffer"], in: app)
        XCTAssertTrue(pace.waitForExistence(timeout: 5))
        XCTAssertEqual(pace.value as? String, "1", "Kept without Set goal")
    }

    @MainActor func testJunePaceHelpAndEditPreview() {
        let app = launch(fixture: "june", clock: "2027-06-20")
        openFinished(app)
        let line = app.buttons["goalLine"]
        XCTAssertEqual(line.label, "4 of 12 books in 2027 · Behind")
        tapVisibleCentre(of: line, in: app)
        expectCount("4 of 12", app)
        XCTAssertTrue(app.staticTexts["1 behind an even pace"].exists)
        XCTAssertTrue(app.staticTexts["8 to go · about one every 3½ weeks"].exists)
        app.buttons["goalPaceHelp"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Through yesterday")).firstMatch.exists)
        capture("Mock 13 June Behind and pace help")
        app.navigationBars.buttons["Edit goal"].tap()
        let stepper = app.steppers["goalTarget"]
        XCTAssertTrue(stepper.waitForExistence(timeout: 5))
        stepper.buttons["goalTarget-Increment"].tap()
        XCTAssertTrue(app.staticTexts["4 of 13 books in 2027 · Behind"].exists)
        capture("Edit target previews the updated pace")
        app.buttons["goalSave"].tap()
        expectCount("4 of 13", app)
    }

    @MainActor func testClosedYearKeepsCountAndOffersAnotherGoal() {
        let app = launch(fixture: "closed", clock: "2028-01-01")
        XCTAssertFalse(app.buttons["openGoalBooks"].exists)
        openFinished(app)
        let line = app.buttons["goalLine"]
        XCTAssertTrue(line.label.contains("9 books in 2027"))
        XCTAssertTrue(line.label.contains("Your goal was 12"))
        XCTAssertEqual(app.buttons["goalOffer"].label, "Set a goal for 2028")
        capture("Mock 6 Closed year")
        tapVisibleCentre(of: line, in: app)
        expectCount("9", app)
        XCTAssertFalse(app.buttons["goalPaceHelp"].exists)
        XCTAssertFalse(app.staticTexts["Earlier years"].exists)

        // With a goal for 2028, the 2027 list stays in reach, and can still be erased.
        app.navigationBars["Books in 2027"].buttons.firstMatch.tap()
        openFinished(app)
        tapVisibleCentre(of: app.buttons["goalOffer"], in: app)
        app.buttons["goalSave"].tap()
        let current = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "0 of 12 books in 2028 · On track"), object: line)
        XCTAssertEqual(XCTWaiter.wait(for: [current], timeout: 5), .completed)
        tapVisibleCentre(of: line, in: app)
        expectCount("0 of 12", app)
        let earlier = app.buttons["goalEarlierYear-2027"]
        reveal(earlier, in: app)
        XCTAssertTrue(earlier.label.contains("2027") && earlier.label.contains("9 books"), earlier.label)
        capture("Books that count - Earlier years")
        tapVisibleCentre(of: earlier, in: app)
        XCTAssertTrue(app.navigationBars["Books in 2027"].waitForExistence(timeout: 5))
        expectCount("9", app)
        capture("An earlier year's list")
        let erase = app.buttons["goalErase"]
        reveal(erase, in: app)
        tapVisibleCentre(of: erase, in: app)
        app.buttons["confirmGoalErase"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Books in 2028"].waitForExistence(timeout: 5))
        XCTAssertTrue(earlier.waitForNonExistence(timeout: 5))
        expectCount("0 of 12", app)
    }

    @MainActor func testClearHistoryLeavesTheGoalAndEraseReturnsToOffer() {
        let app = launch(fixture: "feb", clock: "2027-02-11") { $0.launchEnvironment["LEAF_UI_HISTORY_FIXTURE"] = "week" }
        app.selectTab("Settings")
        let history = app.buttons["openReadingHistory"]
        revealSettingsRow(history, app: app)
        tapVisibleCentre(of: history, in: app)
        let clear = app.buttons["historyClear"]
        reveal(clear, in: app)
        tapVisibleCentre(of: clear, in: app)
        app.buttons["confirmHistoryClear"].firstMatch.tap()
        let receipt = app.staticTexts["historyReceipt"]
        let cleared = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Since 13 Dec · 0 min"),
                                               object: receipt)
        XCTAssertEqual(XCTWaiter.wait(for: [cleared], timeout: 6), .completed)
        app.navigationBars["Reading history"].buttons.firstMatch.tap()
        app.selectTab("Library")
        openFinished(app)
        let line = app.buttons["goalLine"]
        XCTAssertEqual(line.label, "3 of 12 books in 2027 · Ahead")
        tapVisibleCentre(of: line, in: app)
        let erase = app.buttons["goalErase"]
        reveal(erase, in: app)
        XCTAssertGreaterThanOrEqual(erase.frame.height, 44)
        capture("Goal preserved after clearing reading history")
        tapVisibleCentre(of: erase, in: app)
        let confirm = app.buttons["confirmGoalErase"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(app.buttons["goalOffer"].waitForExistence(timeout: 5))
        XCTAssertFalse(line.exists)
    }

    @MainActor func testSyncUpdatesLocallyShownCountAndDoesNotEnableNewTile() {
        let app = launch(fixture: "feb", clock: "2027-02-11") {
            $0.launchEnvironment["LEAF_UI_SYNC_FIXTURE"] = "1"
            $0.launchEnvironment["LEAF_UI_GOAL_OTHER_DEVICE"] = "takeOff,background"
        }
        enableLibraryTile(app)
        XCTAssertTrue(app.buttons["openGoalBooks"].label.contains("3 of 12"))
        XCUIDevice.shared.press(.home)
        app.activate()
        let tile = app.buttons["openGoalBooks"]
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "2 of 12"), object: tile)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 15), .completed)
        XCTAssertEqual(tile.label, "Books this year, 2 of 12, on track. Show counted books.")
        app.terminate()

        let synced = launch(clock: "2027-02-11") {
            $0.launchEnvironment["LEAF_UI_SYNC_FIXTURE"] = "1"
            $0.launchEnvironment["LEAF_UI_GOAL_OTHER_DEVICE"] = "takeOff"
        }
        openFinished(synced)
        let line = synced.buttons["goalLine"]
        XCTAssertTrue(line.waitForExistence(timeout: 15))
        XCTAssertEqual(line.label, "2 of 12 books in 2027 · On track")
        XCTAssertFalse(synced.buttons["openGoalBooks"].exists)
    }

    @MainActor func testReadingToEndOfEPUBInPagesAddsOne() throws {
        let fixture = try XCTUnwrap(Bundle(for: ReadingGoalsUITests.self).url(forResource: "ShortChapters", withExtension: "epub"))
        let encoded = try Data(contentsOf: fixture).base64EncodedString()
        let app = launch {
            $0.launchArguments += ["-reader.scrolling", "NO"]
            $0.launchEnvironment["LEAF_UI_CONTENTS_BOOK"] = encoded
            $0.launchEnvironment["LEAF_UI_CONTENTS_LOCATOR"] = "section:5"
        }
        let year = startGoalForCurrentYear(app)
        app.segmentedControls["libraryFilter"].buttons["All books"].tap()
        let card = app.buttons.matching(NSPredicate(format: "identifier IN %@", ["book-Short Chapters", "book-Contents Location"])).firstMatch
        reveal(card, in: app)
        tapVisibleCentre(of: card, in: app)
        let web = app.webViews["bookWebView"]
        XCTAssertTrue(web.waitForExistence(timeout: 10))
        let last = web.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Colophon: the last page.")).firstMatch
        for _ in 0..<14 where !last.exists { web.swipeLeft() }
        XCTAssertTrue(last.exists)
        closeReader(app, surface: web)
        assertOneNewFinish(app, year: year)
    }

    @MainActor func testReadingToEndOfPDFAddsOne() {
        let app = launch()
        let year = startGoalForCurrentYear(app)
        app.segmentedControls["libraryFilter"].buttons["All books"].tap()
        let card = app.buttons["book-Notes from the Coast"]
        reveal(card, in: app)
        tapVisibleCentre(of: card, in: app)
        let pdf = app.descendants(matching: .any)["bookPDFView"].firstMatch
        XCTAssertTrue(pdf.waitForExistence(timeout: 10))
        showReaderControls(app, surface: pdf)
        app.sliders["readingProgress"].adjust(toNormalizedSliderPosition: 0.6)
        showReaderControls(app, surface: pdf)
        XCTAssertEqual(app.staticTexts["readerChapterTitle"].label, "Page 3 of 4")
        pdf.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["closeBook"].waitForNonExistence(timeout: 3))
        for _ in 0..<4 { pdf.swipeUp() }
        showReaderControls(app, surface: pdf)
        XCTAssertEqual(app.staticTexts["readerChapterTitle"].label, "Page 4 of 4")
        XCTAssertEqual(app.staticTexts["readerProgressLabel"].label, "100%")
        closeReader(app, surface: pdf)
        assertOneNewFinish(app, year: year)
    }

    @MainActor private func startGoalForCurrentYear(_ app: XCUIApplication) -> Int {
        let year = Calendar(identifier: .gregorian).component(.year, from: Date())
        openFinished(app)
        tapVisibleCentre(of: app.buttons["goalOffer"], in: app)
        let yearButton = app.segmentedControls.buttons[String(year)]
        if yearButton.exists { yearButton.tap() }
        app.buttons["goalSave"].tap()
        let line = app.buttons["goalLine"]
        XCTAssertTrue(line.waitForExistence(timeout: 5))
        XCTAssertEqual(line.label, "0 of 12 books in \(year) · On track")
        return year
    }

    @MainActor private func showReaderControls(_ app: XCUIApplication, surface: XCUIElement) {
        let close = app.buttons["closeBook"]
        if !close.exists {
            surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            if !close.waitForExistence(timeout: 2) {
                surface.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.40)).tap()
            }
        }
        XCTAssertTrue(close.waitForExistence(timeout: 5))
    }

    @MainActor private func closeReader(_ app: XCUIApplication, surface: XCUIElement) {
        showReaderControls(app, surface: surface)
        app.buttons["closeBook"].tap()
    }

    @MainActor private func assertOneNewFinish(_ app: XCUIApplication, year: Int) {
        openFinished(app)
        let status = app.buttons["goalLine"]
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertEqual(status.label, "1 of 12 books in \(year) · Ahead")
    }

    @MainActor private func openFinished(_ app: XCUIApplication) {
        let segmented = app.segmentedControls["libraryFilter"]
        let tab = segmented.buttons["Finished"]
        reveal(tab, in: app)
        // Bring the far-right segment above the floating Ask Leaf button on short iPhones.
        let targetY = app.frame.minY + app.frame.height * 0.32
        for _ in 0..<4 where tab.frame.midY > targetY + 15 {
            let drag = app.coordinate(withNormalizedOffset: CGVector(dx: 0.46, dy: 0.72))
            drag.press(forDuration: 0.05, thenDragTo: drag.withOffset(CGVector(dx: 0, dy: max(-320, targetY - tab.frame.midY))),
                       withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        tapVisibleCentre(of: tab, in: app)
        XCTAssertTrue(tab.isSelected)
    }

    @MainActor private func enableLibraryTile(_ app: XCUIApplication) {
        app.selectTab("Settings")
        let row = app.buttons["openReadingGoals"]
        revealSettingsRow(row, app: app)
        tapVisibleCentre(of: row, in: app)
        setSwitch("goalShowOnLibrary", to: true, in: app)
        app.buttons["goalSave"].tap()
        app.selectTab("Library")
    }

    @MainActor private func setSwitch(_ id: String, to value: Bool, in app: XCUIApplication) {
        let control = app.switches[id]
        reveal(control, in: app)
        XCTAssertTrue(control.waitForExistence(timeout: 5))
        let expected = value ? "1" : "0"
        if control.value as? String != expected { control.tap() }
        XCTAssertEqual(control.value as? String, expected)
    }

    @MainActor private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<10 {
            if visibleFrame(of: element, in: app).height >= 25 { return }
            if element.exists && element.frame.midY < app.frame.midY { app.swipeDown() }
            else { app.swipeUp() }
        }
    }

    @MainActor private func expectCount(_ count: String, _ app: XCUIApplication) {
        let label = app.staticTexts["goalBookCount"]
        XCTAssertTrue(label.waitForExistence(timeout: 5))
        XCTAssertEqual(label.label, count)
    }

    @MainActor private func launch(fixture: String? = nil, clock: String? = nil, largest: Bool = false,
                                   chinese: Bool = false, testID: String = UUID().uuidString,
                                   configure: (XCUIApplication) -> Void = { _ in }) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "-reader.theme", "night",
                               "-AppleLanguages", chinese ? "(zh-Hans)" : "(en)",
                               "-AppleLocale", chinese ? "zh_CN" : "en_US"]
        if largest { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launchEnvironment = ["LEAF_UI_TEST_ID": testID, "LEAF_UI_SCENE_GEOMETRY_FIXTURE": "1",
                                 "LEAF_UI_CHAT_MOCK": "1"]
        app.launchEnvironment["LEAF_UI_GOAL_FIXTURE"] = fixture
        app.launchEnvironment["LEAF_UI_GOAL_CLOCK"] = clock
        configure(app)
        app.launch()
        setReaderOrientation(.portrait, app: app)
        registerSceneGeometryCleanup(app: app)
        return app
    }
}
