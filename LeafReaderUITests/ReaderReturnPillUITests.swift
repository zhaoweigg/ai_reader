import XCTest

/// The way-back pill's close button takes touches past the pill's edges. A touch anywhere in that
/// room closes the pill and moves nothing; beside and below it, everything keeps its own touches.
final class ReaderReturnPillUITests: XCTestCase {
    @MainActor private func launch(flow: String, theme: String = "day", textSize: String? = nil, speech: Bool = false,
                                   environment: [String: String] = [:]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "-reader.scrolling", flow == "Scroll" ? "YES" : "NO", "-reader.theme", theme]
        if let textSize { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategory" + textSize] }
        app.launchEnvironment = ["LEAF_UI_TEST_ID": UUID().uuidString, "LEAF_UI_SCENE_GEOMETRY_FIXTURE": "1",
                                 "LEAF_UI_ZLIB_MOCK": "1", "LEAF_UI_CHAT_MOCK": "1"].merging(environment) { $1 }
        if speech { app.launchEnvironment["LEAF_UI_APPLE_SPEECH"] = "1" }
        app.launch()
        setReaderOrientation(.portrait, app: app)
        registerSceneGeometryCleanup(app: app)
        return app
    }
    @MainActor private func openSample(_ flow: String, _ app: XCUIApplication) {
        if flow != "PDF" { XCTAssertTrue(app.buttons["featuredBook"].waitForExistence(timeout: 10)) }
        tapVisibleLibraryCard(app.buttons[flow == "PDF" ? "book-Notes from the Coast" : "featuredBook"], app: app)
        waitForBook(app)
    }
    @MainActor private func waitForBook(_ app: XCUIApplication) {
        XCTAssertTrue(app.buttons["openReaderChat"].waitForExistence(timeout: 60))
        XCTAssertTrue(app.staticTexts["Opening your book…"].waitForNonExistence(timeout: 60))
        XCTAssertTrue(surface(app).exists)
        if app.webViews["bookWebView"].exists { XCTAssertTrue(surface(app).staticTexts.firstMatch.waitForExistence(timeout: 10)) }
    }
    @MainActor private func surface(_ app: XCUIApplication) -> XCUIElement {
        let web = app.webViews["bookWebView"]
        return web.exists ? web : app.descendants(matching: .any)["bookPDFView"].firstMatch
    }
    @MainActor private func back(_ app: XCUIApplication) -> XCUIElement { app.buttons["returnToReading"] }
    @MainActor private func close(_ app: XCUIApplication) -> XCUIElement { app.buttons["dismissReturnPoint"] }
    @MainActor private func player(_ app: XCUIApplication) -> XCUIElement { app.otherElements["readerAudioPlayer"] }
    @MainActor private func touch(_ point: CGPoint, _ app: XCUIApplication, held: TimeInterval? = nil) {
        let spot = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: point.x - app.frame.minX, dy: point.y - app.frame.minY))
        if let held { spot.press(forDuration: held) } else { spot.tap() }
    }
    /// Shows or hides the controls with a tap on the book, clear of what floats over it.
    @MainActor private func setControls(_ shown: Bool, _ app: XCUIApplication) {
        let header = app.buttons["closeBook"]
        for _ in 0..<3 where header.exists != shown {
            let book = surface(app).frame
            var bottom = book.maxY - 40
            for other in [close(app), player(app), app.otherElements["readerChatPanel"]] where other.exists && !other.frame.isEmpty { bottom = min(bottom, other.frame.minY) }
            // Just above them while the controls show: at the largest text the header is tall.
            touch(CGPoint(x: book.midX, y: header.exists ? bottom - 14 : (book.minY + 56 + bottom) / 2), app)
            _ = shown ? header.waitForExistence(timeout: 3) : header.waitForNonExistence(timeout: 3)
        }
        XCTAssertEqual(header.exists, shown)
        Thread.sleep(forTimeInterval: 0.4)
    }
    /// The place on screen: every visible line of a web page with its position, or a PDF's scroll offset.
    @MainActor private func readPlace(_ app: XCUIApplication) -> String {
        let book = surface(app)
        guard book.elementType == .webView else {
            let report = (book.value as? String).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
            return "\((report?["offset"] as? [Double] ?? []).map { Int($0.rounded()) })"
        }
        guard let root = try? book.snapshot() else { return "" }
        var lines: [String] = []
        func walk(_ element: any XCUIElementSnapshot) {
            if element.elementType == .staticText, element.frame.intersects(root.frame.insetBy(dx: 1, dy: 1)) {
                lines.append("\(element.label.prefix(24)) @\(Int(element.frame.minX.rounded())),\(Int(element.frame.minY.rounded()))")
            }
            element.children.forEach(walk)
        }
        walk(root)
        return lines.joined(separator: " | ")
    }
    @MainActor private func place(_ app: XCUIApplication) -> String {
        var last = readPlace(app)
        for _ in 0..<20 {
            Thread.sleep(forTimeInterval: 0.3)
            let now = readPlace(app)
            if now == last, now.count > 2 { return now }
            last = now
        }
        XCTFail("The page does not come to rest")
        return last
    }
    /// The same first line within a line's height.
    private func isNear(_ one: String, _ other: String) -> Bool {
        func first(_ place: String) -> (Substring, Int)? {
            guard let line = place.components(separatedBy: " | ").first, let at = line.lastIndex(of: "@"),
                  let y = line[at...].split(separator: ",").last.flatMap({ Int($0) }) else { return nil }
            return (line[..<at], y)
        }
        guard let one = first(one), let other = first(other) else { return false }
        return one.0 == other.0 && abs(one.1 - other.1) <= 32
    }
    /// Jumps with the slider, which brings the pill up; leaves the controls as asked.
    @MainActor private func jump(to position: CGFloat, _ app: XCUIApplication, controls: Bool) {
        setControls(true, app)
        app.sliders["readingProgress"].adjust(toNormalizedSliderPosition: position)
        XCTAssertTrue(back(app).waitForExistence(timeout: 8), "A jump offers the way back")
        Thread.sleep(forTimeInterval: 0.6)
        setControls(controls, app)
    }
    /// Records the button's area, and what it must stay clear of.
    @MainActor @discardableResult
    private func measure(_ state: String, _ app: XCUIApplication, minimum: CGFloat = 56) throws -> (label: CGRect, area: CGRect) {
        let label = back(app).frame, area = close(app).frame
        let size = "AREA \(state): \(Int(area.width.rounded())) x \(Int(area.height.rounded())), past the pill by "
            + "\(label.minY - area.minY) above and \(area.maxY - label.maxY) below; area \(area), label \(label) “\(back(app).label)”"
        print(size)
        let note = XCTAttachment(string: size); note.name = "Area " + state; note.lifetime = .keepAlways; add(note)
        XCTAssertGreaterThanOrEqual(area.width, 56, state)
        XCTAssertGreaterThanOrEqual(area.height, minimum - 0.5, state)
        XCTAssertGreaterThanOrEqual(area.minX, label.maxX - 0.5, "\(state): Back to and the X share no point")
        XCTAssertLessThanOrEqual(area.minX, label.maxX + 0.5, "\(state): no gap between them")
        XCTAssertTrue(app.frame.contains(area) && app.frame.contains(label), "\(state): on the screen")
        let neighbours: [(String, XCUIElement)] = [("Ask Leaf", app.buttons["openReaderChat"]), ("its theme button", app.buttons["openReaderThemes"]), ("the portion line", app.otherElements["portionLineRow"]),
            ("the slider", app.sliders["readingProgress"]), ("Close book", app.buttons["closeBook"]), ("the bookmark", app.buttons["toggleBookmark"]),
            ("the player", player(app)), ("Ask Leaf's panel", app.otherElements["readerChatPanel"]),
            ("the next volume", app.descendants(matching: .any)["nextVolume"].firstMatch)]
        for (name, other) in neighbours where other.exists && !other.frame.isEmpty {
            // The pill's lower edge rests on the player's upper one.
            let shared = area.intersection(other.frame)
            XCTAssertTrue(shared.isNull || shared.height <= 2 || shared.width <= 0.5, "\(state): \(area) reaches into \(name) \(other.frame)")
        }
        try captureReaderFrames(state, app: app)
        capture(state)
        return (label, area)
    }
    private enum Spot: String, CaseIterable {
        case top = "top edge", bottom = "bottom edge", right = "right edge", left = "left edge", corner = "lower right corner, held"
        func point(_ label: CGRect, _ area: CGRect) -> CGPoint {
            switch self {
            case .top: return CGPoint(x: area.midX, y: area.minY + 2)
            case .bottom: return CGPoint(x: area.midX, y: area.maxY - 2)
            case .right: return CGPoint(x: area.maxX - 2, y: label.midY)
            case .left: return CGPoint(x: area.minX + 2, y: label.midY)
            case .corner: return CGPoint(x: area.maxX - 3, y: area.maxY - 3)
            }
        }
    }
    /// One touch: the pill goes, and the page, the controls and the selection stay as they were.
    @MainActor private func assertCloses(_ spot: Spot, _ state: String, _ app: XCUIApplication) {
        let label = back(app).frame, area = close(app).frame, before = place(app), controls = app.buttons["closeBook"].exists
        touch(spot.point(label, area), app, held: spot == .corner ? 0.9 : nil)
        XCTAssertTrue(back(app).waitForNonExistence(timeout: 4), "\(state): the \(spot.rawValue) of \(area) closes the pill")
        XCTAssertEqual(place(app), before, "\(state): closing at the \(spot.rawValue) moves nothing")
        XCTAssertEqual(app.buttons["closeBook"].exists, controls, "\(state): the \(spot.rawValue) leaves the controls alone")
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'selection-'")).firstMatch.exists, "\(state): no selection")
    }

    // MARK: Every edge, in every state

    @MainActor func testCloseAreaInPages() throws { try verifyCloseArea("Pages", theme: "day") }
    @MainActor func testCloseAreaInScroll() throws { try verifyCloseArea("Scroll", theme: "night") }
    @MainActor func testCloseAreaInPDF() throws { try verifyCloseArea("PDF", theme: "paper") }

    @MainActor private func verifyCloseArea(_ flow: String, theme: String) throws {
        continueAfterFailure = false
        let app = launch(flow: flow, theme: theme)
        openSample(flow, app)
        var far = false
        func jumpOn(controls: Bool) { far.toggle(); jump(to: far ? 1 : 0.35, app, controls: controls) }
        for direction in [UIDeviceOrientation.portrait, .landscapeLeft] {
            setReaderOrientation(direction, app: app)
            for controls in [true, false] {
                let state = "\(flow) \(direction.isLandscape ? "landscape" : "portrait"), controls \(controls ? "up" : "down")"
                for spot in Spot.allCases {
                    jumpOn(controls: controls)
                    if spot == .top { try measure(state, app) }
                    assertCloses(spot, state, app)
                }
            }
            // Just left of the border the pill still goes back, to the very place.
            let name = "\(flow) \(direction.isLandscape ? "landscape" : "portrait")"
            setControls(true, app)
            let origin = place(app)
            jumpOn(controls: true)
            XCTAssertNotEqual(place(app), origin)
            touch(CGPoint(x: close(app).frame.minX - 3, y: back(app).frame.midY), app)
            XCTAssertTrue(back(app).waitForNonExistence(timeout: 5), "\(name): just left of the border goes back")
            setControls(true, app)
            let returned = place(app)
            // Scroll comes back to the start of its top line, a few points from where the finger left it.
            XCTAssertTrue(returned == origin || flow == "Scroll" && isNear(returned, origin), "\(name): back at the place before the jump, \(origin), not \(returned)")
            // Just below the area the footer's own controls answer.
            jumpOn(controls: true)
            let area = close(app).frame, line = app.buttons["portionLine"], jumped = place(app)
            XCTAssertTrue(line.exists)
            touch(CGPoint(x: min(max(area.midX, line.frame.minX + 2), line.frame.maxX - 2), y: line.frame.minY + 2), app)
            XCTAssertTrue(app.buttons["portionMark"].waitForExistence(timeout: 6), "\(name): Today's portion opens from its line's top edge")
            app.navigationBars.buttons.firstMatch.tap()
            XCTAssertTrue(app.buttons["portionMark"].waitForNonExistence(timeout: 6))
            XCTAssertTrue(back(app).waitForExistence(timeout: 4), "\(name): the pill is still there")
            setControls(true, app)
            XCTAssertEqual(place(app), jumped, "\(name): the line's touch moved nothing")
            close(app).tap()
            XCTAssertTrue(back(app).waitForNonExistence(timeout: 4))
        }
    }

    /// The pill as it first shows, for looking at.
    @MainActor func testBackToTheBeginningPictures() throws {
        let app = launch(flow: "Scroll")
        openSample("Scroll", app)
        // Contents lands on the same line every time, so two builds can be laid side by side.
        setControls(true, app)
        app.buttons["Contents"].tap()
        let chapter = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label BEGINSWITH %@", "contentsChapter-", "A practice of looking")).firstMatch
        XCTAssertTrue(chapter.waitForExistence(timeout: 8)); chapter.tap()
        XCTAssertTrue(back(app).waitForExistence(timeout: 8), "A jump offers the way back")
        XCTAssertEqual(back(app).label, "Back to 0%")
        setControls(true, app)
        print("PLACE \(place(app))")
        try captureReaderFrames("Back to 0% controls up", app: app); capture("Back to 0% controls up")
        setControls(false, app)
        try captureReaderFrames("Back to 0% controls down", app: app); capture("Back to 0% controls down")
    }

    // MARK: With the Listen player, which the pill rests on

    @MainActor func testCloseAreaOverThePlayerInPages() throws { try verifyOverPlayer("Pages", theme: "paper") }
    @MainActor func testCloseAreaOverThePlayerInScroll() throws { try verifyOverPlayer("Scroll", theme: "day") }
    @MainActor func testCloseAreaOverThePlayerInPDF() throws { try verifyOverPlayer("PDF", theme: "night") }

    @MainActor private func verifyOverPlayer(_ flow: String, theme: String) throws {
        continueAfterFailure = false
        let app = launch(flow: flow, theme: theme, speech: true)
        openSample(flow, app)
        setControls(true, app)
        app.buttons["Listen"].tap()
        XCTAssertTrue(app.buttons["listenFromPage"].waitForExistence(timeout: 8))
        app.buttons["listenFromPage"].tap()
        let pause = app.buttons["audioPlayPause"]
        let playing = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Pause listening"), object: pause)
        XCTAssertEqual(XCTWaiter.wait(for: [playing], timeout: 25), .completed)
        pause.tap()
        var far = false
        for direction in [UIDeviceOrientation.portrait, .landscapeLeft] {
            setReaderOrientation(direction, app: app)
            for controls in [true, false] {
                let state = "\(flow) \(direction.isLandscape ? "landscape" : "portrait") with the player, controls \(controls ? "up" : "down")"
                for spot in [Spot.top, .bottom, .right] {
                    far.toggle(); jump(to: far ? 1 : 0.35, app, controls: controls)
                    if spot == .top { try measure(state, app) }
                    assertCloses(spot, state, app)
                    XCTAssertEqual(pause.label, "Resume listening", "\(state): the player heard nothing")
                }
            }
            far.toggle(); jump(to: far ? 1 : 0.35, app, controls: true)
            // The player's own controls answer from their top edge, under both of the pill's buttons.
            for button in app.otherElements["readerAudioPlayer"].buttons.allElementsBoundByIndex {
                for pill in [back(app), close(app)] {
                    XCTAssertFalse(button.frame.intersects(pill.frame), "\(flow): \(pill.identifier) \(pill.frame) over the player's \(button.identifier) \(button.frame)")
                }
            }
            for pill in [back(app), close(app)] {
                let settings = app.buttons["listeningSettings"].frame
                touch(CGPoint(x: min(max(pill.frame.midX, settings.minX + 2), settings.maxX - 2), y: settings.minY + 2), app)
                XCTAssertTrue(app.buttons["readerPanelDone"].waitForExistence(timeout: 6), "\(flow): Listening settings open under \(pill.identifier)")
                app.buttons["readerPanelDone"].tap()
                XCTAssertTrue(pill.waitForExistence(timeout: 6), "\(flow): the pill is still there")
            }
            close(app).tap()
            XCTAssertTrue(back(app).waitForNonExistence(timeout: 4))
        }
    }

    // MARK: Ask Leaf

    /// Dragged onto the pill's close button, Ask Leaf takes the touches where they meet.
    @MainActor func testTheDraggedAskLeafButtonWinsOverTheCloseArea() throws {
        continueAfterFailure = false
        let app = launch(flow: "Pages")
        openSample("Pages", app)
        jump(to: 1, app, controls: true)
        let launcher = app.buttons["openReaderChat"], area = close(app).frame
        launcher.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.7,
            thenDragTo: app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: area.maxX - app.frame.minX, dy: area.midY - app.frame.minY)))
        XCTAssertEqual(launcher.value as? String, "Move mode")
        touch(CGPoint(x: app.frame.midX, y: app.frame.midY - 80), app)
        XCTAssertEqual(launcher.value as? String, "Stationary")
        XCTAssertTrue(back(app).exists, "Finishing the move leaves the pill")
        let button = launcher.frame, shared = button.intersection(close(app).frame)
        XCTAssertGreaterThan(shared.width, 12, "They meet: \(button) and \(close(app).frame)")
        capture("Ask Leaf dragged onto the pill")
        touch(CGPoint(x: shared.midX, y: button.midY), app)
        XCTAssertTrue(app.otherElements["readerChatPanel"].waitForExistence(timeout: 5), "Ask Leaf opens where they meet")
        app.buttons["closeReaderChat"].tap()
        XCTAssertTrue(back(app).waitForExistence(timeout: 5), "The way back was not closed")
    }

    @MainActor func testReturnToReadingWithAskLeafInPages() throws { try verifyWithAskLeaf("Pages", .portrait) }
    @MainActor func testReturnToReadingWithAskLeafInScrollLandscape() throws { try verifyWithAskLeaf("Scroll", .landscapeLeft) }
    @MainActor func testReturnToReadingWithAskLeafInPDF() throws { try verifyWithAskLeaf("PDF", .portrait) }

    /// After Earlier mentions the pill also stands over Ask Leaf's panel, whose grabber and header keep every touch.
    @MainActor private func verifyWithAskLeaf(_ flow: String, _ direction: UIDeviceOrientation) throws {
        continueAfterFailure = false
        let term = "林舟", isPDF = flow == "PDF"
        let app: XCUIApplication
        if isPDF {
            let pdf = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792)).pdfData { context in
                let font: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 25)]
                context.beginPage(); ("林舟 carried the lantern." as NSString).draw(at: CGPoint(x: 80, y: 200), withAttributes: font)
                context.beginPage()
                context.beginPage(); (term as NSString).draw(at: CGPoint(x: 80, y: 207), withAttributes: font)
            }
            app = launch(flow: flow, environment: ["LEAF_UI_CONTENTS_BOOK": pdf.base64EncodedString(), "LEAF_UI_CONTENTS_LOCATOR": "pdf:2"])
        } else {
            let fixture = Bundle(for: Self.self).url(forResource: "EarlierMentions", withExtension: "epub")!
            app = launch(flow: flow, environment: ["LEAF_UI_CONTENTS_BOOK": try Data(contentsOf: fixture).base64EncodedString(), "LEAF_UI_CONTENTS_LOCATOR": "section:2"])
        }
        let card = app.buttons.matching(NSPredicate(format: "identifier IN %@", ["book-Contents Location", "book-Earlier Mentions"])).firstMatch
        tapVisibleLibraryCard(card, app: app)
        waitForBook(app)
        setReaderOrientation(direction, app: app)
        let chat = app.otherElements["readerChatPanel"], earlier = app.buttons["selection-earlier-mentions"]
        let word = surface(app).staticTexts.matching(NSPredicate(format: "label == %@", term)).firstMatch
        /// Jumps to an earlier mention and opens Ask Leaf over the pill.
        func jumpBack() {
            setControls(false, app)
            XCTAssertTrue(word.waitForExistence(timeout: 10))
            let frame = word.frame
            touch(CGPoint(x: frame.midX - 2, y: frame.midY), app, held: 1.2)
            XCTAssertTrue(earlier.waitForExistence(timeout: 8))
            earlier.tap()
            let results = app.buttons.matching(identifier: "earlierMentionResult")
            XCTAssertTrue(results.firstMatch.waitForExistence(timeout: 10))
            results.element(boundBy: results.count - 1).tap()
            XCTAssertTrue(back(app).waitForExistence(timeout: 8))
            XCTAssertEqual(back(app).label, "Return to reading")
        }
        func openChat() {
            app.buttons["openReaderChat"].tap()
            XCTAssertTrue(chat.waitForExistence(timeout: 5)); Thread.sleep(forTimeInterval: 0.8)
        }
        jumpBack()
        let name = "\(flow) Return to reading"
        try measure("\(name), Ask Leaf closed", app)
        openChat()
        let (label, area) = try measure("\(name), Ask Leaf open", app)
        XCTAssertGreaterThanOrEqual(chat.frame.minY - area.maxY, 8 - 0.5, "Room above the grabber: \(area), \(chat.frame)")
        // A touch just above the panel is the book's, and the grabber under the button still resizes.
        let height = chat.frame.height, before = place(app)
        let grab = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: area.midX - app.frame.minX, dy: chat.frame.minY + 3 - app.frame.minY))
        grab.press(forDuration: 0.05, thenDragTo: grab.withOffset(CGVector(dx: 0, dy: direction.isLandscape ? 40 : -80)), withVelocity: .slow, thenHoldForDuration: 0.2)
        Thread.sleep(forTimeInterval: 0.6)
        // In landscape the panel is close to its smallest already.
        XCTAssertGreaterThan(abs(chat.frame.height - height), 5, "The grabber under the button resizes the panel")
        XCTAssertTrue(back(app).exists)
        XCTAssertNotEqual(close(app).frame.minY, area.minY, "The pill follows the panel from \(label)")
        try measure("\(name), Ask Leaf resized", app)
        assertCloses(.bottom, "\(name), Ask Leaf open", app)
        XCTAssertTrue(chat.exists, "Ask Leaf stays open")
        XCTAssertEqual(place(app), before)
        app.buttons["closeReaderChat"].tap()
        XCTAssertTrue(chat.waitForNonExistence(timeout: 5))
    }

    // MARK: The largest text

    /// Two separate buttons with clear names, on the screen and clear of Ask Leaf, under the longest label.
    @MainActor func testTheLongestLabelAtTheLargestTextSize() throws {
        continueAfterFailure = false
        for (theme, textSize) in [("black", "AccessibilityXXXL"), ("day", "XXXL")] {
            let app = launch(flow: "Pages", theme: theme, textSize: textSize)
            openSample("Pages", app)
            jump(to: 1, app, controls: true); close(app).tap()
            XCTAssertTrue(back(app).waitForNonExistence(timeout: 4))
            for direction in [UIDeviceOrientation.portrait, .landscapeLeft] {
                setReaderOrientation(direction, app: app)
                setControls(true, app)
                if !back(app).exists { jump(to: 0, app, controls: true) }
                for controls in [true, false] {
                    setControls(controls, app)
                    let state = "\(textSize) \(direction.isLandscape ? "landscape" : "portrait"), controls \(controls ? "up" : "down")"
                    try measure(state, app)
                    XCTAssertTrue(back(app).label.hasPrefix("Back to "), back(app).label)
                    XCTAssertEqual(close(app).label, "Dismiss return point")
                    XCTAssertFalse(back(app).frame.intersects(app.buttons["openReaderChat"].frame), state)
                }
            }
            assertCloses(.bottom, "\(textSize) landscape", app)
            app.terminate()
        }
    }
}
