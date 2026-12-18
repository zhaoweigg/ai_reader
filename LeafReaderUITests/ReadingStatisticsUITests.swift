import XCTest

final class ReadingStatisticsUITests: XCTestCase {
    @MainActor func testWeekThursdayAndBookFromBothEntrances() {
        let app = launch(theme: "night")
        openStatistics(app)
        expectText("historyTotal", "2 h 15 min", app: app)
        expectText("historyActiveDays", "on 5 of 7 days", app: app)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "7–13 Dec 2026")).firstMatch.exists)
        XCTAssertTrue(app.staticTexts["Read 1 h 30 min"].exists)
        XCTAssertTrue(app.staticTexts["Listened 45 min"].exists)
        XCTAssertTrue(app.staticTexts["3 highlights saved this week, 1 of them has a note now."].exists)
        XCTAssertTrue(app.staticTexts["No book finished."].exists)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "historyDay-")).count, 7)
        let thursday = app.buttons["historyDay-2026-12-10"]
        XCTAssertEqual(thursday.label, "Thursday 10 December")
        XCTAssertEqual(thursday.value as? String, "20 min · Listened 20 min")
        capture("Night portrait - week and patterned bars")

        tapVisibleCentre(of: thursday, in: app)
        expectText("historySelectedDay", "Thursday 10 December · 20 min", app: app)
        let dayBook = app.buttons["historyDayBook-城南旧事"]
        reveal(dayBook, app: app)
        XCTAssertTrue(dayBook.label.contains("Asked Leaf once"), dayBook.label)
        capture("Night portrait - Thursday and its book")
        tapVisibleCentre(of: dayBook, in: app)
        expectText("historyTotal", "20 min", app: app)
        expectText("historyBookTitle", "城南旧事", app: app)
        assertChatHidden(app)
        back(app, from: "Reading history")

        let ferry = app.buttons["historyWeekBook-Night Ferry"]
        reveal(ferry, app: app)
        XCTAssertTrue(app.buttons["historyWeekBook-城南旧事"].exists)
        tapVisibleCentre(of: ferry, in: app)
        expectText("historyTotal", "1 h 10 min", app: app)
        expectText("historyBookTitle", "Night Ferry", app: app)
        XCTAssertTrue(app.staticTexts["First recorded on 7 Dec. Reading before that was not recorded."].exists)
        capture("Night portrait - one book from This week")
        back(app, from: "Reading history")
        back(app, from: "Reading statistics")

        openBookMenu("Night Ferry", app: app)
        app.buttons["About this book"].tap()
        let history = app.buttons["aboutReadingHistory"]
        reveal(history, app: app)
        tapVisibleCentre(of: history, in: app)
        expectText("historyTotal", "1 h 10 min", app: app)
        expectText("historyBookTitle", "Night Ferry", app: app)
        let resume = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Currently at ")).firstMatch
        XCTAssertEqual(resume.label, "Currently at 64% · 3 highlights")
        assertChatHidden(app)
        capture("Night portrait - one book from About")
    }

    @MainActor func testPauseLeaveOutAndClear() {
        let app = launch(theme: "night")
        app.selectTab("Settings")
        let open = element("openReadingHistory", app: app)
        revealSettingsRow(open, app: app)
        tapVisibleCentre(of: open, in: app)
        expectText("historyReceipt", "Since 7 Dec · 2 h 15 min · 9 questions", app: app)
        capture("Night portrait - Settings receipt and counting")
        let pause = app.buttons["openHistoryPause"]
        reveal(pause, app: app)
        tapVisibleCentre(of: pause, in: app)
        flip(app.switches["historyPaused"], to: "1")
        back(app, from: "Pause reading history")
        let books = app.buttons["openHistoryLeftOut"]
        reveal(books, app: app)
        tapVisibleCentre(of: books, in: app)
        let exclude = app.switches["historyLeftOut-Night Ferry"]
        reveal(exclude, app: app)
        flip(exclude, to: "1")
        let clearBook = app.buttons["historyClearBook-Night Ferry"]
        XCTAssertTrue(clearBook.exists, "Leaving out a book keeps its history.")
        reveal(clearBook, app: app)
        tapVisibleCentre(of: clearBook, in: app)
        let confirmBook = app.buttons.matching(identifier: "confirmBookHistoryClear").firstMatch
        XCTAssertTrue(confirmBook.waitForExistence(timeout: 5))
        confirmBook.tap()
        XCTAssertTrue(clearBook.waitForNonExistence(timeout: 5))
        back(app, from: "Books left out")
        expectText("historyReceipt", "Paused · Since 7 Dec · 1 h 5 min · 4 questions", app: app)

        let clear = app.buttons["historyClear"]
        reveal(clear, app: app)
        tapVisibleCentre(of: clear, in: app)
        let confirm = app.buttons.matching(identifier: "confirmHistoryClear").firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        capture("Night portrait - Confirm clearing reading history")
        let cancel = app.buttons.matching(identifier: "cancelHistoryClear").firstMatch
        if cancel.exists {
            cancel.tap()
        } else {
            // In the compact popover, the system can omit Cancel and dismiss on an outside tap.
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.89, dy: 0.48)).tap()
        }
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))
        expectText("historyReceipt", "Paused · Since 7 Dec · 1 h 5 min · 4 questions", app: app)
        tapVisibleCentre(of: clear, in: app)
        confirm.tap()
        expectText("historyReceipt", "Paused · Since 13 Dec · 0 min", app: app)
        back(app, from: "Reading history")
        app.selectTab("Library")
        openStatistics(app)
        expectText("historyTotal", "0 min", app: app)
        XCTAssertFalse(app.buttons["openAskLeafHistory"].exists)
    }

    @MainActor func testAskLeafBreakdownsAndTokens() {
        let app = launch(theme: "day")
        openStatistics(app)
        openAskLeaf(app)
        expectText("historyTotal", "9 questions", app: app)
        expectText("historyActiveDays", "on 4 of 7 days · 8 answered · 1 stopped", app: app)
        let questionDays = (7...13).map { element("historyQuestionDay-2026-12-\($0)", app: app) }
        XCTAssertEqual(questionDays.compactMap { ($0.value as? String)?.split(separator: " ").first.flatMap { Int($0) } },
                       [2, 0, 0, 1, 0, 4, 2])
        capture("Day portrait - Ask Leaf total and daily questions")
        for (title, count) in [("Night Ferry", 5), ("城南旧事", 4)] {
            let row = element("historyQuestionsByBook-\(title)", app: app)
            reveal(row, app: app)
            XCTAssertTrue(row.label.hasSuffix(String(count)), row.label)
        }
        for (way, count) in [("explain", 3), ("translate", 2), ("summarize", 1), ("ownWords", 2), ("shortcut", 1)] {
            let row = element("historyAsked-\(way)", app: app)
            reveal(row, app: app)
            XCTAssertTrue(row.label.hasSuffix(String(count)), row.label)
        }
        XCTAssertTrue(app.staticTexts["2 of the 9 used Leaf dictation."].exists)
        XCTAssertTrue(app.staticTexts["For 5 of 8 answers, Leaf searched the book or read a passage."].exists)
        XCTAssertTrue(app.staticTexts["1 recap this week, counted apart from your questions."].exists)
        let tokens = element("historyModelTokens", app: app)
        reveal(tokens, app: app)
        XCTAssertFalse(app.staticTexts["claude-haiku-5-5"].exists)
        capture("Day portrait - Ask Leaf activity and tokens collapsed")
        tapVisibleCentre(of: tokens, in: app)
        reveal(app.staticTexts["96K · 7K"], app: app)
        XCTAssertTrue(app.staticTexts["Reported for 19 of 21 model requests."].exists)
        capture("Day portrait - Ask Leaf token disclosure")
        let kept = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "No question or answer text is kept here.")).firstMatch
        reveal(kept, app: app)
        capture("Day portrait - Ask Leaf what is kept")
        assertChatHidden(app)
    }

    /// A week with a recap and no questions keeps its Ask Leaf card, and the page shows only what it has.
    @MainActor func testAWeekWithARecapAndNoQuestionsShowsItsCard() {
        let app = launch(theme: "day", fixture: "recapOnly")
        openStatistics(app)
        let link = app.buttons["openAskLeafHistory"]
        reveal(link, app: app)
        XCTAssertTrue(link.label.contains("1 recap"), link.label)
        XCTAssertFalse(link.label.contains("question"), link.label)
        capture("Day portrait - Ask Leaf card with a recap only")
        tapVisibleCentre(of: link, in: app)
        XCTAssertTrue(app.navigationBars["Ask Leaf"].waitForExistence(timeout: 5))
        expectText("historyTotal", "0 questions", app: app)
        XCTAssertTrue(app.staticTexts["1 recap this week, counted apart from your questions."].exists)
        XCTAssertFalse(app.staticTexts["By book"].exists)
        XCTAssertFalse(app.staticTexts["How you asked"].exists)
        XCTAssertFalse(element("historyModelTokens", app: app).exists)
        capture("Day portrait - Ask Leaf page with a recap only")
    }

    @MainActor func testNoTokensAndIndependentRemovalTicks() {
        let app = launch(theme: "day", fixture: "noTokens")
        openStatistics(app)
        openAskLeaf(app)
        let tokens = element("historyModelTokens", app: app)
        reveal(tokens, app: app)
        tapVisibleCentre(of: tokens, in: app)
        reveal(app.staticTexts["Not reported"], app: app)
        XCTAssertTrue(app.staticTexts["Reported for 0 of 21 model requests."].exists)
        back(app, from: "Ask Leaf")
        back(app, from: "Reading statistics")

        openBookMenu("Night Ferry", app: app)
        app.buttons["Remove book"].tap()
        let history = app.switches["removeBookReadingHistory"]
        let places = app.switches["removeBookReadingPlaces"]
        XCTAssertTrue(history.waitForExistence(timeout: 5))
        XCTAssertEqual(history.value as? String, "1")
        XCTAssertEqual(places.value as? String, "1")
        XCTAssertTrue(app.staticTexts["removeBookMessage"].label.hasPrefix("This removes Leaf’s copy with its reading position, bookmarks, highlights, notes, voice recordings, verdict and portion plan."))
        flip(history, to: "0")
        XCTAssertEqual(places.value as? String, "1")
        capture("Day portrait - Independent removal choices")
        app.buttons["Remove from library"].tap()
        openStatistics(app)
        XCTAssertTrue(app.buttons["historyWeekBook-Night Ferry"].exists, "Keeping history retains it after removing the book.")
    }

    @MainActor func testOffTileOffersReadingHistory() {
        let app = launch(theme: "day", fixture: nil)
        openStatistics(app)
        XCTAssertTrue(app.staticTexts["Includes Ask Leaf questions: how many, how they were asked and which model answered. No question or answer text is copied."].exists)
        XCTAssertTrue(app.staticTexts["It stays on this iPhone and in its backup. It uses no location and is separate from Where I read."].exists)
        XCTAssertTrue(app.staticTexts["Leaf can note how long you read and listen, and in which books, and show you this week."].exists)
        XCTAssertFalse(app.buttons["openAskLeafHistory"].exists)
        capture("Day portrait - Offer to keep a reading history")
        app.buttons["enableHistoryFromStatistics"].tap()
        expectText("historyTotal", "0 min", app: app)
        assertChatHidden(app)
    }

    @MainActor func testBlackLargestTextPortraitAndLandscape() {
        let app = launch(theme: "black", largest: true)
        openStatistics(app)
        expectText("historyTotal", "2 h 15 min", app: app)
        capture("Black largest accessibility text - portrait week")
        let thursday = app.buttons["historyDay-2026-12-10"]
        reveal(thursday, app: app)
        XCTAssertEqual(thursday.label, "Thursday 10 December")
        tapVisibleCentre(of: thursday, in: app)
        reveal(element("historySelectedDay", app: app), app: app)
        capture("Black largest accessibility text - portrait day selection")
        setReaderOrientation(.landscapeLeft, app: app)
        reveal(app.buttons["historyDayBook-城南旧事"], app: app)
        capture("Black largest accessibility text - landscape day selection")
        tapVisibleCentre(of: app.buttons["historyDayBook-城南旧事"], in: app)
        expectText("historyTotal", "20 min", app: app)
        capture("Black largest accessibility text - landscape book")
        assertChatHidden(app)
    }

    @MainActor func testDayLandscapeWeekAndBook() {
        let app = launch(theme: "day")
        openStatistics(app)
        setReaderOrientation(.landscapeLeft, app: app)
        let thursday = app.buttons["historyDay-2026-12-10"]
        reveal(thursday, app: app)
        capture("Day landscape - week and patterned bars")
        tapVisibleCentre(of: thursday, in: app)
        let dayBook = app.buttons["historyDayBook-城南旧事"]
        reveal(dayBook, app: app)
        capture("Day landscape - Thursday detail")
        tapVisibleCentre(of: dayBook, in: app)
        expectText("historyTotal", "20 min", app: app)
        reveal(app.staticTexts["historyTotal"], app: app)
        capture("Day landscape - book for Thursday")
        assertChatHidden(app)
    }

    @MainActor func testThreeRenderedPagesAppearInDayWeekAndBook() throws {
        let fixture = try XCTUnwrap(Bundle(for: ReadingStatisticsUITests.self).url(forResource: "ContentsLocation", withExtension: "epub"))
        let contents = try Data(contentsOf: fixture).base64EncodedString()
        let app = launch(theme: "day", fixture: nil) { app in
            app.launchArguments += ["-reader.scrolling", "NO"]
            app.launchEnvironment["LEAF_UI_CONTENTS_BOOK"] = contents
            app.launchEnvironment["LEAF_UI_CONTENTS_LOCATOR"] = "section:5"
            app.launchEnvironment["LEAF_UI_HISTORY_ON"] = "1"
            app.launchEnvironment["LEAF_UI_HISTORY_CLOCK"] = "12"
            app.launchEnvironment["LEAF_UI_HISTORY_PROBE"] = "1"
        }
        tapVisibleLibraryCard(app.buttons["book-Contents Location"], app: app)
        let book = app.webViews["bookWebView"]
        XCTAssertTrue(book.waitForExistence(timeout: 15))
        XCTAssertTrue(book.staticTexts.firstMatch.waitForExistence(timeout: 10))
        let probe = element("historyProbe", app: app)
        for turn in 0...3 {
            if turn > 0 {
                // Give every settled page enough confirmed time to survive rounding to whole minutes.
                Thread.sleep(forTimeInterval: 2)
                book.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
            }
            let confirmed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                (probe.value as? String)?.split(separator: "\n").contains { $0 == "confirmations \(turn)" } == true
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [confirmed], timeout: 8), .completed, "Expected \(turn) settled turns")
        }
        book.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).tap()
        let close = app.buttons["closeBook"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.tap()
        openStatistics(app)
        let week = app.staticTexts["historyTotal"]
        XCTAssertTrue(week.waitForExistence(timeout: 5))
        let total = week.label
        XCTAssertNotEqual(total, "0 min", "Confirmed reading should contribute to the week")
        let chartDays = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "historyDay-"))
        XCTAssertEqual(chartDays.count, 7)
        let recorded = chartDays.allElementsBoundByIndex.filter { ($0.value as? String)?.contains("Read ") == true }
        XCTAssertEqual(recorded.count, 1)
        let day = try XCTUnwrap(recorded.first)
        XCTAssertEqual(day.value as? String, "\(total) · Read \(total)")
        tapVisibleCentre(of: day, in: app)
        let title = app.staticTexts["historySelectedDay"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertTrue(title.label.hasSuffix(" · " + total), title.label)
        let row = app.buttons["historyWeekBook-Contents Location"]
        reveal(row, app: app)
        XCTAssertTrue(row.label.hasSuffix(total), row.label)
        tapVisibleCentre(of: row, in: app)
        expectText("historyTotal", total, app: app)
        capture("Scaled clock - confirmed pages agree by week, day and book")
        assertChatHidden(app)
    }

    @MainActor private func launch(theme: String, fixture: String? = "week", largest: Bool = false,
                                   configure: (XCUIApplication) -> Void = { _ in }) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "-reader.theme", theme, "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if largest { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launchEnvironment = [
            "LEAF_UI_TEST_ID": UUID().uuidString,
            "LEAF_UI_PLACES_FIXTURE": "1",
            "LEAF_UI_COVER_FIXTURE": "1",
            "LEAF_UI_SCENE_GEOMETRY_FIXTURE": "1",
            "LEAF_UI_CHAT_MOCK": "1"
        ]
        app.launchEnvironment["LEAF_UI_HISTORY_FIXTURE"] = fixture
        configure(app)
        app.launch()
        setReaderOrientation(.portrait, app: app)
        registerSceneGeometryCleanup(app: app)
        return app
    }

    @MainActor private func openStatistics(_ app: XCUIApplication) {
        let tiles = app.scrollViews["libraryTiles"]
        XCTAssertTrue(tiles.waitForExistence(timeout: 10))
        for _ in 0..<5 where visibleFrame(of: tiles, in: app).height < 28 { app.swipeDown() }
        let tile = app.buttons["openReadingStatistics"]
        for _ in 0..<6 where visibleFrame(of: tile, in: app).width < 60 {
            let start = tiles.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.5))
            start.press(forDuration: 0, thenDragTo: tiles.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.5)))
        }
        tapVisibleCentre(of: tile, in: app)
        XCTAssertTrue(app.navigationBars["Reading statistics"].waitForExistence(timeout: 5))
        assertChatHidden(app)
    }

    @MainActor private func openAskLeaf(_ app: XCUIApplication) {
        let link = app.buttons["openAskLeafHistory"]
        reveal(link, app: app)
        XCTAssertTrue(link.label.contains("9 questions · 2 books"), link.label)
        tapVisibleCentre(of: link, in: app)
        XCTAssertTrue(app.navigationBars["Ask Leaf"].waitForExistence(timeout: 5))
        assertChatHidden(app)
    }

    @MainActor private func openBookMenu(_ title: String, app: XCUIApplication) {
        let card = app.buttons["book-\(title)"]
        for _ in 0..<8 where visibleLibraryCardFrame(card, app: app).height < 100 { app.scrollViews.firstMatch.swipeUp() }
        pressVisibleCentre(of: card, in: app, duration: 1.1)
        XCTAssertTrue(app.buttons["About this book"].waitForExistence(timeout: 5))
    }

    @MainActor private func assertChatHidden(_ app: XCUIApplication) {
        XCTAssertFalse(app.buttons["openLibraryChat"].exists)
        XCTAssertFalse(app.buttons["closeReaderChat"].exists)
    }

    @MainActor private func expectText(_ identifier: String, _ label: String, app: XCUIApplication) {
        let text = app.staticTexts[identifier]
        XCTAssertTrue(text.waitForExistence(timeout: 6), identifier)
        XCTAssertEqual(text.label, label)
    }

    @MainActor private func back(_ app: XCUIApplication, from title: String) {
        app.navigationBars[title].buttons.firstMatch.tap()
    }

    @MainActor private func element(_ id: String, app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    @MainActor private func reveal(_ element: XCUIElement, app: XCUIApplication) {
        // Vanishing or overlapped XCUITest hit points on iOS 27 do not describe the visible row.
        for _ in 0..<10 {
            let visible = visibleFrame(of: element, in: app)
            let target = element.exists ? element.frame : .zero
            if !target.isEmpty && visible.height >= min(target.height, 44) && visible.width >= 20 { return }
            let top = app.navigationBars.firstMatch.frame.maxY
            let up = target.isEmpty || target.midY >= top
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.82, dy: up ? 0.76 : 0.38))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.82, dy: up ? 0.38 : 0.76))
            start.press(forDuration: 0, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0)
        }
        capture("Could not reveal \(element.identifier)")
        XCTAssertGreaterThanOrEqual(visibleFrame(of: element, in: app).height, 20, element.identifier)
    }

    @MainActor private func flip(_ toggle: XCUIElement, to value: String) {
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: toggle)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed)
    }
}
