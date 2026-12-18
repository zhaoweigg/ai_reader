import XCTest

/// The Listen player and the book, with real Apple speech at volume 0: in a PDF, Follow keeps the
/// spoken line clear of everything that covers the page; and at every text size the player's
/// buttons stay apart and its status has room.
final class ListenPlayerClearUITests: XCTestCase {
    /// Full pages of short lines, enough for the fastest voice, with the foot of a page soon reached even at 1×.
    private static let text = (0..<16).map { PlainPDF.prose(page: $0, lines: 14, width: 22) }
    private static let book = PlainPDF.data(text, fontSize: 20, top: 44, spacing: 40)
    private static let stop = "book=Contents Location|plan=pages:2|from=pdf:0@0|stop=pdf:1@0.066667"

    @MainActor private func launch(speed: String = "1", theme: String = "day", portion: Bool = false, follows: Bool = true, textSize: String? = nil, failing: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "-reader.theme", theme, "-audio.speed.times", speed, "-audio.followsText", follows ? "YES" : "NO"]
        if let textSize { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategory" + textSize] }
        app.launchEnvironment["LEAF_UI_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["LEAF_UI_SCENE_GEOMETRY_FIXTURE"] = "1"
        app.launchEnvironment["LEAF_UI_CHAT_MOCK"] = "1"
        app.launchEnvironment[failing ? "LEAF_UI_FAILING_SPEECH" : "LEAF_UI_APPLE_SPEECH"] = "1"
        app.launchEnvironment["LEAF_UI_CONTENTS_BOOK"] = Self.book.base64EncodedString()
        app.launchEnvironment["LEAF_UI_CONTENTS_FORMAT"] = "pdf"
        app.launchEnvironment["LEAF_UI_CONTENTS_LOCATOR"] = "pdf:0"
        if portion { app.launchEnvironment["LEAF_UI_PORTION_FIXTURE"] = Self.stop }
        app.launch()
        setReaderOrientation(.portrait, app: app)
        addTeardownBlock { @MainActor in
            if app.state == .runningForeground { self.setReaderOrientation(.portrait, app: app) }
            app.terminate()
        }
        tapVisibleLibraryCard(app.buttons["book-Contents Location"], app: app)
        XCTAssertTrue(surface(app).waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Opening your book…"].waitForNonExistence(timeout: 60))
        return app
    }
    @MainActor private func surface(_ app: XCUIApplication) -> XCUIElement { app.descendants(matching: .any)["bookPDFView"].firstMatch }
    @MainActor private func player(_ app: XCUIApplication) -> XCUIElement { app.otherElements["readerAudioPlayer"] }
    @MainActor private func setControls(_ shown: Bool, _ app: XCUIApplication) {
        let close = app.buttons["closeBook"], chat = app.otherElements["readerChatPanel"]
        for _ in 0..<3 where close.exists != shown {
            // The middle of the book that nothing covers.
            let book = surface(app).frame, player = player(app).exists ? player(app).frame : .null
            var top = book.minY + (close.exists ? 60 : 0), bottom = book.maxY - (close.exists ? 130 : 0)
            if !player.isNull { if player.midY < book.midY { top = max(top, player.maxY) } else { bottom = min(bottom, player.minY) } }
            if chat.exists { bottom = min(bottom, chat.frame.minY) }
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: book.midX - app.frame.minX, dy: (top + bottom) / 2 - app.frame.minY)).tap()
            _ = shown ? close.waitForExistence(timeout: 2) : close.waitForNonExistence(timeout: 2)
        }
        XCTAssertEqual(close.exists, shown)
        Thread.sleep(forTimeInterval: 0.4)
    }
    @MainActor private func startListening(_ app: XCUIApplication) {
        setControls(true, app)
        app.buttons["Listen"].tap()
        XCTAssertTrue(app.buttons["listenFromPage"].waitForExistence(timeout: 5))
        app.buttons["listenFromPage"].tap()
    }
    @MainActor private func listen(_ app: XCUIApplication) {
        startListening(app)
        let playing = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Pause listening"), object: app.buttons["audioPlayPause"])
        XCTAssertEqual(XCTWaiter.wait(for: [playing], timeout: 20), .completed)
    }
    private struct Spoken { let line: CGRect; let text: String; let offset: CGPoint; let scale: Double }
    @MainActor private func spoken(_ app: XCUIApplication) -> Spoken? {
        guard let value = surface(app).value as? String,
              let report = try? JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any],
              let line = report["line"] as? [Double], let offset = report["offset"] as? [Double], let scale = (report["scale"] as? [Double])?.first else { return nil }
        return Spoken(line: CGRect(x: line[0], y: line[1], width: line[2], height: line[3]), text: (report["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                      offset: CGPoint(x: offset[0], y: offset[1]), scale: scale)
    }
    /// The book between whatever is above it and whatever is below it.
    @MainActor private func clearBook(_ app: XCUIApplication) -> ClosedRange<CGFloat> {
        // A page turned by Follow hides the controls, perhaps right now.
        func frame(_ element: XCUIElement) -> CGRect? { element.exists ? (try? element.snapshot())?.frame : nil }
        let book = surface(app).frame, player = player(app).frame, chat = frame(app.otherElements["readerChatPanel"])
        var top = book.minY, bottom = book.maxY
        if let header = frame(app.buttons["closeBook"]) {
            top = max(top, header.maxY)
            if chat == nil, let footer = frame(app.sliders["readingProgress"]) { bottom = min(bottom, footer.minY) }
        }
        if player.midY < book.midY { top = max(top, player.maxY) } else { bottom = min(bottom, player.minY) }
        if let chat { bottom = min(bottom, chat.minY) }
        if let pill = frame(app.buttons["returnToReading"]) { bottom = min(bottom, pill.minY) }
        XCTAssertGreaterThan(bottom, top)
        return top...max(top, bottom)
    }
    private func isClear(_ line: CGRect, _ clear: ClosedRange<CGFloat>) -> Bool { line.minY >= clear.lowerBound - 1 && line.maxY <= clear.upperBound + 1 }
    /// Watches the spoken line for a while, or until `done`; returns the lines seen.
    @MainActor @discardableResult
    private func watch(_ what: String, _ app: XCUIApplication, seconds: TimeInterval, until done: () -> Bool = { false }) -> [String] {
        let clear = clearBook(app), deadline = Date().addingTimeInterval(seconds)
        var seen: [String] = [], worst = "", partial = ""
        while Date() < deadline {
            guard let now = spoken(app) else { if done() { break }; continue }
            if seen.last != now.text { seen.append(now.text) }
            if !Self.text.contains(where: { $0.contains(now.text) }) { partial = now.text }
            // One reading can fall between the voice going on and the book following it, and
            // a page turned since hides the controls: look again at both.
            func lookAgain(at line: Spoken) {
                Thread.sleep(forTimeInterval: 0.3)
                let still = clearBook(app)
                if let again = spoken(app), again.text == line.text, !isClear(again.line, still) { worst = "\(again.text) at \(again.line), clear \(still)" }
            }
            if !isClear(now.line, clear) { lookAgain(at: now) }
            if done() {
                if let last = spoken(app) {
                    if seen.last != last.text { seen.append(last.text) }
                    if !isClear(last.line, clear) { lookAgain(at: last) }
                }
                break
            }
        }
        capture(what)
        if seen.isEmpty { continueAfterFailure = false } // There is nothing to check in the rest of the case.
        XCTAssertFalse(seen.isEmpty, "\(what): a line is spoken")
        XCTAssertEqual(worst, "", "\(what): the spoken line is covered")
        XCTAssertEqual(partial, "", "\(what): the whole line is marked")
        print("FOLLOW \(what): clear \(clear), \(seen.count) lines, \(seen.first ?? "") to \(seen.last ?? "")")
        return seen
    }
    @MainActor private func openChat(_ app: XCUIApplication) {
        app.buttons["openReaderChat"].tap()
        XCTAssertTrue(app.otherElements["readerChatPanel"].waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 0.6)
    }
    @MainActor private func closeChat(_ app: XCUIApplication) {
        app.buttons["closeReaderChat"].tap()
        XCTAssertTrue(app.otherElements["readerChatPanel"].waitForNonExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 0.6)
    }

    // MARK: Follow in a PDF

    @MainActor func testPDFFollowStaysClearAtNormalSpeedPortrait() { verifyFollow(speed: "1", .portrait) }
    @MainActor func testPDFFollowStaysClearAtNormalSpeedLandscape() { verifyFollow(speed: "1", .landscapeLeft) }
    @MainActor func testPDFFollowStaysClearAtFastestSpeedPortrait() { verifyFollow(speed: "4", .portrait) }
    @MainActor func testPDFFollowStaysClearAtFastestSpeedLandscape() { verifyFollow(speed: "4", .landscapeLeft) }

    @MainActor private func verifyFollow(speed: String, _ direction: UIDeviceOrientation) {
        continueAfterFailure = true
        let app = launch(speed: speed), place = "\(speed)x \(direction.isLandscape ? "landscape" : "portrait")"
        let pause = app.buttons["audioPlayPause"], slow = speed == "1"
        setReaderOrientation(direction, app: app)
        // The first lines of the document, under the player at the top, with Ask Leaf open.
        listen(app); pause.tap()
        openChat(app); pause.tap()
        watch("\(place) Ask Leaf open, first page", app, seconds: slow ? 12 : 4)
        if speed != "1" { setControls(true, app); watch("\(place) Ask Leaf open, controls up", app, seconds: 3); setControls(false, app) }
        closeChat(app)
        watch("\(place) player alone", app, seconds: slow ? 30 : 6)
        setControls(true, app)
        watch("\(place) controls up", app, seconds: slow ? 12 : 4)
        // Paused, Ask Leaf comes up over the line: it stays in view.
        pause.tap(); setControls(false, app); openChat(app)
        watch("\(place) paused, Ask Leaf open", app, seconds: 1)
        closeChat(app)
    }

    /// Going to the last page brings up the way-back pill, above the player and over the end of the document.
    @MainActor func testPDFFollowStaysClearToTheLastLinePortrait() { verifyLastPage(.portrait) }
    @MainActor func testPDFFollowStaysClearToTheLastLineLandscape() { verifyLastPage(.landscapeLeft) }

    @MainActor private func verifyLastPage(_ direction: UIDeviceOrientation) {
        continueAfterFailure = true
        for speed in ["1", "4"] {
            let app = launch(speed: speed), place = "\(speed)x \(direction.isLandscape ? "landscape" : "portrait") last page"
            setReaderOrientation(direction, app: app)
            setControls(true, app); app.sliders["readingProgress"].adjust(toNormalizedSliderPosition: 1)
            Thread.sleep(forTimeInterval: 0.6)
            listen(app)
            let pill = app.buttons["returnToReading"]
            XCTAssertTrue(pill.waitForExistence(timeout: 5), "\(place): the way-back pill shows")
            let last = Self.text.last?.last ?? ""
            let seen = watch(place, app, seconds: 60) { player(app).value as? String == "End of book" || spoken(app)?.text == last }
            // At 4× a line is over sooner than it can be read here.
            if speed == "1" {
                XCTAssertTrue(seen.contains(last), "The last line was spoken: \(seen)")
                XCTAssertTrue(pill.exists, "\(place): the pill is still there at the last line")
            }
            setControls(true, app)
            XCTAssertFalse(app.staticTexts["readerProgressLabel"].label == "100%", "Listening to the end finishes nothing")
            app.terminate()
        }
    }

    @MainActor func testPDFFollowStaysClearWithTodaysStopInThePlayer() {
        continueAfterFailure = true
        for (direction, textSize) in [(UIDeviceOrientation.portrait, "L"), (.landscapeLeft, "L"), (.portrait, "AccessibilityXXXL"), (.landscapeLeft, "AccessibilityXXXL")] {
            let app = launch(speed: "2", portion: true, textSize: textSize)
            let place = "Today's stop \(direction.isLandscape ? "landscape" : "portrait")\(textSize == "L" ? "" : ", largest text")"
            setReaderOrientation(direction, app: app)
            listen(app)
            let pauseThere = app.buttons["portionPauseThere"], keep = app.buttons["portionKeepListening"]
            XCTAssertTrue(pauseThere.waitForExistence(timeout: 5))
            watch("\(place) ahead", app, seconds: 5)
            pauseThere.tap(); Thread.sleep(forTimeInterval: 0.5)
            watch("\(place) will pause", app, seconds: 90) { keep.exists }
            // The player grows for Keep listening, over the line just spoken.
            Thread.sleep(forTimeInterval: 0.6)
            watch("\(place) paused", app, seconds: 1)
            assertPlayerReadable(app, large: textSize != "L", "\(place) paused")
            app.terminate()
        }
    }

    @MainActor func testPDFFollowKeepsZoomAndFollowOffMovesNothing() throws {
        continueAfterFailure = true
        var app = launch(speed: "4")
        surface(app).pinch(withScale: 2, velocity: 2)
        Thread.sleep(forTimeInterval: 1)
        listen(app)
        Thread.sleep(forTimeInterval: 0.6)
        let first = try XCTUnwrap(spoken(app))
        XCTAssertGreaterThan(first.scale, 1.2)
        for (shown, what) in [(true, "Zoomed, controls up"), (false, "Zoomed, player alone")] {
            setControls(shown, app); watch(what, app, seconds: 6)
            let now = try XCTUnwrap(spoken(app))
            XCTAssertEqual(now.scale, first.scale, accuracy: 0.001, what)
            XCTAssertEqual(now.offset.x, first.offset.x, accuracy: 1, what)
        }
        app.terminate()

        app = launch(speed: "4", follows: false)
        listen(app)
        let start = try XCTUnwrap(spoken(app)?.offset)
        for step in ["alone", "controls", "Ask Leaf"] {
            if step == "controls" { setControls(true, app) } else { setControls(false, app) }
            if step == "Ask Leaf" { openChat(app) }
            Thread.sleep(forTimeInterval: 4)
            XCTAssertEqual(spoken(app)?.offset, start, "Follow off, \(step)")
            capture("Follow off, \(step)")
        }
    }

    // MARK: The player at each text size

    @MainActor func testPlayerFitsEveryTextSizeDay() { verifyPlayer(theme: "day") }
    @MainActor func testPlayerFitsEveryTextSizeNight() { verifyPlayer(theme: "night") }

    @MainActor private func verifyPlayer(theme: String) {
        continueAfterFailure = true
        for (size, name) in [("L", "default"), ("AccessibilityM", "first accessibility"), ("AccessibilityXXXL", "largest")] {
            for portion in [false, true] {
                let app = launch(speed: "1.75", theme: theme, portion: portion, textSize: size)
                listen(app)
                app.buttons["audioPlayPause"].tap()
                for state in portion ? ["portrait", "landscape"] : ["portrait", "Ask Leaf", "landscape", "landscape, Ask Leaf"] {
                    if app.otherElements["readerChatPanel"].exists, !state.contains("Ask Leaf") { closeChat(app) }
                    if state == "landscape" { setReaderOrientation(.landscapeLeft, app: app) }
                    if state.contains("Ask Leaf") { openChat(app) }
                    Thread.sleep(forTimeInterval: 0.6)
                    let what = "\(name) \(theme)\(portion ? ", today's stop" : "") \(state)"
                    assertPlayerReadable(app, large: size != "L", what)
                    capture("Player \(what)")
                }
                app.terminate()
            }
        }
    }
    /// At the accessibility sizes the spoken text makes room for today's stop. An error and the
    /// answer to Mark use the same place, and still show.
    @MainActor func testPlayerTellsOfAMarkAndAnErrorBesideTodaysStop() {
        continueAfterFailure = true
        for (size, name) in [("L", "default"), ("AccessibilityM", "first accessibility"), ("AccessibilityXXXL", "largest")] {
            var app = launch(portion: true, textSize: size)
            listen(app); app.buttons["audioPlayPause"].tap()
            for direction: UIDeviceOrientation in [.portrait, .landscapeLeft] {
                let what = "\(name) \(direction.isLandscape ? "landscape" : "portrait")"
                setReaderOrientation(direction, app: app)
                XCTAssertTrue(app.staticTexts["portionListenStatus"].exists, what)
                XCTAssertEqual(app.staticTexts["spokenPassage"].exists, size == "L", what)
                let saved = app.staticTexts["spokenMarkFeedback"]
                app.buttons["markSpokenSentence"].tap()
                XCTAssertTrue(saved.waitForExistence(timeout: 3), what)
                capture("Mark saved, \(what)")
                if saved.exists {
                    XCTAssertEqual(saved.label, "Highlight saved", what)
                    XCTAssertTrue(player(app).frame.insetBy(dx: -1, dy: -1).contains(saved.frame), what)
                }
                XCTAssertTrue(saved.waitForNonExistence(timeout: 6), what)
            }
            app.terminate()

            app = launch(portion: true, textSize: size, failing: true)
            startListening(app)
            let error = player(app).staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "No Enhanced or Premium Apple voice")).firstMatch
            for direction: UIDeviceOrientation in [.portrait, .landscapeLeft] {
                let what = "\(name) \(direction.isLandscape ? "landscape" : "portrait")"
                setReaderOrientation(direction, app: app)
                XCTAssertTrue(error.waitForExistence(timeout: 10), what)
                XCTAssertFalse(app.staticTexts["portionListenStatus"].exists, "After a failure the player has no row for today's stop, \(what)")
                if error.exists { XCTAssertTrue(player(app).frame.insetBy(dx: -1, dy: -1).contains(error.frame), what) }
                XCTAssertTrue(app.frame.insetBy(dx: -1, dy: -1).contains(player(app).frame), what)
                capture("Error, \(what)")
            }
            app.terminate()
        }
    }
    @MainActor private func assertPlayerReadable(_ app: XCUIApplication, large: Bool, _ what: String) {
        let ids = ["listeningSettings", "playbackSpeed", "audioPrevious", "audioPlayPause", "audioNext", "markSpokenSentence", "stopListening", "portionPauseThere", "portionKeepListening"]
        let frames = ids.compactMap { id in app.buttons[id].exists ? (id, app.buttons[id].frame) : nil }
        XCTAssertGreaterThanOrEqual(frames.count, 7, what)
        let player = player(app).frame
        print("PLAYER \(what): \(player) " + frames.map { "\($0.0)=\($0.1)" }.joined(separator: " "))
        for (index, (id, frame)) in frames.enumerated() {
            XCTAssertTrue(player.insetBy(dx: -1, dy: -1).contains(frame), "\(what): \(id) \(frame) is in the player \(player)")
            if large {
                XCTAssertGreaterThanOrEqual(frame.width, 43.5, "\(what): \(id)")
                XCTAssertGreaterThanOrEqual(frame.height, 43.5, "\(what): \(id)")
            }
            for (other, otherFrame) in frames[(index + 1)...] {
                let shared = frame.intersection(otherFrame)
                XCTAssertTrue(shared.isNull || shared.width < 1 || shared.height < 1, "\(what): \(id) \(frame) and \(other) \(otherFrame)")
            }
        }
        XCTAssertTrue(app.frame.insetBy(dx: -1, dy: -1).contains(player), "\(what): the player is on the screen")
    }
}
