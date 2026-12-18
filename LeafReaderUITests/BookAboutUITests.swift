import XCTest

/// About this book in Library: the book's own description, attributed scores with how they
/// were matched, and for a finished book a private verdict with one favorite passage.
final class BookAboutUITests: XCTestCase {
    @MainActor private func launch(finishedFixture: Bool = false, reviewsFailure: Bool = false, largeType: Bool = false,
                                   theme: String? = nil, testID: String = UUID().uuidString,
                                   sharePasteProbe: Bool = false, onDiscover: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        if largeType { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityM"] }
        if let theme { app.launchArguments += ["-reader.theme", theme] }
        app.launchEnvironment["LEAF_UI_TEST_ID"] = testID
        app.launchEnvironment["LEAF_UI_CHAT_MOCK"] = "1"
        app.launchEnvironment["LEAF_UI_ZLIB_MOCK"] = "1"
        app.launchEnvironment["LEAF_UI_SCENE_GEOMETRY_FIXTURE"] = "1"
        if finishedFixture {
            let fixture = Bundle(for: BookAboutUITests.self).url(forResource: "AboutBook", withExtension: "epub")!
            app.launchEnvironment["LEAF_UI_CONTENTS_BOOK"] = try! Data(contentsOf: fixture).base64EncodedString()
            app.launchEnvironment["LEAF_UI_CONTENTS_LOCATOR"] = "section:0"
            app.launchEnvironment["LEAF_UI_ABOUT_FINISHED"] = "1"
        }
        if reviewsFailure { app.launchEnvironment["LEAF_UI_BOOK_REVIEWS_FAILURE"] = "1" }
        if onDiscover {
            app.launchEnvironment["LEAF_UI_BESTSELLERS_MOCK"] = "1"
            app.launchEnvironment["LEAF_UI_BESTSELLERS_ABOUT_BOOK"] = "1"
        }
        if sharePasteProbe { app.launchEnvironment["LEAF_UI_BOOK_SHARE_PASTE_PROBE"] = "1" }
        app.launch()
        XCTAssertTrue(app.buttons["openLibraryChat"].waitForExistence(timeout: 10))
        registerSceneGeometryCleanup(app: app)
        return app
    }

    @MainActor private func chatInput(_ app: XCUIApplication) -> XCUIElement {
        app.textFields["readerChatInput"].exists ? app.textFields["readerChatInput"] : app.textViews["readerChatInput"]
    }

    /// Long-presses a Library card and chooses About this book from its menu.
    @MainActor private func openAbout(_ title: String, app: XCUIApplication) {
        let card = app.buttons["book-\(title)"]
        for _ in 0..<4 where !card.waitForExistence(timeout: 3) { app.scrollViews.firstMatch.swipeUp() }
        for _ in 0..<6 where visibleLibraryCardFrame(card, app: app).height < 120 { app.scrollViews.firstMatch.swipeUp() }
        pressVisibleCentre(of: card, in: app, duration: 1.2)
        let action = app.buttons["About this book"]
        XCTAssertTrue(action.waitForExistence(timeout: 5), "The book's menu offers About this book")
        action.tap()
        XCTAssertTrue(app.otherElements["bookAbout"].waitForExistence(timeout: 5) || app.scrollViews["bookAbout"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.navigationBars["About this book"].waitForExistence(timeout: 5))
    }

    @MainActor private func closeAbout(_ app: XCUIApplication) {
        app.buttons["closeBookAbout"].tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.navigationBars["About this book"])
        waitForExpectations(timeout: 5)
    }

    /// Scrolls the sheet until `element` is fully visible below its navigation bar.
    @MainActor private func reveal(_ element: XCUIElement, app: XCUIApplication) {
        XCTAssertTrue(element.waitForExistence(timeout: 8), "Missing \(element.identifier)")
        let sheet = app.scrollViews.firstMatch
        for _ in 0..<8 where visibleFrame(of: element, in: app).height < min(element.frame.height, 30) {
            let start = sheet.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
            start.press(forDuration: 0, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -220)), withVelocity: .default, thenHoldForDuration: 0.1)
        }
    }

    /// Scrolls Discover, or a book page on it, until `element` is in the middle of the screen.
    /// The drags stay there too: a book already in the library has a tall footer, which does not scroll.
    @MainActor private func revealOnDiscover(_ element: XCUIElement, app: XCUIApplication) {
        XCTAssertTrue(element.waitForExistence(timeout: 10), "Missing \(element.identifier)")
        let top = app.frame.height * 0.16, bottom = app.frame.height * 0.74
        for _ in 0..<10 {
            let middle = element.frame.midY
            if middle > top, middle < bottom { return }
            let up = middle >= bottom
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? 0.65 : 0.3))
            start.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? 0.3 : 0.65)),
                        withVelocity: .slow, thenHoldForDuration: 0.15)
        }
        capture("\(element.identifier) out of view")
        XCTFail("\(element.identifier) at \(element.frame) is not in view")
    }

    @MainActor func testAboutAFinishedBookShowsItsDescriptionAndScoresAndKeepsAPrivateVerdict() {
        continueAfterFailure = false
        let testID = UUID().uuidString
        var app = launch(finishedFixture: true, testID: testID)

        // A Library chat draft survives About being opened, closed and reopened.
        app.buttons["openLibraryChat"].tap()
        XCTAssertTrue(chatInput(app).waitForExistence(timeout: 5))
        chatInput(app).tap(); chatInput(app).typeText("Keep this Library draft")
        app.buttons["closeReaderChat"].tap()

        openAbout("The Keeper's Log", app: app)
        XCTAssertEqual(app.descendants(matching: .any)["aboutHeader"].label, "The Keeper's Log, Leaf Fixtures, Finished")
        let description = app.staticTexts["aboutDescription"]
        XCTAssertTrue(description.waitForExistence(timeout: 10))
        XCTAssertTrue(description.label.hasPrefix("A lighthouse keeper’s daughter"), description.label)
        XCTAssertEqual(app.staticTexts["aboutDescriptionSource"].label, "From the book’s own file")
        let collapsed = description.frame.height
        let more = app.buttons["aboutDescriptionMore"]
        XCTAssertEqual(more.label, "Show the whole description")
        more.tap()
        expectation(for: NSPredicate { _, _ in description.frame.height > collapsed + 40 }, evaluatedWith: description)
        waitForExpectations(timeout: 3)
        XCTAssertEqual(more.label, "Show less of the description")
        capture("About finished book, description expanded, portrait")
        more.tap()

        // Scores carry their site and how they were matched; reviews and critics stay out.
        let rating = app.descendants(matching: .any)["bookRating-openLibrary"]
        reveal(rating, app: app)
        XCTAssertTrue(rating.label.hasPrefix("Open Library, 4.3 out of 5"), rating.label)
        XCTAssertTrue(app.descendants(matching: .any)["aboutScoresMatch"].label.contains("Matched by this edition’s ISBN, 9780306406157"))
        XCTAssertFalse(app.staticTexts["A quiet, generous novel about paying attention."].exists, "Critics' reviews are not shown")
        XCTAssertFalse(app.descendants(matching: .any)["bookReaderReview-0"].exists, "Reader reviews are not shown")

        // The verdict and the favorite passage.
        let verdict = app.textFields["verdictText"].exists ? app.textFields["verdictText"] : app.textViews["verdictText"]
        reveal(verdict, app: app)
        XCTAssertEqual(verdict.label, "My verdict")
        XCTAssertTrue(app.staticTexts["verdictPrivacy"].label.hasPrefix("Private."))
        verdict.tap(); verdict.typeText("Slow, then unforgettable.")
        let choose = app.buttons["chooseVerdictPassage"]
        reveal(choose, app: app)
        XCTAssertEqual(choose.label, "Choose a favorite passage")
        choose.tap()
        let option = app.buttons["Calling to each other across the shining mud."]
        XCTAssertTrue(option.waitForExistence(timeout: 5))
        option.tap()
        let passage = app.descendants(matching: .any)["verdictPassage"]
        XCTAssertTrue(passage.waitForExistence(timeout: 5))
        XCTAssertEqual(passage.label, "Favorite passage: Calling to each other across the shining mud., Chapter Three")
        XCTAssertEqual(choose.label, "Change the favorite passage")
        reveal(passage, app: app)
        capture("About finished book, verdict and favorite passage, portrait")

        // Close, reopen: the verdict and passage are kept.
        closeAbout(app)
        openAbout("The Keeper's Log", app: app)
        let reopened = app.textFields["verdictText"].exists ? app.textFields["verdictText"] : app.textViews["verdictText"]
        reveal(reopened, app: app)
        XCTAssertEqual(reopened.value as? String, "Slow, then unforgettable.")
        XCTAssertTrue(app.descendants(matching: .any)["verdictPassage"].exists)

        setReaderOrientation(.landscapeLeft, app: app)
        reveal(app.descendants(matching: .any)["verdictPassage"], app: app)
        XCTAssertEqual((app.textFields["verdictText"].exists ? app.textFields["verdictText"] : app.textViews["verdictText"]).value as? String,
                       "Slow, then unforgettable.")
        capture("About finished book, verdict, landscape")
        setReaderOrientation(.portrait, app: app)
        closeAbout(app)

        app.buttons["openLibraryChat"].tap()
        XCTAssertEqual(chatInput(app).value as? String, "Keep this Library draft", "About does not disturb the Library chat draft")
        app.buttons["closeReaderChat"].tap()

        // The verdict was saved with the book: it is there after a relaunch.
        app.terminate()
        app = launch(finishedFixture: true, testID: testID)
        openAbout("The Keeper's Log", app: app)
        let relaunched = app.textFields["verdictText"].exists ? app.textFields["verdictText"] : app.textViews["verdictText"]
        reveal(relaunched, app: app)
        XCTAssertEqual(relaunched.value as? String, "Slow, then unforgettable.")
        XCTAssertTrue(app.descendants(matching: .any)["verdictPassage"].exists)
    }

    /// Bring Library controls into reach without overshooting the header or lazy grid.
    @MainActor private func revealInLibrary(_ element: XCUIElement, app: XCUIApplication, minimum: CGFloat = 28) {
        for _ in 0..<10 {
            if element.exists, visibleFrame(of: element, in: app).height >= minimum { return }
            let above = element.exists && element.frame.midY < app.frame.height * 0.3
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.54, dy: above ? 0.28 : 0.56))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: above ? 145 : -145)),
                        withVelocity: .slow, thenHoldForDuration: 0.1)
        }
    }

    @MainActor func testLibraryHiddenMatchCountAndShare() {
        continueAfterFailure = false
        let app = launch()
        let tabs = app.segmentedControls["libraryFilter"]
        let favorites = tabs.buttons["Favorites"]
        revealInLibrary(favorites, app: app)
        tapVisibleCentre(of: favorites, in: app)
        let search = app.textFields["librarySearch"]
        revealInLibrary(search, app: app)
        tapVisibleCentre(of: search, in: app)
        search.typeText("The Art of Noticing")
        let hidden = app.staticTexts["libraryHiddenMatch"]
        XCTAssertTrue(hidden.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["librarySearchZLibrary"].exists)
        XCTAssertFalse(app.buttons["librarySearchMatch-sample"].exists)
        let count = app.descendants(matching: .any)["libraryBookCount"].firstMatch
        XCTAssertEqual(count.label, "0 books shown")
        revealInLibrary(hidden, app: app)
        capture("Library search with a match hidden by Favorites")
        let all = tabs.buttons["All books"]
        revealInLibrary(all, app: app)
        tapVisibleCentre(of: all, in: app)
        XCTAssertTrue(hidden.waitForNonExistence(timeout: 5))
        XCTAssertEqual(count.label, "1 book shown")
        let card = app.buttons["book-The Art of Noticing"]
        revealInLibrary(card, app: app, minimum: 90)
        pressVisibleCentre(of: card, in: app, duration: 1.2)
        let share = app.buttons["Share book"]
        XCTAssertTrue(share.waitForExistence(timeout: 5))
        share.tap()
        let sheet = app.otherElements["ActivityListView"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 8), "Share opens the system share sheet")
        let caption = sheet.otherElements["LP.CaptionBar.TopCaption"]
        XCTAssertTrue(caption.waitForExistence(timeout: 5))
        // The system can display the EPUB's metadata title instead of its filename.
        XCTAssertTrue(["The Art of Noticing", "The Art of Noticing.epub"].contains(caption.label))
        capture("Library system share sheet with the readable EPUB title")
    }

    @MainActor func testNativeEPUBShareActions() throws {
        continueAfterFailure = false
        let checksCopiedFile = ProcessInfo.processInfo.environment["LEAF_EXPECT_READABLE_BOOK_SHARE"] == "1"
        let app = launch(sharePasteProbe: checksCopiedFile)
        let card = app.buttons["book-The Art of Noticing"]
        revealInLibrary(card, app: app, minimum: 90)
        pressVisibleCentre(of: card, in: app, duration: 1.2)
        let share = app.buttons["Share book"]
        XCTAssertTrue(share.waitForExistence(timeout: 5))
        share.tap()
        let sheet = app.otherElements["ActivityListView"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 8))
        XCTAssertTrue(sheet.staticTexts["Save to Files"].waitForExistence(timeout: 5))
        let caption = sheet.otherElements["LP.CaptionBar.TopCaption"]
        XCTAssertTrue(caption.waitForExistence(timeout: 5))
        let controls = sheet.cells.allElementsBoundByIndex + sheet.buttons.allElementsBoundByIndex
        let actions = Set(controls.map(\.label).filter { !$0.isEmpty }).sorted()
        let details: [String: Any] = [
            "caption": caption.label, "actions": actions,
            "sheetTop": sheet.frame.minY, "sheetHeight": sheet.frame.height, "windowHeight": app.frame.height,
        ]
        let evidence = XCTAttachment(data: try JSONSerialization.data(withJSONObject: details, options: [.prettyPrinted, .sortedKeys]),
                                     uniformTypeIdentifier: "public.json")
        evidence.name = "Native EPUB share actions"
        evidence.lifetime = .keepAlways
        add(evidence)
        capture("Native EPUB share sheet")
        if checksCopiedFile {
            XCTAssertTrue(["The Art of Noticing", "The Art of Noticing.epub"].contains(caption.label))
            let mainActions: Set<String> = ["Copy", "Leaf", "More", "Save to Files", "Siri"]
            XCTAssertTrue(mainActions.isSubset(of: Set(actions)), "Missing share actions: \(mainActions.subtracting(actions))")

            sheet.staticTexts["Save to Files"].tap()
            let filesCancel = app.buttons["Cancel"].firstMatch
            XCTAssertTrue(filesCancel.waitForExistence(timeout: 10))
            filesCancel.tap()
            XCTAssertTrue(sheet.waitForExistence(timeout: 8), "Cancelling Save to Files returns to the share sheet")
            capture("EPUB share options after cancelling Save to Files")
            let copy = sheet.cells.matching(NSPredicate(format: "label == %@", "Copy")).firstMatch
            XCTAssertTrue(copy.waitForExistence(timeout: 5))
            copy.tap()
            XCTAssertTrue(sheet.waitForNonExistence(timeout: 8), "Copy closes the share sheet")

            let paste = app.descendants(matching: .any)["sharePasteEPUB"].firstMatch
            XCTAssertTrue(paste.waitForExistence(timeout: 5))
            paste.tap()
            let result = app.staticTexts["sharePasteResult"]
            expectation(for: NSPredicate(format: "label == %@", "EPUB bytes match"), evaluatedWith: result)
            waitForExpectations(timeout: 8)
            capture("Pasted EPUB matches the original bytes")
            return
        }
        let close = sheet.buttons["Close"]
        if close.exists { close.tap() }
        else {
            sheet.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08))
                .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.99)))
        }
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 8))
    }

    @MainActor func testAutomaticLookupDisclosureWithAFailedRatingAtLargeText() {
        continueAfterFailure = false
        let app = launch(reviewsFailure: true, largeType: true, theme: "night")
        let card = app.buttons["book-The Art of Noticing"]
        revealInLibrary(card, app: app, minimum: 90)
        openAbout("The Art of Noticing", app: app)
        let disclosure = app.staticTexts["aboutScoresDisclosure"]
        reveal(disclosure, app: app)
        XCTAssertTrue(disclosure.label.contains("Open Library, 豆瓣 and 微信读书"))
        capture("About automatic score lookup disclosure, large text, Night")
        let unavailable = app.staticTexts["aboutScoresUnavailable"]
        reveal(unavailable, app: app)
        XCTAssertEqual(unavailable.label, "Open Library didn’t answer this time.")
        let retry = app.buttons["retryAboutScores"]
        reveal(retry, app: app)
        tapVisibleCentre(of: retry, in: app)
        let rating = app.descendants(matching: .any)["bookRating-openLibrary"]
        reveal(rating, app: app)
        capture("About rating after retry, large text, Night")
    }

    /// The same book on both pages: only Discover asks The New York Times, so only Discover
    /// can say that it did not answer, and Discover still has its links when About came first.
    @MainActor func testTheTimesIsDiscoversAloneForABookOpenedOnBothPages() {
        continueAfterFailure = false
        let app = launch(finishedFixture: true, reviewsFailure: true, onDiscover: true)
        openAbout("The Keeper's Log", app: app)
        let unavailable = app.staticTexts["aboutScoresUnavailable"]
        reveal(unavailable, app: app)
        XCTAssertEqual(unavailable.label, "Open Library didn’t answer this time.")
        let retry = app.buttons["retryAboutScores"]
        reveal(retry, app: app); retry.leafTapVisible(in: app)
        let rating = app.descendants(matching: .any)["bookRating-openLibrary"]
        XCTAssertTrue(rating.waitForExistence(timeout: 10)); reveal(rating, app: app)
        closeAbout(app)

        // Discover shows the kept score and asks the Times, which fails the first time.
        app.selectTab("Discover")
        app.leafChooseDiscoverList("indie")
        let row = app.buttons["bestsellerBook-indie-nonfiction-1"]
        XCTAssertTrue(row.waitForExistence(timeout: 10)); revealOnDiscover(row, app: app); row.leafTapVisible(in: app)
        XCTAssertTrue(app.staticTexts["bestsellerDetailTitle"].waitForExistence(timeout: 8))
        XCTAssertEqual(app.staticTexts["bestsellerDetailTitle"].label, "The Keeper's Log")
        let failed = app.staticTexts["bookReviewsUnavailable"]
        revealOnDiscover(failed, app: app)
        XCTAssertEqual(failed.label, "The New York Times didn’t answer this time.")
        XCTAssertTrue(app.descendants(matching: .any)["bookRating-openLibrary"].exists)
        capture("Discover page: the Times did not answer")

        // About this book says nothing of it.
        app.selectTab("Library")
        openAbout("The Keeper's Log", app: app)
        reveal(rating, app: app); reveal(app.descendants(matching: .any)["aboutScoresMatch"], app: app)
        XCTAssertFalse(unavailable.exists); XCTAssertFalse(retry.exists)
        capture("About this book: no word of the Times")
        closeAbout(app)

        // Try again on Discover brings the link.
        app.selectTab("Discover")
        let again = app.buttons["retryBookReviews"]
        revealOnDiscover(again, app: app); again.leafTapVisible(in: app)
        let critic = app.descendants(matching: .any).matching(identifier: "bookCriticReview-0").firstMatch
        XCTAssertTrue(critic.waitForExistence(timeout: 10)); revealOnDiscover(critic, app: app)
        XCTAssertTrue(critic.label.contains("The New York Times"), critic.label)
        capture("Discover page: the Times link")
    }

    @MainActor func testAboutSaysWhatIsMissingAndOffersNoVerdictBeforeTheEndAtLargeTextInNight() {
        continueAfterFailure = false
        let app = launch(reviewsFailure: true, largeType: true, theme: "night")

        // A plain-text sample: no description, and no site knows it.
        openAbout("A Field Guide to Slow Days", app: app)
        let missing = app.staticTexts["aboutDescriptionMissing"]
        XCTAssertTrue(missing.waitForExistence(timeout: 10))
        XCTAssertEqual(missing.label, "This book’s file carries no description.")
        let empty = app.staticTexts["aboutScoresEmpty"]
        reveal(empty, app: app)
        XCTAssertEqual(empty.label, "No site has scores for this title and author.")
        XCTAssertFalse(app.descendants(matching: .any)["verdictSection"].exists, "An unfinished book offers no verdict")
        capture("About with no description or scores, large text, Night")
        closeAbout(app)

        // A site that does not answer says so and can be asked again; a title match says it may be another edition.
        openAbout("The Art of Noticing", app: app)
        let unavailable = app.staticTexts["aboutScoresUnavailable"]
        reveal(unavailable, app: app)
        XCTAssertEqual(unavailable.label, "Open Library didn’t answer this time.")
        capture("About with a site that did not answer, large text, Night")
        let retry = app.buttons["retryAboutScores"]
        reveal(retry, app: app)
        retry.tap()
        let rating = app.descendants(matching: .any)["bookRating-openLibrary"]
        XCTAssertTrue(rating.waitForExistence(timeout: 10))
        let match = app.descendants(matching: .any)["aboutScoresMatch"]
        reveal(match, app: app)
        XCTAssertTrue(match.label.contains("Matched by title and author only"), match.label)
        XCTAssertFalse(app.descendants(matching: .any)["verdictSection"].exists)
        capture("About with title-matched scores, large text, Night")
    }
}
