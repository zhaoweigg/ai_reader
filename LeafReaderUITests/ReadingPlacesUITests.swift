import XCTest

/// Where I read. `LEAF_UI_PLACES_FIXTURE` adds two books and their history of visits
/// (see `UITestPlacesFixture`): Night Ferry, read to 64 % in chapter 9, and Garden Notes,
/// a PDF. The books are made in the app at launch, so this launches with the fixture and
/// opens one.
final class ReadingPlacesUITests: XCTestCase {
    @MainActor private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launchEnvironment["LEAF_UI_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["LEAF_UI_ZLIB_MOCK"] = "1"
        app.launchEnvironment["LEAF_UI_CHAT_MOCK"] = "1"
        app.launchEnvironment["LEAF_UI_SCENE_GEOMETRY_FIXTURE"] = "1"
        app.launchEnvironment["LEAF_UI_PLACES_FIXTURE"] = "1"
        app.launch()
        setReaderOrientation(.portrait, app: app)
        registerSceneGeometryCleanup(app: app)
        return app
    }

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
}
