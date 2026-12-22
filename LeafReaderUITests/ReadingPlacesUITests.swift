import CoreLocation
import XCTest

/// Where I read. `LEAF_UI_PLACES_FIXTURE` adds two books and their history of visits
/// (see `UITestPlacesFixture`): Night Ferry, read to 64 % in chapter 9, and Garden Notes,
/// a PDF. The books are made in the app at launch, so this launches with the fixture and
/// opens one.
///
/// The capture tests use real Core Location: the test sets the simulated location of its
/// own device, turns the feature on in Settings and answers the system's question.
/// `LEAF_UI_PLACES_PROBE` shows what the journal holds and how many location requests
/// were made; `LEAF_UI_PLACES_SCHEDULE` shortens the wait before the second request.
final class ReadingPlacesUITests: XCTestCase {
    /// Inside the fixture's "Home" neighbourhood, in Portland.
    static let home = CLLocation(latitude: 45.5235, longitude: -122.6805)
    /// The fixture's "Café by the river" spot in Kyoto; no fixture neighbourhood reaches it.
    static let kyoto = CLLocation(latitude: 35.0052, longitude: 135.7716)
    /// The centre of the fixture's Tokyo neighbourhood.
    static let tokyo = CLLocation(latitude: 35.681, longitude: 139.767)
    /// Bothell, Washington, where the owner opened a book three times without reading on.
    static let bothell = CLLocation(latitude: 47.7601, longitude: -122.2054)
    /// The fixture seeds nine visits.
    static let seeded = 9

    /// With a place, the launch is a capture test: location access starts from "never
    /// asked", the device is at `place`, and the probe is shown.
    @MainActor private func launch(at place: CLLocation? = nil, scrolling: Bool = false, schedule: String = "3,600", speech: Bool = false,
                                   switchedOn: Bool = false, theme: String? = nil, largest: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "-reader.scrolling", scrolling ? "YES" : "NO"]
        if let theme { app.launchArguments += ["-reader.theme", theme] }
        if largest { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        if switchedOn { app.launchArguments += ["-places.enabled", "YES"] }
        app.launchEnvironment["LEAF_UI_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["LEAF_UI_ZLIB_MOCK"] = "1"
        app.launchEnvironment["LEAF_UI_CHAT_MOCK"] = "1"
        app.launchEnvironment["LEAF_UI_SCENE_GEOMETRY_FIXTURE"] = "1"
        app.launchEnvironment["LEAF_UI_PLACES_FIXTURE"] = "1"
        if let place {
            app.resetAuthorizationStatus(for: .location)
            XCUIDevice.shared.location = XCUILocation(location: place)
            app.launchEnvironment["LEAF_UI_PLACES_PROBE"] = "1"
            app.launchEnvironment["LEAF_UI_PLACES_SCHEDULE"] = schedule
            if speech { app.launchEnvironment["LEAF_UI_APPLE_SPEECH"] = "1" }
            addTeardownBlock { @MainActor in
                app.terminate()
                app.resetAuthorizationStatus(for: .location)
            }
        }
        app.launch()
        setReaderOrientation(.portrait, app: app)
        registerSceneGeometryCleanup(app: app)
        return app
    }

    // MARK: Helpers

    private struct Probe {
        var located = -1, background = -1, budget = -1, recording = false
        /// What the journal holds beyond the fixture's visits: "mode|range|area id|area name|hN|finished".
        var visits: [String] = []
        var summary: String { "located \(located) background \(background) budget \(budget) recording \(recording) visits \(visits)" }
    }
    @MainActor private func probe(_ app: XCUIApplication) -> Probe {
        let element = app.descendants(matching: .any)["placesProbe"].firstMatch
        guard element.waitForExistence(timeout: 10), let value = element.value as? String else { return Probe() }
        var probe = Probe()
        var lines = value.split(separator: "\n").map(String.init)
        func number(_ name: String) -> Int { lines.first { $0.hasPrefix(name + " ") }.flatMap { Int($0.dropFirst(name.count + 1)) } ?? -1 }
        probe.located = number("located"); probe.background = number("background"); probe.budget = number("budget")
        probe.recording = lines.contains("recording true")
        lines.removeAll { !$0.contains("|") }
        probe.visits = Array(lines.dropFirst(Self.seeded))
        return probe
    }
    /// Waits for the probe to say so, and returns it either way.
    @MainActor @discardableResult private func expectProbe(_ app: XCUIApplication, _ what: String, timeout: TimeInterval = 25,
                                                           file: StaticString = #filePath, line: UInt = #line, _ condition: (Probe) -> Bool) -> Probe {
        let deadline = Date().addingTimeInterval(timeout)
        var latest = probe(app)
        while !condition(latest), Date() < deadline { Thread.sleep(forTimeInterval: 0.5); latest = probe(app) }
        XCTAssertTrue(condition(latest), "\(what): \(latest.summary)", file: file, line: line)
        return latest
    }
    /// The line under the switch that says what is happening now.
    @MainActor private func expectStatus(_ app: XCUIApplication, _ beginning: String, file: StaticString = #filePath, line: UInt = #line) {
        let status = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", beginning)).firstMatch
        // The status is the footer under the main switch. `flip` may have scrolled the Form to reach a
        // lower switch, and a Form drops rows it has scrolled away from: reveal it from either side.
        if !status.waitForExistence(timeout: 3) {
            for _ in 0..<4 where !status.exists { app.swipeDown(); _ = status.waitForExistence(timeout: 1) }
            for _ in 0..<6 where !status.exists { app.swipeUp(); _ = status.waitForExistence(timeout: 1) }
        }
        XCTAssertTrue(status.waitForExistence(timeout: 5), "The setup screen should say \"\(beginning)…\"", file: file, line: line)
    }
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
    /// Night Ferry opens where it was left: 64 %, in chapter 9, which runs from 60 % to 70 %.
    @MainActor private func openNightFerry(_ app: XCUIApplication) {
        app.selectTab("Library")
        let featured = app.buttons["featuredBook"]
        XCTAssertTrue(featured.waitForExistence(timeout: 15))
        // The book opened last comes first on the shelf.
        if featured.label.contains("Night Ferry") { featured.tap() } else {
            let card = app.descendants(matching: .any)["shelfCard-Night Ferry"].firstMatch
            XCTAssertTrue(card.waitForExistence(timeout: 10))
            tapVisibleCentre(of: card, in: app)
        }
        waitForBook(app)
    }
    /// Garden Notes opens on page 72 of 80.
    @MainActor private func openGardenNotes(_ app: XCUIApplication) {
        app.selectTab("Library")
        let card = app.descendants(matching: .any)["shelfCard-Garden Notes"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 15))
        tapVisibleCentre(of: card, in: app); waitForBook(app)
    }
    /// One ordinary page turn (or screen, in Scroll) with the Next page control.
    @MainActor private func turnPage(_ app: XCUIApplication) {
        showReaderControls(app)
        let slider = app.sliders["readingProgress"], before = slider.value as? String
        app.buttons["nextPage"].tap()
        let moved = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in !slider.exists || (slider.value as? String) != before }, object: nil)
        _ = XCTWaiter.wait(for: [moved], timeout: 5)
    }
    @MainActor private func closeBook(_ app: XCUIApplication) {
        showReaderControls(app)
        app.buttons["closeBook"].tap()
        XCTAssertTrue(app.buttons["featuredBook"].waitForExistence(timeout: 10))
    }
    /// Settings › Where I read.
    @MainActor private func openSetup(_ app: XCUIApplication, revealCaptureToggle: Bool = true) {
        app.selectTab("Settings")
        // Settings may still show this screen, scrolled down past the switch: a Form drops the
        // rows it has scrolled away from, so go back to its top.
        let setupShowing = app.switches["placesPaused"].exists || app.buttons["placesPrecision-neighbourhood"].exists
            || app.descendants(matching: .any)["placesIntroduction"].exists
        for _ in 0..<4 where setupShowing && !app.switches["placesEnabled"].exists { app.swipeDown() }
        if !app.switches["placesEnabled"].exists {
            // The row is below the theme and preset sections, and a Form makes its rows as they come near.
            // Library's Reading places entry shares this identifier; the Settings row is Where I read.
            let row = app.descendants(matching: .any).matching(identifier: "openReadingPlaces")
                .matching(NSPredicate(format: "label BEGINSWITH 'Where I read'")).firstMatch
            let visible = CGRect(x: 0, y: app.frame.height * 0.15, width: app.frame.width, height: app.frame.height * 0.67)
            for _ in 0..<45 {
                let frame = row.exists ? (try? row.snapshot())?.frame : nil
                if let frame, frame.height > 0, frame.intersection(visible).height >= min(frame.height, 44) - 1 { break }
                let up = (frame?.midY ?? .infinity) > visible.midY
                let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: up ? 0.66 : 0.4))
                let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: up ? 0.4 : 0.66))
                start.press(forDuration: 0, thenDragTo: end, withVelocity: .default, thenHoldForDuration: 0)
            }
            XCTAssertTrue(row.exists, "Settings should have a Where I read row")
            tapVisibleCentre(of: row, in: app)
        }
        if revealCaptureToggle {
            XCTAssertTrue(app.switches["placesEnabled"].waitForExistence(timeout: 10))
        } else {
            XCTAssertTrue(app.navigationBars["Where I read"].waitForExistence(timeout: 10))
        }
    }
    @MainActor private func flip(_ toggle: XCUIElement, to value: String, app: XCUIApplication) {
        // A Form makes rows only as they come near, so a row below the fold must be scrolled to.
        for _ in 0..<4 where !toggle.waitForExistence(timeout: 1) { app.swipeUp() }
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        // Geometry, not isHittable: iOS 27.2 reports visible Form rows as unhittable.
        if toggle.frame.maxY > app.frame.height * 0.88 { app.swipeUp() }
        if toggle.value as? String != value { toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap() }
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: toggle)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed, "\(toggle.identifier) should read \(value)")
    }
    /// Turns "Remember where I read" on and answers the system's question, which appears
    /// now and only now.
    @MainActor private func turnOn(_ app: XCUIApplication) {
        openSetup(app)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = springboard.buttons["Allow While Using App"]
        XCTAssertFalse(allow.exists, "Nothing asks for location before the reader turns this on")
        XCTAssertEqual(app.switches["placesEnabled"].value as? String, "0", "Off until the reader turns it on")
        expectStatus(app, "Off.")
        app.switches["placesEnabled"].coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertTrue(allow.waitForExistence(timeout: 15), "Turning it on asks for location While Using the App")
        capture("Where I read asks for location")
        allow.tap()
        XCTAssertTrue(allow.waitForNonExistence(timeout: 10))
        expectProbe(app, "recording after allowing") { $0.recording }
        expectStatus(app, "On.")
    }

    /// The owner's screenshots: a book opened, closed and opened again at its start, in one place,
    /// showed identical rows ("Bothell, Dec 11 · Ch. 1, 0% · Read"). On 1.64.0 they stayed: each
    /// opening turned a page or two, the one fix placed the first, and the page after it, with no
    /// place, kept the next opening from going on with the visit. Now it is one visit, the place
    /// says where it is, and the tile counts the rows.
    @MainActor func testOpeningABookAgainInOnePlaceIsOneVisitThatSaysWhereItIs() {
        continueAfterFailure = false
        // No second request inside a sitting, so the page after the fix has no place, as on the phone.
        let app = launch(at: Self.bothell, schedule: "600,600")
        turnOn(app)
        let book = "The Art of Noticing"
        func open() {
            app.selectTab("Library")
            let card = app.buttons["book-\(book)"]
            // The library grid makes its cards as they come near; bring this one fully into view.
            for _ in 0..<8 where !card.exists || visibleFrame(of: card, in: app).height < card.frame.height - 1 {
                let up = !card.exists || card.frame.midY > app.frame.midY
                let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? 0.7 : 0.35))
                start.press(forDuration: 0, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? 0.45 : 0.6)))
            }
            tapVisibleCentre(of: card, in: app)
            waitForBook(app)
        }
        // Opening is not reading; each sitting starts on its first page turned, a page on from the last.
        // Openings inside a minute lean on the last fix instead of asking again.
        for opening in 1...3 {
            open()
            turnPage(app)
            _ = expectProbe(app, "opening \(opening) is placed") { $0.located >= 1 && !$0.visits.isEmpty }
            turnPage(app)
            closeBook(app)
        }
        // The probe is on the setup screen as well as in the reader.
        openSetup(app)
        let state = expectProbe(app, "the sittings are written") { !$0.visits.isEmpty }
        XCTAssertEqual(state.visits.filter { $0.contains("Bothell") }.count, 1,
                       "Three sittings of two pages, in one place, the same day: one visit. \(state.summary)")
        XCTAssertEqual(state.visits.count, 1, "The last page, read after the last fix, is part of it. \(state.summary)")

        // Where I read, from the reader's toolbar.
        open()
        showReaderControls(app)
        let places = app.buttons["readerPlaces"]
        XCTAssertTrue(places.waitForExistence(timeout: 5))
        places.tap()
        XCTAssertTrue(app.descendants(matching: .any)["whereIRead"].firstMatch.waitForExistence(timeout: 10))
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'visitRow-'"))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5))
        for _ in 0..<3 where !rows.firstMatch.isHittable { app.swipeUp() }
        XCTAssertEqual(rows.count, 1, rows.allElementsBoundByIndex.map(\.label).joined(separator: " / "))
        let row = rows.allElementsBoundByIndex.map(\.label).first { $0.contains("Bothell") } ?? ""
        // Chapters are named as the book's contents name them (#209), not "Ch. 1".
        XCTAssertTrue(row.contains("Bothell") && row.contains("Washington, United States") && row.contains("Begin where you are"), row)
        XCTAssertFalse(row.contains("Ch. "), row)
        // The tiles count the rows: the Bothell visit and the last pages, wherever its chapters end.
        let tiles = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'timelineCell-' AND label CONTAINS ', mapped'"))
        XCTAssertGreaterThanOrEqual(tiles.count, 1)
        let here = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'timelineCell-' AND label CONTAINS 'you are here'")).firstMatch
        XCTAssertTrue(here.exists)
        XCTAssertFalse(here.label.contains("2 visits") || here.label.contains("3 visits") || here.label.contains("4 visits"), here.label)
        capture("Where I read after three openings in Bothell")
    }

    @MainActor func testSetupShowsPrivateRecoveryAndDeletionWithoutEnablingCapture() {
        continueAfterFailure = false
        let app = launch()
        openSetup(app)
        XCTAssertEqual(app.switches["placesEnabled"].value as? String, "0")
        let recovery = app.switches["readingPlacesRecoveryToggle"]
        for _ in 0..<3 where !recovery.exists { app.swipeUp() }
        XCTAssertTrue(recovery.waitForExistence(timeout: 5))
        XCTAssertEqual(recovery.value as? String, "1", "The recovery copy is on unless the reader turns it off")
        let hidden = app.descendants(matching: .any)["readingPlacesHidden"].firstMatch
        for _ in 0..<3 where !hidden.exists || hidden.frame.maxY > app.frame.height * 0.87 { app.swipeUp() }
        XCTAssertTrue(hidden.exists)
        XCTAssertTrue(app.buttons["readingPlacesDeleteAll"].exists)
        // The map sentence: Apple sees the area a map shows, never the reading places.
        let mapPrivacy = app.staticTexts["readingMapPrivacy"]
        for _ in 0..<2 where !mapPrivacy.exists || mapPrivacy.frame.maxY > app.frame.height * 0.9 { app.swipeUp() }
        XCTAssertTrue(mapPrivacy.label.hasPrefix("Maps come from Apple Maps"), mapPrivacy.label)
        XCTAssertTrue(mapPrivacy.label.contains("never sends Apple your reading places"), mapPrivacy.label)
        let cardPrivacy = app.staticTexts["bookJourneyCardPrivacy"]
        for _ in 0..<3 where !cardPrivacy.isHittable { app.swipeUp() }
        XCTAssertTrue(cardPrivacy.label.contains("You can add up to two city names each time."), cardPrivacy.label)
        capture("Setup shows private recovery, hidden places and deletion")
        tapVisibleCentre(of: hidden, in: app)
        XCTAssertTrue(app.staticTexts["There are no hidden reading places."].waitForExistence(timeout: 5))
    }

    @MainActor func testGroupingAndRecoveryDisclosuresInDayAndNightAtLargestText() {
        continueAfterFailure = false
        func showFirstLines(of row: XCUIElement, in app: XCUIApplication) {
            let top = app.navigationBars["Where I read"].frame.maxY
            let tabs = app.tabBars.firstMatch
            let bottom = tabs.exists ? tabs.frame.minY : app.frame.maxY
            for _ in 0..<30 {
                let frame = row.exists ? (try? row.snapshot())?.frame : nil
                if let frame, frame.height > 0, frame.minY >= top, frame.minY + min(frame.height, 44) <= bottom {
                    return
                }
                let up = frame.map { $0.isEmpty || $0.minY >= top } ?? true
                let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: up ? 0.78 : 0.40))
                let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: up ? 0.40 : 0.78))
                start.press(forDuration: 0, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0)
            }
            capture("Where I read could not reveal \(row.identifier)")
            XCTFail("Could not show the first lines of \(row.identifier)")
        }
        func captureDisclosure(_ name: String, in app: XCUIApplication) {
            capture(name)
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.77))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.47))
            start.press(forDuration: 0, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0)
            capture(name + " continued")
        }
        for theme in ["day", "night"] {
            let app = launch(theme: theme, largest: true)
            openSetup(app, revealCaptureToggle: false)
            let header = app.staticTexts["How places are grouped"]
            showFirstLines(of: header, in: app)
            capture("Where I read grouping \(theme) largest")
            let grouping = app.staticTexts["placesGroupingDisclosure"]
            showFirstLines(of: grouping, in: app)
            XCTAssertTrue(grouping.label.contains("exact position and time"))
            XCTAssertTrue(grouping.label.contains("approximate position and time"))
            captureDisclosure("Where I read grouping disclosure \(theme) largest", in: app)
            let recovery = app.staticTexts["readingPlacesRecoveryContents"]
            showFirstLines(of: recovery, in: app)
            XCTAssertTrue(recovery.label.contains("exact positions and their times"))
            XCTAssertTrue(recovery.label.contains("does not encrypt"))
            captureDisclosure("Where I read recovery disclosure \(theme) largest", in: app)
            app.terminate()
        }
    }

    // MARK: The fixture (PR 1)

    @MainActor func testTheFixtureBooksAreInProgressAndNightFerryOpensInChapterNine() {
        let app = launch()
        let featured = app.buttons["featuredBook"]
        XCTAssertTrue(featured.waitForExistence(timeout: 15))
        XCTAssertTrue(featured.label.contains("Night Ferry"), featured.label)
        XCTAssertTrue(featured.label.contains("64% read"), featured.label)
        XCTAssertTrue(app.descendants(matching: .any)["shelfCard-Garden Notes"].firstMatch.waitForExistence(timeout: 5))
        featured.tap()
        let surface = app.webViews["bookWebView"]
        XCTAssertTrue(surface.waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["Opening your book…"].waitForNonExistence(timeout: 60))
        XCTAssertFalse(app.otherElements["readerError"].exists)
        XCTAssertTrue(surface.staticTexts.firstMatch.waitForExistence(timeout: 10))
        if !app.buttons["closeBook"].exists { surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
        XCTAssertTrue(app.buttons["closeBook"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["readerBookTitle"].label, "Night Ferry")
        let chapter = app.staticTexts["readerChapterTitle"]
        XCTAssertTrue(chapter.waitForExistence(timeout: 5))
        XCTAssertEqual(chapter.label, "Chapter 9")
    }

    // MARK: Capture

    /// Pages. Off, nothing is asked or recorded (in a PDF here). Turning it on asks once; pages read at
    /// home join the place already called Home; three page turns make two requests; a jump
    /// leaves a gap; paused, nothing more is asked or recorded.
    @MainActor func testTurningItOnAsksOnceAndPagesReadAtHomeAreMappedWithinTheBudgetInPages() {
        continueAfterFailure = false
        let app = launch(at: Self.home, schedule: "8,600")
        // Off: reading asks for nothing and writes nothing.
        openGardenNotes(app)
        turnPage(app); turnPage(app)
        var state = probe(app)
        XCTAssertEqual(state.located, 0, state.summary)
        XCTAssertEqual(state.visits, [], state.summary)
        XCTAssertFalse(state.recording, state.summary)
        closeBook(app)

        // The setup screen, and the one question.
        openSetup(app)
        let introduction = app.descendants(matching: .any)["placesIntroduction"].firstMatch
        XCTAssertTrue(introduction.exists)
        XCTAssertTrue(introduction.label.contains("Apple sees the area a map shows while it loads"), introduction.label)
        XCTAssertTrue(app.buttons["placesPrecision-neighbourhood"].isSelected, "Neighbourhood is the default")
        XCTAssertFalse(app.buttons["placesPrecision-spot"].isSelected)
        capture("Where I read setup, off")
        turnOn(app)
        XCTAssertEqual(probe(app).located, 0, "Allowing access is not a location request")
        capture("Where I read setup, on")

        // Opening the book asks for nothing; the first page turned does.
        openNightFerry(app)
        Thread.sleep(forTimeInterval: 2)
        XCTAssertEqual(probe(app).located, 0, "Opening a book is not reading")
        turnPage(app)
        state = expectProbe(app, "the first page reached is placed at Home") { $0.visits.count == 1 && $0.located == 1 }
        XCTAssertTrue(state.visits[0].hasPrefix("read|Chapter 9, "), state.summary)
        XCTAssertTrue(state.visits[0].contains("|fixture-home|Home|"), "A return visit lands on the area already there: \(state.summary)")
        let single = state.visits[0], placedAt = Date()
        // The second request waits for the schedule (eight seconds here), however much is
        // read meanwhile, and then for progress.
        turnPage(app)
        // Only meaningful when that page turn landed well before the schedule: on a loaded
        // simulator the turn itself can finish after eight seconds, and then it is progress.
        if Date().timeIntervalSince(placedAt) < 6 {
            XCTAssertEqual(probe(app).located, 1, "Reading on does not bring the second request forward")
            Thread.sleep(forTimeInterval: max(0, 9 - Date().timeIntervalSince(placedAt)))
            XCTAssertEqual(probe(app).located, 1, "Time alone asks for nothing")
        }
        turnPage(app)
        state = expectProbe(app, "the second checkpoint proves the stretch") { $0.located == 2 && $0.visits.first != single }
        XCTAssertEqual(state.visits.count, 1, state.summary)
        XCTAssertTrue(state.visits[0].contains("–"), "The visit now spans the pages between the checkpoints: \(state.summary)")
        XCTAssertTrue(state.visits[0].contains("|fixture-home|Home|"), state.summary)
        let proven = state.visits[0]
        // A third page: no request for ten minutes, and the proven stretch does not grow by itself.
        turnPage(app)
        Thread.sleep(forTimeInterval: 2)
        state = probe(app)
        XCTAssertEqual(state.located, 2, state.summary)
        XCTAssertEqual(state.visits.first, proven, state.summary)

        // A jump from Contents to chapter 12 (90–100 %), then a page there: its own visit,
        // and nothing in between.
        showReaderControls(app); app.buttons["Contents"].tap()
        let destination = app.buttons["Chapter 12"]
        // The last row: swiping to the end of the list always brings it into view.
        for _ in 0..<4 where !destination.isHittable { app.collectionViews.firstMatch.swipeUp() }
        XCTAssertTrue(destination.waitForExistence(timeout: 10))
        destination.tap(); waitForBook(app)
        Thread.sleep(forTimeInterval: 2)
        turnPage(app)
        closeBook(app)
        openSetup(app)
        state = expectProbe(app, "the page after the jump is its own visit") { $0.visits.contains { $0.hasPrefix("read|Chapter 12, ") } }
        // The page read after the last checkpoint, before the jump, is part of the Home visit.
        XCTAssertTrue(state.visits.first?.hasPrefix("read|Chapter 9, ") == true && state.visits.first?.contains("|fixture-home|Home|") == true, state.summary)
        XCTAssertNotEqual(state.visits.first, proven, "The Home visit takes in the third page: \(state.summary)")
        XCTAssertFalse(state.visits.contains { $0.hasPrefix("read|Chapter 10") || $0.hasPrefix("read|Chapter 11") }, "Nothing is filled in across the jump: \(state.summary)")
        XCTAssertFalse(state.visits.contains { $0.hasSuffix("|finished") }, state.summary)
        XCTAssertFalse(state.visits.contains { $0.hasPrefix("read|Chapter 9, ") && $0.contains("|-|-|") },
                       "No row of its own for the page after the last checkpoint: \(state.summary)")
        XCTAssertEqual(state.visits.count, 2, state.summary)
        XCTAssertEqual(state.located, 2, "A jump asks for nothing: \(state.summary)")
        XCTAssertEqual(state.background, 0, state.summary)
        XCTAssertEqual(state.budget, 2, state.summary)
        let before = state

        // Paused: nothing is asked, nothing new is written, and what is there stays.
        flip(app.switches["placesPaused"], to: "1", app: app)
        expectStatus(app, "Paused.")
        capture("Where I read setup, paused")
        openNightFerry(app)
        turnPage(app); turnPage(app)
        closeBook(app)
        openSetup(app)
        state = probe(app)
        XCTAssertEqual(state.visits, before.visits, state.summary)
        XCTAssertEqual(state.located, 2, state.summary)
        XCTAssertFalse(state.recording, state.summary)
        XCTAssertEqual(app.switches["placesEnabled"].value as? String, "1")
        // Below the fold, and a Form makes its rows as they come near.
        let paused = app.switches["placesPaused"]
        for _ in 0..<4 where !paused.waitForExistence(timeout: 1) { app.swipeUp() }
        XCTAssertEqual(paused.value as? String, "1")
    }

    /// A restored phone, or iOS told to forget its privacy answers: the switch is on and the
    /// question was never answered. Neither launching, the setup screen nor opening a book asks;
    /// the first page turned does, and then reading is recorded.
    @MainActor func testASwitchedOnLeafThatWasNeverAnsweredAsksWhenReadingStarts() {
        continueAfterFailure = false
        let app = launch(at: Self.home, schedule: "600,600", switchedOn: true)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = springboard.buttons["Allow While Using App"]
        openSetup(app)
        XCTAssertEqual(app.switches["placesEnabled"].value as? String, "1")
        expectStatus(app, "Waiting for you to allow location While Using the App. Leaf asks when you next read or listen.")
        capture("Where I read setup, on and never answered")
        openNightFerry(app)
        Thread.sleep(forTimeInterval: 2)
        XCTAssertFalse(allow.exists, "Opening a book is not reading")
        turnPage(app)
        XCTAssertTrue(allow.waitForExistence(timeout: 15), "Reading with the switch on asks for location")
        let question = springboard.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Leaf uses your approximate location while you read or listen")).firstMatch
        XCTAssertTrue(question.waitForExistence(timeout: 5))
        XCTAssertTrue(question.label.contains("copied to your private iCloud Drive folder"), question.label)
        capture("Reading starts and iOS asks for location")
        allow.tap()
        XCTAssertTrue(allow.waitForNonExistence(timeout: 10))
        expectProbe(app, "recording after allowing") { $0.recording }
        turnPage(app)
        let state = expectProbe(app, "the next page is placed at Home") { $0.visits.count == 1 && $0.located == 1 }
        XCTAssertTrue(state.visits.first?.contains("|fixture-home|Home|") == true, state.summary)
        closeBook(app)
        openSetup(app)
        expectStatus(app, "On. Checks while you read or listen with Leaf open, up to five times per half hour.")
    }

    /// Scroll, with Nearby spot: screens read at the café join the spot already called
    /// "Café by the river"; scrolling back is not reading.
    @MainActor func testScreensReadInScrollJoinTheNearbySpotAndScrollingBackRecordsNothing() {
        continueAfterFailure = false
        let app = launch(at: Self.kyoto, scrolling: true, schedule: "8,600")
        turnOn(app)
        app.buttons["placesPrecision-spot"].tap()
        XCTAssertTrue(app.buttons["placesPrecision-spot"].isSelected)
        XCTAssertFalse(app.buttons["placesPrecision-neighbourhood"].isSelected)
        capture("Where I read setup, nearby spot")

        openNightFerry(app)
        let surface = readingSurface(app)
        Thread.sleep(forTimeInterval: 2)
        XCTAssertEqual(probe(app).located, 0, "Opening a book is not reading")
        // Reading on by scrolling, as a reader does.
        func scroll(up: Bool) {
            let from = surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? 0.8 : 0.3))
            let to = surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? 0.3 : 0.8))
            from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        scroll(up: true)
        var state = expectProbe(app, "the first screen reached is placed at the café") { $0.visits.count == 1 && $0.located == 1 }
        XCTAssertTrue(state.visits[0].hasPrefix("read|Chapter 9, "), state.summary)
        XCTAssertTrue(state.visits[0].contains("|fixture-kyoto-cafe|Café by the river|"), state.summary)
        let single = state.visits[0], placedAt = Date()
        // Two screens on before the second request is due (eight seconds here), so the
        // proven range reads differently: a screen is about one percent of this book.
        for _ in 0..<4 { scroll(up: true) }
        Thread.sleep(forTimeInterval: max(0, 9 - Date().timeIntervalSince(placedAt)))
        scroll(up: true)
        state = expectProbe(app, "the second checkpoint proves the stretch") { $0.located == 2 && $0.visits.first != single }
        XCTAssertEqual(state.visits.count, 1, state.summary)
        XCTAssertTrue(state.visits[0].contains("|fixture-kyoto-cafe|Café by the river|"), state.summary)
        let proven = state.visits[0]
        // Scrolling back up past where the stretch began is not reading.
        for _ in 0..<9 { scroll(up: false) }
        Thread.sleep(forTimeInterval: 2)
        closeBook(app)
        openSetup(app)
        state = probe(app)
        // The screen reached after the last checkpoint is part of the visit: it starts where it did.
        XCTAssertTrue(state.visits.first?.hasPrefix(proven.components(separatedBy: "–")[0] + "–") == true, "\(proven): \(state.summary)")
        XCTAssertTrue(state.visits.first?.contains("|fixture-kyoto-cafe|Café by the river|") == true, state.summary)
        XCTAssertEqual(state.visits.filter { !$0.contains("|-|-|") }.count, 1, "Only the stretch read forward has a place: \(state.summary)")
        XCTAssertLessThanOrEqual(state.visits.count, 2, "At most the unproven end of the stretch is added: \(state.summary)")
        XCTAssertEqual(state.located, 2, state.summary)
        XCTAssertEqual(state.background, 0, state.summary)
    }

    /// PDF: pages read somewhere new make a new neighbourhood, named offline.
    @MainActor func testPagesReadInAPDFSomewhereNewMakeANamedNeighbourhood() {
        continueAfterFailure = false
        let app = launch(at: Self.kyoto)
        turnOn(app)
        openGardenNotes(app)
        Thread.sleep(forTimeInterval: 2)
        XCTAssertEqual(probe(app).located, 0, "Opening a PDF is not reading")
        turnPage(app)
        var state = expectProbe(app, "the first page reached is placed") { $0.visits.count == 1 && $0.located == 1 }
        // The fixture knows Kyoto only as a spot and as the hotel's neighbourhood further south.
        XCTAssertTrue(state.visits[0].hasPrefix("read|p. 73|n"), state.summary)
        // Named on the device after the town, with its neighbourhood when there is one ("Gion, Kyoto").
        XCTAssertTrue(state.visits[0].contains("|Kyoto|") || state.visits[0].contains(", Kyoto|"),
                      "The new area is named from the bundled place names: \(state.summary)")
        Thread.sleep(forTimeInterval: 4)
        turnPage(app)
        state = expectProbe(app, "the second checkpoint proves the pages") { $0.located == 2 && $0.visits.first?.hasPrefix("read|pp. 73–74|n") == true }
        XCTAssertEqual(state.visits.count, 1, state.summary)
        // A jump back with the progress bar is not reading; the page turned to there is.
        showReaderControls(app)
        app.sliders["readingProgress"].adjust(toNormalizedSliderPosition: 0.25)
        Thread.sleep(forTimeInterval: 2)
        XCTAssertEqual(probe(app).visits.count, 1, "A jump records nothing")
        // Another part of the book: a row of its own, so pages 19–72 are never claimed.
        turnPage(app)
        closeBook(app)
        openSetup(app)
        state = probe(app)
        XCTAssertEqual(state.visits.count, 2, state.summary)
        XCTAssertTrue(state.visits[0].hasPrefix("read|pp. 73–74|n"), state.summary)
        XCTAssertTrue(state.visits[1].hasPrefix("read|p. "), state.summary)
        XCTAssertEqual(state.located, 2, state.summary)
        XCTAssertEqual(state.background, 0, state.summary)
    }

    /// Listen. Narration on screen is "Listened" at the place it started; with the app in
    /// the background it goes on as "Listened" with no place and no location request; back
    /// on screen somewhere else, a new checkpoint places what is spoken from then on.
    @MainActor func testNarrationIsListenedHereThenNoPlaceInTheBackgroundThenANewPlaceOnReturn() {
        continueAfterFailure = false
        let app = launch(at: Self.home, speech: true)
        turnOn(app)
        openNightFerry(app)
        showReaderControls(app)
        app.buttons["Listen"].tap(); app.buttons["listenFromPage"].tap()
        let player = app.otherElements["readerAudioPlayer"]
        expectation(for: NSPredicate(format: "value == %@", "Listening"), evaluatedWith: player)
        waitForExpectations(timeout: 20)
        var state = expectProbe(app, "the first sentence spoken is placed at Home", timeout: 40) { $0.visits.count == 1 && $0.located >= 1 }
        XCTAssertTrue(state.visits[0].hasPrefix("listened|Chapter 9, "), state.summary)
        XCTAssertTrue(state.visits[0].contains("|fixture-home|Home|"), state.summary)
        // The narration reads on; the second checkpoint follows the sentence spoken.
        state = expectProbe(app, "the second checkpoint", timeout: 40) { $0.located == 2 }
        XCTAssertEqual(state.visits.count, 1, state.summary)
        XCTAssertEqual(state.background, 0, state.summary)

        // Home: the narration goes on, and the phone travels.
        XCUIDevice.shared.press(.home)
        XCUIDevice.shared.location = XCUILocation(location: Self.tokyo)
        Thread.sleep(forTimeInterval: 25)
        app.activate()
        XCTAssertTrue(app.buttons["audioPlayPause"].waitForExistence(timeout: 10))
        state = expectProbe(app, "a new checkpoint on return, in another place", timeout: 60) { probe in
            probe.visits.contains { visit in
                visit.hasPrefix("listened|") && visit.contains("|fixture-tokyo|")
                    && (visit.contains("|Tokyo|") || visit.contains(", Tokyo|"))
            }
        }
        XCTAssertEqual(state.background, 0, "No location request while the app was not in front: \(state.summary)")
        XCTAssertTrue(state.visits[0].contains("|fixture-home|Home|"), state.summary)
        XCTAssertTrue(state.visits.contains { $0.hasPrefix("listened|") && $0.contains("|-|-|") }, "What was spoken in the background is Listened, with no place: \(state.summary)")
        XCTAssertTrue(state.visits.allSatisfy { $0.hasPrefix("listened|") }, state.summary)
        XCTAssertLessThanOrEqual(state.located, 5, "Within the half-hour budget: \(state.summary)")
        capture("Listening after returning from the background")
        // Pausing ends the stretch; nothing more is asked while paused.
        app.buttons["audioPlayPause"].tap()
        Thread.sleep(forTimeInterval: 4)
        let paused = probe(app)
        Thread.sleep(forTimeInterval: 5)
        XCTAssertEqual(probe(app).located, paused.located, "A paused narration asks for nothing")
    }
}
