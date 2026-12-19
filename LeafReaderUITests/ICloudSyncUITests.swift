import XCTest

/// The iCloud screen with a recording that is nowhere, and what Leaf says about removing a book and
/// about books whose files are still in iCloud Drive. Nothing here plays a sound.
final class ICloudSyncUITests: XCTestCase {
    private let sample = "A Field Guide to Slow Days", epub = "The Art of Noticing", pdf = "Notes from the Coast"

    override func tearDown() async throws {
        await MainActor.run { XCUIDevice.shared.orientation = .portrait }
    }

    @MainActor private func launch() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launchEnvironment = ["LEAF_UI_TEST_ID": UUID().uuidString, "LEAF_UI_SYNC_FIXTURE": "1", "LEAF_UI_SYNC_MISSING_RECORDING": "1",
                                 "LEAF_UI_EMPTY_LIBRARY": "1", "LEAF_UI_ZLIB_MOCK": "1", "LEAF_UI_CHAT_MOCK": "1"]
        app.launch()
        XCTAssertTrue(app.buttons["book-\(sample)"].waitForExistence(timeout: 15), "The rest of the library arrives without the recording")
        return app
    }
    @MainActor private func text(containing words: String, _ app: XCUIApplication) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
    }
    @MainActor private func openICloud(_ app: XCUIApplication) {
        app.selectTab("Settings")
        revealSettingsRow(app.buttons["openICloudSync"], app: app)
        app.buttons["openICloudSync"].tap()
        XCTAssertTrue(app.staticTexts["syncStatus"].waitForExistence(timeout: 5))
    }
    @MainActor private func show(_ words: String, _ app: XCUIApplication) {
        let row = text(containing: words, app)
        revealSettingsRow(row, app: app)
        XCTAssertTrue(row.exists, words)
    }

    @MainActor func testTheICloudScreenNamesAMissingRecordingAndSaysWhatSyncs() {
        let app = launch()
        XCTAssertTrue(app.staticTexts["40% read"].exists, "The reading position arrives too")
        openICloud(app)
        XCTAssertEqual(app.staticTexts["syncStatus"].label, "1 recording missing")
        XCTAssertTrue(text(containing: "except for 1 missing voice recording · 3 books · 1 highlight or note", app).exists)
        let row = app.descendants(matching: .any)["syncMissingRecording-\(sample)"].firstMatch
        XCTAssertTrue(row.exists)
        XCTAssertTrue(row.label.contains("0:12 on “A slow day begins before you notice it.”"), row.label)
        capture("iCloud - one missing recording")
        // A repeated sync neither moves the screen nor changes its mind.
        revealSettingsRow(app.buttons["syncNow"], app: app)
        let top = app.buttons["syncNow"].frame.minY
        app.buttons["syncNow"].tap()
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in !app.staticTexts["syncStatus"].exists || app.staticTexts["syncStatus"].label == "1 recording missing" }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 10), .completed)
        XCTAssertEqual(app.buttons["syncNow"].frame.minY, top, accuracy: 1)
        show("Books, covers and voice notes in iCloud Drive", app)
        show("To use another folder, stop syncing", app)
        capture("iCloud - storage and stop syncing")
        show("Highlights, notes and voice recordings", app)
        show("The books-in-a-year goal and the books that count", app)
        show("Reading history, the weekly target, goal reminders", app)
        capture("iCloud - what syncs and what stays")
    }

    /// A library that cannot be read is not an empty one: the screen says that nothing was synced, and why.
    @MainActor func testTheICloudScreenSaysWhyALibraryThatCannotBeReadIsNotSynced() {
        continueAfterFailure = false
        for (language, words) in [("en", "Leaf could not open your library, so it did not sync. Nothing in iCloud Drive was changed. Close Leaf and open it again."),
                                       ("zh-Hans", "Leaf 无法打开你的书库，因此没有同步。iCloud 云盘中的内容没有任何改动。请关闭 Leaf 后重新打开。")] {
            let app = XCUIApplication()
            app.launchArguments = ["--ui-testing", "-AppleLanguages", "(\(language))"]
            app.launchEnvironment = ["LEAF_UI_TEST_ID": UUID().uuidString, "LEAF_UI_SYNC_FIXTURE": "1", "LEAF_UI_UNREADABLE_LIBRARY": "1",
                                     "LEAF_UI_ZLIB_MOCK": "1", "LEAF_UI_CHAT_MOCK": "1"]
            app.launch()
            let alert = app.alerts["Library could not be loaded"]
            XCTAssertTrue(alert.waitForExistence(timeout: 15))
            alert.buttons.firstMatch.tap()
            app.selectTab("Settings")
            revealSettingsRow(app.buttons["openICloudSync"], app: app)
            app.buttons["openICloudSync"].tap()
            XCTAssertTrue(app.staticTexts["syncStatus"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.staticTexts[words].waitForExistence(timeout: 5))
            XCTAssertEqual(app.staticTexts["syncStatus"].label, "Couldn’t sync")
            capture("iCloud - library not readable \(language)")
            app.terminate()
        }
    }

    @MainActor func testStopSyncingMarksBooksNotDownloadedAndSaysHowToGetThemBack() {
        let app = launch()
        removalMessage("This removes the book, its files, voice recordings and portion plan from Leaf on your synced devices", shot: "Remove - syncing", app)
        openICloud(app)
        revealSettingsRow(app.buttons["syncStop"], app: app)
        tapVisibleCentre(of: app.buttons["syncStop"], in: app)
        XCTAssertTrue(text(containing: "stay listed as “Not downloaded”", app).waitForExistence(timeout: 5))
        capture("iCloud - stop syncing")
        app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != %@", "Stop Syncing", "syncStop")).firstMatch.tap()
        XCTAssertTrue(app.buttons["syncStop"].waitForNonExistence(timeout: 5))
        // The status and the folder button are above what was on screen.
        for _ in 0..<4 where !app.buttons["syncChooseFolder"].exists || !app.staticTexts["syncStatus"].exists { app.swipeDown() }
        XCTAssertTrue(app.buttons["syncChooseFolder"].exists)
        XCTAssertEqual(app.staticTexts["syncStatus"].label, "Not set up")
        capture("iCloud - stopped")
        XCTAssertFalse(app.descendants(matching: .any)["syncMissingRecording-\(sample)"].exists)

        app.selectTab("Library")
        for title in [epub, pdf] {
            let book = app.buttons["book-\(title)"]
            revealSettingsRow(book, app: app)
            XCTAssertTrue((book.value as? String ?? "").contains("Not downloaded"), "\(book.value ?? "")")
            capture("Library - \(title) not downloaded")
            tapVisibleCentre(of: book, in: app)
            let alert = app.alerts["“\(title)” is not downloaded"]
            XCTAssertTrue(alert.waitForExistence(timeout: 5), "It says so instead of opening a page that cannot load")
            XCTAssertTrue(alert.staticTexts["Reconnect in Settings › iCloud to download this book. Your place, highlights and notes are kept."].exists)
            capture("Library - opening \(title)")
            alert.buttons["OK"].tap()
            XCTAssertTrue(book.waitForExistence(timeout: 5))
        }
        removalMessage("This removes Leaf’s copy with its reading position, bookmarks, highlights, notes, voice recordings", shot: "Remove - not syncing", app)
        // In the smaller covers the words give way to the symbol.
        chooseCovers("Medium covers", app)
        XCTAssertTrue((app.buttons["book-\(epub)"].value as? String ?? "").contains("Not downloaded"))
        revealSettingsRow(app.buttons["book-\(epub)"], app: app)
        XCTAssertTrue(app.buttons["book-\(pdf)"].exists)
        capture("Library - medium covers not downloaded")
        chooseCovers("Large covers", app)
        let footer = app.descendants(matching: .any)["libraryOfflineFooter"].firstMatch
        revealSettingsRow(footer, app: app)
        XCTAssertEqual(footer.label, "Downloaded books are available offline.")
        capture("Library - footer")
    }

    @MainActor private func chooseCovers(_ title: String, _ app: XCUIApplication) {
        app.buttons["libraryLayout"].tap()
        let item = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5))
        item.tap()
        XCTAssertTrue(item.waitForNonExistence(timeout: 5))
        XCTAssertEqual(app.buttons["libraryLayout"].value as? String, title)
    }
    @MainActor private func removalMessage(_ words: String, shot: String, _ app: XCUIApplication) {
        let book = app.buttons["book-\(sample)"]
        revealSettingsRow(book, app: app)
        pressVisibleCentre(of: book, in: app, duration: 1.2)
        XCTAssertTrue(app.buttons["Remove book"].waitForExistence(timeout: 5))
        app.buttons["Remove book"].tap()
        let alert = app.alerts["Remove \(sample)?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        XCTAssertTrue(text(containing: words, app).exists)
        capture(shot)
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(book.waitForExistence(timeout: 5))
    }
}
