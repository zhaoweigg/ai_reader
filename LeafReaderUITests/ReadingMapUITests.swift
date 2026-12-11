import XCTest

final class ReadingMapUITests: XCTestCase {
    @MainActor private func launch(language: String, scrollFixture: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launchEnvironment["LEAF_UI_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["LEAF_UI_READING_MAP_FIXTURE"] = "1"
        app.launchEnvironment["LEAF_UI_READING_MAP_LANGUAGE"] = language
        if scrollFixture { app.launchEnvironment["LEAF_UI_READING_MAP_SCROLL_FIXTURE"] = "1" }
        app.launch()
        return app
    }

    @MainActor func testReadingMapWorldCountryCityAndList() {
        continueAfterFailure = false
        let app = launch(language: "en-US")
        let scale = app.descendants(matching: .any)["readingMapScale"].firstMatch
        XCTAssertTrue(scale.waitForExistence(timeout: 15))
        let map = app.descendants(matching: .any)["readingMap"].firstMatch
        XCTAssertTrue(map.exists)
        let worldScale = scale.value as? String
        XCTAssertTrue(worldScale?.hasSuffix(" km") == true)
        capture("World map in Day")

        app.buttons["Country"].tap()
        app.buttons["Paper"].tap()
        let kyoto = app.buttons["readingMapPin-Kyoto"]
        XCTAssertTrue(kyoto.waitForExistence(timeout: 8))
        XCTAssertEqual(kyoto.label, "Kyoto, 2 books")
        kyoto.tap()
        XCTAssertEqual(app.staticTexts["readingMapFixtureSelection"].label, "Kyoto")
        XCTAssertNotEqual(scale.value as? String, worldScale)
        capture("Japan and selected Kyoto in Paper")

        app.buttons["City"].tap()
        app.buttons["Night"].tap()
        let sanFrancisco = app.buttons["readingMapPin-San Francisco"]
        XCTAssertTrue(sanFrancisco.waitForExistence(timeout: 8))
        sanFrancisco.tap()
        XCTAssertEqual(app.staticTexts["readingMapFixtureSelection"].label, "San Francisco")
        let cityScale = scale.value as? String
        capture("San Francisco approximate area in Night")

        // A 3x pinch always crosses a 1-2-5 step of the scale. A synthesized pinch is sometimes
        // dropped before MapKit sees it, so it is repeated; any one that lands must zoom.
        let zoomChanged = NSPredicate { _, _ in (scale.value as? String) != cityScale }
        for _ in 0..<3 where (scale.value as? String) == cityScale {
            map.pinch(withScale: 3, velocity: 2)
            _ = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: zoomChanged, object: scale)], timeout: 4)
        }
        XCTAssertNotEqual(scale.value as? String, cityScale, "Pinching zooms the map")
        let original = sanFrancisco.frame.midX
        let start = map.coordinate(withNormalizedOffset: CGVector(dx: 0.18, dy: 0.27))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 65, dy: 5)))
        XCTAssertGreaterThan(sanFrancisco.frame.midX, original + 25)
        app.buttons["readingMapFit"].tap()
        let fitted = NSPredicate { _, _ in (scale.value as? String) == cityScale }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: fitted, object: scale)], timeout: 6), .completed)
        app.buttons["Black"].tap()
        XCTAssertTrue(sanFrancisco.waitForExistence(timeout: 6))
        capture("San Francisco on the dark map in Black")

        app.buttons["Places list"].tap()
        app.buttons["readingMapFixtureList-San Francisco"].tap()
        XCTAssertEqual(app.staticTexts["readingMapFixtureSelection"].label, "San Francisco")
    }

    @MainActor func testDragStartingJustAboveMapScrollsPageWithoutPanningMap() {
        continueAfterFailure = false
        let app = launch(language: "en-US", scrollFixture: true)
        let map = app.descendants(matching: .any)["readingMap"].firstMatch
        XCTAssertTrue(map.waitForExistence(timeout: 15))
        let pin = app.buttons["readingMapPin-San Francisco"]
        XCTAssertTrue(pin.waitForExistence(timeout: 6))

        let originalMap = map.frame
        let originalPin = CGPoint(x: pin.frame.midX - originalMap.minX, y: pin.frame.midY - originalMap.minY)
        let start = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: originalMap.midX - app.frame.minX, dy: originalMap.minY - app.frame.minY - 8))
        start.press(forDuration: 0, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -120)),
                    withVelocity: .default, thenHoldForDuration: 0)

        XCTAssertLessThan(map.frame.minY, originalMap.minY - 45, "The page scrolls from a drag above the map")
        XCTAssertEqual(pin.frame.midX - map.frame.minX, originalPin.x, accuracy: 1, "The map does not pan horizontally")
        XCTAssertEqual(pin.frame.midY - map.frame.minY, originalPin.y, accuracy: 1, "The map does not pan vertically")
        capture("Dragging just above the map scrolls the surrounding page")
    }

    @MainActor func testReadingMapUsesChinesePlacesAndControls() {
        continueAfterFailure = false
        let app = launch(language: "zh-Hans")
        let scale = app.descendants(matching: .any)["readingMapScale"].firstMatch
        XCTAssertTrue(scale.waitForExistence(timeout: 15))
        XCTAssertEqual(scale.label, "地图比例尺")
        XCTAssertEqual(app.buttons["readingMapZoomIn"].label, "放大")

        app.buttons["国家"].tap()
        let kyoto = app.buttons["readingMapPin-京都"]
        XCTAssertTrue(kyoto.waitForExistence(timeout: 8))
        XCTAssertEqual(kyoto.label, "京都, 2 本书")
        kyoto.tap()
        XCTAssertEqual(app.staticTexts["readingMapFixtureSelection"].label, "京都")
        capture("Japan map, place names and controls in Simplified Chinese")
    }
}
