import XCTest

extension XCTestCase {
    /// Attaches a full-screen screenshot that survives in the result bundle for review.
    @MainActor func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }

    /// Records the same screen-space frames on main and on the branch under test.
    @MainActor func captureReaderFrames(_ name: String, app: XCUIApplication) throws {
        let elements: [(String, XCUIElement)] = [
            ("window", app), ("EPUB", app.webViews["bookWebView"]),
            ("PDF", app.descendants(matching: .any)["bookPDFView"].firstMatch),
            ("closeBook", app.buttons["closeBook"]), ("readerBookTitle", app.staticTexts["readerBookTitle"]),
            ("readerChapterTitle", app.staticTexts["readerChapterTitle"]), ("bookmark", app.buttons["toggleBookmark"]),
            ("slider", app.sliders["readingProgress"]), ("percent", app.staticTexts["readerProgressLabel"]),
            ("previous", app.buttons["Previous page"]), ("next", app.buttons["nextPage"]),
            ("contents", app.buttons["Contents"]), ("saved", app.buttons["Saved"]),
            ("listen", app.buttons["Listen"]), ("appearance", app.buttons["Appearance"]),
            ("launcher", app.buttons["openReaderChat"]), ("themes", app.buttons["openReaderThemes"]),
            ("player", app.otherElements["readerAudioPlayer"]), ("playPause", app.buttons["audioPlayPause"]),
            ("return", app.buttons["returnToReading"]), ("dismissReturn", app.buttons["dismissReturnPoint"]),
            ("recap", app.buttons["recapLastScene"]), ("dismissRecap", app.buttons["dismissRecapOffer"]),
            ("nextVolume", app.descendants(matching: .any)["nextVolume"].firstMatch),
            ("chat", app.otherElements["readerChatPanel"]), ("keyboard", app.keyboards.firstMatch),
        ]
        let frames = Dictionary(uniqueKeysWithValues: elements.compactMap { key, element -> (String, [CGFloat])? in
            guard element.exists else { return nil }
            let frame = element.frame
            guard !frame.isEmpty, frame.minX.isFinite, frame.minY.isFinite else { return nil }
            return (key, [frame.minX, frame.minY, frame.width, frame.height])
        })
        let evidence = XCTAttachment(data: try JSONEncoder().encode(frames), uniformTypeIdentifier: "public.json")
        evidence.name = "Reader frames - " + name
        evidence.lifetime = .keepAlways
        add(evidence)
    }

    /// Bring a settings row on screen with short drags. Whole-form swipes jump
    /// past rows; a held press can scroll a Form 0 pt, so swap gesture kinds
    /// when one does not move the row.
    @MainActor func revealSettingsRow(_ row: XCUIElement, app: XCUIApplication) {
        var held = false, last: CGRect?
        // Fixed margins clear the navigation bar and the floating tab bar.
        let top = app.frame.minY + app.frame.height * 0.12, bottom = app.frame.maxY - app.frame.height * 0.12
        for _ in 0..<20 {
            // Geometry, not isHittable: iOS 27.2 reports visible Form rows as unhittable.
            if row.exists, row.frame.height > 0, row.frame.minY >= top, row.frame.maxY <= bottom { return }
            // The last rows of a form cannot scroll into the margins; fully visible
            // below the navigation bar and above the tab bar is on screen too.
            if row.exists, row.frame.height > 0, visibleFrame(of: row, in: app).height >= row.frame.height - 1 { return }
            let up = !row.exists || row.frame.maxY > bottom
            if row.exists, row.frame == last { held.toggle() }
            last = row.exists ? row.frame : nil
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: up ? 0.62 : 0.4))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: up ? 0.4 : 0.62))
            if held { start.press(forDuration: 0.15, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2) }
            else { start.press(forDuration: 0, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0) }
        }
        XCTAssertTrue(row.exists && (row.frame.minY >= top && row.frame.maxY <= bottom || visibleFrame(of: row, in: app).height >= row.frame.height - 1), "Could not reveal \(row.identifier): \(row.exists ? "\(row.frame)" : "absent") within \(top)...\(bottom)")
    }

    /// AI settings opened from a fresh Leaf: ChatGPT is chosen, and its sign-in button is on
    /// screen without scrolling.
    @MainActor func assertChatGPTSignInShows(_ app: XCUIApplication, _ stage: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(app.navigationBars["AI settings"].waitForExistence(timeout: 6), stage, file: file, line: line)
        let sign = app.buttons["continueWithChatGPT"]
        XCTAssertTrue(sign.waitForExistence(timeout: 6), stage, file: file, line: line)
        XCTAssertEqual(sign.label, "Continue with ChatGPT", file: file, line: line)
        XCTAssertFalse(app.textFields["aiModel"].exists, stage, file: file, line: line)
        // The sheet or page slides in.
        var last = CGRect.null
        for _ in 0..<20 where sign.frame != last { last = sign.frame; Thread.sleep(forTimeInterval: 0.2) }
        capture(stage)
        assertOnScreen(sign, in: app, stage, file: file, line: line)
    }
    /// The one sentence a fresh Leaf answers with, whatever was asked.
    static let connectChatGPT = "Continue with ChatGPT in AI settings to connect your subscription."

    /// The part of `element` a person can see: inside the app window, above the
    /// tab bar and the keyboard and, unless `overBars` is set, below the
    /// navigation bar. On iOS 27.2 a fully visible SwiftUI control next to the
    /// translucent bars, or inside the frosted chat panel, can report
    /// `isHittable == false`, so rendered geometry is the oracle for "on screen".
    /// `overBars` is for panels that float over the navigation bar.
    @MainActor func visibleFrame(of element: XCUIElement, in app: XCUIApplication, overBars: Bool = false) -> CGRect {
        guard element.exists else { return .zero }
        let bounds = app.frame
        var top = bounds.minY, bottom = bounds.maxY
        let navigation = app.navigationBars.firstMatch
        if !overBars, navigation.exists, navigation.frame.height > 0 { top = max(top, navigation.frame.maxY) }
        let tabBar = app.tabBars.firstMatch
        if tabBar.exists, tabBar.frame.height > 0, tabBar.frame.minY > bounds.midY { bottom = min(bottom, tabBar.frame.minY) }
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists, keyboard.frame.height > 0, keyboard.frame.minY > top { bottom = min(bottom, keyboard.frame.minY) }
        let visible = element.frame.intersection(CGRect(x: bounds.minX, y: top, width: bounds.width, height: max(0, bottom - top)))
        return visible.isNull ? .zero : visible
    }

    /// Asserts that `element` is fully on screen in the sense of `visibleFrame`:
    /// none of it is clipped by the window, the bars or the keyboard. Attaches the
    /// geometry so a failure shows what covered it.
    @MainActor func assertOnScreen(_ element: XCUIElement, in app: XCUIApplication, overBars: Bool = false, _ message: String,
                                   file: StaticString = #filePath, line: UInt = #line) {
        let visible = visibleFrame(of: element, in: app, overBars: overBars), frame = element.frame
        let note = XCTAttachment(string: "\(message)\nelement \(element.identifier): \(frame); visible: \(visible); app: \(app.frame); "
            + "keyboard: \(app.keyboards.firstMatch.exists ? "\(app.keyboards.firstMatch.frame)" : "none"); hittable: \(element.isHittable)")
        note.name = "On-screen geometry: " + message; note.lifetime = .keepAlways; add(note)
        XCTAssertTrue(element.exists && frame.width > 0 && frame.height > 0, message + " (missing)", file: file, line: line)
        XCTAssertEqual(visible.width, frame.width, accuracy: 1, message + " (clipped horizontally)", file: file, line: line)
        XCTAssertEqual(visible.height, frame.height, accuracy: 1, message + " (clipped vertically)", file: file, line: line)
    }

    /// Taps the centre of the visible part of `element`. On iOS 27.2 XCUITest's own
    /// tap on some SwiftUI rows (a Form Menu row) lands nowhere and does nothing.
    @MainActor func tapVisibleCentre(of element: XCUIElement, in app: XCUIApplication) {
        XCTAssertTrue(element.waitForExistence(timeout: 5))
        let visible = visibleFrame(of: element, in: app)
        XCTAssertGreaterThanOrEqual(visible.width, 20); XCTAssertGreaterThanOrEqual(visible.height, 20)
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: visible.midX - app.frame.minX, dy: visible.midY - app.frame.minY)).tap()
    }

    /// Presses the centre of the visible part of `element`, for long presses on
    /// controls whose own hit point is unreliable (see `visibleFrame`).
    @MainActor func pressVisibleCentre(of element: XCUIElement, in app: XCUIApplication, duration: TimeInterval) {
        let visible = visibleFrame(of: element, in: app)
        XCTAssertGreaterThanOrEqual(visible.width, 20); XCTAssertGreaterThanOrEqual(visible.height, 20)
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: visible.midX - app.frame.minX, dy: visible.midY - app.frame.minY)).press(forDuration: duration)
    }
}

extension XCUIApplication {
    /// Selects a tab by tapping the centre of its own button. On the iOS 27
    /// floating tab bar neighbouring tab frames overlap, and XCUITest's chosen hit
    /// point can land on the neighbour (Settings taps selected Bookmarks). The
    /// first tap always happens, so re-tapping the current tab still pops its
    /// navigation; a further tap is made only if the tab did not become selected.
    @MainActor func selectTab(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
        let tab = tabBars.buttons[name]
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "Missing tab: \(name)", file: file, line: line)
        for attempt in 0..<3 {
            if attempt > 0, tab.isSelected { break }
            let target = tab.frame
            coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: target.midX - frame.minX, dy: target.midY - frame.minY)).tap()
            let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isSelected == true"), object: tab)
            if XCTWaiter.wait(for: [selected], timeout: 3) == .completed { break }
        }
        XCTAssertTrue(tab.isSelected, "Tab did not become selected: \(name)", file: file, line: line)
    }
}
