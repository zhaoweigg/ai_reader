import XCTest

final class ReadingPlacesPrivacyUITests: XCTestCase {
    @MainActor func testSharingAndDeactivationHideTheMapUntilDeliberateReveal() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launchEnvironment["LEAF_UI_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["LEAF_UI_PLACES_PRIVACY_FIXTURE"] = "1"
        app.launchEnvironment["LEAF_UI_OFFLINE_MAP_LANGUAGE"] = "zh-Hans"
        app.launch()
        continueAfterFailure = false

        let pin = app.buttons["offlineMapPin-河边咖啡馆"]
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
}
