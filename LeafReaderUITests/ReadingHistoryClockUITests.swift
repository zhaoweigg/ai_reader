import XCTest

/// Reading statistics, the clock (RS-2), with real rendered books. `LEAF_UI_HISTORY_ON` starts with
/// Keep reading history on; `LEAF_UI_HISTORY_PROBE` shows what the clock was told and what it filed.
///
/// Proof P1: one confirmation per page turn in Pages, Scroll and PDF, across chapter edges, backwards,
/// after rotation and after a font change, which confirm nothing themselves.
/// Proof P2: listening over at least three passages is one span, within 10 % of its wall time.
final class ReadingHistoryClockUITests: XCTestCase {
    struct Setup {
        var flow = "Pages"
        /// A fixture EPUB from the test bundle and where it opens; nil opens the samples only.
        var book: String? = "ContentsLocation"
        var locator: String? = "section:5"
        var speech = false
        var speed = "1"
    }

    @MainActor private func launch(_ setup: Setup) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "-reader.scrolling", setup.flow == "Scroll" ? "YES" : "NO", "-reader.fontSize", "19",
                               "-audio.speed.system", setup.speed, "-audio.followsText", "YES"]
        app.launchEnvironment["LEAF_UI_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["LEAF_UI_SCENE_GEOMETRY_FIXTURE"] = "1"
        app.launchEnvironment["LEAF_UI_CHAT_MOCK"] = "1"
        app.launchEnvironment["LEAF_UI_HISTORY_ON"] = "1"
        app.launchEnvironment["LEAF_UI_HISTORY_PROBE"] = "1"
        if let book = setup.book {
            let fixture = Bundle(for: ReadingHistoryClockUITests.self).url(forResource: book, withExtension: "epub")!
            app.launchEnvironment["LEAF_UI_CONTENTS_BOOK"] = try! Data(contentsOf: fixture).base64EncodedString()
            if let locator = setup.locator { app.launchEnvironment["LEAF_UI_CONTENTS_LOCATOR"] = locator }
        }
        if setup.speech { app.launchEnvironment["LEAF_UI_APPLE_SPEECH"] = "1" }
        app.launch()
        setReaderOrientation(.portrait, app: app)
        registerSceneGeometryCleanup(app: app)
        return app
    }

    // MARK: The probe

    struct Probe {
        var confirmations = -1, ignored = -1, jumps = -1
        var open = ""
        /// Filed spans: "mode|seconds|turns|end|ask leaf|last page|sitting|quiet|listen notes".
        var spans: [String] = []
        var summary: String { "confirmations \(confirmations) ignored \(ignored) jumps \(jumps) \(open) spans \(spans)" }
        func fields(_ index: Int) -> [String] { spans[index].components(separatedBy: "|") }
    }
    @MainActor private func probe(_ app: XCUIApplication) -> Probe {
        let element = app.descendants(matching: .any)["historyProbe"].firstMatch
        guard element.waitForExistence(timeout: 10), let value = element.value as? String else { return Probe() }
        var probe = Probe()
        let lines = value.split(separator: "\n").map(String.init)
        func number(_ name: String) -> Int { lines.first { $0.hasPrefix(name + " ") }.flatMap { Int($0.dropFirst(name.count + 1)) } ?? -1 }
        probe.confirmations = number("confirmations"); probe.ignored = number("ignored"); probe.jumps = number("jumps")
        probe.open = lines.first { $0.hasPrefix("open ") } ?? ""
        probe.spans = lines.filter { $0.contains("|") && !$0.hasPrefix("open ") }
        return probe
    }
    @MainActor @discardableResult private func expectProbe(_ app: XCUIApplication, _ what: String, timeout: TimeInterval = 8,
                                                           file: StaticString = #filePath, line: UInt = #line, _ condition: (Probe) -> Bool) -> Probe {
        let deadline = Date().addingTimeInterval(timeout)
        var latest = probe(app)
        while !condition(latest), Date() < deadline { Thread.sleep(forTimeInterval: 0.4); latest = probe(app) }
        XCTAssertTrue(condition(latest), "\(what): \(latest.summary)", file: file, line: line)
        return latest
    }
    /// The confirmations reach `count` and stay there: a late second report would show here.
    @MainActor private func expectConfirmations(_ count: Int, _ app: XCUIApplication, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        expectProbe(app, what, file: file, line: line) { $0.confirmations >= count }
        Thread.sleep(forTimeInterval: 1.5)
        let settled = probe(app)
        XCTAssertEqual(settled.confirmations, count, "\(what), after settling: \(settled.summary)", file: file, line: line)
        let note = XCTAttachment(string: "\(what)\n\(settled.summary)"); note.name = "Clock: \(what)"; note.lifetime = .keepAlways; add(note)
    }

    // MARK: Reader helpers

    @MainActor private func surface(_ app: XCUIApplication) -> XCUIElement {
        let web = app.webViews["bookWebView"]
        if web.exists { return web }
        let pdf = app.descendants(matching: .any)["bookPDFView"].firstMatch
        return pdf.exists ? pdf : web
    }
    @MainActor private func openBook(_ app: XCUIApplication, title: String = "Contents Location") {
        app.selectTab("Library")
        tapVisibleLibraryCard(app.buttons["book-\(title)"], app: app)
        XCTAssertTrue(app.staticTexts["Opening your book…"].waitForNonExistence(timeout: 60))
        let book = surface(app)
        XCTAssertTrue(book.waitForExistence(timeout: 20))
        if book.elementType == .webView { XCTAssertTrue(book.staticTexts.firstMatch.waitForExistence(timeout: 10)) }
        Thread.sleep(forTimeInterval: 1.5)
    }
    @MainActor private func showControls(_ app: XCUIApplication) {
        for _ in 0..<3 where !app.buttons["closeBook"].exists {
            surface(app).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).tap()
            _ = app.buttons["closeBook"].waitForExistence(timeout: 2)
        }
        XCTAssertTrue(app.buttons["closeBook"].exists)
    }
    @MainActor private func hideControls(_ app: XCUIApplication) {
        if app.buttons["closeBook"].exists {
            surface(app).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).tap()
            XCTAssertTrue(app.buttons["closeBook"].waitForNonExistence(timeout: 3))
        }
    }
    /// Pages: a tap at the page's edge, as a reader turns.
    @MainActor private func tapTurn(_ app: XCUIApplication, forward: Bool) {
        hideControls(app)
        surface(app).coordinate(withNormalizedOffset: CGVector(dx: forward ? 0.92 : 0.08, dy: 0.5)).tap()
    }
    /// Scroll: a finger drag of about half a screen.
    @MainActor private func dragScroll(_ app: XCUIApplication, forward: Bool) {
        let book = surface(app)
        let from = book.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: forward ? 0.75 : 0.3))
        let to = book.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: forward ? 0.3 : 0.75))
        from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.2)
    }
    @MainActor private func rotate(_ direction: UIDeviceOrientation, _ app: XCUIApplication) {
        setReaderOrientation(direction, app: app)
        Thread.sleep(forTimeInterval: 2)
    }
    /// One size larger, in Appearance. The sheet covers the page while it is open.
    @MainActor private func largerText(_ app: XCUIApplication) {
        showControls(app)
        app.buttons["Appearance"].tap()
        XCTAssertTrue(app.buttons["increaseTextSize"].waitForExistence(timeout: 8))
        app.buttons["increaseTextSize"].tap()
        let titleBar = app.navigationBars["Appearance"]
        titleBar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)))
        XCTAssertTrue(app.buttons["increaseTextSize"].waitForNonExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 2)
    }
    /// A jump to the first chapter through Contents.
    @MainActor private func contentsJump(_ app: XCUIApplication) {
        showControls(app)
        app.buttons["Contents"].tap()
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'contentsChapter-'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.tap()
        XCTAssertTrue(app.buttons["Contents"].waitForNonExistence(timeout: 8) || !app.navigationBars["Contents"].exists)
        Thread.sleep(forTimeInterval: 2)
    }
    @MainActor private func closeBook(_ app: XCUIApplication) {
        showControls(app)
        app.buttons["closeBook"].tap()
        XCTAssertTrue(app.buttons["featuredBook"].waitForExistence(timeout: 10))
    }

    // MARK: P1, one confirmation per turn

    @MainActor func testEachTurnConfirmsOnceInPages() { verifyOneConfirmationPerTurn(flow: "Pages") }
    @MainActor func testEachScrollConfirmsOnceInScroll() { verifyOneConfirmationPerTurn(flow: "Scroll") }

    /// The fixture's chapters are about a screen long, so most turns cross a chapter edge.
    @MainActor private func verifyOneConfirmationPerTurn(flow: String) {
        let app = launch(Setup(flow: flow))
        openBook(app)
        var state = probe(app)
        XCTAssertEqual(state.confirmations, 0, "Opening confirms nothing: \(state.summary)")
        XCTAssertEqual(state.jumps, 0, "Opening is not a jump: \(state.summary)")
        func turn(forward: Bool) { flow == "Pages" ? tapTurn(app, forward: forward) : dragScroll(app, forward: forward) }
        var count = 0
        for index in 1...4 { turn(forward: true); count += 1; expectConfirmations(count, app, "\(flow) forward \(index)") }
        capture("\(flow) after four turns")
        turn(forward: false); count += 1; expectConfirmations(count, app, "\(flow) back one")
        rotate(.landscapeLeft, app)
        expectConfirmations(count, app, "\(flow) rotated to landscape")
        turn(forward: true); count += 1; expectConfirmations(count, app, "\(flow) a turn in landscape")
        capture("\(flow) landscape after a turn")
        rotate(.portrait, app)
        expectConfirmations(count, app, "\(flow) back to portrait")
        largerText(app)
        expectConfirmations(count, app, "\(flow) larger text")
        turn(forward: true); count += 1; expectConfirmations(count, app, "\(flow) a turn after the font change")
        state = probe(app)
        XCTAssertEqual(state.jumps, 0, "Rotation and a font change are not jumps: \(state.summary)")
        contentsJump(app)
        state = expectProbe(app, "the Contents jump") { $0.jumps == 1 }
        XCTAssertEqual(state.confirmations, count, "A jump confirms nothing: \(state.summary)")
        turn(forward: true); count += 1; expectConfirmations(count, app, "\(flow) a turn after the jump")
        closeBook(app)
        state = expectProbe(app, "the spans filed at closing") { $0.spans.count == 2 }
        XCTAssertEqual(state.fields(0)[2], "\(count - 1)", "Turns before the jump: \(state.summary)")
        XCTAssertEqual(state.fields(0)[3], "jump", state.summary)
        XCTAssertEqual(state.fields(1)[2], "1", state.summary)
        XCTAssertEqual(state.fields(1)[3], "closed", state.summary)
        XCTAssertEqual(Set([state.fields(0)[6], state.fields(1)[6]]).count, 1, "One sitting: \(state.summary)")
    }

    /// PDF: the sample's four pages, turned with the page buttons, then rotated.
    @MainActor func testEachPageTurnConfirmsOnceInPDF() {
        let app = launch(Setup(book: nil))
        openBook(app, title: "Notes from the Coast")
        XCTAssertEqual(probe(app).confirmations, 0, "Opening a PDF confirms nothing: \(probe(app).summary)")
        var count = 0
        func page(_ next: Bool) {
            showControls(app)
            app.buttons[next ? "nextPage" : "Previous page"].tap()
            count += 1
        }
        page(true); expectConfirmations(count, app, "PDF page 2")
        page(true); expectConfirmations(count, app, "PDF page 3")
        page(false); expectConfirmations(count, app, "PDF back to page 2")
        rotate(.landscapeLeft, app)
        expectConfirmations(count, app, "PDF rotated")
        rotate(.portrait, app)
        expectConfirmations(count, app, "PDF upright again")
        // A swipe of about a page, as a reader reads on.
        hideControls(app)
        let pdf = surface(app)
        pdf.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.9))
            .press(forDuration: 0.05, thenDragTo: pdf.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.1)), withVelocity: .slow, thenHoldForDuration: 0.2)
        Thread.sleep(forTimeInterval: 2)
        let swiped = probe(app)
        let note = XCTAttachment(string: "PDF swipe: \(swiped.summary)"); note.name = "Clock: PDF swipe"; note.lifetime = .keepAlways; add(note)
        XCTAssertGreaterThanOrEqual(swiped.confirmations, count, swiped.summary)
        closeBook(app)
        let state = expectProbe(app, "the span filed at closing") { $0.spans.count == 1 }
        XCTAssertEqual(state.fields(0)[2], "\(swiped.confirmations)", state.summary)
    }

    // MARK: P2, listening is one span within 10 % of its wall time

    @MainActor func testListeningOverThreePassagesIsOneSpanCloseToWallTime() {
        let app = launch(Setup(book: nil, speech: true, speed: "2"))
        openBook(app, title: "The Art of Noticing")
        showControls(app)
        app.buttons["Listen"].tap()
        XCTAssertTrue(app.buttons["listenFromPage"].waitForExistence(timeout: 8))
        app.buttons["listenFromPage"].tap()
        let player = app.otherElements["readerAudioPlayer"]
        expectation(for: NSPredicate(format: "value == %@", "Listening"), evaluatedWith: player)
        waitForExpectations(timeout: 20)
        let started = Date()
        // Three passages: two passage changes while the span stays open.
        expectProbe(app, "listening is under way", timeout: 20) { $0.open.hasPrefix("open listened|") }
        let deadline = Date().addingTimeInterval(240)
        var loads = 0
        while Date() < deadline {
            Thread.sleep(forTimeInterval: 5)
            let element = app.descendants(matching: .any)["historyProbe"].firstMatch
            loads = (element.value as? String)?.components(separatedBy: "\n").count ?? 0
            if probe(app).spans.count > 0 { break }
            if Date().timeIntervalSince(started) > 100 { break }
        }
        XCTAssertTrue(app.buttons["audioPlayPause"].waitForExistence(timeout: 5))
        app.buttons["audioPlayPause"].tap()
        let wall = Date().timeIntervalSince(started)
        let state = expectProbe(app, "the listened span is filed", timeout: 10) { $0.spans.count >= 1 }
        let note = XCTAttachment(string: "Wall time seen by the test: \(String(format: "%.1f", wall)) s\n\(state.summary)\nlines \(loads)")
        note.name = "Clock: listening"; note.lifetime = .keepAlways; add(note)
        XCTAssertEqual(state.spans.count, 1, "One span, not one per passage: \(state.summary)")
        let fields = state.fields(0)
        XCTAssertEqual(fields[0], "listened", state.summary)
        // The clock's own note: elapsed / passage changes / loading seconds / first spoken stretch.
        let notes = fields[8].components(separatedBy: "/")
        let seconds = Double(fields[1]) ?? 0, elapsed = Double(notes[0]) ?? 0, changes = Int(notes[1]) ?? 0
        XCTAssertGreaterThanOrEqual(changes, 2, "At least three passages: \(state.summary)")
        XCTAssertGreaterThanOrEqual(seconds, elapsed * 0.9, "Listened seconds within 10 % of the span's wall time: \(state.summary)")
        XCTAssertLessThanOrEqual(seconds, elapsed + 0.5, state.summary)
        XCTAssertGreaterThanOrEqual(seconds, wall * 0.85, "Close to the time the test saw: \(state.summary), wall \(wall)")
    }
}
