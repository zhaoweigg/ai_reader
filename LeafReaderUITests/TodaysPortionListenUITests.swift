import XCTest

/// Today's portion with Listen (TP-9), with real Apple speech in the simulator: a portion set
/// while listening, the pause after a whole sentence and Keep listening; a stop set while reading
/// with "Pause there"; a stop from another device that never pauses; the pause in the background
/// and the system's Play command; and the player beside the line, Ask Leaf and the way back.
/// The text PDF sample pauses at the end of its stop page.
///
/// Leaf's speaking pace is fixed at 1 character a second for the run, so "5 min of listening"
/// is about 300 characters, some 20 seconds of real speech at 1×; at 2.5× it is 750 in the same time.
final class TodaysPortionListenUITests: XCTestCase {
    /// The end of the third sentence of The Art of Noticing's first paragraph.
    static let readingStop = "stop=epubcfi(/6/2!/4/4/1:161)@0.02|from=epubcfi(/6/2!/4/4/1:0)@0"

    struct Setup {
        var flow = "Pages"
        var theme = "day"
        var fixture: String?
        var otherDevice: String?
        var background = false
        var speed = "1"
    }

    @MainActor private func launch(_ setup: Setup) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "-reader.scrolling", setup.flow == "Scroll" ? "YES" : "NO", "-reader.theme", setup.theme,
                               "-reader.fontSize", "19", "-audio.speed.times", setup.speed, "-audio.followsText", "YES"]
        app.launchEnvironment["LEAF_UI_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["LEAF_UI_PORTION_PROBE"] = "1"
        app.launchEnvironment["LEAF_UI_SCENE_GEOMETRY_FIXTURE"] = "1"
        app.launchEnvironment["LEAF_UI_CHAT_MOCK"] = "1"
        app.launchEnvironment["LEAF_UI_APPLE_SPEECH"] = "1"
        app.launchEnvironment["LEAF_UI_LISTEN_PACE"] = "1"
        app.launchEnvironment["LEAF_UI_NOW_PLAYING"] = "1"
        if setup.background { app.launchEnvironment["LEAF_UI_BACKGROUND_AUDIO"] = "1" }
        if let fixture = setup.fixture { app.launchEnvironment["LEAF_UI_PORTION_FIXTURE"] = fixture }
        if let other = setup.otherDevice {
            app.launchEnvironment["LEAF_UI_SYNC_FIXTURE"] = "1"
            app.launchEnvironment["LEAF_UI_PORTION_OTHER_DEVICE"] = other
        }
        app.launch()
        setReaderOrientation(.portrait, app: app)
        addTeardownBlock { @MainActor in
            if app.state == .runningForeground { self.setReaderOrientation(.portrait, app: app) }
            app.terminate()
        }
        return app
    }

    // MARK: Helpers

    /// The book's surface: the web view, or the PDF view for the PDF tests.
    private var pdf = false
    @MainActor private func surface(_ app: XCUIApplication) -> XCUIElement {
        pdf ? app.descendants(matching: .any)["bookPDFView"].firstMatch : app.webViews["bookWebView"]
    }
    @MainActor private func element(_ id: String, _ app: XCUIApplication) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    @MainActor private func player(_ app: XCUIApplication) -> XCUIElement { app.otherElements["readerAudioPlayer"] }
    @MainActor private func status(_ app: XCUIApplication) -> XCUIElement { element("portionListenStatus", app) }

    /// Opens the featured book, or a library book by title: with the sync fixture the synced
    /// sample, opened on the other device moments ago, is the featured one.
    @MainActor private func openBook(_ app: XCUIApplication, title: String? = nil) {
        XCTAssertTrue(app.buttons["featuredBook"].waitForExistence(timeout: 15))
        if let title {
            // The grid is lazy: on a large screen the card appears once the library scrolls.
            tapVisibleLibraryCard(app.buttons["book-\(title)"], app: app)
        } else {
            app.buttons["featuredBook"].tap()
        }
        XCTAssertTrue(surface(app).waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Opening your book…"].waitForNonExistence(timeout: 60))
        XCTAssertTrue(waitProbe(app, timeout: 10) { $0["state"] != nil })
    }
    /// Shows the controls by tapping the book above the player.
    @MainActor private func showControls(_ app: XCUIApplication) {
        for _ in 0..<3 where !app.buttons["closeBook"].exists {
            let book = surface(app).frame
            let lower = player(app).exists ? min(book.maxY, player(app).frame.minY) : book.maxY
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: book.midX, dy: (book.minY + lower) / 2)).tap()
            if app.buttons["closeBook"].waitForExistence(timeout: 2) { break }
        }
        XCTAssertTrue(app.buttons["closeBook"].waitForExistence(timeout: 5))
    }
    @MainActor private func probe(_ app: XCUIApplication) -> [String: String] {
        let element = element("portionProbe", app)
        guard element.exists, let value = element.value as? String else { return [:] }
        var result: [String: String] = [:]
        for pair in value.split(separator: ";") {
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            if parts.count == 2 { result[parts[0]] = parts[1] }
        }
        return result
    }
    @MainActor @discardableResult
    private func waitProbe(_ app: XCUIApplication, timeout: TimeInterval = 8, _ condition: @escaping ([String: String]) -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition(probe(app)) { return true }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return condition(probe(app))
    }
    @MainActor private func nowPlaying(_ app: XCUIApplication) -> [String: Any] {
        let probe = app.staticTexts["nowPlayingProbe"]
        return (try? JSONSerialization.jsonObject(with: Data((probe.value as? String ?? "{}").utf8))) as? [String: Any] ?? [:]
    }
    @MainActor private func waitFor(_ what: String, timeout: TimeInterval, file: StaticString = #filePath, line: UInt = #line,
                                    _ condition: @escaping () -> Bool) {
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: timeout), .completed, what, file: file, line: line)
    }
    @MainActor private func listenFromPage(_ app: XCUIApplication) {
        showControls(app)
        app.buttons["Listen"].tap()
        XCTAssertTrue(app.buttons["listenFromPage"].waitForExistence(timeout: 5))
        app.buttons["listenFromPage"].tap()
        let pause = app.buttons["audioPlayPause"]
        XCTAssertTrue(pause.waitForExistence(timeout: 10))
        waitFor("Listen plays", timeout: 20) { pause.label == "Pause listening" }
    }
    @MainActor private func waitForStatus(_ app: XCUIApplication, _ text: String, timeout: TimeInterval = 10,
                                          file: StaticString = #filePath, line: UInt = #line) {
        let status = status(app)
        waitFor("The player says \(text); it says \(status.exists ? status.label : "nothing")", timeout: timeout, file: file, line: line) {
            status.exists && status.label.hasPrefix(text)
        }
    }
    /// The player's own controls and today's stop are clear of the line, the slider, the bar's buttons, the way back and Ask Leaf.
    @MainActor private func assertPlayerClear(_ app: XCUIApplication, _ context: String, file: StaticString = #filePath, line: UInt = #line) {
        showControls(app)
        let player = player(app)
        XCTAssertTrue(player.exists, context, file: file, line: line)
        assertOnScreen(player, in: app, overBars: true, "\(context): the player", file: file, line: line)
        var others: [(String, XCUIElement)] = [("line", element("portionLineRow", app)), ("slider", app.sliders["readingProgress"]),
                                                ("Contents", app.buttons["Contents"]), ("Appearance", app.buttons["Appearance"]),
                                                ("way back", app.buttons["returnToReading"])]
        for (name, other) in others where other.exists && !other.frame.isEmpty {
            // The way back rests on the player: their rounded edges share 1.5 points, where the player has no buttons.
            let edge = name == "way back" ? 2.0 : 0
            XCTAssertFalse(player.frame.insetBy(dx: 0, dy: edge).intersects(other.frame), "\(context): the player \(player.frame) overlaps \(name) \(other.frame)", file: file, line: line)
        }
        for button in player.buttons.allElementsBoundByIndex {
            for pill in ["returnToReading", "dismissReturnPoint"].map({ app.buttons[$0] }) where pill.exists {
                XCTAssertFalse(button.frame.intersects(pill.frame), "\(context): \(pill.identifier) \(pill.frame) takes touches from the player's \(button.identifier) \(button.frame)", file: file, line: line)
            }
        }
        // Ask Leaf floats over the reader; it never covers today's stop in the player.
        others = [("Keep listening", app.buttons["portionKeepListening"]), ("Pause there", app.buttons["portionPauseThere"]),
                  ("status", status(app))]
        let launcher = app.buttons["openReaderChat"]
        for (name, control) in others where control.exists && launcher.exists {
            XCTAssertFalse(control.frame.intersects(launcher.frame), "\(context): Ask Leaf \(launcher.frame) covers \(name) \(control.frame)", file: file, line: line)
        }
        try? captureReaderFrames(context, app: app)
    }

    // MARK: Set while listening, the pause, Keep listening

    @MainActor func testSetWhileListeningPausesOnceAndKeepListeningCarriesOnInPagesNight() { verifySetWhileListening(Setup(flow: "Pages", theme: "night")) }
    @MainActor func testSetWhileListeningPausesOnceAndKeepListeningCarriesOnInScroll() { verifySetWhileListening(Setup(flow: "Scroll", speed: "2.5")) }

    @MainActor private func verifySetWhileListening(_ setup: Setup) {
        continueAfterFailure = false
        let app = launch(setup)
        let name = setup.flow
        openBook(app)
        listenFromPage(app)
        // The line opens the sheet while narration goes on.
        showControls(app)
        let line = app.buttons["portionLine"]
        XCTAssertTrue(line.waitForExistence(timeout: 5))
        tapVisibleCentre(of: line, in: app)
        XCTAssertTrue(app.buttons["portionMark"].waitForExistence(timeout: 5))
        app.buttons["portionMinutes-5"].tap()
        let header = app.staticTexts["portionPreviewMinutes"]
        XCTAssertTrue(header.waitForExistence(timeout: 15), "The preview: \(element("portionPreviewError", app).label)")
        waitFor("About 4 or 5 min of listening: \(header.label)", timeout: 10) { ["About 4 min of listening", "About 5 min of listening"].contains(header.label) }
        XCTAssertTrue(element("portionPreviewFrom", app).label.contains("the sentence being read"), element("portionPreviewFrom", app).label)
        XCTAssertTrue(element("portionPreviewSpeed", app).label.contains("\(setup.speed)× speed"), element("portionPreviewSpeed", app).label)
        XCTAssertTrue(element("portionPaceNote", app).label.contains("speaking pace"))
        XCTAssertFalse(app.segmentedControls["portionStart"].exists, "While Listen plays, the portion starts at the spoken sentence")
        let pauses = app.switches["portionListenPauses"].exists ? app.switches["portionListenPauses"] : element("portionListenPauses", app)
        XCTAssertTrue(pauses.exists, "Listen will pause here, said before anything is marked")
        XCTAssertEqual(pauses.value as? String, "1", "On by default")
        capture("\(name) 13 set while listening")
        app.buttons["portionMark"].tap()
        XCTAssertTrue(app.buttons["portionMark"].waitForNonExistence(timeout: 10), "Mark my stop closes the sheet")
        XCTAssertTrue(waitProbe(app) { $0["painted"] == "1" }, "The stop is painted: \(probe(app))")

        // The player says so beforehand, and pauses once at the stop.
        waitForStatus(app, "Listen will pause at today's stop")
        let pause = app.buttons["audioPlayPause"]
        XCTAssertEqual(pause.label, "Pause listening")
        waitForStatus(app, "Paused at today's stop", timeout: 90)
        XCTAssertEqual(pause.label, "Resume listening")
        XCTAssertEqual(player(app).value as? String, "Paused at today's stop")
        XCTAssertEqual(probe(app)["passed"], "1", "Hearing the stop passes it: \(probe(app))")
        XCTAssertEqual(nowPlaying(app)["rate"] as? Double, 0, "The Lock Screen player shows the pause")
        capture("\(name) 14 Listen paused at the stop")
        assertPlayerClear(app, "\(name) paused at the stop")
        XCTAssertEqual(app.buttons["portionLine"].label, "Past today's stop")
        capture("\(name) paused at the stop, controls up")

        // Keep listening: one tap carries on, and it never pauses twice.
        app.buttons["portionKeepListening"].tap()
        waitFor("Listen plays again", timeout: 10) { pause.label == "Pause listening" }
        waitForStatus(app, "Listening · past today's stop")
        capture("\(name) listening past today's stop")
        Thread.sleep(forTimeInterval: 8)
        XCTAssertEqual(pause.label, "Pause listening", "No second pause")
        XCTAssertFalse(app.buttons["portionKeepListening"].exists)
        setReaderOrientation(.landscapeLeft, app: app)
        assertPlayerClear(app, "\(name) past the stop, landscape")
        capture("\(name) past the stop, landscape")
        app.buttons["stopListening"].tap()
    }

    // MARK: A stop set while reading, Pause there, the way back

    @MainActor func testAStopSetWhileReadingPausesOnlyAfterPauseThereInScroll() {
        continueAfterFailure = false
        let app = launch(Setup(flow: "Scroll", fixture: Self.readingStop, speed: "0.75"))
        openBook(app)
        XCTAssertTrue(waitProbe(app) { $0["painted"] == "1" }, "The stop set while reading is painted: \(probe(app))")
        listenFromPage(app)
        // Shown, never armed by surprise: the player offers Pause there. Chosen at once, before speech gets there.
        waitForStatus(app, "Today's stop is ahead")
        XCTAssertTrue(app.buttons["portionPauseThere"].exists)
        capture("Scroll today's stop ahead with Pause there")
        app.buttons["portionPauseThere"].tap()
        waitForStatus(app, "Listen will pause at today's stop")
        waitForStatus(app, "Paused at today's stop", timeout: 60)
        XCTAssertEqual(probe(app)["passed"], "1")

        // The way back up beside the paused player: a jump with the slider.
        showControls(app)
        app.sliders["readingProgress"].adjust(toNormalizedSliderPosition: 0.6)
        XCTAssertTrue(app.buttons["returnToReading"].waitForExistence(timeout: 10), "The way back shows after a jump")
        XCTAssertEqual(player(app).value as? String, "Paused at today's stop", "A jump leaves the pause as it was")
        assertPlayerClear(app, "Scroll paused, way back up")
        capture("Scroll paused at the stop with the way back")
        setReaderOrientation(.landscapeLeft, app: app)
        assertPlayerClear(app, "Scroll paused, way back up, landscape")
        capture("Scroll paused at the stop with the way back, landscape")
        // The tightest place for the way back: between the header and the tall player. Its X still has 44 points.
        let area = app.buttons["dismissReturnPoint"].frame
        print("AREA Scroll landscape, paused at the stop: \(area), label \(app.buttons["returnToReading"].frame)")
        XCTAssertGreaterThanOrEqual(area.height, 43.5); XCTAssertGreaterThanOrEqual(area.width, 56)
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: area.midX - app.frame.minX, dy: area.minY + 1 - app.frame.minY)).tap()
        XCTAssertTrue(app.buttons["returnToReading"].waitForNonExistence(timeout: 4), "The top edge of the X closes the way back")
        XCTAssertTrue(app.buttons["closeBook"].exists)
        XCTAssertEqual(player(app).value as? String, "Paused at today's stop")
        app.buttons["portionKeepListening"].tap()
        waitForStatus(app, "Listening · past today's stop")
        app.buttons["stopListening"].tap()
    }

    // MARK: A stop from another device

    @MainActor func testAStopFromAnotherDeviceNeverPausesInPages() {
        continueAfterFailure = false
        let app = launch(Setup(flow: "Pages", otherDevice: "book=The Art of Noticing|" + Self.readingStop, speed: "0.75"))
        // Not the featured book: that is the synced sample the fixture's other device opened.
        openBook(app, title: "The Art of Noticing")
        showControls(app)
        XCTAssertTrue(app.staticTexts["readerBookTitle"].label.contains("The Art of Noticing"), "The book the other device's record is for")
        XCTAssertTrue(waitProbe(app, timeout: 20) { $0["painted"] == "1" }, "The other device's stop arrives and is painted: \(probe(app))")
        listenFromPage(app)
        waitForStatus(app, "Today's stop is ahead")
        assertPlayerClear(app, "Pages Pause there offered")
        capture("Pages another device's stop ahead with Pause there")
        let pause = app.buttons["audioPlayPause"]
        // Narration plays on through it; hearing it still passes it.
        let deadline = Date().addingTimeInterval(60)
        var paused = false
        while Date() < deadline, probe(app)["passed"] != "1" {
            if app.buttons["portionKeepListening"].exists || pause.label == "Resume listening" { paused = true; break }
            Thread.sleep(forTimeInterval: 0.5)
        }
        XCTAssertFalse(paused, "A stop from another device never pauses unless chosen here")
        XCTAssertEqual(probe(app)["passed"], "1", "Hearing it passes it: \(probe(app))")
        waitForStatus(app, "Listening · past today's stop")
        XCTAssertEqual(pause.label, "Pause listening")
        capture("Pages another device's stop, played through")
        app.buttons["stopListening"].tap()
    }

    // MARK: The pause in the background, then the system's Play

    @MainActor func testThePauseComesInTheBackgroundAndTheSystemPlayCommandCarriesOn() throws {
        continueAfterFailure = false
        let app = launch(Setup(flow: "Pages", theme: "night", fixture: Self.readingStop, background: true, speed: "0.75"))
        openBook(app)
        XCTAssertTrue(waitProbe(app) { $0["painted"] == "1" })
        listenFromPage(app)
        waitForStatus(app, "Today's stop is ahead")
        app.buttons["portionPauseThere"].tap()
        waitForStatus(app, "Listen will pause at today's stop")
        let homeAt = ProcessInfo.processInfo.systemUptime
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5))
        Thread.sleep(forTimeInterval: 24)
        let activatingAt = ProcessInfo.processInfo.systemUptime
        app.activate()
        let value = try XCTUnwrap(app.staticTexts["spokenPassage"].value as? String)
        let proof = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any])
        let stoppedAt = try XCTUnwrap(proof["stop"] as? Double)
        let attachment = XCTAttachment(string: "home=\(homeAt); activating=\(activatingAt); \(value)")
        attachment.name = "The pause at today's stop came in the background"; attachment.lifetime = .keepAlways; add(attachment)
        XCTAssertGreaterThan(stoppedAt, homeAt, "Paused after leaving the app")
        XCTAssertLessThan(stoppedAt, activatingAt - 1, "Paused before returning")
        XCTAssertEqual(proof["stopOffset"] as? Int, 161)
        waitForStatus(app, "Paused at today's stop")
        XCTAssertEqual(nowPlaying(app)["rate"] as? Double, 0, "The Lock Screen shows the pause: \(nowPlaying(app))")
        capture("Background pause, on return")

        // The system's Play, as the Lock Screen sends it: carries on, no unlocking, no second pause.
        let remote = app.buttons["nowPlayingRemotePlay"]
        XCTAssertTrue(remote.exists)
        remote.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        waitFor("The system player plays: \(nowPlaying(app))", timeout: 10) { self.nowPlaying(app)["rate"] as? Double == 1 }
        waitForStatus(app, "Listening · past today's stop")
        XCTAssertEqual(app.buttons["audioPlayPause"].label, "Pause listening")
        app.buttons["stopListening"].tap()
    }

    // MARK: A text PDF: the pause at the end of the stop page

    static let pdfTitle = "Notes from the Coast"
    /// Today's stop at the end of page 2 of the 4-page sample, from page 1.
    static let pdfStop = "book=Notes from the Coast|plan=pages:2|from=pdf:0@0|stop=pdf:1@0.333333"

    @MainActor private func openPDF(_ app: XCUIApplication) {
        pdf = true
        openBook(app, title: Self.pdfTitle)
        showControls(app)
        XCTAssertTrue(app.staticTexts["readerBookTitle"].label.contains(Self.pdfTitle), "The PDF is open")
    }

    @MainActor func testSetWhileListeningPausesAtTheEndOfTheStopPageAndKeepListeningCarriesOnInPDF() {
        continueAfterFailure = false
        let app = launch(Setup(speed: "0.75"))
        openPDF(app)
        listenFromPage(app)
        showControls(app)
        let line = app.buttons["portionLine"]
        XCTAssertTrue(line.waitForExistence(timeout: 5))
        tapVisibleCentre(of: line, in: app)
        XCTAssertTrue(app.buttons["portionMark"].waitForExistence(timeout: 5))
        // One page, the one being read: Other, from the keyboard. Carrying on then has a page to go on to.
        // Following the narration finishes nothing, also on the last page (PDFListenFollowTests).
        app.buttons["portionPagesOther"].tap()
        let field = app.textFields["portionOtherPages"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        if !field.hasFocus { field.tap() }
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "Other needs the software keyboard")
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 3) + "1")
        let from = element("portionPreviewFrom", app), to = element("portionPreviewTo", app)
        waitFor("One page: \(element("portionPreviewMinutes", app).label)", timeout: 15) { self.element("portionPreviewMinutes", app).label == "1 page" }
        XCTAssertTrue(from.label.contains("the page being read · page "), from.label)
        let fromPage = Int(from.label.components(separatedBy: "page ").last ?? "") ?? 0
        XCTAssertTrue(fromPage > 0 && fromPage < 4, from.label)
        XCTAssertTrue(to.label.hasSuffix("page \(fromPage)"), "To the end of that page: \(to.label)")
        XCTAssertFalse(element("portionPreviewSpeed", app).exists, "Pages, not minutes of listening")
        XCTAssertFalse(app.staticTexts["portionPaceNote"].exists)
        let pauses = app.switches["portionListenPauses"].exists ? app.switches["portionListenPauses"] : element("portionListenPauses", app)
        XCTAssertTrue(pauses.exists, "Listen will pause here, said before anything is marked")
        XCTAssertTrue(app.staticTexts["At the end of the page. One tap carries on."].exists, "A PDF pauses at the end of the page")
        XCTAssertEqual(pauses.value as? String, "1", "On by default")
        capture("PDF 13 set while listening")
        let mark = app.buttons["portionMark"]
        waitFor("Mark my stop is enabled", timeout: 10) { mark.isEnabled }
        mark.tap()
        XCTAssertTrue(mark.waitForNonExistence(timeout: 10), "Mark my stop closes the sheet")
        XCTAssertTrue(waitProbe(app) { $0["painted"] == "1" }, "The stop is painted: \(probe(app))")

        waitForStatus(app, "Listen will pause at today's stop")
        let pause = app.buttons["audioPlayPause"]
        waitForStatus(app, "Paused at today's stop", timeout: 120)
        XCTAssertEqual(pause.label, "Resume listening")
        XCTAssertEqual(probe(app)["passed"], "1", "Hearing the stop passes it: \(probe(app))")
        XCTAssertEqual(nowPlaying(app)["rate"] as? Double, 0, "The Lock Screen player shows the pause")
        capture("PDF 14 Listen paused at the end of the stop page")
        assertPlayerClear(app, "PDF paused at the stop")
        capture("PDF paused at the stop, controls up")
        app.buttons["portionKeepListening"].tap()
        waitFor("Listen plays again", timeout: 10) { pause.label == "Pause listening" }
        waitForStatus(app, "Listening · past today's stop")
        app.buttons["stopListening"].tap()
    }

    @MainActor func testAStopSetWhileReadingPausesOnlyAfterPauseThereInPDF() {
        continueAfterFailure = false
        let app = launch(Setup(fixture: Self.pdfStop, speed: "0.75"))
        openPDF(app)
        XCTAssertTrue(waitProbe(app) { $0["painted"] == "1" }, "The stop on page 2 is painted: \(probe(app))")
        listenFromPage(app)
        waitForStatus(app, "Today's stop is ahead")
        app.buttons["portionPauseThere"].tap()
        waitForStatus(app, "Listen will pause at today's stop")
        assertPlayerClear(app, "PDF Pause there chosen")
        waitForStatus(app, "Paused at today's stop", timeout: 120)
        XCTAssertEqual(probe(app)["passed"], "1")
        setReaderOrientation(.landscapeLeft, app: app)
        assertPlayerClear(app, "PDF paused at the stop, landscape")
        capture("PDF paused at the stop, landscape")
        setReaderOrientation(.portrait, app: app)
        app.buttons["portionKeepListening"].tap()
        waitForStatus(app, "Listening · past today's stop")
        app.buttons["stopListening"].tap()
    }

    @MainActor func testAStopFromAnotherDeviceNeverPausesInPDF() {
        continueAfterFailure = false
        let app = launch(Setup(otherDevice: Self.pdfStop, speed: "0.75"))
        // Not the featured book: that is the synced sample the fixture's other device opened.
        openPDF(app)
        XCTAssertTrue(waitProbe(app, timeout: 20) { $0["painted"] == "1" }, "The other device's stop arrives and is painted: \(probe(app))")
        listenFromPage(app)
        waitForStatus(app, "Today's stop is ahead")
        let pause = app.buttons["audioPlayPause"]
        let deadline = Date().addingTimeInterval(120)
        var paused = false
        while Date() < deadline, probe(app)["passed"] != "1" {
            if app.buttons["portionKeepListening"].exists || pause.label == "Resume listening" { paused = true; break }
            Thread.sleep(forTimeInterval: 0.5)
        }
        XCTAssertFalse(paused, "A stop from another device never pauses unless chosen here")
        XCTAssertEqual(probe(app)["passed"], "1", "Hearing it passes it: \(probe(app))")
        waitForStatus(app, "Listening · past today's stop")
        capture("PDF another device's stop, played through")
        app.buttons["stopListening"].tap()
    }
}
