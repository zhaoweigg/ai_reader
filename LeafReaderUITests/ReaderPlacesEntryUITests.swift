import XCTest

/// The reader's own way to this book's Where I read page: the Places toolbar item on
/// `LEAF_UI_PLACES_FIXTURE` (see `UITestPlacesFixture`): Night Ferry, an EPUB read to 64 % in
/// chapter 9 with seven visits, and Garden Notes, an 80-page PDF on page 72 with two visits.
/// Where I read is turned on and paused, so it is on without a location prompt.
final class ReaderPlacesEntryUITests: XCTestCase {
    private let nightFerry = "Night Ferry", gardenNotes = "Garden Notes"

    @MainActor private func launch(scrolling: Bool = false, theme: String = "day", on: Bool = true, largestText: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "-reader.scrolling", scrolling ? "YES" : "NO", "-reader.theme", theme]
        if on { app.launchArguments += ["-places.enabled", "YES", "-places.paused", "YES"] }
        if largestText {
            app.launchArguments += ["-reader.fontSize", "32", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        app.launchEnvironment["LEAF_UI_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["LEAF_UI_ZLIB_MOCK"] = "1"
        app.launchEnvironment["LEAF_UI_CHAT_MOCK"] = "1"
        app.launchEnvironment["LEAF_UI_SCENE_GEOMETRY_FIXTURE"] = "1"
        app.launchEnvironment["LEAF_UI_PLACES_FIXTURE"] = "1"
        app.launch()
        setReaderOrientation(.portrait, app: app)
        registerSceneGeometryCleanup(app: app)
        XCTAssertTrue(app.buttons["featuredBook"].waitForExistence(timeout: 15))
        return app
    }

    // MARK: Helpers

    @MainActor private func readingSurface(_ app: XCUIApplication) -> XCUIElement {
        let web = app.webViews["bookWebView"]
        if web.waitForExistence(timeout: 2) { return web }
        return app.descendants(matching: .any)["bookPDFView"].firstMatch
    }
    @MainActor private func waitForBook(_ app: XCUIApplication) {
        let surface = readingSurface(app)
        XCTAssertTrue(surface.waitForExistence(timeout: 15))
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
    }
    /// From Library: the Continue reading card when the book is first there, else its shelf card or grid card.
    @MainActor private func open(_ title: String, _ app: XCUIApplication) {
        app.selectTab("Library")
        let featured = app.buttons["featuredBook"]
        XCTAssertTrue(featured.waitForExistence(timeout: 15))
        let shelf = app.descendants(matching: .any)["shelfCard-\(title)"].firstMatch
        if featured.label.contains(title) { featured.tap() }
        else if shelf.waitForExistence(timeout: 3) { tapVisibleCentre(of: shelf, in: app) }
        else { tapVisibleLibraryCard(app.buttons["book-\(title)"], app: app) }
        waitForBook(app)
    }
    @MainActor private func closeBook(_ app: XCUIApplication) {
        showReaderControls(app)
        app.buttons["closeBook"].tap()
        XCTAssertTrue(app.buttons["featuredBook"].waitForExistence(timeout: 10))
    }
    @MainActor private func screen(_ app: XCUIApplication) -> XCUIElement { app.descendants(matching: .any)["whereIRead"].firstMatch }
    @MainActor private func header(_ app: XCUIApplication) -> String { app.descendants(matching: .any)["whereIReadHeader"].firstMatch.label }

    /// Where the reader says the book is: the chapter line, the progress label and the slider.
    private struct Place: Equatable, CustomStringConvertible {
        var chapter: String, progress: String, slider: String
        var description: String { "\(chapter) | \(progress) | \(slider)" }
        /// The first whole number of the progress label: a percentage, or a PDF page.
        var number: Int? { Int(progress.split(whereSeparator: { !$0.isNumber }).first ?? "") }
    }
    @MainActor private func place(_ app: XCUIApplication) -> Place {
        showReaderControls(app)
        let chapter = app.staticTexts["readerChapterTitle"], progress = app.staticTexts["readerProgressLabel"]
        XCTAssertTrue(chapter.waitForExistence(timeout: 5)); XCTAssertTrue(progress.waitForExistence(timeout: 5))
        return Place(chapter: chapter.label, progress: progress.label, slider: app.sliders["readingProgress"].value as? String ?? "")
    }

    /// The toolbar's items in order, each whole, on one line, inside the window and apart from its
    /// neighbours; the floating Ask Leaf button and its palette button rest clear of all of them.
    @MainActor private func checkToolbar(_ app: XCUIApplication, _ note: String, places: Bool = true, file: StaticString = #filePath, line: UInt = #line) {
        showReaderControls(app)
        let names = ["Contents", "Saved"] + (places ? ["Places"] : []) + ["Listen", "Appearance"]
        let slider = app.sliders["readingProgress"]
        XCTAssertTrue(slider.waitForExistence(timeout: 5), file: file, line: line)
        XCTAssertFalse(app.buttons["Search"].exists, "\(note): Search lives in Contents", file: file, line: line)
        XCTAssertEqual(app.buttons["readerPlaces"].exists, places, "\(note): Places is \(places ? "offered" : "left out")", file: file, line: line)
        var frames: [CGRect] = []
        for name in names {
            // The toolbar's own button: below the progress slider.
            let matches = app.buttons.matching(NSPredicate(format: "label == %@", name)).allElementsBoundByIndex
            guard let item = matches.first(where: { $0.frame.minY >= slider.frame.midY }) else {
                XCTFail("\(note): no \(name) in the toolbar", file: file, line: line); return
            }
            frames.append(item.frame)
        }
        let chat = app.buttons["openReaderChat"], themes = app.buttons["openReaderThemes"]
        var report = "\(note)\napp: \(app.frame)\n" + zip(names, frames).map { "\($0): \($1)" }.joined(separator: "\n")
        report += "\nAsk Leaf: \(chat.exists ? "\(chat.frame)" : "none"); palette: \(themes.exists ? "\(themes.frame)" : "none")"
        let evidence = XCTAttachment(string: report); evidence.name = "Toolbar geometry: " + note; evidence.lifetime = .keepAlways; add(evidence)
        for (name, frame) in zip(names, frames) {
            XCTAssertGreaterThanOrEqual(frame.width, 44, "\(note): \(name) keeps its width", file: file, line: line)
            XCTAssertGreaterThanOrEqual(frame.height, 44, "\(note): \(name) keeps its height", file: file, line: line)
            XCTAssertEqual(frame.midY, frames[0].midY, accuracy: 1, "\(note): \(name) is on the toolbar's line", file: file, line: line)
            XCTAssertTrue(app.frame.contains(frame), "\(note): \(name) is inside the window: \(frame)", file: file, line: line)
            for floating in [chat, themes] where floating.exists {
                XCTAssertFalse(floating.frame.intersects(frame), "\(note): \(floating.identifier) rests clear of \(name)", file: file, line: line)
            }
        }
        let step = frames[1].midX - frames[0].midX
        for (first, second) in zip(frames, frames.dropFirst()) {
            XCTAssertLessThanOrEqual(first.maxX, second.minX + 0.5, "\(note): items do not overlap", file: file, line: line)
            XCTAssertEqual(second.midX - first.midX, step, accuracy: 1, "\(note): items have equal spacing", file: file, line: line)
        }
        XCTAssertLessThanOrEqual(slider.frame.maxY, frames[0].minY, "\(note): toolbar clears the progress row", file: file, line: line)
        // The outer items sit the same distance from the two edges.
        XCTAssertEqual(frames[0].minX - app.frame.minX, app.frame.maxX - frames[frames.count - 1].maxX, accuracy: 2, "\(note): centred", file: file, line: line)
    }

    /// Places → this book's page → Done: the controls stay up and the book has not moved.
    @MainActor private func roundTrip(_ app: XCUIApplication, title: String, _ note: String, swipeAway: Bool = false) {
        let before = place(app)
        app.buttons["readerPlaces"].leafTapVisible(in: app)
        XCTAssertTrue(screen(app).waitForExistence(timeout: 10), "\(note): Places opens Where I read")
        XCTAssertTrue(header(app).contains(title), "\(note): it is this book's page: \(header(app))")
        XCTAssertTrue(app.descendants(matching: .any)["whereIReadMap"].firstMatch.waitForExistence(timeout: 10), "\(note): with its map")
        capture("\(note), Where I read")
        if swipeAway {
            let bar = app.navigationBars.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            bar.press(forDuration: 0, thenDragTo: bar.withOffset(CGVector(dx: 0, dy: 600)), withVelocity: .fast, thenHoldForDuration: 0)
        } else {
            let done = app.buttons["readerPanelDone"]
            XCTAssertTrue(done.waitForExistence(timeout: 5), "\(note): Done closes it")
            done.leafTapVisible(in: app)
        }
        XCTAssertTrue(screen(app).waitForNonExistence(timeout: 8), "\(note): the page closes")
        // The controls were showing before, and still are once the sheet has gone.
        Thread.sleep(forTimeInterval: 1.2)
        XCTAssertTrue(app.buttons["closeBook"].exists, "\(note): the controls are still showing")
        XCTAssertTrue(app.buttons["readerPlaces"].exists, "\(note): with Places")
        XCTAssertEqual(place(app), before, "\(note): the book has not moved")
        capture("\(note), back in the book")
    }

    /// Both orientations, then closing and reopening: the book is where it was left.
    @MainActor private func checkEntry(title: String, scrolling: Bool, theme: String, flow: String, largestText: Bool = false, swipeAway: Bool = false) {
        continueAfterFailure = false
        let app = launch(scrolling: scrolling, theme: theme, largestText: largestText)
        open(title, app)
        let opened = place(app)
        if title == nightFerry { XCTAssertEqual(opened.chapter, "Chapter 9") }
        checkToolbar(app, "\(flow) portrait")
        capture("\(flow) portrait toolbar")
        roundTrip(app, title: title, "\(flow) portrait")
        if swipeAway { roundTrip(app, title: title, "\(flow) portrait, swiped away", swipeAway: true) }

        setReaderOrientation(.landscapeLeft, app: app)
        checkToolbar(app, "\(flow) landscape")
        capture("\(flow) landscape toolbar")
        roundTrip(app, title: title, "\(flow) landscape")

        setReaderOrientation(.portrait, app: app)
        let left = place(app)
        XCTAssertEqual(left.chapter, opened.chapter, "\(flow): the same chapter after both round trips")
        closeBook(app)
        open(title, app)
        let reopened = place(app)
        XCTAssertEqual(reopened.chapter, left.chapter, "\(flow): reopened in the same chapter")
        if let was = left.number, let now = reopened.number {
            XCTAssertLessThanOrEqual(abs(was - now), 1, "\(flow): reopened at the saved place: \(left) → \(reopened)")
        } else { XCTFail("\(flow): no progress to compare: \(left) → \(reopened)") }
        XCTAssertTrue(app.buttons["readerPlaces"].exists)
    }

    // MARK: Cases

    @MainActor func testPlacesOpensFromTheToolbarInPagesInDay() {
        checkEntry(title: nightFerry, scrolling: false, theme: "day", flow: "Pages Day")
    }
    @MainActor func testPlacesOpensFromTheToolbarInScrollInPaper() {
        checkEntry(title: nightFerry, scrolling: true, theme: "paper", flow: "Scroll Paper", swipeAway: true)
    }
    @MainActor func testPlacesOpensFromTheToolbarInAPDFInNight() {
        checkEntry(title: gardenNotes, scrolling: false, theme: "night", flow: "PDF Night")
    }
    /// 32 pt book text and the largest Dynamic Type size.
    @MainActor func testFiveItemsFitAtTheLargestTextSize() {
        checkEntry(title: nightFerry, scrolling: false, theme: "night", flow: "Largest text Night", largestText: true)
    }

    /// Off, or a book with no places: the toolbar shows four items.
    @MainActor func testPlacesIsLeftOutWhenWhereIReadIsOffOrTheBookHasNoPlaces() {
        continueAfterFailure = false
        var app = launch(on: false)
        open(nightFerry, app)
        checkToolbar(app, "Where I read off", places: false)
        capture("Pages Day, Where I read off")
        app.terminate()

        app = launch()
        open("The Art of Noticing", app)
        checkToolbar(app, "A book with no places", places: false)
        capture("A book with no places: four items")
        closeBook(app)
        open(nightFerry, app)
        checkToolbar(app, "A book with places")
    }

    @MainActor func testFourItemsFitInScrollAndPDFAtTheLargestTextSize() {
        continueAfterFailure = false
        for (title, scroll, theme, note) in [(nightFerry, true, "night", "Scroll Night"), (gardenNotes, false, "day", "PDF Day")] {
            let app = launch(scrolling: scroll, theme: theme, on: false, largestText: true)
            open(title, app)
            checkToolbar(app, note, places: false)
            capture("\(note), 32 pt and Where I read off")
            app.terminate()
        }
    }

    /// Ask Leaf's panel docks over the toolbar. Where
    /// Places can still be reached the round trip keeps Ask Leaf open; where it cannot, Ask Leaf
    /// stays open, and Places works again as soon as it is closed.
    @MainActor func testAskLeafStaysOpenAroundPlaces() {
        continueAfterFailure = false
        let app = launch()
        open(nightFerry, app)
        for (orientation, name) in [(UIDeviceOrientation.portrait, "portrait"), (.landscapeLeft, "landscape")] {
            setReaderOrientation(orientation, app: app)
            showReaderControls(app)
            let chat = app.buttons["openReaderChat"]
            XCTAssertTrue(chat.waitForExistence(timeout: 5))
            chat.tap()
            let panel = app.otherElements["readerChatPanel"]
            XCTAssertTrue(panel.waitForExistence(timeout: 5))
            // A tap on the book above the panel brings the controls back with Ask Leaf open.
            let surface = readingSurface(app)
            let y = (surface.frame.minY + 70 + panel.frame.minY) / 2
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: surface.frame.midX, dy: y)).tap()
            XCTAssertTrue(app.buttons["closeBook"].waitForExistence(timeout: 5), "\(name): the controls show with Ask Leaf open")
            let places = app.buttons["readerPlaces"]
            let clear = places.exists && !places.frame.intersects(panel.frame)
            let evidence = XCTAttachment(string: "\(name): Places \(places.exists ? "\(places.frame)" : "none"); Ask Leaf panel \(panel.frame); reachable: \(clear)")
            evidence.name = "Places with Ask Leaf open, \(name)"; evidence.lifetime = .keepAlways; add(evidence)
            capture("Ask Leaf open with the controls, \(name)")
            if clear {
                roundTrip(app, title: nightFerry, "Ask Leaf open, \(name)")
            }
            XCTAssertTrue(app.buttons["closeReaderChat"].exists, "\(name): Ask Leaf is still open")
            XCTAssertTrue(panel.exists)
            app.buttons["closeReaderChat"].tap()
            XCTAssertTrue(panel.waitForNonExistence(timeout: 5))
            checkToolbar(app, "After Ask Leaf, \(name)")
            roundTrip(app, title: nightFerry, "After Ask Leaf, \(name)")
        }
    }

    /// Inside the reader's Places: Preview passage shows the passage and changes nothing; Read
    /// from here moves the open book to the visit, closes the page and offers the way back.
    @MainActor func testPreviewChangesNothingAndReadFromHereMovesTheOpenBook() {
        continueAfterFailure = false
        let app = launch()
        open(nightFerry, app)
        let before = place(app)
        app.buttons["readerPlaces"].leafTapVisible(in: app)
        XCTAssertTrue(screen(app).waitForExistence(timeout: 10))
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'visitRow-' AND label CONTAINS %@", "Café by the river")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        let map = app.descendants(matching: .any)["whereIReadMap"].firstMatch
        // Zero-hold drags that start off the map (a drag that starts on it pans the map).
        for _ in 0..<10 where row.frame.maxY > app.frame.maxY - 40 {
            let ys = [0.85, 0.7, 0.55, 0.4].map { app.frame.minY + app.frame.height * $0 }
            let y = ys.first { !map.exists || !map.frame.insetBy(dx: 0, dy: -6).contains(CGPoint(x: app.frame.midX, y: $0)) } ?? ys[0]
            let start = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: app.frame.midX, dy: y))
            start.press(forDuration: 0, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -220)), withVelocity: .slow, thenHoldForDuration: 0)
        }
        row.leafTapVisible(in: app)
        let detail = app.descendants(matching: .any)["visitDetail"].firstMatch
        XCTAssertTrue(detail.waitForExistence(timeout: 5))

        let preview = app.buttons["visitPreview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        preview.leafTapVisible(in: app)
        XCTAssertTrue(app.descendants(matching: .any)["placePreviewBook"].firstMatch.waitForExistence(timeout: 15), "The preview shows the book")
        XCTAssertTrue(app.staticTexts["Opening your book…"].waitForNonExistence(timeout: 60))
        XCTAssertFalse(app.descendants(matching: .any)["placePreviewUnavailable"].exists)
        capture("Preview passage from the reader's Places")
        app.buttons["closePlacePreview"].tap()
        XCTAssertTrue(detail.waitForExistence(timeout: 5), "Close returns to the visit")

        app.buttons["visitReadFromHere"].leafTapVisible(in: app)
        XCTAssertTrue(screen(app).waitForNonExistence(timeout: 8), "Read from here closes the page")
        XCTAssertFalse(detail.exists)
        let back = app.buttons["returnToReading"]
        XCTAssertTrue(back.waitForExistence(timeout: 10), "Read from here offers the way back")
        XCTAssertTrue(back.label.contains(before.progress), "The way back names where the book was, \(before.progress): \(back.label)")
        let moved = place(app)
        XCTAssertEqual(moved.chapter, "Chapter 4", "The open book moved to the visit")
        capture("Read from here in the reader: chapter 4 with Back")
        back.tap()
        let chapter = app.staticTexts["readerChapterTitle"]
        showReaderControls(app)
        let returned = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", before.chapter), object: chapter)
        XCTAssertEqual(XCTWaiter.wait(for: [returned], timeout: 10), .completed, "Back returns to \(before): \(chapter.label)")
    }
}
