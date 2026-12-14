import XCTest

/// Find cover on About this book: lookups through the stand-in sites of
/// `UITestCoverSearchClient` (never the live ones), Photos through a fixture picture, and the
/// chosen cover on every screen that shows covers.
final class FindCoverUITests: XCTestCase {
    private struct Options: OptionSet {
        let rawValue: Int
        static let aboutBook = Options(rawValue: 1 << 0)     // The Keeper's Log, an EPUB with an ISBN and no art
        static let chineseTXT = Options(rawValue: 1 << 1)    // 城南旧事.txt, no author
        static let series = Options(rawValue: 1 << 2)        // The Keeper's Log as volume 1 of Harbour Tales
        static let places = Options(rawValue: 1 << 3)        // Night Ferry (in progress, with places) and Garden Notes (PDF)
        static let photo = Options(rawValue: 1 << 4)         // Choose from Photos hands over a fixture picture
        static let failOnce = Options(rawValue: 1 << 5)      // Every site fails once, then answers on Retry
        static let offline = Options(rawValue: 1 << 6)       // No site answers
        static let syncedCover = Options(rawValue: 1 << 7)   // A synced sample whose cover was chosen on another device
        static let largestText = Options(rawValue: 1 << 8)
    }

    /// The running app uses the largest text: Find cover's buttons then scroll with the sheet.
    private var largest = false

    @MainActor private func launch(_ options: Options, theme: String? = nil, testID: String = UUID().uuidString) -> XCUIApplication {
        largest = options.contains(.largestText)
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        if options.contains(.largestText) { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        if let theme { app.launchArguments += ["-reader.theme", theme] }
        app.launchEnvironment["LEAF_UI_TEST_ID"] = testID
        app.launchEnvironment["LEAF_UI_CHAT_MOCK"] = "1"
        app.launchEnvironment["LEAF_UI_ZLIB_MOCK"] = "1"
        app.launchEnvironment["LEAF_UI_SCENE_GEOMETRY_FIXTURE"] = "1"
        if options.contains(.aboutBook) {
            let fixture = Bundle(for: FindCoverUITests.self).url(forResource: "AboutBook", withExtension: "epub")!
            app.launchEnvironment["LEAF_UI_CONTENTS_BOOK"] = try! Data(contentsOf: fixture).base64EncodedString()
            app.launchEnvironment["LEAF_UI_CONTENTS_LOCATOR"] = "section:0"
        }
        let flags: [(Options, String)] = [(.chineseTXT, "LEAF_UI_COVER_FIXTURE"), (.series, "LEAF_UI_SERIES_FIXTURE"),
                                          (.places, "LEAF_UI_PLACES_FIXTURE"), (.photo, "LEAF_UI_COVER_PHOTO_FIXTURE"),
                                          (.failOnce, "LEAF_UI_COVER_SEARCH_FAILURE"), (.offline, "LEAF_UI_COVER_OFFLINE")]
        for (option, key) in flags where options.contains(option) { app.launchEnvironment[key] = "1" }
        if options.contains(.syncedCover) {
            app.launchEnvironment["LEAF_UI_SYNC_FIXTURE"] = "1"
            app.launchEnvironment["LEAF_UI_SYNC_COVER"] = "1"
        }
        app.launch()
        XCTAssertTrue(app.buttons["openLibraryChat"].waitForExistence(timeout: 15))
        registerSceneGeometryCleanup(app: app)
        return app
    }

    // MARK: Helpers

    @MainActor private func openAbout(_ title: String, app: XCUIApplication) {
        let card = app.buttons["book-\(title)"]
        for _ in 0..<4 where !card.waitForExistence(timeout: 3) { app.scrollViews.firstMatch.swipeUp() }
        for _ in 0..<6 where visibleLibraryCardFrame(card, app: app).height < 120 { app.scrollViews.firstMatch.swipeUp() }
        pressVisibleCentre(of: card, in: app, duration: 1.2)
        let action = app.buttons["About this book"]
        XCTAssertTrue(action.waitForExistence(timeout: 5), "The book's menu offers About this book")
        action.tap()
        XCTAssertTrue(app.navigationBars["About this book"].waitForExistence(timeout: 5))
    }

    @MainActor private func closeAbout(_ app: XCUIApplication) {
        app.buttons["closeBookAbout"].tap()
        XCTAssertTrue(app.navigationBars["About this book"].waitForNonExistence(timeout: 5))
    }

    @MainActor private func openFindCover(_ app: XCUIApplication, change: Bool) {
        let button = app.buttons[change ? "aboutChangeCover" : "aboutFindCover"]
        XCTAssertTrue(button.waitForExistence(timeout: 10), change ? "A book with art offers Change cover" : "A book without art offers Find cover")
        XCTAssertFalse(app.buttons[change ? "aboutFindCover" : "aboutChangeCover"].exists)
        button.tap()
        XCTAssertTrue(app.buttons["closeFindCover"].waitForExistence(timeout: 5))
    }

    @MainActor private func searchOnline(_ app: XCUIApplication) {
        let search = app.buttons["coverSearchOnline"]
        reveal(search, app: app)
        search.tap()
    }

    @MainActor private func result(_ index: Int, _ app: XCUIApplication) -> XCUIElement { app.buttons["coverResult-\(index)"] }

    @MainActor private func results(_ app: XCUIApplication) -> [String] {
        (0..<6).map { result($0, app) }.filter(\.exists).map(\.label)
    }

    @MainActor private func useCover(_ app: XCUIApplication) {
        let use = app.buttons["coverUse"]
        reveal(use, app: app)
        XCTAssertTrue(use.isEnabled)
        use.tap()
        XCTAssertTrue(app.buttons["closeFindCover"].waitForNonExistence(timeout: 8), "Use cover saves and closes the sheet")
        XCTAssertTrue(app.buttons["aboutChangeCover"].waitForExistence(timeout: 5), "With a cover, About offers the quieter Change cover")
    }

    /// Brings an element fully on screen with short drags.
    @MainActor private func reveal(_ element: XCUIElement, app: XCUIApplication) {
        XCTAssertTrue(element.waitForExistence(timeout: 8), "Missing \(element.identifier)")
        for _ in 0..<12 where visibleFrame(of: element, in: app).height < min(element.frame.height, 30) {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
            start.press(forDuration: 0, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -220)), withVelocity: .default, thenHoldForDuration: 0.1)
        }
    }

    /// Where the sheet's content stops being readable: the top of the pinned bar, or the
    /// window's bottom (less the home indicator) when the buttons scroll at the largest sizes.
    @MainActor private func clearLine(_ app: XCUIApplication) -> CGFloat {
        if largest { return app.windows.firstMatch.frame.maxY - 34 }
        return min(app.buttons["coverUse"].frame.minY, app.buttons["coverChoosePhoto"].frame.minY) - 10
    }

    /// Scrolls the sheet as a reader would until the element sits fully above the bottom bar,
    /// and checks that it does.
    @MainActor private func revealClearOfBar(_ element: XCUIElement, app: XCUIApplication) {
        XCTAssertTrue(element.waitForExistence(timeout: 8), "Missing \(element.identifier)")
        for _ in 0..<12 where element.frame.maxY > clearLine(app) {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
            start.press(forDuration: 0, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -140)), withVelocity: .default, thenHoldForDuration: 0.1)
        }
        let top = app.navigationBars.firstMatch.frame.maxY
        XCTAssertLessThanOrEqual(element.frame.maxY, clearLine(app), "\(element.identifier) scrolls fully clear of the bottom bar")
        XCTAssertGreaterThanOrEqual(element.frame.minY, top, "\(element.identifier) is below the title bar")
    }

    @MainActor private func type(_ text: String, into identifier: String, app: XCUIApplication) {
        let field = app.textFields[identifier].exists ? app.textFields[identifier] : app.descendants(matching: .any)[identifier].textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "Missing field \(identifier)")
        field.tap()
        if let value = field.value as? String, !value.isEmpty, value != field.placeholderValue {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: value.count))
        }
        field.typeText(text)
    }

    // MARK: Cases

    /// An English book with its own ISBN: the ISBN's edition first, labelled an ISBN match;
    /// title and author are sent only for Other editions; other authors, another volume and a
    /// narrow cover are left out. Use cover changes About, Library and the Series page; Cancel
    /// keeps the cover; Remove cover goes back to Leaf's placeholder.
    @MainActor func testAnEnglishBookFindsItsISBNEditionThenOtherEditions() {
        continueAfterFailure = false
        let app = launch([.aboutBook, .series])
        openAbout("The Keeper's Log", app: app)
        XCTAssertEqual(app.descendants(matching: .any)["aboutHeader"].label, "The Keeper's Log, Leaf Fixtures, Not started",
                       "The cover action is its own VoiceOver target, outside the header")
        capture("About, English book without art, Find cover")
        openFindCover(app, change: false)

        let sends = app.descendants(matching: .any)["coverSearchSends"]
        XCTAssertTrue(sends.waitForExistence(timeout: 5))
        XCTAssertTrue(sends.label.contains("Douban and Open Library: the ISBN, 9780306406157"), sends.label)
        XCTAssertTrue(sends.label.contains("If the ISBN finds no cover, Open Library gets the title and author"), sends.label)
        XCTAssertFalse(result(0, app).exists, "Opening the sheet looks nothing up")
        capture("Find cover, English, before searching")

        searchOnline(app)
        XCTAssertTrue(result(0, app).waitForExistence(timeout: 10))
        XCTAssertEqual(results(app), ["The Keeper's Log, Leaf Fixtures, Open Library, 2026, ISBN match"])
        let other = app.buttons["coverOtherEditions"]
        XCTAssertTrue(other.waitForExistence(timeout: 5), "An ISBN hit offers Other editions")
        XCTAssertEqual(app.staticTexts["coverOtherEditionsSends"].label, "Other editions sends the title and author to Open Library.")
        capture("Find cover, English, ISBN match")

        other.tap()
        XCTAssertTrue(result(2, app).waitForExistence(timeout: 10))
        XCTAssertEqual(results(app), ["The Keeper's Log, Leaf Fixtures, Open Library, 2026, ISBN match",
                                      "The Keeper's Log, Leaf Fixtures, Open Library, 2019, Title & author · Edition may differ",
                                      "The Keeper's Log: A Novel, Leaf Fixtures, Open Library, 2022, Title & author · Edition may differ"],
                       "Another author, another volume and a cover under 400 px are left out")
        XCTAssertFalse(other.exists)

        // Cancel keeps the placeholder.
        result(1, app).tap()
        XCTAssertTrue(result(1, app).isSelected)
        XCTAssertEqual(app.descendants(matching: .any)["coverSelectedMatch"].label, "Title & author · Edition may differ")
        app.buttons["closeFindCover"].tap()
        XCTAssertTrue(app.buttons["aboutFindCover"].waitForExistence(timeout: 5), "Cancel keeps the prior cover")

        openFindCover(app, change: false)
        searchOnline(app)
        XCTAssertTrue(result(0, app).waitForExistence(timeout: 10))
        result(0, app).tap()
        XCTAssertEqual(app.descendants(matching: .any)["coverSelectedMatch"].label, "ISBN match")
        capture("Find cover, English, ISBN edition selected")
        useCover(app)
        capture("About, English book with the chosen cover")

        // The Series page shows it.
        app.buttons["aboutViewSeries"].tap()
        XCTAssertTrue(app.staticTexts["seriesPageName"].waitForExistence(timeout: 5))
        capture("Series page, volume 1 with the chosen cover")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        closeAbout(app)
        capture("Library, The Keeper's Log with the chosen cover")

        // Remove cover: the file has no art, so the placeholder returns.
        openAbout("The Keeper's Log", app: app)
        openFindCover(app, change: true)
        let remove = app.buttons["coverRemove"]
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["coverRestoreOriginal"].exists)
        capture("Change cover, chosen cover with Remove cover")
        remove.tap()
        XCTAssertTrue(app.buttons["aboutFindCover"].waitForExistence(timeout: 8), "Remove cover returns the placeholder and Find cover")
    }

    /// A Chinese TXT: the sheet starts with editable fields. With no author, the title alone is
    /// sent and every cover is flagged; adding the author drops the one by someone else.
    @MainActor func testAChineseTXTSearchesByTitleThenWithAnEditedAuthor() {
        continueAfterFailure = false
        let app = launch([.chineseTXT])
        openAbout("城南旧事", app: app)
        openFindCover(app, change: false)
        XCTAssertTrue(app.textFields["coverSearchTitle"].waitForExistence(timeout: 5) || app.descendants(matching: .any)["coverSearchTitle"].exists,
                      "A TXT starts with the search fields open")
        let sends = app.descendants(matching: .any)["coverSearchSends"]
        XCTAssertEqual(sends.label, "Douban and WeRead get the title, “城南旧事”.")
        XCTAssertTrue(app.staticTexts["coverTitleOnlyNote"].exists)
        capture("Find cover, Chinese TXT, title only, before searching")

        searchOnline(app)
        XCTAssertTrue(result(3, app).waitForExistence(timeout: 10))
        let titleOnly = results(app)
        XCTAssertEqual(titleOnly.count, 4, "Up to four covers")
        XCTAssertTrue(titleOnly.allSatisfy { $0.hasSuffix("Title only · May be a different book") }, "\(titleOnly)")
        XCTAssertTrue(app.staticTexts["May be a different book"].exists)
        capture("Find cover, Chinese TXT, title only results")

        // Editing the author is a new search; nothing is sent until Search online.
        app.buttons["coverSearchEdit"].tap()
        type("林海音", into: "coverSearchAuthor", app: app)
        XCTAssertFalse(result(0, app).exists, "Edited words clear the earlier covers")
        XCTAssertEqual(app.descendants(matching: .any)["coverSearchSends"].label, "Douban and WeRead get the title, “城南旧事”; Leaf checks the author itself.")
        app.buttons["coverSearchDone"].tap()
        searchOnline(app)
        XCTAssertTrue(result(3, app).waitForExistence(timeout: 10))
        XCTAssertEqual(results(app), ["城南旧事, 林海音, Douban, 2019, Title & author · Edition may differ",
                                      "城南旧事, 林海音, Douban, 2008, Title & author · Edition may differ",
                                      "城南旧事, 林海音, WeRead, 2020, Title & author · Edition may differ",
                                      "城南旧事（名家导读版）, 林海音, WeRead, Title & author · Edition may differ"],
                       "The cover by another author is dropped")
        result(2, app).tap()
        capture("Find cover, Chinese TXT, WeRead edition selected")
        useCover(app)
        XCTAssertEqual(app.descendants(matching: .any)["aboutHeader"].label.components(separatedBy: ", ").prefix(2).joined(separator: ", "),
                       "城南旧事, Unknown author", "Searching with an author never renames the book")
        capture("About, Chinese TXT with the chosen cover")
    }

    /// Sites that fail say so with Retry while the others' covers stay; with no site answering,
    /// Photos still works.
    @MainActor func testFailedSitesOfferRetryAndPhotosWorkOffline() {
        continueAfterFailure = false
        var app = launch([.chineseTXT, .failOnce], theme: "night")
        openAbout("城南旧事", app: app)
        openFindCover(app, change: false)
        searchOnline(app)
        let douban = app.buttons["coverRetry-douban-title"], weread = app.buttons["coverRetry-weread-title"]
        XCTAssertTrue(douban.waitForExistence(timeout: 10))
        XCTAssertTrue(weread.exists)
        XCTAssertTrue(app.descendants(matching: .any)["coverNoMatches"].exists)
        capture("Find cover, Night, both sites failed")
        revealClearOfBar(douban, app: app)
        douban.tap()
        XCTAssertTrue(result(0, app).waitForExistence(timeout: 10), "Douban answers on Retry")
        XCTAssertTrue(weread.exists, "WeRead can still be retried")
        revealClearOfBar(weread, app: app)
        capture("Find cover, Night, WeRead Retry scrolled clear of the bar")
        weread.tap()
        XCTAssertTrue(result(3, app).waitForExistence(timeout: 10))
        XCTAssertFalse(douban.exists)
        XCTAssertEqual(results(app).filter { $0.contains("Douban") }.count, 3, "Douban's covers stay while WeRead is retried")
        capture("Find cover, Night, after Retry")
        app.terminate()

        app = launch([.aboutBook, .offline, .photo], theme: "night")
        openAbout("The Keeper's Log", app: app)
        openFindCover(app, change: false)
        searchOnline(app)
        XCTAssertTrue(app.descendants(matching: .any)["coverNoMatches"].waitForExistence(timeout: 10))
        for id in ["coverRetry-douban-isbn", "coverRetry-openLibrary-isbn", "coverRetry-openLibrary-title"] {
            XCTAssertTrue(app.buttons[id].exists, "\(id) is offered")
            revealClearOfBar(app.buttons[id], app: app)
        }
        for text in ["Douban didn’t answer.", "Open Library didn’t answer the ISBN search.", "Open Library didn’t answer the title search."] {
            XCTAssertTrue(app.staticTexts[text].exists, "Each failed lookup reads apart: \(text)")
        }
        capture("Find cover, Night, offline, every Retry clear of the bar")
        app.buttons["coverChoosePhoto"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["coverPhotoPreview"].waitForExistence(timeout: 5))
        capture("Find cover, Night, offline with a photo")
        useCover(app)
        openFindCover(app, change: true)
        let current = app.descendants(matching: .any)["coverCurrent"]
        XCTAssertTrue(current.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["From Photos"].exists)
        app.buttons["closeFindCover"].tap()
    }

    /// A cover chosen for a book in progress with places shows on About, Where I read, Continue
    /// reading and the Library; a PDF's first page counts as art, and Restore original brings it back.
    @MainActor func testAChosenCoverShowsEverywhereAndAPDFRestoresItsOriginal() {
        continueAfterFailure = false
        let app = launch([.places, .photo])
        XCTAssertTrue(app.buttons["featuredBook"].waitForExistence(timeout: 15))
        capture("Library before, Night Ferry with its placeholder")
        openAbout("Night Ferry", app: app)
        openFindCover(app, change: false)
        app.buttons["coverChoosePhoto"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["coverPhotoPreview"].waitForExistence(timeout: 5))
        useCover(app)
        capture("About, Night Ferry with the chosen cover")
        let places = app.buttons["aboutWhereIRead"]
        reveal(places, app: app)
        places.tap()
        XCTAssertTrue(app.navigationBars["Where I read"].waitForExistence(timeout: 8) || app.staticTexts["Where I read"].waitForExistence(timeout: 2))
        capture("Where I read, Night Ferry with the chosen cover")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        closeAbout(app)
        XCTAssertTrue(app.buttons["featuredBook"].waitForExistence(timeout: 5))
        capture("Library, Continue reading and grid with the chosen cover")

        // Garden Notes is a PDF: its first page is its art, so it offers Change cover and Restore original.
        openAbout("Garden Notes", app: app)
        openFindCover(app, change: true)
        XCTAssertFalse(app.descendants(matching: .any)["coverCurrent"].exists, "No chosen cover yet")
        app.buttons["coverChoosePhoto"].tap()
        useCover(app)
        openFindCover(app, change: true)
        let restore = app.buttons["coverRestoreOriginal"]
        XCTAssertTrue(restore.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["coverRemove"].exists)
        capture("Change cover, PDF with Restore original")
        restore.tap()
        XCTAssertTrue(app.buttons["closeFindCover"].waitForNonExistence(timeout: 5))
        openFindCover(app, change: true)
        XCTAssertFalse(app.descendants(matching: .any)["coverCurrent"].exists, "Restore original leaves no chosen cover")
        app.buttons["closeFindCover"].tap()
    }

    /// The largest accessibility text in Night: the sheet's search, sends and results stay readable.
    @MainActor func testFindCoverAtTheLargestTextInNight() {
        continueAfterFailure = false
        let app = launch([.aboutBook, .chineseTXT, .largestText], theme: "night")
        openAbout("城南旧事", app: app)
        capture("About, Chinese TXT, Night, largest text")
        openFindCover(app, change: false)
        capture("Find cover, Chinese, Night, largest text, before searching")
        searchOnline(app)
        XCTAssertTrue(result(0, app).waitForExistence(timeout: 10))
        capture("Find cover, Chinese, Night, largest text, results")
        reveal(result(3, app), app: app)
        result(3, app).tap()
        reveal(app.descendants(matching: .any)["coverSelectedMatch"], app: app)
        capture("Find cover, Chinese, Night, largest text, selected")
        app.buttons["closeFindCover"].tap()
        closeAbout(app)

        openAbout("The Keeper's Log", app: app)
        openFindCover(app, change: false)
        capture("Find cover, English, Night, largest text, before searching")
        searchOnline(app)
        XCTAssertTrue(result(0, app).waitForExistence(timeout: 10))
        reveal(app.buttons["coverOtherEditions"], app: app)
        capture("Find cover, English, Night, largest text, ISBN match")
        result(0, app).tap()
        useCover(app)
        capture("About, English, Night, largest text, chosen cover")
    }

    /// At the largest text the buttons scroll with the sheet rather than pinning a bar over half
    /// of it, so every Retry row and both buttons can be read and tapped.
    @MainActor func testRetryRowsAndButtonsAtTheLargestText() {
        continueAfterFailure = false
        var app = launch([.chineseTXT, .failOnce, .largestText])
        openAbout("城南旧事", app: app)
        openFindCover(app, change: false)
        searchOnline(app)
        let douban = app.buttons["coverRetry-douban-title"], weread = app.buttons["coverRetry-weread-title"]
        XCTAssertTrue(douban.waitForExistence(timeout: 10))
        revealClearOfBar(weread, app: app)
        revealClearOfBar(douban, app: app)
        XCTAssertGreaterThan(app.buttons["coverUse"].frame.minY, weread.frame.maxY, "Use cover follows the Retry rows instead of covering them")
        capture("Find cover, largest text, both Retry rows clear")
        douban.tap()
        XCTAssertTrue(result(0, app).waitForExistence(timeout: 10), "Douban answers on Retry")
        revealClearOfBar(weread, app: app)
        capture("Find cover, largest text, WeRead Retry after Douban's covers")
        weread.tap()
        XCTAssertTrue(result(3, app).waitForExistence(timeout: 10))
        XCTAssertFalse(weread.exists)
        app.terminate()

        app = launch([.aboutBook, .offline, .photo, .largestText])
        openAbout("The Keeper's Log", app: app)
        openFindCover(app, change: false)
        searchOnline(app)
        XCTAssertTrue(app.descendants(matching: .any)["coverNoMatches"].waitForExistence(timeout: 10))
        for id in ["coverRetry-douban-isbn", "coverRetry-openLibrary-isbn", "coverRetry-openLibrary-title"] {
            revealClearOfBar(app.buttons[id], app: app)
        }
        capture("Find cover, largest text, offline, every Retry clear")
        let photos = app.buttons["coverChoosePhoto"]
        revealClearOfBar(photos, app: app)
        capture("Find cover, largest text, buttons at the end of the sheet")
        photos.tap()
        XCTAssertTrue(app.descendants(matching: .any)["coverPhotoPreview"].waitForExistence(timeout: 5))
        useCover(app)
    }

    /// A cover chosen on another device arrives with the synced book.
    @MainActor func testACoverChosenOnAnotherDeviceArrivesWithTheBook() {
        continueAfterFailure = false
        let app = launch([.syncedCover])
        openAbout("A Field Guide to Slow Days", app: app)
        openFindCover(app, change: true)
        XCTAssertTrue(app.descendants(matching: .any)["coverCurrent"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["From Photos"].exists)
        XCTAssertTrue(app.buttons["coverRemove"].exists, "A TXT has no art of its own to restore")
        capture("Change cover, synced cover from another device")
        app.buttons["closeFindCover"].tap()
        closeAbout(app)
        capture("Library, synced book with its chosen cover")
    }
}
