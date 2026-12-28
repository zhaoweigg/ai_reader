import CoreLocation
import XCTest

/// The guide in the real app: the Settings row, “Open …”, the “?” on four pages, and proof that none of
/// them changes a setting, asks for anything or adds reading activity. FeatureGuideUITests covers the
/// guide's own screens in an isolated host.
final class FeatureGuideDoorsUITests: XCTestCase {
    /// An entry with “Open …”, and how to know its real page is showing.
    private struct Door {
        var token: String, area: String, entry: String, title: String, page: String, marker: String
    }
    private static let pushes = [
        Door(token: "iCloud", area: "sync", entry: "sync.icloud", title: "The iCloud screen", page: "iCloud", marker: "syncStatus"),
        Door(token: "places", area: "places", entry: "places.setup", title: "Where I read", page: "Where I read", marker: "placesEnabled"),
        Door(token: "history", area: "history", entry: "history.recording", title: "Reading history", page: "Reading history", marker: "historyEnabled"),
        Door(token: "floatingButton", area: "settings", entry: "settings.floating-button", title: "Floating button settings", page: "Floating button", marker: "resetChatButtonTransparency"),
        Door(token: "ai", area: "ask-leaf", entry: "ai.settings", title: "AI settings and their defaults", page: "AI settings", marker: "aiProvider"),
        Door(token: "nyt", area: "discover", entry: "discover.nyt-key", title: "The optional NYT key", page: "NYT Books", marker: "nytAPIKey"),
        Door(token: "websiteLog", area: "settings", entry: "settings.diagnostics", title: "Diagnostics", page: "Website log", marker: "zlibraryWebsiteTest"),
        Door(token: "visitsKeptApart", area: "places", entry: "places.kept-apart", title: "Visits kept apart", page: "Visits kept apart", marker: "keptApartFolded"),
    ]

    override func setUp() { continueAfterFailure = false }

    // MARK: Open

    @MainActor func testOpenPushesTheFirstFourRealPagesAndReturnsToTheEntry() {
        let app = launch()
        openGuide(app)
        for door in Self.pushes.prefix(4) { checkPush(door, app: app) }
    }

    @MainActor func testOpenPushesTheOtherFourRealPagesAndReturnsToTheEntry() {
        let app = launch()
        openGuide(app)
        for door in Self.pushes.dropFirst(4) { checkPush(door, app: app) }
        // A page opened from an entry still opens its own pages, and every Back is one step.
        let door = Self.pushes[4]
        openEntry(door, app: app)
        open(door.token, app: app)
        XCTAssertTrue(app.navigationBars[door.page].waitForExistence(timeout: 6))
        let prompts = app.buttons["openQuickPrompts"]
        bring(prompts, app: app)
        tapVisibleCentre(of: prompts, in: app)
        XCTAssertTrue(app.navigationBars[door.page].waitForNonExistence(timeout: 6))
        back(app)
        XCTAssertTrue(app.navigationBars[door.page].waitForExistence(timeout: 6))
        back(app)
        assertEntry(door.title, app: app)
    }

    /// Reading goals is a sheet: Cancel and an ordinary Save both come back to the entry.
    @MainActor func testOpenPresentsReadingGoalsAndReturnsToTheEntry() {
        let app = launch(["LEAF_UI_GOAL_REMINDER": "fake"])
        openGuide(app)
        openEntry(area: "goals", entry: "goals.set", title: "Setting a goal", app: app)
        open("goals", app: app)
        XCTAssertTrue(app.navigationBars["Reading goals"].waitForExistence(timeout: 6))
        capture("Reading goals opened from the guide")
        app.navigationBars["Reading goals"].buttons["Cancel"].tap()
        XCTAssertTrue(app.navigationBars["Reading goals"].waitForNonExistence(timeout: 6))
        assertEntry("Setting a goal", app: app)
        open("goals", app: app)
        XCTAssertEqual(app.buttons["goalSave"].label, "Set goal", "Opening and cancelling set no goal")
        app.buttons["goalSave"].tap()
        XCTAssertTrue(app.navigationBars["Reading goals"].waitForNonExistence(timeout: 6))
        assertEntry("Setting a goal", app: app)
        XCTAssertFalse(springboard.alerts.firstMatch.exists, "Nothing asks for notifications")
    }

    /// A goals file this Leaf cannot use: Settings has no Reading goals row, and the entry says why.
    @MainActor func testUnavailableGoalsKeepThePathAndSayWhy() {
        let app = launch(["LEAF_UI_GOAL_FIXTURE": "newer"])
        openGuide(app)
        openEntry(area: "goals", entry: "goals.set", title: "Setting a goal", app: app)
        XCTAssertTrue(text(containing: "Settings › Reading goals.", app: app).exists, "The written path stays")
        let reason = element("guide-open-unavailable", app: app)
        scrollTo(reason, app: app)
        XCTAssertTrue(reason.label.contains("a newer version of Leaf saved it"), reason.label)
        XCTAssertFalse(element("guide-open-goals", app: app).exists)
        capture("Reading goals unavailable")
        for _ in 0..<3 { back(app) }
        bring(app.buttons["openReadingHistory"], app: app)
        XCTAssertFalse(app.buttons["openReadingGoals"].exists)
    }

    // MARK: Help on a page

    @MainActor func testHelpOnFourPagesIsReadOnlyAndChangesNothing() {
        let app = launch()
        let pages: [(row: String, token: String, page: String, title: String, control: String)] = [
            ("openICloudSync", "iCloud", "iCloud", "The iCloud screen", "syncChooseFolder"),
            ("openReadingPlaces", "places", "Where I read", "Where I read", "placesEnabled"),
            ("openReadingHistory", "history", "Reading history", "Reading history", "historyEnabled"),
            ("openAISettings", "ai", "AI settings", "AI settings and their defaults", "aiProvider"),
        ]
        for page in pages {
            openSettingsRow(page.row, app: app)
            XCTAssertTrue(app.navigationBars[page.page].waitForExistence(timeout: 6), page.page)
            let control = element(page.control, app: app)
            XCTAssertTrue(control.waitForExistence(timeout: 6), page.control)
            let before = control.value as? String, place = control.frame
            let help = element("guide-help-\(page.token)", app: app)
            XCTAssertEqual(help.label, "Help with \(page.page)")
            XCTAssertGreaterThanOrEqual(min(help.frame.width, help.frame.height), 30, "\(page.page): \(help.frame)")
            help.tap()
            assertEntry(page.title, app: app)
            capture("Help on \(page.page)")
            // Read-only: nothing opens a page, here or in an entry reached from here.
            let opens = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'guide-open-'"))
            let helps = helpBar(app).buttons.matching(NSPredicate(format: "label BEGINSWITH 'Help with'"))
            XCTAssertEqual(opens.count, 0); XCTAssertEqual(helps.count, 0)
            let related = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'guide-related-'")).firstMatch
            scrollTo(related, app: app)
            related.tap()
            XCTAssertNotEqual(element("guide-entry-title", app: app).label, page.title)
            XCTAssertEqual(opens.count, 0); XCTAssertEqual(helps.count, 0)
            closeHelp(app)
            XCTAssertTrue(app.navigationBars[page.page].exists)
            XCTAssertEqual(control.value as? String, before, "\(page.page) keeps its setting")
            XCTAssertEqual(control.frame.minY, place.minY, accuracy: 2, "\(page.page) has not scrolled")
            XCTAssertFalse(springboard.alerts.firstMatch.exists, "\(page.page): help asks for nothing")
            back(app)
        }
    }

    /// Typing goes on in the same place after help, and nothing typed is lost or saved.
    @MainActor func testHelpKeepsUnsavedAISettingsAndTheCursor() {
        let app = launch(["LEAF_UI_AI_SETUP": "anthropic"])
        openSettingsRow("openAISettings", app: app)
        let model = app.textFields["aiModel"]
        XCTAssertTrue(model.waitForExistence(timeout: 6))
        let original = model.value as? String ?? ""
        // Near the start of the text: a first tap there puts the cursor at the nearest word's edge.
        model.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).tap()
        app.typeText("X")
        let typed = model.value as? String ?? ""
        XCTAssertEqual(typed.count, original.count + 1, typed)
        XCTAssertFalse(typed.hasSuffix("X"), "The cursor is inside the text: \(typed)")
        element("guide-help-ai", app: app).tap()
        assertEntry("AI settings and their defaults", app: app)
        closeHelp(app)
        app.typeText("Y")
        XCTAssertEqual(model.value as? String, typed.replacingOccurrences(of: "X", with: "XY"), "The next key lands where the last one did")
        capture("AI settings after help, typing in the middle")

        // A half-typed key: a password field clears itself when editing starts again.
        let key = app.secureTextFields["aiAPIKey"]
        key.tap()
        app.typeText("abc")
        element("guide-help-ai", app: app).tap()
        assertEntry("AI settings and their defaults", app: app)
        closeHelp(app)
        app.typeText("d")
        XCTAssertEqual((key.value as? String)?.count, 4, "The key typed so far stays: \(key.value ?? "nil")")
        XCTAssertEqual(model.value as? String, typed.replacingOccurrences(of: "X", with: "XY"))

        back(app)
        // iOS can offer to save what was typed in a password field, over the page.
        for owner in [XCUIApplication(bundleIdentifier: "com.apple.springboard"), app] {
            let decline = owner.buttons["Not Now"].firstMatch
            if decline.waitForExistence(timeout: 2) { decline.tap(); break }
        }
        openSettingsRow("openAISettings", app: app)
        XCTAssertTrue(model.waitForExistence(timeout: 6))
        XCTAssertEqual(model.value as? String, original, "Help saved nothing")
    }

    /// The “?” fits beside the title at the largest text size, and help opens at full height.
    @MainActor func testHelpSheetsInNight() {
        let app = launch(arguments: ["-reader.theme", "night"])
        for (row, token, page) in [("openICloudSync", "iCloud", "iCloud"), ("openReadingPlaces", "places", "Where I read"),
                                   ("openAISettings", "ai", "AI settings")] {
            openSettingsRow(row, app: app)
            let help = element("guide-help-\(token)", app: app)
            XCTAssertTrue(help.waitForExistence(timeout: 6), page)
            help.tap()
            XCTAssertTrue(element("guide-entry-title", app: app).waitForExistence(timeout: 6), page)
            Thread.sleep(forTimeInterval: 0.6)
            capture("Night - help on \(page)")
            closeHelp(app)
            back(app)
        }
    }

    @MainActor func testHelpFitsAtTheLargestTextInNight() {
        let app = launch(arguments: ["-reader.theme", "night", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        for (row, token, page) in [("openICloudSync", "iCloud", "iCloud"), ("openReadingPlaces", "places", "Where I read"),
                                   ("openReadingHistory", "history", "Reading history"), ("openAISettings", "ai", "AI settings")] {
            openSettingsRow(row, app: app)
            let help = element("guide-help-\(token)", app: app)
            XCTAssertTrue(help.waitForExistence(timeout: 6), page)
            XCTAssertTrue(app.frame.contains(help.frame), "\(page): \(help.frame)")
            capture("Largest text - \(page)")
            help.tap()
            XCTAssertTrue(helpBar(app).waitForExistence(timeout: 6))
            XCTAssertLessThan(helpBar(app).frame.minY, app.frame.height * 0.2, "Help opens at full height")
            capture("Largest text - help on \(page)")
            closeHelp(app)
            back(app)
        }
        for _ in 0..<12 { app.swipeDown(velocity: .fast) }
        openGuide(app)
        capture("Largest text - guide home")
        // Which features are new changes with the releases.
        let entry = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'guide-new-'")).firstMatch
        scrollTo(entry, app: app)
        let title = entry.label
        entry.tap()
        assertEntry(title, app: app)
        capture("Largest text - newest entry")
    }

    // MARK: Looking things up

    /// Ten lookups with nothing in the Library, then a fresh guide after leaving it and after a relaunch.
    @MainActor func testTenLookupsWithAnEmptyLibrary() {
        let app = launch(["LEAF_UI_EMPTY_LIBRARY": "1"])
        openGuide(app)
        let field = app.textFields["guide-search"]
        for (query, id) in [
            ("朗读", "listen.start"), ("阅读时间", "history.recording"), ("dark mode", "settings.theme"), ("同步", "sync.turn-on"),
            ("bookmark", "notes.bookmarks"), ("目标", "goals.set"), ("footnote", "reader.footnotes"), ("翻译", "reader.selection"),
            ("api key", "ask-leaf.provider"), ("what leaves the device", "overview.privacy"),
        ] {
            field.tap()
            field.typeText(query + "\n")
            let results = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'guide-result-'"))
            XCTAssertTrue(results.firstMatch.waitForExistence(timeout: 5), query)
            let shown = (0..<min(4, results.count)).map { results.element(boundBy: $0).identifier }
            XCTAssertTrue(shown.contains("guide-result-\(id)"), "\(query): \(shown)")
            element("guide-search-reset", app: app).tap()
        }
        field.tap()
        field.typeText("guide-proof-pelican-731\n")
        XCTAssertTrue(element("guide-clear-no-results", app: app).waitForExistence(timeout: 5))
        back(app)
        XCTAssertTrue(app.buttons["openLeafGuide"].waitForExistence(timeout: 6))
        openGuide(app)
        XCTAssertEqual(field.value as? String, "Search the guide", "A fresh guide starts empty")
        app.terminate()
        app.launch()
        openGuide(app)
        XCTAssertEqual(field.value as? String, "Search the guide")
    }

    /// The speeds Listen offers can be looked up by number in both languages, and the entry says what changed.
    @MainActor func testListenSpeedEntryIsFoundByItsNumbers() {
        let app = launch()
        openGuide(app)
        let field = app.textFields["guide-search"]
        for query in ["2.5x", "3x", "三倍", "4x", "四倍"] {
            field.tap()
            field.typeText(query + "\n")
            XCTAssertTrue(element("guide-result-listen.speed", app: app).waitForExistence(timeout: 5), query)
            XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'guide-result-'")).firstMatch.identifier, "guide-result-listen.speed", query)
            if query != "四倍" { element("guide-search-reset", app: app).tap() }
        }
        element("guide-result-listen.speed", app: app).tap()
        assertEntry("Speed", app: app)
        capture("guide-listen-speed")
        app.swipeUp()
        capture("guide-listen-speed-2")
    }

    /// The screens the two product reviewers read, from the real Settings with a fresh library.
    @MainActor func testGuideScreensForPM() {
        let app = launch()
        app.selectTab("Settings")
        let row = app.buttons["openLeafGuide"]
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        XCTAssertLessThan(row.frame.minY, app.buttons["Day theme"].frame.minY, "The first row, above App theme")
        capture("guide-settings-row")
        openGuide(app)
        XCTAssertTrue(app.textFields["guide-search"].isHittable)
        XCTAssertTrue(element("guide-area-overview", app: app).exists)
        capture("guide-home")
        let field = app.textFields["guide-search"]
        for (query, id, name) in [("朗读", "listen.start", "listen"), ("阅读时间", "history.recording", "history")] {
            field.tap()
            field.typeText(query + "\n")
            XCTAssertTrue(element("guide-result-\(id)", app: app).waitForExistence(timeout: 5))
            XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'guide-result-'")).firstMatch.identifier, "guide-result-\(id)")
            capture("guide-search-\(name)")
            if name == "listen" { element("guide-search-reset", app: app).tap() }
        }
        element("guide-search-reset", app: app).tap()
        field.tap()
        field.typeText("怎么换字体\n")
        XCTAssertTrue(element("guide-result-reader.appearance", app: app).waitForExistence(timeout: 5))
        capture("guide-search-question")
        element("guide-search-reset", app: app).tap()
        field.tap()
        field.typeText("听写语言\n")
        XCTAssertTrue(element("guide-result-ask-leaf.dictation", app: app).waitForExistence(timeout: 5))
        capture("guide-search-dictation")
        // Each of these opens the entry its readers mean first.
        for (query, id) in [("书架", "library.search"), ("阅读记录", "history.recording"), ("书单", "discover.lists"),
                            ("提醒我", "goals.reminder"), ("连续阅读", "history.statistics")] {
            element("guide-search-reset", app: app).tap()
            field.tap()
            field.typeText(query + "\n")
            XCTAssertTrue(element("guide-result-\(id)", app: app).waitForExistence(timeout: 5), query)
            XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'guide-result-'")).firstMatch.identifier, "guide-result-\(id)", query)
        }
        element("guide-result-history.statistics", app: app).tap()
        back(app)
        element("guide-search-reset", app: app).tap()
        field.tap()
        field.typeText("remind me to read\n")
        element("guide-result-goals.reminder", app: app).tap()
        assertEntry("Reminder", app: app)
        let detail = app.buttons.containing(.staticText, identifier: "More detail").firstMatch
        scrollTo(detail, app: app)
        detail.tap()
        // The card has finished opening when what follows it has stopped moving.
        Thread.sleep(forTimeInterval: 1.5)
        scrollTo(app.staticTexts["Related entries"], app: app)
        capture("guide-entry-more-detail")
        back(app)
        element("guide-search-reset", app: app).tap()
        field.tap()
        field.typeText("阅读时间\n")
        element("guide-result-history.recording", app: app).tap()
        assertEntry("Reading history", app: app)
        capture("guide-entry-history")
        scrollTo(element("guide-open-history", app: app), app: app)
        capture("guide-entry-history-2")
        back(app); back(app)
        openSettingsRow("openReadingHistory", app: app)
        element("guide-help-history", app: app).tap()
        assertEntry("Reading history", app: app)
        Thread.sleep(forTimeInterval: 1)
        capture("guide-help-history")
        closeHelp(app)
    }

    /// Searches whose first result was a neighbouring entry before the last word changes.
    @MainActor func testChineseSearchesForBackgroundListeningAndDeletingANote() {
        let app = launch()
        app.selectTab("Settings")
        openGuide(app)
        let field = app.textFields["guide-search"]
        for (query, id, name) in [("后台", "listen.background", "background"), ("怎么删掉书里的笔记", "notes.written", "delete-note")] {
            let reset = element("guide-search-reset", app: app)
            if reset.exists { reset.tap() }
            field.tap()
            field.typeText(query + "\n")
            XCTAssertTrue(element("guide-result-\(id)", app: app).waitForExistence(timeout: 5), query)
            XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'guide-result-'")).firstMatch.identifier, "guide-result-\(id)", query)
            capture("guide-search-\(name)")
        }
    }

    // MARK: Every mapped control

    private struct Mapping: Decodable {
        var entryID: String, source: String, page: String, label: String, accessibilityID: String
        var substitutions: [String: String]?
        var shown: String { (substitutions ?? [:]).reduce(label) { $0.replacingOccurrences(of: "{\($1.key)}", with: $1.value) } }
    }

    @MainActor private func openReminder(_ app: XCUIApplication) {
        openSettingsRow("openReadingGoals", app: app)
        let reminder = app.buttons["goalReminderRow"]
        scrollTo(reminder, app: app)
        reminder.tap()
        XCTAssertTrue(app.switches["goalReminderToggle"].waitForExistence(timeout: 5))
    }

    @MainActor private func turnOnReminder(_ app: XCUIApplication) {
        openReminder(app)
        app.switches["goalReminderToggle"].coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
    }

    /// docs/feature-guide/controls.json, read by the tests as the gate reads it: each control is on its
    /// page, under its identifier, with its label.
    @MainActor func testEveryMappedControlIsOnItsPage() throws {
        struct Map: Decodable { var controls: [Mapping] }
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "controls", withExtension: "json"))
        let all = try JSONDecoder().decode(Map.self, from: Data(contentsOf: url)).controls
        var left = all, seen: [String] = []
        @MainActor func check(_ page: String, _ app: XCUIApplication, only ids: [String]? = nil, named label: String? = nil) {
            let wanted = { (control: Mapping) in
                control.page == page && ids?.contains(control.accessibilityID) != false && (label == nil || control.shown == label)
            }
            let here = left.filter(wanted)
            XCTAssertFalse(here.isEmpty, "Nothing mapped on \(page)")
            for control in here {
                // The Library's Reading places tile and the Settings row share an identifier.
                let owner = app.descendants(matching: .any).matching(identifier: control.accessibilityID)
                // The journey player is a whole screen: its name is the title on it, not its own label.
                let found = page == "BookJourneyPlayerView" ? owner.firstMatch.staticTexts[control.shown]
                    : owner.matching(NSPredicate(format: "label CONTAINS %@", control.shown)).firstMatch
                if !found.waitForExistence(timeout: 2) || ["SettingsView", "DailyQuoteSettingsSection"].contains(page) { bring(found, app: app) }
                XCTAssertTrue(found.exists, "\(page): \(control.accessibilityID) named \(control.shown)")
                seen.append("\(control.entryID): \(page) / \(control.shown) (\(control.accessibilityID)) at \(found.frame)")
            }
            left.removeAll(where: wanted)
        }

        // A synced library, so the iCloud page has Sync Now and Stop Syncing.
        var app = launch(["LEAF_UI_SYNC_FIXTURE": "1", "LEAF_UI_EMPTY_LIBRARY": "1"])
        XCTAssertTrue(app.buttons["featuredBook"].waitForExistence(timeout: 20), "The synced book has arrived")
        check("LibraryView", app)
        app.selectTab("Settings")
        check("SettingsView", app); check("DailyQuoteSettingsSection", app)
        app.selectTab("Library")
        app.buttons["dailyQuote"].tap()
        check("DailyQuoteDetails", app); check("DailyQuoteChoiceMenu", app)
        app.buttons["closeDailyQuote"].tap()
        openSettingsRow("openICloudSync", app: app)
        check("FeatureGuideHelpButton", app)
        check("ICloudSyncView", app, only: ["syncNow", "syncStop"])
        back(app)
        openSettingsRow("openReadingPlaces", app: app)
        check("ReadingPlacesSettingsView", app); check("ReadingPlacesPrivacySettings", app)
        back(app)
        openSettingsRow("openReadingHistory", app: app)
        check("ReadingHistorySettingsPage", app)
        back(app)
        openSettingsRow("openAISettings", app: app)
        check("AISettingsView", app); check("AgentTroubleshootingSection", app)
        back(app)
        openReminder(app)
        check("GoalReminderView", app, only: ["goalReminderToggle"])
        app.terminate()

        // Two reminder buttons appear only when notifications are declined or a day could not be scheduled.
        for (mode, button) in [("fake-denied", "goalReminderSettings"), ("fake-failure", "goalReminderRetry")] {
            app = launch(["LEAF_UI_GOAL_REMINDER": mode, "LEAF_UI_GOAL_FIXTURE": "feb", "LEAF_UI_GOAL_CLOCK": "2027-02-11"])
            turnOnReminder(app)
            if mode == "fake-failure" {
                back(app)
                app.buttons["goalSave"].tap()
                openReminder(app)
            }
            XCTAssertTrue(app.buttons[button].waitForExistence(timeout: 8), button)
            check("GoalReminderView", app, only: [button])
            app.terminate()
        }

        // One button plays a book's journey under three names: at first, with a chapter chosen, and once played.
        app = launch(["LEAF_UI_JOURNEY_FIXTURE": "1"])
        XCTAssertTrue(app.buttons["featuredBook"].waitForExistence(timeout: 15))
        pressVisibleCentre(of: app.buttons["featuredBook"], in: app, duration: 1.2)
        let whereIRead = app.buttons["mappin.and.ellipse"]
        XCTAssertTrue(whereIRead.waitForExistence(timeout: 5)); whereIRead.tap()
        XCTAssertTrue(app.buttons["playJourney"].waitForExistence(timeout: 10))
        check("BookJourneyActions", app, named: "Play journey")
        let chapter = app.buttons["timelineCell-9"]
        XCTAssertTrue(chapter.waitForExistence(timeout: 5))
        bring(chapter, app: app)
        tapVisibleCentre(of: chapter, in: app)
        check("BookJourneyActions", app, named: "Play whole journey")
        bring(app.buttons["playJourney"], app: app)
        tapVisibleCentre(of: app.buttons["playJourney"], in: app)
        check("BookJourneyPlayerView", app)
        app.buttons["journeyClose"].tap()
        check("BookJourneyActions", app, named: "Replay journey")
        app.terminate()

        // No folder chosen yet, and the sample books.
        app = launch()
        openSettingsRow("openICloudSync", app: app)
        check("ICloudSyncView", app)
        app.selectTab("Library")
        openBook("The Art of Noticing", app: app)
        showControls(app)
        app.buttons["Listen"].tap()
        check("ReaderAudioSettings", app)
        XCTAssertEqual(left.map { "\($0.page) / \($0.shown)" }, [], "Every mapped control was visited")
        let note = XCTAttachment(string: seen.joined(separator: "\n"))
        note.name = "Mapped controls"; note.lifetime = .keepAlways; add(note)
    }

    // MARK: No reading activity

    @MainActor func testGuideAddsNoActivityAfterPages() { verifyNoActivity(flow: "Pages") }
    @MainActor func testGuideAddsNoActivityAfterScroll() { verifyNoActivity(flow: "Scroll") }
    @MainActor func testGuideAddsNoActivityAfterPDF() { verifyNoActivity(flow: "PDF") }

    /// Reads a little with history and places on, opens help inside the reader, closes the book, then
    /// uses the guide: turns, recorded seconds, visits and location requests stay as they were.
    @MainActor private func verifyNoActivity(flow: String) {
        let app = launch(["LEAF_UI_PLACES_FIXTURE": "1", "LEAF_UI_PLACES_PROBE": "1", "LEAF_UI_PLACES_SCHEDULE": "3,600",
                          "LEAF_UI_HISTORY_ON": "1", "LEAF_UI_HISTORY_PROBE": "1"],
                         arguments: ["-reader.scrolling", flow == "Scroll" ? "YES" : "NO"], at: ReadingPlacesUITests.home)
        openSettingsRow("openReadingPlaces", app: app)
        app.switches["placesEnabled"].coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        let allow = springboard.buttons["Allow While Using App"]
        XCTAssertTrue(allow.waitForExistence(timeout: 15))
        allow.tap()
        wait("recording places") { self.lines("placesProbe", app).contains("recording true") }
        let seeded = visits(app).count
        back(app)

        app.selectTab("Library")
        let title = flow == "PDF" ? "Garden Notes" : "Night Ferry"
        let card = app.descendants(matching: .any)["shelfCard-\(title)"].firstMatch, featured = app.buttons["featuredBook"]
        XCTAssertTrue(featured.waitForExistence(timeout: 15))
        if featured.label.contains(title) { featured.tap() } else { tapVisibleCentre(of: card, in: app) }
        waitForBook(app)
        for count in 1...2 {
            turnPage(app)
            wait("turn \(count) is confirmed") { self.confirmations(app) == count }
        }
        wait("the place is recorded") { self.visits(app).count > seeded && self.number("located", in: self.lines("placesProbe", app)) == 2 }

        // Help over an open book: the page underneath is covered, and stays so.
        let beforeHelp = lines("historyProbe", app)
        showControls(app)
        hideControls(app)
        app.buttons["openReaderChat"].tap()
        XCTAssertTrue(app.otherElements["readerChatPanel"].waitForExistence(timeout: 8))
        openAISettingsFromChatOptions(app)
        let help = element("guide-help-ai", app: app)
        XCTAssertTrue(help.waitForExistence(timeout: 6))
        XCTAssertTrue(app.frame.contains(help.frame))
        capture("\(flow) - AI settings in the reader")
        help.tap()
        assertEntry("AI settings and their defaults", app: app)
        Thread.sleep(forTimeInterval: 6)
        capture("\(flow) - help in the reader")
        closeHelp(app)
        XCTAssertTrue(app.navigationBars["AI settings"].exists)
        app.buttons["readerPanelDone"].tap()
        XCTAssertTrue(app.navigationBars["AI settings"].waitForNonExistence(timeout: 6))
        XCTAssertTrue(app.otherElements["readerChatPanel"].exists, "Ask Leaf stays open")
        for name in ["confirmations", "ignored", "jumps"] {
            XCTAssertEqual(number(name, in: lines("historyProbe", app)), number(name, in: beforeHelp), name)
        }
        app.buttons["closeReaderChat"].tap()
        XCTAssertTrue(app.buttons["openReaderChat"].waitForExistence(timeout: 8))
        showControls(app)
        app.buttons["closeBook"].tap()
        XCTAssertTrue(featured.waitForExistence(timeout: 10))
        wait("the sitting is filed") { self.lines("historyProbe", app).contains("open -") }
        Thread.sleep(forTimeInterval: 3)

        openSettingsRow("openReadingPlaces", app: app)
        let history = lines("historyProbe", app), places = lines("placesProbe", app)
        XCTAssertGreaterThan(history.filter { $0.hasPrefix("read|") }.count, 0, "\(history)")
        back(app)
        for _ in 0..<3 { app.swipeDown(velocity: .fast) }
        openGuide(app)
        let field = app.textFields["guide-search"]
        field.tap()
        field.typeText("reading\n")
        app.swipeUp(velocity: .slow); app.swipeUp(velocity: .slow)
        Thread.sleep(forTimeInterval: 8)
        app.swipeDown(velocity: .fast); app.swipeDown(velocity: .fast)
        element("guide-search-reset", app: app).tap()
        field.tap()
        field.typeText("where i read\n")
        element("guide-result-places.setup", app: app).tap()
        assertEntry("Where I read", app: app)
        open("places", app: app)
        XCTAssertTrue(app.switches["placesEnabled"].waitForExistence(timeout: 6))
        element("guide-help-places", app: app).tap()
        assertEntry("Where I read", app: app)
        Thread.sleep(forTimeInterval: 6)
        closeHelp(app)
        XCTAssertEqual(lines("placesProbe", app), places, "The guide adds no visit and no location request")
        XCTAssertEqual(lines("historyProbe", app), history, "The guide adds no turn and no time")
        let note = XCTAttachment(string: (history + places).joined(separator: "\n"))
        note.name = "\(flow) activity, before and after the guide"; note.lifetime = .keepAlways; add(note)
    }

    /// Real speech with the app's own accounting: help in the reader neither adds reading nor stops the
    /// listening, and listening counts at the same rate with help as without it.
    @MainActor func testHelpWhileListeningCountsOnlyListening() {
        let app = launch(["LEAF_UI_APPLE_SPEECH": "1", "LEAF_UI_HISTORY_ON": "1", "LEAF_UI_HISTORY_PROBE": "1"],
                         arguments: ["-reader.scrolling", "NO", "-audio.speed.times", "1", "-audio.followsText", "YES"])
        openBook("The Art of Noticing", app: app)
        showControls(app)
        app.buttons["Listen"].tap()
        XCTAssertTrue(app.buttons["listenFromPage"].waitForExistence(timeout: 8))
        app.buttons["listenFromPage"].tap()
        wait("listening is under way", timeout: 30) { self.listened(app) > 1 }
        app.buttons["openReaderChat"].tap()
        XCTAssertTrue(app.otherElements["readerChatPanel"].waitForExistence(timeout: 8))
        openAISettingsFromChatOptions(app)
        XCTAssertTrue(element("guide-help-ai", app: app).waitForExistence(timeout: 6))
        @MainActor func rate(_ name: String) -> Double {
            let start = Date(), before = listened(app)
            Thread.sleep(forTimeInterval: 12)
            let gained = listened(app) - before, wall = Date().timeIntervalSince(start)
            let note = XCTAttachment(string: "\(name): \(gained) s listened in \(wall) s\n\(lines("historyProbe", app))")
            note.name = "Listening " + name; note.lifetime = .keepAlways; add(note)
            return gained / wall
        }
        let without = rate("without help")
        element("guide-help-ai", app: app).tap()
        assertEntry("AI settings and their defaults", app: app)
        let with = rate("with help")
        XCTAssertGreaterThan(without, 0.8)
        XCTAssertEqual(with, without, accuracy: 0.15)
        closeHelp(app)
        XCTAssertEqual(confirmations(app), 0, "No reading while listening")
        XCTAssertFalse(lines("historyProbe", app).contains { $0.hasPrefix("read|") && !$0.hasPrefix("read|0.0|0|") })
        app.buttons["readerPanelDone"].tap()
        app.buttons["closeReaderChat"].tap()
        XCTAssertTrue(app.buttons["audioPlayPause"].waitForExistence(timeout: 8))
        app.buttons["audioPlayPause"].tap()
        wait("the listened stretch is filed") { !self.lines("historyProbe", app).contains { $0.hasPrefix("open listened|") } }
        let stopped = listened(app)
        showControls(app)
        app.buttons["closeBook"].tap()
        openGuide(app)
        Thread.sleep(forTimeInterval: 6)
        XCTAssertEqual(listened(app), stopped, accuracy: 0.1, "Nothing accrues in the guide after the book closes")
    }

    // MARK: Helpers

    private var springboard: XCUIApplication { XCUIApplication(bundleIdentifier: "com.apple.springboard") }

    @MainActor private func launch(_ environment: [String: String] = [:], arguments: [String] = [], at place: CLLocation? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"] + arguments
        app.launchEnvironment = ["LEAF_UI_TEST_ID": UUID().uuidString, "LEAF_UI_CHAT_MOCK": "1", "LEAF_UI_ZLIB_MOCK": "1"]
            .merging(environment) { $1 }
        if let place {
            app.resetAuthorizationStatus(for: .location)
            XCUIDevice.shared.location = XCUILocation(location: place)
            addTeardownBlock { @MainActor in app.terminate(); app.resetAuthorizationStatus(for: .location) }
        }
        app.launch()
        return app
    }

    @MainActor private func element(_ id: String, app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }
    @MainActor private func text(containing words: String, app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
    }
    /// An empty chat has an AI settings button of its own, which can lie below the panel's edge.
    @MainActor private func openAISettingsFromChatOptions(_ app: XCUIApplication) {
        app.buttons["chatOptions"].tap()
        XCTAssertTrue(app.buttons["configureChatButton"].waitForExistence(timeout: 5))
        let matches = app.buttons.matching(NSPredicate(format: "label == 'AI settings'")).allElementsBoundByIndex
        let item = matches.first { abs($0.frame.minX - app.buttons["configureChatButton"].frame.minX) < 2 }
        XCTAssertNotNil(item, "The menu's own AI settings: \(matches.map(\.frame))")
        item?.tap()
    }

    @MainActor private func back(_ app: XCUIApplication) { app.navigationBars.buttons.firstMatch.tap() }

    @MainActor private func openSettingsRow(_ id: String, app: XCUIApplication) {
        app.selectTab("Settings")
        // The Library's Reading places tile shares the Where I read row's identifier.
        let rows = app.buttons.matching(identifier: id)
        let row = (id == "openReadingPlaces" ? rows.matching(NSPredicate(format: "label BEGINSWITH 'Where I read'")) : rows).firstMatch
        bring(row, app: app)
        // Its start: the reminder probe covers the middle of Settings near the tab bar.
        let shown = visibleFrame(of: row, in: app)
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: shown.minX + 48 - app.frame.minX, dy: shown.midY - app.frame.minY)).tap()
    }
    /// Brings a Form row on screen from anywhere in the Form: first on from here, then from its top.
    /// A Form drops the rows it has scrolled away from, at times between two questions about one row,
    /// so every look is one snapshot.
    @MainActor private func bring(_ row: XCUIElement, app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let top = app.frame.height * 0.14, bottom = app.frame.height * 0.86
        for pass in 0..<2 {
            if pass == 1 { for _ in 0..<12 { app.swipeDown(velocity: .fast) } }
            var last: CGRect?, still = 0
            for _ in 0..<45 {
                let frame = row.exists ? (try? row.snapshot())?.frame : nil
                if let frame, frame.height > 0 {
                    let shown = frame.intersection(CGRect(x: 0, y: top, width: app.frame.width, height: bottom - top)).height
                    if shown >= min(frame.height, 44) - 1 { return }
                    still = frame == last ? still + 1 : 0
                    if still == 3 { break }
                }
                last = frame
                let up = (frame?.midY ?? .infinity) > (top + bottom) / 2
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: up ? 0.66 : 0.4))
                    .press(forDuration: 0, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: up ? 0.4 : 0.66)),
                           withVelocity: .default, thenHoldForDuration: 0)
            }
        }
        XCTAssertTrue(visibleFrame(of: row, in: app).height >= 20, "\(row) did not come on screen", file: file, line: line)
    }
    @MainActor private func openGuide(_ app: XCUIApplication) {
        app.selectTab("Settings")
        let row = app.buttons["openLeafGuide"]
        bring(row, app: app)
        tapVisibleCentre(of: row, in: app)
        XCTAssertTrue(app.textFields["guide-search"].waitForExistence(timeout: 8))
    }
    @MainActor private func openEntry(_ door: Door, app: XCUIApplication) {
        openEntry(area: door.area, entry: door.entry, title: door.title, app: app)
    }
    /// From the guide's home, by its area.
    @MainActor private func openEntry(area: String, entry: String, title: String, app: XCUIApplication) {
        let areaRow = element("guide-area-\(area)", app: app)
        XCTAssertTrue(areaRow.waitForExistence(timeout: 6))
        scrollTo(areaRow, app: app)
        areaRow.tap()
        let row = element("guide-entry-\(entry)", app: app)
        XCTAssertTrue(row.waitForExistence(timeout: 6), entry)
        scrollTo(row, app: app)
        row.tap()
        assertEntry(title, app: app)
    }
    @MainActor private func open(_ token: String, app: XCUIApplication) {
        let button = element("guide-open-\(token)", app: app)
        scrollTo(button, app: app)
        XCTAssertTrue(button.label.hasPrefix("Open "), button.label)
        button.tap()
    }
    /// From the guide's home to the page and back to the guide's home.
    @MainActor private func checkPush(_ door: Door, app: XCUIApplication) {
        openEntry(door, app: app)
        open(door.token, app: app)
        XCTAssertTrue(app.navigationBars[door.page].waitForExistence(timeout: 6), door.page)
        let marker = element(door.marker, app: app)
        XCTAssertTrue(marker.waitForExistence(timeout: 6), door.marker)
        capture("Opened - \(door.page)")
        switch door.token {
        case "places", "history": XCTAssertEqual(marker.value as? String, "0", "\(door.page) stays off")
        case "websiteLog": XCTAssertEqual(marker.label, "Test the connection", "No test starts by itself")
        default: break
        }
        XCTAssertFalse(springboard.alerts.firstMatch.exists, "\(door.page) asks for nothing")
        // NYT Books has a Done of its own; it goes the same way as Back.
        if door.token == "nyt" { app.navigationBars[door.page].buttons["Done"].tap() } else { back(app) }
        assertEntry(door.title, app: app)
        back(app); back(app)
        XCTAssertTrue(app.textFields["guide-search"].waitForExistence(timeout: 6))
    }
    @MainActor private func assertEntry(_ title: String, app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let heading = app.descendants(matching: .any).matching(identifier: "guide-entry-title").matching(NSPredicate(format: "label == %@", title)).firstMatch
        XCTAssertTrue(heading.waitForExistence(timeout: 6), title, file: file, line: line)
    }
    @MainActor private func helpBar(_ app: XCUIApplication) -> XCUIElement { app.navigationBars["Leaf guide"] }
    @MainActor private func closeHelp(_ app: XCUIApplication) {
        let done = app.buttons.matching(NSPredicate(format: "label == 'Done' AND identifier != 'readerPanelDone'")).firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        done.tap()
        XCTAssertTrue(element("guide-entry-title", app: app).waitForNonExistence(timeout: 6))
        Thread.sleep(forTimeInterval: 0.5)
    }
    /// Short drags: on iOS 27 a fast swipe can pass a row, and a row under a bar reports itself hittable.
    @MainActor private func scrollTo(_ target: XCUIElement, app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        func shown() -> Bool {
            guard target.exists, target.frame.height > 0 else { return false }
            return visibleFrame(of: target, in: app).height >= min(target.frame.height, 44) - 1
        }
        for _ in 0..<24 where !shown() {
            // The guide's home keeps its place, so a row can be above what shows as well as below.
            let up = !target.exists || target.frame.midY > app.frame.midY
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? 0.8 : 0.5))
                .press(forDuration: 0, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? 0.55 : 0.75)), withVelocity: .default, thenHoldForDuration: 0)
        }
        XCTAssertTrue(shown(), "\(target) did not come on screen", file: file, line: line)
        Thread.sleep(forTimeInterval: 0.5)
    }

    @MainActor private func openBook(_ title: String, app: XCUIApplication) {
        app.selectTab("Library")
        tapVisibleLibraryCard(app.buttons["book-\(title)"], app: app)
        waitForBook(app)
    }
    @MainActor private func surface(_ app: XCUIApplication) -> XCUIElement {
        let web = app.webViews["bookWebView"]
        return web.exists ? web : app.descendants(matching: .any)["bookPDFView"].firstMatch
    }
    @MainActor private func waitForBook(_ app: XCUIApplication) {
        XCTAssertTrue(app.buttons["openReaderChat"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["Opening your book…"].waitForNonExistence(timeout: 60))
        XCTAssertTrue(surface(app).waitForExistence(timeout: 20))
        if surface(app).elementType == .webView { XCTAssertTrue(surface(app).staticTexts.firstMatch.waitForExistence(timeout: 10)) }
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
    @MainActor private func turnPage(_ app: XCUIApplication) {
        showControls(app)
        app.buttons["nextPage"].tap()
    }

    // The probes: LEAF_UI_HISTORY_PROBE and LEAF_UI_PLACES_PROBE.

    @MainActor private func lines(_ probe: String, _ app: XCUIApplication) -> [String] {
        let element = element(probe, app: app)
        guard element.waitForExistence(timeout: 10), let value = element.value as? String else { return [] }
        return value.split(separator: "\n").map(String.init)
    }
    private func number(_ name: String, in lines: [String]) -> Int {
        lines.first { $0.hasPrefix(name + " ") }.flatMap { Int($0.dropFirst(name.count + 1)) } ?? -1
    }
    @MainActor private func confirmations(_ app: XCUIApplication) -> Int { number("confirmations", in: lines("historyProbe", app)) }
    @MainActor private func visits(_ app: XCUIApplication) -> [String] { lines("placesProbe", app).filter { $0.contains("|") } }
    @MainActor private func listened(_ app: XCUIApplication) -> Double {
        lines("historyProbe", app).map { $0.hasPrefix("open ") ? String($0.dropFirst(5)) : $0 }.filter { $0.hasPrefix("listened|") }
            .reduce(0) { $0 + (Double($1.components(separatedBy: "|")[1]) ?? 0) }
    }
    @MainActor private func wait(_ what: String, timeout: TimeInterval = 25, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { Thread.sleep(forTimeInterval: 0.4) }
        XCTAssertTrue(condition(), what, file: file, line: line)
    }
}
