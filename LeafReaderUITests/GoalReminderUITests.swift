import XCTest

/// Set reading goal, the reminder (G-2b). `LEAF_UI_GOAL_REMINDER=system` uses the real notification
/// centre and shows the reminder probe: its pending requests, the taps that reached Leaf and a way to
/// have the reminder's own words delivered in four seconds.
///
/// Proof P4, notifications in the simulator: (a) the permission prompt answered both ways, (b) the
/// probe lists the pending requests with their day, words, sound and badge, (c) a delivered reminder
/// is seen and tapped, (d) the tap reaches Leaf from the background and when it launches Leaf.
/// The permission prompt appears once per install, so the allow and decline cases each start from a
/// freshly installed app: the job uninstalls Leaf before it runs them.
final class GoalReminderUITests: XCTestCase {
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    private let testID = UUID().uuidString

    @MainActor private func launch(mode: String = "system", fixture: String = "feb", clock: String = "2027-02-11",
                                   largestText: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "-reader.theme", "night", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if largestText {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
            app.launchEnvironment["LEAF_UI_SCENE_GEOMETRY_FIXTURE"] = "1"
        }
        app.launchEnvironment["LEAF_UI_TEST_ID"] = testID
        app.launchEnvironment["LEAF_UI_GOAL_REMINDER"] = mode
        // The goal fixture: 2027, target 12, three counted; today is 11 February 2027 for the goal and the reminder.
        app.launchEnvironment["LEAF_UI_GOAL_FIXTURE"] = fixture
        app.launchEnvironment["LEAF_UI_GOAL_CLOCK"] = clock
        app.launchEnvironment["LEAF_UI_DAILY_QUOTES"] = "none" // the greeting marks the Library's top
        app.launch()
        XCTAssertTrue(app.otherElements["goalReminderProbe"].waitForExistence(timeout: 15) || probe(app).exists)
        return app
    }

    @MainActor private func probe(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["goalReminderProbe"].firstMatch
    }
    @MainActor private func probeValue(_ app: XCUIApplication) -> String { probe(app).value as? String ?? "" }
    @MainActor private func waitForProbe(_ app: XCUIApplication, timeout: TimeInterval = 10, _ message: String,
                                         _ condition: (String) -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, !condition(probeValue(app)) { RunLoop.current.run(until: Date().addingTimeInterval(0.3)) }
        XCTAssertTrue(condition(probeValue(app)), "\(message)\n\(probeValue(app))")
    }

    @MainActor private func openReminder(_ app: XCUIApplication) {
        app.buttons["goalReminderProbeOpen"].tap()
        XCTAssertTrue(app.switches["goalReminderToggle"].waitForExistence(timeout: 5))
    }
    @MainActor private func tapToggle(_ app: XCUIApplication) {
        // In a Form the switch's frame includes its label: tap the switch itself.
        app.switches["goalReminderToggle"].coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
    }

    /// The system's notification prompt, answered; false when none appeared.
    @MainActor @discardableResult private func answerPrompt(allow: Bool, timeout: TimeInterval = 12) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let alert = springboard.alerts.firstMatch
            if alert.exists {
                let attachment = XCTAttachment(string: alert.debugDescription); attachment.name = "Permission prompt"; attachment.lifetime = .keepAlways; add(attachment)
                capture(allow ? "P4a prompt before Allow" : "P4a prompt before Don't Allow")
                let button = allow ? alert.buttons["Allow"] : alert.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Don'")).firstMatch
                XCTAssertTrue(button.exists, alert.debugDescription)
                button.tap()
                return true
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return false
    }

    /// Switches the reminder on with permission allowed (asking if this install never has) and saves.
    @MainActor private func turnOnAndSave(_ app: XCUIApplication) {
        openReminder(app)
        tapToggle(app)
        answerPrompt(allow: true, timeout: 6)
        let toggle = app.switches["goalReminderToggle"]
        let on = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '1'"), object: toggle)
        XCTAssertEqual(XCTWaiter.wait(for: [on], timeout: 8), .completed, "The switch turns on once allowed")
        app.buttons["goalReminderProbeSave"].tap()
        waitForProbe(app, "The week is scheduled") { $0.contains("setting 2027#0 on") && $0.contains("pending 7") }
    }

    // MARK: P4 (a) and (b)

    /// Fresh install. Allow: the switch turns on and the pending requests carry the preview's words,
    /// no sound and no badge, one each for the next seven chosen days of the goal's year.
    @MainActor func testP4AllowOnThePromptSchedulesTheNextSevenChosenDays() {
        let app = launch()
        waitForProbe(app, "Nothing is asked or pending before the switch") { $0.contains("permission notAsked") && $0.contains("pending 0") }
        openReminder(app)
        XCTAssertFalse(springboard.alerts.firstMatch.waitForExistence(timeout: 3), "Opening the screen asks for nothing")
        let preview = app.descendants(matching: .any)["goalReminderPreview"].firstMatch
        XCTAssertTrue(preview.exists)
        XCTAssertEqual(preview.value as? String, "A little room to read.")
        capture("Reminder screen, off, before asking")
        tapToggle(app)
        XCTAssertTrue(answerPrompt(allow: true), "Turning the switch on asks, once")
        let toggle = app.switches["goalReminderToggle"]
        let on = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '1'"), object: toggle)
        XCTAssertEqual(XCTWaiter.wait(for: [on], timeout: 8), .completed)
        capture("Reminder screen, on")
        app.buttons["goalReminderProbeSave"].tap()
        // Thursday 11 February 2027 at noon: today's 20:30 is still ahead, then Monday to Friday.
        waitForProbe(app, "Seven pending, Monday to Friday from today") { $0.contains("pending 7") }
        let value = probeValue(app)
        let attachment = XCTAttachment(string: value); attachment.name = "Pending requests"; attachment.lifetime = .keepAlways; add(attachment)
        XCTAssertTrue(value.contains("permission allowed"), value)
        for day in ["2027-02-11", "2027-02-12", "2027-02-15", "2027-02-16", "2027-02-17", "2027-02-18", "2027-02-19"] {
            XCTAssertTrue(value.contains("leaf.goal-reminder.\(day)|\(day) 20:30|once|Leaf|A little room to read.|sound none|badge none"), "\(day)\n\(value)")
        }
        XCTAssertFalse(value.contains("2027-02-13") || value.contains("2027-02-14"), "Not on days left unchosen")
        // Opening it again asks nothing more.
        openReminder(app)
        tapToggle(app)
        XCTAssertFalse(answerPrompt(allow: true, timeout: 4), "Leaf asks once")
        app.buttons["goalReminderProbeCancel"].tap()
        waitForProbe(app, "Cancel keeps the saved week") { $0.contains("setting 2027#0 on") && $0.contains("pending 7") }
    }

    /// Fresh install. Don't Allow: the switch stays off, the way to iPhone Settings is shown, nothing is pending.
    @MainActor func testP4DeclineKeepsTheSwitchOff() {
        let app = launch()
        openReminder(app)
        tapToggle(app)
        XCTAssertTrue(answerPrompt(allow: false))
        let settings = app.buttons["goalReminderSettings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 8), "Declined: a way to iPhone Settings")
        XCTAssertEqual(app.switches["goalReminderToggle"].value as? String, "0")
        capture("Reminder screen, declined")
        tapToggle(app)
        XCTAssertFalse(answerPrompt(allow: true, timeout: 4), "A declined install is not asked again")
        XCTAssertEqual(app.switches["goalReminderToggle"].value as? String, "0")
        app.buttons["goalReminderProbeSave"].tap()
        waitForProbe(app, "Nothing pending, the setting off") { $0.contains("permission denied") && $0.contains("pending 0") && !$0.contains(" on ") }
    }

    // MARK: P4 (c) and (d)

    /// The reminder's own words, delivered with Leaf in the background, seen on the Home Screen and tapped.
    @MainActor func testP4DeliveredReminderIsSeenAndTheTapReachesLeaf() {
        let app = launch()
        turnOnAndSave(app)
        app.buttons["goalReminderProbeDeliver"].tap()
        XCUIDevice.shared.press(.home)
        let banner = reminderBanner()
        XCTAssertTrue(banner.waitForExistence(timeout: 30), "The reminder arrives\n\(springboard.debugDescription)")
        capture("P4c reminder banner")
        let attachment = XCTAttachment(string: banner.debugDescription); attachment.name = "Banner"; attachment.lifetime = .keepAlways; add(attachment)
        banner.tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15))
        waitForProbe(app, "The tap reached Leaf") { $0.contains("taps 1") }
        waitForProbe(app, "Coming to the front cleared what was delivered") { $0.contains("delivered 0") }
    }

    /// A reminder due while Leaf is in front is not shown; one delivered while Leaf is away is cleared when it opens.
    @MainActor func testP4InFrontNothingIsShownAndOpeningLeafClearsDelivered() {
        let app = launch()
        turnOnAndSave(app)
        app.buttons["goalReminderProbeDeliver"].tap()
        XCTAssertFalse(reminderBanner().waitForExistence(timeout: 9), "Not shown while Leaf is in front")
        app.buttons["goalReminderProbeDeliver"].tap()
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(reminderBanner().waitForExistence(timeout: 30))
        waitForBannerToGo()
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15))
        waitForProbe(app, "Delivered reminders are cleared when Leaf opens") { $0.contains("delivered 0") && $0.contains("taps 0") }
    }

    /// Leaf is not running: tapping the reminder launches it, and the delegate set when the app is made receives the tap.
    @MainActor func testP4TapLaunchesLeafAndReachesTheDelegate() {
        var app = launch()
        turnOnAndSave(app)
        let before = launchTaps(app)
        app.buttons["goalReminderProbeDeliver"].tap()
        app.terminate()
        let banner = reminderBanner()
        XCTAssertTrue(banner.waitForExistence(timeout: 30), "The reminder arrives with Leaf closed")
        banner.tap()
        // The system launches Leaf without the test's arguments, so the tap is read back after a test launch.
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
        sleep(3)
        capture("P4d Leaf launched by the reminder")
        app.terminate()
        app = launch()
        waitForProbe(app, "The launch tap reached the delegate") { self.launchTaps(from: $0) == before + 1 }
    }

    // MARK: The row in Reading goals

    /// Runs first in a freshly installed app. Saving a goal asks for nothing and schedules nothing.
    @MainActor func testAGoalSavedAloneAsksForNothing() {
        let app = launch(fixture: "december", clock: "2026-12-20")
        openReadingGoals(app)
        let row = app.buttons["goalReminderRow"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("Off"), row.label)
        capture("Reading goals with the Reminder row")
        app.buttons["goalSave"].tap()
        XCTAssertFalse(springboard.alerts.firstMatch.waitForExistence(timeout: 4), "Save alone asks for nothing")
        waitForProbe(app, "Nothing asked, nothing pending") { $0.contains("permission notAsked") && $0.contains("pending 0") && !$0.contains(" on ") }
    }

    /// The row's Reminder screen is a draft: Cancel drops it, Save keeps it, for the goal just saved.
    @MainActor func testTheRowIsSavedWithSaveAndDroppedWithCancel() {
        let app = launch(mode: "fake", fixture: "december", clock: "2026-12-20")
        openReadingGoals(app)
        XCTAssertEqual(app.buttons["goalSave"].label, "Set goal")
        XCTAssertTrue(app.staticTexts["On this device and in its backup"].exists)
        let settingsNote = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "You can change these settings on this device.")).firstMatch
        reveal(settingsNote, in: app)
        XCTAssertTrue(settingsNote.isHittable)
        capture("Reading goals uses device wording before Set goal")
        turnOnInRow(app)
        XCTAssertFalse(app.buttons["goalReminderRow"].label.contains("Off"), app.buttons["goalReminderRow"].label)
        app.navigationBars.buttons["Cancel"].tap()
        waitForProbe(app, "Cancel schedules nothing") { $0.contains("pending 0") && !$0.contains(" on ") }

        openReadingGoals(app)
        XCTAssertTrue(app.buttons["goalReminderRow"].label.contains("Off"), "The cancelled draft is gone")
        turnOnInRow(app)
        app.buttons["goalSave"].tap()
        // 2027 begins on a Friday: nothing in December, Monday to Friday from 1 January.
        waitForProbe(app, "Saved with the new goal, from 1 January, without Reading History consent") {
            $0.contains("setting 2027#0 on") && $0.contains("pending 7")
        }
        let history = app.buttons["openReadingHistory"]
        revealSettingsRow(history, app: app)
        XCTAssertTrue(history.label.contains("Off"), history.label)
        let value = probeValue(app)
        XCTAssertTrue(value.contains("2027-01-01 20:30") && value.contains("2027-01-11 20:30"), value)
        XCTAssertFalse(value.contains("2026-12"), value)
    }

    @MainActor func testDeniedPermissionIsVisibleInTheGoalsRowAndReminder() {
        let app = launch(mode: "fake-denied")
        openReadingGoals(app)
        openReminderRow(app)
        tapToggle(app)
        let settings = app.buttons["goalReminderSettings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        XCTAssertEqual(settings.label, "Open Settings")
        XCTAssertEqual(app.switches["goalReminderToggle"].value as? String, "0")
        reveal(settings, in: app)
        capture("Reminder permission denied and Open Settings")
        app.navigationBars["Reminder"].buttons.firstMatch.tap()
        let row = app.buttons["goalReminderRow"]
        XCTAssertTrue(row.label.contains("Off in iPhone Settings"), row.label)
        XCTAssertTrue(row.label.contains("On this device only"), row.label)
        reveal(row, in: app)
        capture("Reading goals shows Off in iPhone Settings")
        app.navigationBars.buttons["Cancel"].tap()
        waitForProbe(app, "Denied schedules nothing") { $0.contains("permission denied") && $0.contains("pending 0") }
    }

    @MainActor func testSchedulingFailureIsVisibleInTheGoalsRowAndReminder() {
        let app = launch(mode: "fake-failure")
        openReadingGoals(app)
        turnOnInRow(app)
        app.buttons["goalSave"].tap()
        waitForProbe(app, "A failed request leaves the six successful ones") { $0.contains("setting 2027#0 on") && $0.contains("pending 6") }
        openReadingGoals(app)
        let row = app.buttons["goalReminderRow"]
        XCTAssertTrue(row.label.contains("Couldn’t schedule all reminders. Try again."), row.label)
        openReminderRow(app)
        let retry = app.buttons["goalReminderRetry"]
        reveal(retry, in: app)
        XCTAssertTrue(retry.isHittable)
        capture("Reminder scheduling error and retry")
        retry.tap()
        XCTAssertTrue(retry.exists)
    }

    @MainActor func testNextYearShowsItsFirstChosenDayAndReplacesOnlyWhenSaved() {
        let app = launch(mode: "fake", fixture: "unseeded", clock: "2026-12-20")
        openReadingGoals(app)
        app.buttons["2026"].tap()
        turnOnInRow(app)
        app.buttons["goalSave"].tap()
        waitForProbe(app, "The current year starts with seven reminders") { $0.contains("setting 2026#0 on") && $0.contains("pending 7") }

        openReadingGoals(app)
        openReminderRow(app)
        app.buttons["goalReminderDay-6"].tap() // Friday, 1 January 2027
        tapToggle(app)
        let first = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "January 4, 2027")).firstMatch
        let replacement = app.staticTexts["Saving this ends this year’s reminder."]
        XCTAssertTrue(first.exists, app.debugDescription)
        reveal(replacement, in: app)
        XCTAssertTrue(replacement.isHittable)
        capture("Next year starts Monday January 4 and replaces this year on Save")
        app.navigationBars["Reminder"].buttons.firstMatch.tap()
        app.navigationBars.buttons["Cancel"].tap()
        waitForProbe(app, "Cancel keeps this year's reminder") { $0.contains("setting 2026#0 on") && $0.contains("pending 7") }

        openReadingGoals(app)
        turnOnInRow(app)
        app.buttons["goalSave"].tap()
        waitForProbe(app, "Only the next year's reminder is queued after Save") {
            $0.contains("setting 2027#0 on") && $0.contains("2027-01-01 20:30") && !$0.contains("2026-12")
        }
    }

    @MainActor func testAllSevenDayButtonsAtLargestTextAndTheLastDayStaysSelected() {
        let app = launch(mode: "fake", largestText: true)
        registerSceneGeometryCleanup(app: app)
        openReminder(app)
        let names = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
        for (index, name) in names.enumerated() {
            let day = app.buttons["goalReminderDay-\(index + 1)"]
            reveal(day, in: app)
            XCTAssertGreaterThanOrEqual(visibleFrame(of: day, in: app).height, 32, name)
            XCTAssertEqual(day.label, name)
            XCTAssertGreaterThanOrEqual(day.frame.height, 44, name)
        }
        capture("All seven weekday controls at largest Dynamic Type in portrait")
        for weekday in 3...6 {
            let day = app.buttons["goalReminderDay-\(weekday)"]
            reveal(day, in: app)
            tapVisibleCentre(of: day, in: app)
        }
        let monday = app.buttons["goalReminderDay-2"]
        reveal(monday, in: app)
        XCTAssertFalse(monday.isEnabled)
        XCTAssertTrue(monday.isSelected)
        capture("Last chosen weekday stays selected at largest Dynamic Type")
        let sunday = app.buttons["goalReminderDay-1"]
        reveal(sunday, in: app)
        tapVisibleCentre(of: sunday, in: app)
        XCTAssertTrue(monday.isEnabled)
        reveal(monday, in: app)
        tapVisibleCentre(of: monday, in: app)
        XCTAssertFalse(sunday.isEnabled)

        app.buttons["goalReminderProbeCancel"].tap()
        setReaderOrientation(.landscapeLeft, app: app)
        openReminder(app)
        let form = app.descendants(matching: .any)["goalReminderForm"].firstMatch
        let day = app.buttons["goalReminderDay-3"]
        for _ in 0..<5 where visibleFrame(of: day, in: app).height < 44 {
            let start = form.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.84))
            let end = form.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.35))
            start.press(forDuration: 0, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.12)
        }
        capture("Weekday controls at largest Dynamic Type in landscape")
        for (index, name) in names.enumerated() {
            let button = app.buttons["goalReminderDay-\(index + 1)"]
            XCTAssertGreaterThanOrEqual(visibleFrame(of: button, in: app).height, 32, name)
            XCTAssertEqual(button.label, name)
        }
        tapVisibleCentre(of: day, in: app)
        XCTAssertFalse(day.isSelected)
        app.buttons["goalReminderProbeCancel"].tap()
    }

    /// Show on Library, Show pace and Reminder in every combination: each does only its own part.
    @MainActor func testTheThreeChoicesInEveryCombination() {
        let app = launch(mode: "fake")
        for library in [true, false] { for pace in [true, false] { for remind in [true, false] {
            let name = "library \(library), pace \(pace), reminder \(remind)"
            openReadingGoals(app)
            setSwitch("goalShowOnLibrary", to: library, in: app)
            setSwitch("goalShowPace", to: pace, in: app)
            setReminder(remind, in: app)
            app.buttons["goalSave"].tap()
            waitForProbe(app, name) { remind ? $0.contains("setting 2027#0 on") && $0.contains("pending 7")
                                              : !$0.contains(" on ") && $0.contains("pending 0") }
            app.selectTab("Library")
            let tile = app.buttons["openGoalBooks"]
            if library {
                XCTAssertTrue(tile.waitForExistence(timeout: 5), name)
                XCTAssertEqual(tile.label.localizedCaseInsensitiveContains("ahead"), pace, "\(name): \(tile.label)")
            } else {
                XCTAssertFalse(tile.waitForExistence(timeout: 2), name)
            }
        } } }
    }

    // MARK: The tap

    /// A tapped reminder brings the Library back to its top screen, scrolled up; an open book stays open.
    @MainActor func testTheTapOpensTheLibraryAtItsTopAndLeavesABookOpen() {
        let app = launch()
        turnOnAndSave(app)
        // From another tab, with the Library scrolled down.
        app.selectTab("Library")
        app.swipeUp(); app.swipeUp()
        let heading = app.staticTexts["Your books. Your pace."]
        XCTAssertLessThan(visibleFrame(of: heading, in: app).height, 1, "Scrolled away from the top")
        app.selectTab("Settings")
        deliverAndTap(app)
        XCTAssertTrue(app.tabBars.buttons["Library"].isSelected)
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline, visibleFrame(of: heading, in: app).height < 1 { RunLoop.current.run(until: Date().addingTimeInterval(0.3)) }
        XCTAssertGreaterThan(visibleFrame(of: heading, in: app).height, 0, "Scrolled to the top")
        capture("Library after a tapped reminder")

        // A screen pushed in the Library is closed.
        let places = app.buttons["openReadingPlaces"]
        XCTAssertTrue(places.waitForExistence(timeout: 5))
        tapVisibleCentre(of: places, in: app)
        XCTAssertTrue(places.waitForNonExistence(timeout: 5), "Reading places is pushed")
        deliverAndTap(app)
        XCTAssertTrue(places.waitForExistence(timeout: 8), "The pushed screen was closed")
        waitForProbe(app, "Two taps reached Leaf") { $0.contains("taps 2") }

        // A book already open stays open.
        let book = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'book-'")).firstMatch
        for _ in 0..<6 where visibleFrame(of: book, in: app).height < 40 { app.swipeUp() }
        // The probe is under an open book: ask for the delivery in twelve seconds, then open the book.
        app.buttons["goalReminderProbeDeliverLater"].tap()
        tapVisibleCentre(of: book, in: app)
        let web = app.webViews["bookWebView"]
        XCTAssertTrue(web.waitForExistence(timeout: 10))
        tapBanner(app)
        sleep(2)
        XCTAssertTrue(web.exists, "The book stays open")
        capture("Book still open after a tapped reminder")
    }

    @MainActor private func deliverAndTap(_ app: XCUIApplication) {
        app.buttons["goalReminderProbeDeliver"].tap()
        tapBanner(app)
    }

    @MainActor private func tapBanner(_ app: XCUIApplication) {
        XCUIDevice.shared.press(.home)
        let banner = reminderBanner()
        XCTAssertTrue(banner.waitForExistence(timeout: 30), "The reminder arrives")
        banner.tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15))
    }

    @MainActor private func openReadingGoals(_ app: XCUIApplication) {
        if !app.tabBars.buttons["Settings"].isSelected { app.selectTab("Settings") }
        let row = app.buttons["openReadingGoals"]
        revealSettingsRow(row, app: app)
        let visible = visibleFrame(of: row, in: app)
        // The debug reminder probe overlays the centre of Settings near the tab bar.
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: visible.minX + 48 - app.frame.minX, dy: visible.midY - app.frame.minY)).tap()
        XCTAssertTrue(app.buttons["goalSave"].waitForExistence(timeout: 5))
    }

    @MainActor private func turnOnInRow(_ app: XCUIApplication) { setReminder(true, in: app) }

    @MainActor private func openReminderRow(_ app: XCUIApplication) {
        let row = app.buttons["goalReminderRow"]
        reveal(row, in: app)
        tapVisibleCentre(of: row, in: app)
        XCTAssertTrue(app.switches["goalReminderToggle"].waitForExistence(timeout: 5))
    }

    /// Opens the Reminder screen from the row, sets the switch, and goes back to Reading goals.
    @MainActor private func setReminder(_ on: Bool, in app: XCUIApplication) {
        let row = app.buttons["goalReminderRow"]
        openReminderRow(app)
        let toggle = app.switches["goalReminderToggle"]
        if (toggle.value as? String == "1") != on { tapToggle(app) }
        let expected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", on ? "1" : "0"), object: toggle)
        XCTAssertEqual(XCTWaiter.wait(for: [expected], timeout: 5), .completed)
        app.navigationBars["Reminder"].buttons.firstMatch.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5))
    }

    @MainActor private func setSwitch(_ id: String, to value: Bool, in app: XCUIApplication) {
        let control = app.switches[id]
        reveal(control, in: app)
        XCTAssertTrue(control.waitForExistence(timeout: 5))
        let expected = value ? "1" : "0"
        if control.value as? String != expected { control.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap() }
        XCTAssertEqual(control.value as? String, expected)
    }

    @MainActor private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<8 {
            if visibleFrame(of: element, in: app).height >= 25 { return }
            if element.exists && element.frame.midY < app.frame.midY { app.swipeDown() } else { app.swipeUp() }
        }
    }

    // MARK: Helpers

    @MainActor private func reminderBanner() -> XCUIElement {
        springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'A little room to read.'")).firstMatch
    }
    @MainActor private func waitForBannerToGo() {
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline, reminderBanner().exists { RunLoop.current.run(until: Date().addingTimeInterval(0.5)) }
    }
    @MainActor private func launchTaps(_ app: XCUIApplication) -> Int { launchTaps(from: probeValue(app)) }
    private func launchTaps(from value: String) -> Int {
        value.split(separator: "\n").first { $0.hasPrefix("all taps ") }.flatMap { Int($0.dropFirst("all taps ".count)) } ?? -1
    }
}
