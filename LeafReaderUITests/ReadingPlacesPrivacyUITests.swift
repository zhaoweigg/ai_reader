import XCTest

final class ReadingPlacesPrivacyUITests: XCTestCase {
    @MainActor func testSharingAndDeactivationHideTheMapUntilDeliberateReveal() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launchEnvironment["LEAF_UI_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["LEAF_UI_PLACES_PRIVACY_FIXTURE"] = "1"
        app.launchEnvironment["LEAF_UI_READING_MAP_LANGUAGE"] = "zh-Hans"
        app.launch()
        continueAfterFailure = false

        let pin = app.buttons["readingMapPin-河边咖啡馆"]
        let selection = app.staticTexts["fixturePrivateSelection"]
        let captureToggle = app.buttons["fixtureCapture"]
        let activeToggle = app.buttons["fixtureActivation"]
        let reveal = app.buttons["revealReadingPlaces"]
        XCTAssertTrue(pin.waitForExistence(timeout: 12))
        pin.tap()
        XCTAssertEqual(selection.label, "河边咖啡馆")

        captureToggle.tap()
        XCTAssertTrue(reveal.waitForExistence(timeout: 6))
        XCTAssertEqual(reveal.label, "显示阅读地点")
        XCTAssertFalse(pin.exists)
        XCTAssertFalse(selection.exists)
        capture("Chinese privacy cover obscures an open map")

        reveal.tap()
        XCTAssertTrue(pin.waitForExistence(timeout: 6))
        XCTAssertEqual(selection.label, "河边咖啡馆")
        capture("Deliberate reveal preserves the selected place")

        activeToggle.tap()
        XCTAssertTrue(app.staticTexts["阅读地点已隐藏"].waitForExistence(timeout: 6))
        XCTAssertFalse(pin.exists)
        XCTAssertFalse(reveal.exists)
        capture("Inactive scene hides the map and reveal action")
        activeToggle.tap()
        XCTAssertTrue(reveal.waitForExistence(timeout: 6))
        XCTAssertFalse(pin.exists)

        captureToggle.tap()
        XCTAssertTrue(pin.waitForExistence(timeout: 6))
        captureToggle.tap()
        XCTAssertTrue(reveal.waitForExistence(timeout: 6))
        XCTAssertFalse(pin.exists)
    }

    @MainActor func testBookRemovalOffersSelectedHistoryChoice() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launchEnvironment["LEAF_UI_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["LEAF_UI_PLACES_FIXTURE"] = "1"
        app.launch()
        continueAfterFailure = false

        let book = app.buttons["book-Night Ferry"]
        for _ in 0..<4 where !book.isHittable { app.swipeUp() }
        XCTAssertTrue(book.waitForExistence(timeout: 10))
        XCTAssertTrue(book.isHittable)
        book.press(forDuration: 1.0)
        let remove = app.buttons["Remove book"].firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 6))
        remove.tap()

        let history = app.switches["removeBookReadingPlaces"]
        XCTAssertTrue(history.waitForExistence(timeout: 6))
        XCTAssertEqual(history.value as? String, "1")
        capture("Book removal offers to erase reading history by default")
        history.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        let disabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "0"), object: history)
        XCTAssertEqual(XCTWaiter.wait(for: [disabled], timeout: 4), .completed)
        app.buttons["Cancel"].tap()
        XCTAssertTrue(book.waitForExistence(timeout: 6))
    }

    // MARK: Recovery copy

    /// A new install wants the copy. Without an iCloud Drive folder it says it is waiting for
    /// one; turned off, it stays off after a relaunch.
    @MainActor func testRecoveryCopyIsOnForANewInstallAndStaysOffOnceTurnedOff() {
        let app = recoveryApp()
        app.launch()
        continueAfterFailure = false
        let (toggle, status) = openRecovery(app, introduction: "Unless you turn it off below, Leaf also keeps a private recovery copy of it in iCloud Drive.")
        XCTAssertEqual(toggle.value as? String, "1", "On for an install that never chose")
        XCTAssertEqual(status.label, "On, but nothing is saved yet. Leaf needs a folder in iCloud Drive. Choose one here, or set up Settings › iCloud and Leaf will use that folder.")
        XCTAssertTrue(app.buttons["readingPlacesRecoveryChoose"].exists)
        XCTAssertFalse(app.staticTexts["readingPlacesRecoveryDetail"].exists)
        capture("Recovery copy on by default, waiting for a folder")

        // Nothing was kept, so there is nothing to confirm removing.
        // The form keeps its place: the switch and its status are still on screen.
        flip(toggle, to: "0")
        XCTAssertEqual(status.label, "Off. Losing this device means losing its reading map.")
        XCTAssertTrue(app.buttons["readingPlacesRecoveryChoose"].exists, "Choosing a folder is how an off copy is turned on into it")
        capture("Recovery copy turned off")

        app.terminate()
        app.launch()
        let (reopened, reopenedStatus) = openRecovery(app)
        XCTAssertEqual(reopened.value as? String, "0", "Turned off stays off")
        XCTAssertEqual(reopenedStatus.label, "Off. Losing this device means losing its reading map.")
    }

    /// The owner's case: the switch is off, Leaf syncs with an iCloud Drive folder, and
    /// flipping the switch keeps the copy there. The settings are those 1.61.0 left behind
    /// when its copy was turned off, which stay off until the switch is flipped.
    @MainActor func testASwitchedOffCopyStaysOffAndFlipsOnIntoTheSyncFolder() {
        let app = recoveryApp()
        app.launchEnvironment["LEAF_UI_SYNC_FIXTURE"] = "1"
        app.launchEnvironment["LEAF_UI_PLACES_RECOVERY"] = "private,turned-off"
        app.launch()
        continueAfterFailure = false
        let (toggle, status) = openRecovery(app)
        XCTAssertEqual(toggle.value as? String, "0", "Turned off in 1.61.0 stays off")
        XCTAssertEqual(status.label, "Off. Losing this device means losing its reading map.")

        flip(toggle, to: "1")
        let kept = NSPredicate(format: "label BEGINSWITH %@", "On. Leaf keeps a private copy of this device’s reading places in iCloud Drive › ")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: kept, object: status)], timeout: 8), .completed, status.label)
        XCTAssertTrue(status.label.contains("cannot see the folders above"), status.label)
        XCTAssertFalse(app.buttons["readingPlacesRecoveryChoose"].exists)
        XCTAssertFalse(app.staticTexts["readingPlacesRecoveryDetail"].exists)
        capture("Recovery copy flipped on into the sync folder")

        // The simulator's folder is not in iCloud Drive, so removing the copy fails. The screen
        // must not go on saying that Leaf is removing it.
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        let remove = app.buttons["Turn off and remove copy"].firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        remove.tap()
        let failed = NSPredicate(format: "label BEGINSWITH %@", "Off, but Leaf couldn’t remove this device’s copy from iCloud Drive. The copy may still be there.")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: failed, object: status)], timeout: 12), .completed, status.label)
        XCTAssertTrue(app.buttons["Retry recovery update"].exists)
        capture("Recovery copy could not be removed")
    }

    /// A folder that is not in iCloud Drive cannot keep the copy. The switch stays on and
    /// the screen says why, here in Chinese.
    @MainActor func testACopyThatCannotBeKeptSaysWhyInChinese() {
        let app = recoveryApp()
        app.launchArguments += ["-AppleLanguages", "(zh-Hans)"]
        app.launchEnvironment["LEAF_UI_SYNC_FIXTURE"] = "1"
        app.launch()
        continueAfterFailure = false
        let (toggle, status) = openRecovery(app)
        XCTAssertEqual(toggle.value as? String, "1")
        // For a folder on this device the system says "not in iCloud Drive" or, as the
        // simulator does, nothing about iCloud at all. Either way the screen gives the reason.
        let refused = NSPredicate(format: "label BEGINSWITH %@ OR label BEGINSWITH %@",
                                  "已开启，但尚未保存。该文件夹在本设备上，不在 iCloud 云盘中",
                                  "已开启，但尚未保存。Leaf 无法确认这个 iCloud 云盘文件夹是私人的")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: refused, object: status)], timeout: 8), .completed, status.label)
        let detail = app.staticTexts["readingPlacesRecoveryDetail"]
        XCTAssertTrue(detail.waitForExistence(timeout: 4))
        XCTAssertTrue(detail.label.hasPrefix("详细信息："), detail.label)
        XCTAssertTrue(detail.label.contains("chosen: folder yes, link no, iCloud "), detail.label)
        XCTAssertTrue(detail.label.contains("; above: "), detail.label)
        XCTAssertEqual(app.buttons["readingPlacesRecoveryChoose"].label, "选取 iCloud 云盘文件夹…")
        capture("Recovery copy cannot be kept, in Chinese")
    }

    @MainActor private func recoveryApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launchEnvironment["LEAF_UI_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["LEAF_UI_ZLIB_MOCK"] = "1"
        return app
    }

    /// Settings › Where I read, with the recovery copy's switch and its status in view.
    @MainActor private func openRecovery(_ app: XCUIApplication, introduction: String? = nil) -> (toggle: XCUIElement, status: XCUIElement) {
        app.selectTab("Settings")
        let row = app.descendants(matching: .any)["openReadingPlaces"].firstMatch
        bring(row, into: app)
        XCTAssertTrue(row.exists, "Settings should have a Where I read row")
        tapVisibleCentre(of: row, in: app)
        XCTAssertTrue(app.switches["placesEnabled"].waitForExistence(timeout: 10))
        if let introduction {
            // The introduction is at the top; a Form lets go of rows that scroll away.
            let text = app.descendants(matching: .any)["placesIntroduction"].firstMatch
            XCTAssertTrue(text.waitForExistence(timeout: 5))
            XCTAssertTrue(text.label.contains(introduction), text.label)
        }
        let toggle = app.switches["readingPlacesRecoveryToggle"], status = app.staticTexts["readingPlacesRecoveryStatus"]
        bring(status, into: app)
        bring(toggle, into: app)
        XCTAssertTrue(toggle.exists, "The setup screen should have the recovery copy switch")
        XCTAssertTrue(status.waitForExistence(timeout: 5), "The recovery copy should say what state it is in")
        return (toggle, status)
    }

    /// A Form makes its rows as they come near, and whole swipes overshoot: drag slowly until
    /// the element sits between the navigation bar and the tab bar.
    @MainActor private func bring(_ element: XCUIElement, into app: XCUIApplication) {
        let top = app.frame.height * 0.15, bottom = app.frame.height * 0.82
        for _ in 0..<16 {
            if element.exists, element.frame.height > 0, element.frame.minY >= top, element.frame.maxY <= bottom { return }
            let up = !element.exists || element.frame.maxY > bottom
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: up ? 0.62 : 0.4))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: up ? 0.4 : 0.62))
            start.press(forDuration: 0, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0)
        }
    }

    @MainActor private func flip(_ toggle: XCUIElement, to value: String) {
        // Geometry, not isHittable: iOS 27.2 reports visible Form rows as unhittable.
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: toggle)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 6), .completed, "The recovery copy switch should flip to \(value)")
    }
}
