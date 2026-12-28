import XCTest

final class FeatureGuideUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testBrowseDayAndOpenDestination() throws {
        let app = try launch(geometry: true)
        registerSceneGeometryCleanup(app: app)
        enterGuide(app)
        XCTAssertTrue(element("guide-search", in: app).isHittable)
        XCTAssertEqual(element("guide-new-history.recording", in: app).value as? String, "Added in 1.10.0")
        XCTAssertTrue(element("guide-area-overview", in: app).isHittable)
        attachScreenshot("guide-home-day")

        element("guide-area-overview", in: app).tap()
        XCTAssertTrue(app.staticTexts["Overview"].exists)
        XCTAssertTrue(element("guide-entry-places.setup", in: app).isHittable)
        back(app)

        let area = element("guide-area-history", in: app)
        XCTAssertEqual(area.value as? String, "2 entries")
        area.tap()
        XCTAssertTrue(app.staticTexts["Reading statistics"].exists)
        attachScreenshot("guide-area-day")
        element("guide-entry-history.recording", in: app).tap()
        XCTAssertEqual(element("guide-entry-title", in: app).label, "Reading history")
        XCTAssertTrue(app.staticTexts["Where"].exists)
        XCTAssertTrue(app.staticTexts["Default"].exists)
        XCTAssertTrue(app.staticTexts["Kept"].exists)
        attachScreenshot("guide-entry-day")

        let open = element("guide-open-history", in: app)
        scrollTo(open, in: app)
        XCTAssertEqual(open.label, "Open Reading history")
        open.tap()
        assertHistoryDestination(in: app)
        back(app)
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        back(app)
        XCTAssertTrue(element("guide-entry-history.recording", in: app).isHittable)

        setReaderOrientation(.landscapeLeft, app: app)
        XCTAssertTrue(element("guide-entry-history.recording", in: app).isHittable)
        attachScreenshot("guide-area-day-landscape")
    }

    func testSearchBackSwipeBackAndOpenKeepTheScrolledResult() throws {
        let app = try launch(longResults: true)
        enterGuide(app)
        let field = app.textFields["guide-search"]
        field.tap()
        field.typeText("reading history\n")

        let top = element("guide-result-history.recording", in: app)
        XCTAssertTrue(top.isHittable)
        let targetID = "guide-result-history.scrolling-12"
        let row = element(targetID, in: app)
        scrollTo(row, in: app)
        XCTAssertFalse(top.isHittable)
        let originalY = row.frame.midY
        attachScreenshot("guide-search-scrolled-day")
        row.tap()
        XCTAssertEqual(element("guide-entry-title", in: app).label, "Reading history, example 12")

        let open = element("guide-open-history", in: app)
        scrollTo(open, in: app)
        open.tap()
        assertHistoryDestination(in: app)
        back(app)
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        back(app)
        XCTAssertEqual(field.value as? String, "reading history")
        XCTAssertTrue(row.isHittable)
        XCTAssertEqual(row.frame.midY, originalY, accuracy: 8)

        row.tap()
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.45))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.82, dy: 0.45))
        start.press(forDuration: 0.05, thenDragTo: end)
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(row.isHittable)
        XCTAssertEqual(row.frame.midY, originalY, accuracy: 8)
    }

    func testChineseSearchNoResultsClearAndFreshSessionWithoutWritesOrRequests() throws {
        let app = try launch(probes: true)
        enterGuide(app)
        let field = app.textFields["guide-search"]
        field.tap()
        field.typeText("朗读")
        let listen = element("guide-result-listen.start", in: app)
        XCTAssertTrue(listen.isHittable)
        attachScreenshot("guide-search-chinese-keyboard-day")
        listen.tap()
        back(app)
        XCTAssertEqual(field.value as? String, "朗读")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))

        element("guide-search-reset", in: app).tap()
        field.typeText("guide-proof-pelican-483\n")
        let clear = element("guide-clear-no-results", in: app)
        XCTAssertTrue(clear.isHittable)
        XCTAssertTrue(element("guide-area-overview", in: app).isHittable)
        attachScreenshot("guide-search-empty-day")
        clear.tap()
        XCTAssertTrue(element("guide-new-goals.setup", in: app).isHittable)
        field.tap()
        field.typeText("guide-proof-pelican-483\n")
        back(app)

        app.buttons["Help with Reading history"].tap()
        XCTAssertEqual(element("guide-entry-title", in: app).label, "Reading history")
        XCTAssertFalse(element("guide-open-history", in: app).exists)
        attachScreenshot("guide-help-day")
        app.buttons["Done"].tap()

        enterGuide(app)
        XCTAssertEqual(field.value as? String, "Search the guide")
        element("guide-area-history", in: app).tap()
        back(app)
        let search = app.textFields["guide-search"]
        search.tap()
        search.typeText("icloud\n")
        element("guide-result-sync.icloud", in: app).tap()
        let detail = app.buttons.containing(.staticText, identifier: "More detail").firstMatch
        scrollTo(detail, in: app)
        detail.tap()
        let detailValue = app.staticTexts["A longer value that wraps as the screen narrows or as Dynamic Type grows."]
        scrollTo(detailValue, in: app)
        attachScreenshot("guide-disclosure-day")
        back(app)
        back(app)
        app.buttons["Check isolation"].tap()
        let proof = app.staticTexts["Requests: 0; stores match: true; trap confirmed: true"]
        XCTAssertTrue(proof.waitForExistence(timeout: 6), element("guide-probe-result", in: app).label)

        app.terminate()
        app.launch()
        enterGuide(app)
        XCTAssertEqual(field.value as? String, "Search the guide")
        XCTAssertFalse(clear.exists)
    }

    func testNightAndLargestTextWithReadOnlyRelatedHelp() throws {
        let app = try launch(theme: "night", largeText: true)
        enterGuide(app)
        let field = app.textFields["guide-search"]
        XCTAssertTrue(field.isHittable)
        attachScreenshot("guide-home-night-ax5")
        field.tap()
        field.typeText("阅读时间\n")
        let result = element("guide-result-history.recording", in: app)
        XCTAssertTrue(result.isHittable)
        XCTAssertTrue(result.label.contains("Reading statistics"))
        XCTAssertTrue(result.label.contains("Reading history"))
        XCTAssertTrue(result.label.contains("Reading history is a test fixture."))
        attachScreenshot("guide-search-night-ax5")
        result.tap()
        let whereLine = app.staticTexts["Where"]
        scrollTo(whereLine, in: app)
        XCTAssertTrue(whereLine.isHittable)
        attachScreenshot("guide-entry-night-ax5")
        back(app)
        back(app)

        app.buttons["Help with Reading history"].tap()
        let done = app.buttons["Done"]
        XCTAssertTrue(done.isHittable)
        XCTAssertFalse(element("guide-open-history", in: app).exists)
        XCTAssertLessThan(done.frame.minY, app.frame.height * 0.2, "Accessibility help starts near the top of the screen")
        attachScreenshot("guide-help-night-ax5")
        let related = element("guide-related-history.explanation", in: app)
        scrollTo(related, in: app, attempts: 12)
        related.tap()
        XCTAssertEqual(element("guide-entry-title", in: app).label, "Counting time")
        XCTAssertTrue(done.isHittable)
        done.tap()
        XCTAssertTrue(app.buttons["Help with Reading history"].isHittable)
    }

    /// The guide as it ships: both Chinese examples, then the longest privacy pages from top to bottom.
    func testShippedGuideFindsChineseWordsAndShowsLongPages() throws {
        let app = try launch(shipped: true)
        enterGuide(app)
        // Which features are new changes with the releases.
        let newest = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'guide-new-'")).firstMatch
        XCTAssertTrue(newest.waitForExistence(timeout: 5))
        XCTAssertTrue((newest.value as? String)?.hasPrefix("Added in 1.") == true, newest.debugDescription)
        attachScreenshot("shipped-home-day")
        let field = app.textFields["guide-search"]
        for (query, id) in [("朗读", "listen.start"), ("阅读时间", "history.recording")] {
            field.tap()
            field.typeText(query + "\n")
            XCTAssertTrue(element("guide-result-\(id)", in: app).isHittable, query)
            attachScreenshot("shipped-search-\(id)")
            element("guide-search-reset", in: app).tap()
        }
        for (query, id, title) in [
            ("what leaves the device", "overview.privacy", "What leaves the device"),
            ("what syncs", "sync.items", "What syncs"),
            ("remind me to read", "goals.reminder", "Reminder"),
        ] {
            field.tap()
            field.typeText(query + "\n")
            let row = element("guide-result-\(id)", in: app)
            scrollTo(row, in: app)
            row.tap()
            XCTAssertEqual(element("guide-entry-title", in: app).label, title)
            XCTAssertEqual(app.staticTexts["Sent"].exists, id != "goals.reminder", "\(id) lists what it sends")
            readThrough(id, in: app)
            back(app)
            element("guide-search-reset", in: app).tap()
        }
    }

    func testShippedGuideAtLargestTextInNight() throws {
        let app = try launch(theme: "night", largeText: true, shipped: true)
        enterGuide(app)
        let field = app.textFields["guide-search"]
        field.tap()
        field.typeText("朗读\n")
        attachScreenshot("shipped-search-night-ax5")
        let row = element("guide-result-listen.start", in: app)
        scrollTo(row, in: app)
        row.tap()
        XCTAssertEqual(element("guide-entry-title", in: app).label, "Listen")
        readThrough("listen.start-ax5", in: app)
    }

    @MainActor
    func testPositionAndRecoveryGuideInDayAndNightAtLargestText() throws {
        for (theme, query) in [("day", "exact position"), ("night", "精确位置")] {
            let app = try launch(theme: theme, largeText: true, shipped: true)
            enterGuide(app)
            let field = app.textFields["guide-search"]
            field.tap()
            field.typeText(query + "\n")
            let result = element("guide-result-places.recovery", in: app)
            scrollTo(result, in: app, attempts: 25)
            result.tap()
            let disclosure = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Leaf does not encrypt the file.")).firstMatch
            for _ in 0..<30 where !disclosure.isHittable { app.swipeUp(velocity: .slow) }
            XCTAssertTrue(disclosure.isHittable)
            XCTAssertTrue(disclosure.label.contains("exact positions"))
            attachScreenshot("Where I read recovery guide \(theme) largest")
            // The disclosure spans multiple screens at this size.
            for page in 1...5 {
                let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.79))
                let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.32))
                start.press(forDuration: 0, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0)
                attachScreenshot("Where I read recovery guide \(theme) largest \(page)")
            }
            app.terminate()
        }
    }

    /// The longest privacy page, read to its end.
    @MainActor
    func testPrivacyPageAtLargestTextInNight() throws {
        let app = try launch(theme: "night", largeText: true, shipped: true)
        enterGuide(app)
        app.textFields["guide-search"].tap()
        app.textFields["guide-search"].typeText("隐私\n")
        let row = element("guide-result-overview.privacy", in: app)
        scrollTo(row, in: app)
        row.tap()
        XCTAssertEqual(element("guide-entry-title", in: app).label, "What leaves the device")
        readThrough("overview.privacy-ax5", pages: 70, in: app)
    }

    @MainActor
    func testReadingReminderGuideEntries() throws {
        let app = try launch(shipped: true)
        enterGuide(app)
        let field = app.textFields["guide-search"]
        for (query, id, title, text) in [
            ("提醒暂停", "goals.reminder", "Reminder", "Returning to Leaf after they pause"),
            ("setting a goal", "goals.set", "Setting a goal", "The optional reminder belongs to the yearly books goal."),
            ("what is kept of your goals", "goals.kept", "What is kept of your goals", "separately from Reading history"),
            ("reminder language", "basics.languages", "Languages", "The reading reminder notification is in English."),
            ("notifications off", "basics.permissions", "Permissions", "In Reading goals › Reminder, tap Open Settings."),
            ("allow reminder notifications", "overview.setup", "What needs something from you", "allow notifications, then save the yearly goal"),
        ] {
            field.tap()
            field.typeText(query + "\n")
            let result = element("guide-result-\(id)", in: app)
            scrollTo(result, in: app)
            result.tap()
            XCTAssertEqual(element("guide-entry-title", in: app).label, title)
            let copy = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
            for _ in 0..<8 where !copy.isHittable { app.swipeUp(velocity: .slow) }
            XCTAssertTrue(copy.isHittable, id)
            attachScreenshot("FX2 guide \(id)")
            back(app)
            element("guide-search-reset", in: app).tap()
        }
    }

    /// Who is told which book: About this book leaves the New York Times out, Discover asks it.
    func testGuideSaysWhoAsksTheNewYorkTimes() throws {
        let app = try launch(shipped: true)
        enterGuide(app)
        let field = app.textFields["guide-search"]
        for (query, id, title, text) in [
            ("关于本书", "library.about", "About this book", "About this book never asks the New York Times."),
            ("纽约时报书评", "discover.ratings", "Ratings and reviews", "the New York Times Books key you saved to the New York Times"),
            ("nyt", "discover.nyt-key", "The optional NYT key", "Critics links to a book’s page on Discover"),
        ] {
            field.tap()
            field.typeText(query + "\n")
            let result = element("guide-result-\(id)", in: app)
            scrollTo(result, in: app)
            result.tap()
            XCTAssertEqual(element("guide-entry-title", in: app).label, title)
            XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch.waitForExistence(timeout: 5), id)
            readThrough(id, in: app)
            back(app)
            element("guide-search-reset", in: app).tap()
        }
    }

    func testGuideSaysWhatWorksInAScannedPDF() throws {
        let app = try launch(shipped: true)
        enterGuide(app)
        let field = app.textFields["guide-search"]
        for (query, id, title, text) in [
            ("扫描件", "reader.pdf", "PDFs", "iOS recognizes the words soon after the page appears."),
            ("scanned pdf", "listen.readable", "What can be listened to", "skip pages or say “End of book” too early"),
            ("scanned pdf", "reader.formats", "Formats", "Scanned PDFs have limits; see PDFs."),
            ("scanned pdf", "reader.search", "Search in the book", "so it can miss words"),
            ("earlier mentions", "reader.mentions", "Earlier mentions", "Only the pages that have appeared since you opened the book."),
            ("选中文字", "reader.selection", "Selecting text", "On a scanned PDF page, soon after the page appears."),
            ("准备文本", "ask-leaf.prepared", "Book text prepared on the device", "Pages can be missing, even ones that have appeared."),
        ] {
            field.tap()
            field.typeText(query + "\n")
            let result = element("guide-result-\(id)", in: app)
            scrollTo(result, in: app)
            result.tap()
            XCTAssertEqual(element("guide-entry-title", in: app).label, title)
            XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch.waitForExistence(timeout: 5), id)
            readThrough(id, in: app)
            back(app)
            element("guide-search-reset", in: app).tap()
        }
    }

    func testBookJourneyCardGuideAndPrivacyWording() throws {
        let app = try launch(shipped: true)
        enterGuide(app)
        let field = app.textFields["guide-search"]
        for id in ["places.share-card", "places.kept", "overview.privacy"] {
            field.tap()
            field.typeText("分享卡片\n")
            let result = element("guide-result-\(id)", in: app)
            scrollTo(result, in: app)
            result.tap()
            let privacy = app.descendants(matching: .staticText)
                .matching(NSPredicate(format: "label CONTAINS %@", "You can add up to two city names each time.")).firstMatch
            scrollTo(privacy, in: app)
            attachScreenshot("Book journey guide \(id)")
            back(app)
            element("guide-search-reset", in: app).tap()
        }
    }

    /// Book journey, part 4: "reading order" finds the entry, which says the map glides.
    func testBookJourneyGuideSaysTheMapGlides() throws {
        let app = try launch(shipped: true)
        enterGuide(app)
        let field = app.textFields["guide-search"]
        field.tap()
        field.typeText("阅读顺序\n")
        let result = element("guide-result-places.journey", in: app)
        scrollTo(result, in: app)
        result.tap()
        XCTAssertEqual(element("guide-entry-title", in: app).label, "Book journey")
        let glide = app.descendants(matching: .staticText)
            .matching(NSPredicate(format: "label CONTAINS %@", "Glides from city to city")).firstMatch
        scrollTo(glide, in: app)
        XCTAssertTrue(glide.exists)
        attachScreenshot("Book journey guide, the map glides")
    }

    func testLinksGuideEntrySaysWhereAWebsiteOpens() throws {
        let app = try launch(shipped: true)
        enterGuide(app)
        let field = app.textFields["guide-search"]
        for query in ["浏览器", "website"] {
            field.tap()
            field.typeText(query + "\n")
            let result = element("guide-result-reader.links", in: app)
            scrollTo(result, in: app)
            result.tap()
            XCTAssertEqual(element("guide-entry-title", in: app).label, "Links")
            XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "except in a PDF, where it opens in your browser")).firstMatch.exists)
            readThrough("reader.links-\(query)", in: app)
            back(app)
            element("guide-search-reset", in: app).tap()
        }
    }

    /// Opens More detail when the entry has it, and keeps a screenshot of each screenful.
    private func readThrough(_ name: String, pages: Int = 14, in app: XCUIApplication) {
        let detail = app.buttons.containing(.staticText, identifier: "More detail").firstMatch
        var opened = false
        for page in 1...pages {
            if !opened, detail.exists, detail.isHittable {
                detail.tap()
                opened = true
            }
            attachScreenshot("shipped-\(name)-\(page)")
            let related = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'guide-related-'"))
            let last = related.count > 0 ? related.element(boundBy: related.count - 1) : nil
            if let last, last.exists, last.isHittable { return }
            app.swipeUp(velocity: .slow)
        }
        XCTFail("\(name) did not reach its related entries")
    }

    private func launch(theme: String = "day", largeText: Bool = false, longResults: Bool = false,
                        probes: Bool = false, geometry: Bool = false, shipped: Bool = false) throws -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["--ui-testing"]
        app.launchEnvironment["LEAF_UI_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["LEAF_UI_FEATURE_GUIDE_HOST"] = "1"
        app.launchEnvironment["LEAF_UI_GUIDE_THEME"] = theme
        app.launchEnvironment["LEAF_UI_GUIDE_LARGE_TEXT"] = largeText ? "1" : "0"
        app.launchEnvironment["LEAF_UI_GUIDE_PROBES"] = probes ? "1" : "0"
        app.launchEnvironment["LEAF_UI_SCENE_GEOMETRY_FIXTURE"] = geometry ? "1" : "0"
        if !shipped { app.launchEnvironment["LEAF_UI_GUIDE_FIXTURES"] = try fixtures(longResults: longResults) }
        app.launch()
        return app
    }

    private func fixtures(longResults: Bool) throws -> String {
        let folder = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "FeatureGuide", withExtension: nil))
        let urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        var files = try Dictionary(uniqueKeysWithValues: urls.filter { $0.pathExtension == "json" }.map {
            ($0.lastPathComponent, try Data(contentsOf: $0))
        })
        let history = try XCTUnwrap(files["history.json"])
        var area = try XCTUnwrap(JSONSerialization.jsonObject(with: history) as? [String: Any])
        var entries = try XCTUnwrap(area["entries"] as? [[String: Any]])
        entries[0]["related"] = ["history.explanation"]
        if longResults {
            for index in 1...15 {
                var record = entries[0]
                record["id"] = "history.scrolling-\(index)"
                record["firstVersion"] = NSNull()
                var copy = try XCTUnwrap(record["copy"] as? [String: [String: Any]])
                copy["en"]?["title"] = "Reading history, example \(index)"
                record["copy"] = copy
                entries.append(record)
            }
        }
        area["entries"] = entries
        files["history.json"] = try JSONSerialization.data(withJSONObject: area)
        return try JSONEncoder().encode(files).base64EncodedString()
    }

    private func assertHistoryDestination(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let destination = element("guide-test-destination", in: app)
        XCTAssertTrue(destination.waitForExistence(timeout: 5), file: file, line: line)
        XCTAssertEqual(destination.label, "history", file: file, line: line)
    }

    private func enterGuide(_ app: XCUIApplication) {
        let row = app.buttons["Leaf guide"]
        XCTAssertTrue(row.waitForExistence(timeout: 6))
        if row.isHittable {
            row.tap()
        } else {
            // The geometry fixture can make iOS report a non-hittable Form cell with a valid frame.
            XCTAssertTrue(app.frame.contains(CGPoint(x: row.frame.midX, y: row.frame.midY)))
            row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        XCTAssertTrue(app.textFields["guide-search"].waitForExistence(timeout: 5))
    }

    private func back(_ app: XCUIApplication) {
        app.navigationBars.buttons.firstMatch.tap()
    }

    private func element(_ id: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func scrollTo(_ target: XCUIElement, in app: XCUIApplication, attempts: Int = 7,
                          file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0..<attempts where !target.isHittable {
            app.swipeUp(velocity: .fast)
        }
        XCTAssertTrue(target.isHittable, "Element is visible: \(target)", file: file, line: line)
    }

    private func attachScreenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
