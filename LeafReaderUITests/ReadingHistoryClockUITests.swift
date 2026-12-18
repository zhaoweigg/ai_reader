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
        var background = false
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
        if setup.background { app.launchEnvironment["LEAF_UI_BACKGROUND_AUDIO"] = "1" }
        app.launch()
        setReaderOrientation(.portrait, app: app)
        registerSceneGeometryCleanup(app: app)
        return app
    }

    // MARK: The probe

    struct Probe {
        var confirmations = -1, ignored = -1, jumps = -1
        var finishes: [String] = []
        var open = ""
        /// Filed spans: "mode|seconds|turns|end|ask leaf|last page|sitting|quiet|listen notes".
        var spans: [String] = []
        var summary: String { "confirmations \(confirmations) ignored \(ignored) jumps \(jumps) finishes \(finishes) \(open) spans \(spans)" }
        /// Seconds with Ask Leaf open in the open span.
        var openAskLeaf: Double { Double(open.components(separatedBy: "|").dropFirst(4).first ?? "") ?? -1 }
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
        let finished = lines.first { $0.hasPrefix("finishes ") }.map { String($0.dropFirst("finishes ".count)) } ?? "-"
        probe.finishes = finished == "-" || finished.isEmpty ? [] : finished.components(separatedBy: ",")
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
        // High on the page: the floating Ask Leaf button rests on the right edge, lower down.
        surface(app).coordinate(withNormalizedOffset: CGVector(dx: forward ? 0.92 : 0.08, dy: 0.25)).tap()
    }
    /// Scroll: a finger drag of about half a screen.
    @MainActor private func dragScroll(_ app: XCUIApplication, forward: Bool) {
        let book = surface(app)
        let from = book.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: forward ? 0.75 : 0.3))
        let to = book.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: forward ? 0.3 : 0.75))
        from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.2)
    }
    /// With Ask Leaf open a tap in the book shows or hides the controls, so turn the way a reader
    /// would there: a swipe in Pages, a drag in Scroll, both in the book above the panel.
    @MainActor private func turnAboveAskLeaf(_ app: XCUIApplication, flow: String) {
        let book = surface(app), panel = app.otherElements["readerChatPanel"]
        let panelTop = (panel.frame.minY - book.frame.minY) / book.frame.height
        if flow == "Pages" {
            let y = max(0.12, panelTop * 0.45)
            book.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: y))
                .press(forDuration: 0.02, thenDragTo: book.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: y)), withVelocity: .fast, thenHoldForDuration: 0)
        } else {
            book.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: panelTop - 0.04))
                .press(forDuration: 0.05, thenDragTo: book.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: max(0.08, panelTop - 0.36))), withVelocity: .slow, thenHoldForDuration: 0.2)
        }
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
        // Contents opens at the chapter being read; the list's top is the book's first chapter.
        XCTAssertTrue(app.buttons["currentContentsChapter"].waitForExistence(timeout: 8))
        let row = app.buttons.matching(NSPredicate(format: "label MATCHES %@", "^第1章[^0-9].*")).firstMatch
        for _ in 0..<8 where !(row.exists && row.frame.minY > app.frame.height * 0.15) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
                .press(forDuration: 0, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
        }
        XCTAssertTrue(row.exists, "The first chapter's row")
        tapVisibleCentre(of: row, in: app)
        XCTAssertTrue(app.buttons["Contents"].waitForNonExistence(timeout: 8) || !app.navigationBars["Contents"].exists)
        Thread.sleep(forTimeInterval: 2)
    }
    @MainActor private func closeBook(_ app: XCUIApplication) {
        showControls(app)
        app.buttons["closeBook"].tap()
        XCTAssertTrue(app.buttons["featuredBook"].waitForExistence(timeout: 10))
    }

    // MARK: P1 and the reading list, Pages and Scroll

    @MainActor func testEachTurnConfirmsOnceInPages() { verifyReadingFlow("Pages") }
    @MainActor func testEachScrollConfirmsOnceInScroll() { verifyReadingFlow("Scroll") }

    /// The fixture's chapters are about a screen long, so most turns cross a chapter edge. Opening at the
    /// saved place, rotation, a font change, dragging the floating button, search, the slider and Contents
    /// confirm nothing; turns with Ask Leaf open are kept apart; the start and the end of the book; reopening.
    @MainActor private func verifyReadingFlow(_ flow: String) {
        let app = launch(Setup(flow: flow))
        openBook(app)
        var state = probe(app)
        XCTAssertEqual(state.confirmations, 0, "Opening at the saved place confirms nothing: \(state.summary)")
        XCTAssertEqual(state.jumps, 0, "Opening is not a jump: \(state.summary)")
        func turn(forward: Bool) { flow == "Pages" ? tapTurn(app, forward: forward) : dragScroll(app, forward: forward) }
        // A slider drag can seek more than once; a jump files a span only when reading came before it.
        var count = 0, jumps = 0, jumpsAfterReading = 0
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
        XCTAssertEqual(probe(app).jumps, 0, "Rotation and a font change are not jumps: \(probe(app).summary)")

        // Ask Leaf open: turns go on and their time is kept apart.
        hideControls(app)
        app.buttons["openReaderChat"].tap()
        XCTAssertTrue(app.otherElements["readerChatPanel"].waitForExistence(timeout: 8))
        Thread.sleep(forTimeInterval: 2)
        for index in 1...2 { turnAboveAskLeaf(app, flow: flow); count += 1; expectConfirmations(count, app, "\(flow) turn \(index) with Ask Leaf open") }
        XCTAssertTrue(app.otherElements["readerChatPanel"].exists, "Ask Leaf stays open through turns")
        state = probe(app)
        XCTAssertGreaterThan(state.openAskLeaf, 1, "Time with Ask Leaf open is kept apart: \(state.summary)")
        capture("\(flow) turning with Ask Leaf open")
        app.buttons["closeReaderChat"].tap()
        XCTAssertTrue(app.buttons["openReaderChat"].waitForExistence(timeout: 8))

        // Dragging the floating button moves it and confirms nothing.
        let launcher = app.buttons["openReaderChat"], book = surface(app)
        launcher.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.65, thenDragTo: book.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)))
        launcher.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.05, thenDragTo: book.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.4)))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.6)).tap()
        expectConfirmations(count, app, "\(flow) the floating button dragged")

        // Search, the slider and Contents are jumps.
        showControls(app)
        app.buttons["Contents"].tap()
        let field = app.searchFields["Search this book"]
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap(); field.typeText("阅读位置\n")
        let result = app.buttons.matching(identifier: "contentsSearchResult").element(boundBy: 3)
        XCTAssertTrue(result.waitForExistence(timeout: 15))
        result.tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 8))
        // The reader asks to go and the book reports the arrival: one jump may be counted twice; neither earns anything.
        jumpsAfterReading += 1
        state = expectProbe(app, "\(flow) a search result is a jump") { $0.jumps > jumps }
        expectConfirmations(count, app, "\(flow) after the search jump")
        jumps = probe(app).jumps
        showControls(app)
        app.sliders["readingProgress"].adjust(toNormalizedSliderPosition: 0.5)
        jumps = expectProbe(app, "\(flow) the slider is a jump") { $0.jumps > jumps }.jumps
        expectConfirmations(count, app, "\(flow) after the slider")
        jumps = probe(app).jumps

        // The start of the book: Contents to the first chapter, and back from there moves nothing.
        contentsJump(app)
        expectProbe(app, "\(flow) Contents is a jump") { $0.jumps > jumps }
        expectConfirmations(count, app, "\(flow) after the Contents jump")
        jumps = probe(app).jumps
        turn(forward: false)
        expectConfirmations(count, app, "\(flow) back at the start of the book")
        capture("\(flow) the start of the book")
        turn(forward: true); count += 1; expectConfirmations(count, app, "\(flow) a turn from the start")

        // The end of the book: reading onto it finishes the book, once.
        showControls(app)
        app.sliders["readingProgress"].adjust(toNormalizedSliderPosition: 0.97)
        jumpsAfterReading += 1
        expectProbe(app, "\(flow) the slider toward the end") { $0.jumps > jumps }
        for _ in 0..<10 where probe(app).finishes.isEmpty {
            turn(forward: true)
            Thread.sleep(forTimeInterval: 1.5)
        }
        state = probe(app)
        XCTAssertEqual(state.finishes, ["byReading"], "Reading onto the end finishes the book: \(state.summary)")
        capture("\(flow) the end of the book")
        let read = state.confirmations
        closeBook(app)
        state = expectProbe(app, "\(flow) spans filed at closing") { $0.open == "open -" && !$0.spans.isEmpty }
        XCTAssertEqual(state.spans.reduce(0) { $0 + (Int($1.components(separatedBy: "|")[2]) ?? 0) }, read, "Every confirmation is in a span: \(state.summary)")
        XCTAssertEqual(state.spans.last?.components(separatedBy: "|")[3], "closed", state.summary)
        XCTAssertEqual(Set(state.spans.map { $0.components(separatedBy: "|")[6] }).count, 1, "One sitting: \(state.summary)")
        XCTAssertEqual(state.spans.filter { $0.contains("|jump|") }.count, jumpsAfterReading, "A span closed by each jump that followed reading: \(state.summary)")

        // Reopening at the saved place, and leaving at once, earns nothing.
        let filed = state.spans.count
        openBook(app)
        Thread.sleep(forTimeInterval: 2)
        closeBook(app)
        state = probe(app)
        XCTAssertEqual(state.confirmations, read, state.summary)
        XCTAssertEqual(state.spans.count, filed, "Opening and leaving files nothing: \(state.summary)")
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
        count += 1; expectConfirmations(count, app, "PDF a swipe to the next page")
        // The slider is a jump; reading on from the start to the last page finishes the book.
        showControls(app)
        app.sliders["readingProgress"].adjust(toNormalizedSliderPosition: 0)
        // PDFKit pages through on the way, so one drag can be more than one jump; none earns anything.
        expectProbe(app, "the slider is a jump") { $0.jumps >= 1 }
        expectConfirmations(count, app, "PDF after the slider")
        for _ in 0..<3 { page(true); expectConfirmations(count, app, "PDF reading on to page \(count)") }
        var state = probe(app)
        XCTAssertEqual(state.finishes, ["byReading"], "The last page reached by reading finishes the book: \(state.summary)")
        capture("PDF the last page")
        closeBook(app)
        state = expectProbe(app, "the spans filed at closing") { $0.spans.count == 2 }
        XCTAssertEqual(state.fields(0)[3], "jump", state.summary)
        XCTAssertEqual(state.fields(1)[3], "closed", state.summary)
        XCTAssertEqual((Int(state.fields(0)[2]) ?? 0) + (Int(state.fields(1)[2]) ?? 0), count, state.summary)
    }

    // MARK: P2, listening is one span within 10 % of its wall time

    /// Listened seconds so far: the filed listened spans and the open one.
    private func listened(_ state: Probe) -> Double {
        let filed = state.spans.map { $0.components(separatedBy: "|") }.filter { $0[0] == "listened" }.reduce(0) { $0 + (Double($1[1]) ?? 0) }
        let open = state.open.dropFirst("open ".count).components(separatedBy: "|")
        return filed + (open.first == "listened" ? Double(open.count > 1 ? open[1] : "") ?? 0 : 0)
    }

    /// The plan's Listen list: a turn by hand while speaking adds no reading; playback goes on counting
    /// in the background; pausing stops the count.
    @MainActor func testATurnWhileSpeakingAddsNoReadingBackgroundCountsAndPausingStops() {
        let app = launch(Setup(book: nil, speech: true, background: true))
        openBook(app, title: "The Art of Noticing")
        showControls(app)
        app.buttons["Listen"].tap()
        XCTAssertTrue(app.buttons["listenFromPage"].waitForExistence(timeout: 8))
        app.buttons["listenFromPage"].tap()
        let player = app.otherElements["readerAudioPlayer"]
        expectation(for: NSPredicate(format: "value == %@", "Listening"), evaluatedWith: player)
        waitForExpectations(timeout: 20)
        expectProbe(app, "listening is under way", timeout: 20) { $0.open.hasPrefix("open listened|") }
        Thread.sleep(forTimeInterval: 6)

        // A turn by hand while speaking is not reading.
        tapTurn(app, forward: true)
        var state = expectProbe(app, "a turn while speaking is set aside") { $0.ignored >= 1 }
        XCTAssertEqual(state.confirmations, 0, "No reading while listening: \(state.summary)")
        XCTAssertFalse(state.spans.contains { $0.hasPrefix("read|") && !$0.hasPrefix("read|0.0|0|") }, "No read span: \(state.summary)")

        // In the background playback goes on counting.
        let before = listened(probe(app)), homeAt = Date()
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5))
        Thread.sleep(forTimeInterval: 20)
        app.activate()
        let away = Date().timeIntervalSince(homeAt)
        state = expectProbe(app, "the time away was listened", timeout: 20) { self.listened($0) >= before + away * 0.8 }
        let note = XCTAttachment(string: "before \(before) s, away \(String(format: "%.1f", away)) s\n\(state.summary)")
        note.name = "Clock: listening in the background"; note.lifetime = .keepAlways; add(note)
        XCTAssertEqual(state.confirmations, 0, state.summary)

        // Pausing stops the count.
        XCTAssertTrue(app.buttons["audioPlayPause"].waitForExistence(timeout: 5))
        app.buttons["audioPlayPause"].tap()
        expectation(for: NSPredicate(format: "value != %@", "Listening"), evaluatedWith: player)
        waitForExpectations(timeout: 10)
        let paused = expectProbe(app, "the listened span is filed at the pause") { !$0.open.hasPrefix("open listened|") }
        Thread.sleep(forTimeInterval: 8)
        state = probe(app)
        XCTAssertEqual(listened(state), listened(paused), accuracy: 0.5, "Nothing counts while paused: \(state.summary)")
        capture("Listening paused")
        if app.buttons["stopListening"].exists { app.buttons["stopListening"].tap() }
    }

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

/// Reading statistics, the offer and the small Settings screen (RS-2). The Library offers Keep reading
/// history once, between the tiles and Continue reading; history is off until it is kept.
/// `LEAF_UI_HISTORY_OFFER` shows the offer (other UI tests never see it).
final class ReadingHistoryOfferUITests: XCTestCase {
    @MainActor private func launch(_ app: XCUIApplication = XCUIApplication(), id: String = UUID().uuidString, theme: String = "day") -> XCUIApplication {
        continueAfterFailure = false
        app.launchArguments = ["--ui-testing", "-reader.scrolling", "NO", "-reader.theme", theme]
        app.launchEnvironment["LEAF_UI_TEST_ID"] = id
        app.launchEnvironment["LEAF_UI_SCENE_GEOMETRY_FIXTURE"] = "1"
        app.launchEnvironment["LEAF_UI_CHAT_MOCK"] = "1"
        app.launchEnvironment["LEAF_UI_HISTORY_OFFER"] = "1"
        app.launchEnvironment["LEAF_UI_HISTORY_PROBE"] = "1"
        // A minute of reading in three seconds, so the receipt shows minutes.
        app.launchEnvironment["LEAF_UI_HISTORY_CLOCK"] = "20"
        app.launch()
        setReaderOrientation(.portrait, app: app)
        registerSceneGeometryCleanup(app: app)
        return app
    }
    @MainActor private func confirmations(_ app: XCUIApplication) -> Int {
        let element = app.descendants(matching: .any)["historyProbe"].firstMatch
        guard element.waitForExistence(timeout: 10), let value = element.value as? String else { return -1 }
        return value.split(separator: "\n").first { $0.hasPrefix("confirmations ") }.flatMap { Int($0.dropFirst("confirmations ".count)) } ?? -1
    }
    @MainActor private func offer(_ app: XCUIApplication) -> XCUIElement { app.descendants(matching: .any)["historyOffer"].firstMatch }

    /// The offer's buttons, scrolled fully on screen above the tab bar.
    @MainActor private func revealOffer(_ app: XCUIApplication) {
        let keep = app.buttons["historyOfferKeep"], notNow = app.buttons["historyOfferNotNow"]
        XCTAssertTrue(keep.waitForExistence(timeout: 15))
        let bottom = app.tabBars.firstMatch.exists ? app.tabBars.firstMatch.frame.minY : app.frame.maxY
        for _ in 0..<6 where notNow.frame.maxY > bottom - 8 || keep.frame.maxY > bottom - 8 {
            app.scrollViews.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
                .press(forDuration: 0, thenDragTo: app.scrollViews.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)))
        }
    }
    /// Where the offer sits: below the tile row, above Continue reading, the tiles unchanged.
    @MainActor private func checkPlacement(_ app: XCUIApplication, _ name: String) {
        let card = offer(app), tiles = app.descendants(matching: .any)["libraryTiles"].firstMatch
        let shelf = app.descendants(matching: .any)["continueReadingShelf"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 15))
        XCTAssertTrue(tiles.exists)
        XCTAssertGreaterThanOrEqual(card.frame.minY, tiles.frame.maxY, "The offer is below the tiles")
        if shelf.exists { XCTAssertLessThanOrEqual(card.frame.maxY, shelf.frame.minY + 1, "The offer is above Continue reading") }
        XCTAssertTrue(app.buttons["openReadingPlaces"].exists && app.buttons["openSeries"].exists, "The tile row keeps its tiles")
        XCTAssertGreaterThanOrEqual(card.frame.minX, app.frame.minX); XCTAssertLessThanOrEqual(card.frame.maxX, app.frame.maxX)
        for text in ["Keep a reading history?", "It stays on this iPhone and in its backup. It uses no location and is separate from Where I read.",
                     "Includes Ask Leaf questions: how many, how they were asked and which model answered. No question or answer text is copied."] {
            XCTAssertTrue(card.staticTexts[text].exists, "The offer says “\(text)”")
        }
        capture(name)
    }
    @MainActor private func openFeaturedAndTurn(_ app: XCUIApplication, pages: Int) {
        app.selectTab("Library")
        let featured = app.buttons["featuredBook"]
        XCTAssertTrue(featured.waitForExistence(timeout: 15))
        tapVisibleLibraryCard(featured, app: app)
        XCTAssertTrue(app.staticTexts["Opening your book…"].waitForNonExistence(timeout: 60))
        let web = app.webViews["bookWebView"]
        XCTAssertTrue(web.waitForExistence(timeout: 20))
        XCTAssertTrue(web.staticTexts.firstMatch.waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 1.5)
        for _ in 0..<pages {
            web.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.25)).tap()
            Thread.sleep(forTimeInterval: 3)
        }
        if !app.buttons["closeBook"].exists { web.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).tap() }
        XCTAssertTrue(app.buttons["closeBook"].waitForExistence(timeout: 5))
        app.buttons["closeBook"].tap()
        XCTAssertTrue(app.buttons["featuredBook"].waitForExistence(timeout: 10))
    }
    @MainActor private func openHistorySettings(_ app: XCUIApplication) {
        app.selectTab("Settings")
        let row = app.buttons["openReadingHistory"]
        // Short drags at the side: a drag over the appearance sliders moves the slider, not the form.
        revealSettingsRow(row, app: app)
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        tapVisibleCentre(of: row, in: app)
        XCTAssertTrue(app.switches["historyEnabled"].waitForExistence(timeout: 8))
    }
    @MainActor private func receipt(_ app: XCUIApplication) -> String { app.staticTexts["historyReceipt"].label }

    @MainActor func testTheOfferIsShownOnceAndNotNowHidesItForGoodAndRecordsNothing() {
        let id = UUID().uuidString
        var app = launch(id: id)
        checkPlacement(app, "Library with the reading history offer")
        revealOffer(app)
        app.buttons["historyOfferNotNow"].tap()
        XCTAssertTrue(offer(app).waitForNonExistence(timeout: 5), "Not now hides the offer")
        openFeaturedAndTurn(app, pages: 2)
        XCTAssertEqual(confirmations(app), 0, "Nothing is recorded after Not now")
        // Answered for good: a new launch does not offer it again, and Settings says Off.
        app.terminate()
        app = launch(XCUIApplication(), id: id)
        XCTAssertTrue(app.buttons["featuredBook"].waitForExistence(timeout: 15))
        Thread.sleep(forTimeInterval: 1)
        XCTAssertFalse(offer(app).exists, "The offer is made once")
        openHistorySettings(app)
        XCTAssertEqual(app.switches["historyEnabled"].value as? String, "0")
        XCTAssertEqual(receipt(app), "Off")
        capture("Reading history settings, off")
    }

    @MainActor func testKeepTurnsItOnAndSettingsTurnsItOffAndOnAndClears() {
        let id = UUID().uuidString
        var app = launch(id: id, theme: "night")
        checkPlacement(app, "Library with the reading history offer, Night")
        revealOffer(app)
        app.buttons["historyOfferKeep"].tap()
        XCTAssertTrue(offer(app).waitForNonExistence(timeout: 5), "Keep hides the offer")
        openFeaturedAndTurn(app, pages: 3)
        XCTAssertEqual(confirmations(app), 3, "Kept: each turn is recorded")
        openHistorySettings(app)
        let toggle = app.switches["historyEnabled"]
        XCTAssertEqual(toggle.value as? String, "1")
        let since = receipt(app)
        XCTAssertTrue(since.hasPrefix("Since "), since)
        XCTAssertTrue(since.contains(" min") && !since.hasSuffix(" 0 min"), "The receipt shows the minutes read: \(since)")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label == %@", "On this iPhone and in its backup. Not synced. It holds no places and no text from your books or your questions, and Ask Leaf cannot read it.")).firstMatch.exists)
        capture("Reading history settings, on")
        // Off and on again; the history stays.
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        expectation(for: NSPredicate(format: "value == '0'"), evaluatedWith: toggle); waitForExpectations(timeout: 5)
        XCTAssertTrue(receipt(app).hasPrefix("Off · Since "), receipt(app))
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        expectation(for: NSPredicate(format: "value == '1'"), evaluatedWith: toggle); waitForExpectations(timeout: 5)
        XCTAssertEqual(receipt(app), since)
        // Clear, with its confirmation.
        let clear = app.buttons["historyClear"]
        revealSettingsRow(clear, app: app)
        tapVisibleCentre(of: clear, in: app)
        // The confirmation dialog's button is reported twice (the sheet and its action); tap the one on screen.
        let confirms = app.buttons.matching(identifier: "confirmHistoryClear")
        XCTAssertTrue(confirms.firstMatch.waitForExistence(timeout: 5))
        let confirm = confirms.allElementsBoundByIndex.first { $0.frame.height > 0 && visibleFrame(of: $0, in: app).height > 0 && $0.isHittable } ?? confirms.firstMatch
        capture("Clear reading history confirmation")
        confirm.tap()
        expectation(for: NSPredicate { _, _ in self.receipt(app).hasSuffix(" 0 min") }, evaluatedWith: nil); waitForExpectations(timeout: 5)
        XCTAssertTrue(receipt(app).hasPrefix("Since "), receipt(app))
        // Kept across launches, and not offered again.
        app.terminate()
        app = launch(XCUIApplication(), id: id, theme: "night")
        XCTAssertTrue(app.buttons["featuredBook"].waitForExistence(timeout: 15))
        Thread.sleep(forTimeInterval: 1)
        XCTAssertFalse(offer(app).exists, "The offer is made once")
        openHistorySettings(app)
        XCTAssertEqual(app.switches["historyEnabled"].value as? String, "1")
    }
}
