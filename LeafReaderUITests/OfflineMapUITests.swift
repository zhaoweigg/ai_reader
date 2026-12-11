import XCTest

final class OfflineMapUITests: XCTestCase {
    @MainActor private func launch(language: String, locale: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "-AppleLanguages", "(\(language))", "-AppleLocale", locale]
        app.launchEnvironment["LEAF_UI_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["LEAF_UI_OFFLINE_MAP_FIXTURE"] = "1"
        app.launch()
        return app
    }

    @MainActor func testOfflineMapWorldCountryCityAndList() {
        continueAfterFailure = false
        let app = launch(language: "en", locale: "en_US")
        let scale = app.descendants(matching: .any)["offlineMapScale"].firstMatch
        XCTAssertTrue(scale.waitForExistence(timeout: 15))
        let map = app.descendants(matching: .any)["offlineReadingMap"].firstMatch
        XCTAssertTrue(map.exists)
        let worldScale = scale.value as? String
        XCTAssertTrue(worldScale?.hasSuffix(" km") == true)
        capture("World atlas in Day")

        app.buttons["Country"].tap()
        app.buttons["Paper"].tap()
        let kyoto = app.buttons["offlineMapPin-Kyoto"]
        XCTAssertTrue(kyoto.waitForExistence(timeout: 8))
        XCTAssertEqual(kyoto.label, "Kyoto, 2 books")
        kyoto.tap()
        XCTAssertEqual(app.staticTexts["offlineMapFixtureSelection"].label, "Kyoto")
        XCTAssertNotEqual(scale.value as? String, worldScale)
        capture("Japan and selected Kyoto in Paper")

        app.buttons["City"].tap()
        app.buttons["Night"].tap()
        let sanFrancisco = app.buttons["offlineMapPin-San Francisco"]
        XCTAssertTrue(sanFrancisco.waitForExistence(timeout: 8))
        sanFrancisco.tap()
        XCTAssertEqual(app.staticTexts["offlineMapFixtureSelection"].label, "San Francisco")
        let cityScale = scale.value as? String
        capture("San Francisco approximate area in Night")

        map.pinch(withScale: 2, velocity: 1)
        let zoomChanged = NSPredicate { _, _ in (scale.value as? String) != cityScale }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: zoomChanged, object: scale)], timeout: 6), .completed)
        let original = sanFrancisco.frame.midX
        let start = map.coordinate(withNormalizedOffset: CGVector(dx: 0.18, dy: 0.27))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 65, dy: 5)))
        XCTAssertGreaterThan(sanFrancisco.frame.midX, original + 25)
        app.buttons["offlineMapFit"].tap()
        XCTAssertEqual(scale.value as? String, cityScale)

        app.buttons["Places list"].tap()
        app.buttons["offlineMapFixtureList-San Francisco"].tap()
        XCTAssertEqual(app.staticTexts["offlineMapFixtureSelection"].label, "San Francisco")
    }

    @MainActor func testOfflineMapUsesChinesePlacesAndControls() {
        continueAfterFailure = false
        let app = launch(language: "zh-Hans", locale: "zh_CN")
        let scale = app.descendants(matching: .any)["offlineMapScale"].firstMatch
        XCTAssertTrue(scale.waitForExistence(timeout: 15))
        XCTAssertEqual(scale.label, "地图比例尺")
        XCTAssertEqual(app.buttons["offlineMapZoomIn"].label, "放大")

        app.buttons["Country"].tap()
        let kyoto = app.buttons["offlineMapPin-京都"]
        XCTAssertTrue(kyoto.waitForExistence(timeout: 8))
        XCTAssertEqual(kyoto.label, "京都, 2 本书")
        kyoto.tap()
        XCTAssertEqual(app.staticTexts["offlineMapFixtureSelection"].label, "京都")
        capture("Japan atlas, place names and controls in Simplified Chinese")
    }
}
