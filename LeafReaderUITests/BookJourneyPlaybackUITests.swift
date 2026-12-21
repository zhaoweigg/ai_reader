import XCTest

/// Book journey, part 2: Play journey on a book's Where I read page and the player, on the
/// made-up books of `LEAF_UI_JOURNEY_FIXTURE`. These are the write-up's "Checks before
/// shipping" rows for playback. `LEAF_UI_JOURNEY_PROBE` reports the player's position, timer,
/// map and fitted area as an invisible element.
final class BookJourneyPlaybackUITests: XCTestCase {
    @MainActor private func launch(theme: String? = nil, chinese: Bool = false, largestText: Bool = false,
                                   environment: [String: String] = [:]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        if let theme { app.launchArguments += ["-reader.theme", theme] }
        app.launchArguments += chinese ? ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"] : ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if largestText { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launchEnvironment["LEAF_UI_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["LEAF_UI_ZLIB_MOCK"] = "1"
        app.launchEnvironment["LEAF_UI_CHAT_MOCK"] = "1"
        app.launchEnvironment["LEAF_UI_SCENE_GEOMETRY_FIXTURE"] = "1"
        app.launchEnvironment["LEAF_UI_JOURNEY_FIXTURE"] = "1"
        app.launchEnvironment["LEAF_UI_JOURNEY_PROBE"] = "1"
        for (key, value) in environment { app.launchEnvironment[key] = value }
        app.launch()
        setReaderOrientation(.portrait, app: app)
        registerSceneGeometryCleanup(app: app)
        XCTAssertTrue(app.buttons["featuredBook"].waitForExistence(timeout: 15))
        return app
    }

    /// The shelf card's long-press menu → Where I read, swiping the shelf until the card shows whole.
    @MainActor private func openWhereIRead(_ title: String, featured: Bool, _ app: XCUIApplication) {
        let card = featured ? app.buttons["featuredBook"] : app.buttons["continueReading-\(title)"]
        XCTAssertTrue(card.waitForExistence(timeout: 5), title)
        let shelf = app.scrollViews["continueReadingShelf"]
        for _ in 0..<4 where visibleFrame(of: shelf, in: app).height < 100 && shelf.frame.midY > app.frame.midY {
            app.scrollViews.firstMatch.swipeUp()
        }
        // Towards the card: it may be either side of where the shelf was left.
        for _ in 0..<8 where visibleFrame(of: card, in: app).width < card.frame.width - 1 {
            let left = card.frame.midX < shelf.frame.midX
            let from = shelf.coordinate(withNormalizedOffset: CGVector(dx: left ? 0.15 : 0.85, dy: 0.3))
            from.press(forDuration: 0, thenDragTo: shelf.coordinate(withNormalizedOffset: CGVector(dx: left ? 0.85 : 0.15, dy: 0.3)))
        }
        pressVisibleCentre(of: card, in: app, duration: 1.2)
        let action = app.buttons["mappin.and.ellipse"]
        XCTAssertTrue(action.waitForExistence(timeout: 5), "\(title): the shelf menu offers Where I read")
        action.tap()
        XCTAssertTrue(app.descendants(matching: .any)["whereIRead"].firstMatch.waitForExistence(timeout: 10), title)
    }

    // MARK: Reading the player

    @MainActor private func probe(_ app: XCUIApplication) -> [String: String] {
        let element = app.descendants(matching: .any)["journeyProbe"].firstMatch
        guard element.exists, let value = element.value as? String else { return [:] }
        return Dictionary(value.split(separator: ";").compactMap { item -> (String, String)? in
            let pair = item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            return pair.count == 2 ? (pair[0], pair[1]) : nil
        }, uniquingKeysWith: { $1 })
    }
    /// Waits until the probe reports `key` = `value`.
    @MainActor @discardableResult
    private func waitFor(_ key: String, _ value: String, _ app: XCUIApplication, timeout: TimeInterval = 10,
                         file: StaticString = #filePath, line: UInt = #line) -> [String: String] {
        let end = Date().addingTimeInterval(timeout)
        var last: [String: String] = [:]
        while Date() < end {
            last = probe(app)
            if last[key] == value { return last }
            usleep(100_000)
        }
        XCTFail("\(key) never became \(value): \(last)", file: file, line: line)
        return last
    }
    @MainActor private func caption(_ app: XCUIApplication) -> String {
        app.descendants(matching: .any)["journeyCaption"].firstMatch.label
    }
    @MainActor private func play(_ app: XCUIApplication, label: String) {
        let button = app.buttons["playJourney"]
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        XCTAssertEqual(button.label, label)
        tapVisibleCentre(of: button, in: app)
        XCTAssertTrue(app.descendants(matching: .any)["bookJourney"].firstMatch.waitForExistence(timeout: 5))
    }
    /// Scrolls the Where I read page with zero-hold drags that start below the map, until
    /// `element` shows whole. `down` moves the page's content up (towards the timeline).
    @MainActor private func reveal(_ element: XCUIElement, down: Bool, _ app: XCUIApplication) {
        let window = app.windows.firstMatch
        for _ in 0..<8 {
            let frame = visibleFrame(of: element, in: app)
            if element.exists, frame.height >= element.frame.height - 1, frame.height > 0 { return }
            let from = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: down ? 0.88 : 0.72))
            from.press(forDuration: 0, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: down ? 0.5 : 0.98)))
        }
    }
    @MainActor private func header(_ app: XCUIApplication) -> String {
        app.descendants(matching: .any)["whereIReadHeader"].firstMatch.label
    }

    // MARK: Night Ferry

    /// Replay Night Ferry twice: five visits in 15 s, the two Kyoto areas on one pin, visit 3
    /// with no pin lit, the same fitted area in every frame, Done at the end, Replay journey
    /// after. With a chapter selected the action reads Play whole journey and × leaves the
    /// selection as it was. The page, the position and Finished are unchanged.
    @MainActor func testNightFerryReplaysTwiceAndLeavesThePageAsItWas() {
        continueAfterFailure = false
        let app = launch()
        openWhereIRead("Night Ferry", featured: true, app)
        let pageHeader = header(app)
        XCTAssertTrue(pageHeader.contains("2 places · 5 visits"), pageHeader)
        capture("01 Where I read with Play journey")

        // A filter on: the whole journey still plays, and × keeps the selection. The row opens
        // on the current chapter, Ch. 9, which a visit touched.
        let chapter9 = app.buttons["timelineCell-9"]
        XCTAssertTrue(chapter9.waitForExistence(timeout: 5))
        reveal(chapter9, down: true, app)
        tapVisibleCentre(of: chapter9, in: app)
        XCTAssertTrue(app.buttons["whereIReadShowAll"].waitForExistence(timeout: 5))
        reveal(app.buttons["playJourney"], down: false, app)
        play(app, label: "Play whole journey")
        XCTAssertEqual(waitFor("steps", "5", app)["frames"], "5")
        app.buttons["journeyClose"].tap()
        XCTAssertTrue(app.buttons["whereIReadShowAll"].waitForExistence(timeout: 5), "× restores the selection")
        XCTAssertTrue(chapter9.isSelected)
        reveal(app.buttons["whereIReadShowAll"], down: true, app)
        app.buttons["whereIReadShowAll"].tap()
        reveal(app.buttons["playJourney"], down: false, app)

        for round in 1...2 {
            play(app, label: "Replay journey")
            let started = Date()
            var cameras: [String] = []
            var lit: [String] = []
            for frame in 0..<5 {
                let state = waitFor("position", "frame:\(frame)", app, timeout: 6)
                lit.append(state["lit"] ?? "?")
                if state["map"] != "unavailable", frame != 2 { cameras.append(state["camera"] ?? "?") }
                let words = caption(app)
                switch frame {
                case 0: XCTAssertTrue(words.hasPrefix("Visit 1 of 5. November 10. Read. Tokyo, Japan. Chapter 2 – Chapter 3, 10 to 24 percent"), words)
                case 1: XCTAssertTrue(words.contains("Café by the river, Kyoto, Japan. Chapter 4, 31 to 35 percent"), words)
                case 2: XCTAssertEqual(words, "Visit 3 of 5. November 15. Listened. No place recorded. Chapter 4, 36 to 44 percent.")
                    XCTAssertEqual(state["stage"], "unplaced-listened", "Headphones instead of the map")
                    XCTAssertTrue(app.descendants(matching: .any)["journeyTile-4"].label.contains("2 visits"))
                case 3: XCTAssertTrue(words.contains("Hotel, Kyoto, Japan. Chapter 5"), words)
                // The totals come with the last visit (part 4).
                default: XCTAssertTrue(words.hasSuffix("Chapter 9, 60 to 64 percent. Last recorded. 5 days, 5 visits, 2 places."), words)
                }
                if round == 1 { capture("Night Ferry frame \(frame + 1)") }
            }
            XCTAssertEqual(lit[1], lit[3], "The café and the hotel light the same Kyoto pin")
            XCTAssertEqual(lit[2], "", "No place recorded lights no pin")
            XCTAssertNotEqual(lit[0], lit[1])
            XCTAssertEqual(Set(cameras).count, 1, "The same overview in every mapped frame: \(cameras)")
            waitFor("end", "1", app, timeout: 6)
            let seconds = Date().timeIntervalSince(started)
            XCTAssertGreaterThan(seconds, 13); XCTAssertLessThan(seconds, 19, "Five visits in about 15 s")
            XCTAssertTrue(app.buttons["journeyDone"].exists, "Done at the end, no automatic close")
            XCTAssertTrue(app.descendants(matching: .any)["journeyTile-4"].label.contains("2 visits, mapped"))
            if round == 1 { capture("Night Ferry at the end") }
            app.buttons["journeyDone"].tap()
            XCTAssertTrue(app.buttons["playJourney"].waitForExistence(timeout: 5))
        }
        XCTAssertFalse(app.buttons["whereIReadShowAll"].exists, "All places are shown after Done")
        XCTAssertEqual(header(app), pageHeader, "The page, the position and Finished are unchanged")
        capture("06 Back on the page")
    }

    // MARK: Privacy and changes

    /// Hide the café, then the hotel, while playing: four visits and two pins, then three
    /// visits and Tokyo only. The listening stays unplaced; no stale pin is lit.
    @MainActor func testHidingTheCafeThenTheHotelDuringPlay() {
        continueAfterFailure = false
        let app = launch(environment: ["LEAF_UI_JOURNEY_DURING_PLAY": "2:hide:journey-kyoto-cafe,6:hide:journey-kyoto-hotel"])
        openWhereIRead("Night Ferry", featured: true, app)
        play(app, label: "Play journey")
        XCTAssertEqual(probe(app)["steps"], "5")
        let first = waitFor("steps", "4", app, timeout: 5)
        XCTAssertEqual(first["pins"]?.split(separator: "|").count, 2, "\(first)")
        let second = waitFor("steps", "3", app, timeout: 8)
        XCTAssertEqual(second["pins"], "Tokyo")
        let pinIDs = Set((second["pinIDs"] ?? "").split(separator: "|").map(String.init))
        let lit = Set((second["lit"] ?? "").split(separator: "|").map(String.init))
        XCTAssertTrue(lit.isSubset(of: pinIDs), "No stale pin lit: \(second)")
        waitFor("end", "1", app, timeout: 12)
        app.buttons["journeyDone"].tap()
        XCTAssertTrue(header(app).contains("1 place · 3 visits"), header(app))
    }

    /// Switching apps, the screen being shared, a rename and a delete while playing: the cover
    /// hides the pixels and the VoiceOver content and pauses; nothing private comes back until
    /// the reader reveals it, and the run is rebuilt from what is left.
    @MainActor func testCoverPausesAndChangesRebuildWhilePlaying() {
        continueAfterFailure = false
        let app = launch(environment: ["LEAF_UI_JOURNEY_DURING_PLAY": "1:rename:journey-tokyo:Shinjuku,2:delete:2,4:cover"])
        openWhereIRead("Night Ferry", featured: true, app)
        play(app, label: "Play journey")
        let renamed = waitFor("steps", "4", app, timeout: 5)
        XCTAssertTrue(renamed["pins"]?.contains("Shinjuku") == true, "\(renamed)")
        let cover = app.descendants(matching: .any)["readingPlacesPrivacyCover"].firstMatch
        XCTAssertTrue(cover.waitForExistence(timeout: 6))
        XCTAssertFalse(app.descendants(matching: .any)["journeyCaption"].exists, "No caption for VoiceOver under the cover")
        XCTAssertFalse(app.descendants(matching: .any)["journeyMap"].exists)
        capture("Covered while shared")
        // The page under the player has its own cover; both reveal the one session.
        app.buttons.matching(identifier: "revealReadingPlaces").firstMatch.tap()
        let after = waitFor("playing", "0", app, timeout: 5)
        XCTAssertEqual(after["steps"], "4")
        XCTAssertTrue(app.descendants(matching: .any)["journeyBadge"].label.contains("Paused"))

        // Another app in front: paused and covered, still paused on return.
        app.buttons["journeyPlayPause"].tap()
        waitFor("playing", "1", app)
        XCUIDevice.shared.press(.home)
        sleep(2)
        app.activate()
        XCTAssertTrue(app.descendants(matching: .any)["bookJourney"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertEqual(waitFor("playing", "0", app)["playing"], "0")
    }

    // MARK: Few places, no place, no map

    /// One named place, with the map unavailable and no location permission: no prompt, three
    /// visits in 9 s, the map panel with the place's name. The place-free Lantern Keeper makes
    /// no map at all.
    @MainActor func testOneNamedPlaceOfflineAndAPlaceFreeBook() {
        continueAfterFailure = false
        let app = launch(environment: ["LEAF_UI_JOURNEY_MAP_FAILS": "1"])
        openWhereIRead("窗边的树", featured: false, app)
        play(app, label: "Play journey")
        let started = Date()
        let panel = app.descendants(matching: .any)["journeyMapUnavailable"].firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 3))
        XCTAssertTrue(panel.label.contains("Map unavailable"), panel.label)
        XCTAssertTrue(panel.label.contains("家"), panel.label)
        XCTAssertTrue(caption(app).hasPrefix("Visit 1 of 3. December 3. Read. 家, 博塞尔"), caption(app))
        capture("09 Map unavailable, one named place")
        waitFor("end", "1", app, timeout: 12)
        let seconds = Date().timeIntervalSince(started)
        XCTAssertGreaterThan(seconds, 7); XCTAssertLessThan(seconds, 12.5, "Three visits in about 9 s")
        XCTAssertFalse(XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch.exists, "No location prompt")
        app.buttons["journeyDone"].tap()
        app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["featuredBook"].waitForExistence(timeout: 8))

        openWhereIRead("The Lantern Keeper", featured: false, app)
        play(app, label: "Play journey")
        let state = waitFor("map", "none", app)
        XCTAssertEqual(state["maps"], "0", "A place-free book makes no map")
        XCTAssertFalse(app.descendants(matching: .any)["journeyMap"].exists)
        XCTAssertEqual(state["stage"], "unplaced-read", "A book instead of the map")
        capture("A place-free book")
        waitFor("end", "1", app, timeout: 12)
        XCTAssertEqual(probe(app)["maps"], "0")
    }

    // MARK: Long book, accessibility, languages

    /// A Hundred Mornings in Night: 1/17/17/16/16/16/16/1 in at most 24 s, a group shows three
    /// rows with "+ N more", pausing on it opens its first visit; then landscape.
    @MainActor func testAHundredVisitsPlayInTwentyFourSecondsAtNight() {
        continueAfterFailure = false
        let app = launch(theme: "night")
        openWhereIRead("A Hundred Mornings", featured: false, app)
        play(app, label: "Play journey")
        let started = Date()
        XCTAssertEqual(waitFor("frames", "8", app)["steps"], "100")
        waitFor("position", "frame:1", app, timeout: 5)
        let rows = app.descendants(matching: .any)["journeyGroupRows"].firstMatch
        XCTAssertTrue(rows.waitForExistence(timeout: 2))
        XCTAssertTrue(rows.label.contains("+ 15 more"), rows.label)
        XCTAssertTrue(caption(app).hasPrefix("Visits 2 to 18 of 100."), caption(app))
        capture("17 Long book, a group at night")
        waitFor("end", "1", app, timeout: 26)
        XCTAssertLessThanOrEqual(Date().timeIntervalSince(started), 27, "At most 24 s of frames")
        XCTAssertTrue(caption(app).contains("Finished here."), caption(app))
        XCTAssertTrue(caption(app).hasSuffix("100 visits, 2 places."), caption(app))

        // Pausing on a group opens its first visit.
        app.buttons["journeyPlayPause"].tap()
        waitFor("position", "frame:1", app, timeout: 6)
        app.buttons["journeyPlayPause"].tap()
        waitFor("position", "step:1", app, timeout: 3)
        XCTAssertTrue(caption(app).hasPrefix("Visit 2 of 100."), caption(app))
        app.buttons["journeyNext"].tap()
        XCTAssertTrue(caption(app).hasPrefix("Visit 3 of 100."), caption(app))

        setReaderOrientation(.landscapeLeft, app: app)
        sleep(1)
        XCTAssertTrue(app.descendants(matching: .any)["journeyCaption"].exists)
        XCTAssertTrue(app.buttons["journeyNext"].isHittable || visibleFrame(of: app.buttons["journeyNext"], in: app).width > 0)
        capture("Landscape, paused")
        setReaderOrientation(.portrait, app: app)
    }

    /// The largest text size plays one visit per tap: no timer, no automatic close, and every
    /// visit can be reached. The names wrap.
    @MainActor func testLargestTextStepsOneVisitPerTap() {
        continueAfterFailure = false
        let app = launch(largestText: true)
        openWhereIRead("A Hundred Mornings", featured: false, app)
        play(app, label: "Play journey")
        let state = waitFor("manual", "1", app)
        XCTAssertEqual(state["position"], "step:0")
        XCTAssertEqual(state["playing"], "0")
        XCTAssertTrue(caption(app).hasPrefix("Visit 1 of 100."), caption(app))
        sleep(4)
        XCTAssertEqual(probe(app)["position"], "step:0", "No auto-advance in manual mode")
        capture("Largest text, manual")
        for visit in 2...4 {
            app.buttons["journeyNext"].tap()
            XCTAssertTrue(caption(app).hasPrefix("Visit \(visit) of 100."), caption(app))
        }
        app.buttons["journeyPrevious"].tap()
        XCTAssertTrue(caption(app).hasPrefix("Visit 3 of 100."), caption(app))
        XCTAssertTrue(caption(app).contains("Chapter"), caption(app))
        XCTAssertTrue(caption(app).contains("percent"), caption(app))
        capture("Largest text, visit 3")

        // Below the map, the place, chapter range, percent and tiles scroll into view above the
        // fixed Previous / Next controls.
        let captionView = app.descendants(matching: .any)["journeyCaption"].firstMatch
        let tiles = app.descendants(matching: .any)["journeyTiles"].firstMatch
        let previous = app.buttons["journeyPrevious"]
        let top = app.descendants(matching: .any)["journeyClose"].firstMatch.frame.maxY
        func shown(_ element: XCUIElement) -> Bool {
            element.exists && element.frame.minY >= top - 1 && element.frame.maxY <= previous.frame.minY + 1
        }
        var captionTopSeen = captionView.frame.minY >= top - 1 && captionView.frame.minY < previous.frame.minY
        for _ in 0..<8 where !shown(tiles) {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55))
            start.press(forDuration: 0, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -160)))
            if captionView.frame.minY >= top - 1, captionView.frame.minY < previous.frame.minY { captionTopSeen = true }
        }
        XCTAssertTrue(captionTopSeen, "The place and chapter range scroll into view")
        XCTAssertTrue(shown(tiles), "The tiles scroll into view above the controls")
        XCTAssertTrue(previous.isHittable)
        capture("Largest text, scrolled to the tiles")
    }

    /// A Chinese book on an English phone keeps its chapter names in full; a Chinese phone shows
    /// the controls in Chinese (mock 07, Night) and reads the sentence in Chinese.
    @MainActor func testChineseBookOnEnglishPhoneThenChinesePhone() {
        continueAfterFailure = false
        var app = launch(environment: ["LEAF_UI_JOURNEY_MANUAL": "1"])
        openWhereIRead("河边的灯", featured: false, app)
        play(app, label: "Play journey")
        XCTAssertTrue(app.descendants(matching: .any)["journeyBadge"].label.contains("Manual"))
        XCTAssertTrue(caption(app).contains("晨雾 – 渡口") || caption(app).contains("晨雾"), caption(app))
        capture("18 Chinese book, English phone")
        app.buttons["journeyNext"].tap()
        XCTAssertTrue(caption(app).hasPrefix("Visit 2 of 2. December 11. Listened. No place recorded."), caption(app))
        app.terminate()

        app = launch(theme: "night", chinese: true)
        openWhereIRead("窗边的树", featured: false, app)
        play(app, label: "播放阅读旅程")
        XCTAssertTrue(app.staticTexts["阅读旅程"].waitForExistence(timeout: 3))
        waitFor("position", "frame:1", app, timeout: 6)
        XCTAssertTrue(caption(app).hasPrefix("第 2 条，共 3 条。12月6日。阅读。家，博塞尔"), caption(app))
        XCTAssertTrue(caption(app).contains("第3章，38%至49%"), caption(app))
        capture("07 One place at night, Chinese")
        app.buttons["journeyClose"].tap()
        XCTAssertEqual(app.buttons["playJourney"].label, "重播阅读旅程")
    }

    // MARK: Part 4: fancier playback

    /// Pin titles of the arcs drawn so far, as the probe reports them.
    @MainActor private func arcs(_ app: XCUIApplication) -> String { probe(app)["arcs"] ?? "?" }
    @MainActor private func tile(_ number: Int, _ app: XCUIApplication) -> String {
        app.descendants(matching: .any)["journeyTile-\(number)"].firstMatch.label
    }

    /// Night Ferry in Paper, then Night: the glide to Kyoto draws Tokyo → Kyoto, the listening
    /// resets the camera behind its panel, the hotel returns to Kyoto with no new arc, and the
    /// last visit draws Kyoto → Tokyo, pulls back to every pin and shows the totals. Chapter 4
    /// reads solid, then striped with 2×, then solid with 2×; chapters 6–8 never fill. A frame
    /// series of the run is kept for comparison with the reference clip.
    @MainActor func testNightFerryGlidesDrawsTwoArcsAndEndsOnTheTotals() {
        continueAfterFailure = false
        for theme in ["paper", "night"] {
            let app = launch(theme: theme)
            openWhereIRead("Night Ferry", featured: true, app)
            play(app, label: "Play journey")
            var states: [[String: String]] = []
            var series = 0
            let started = Date()
            // A frame series through the whole run, about every half second.
            while Date().timeIntervalSince(started) < 15.5 {
                let state = probe(app)
                let elapsed = String(format: "%05.2f", Date().timeIntervalSince(started))
                if theme == "paper" { capture("Series \(elapsed) s \(state["position"] ?? "?")"); series += 1 }
                if let position = state["position"], states.last?["position"] != position || state["effect"] == "0" {
                    states.append(state)
                }
                if state["end"] == "1" { break }
                usleep(theme == "paper" ? 250_000 : 400_000)
            }
            let end = waitFor("end", "1", app, timeout: 6)
            func settled(_ frame: Int) -> [String: String]? { states.last { $0["position"] == "frame:\(frame)" } }
            let kyoto = settled(1), listening = settled(2), hotel = settled(3)
            XCTAssertEqual(kyoto?["arcs"], "Tokyo>Kyoto", "\(kyoto ?? [:])")
            XCTAssertEqual(kyoto?["key"], "1", "The Reading order key shows from the first arc")
            if kyoto?["map"] == "ready" {
                XCTAssertEqual(kyoto?["view"], "glide:Tokyo>Kyoto", "\(kyoto ?? [:])")
            }
            XCTAssertEqual(listening?["view"], "overview", "The camera resets behind the listening panel")
            XCTAssertEqual(hotel?["arcs"], "Tokyo>Kyoto", "No new link back to Kyoto")
            XCTAssertEqual(hotel?["view"], "overview")
            XCTAssertEqual(end["arcs"], "Tokyo>Kyoto|Kyoto>Tokyo", "Exactly two arcs")
            XCTAssertEqual(end["view"], "overview", "The last visit pulls back to every pin")
            XCTAssertEqual(app.descendants(matching: .any)["journeyTotals"].firstMatch.label, "5 days · 5 visits · 2 places")
            if theme == "paper" { XCTAssertGreaterThan(series, 20, "A frame series of the run") }
            capture("\(theme) at the end, totals and two arcs")

            // Chapter 4, then 6–8, through the visits, stepping.
            app.buttons["journeyPlayPause"].tap()   // Replay
            waitFor("position", "frame:0", app)
            app.buttons["journeyPlayPause"].tap()   // Pause
            waitFor("position", "step:0", app)
            var chapter4: [String] = []
            for visit in 0..<5 {
                if visit > 0 { app.buttons["journeyNext"].tap() }
                waitFor("position", "step:\(visit)", app)
                chapter4.append(tile(4, app))
                for number in 6...8 {
                    let label = tile(number, app)
                    XCTAssertFalse(label.contains("visit"), "Chapter \(number) never fills: \(label)")
                }
            }
            XCTAssertTrue(chapter4[1].hasSuffix("1 visit, mapped"), chapter4[1])
            XCTAssertTrue(chapter4[2].hasSuffix("2 visits, read or listened, no place recorded"), chapter4[2])
            XCTAssertTrue(chapter4[3].hasSuffix("2 visits, mapped"), chapter4[3])
            capture("\(theme) stepped to the last visit")
            app.terminate()
        }
    }

    /// Hiding both Kyoto areas mid-glide: no Kyoto glow or arc survives, and the run goes on.
    @MainActor func testHidingKyotoMidGlideLeavesNoKyotoArcOrGlow() {
        continueAfterFailure = false
        let app = launch(environment: ["LEAF_UI_JOURNEY_DURING_PLAY": "3.3:hide:journey-kyoto-cafe,3.4:hide:journey-kyoto-hotel"])
        openWhereIRead("Night Ferry", featured: true, app)
        play(app, label: "Play journey")
        let after = waitFor("steps", "3", app, timeout: 8)
        XCTAssertEqual(after["pins"], "Tokyo")
        XCTAssertEqual(after["arcs"], "")
        XCTAssertNotEqual(after["glow"], "Kyoto")
        XCTAssertEqual(after["view"], "overview")
        let end = waitFor("end", "1", app, timeout: 12)
        XCTAssertEqual(end["arcs"], "", "No arc with one pin left")
        XCTAssertEqual(end["key"], "0")
        XCTAssertNotEqual(end["glow"], "Kyoto")
        capture("Kyoto hidden mid-glide")
    }

    /// Stepping back from visit 5 removes the Kyoto → Tokyo arc; Calm-style stepping changes the
    /// visit at once with no effect.
    @MainActor func testSteppingBackFromTheLastVisitRemovesTheReturnArc() {
        continueAfterFailure = false
        let app = launch()
        openWhereIRead("Night Ferry", featured: true, app)
        play(app, label: "Play journey")
        waitFor("position", "frame:4", app, timeout: 16)
        app.buttons["journeyPlayPause"].tap()
        let paused = waitFor("position", "step:4", app)
        XCTAssertEqual(paused["arcs"], "Tokyo>Kyoto|Kyoto>Tokyo")
        XCTAssertEqual(paused["effect"], "0", "Pause settles at once")
        app.buttons["journeyPrevious"].tap()
        let back = waitFor("position", "step:3", app)
        XCTAssertEqual(back["arcs"], "Tokyo>Kyoto", "The Kyoto → Tokyo arc is gone")
        XCTAssertEqual(back["effect"], "0")
        XCTAssertEqual(back["totals"], "", "The totals show on the last visit only")
        capture("Stepped back to visit 4")
    }

    /// Reduce Motion coming on halfway through the Kyoto glide: the effect stops at once, the
    /// visit shows settled at the overview with its arc, and nothing resumes by itself.
    @MainActor func testReduceMotionMidGlideSettlesAndWaits() {
        continueAfterFailure = false
        let app = launch(environment: ["LEAF_UI_JOURNEY_DURING_PLAY": "3.35:manual"])
        openWhereIRead("Night Ferry", featured: true, app)
        play(app, label: "Play journey")
        let calm = waitFor("manual", "1", app, timeout: 6)
        XCTAssertEqual(calm["position"], "step:1")
        XCTAssertEqual(calm["effect"], "0")
        XCTAssertEqual(calm["view"], "overview")
        XCTAssertEqual(calm["arcs"], "Tokyo>Kyoto", "The arcs so far stay drawn")
        sleep(4)
        let later = probe(app)
        XCTAssertEqual(later["position"], "step:1", "Nothing resumes by itself")
        XCTAssertEqual(later["playing"], "0")
        XCTAssertEqual(later["effect"], "0")
        capture("Calm after Reduce Motion, visit 2")
        app.buttons["journeyNext"].tap()
        app.buttons["journeyNext"].tap()
        let hotel = waitFor("position", "step:3", app)
        XCTAssertEqual(hotel["effect"], "0", "Next changes the visit instantly")
        XCTAssertEqual(hotel["view"], "overview")
    }

    /// A slow network: the map loads but never settles, so no glide starts and the camera stays at
    /// the overview the whole run; the arcs and the totals still come.
    @MainActor func testASlowMapNeverGlides() {
        continueAfterFailure = false
        let app = launch(environment: ["LEAF_UI_JOURNEY_MAP_SLOW": "1"])
        openWhereIRead("Night Ferry", featured: true, app)
        play(app, label: "Play journey")
        var views = Set<String>()
        let started = Date()
        while Date().timeIntervalSince(started) < 16 {
            let state = probe(app)
            views.insert(state["view"] ?? "?")
            if state["end"] == "1" { break }
            usleep(200_000)
        }
        let end = waitFor("end", "1", app, timeout: 4)
        XCTAssertEqual(views, ["overview"])
        XCTAssertEqual(end["glides"], "0")
        XCTAssertNotEqual(end["map"], "unavailable", "The map itself still shows")
        XCTAssertEqual(end["arcs"], "Tokyo>Kyoto|Kyoto>Tokyo")
        capture("Slow map at the end")
    }

    /// Calm playback in Chinese at night (mock calm-zh): the Reading order key and the totals in
    /// Chinese, in portrait and landscape; the largest text keeps Calm playback.
    @MainActor func testCalmPlaybackInChineseAndLandscape() {
        continueAfterFailure = false
        let app = launch(theme: "night", chinese: true, environment: ["LEAF_UI_JOURNEY_MANUAL": "1"])
        openWhereIRead("Night Ferry", featured: true, app)
        play(app, label: "播放阅读旅程")
        waitFor("manual", "1", app)
        for _ in 0..<3 { app.buttons["journeyNext"].tap() }
        let hotel = waitFor("position", "step:3", app)
        XCTAssertEqual(hotel["arcs"], "Tokyo>Kyoto")
        XCTAssertEqual(hotel["key"], "1")
        capture("Calm, Chinese, visit 4 at night")
        app.buttons["journeyNext"].tap()
        waitFor("position", "step:4", app)
        XCTAssertEqual(app.descendants(matching: .any)["journeyTotals"].firstMatch.label, "5 天 · 5 次 · 2 个地点")
        XCTAssertTrue(caption(app).hasSuffix("最后一条记录。5 天，5 次，2 个地点。"), caption(app))
        capture("Calm, Chinese, last visit")
        setReaderOrientation(.landscapeLeft, app: app)
        sleep(1)
        XCTAssertEqual(probe(app)["arcs"], "Tokyo>Kyoto|Kyoto>Tokyo")
        capture("Calm, Chinese, landscape")
        setReaderOrientation(.portrait, app: app)
    }
}
