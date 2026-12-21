import XCTest

/// Book journey's fixture (`LEAF_UI_JOURNEY_FIXTURE`, see `UITestJourneyFixture`) loads in the
/// app: each made-up book is on the Continue reading shelf and its Where I read page counts the
/// places and visits the player and the card (parts 2 and 3) will start from.
final class BookJourneyFixtureUITests: XCTestCase {
    @MainActor private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launchEnvironment["LEAF_UI_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["LEAF_UI_ZLIB_MOCK"] = "1"
        app.launchEnvironment["LEAF_UI_CHAT_MOCK"] = "1"
        app.launchEnvironment["LEAF_UI_SCENE_GEOMETRY_FIXTURE"] = "1"
        app.launchEnvironment["LEAF_UI_JOURNEY_FIXTURE"] = "1"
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
        for _ in 0..<8 where visibleFrame(of: card, in: app).width < card.frame.width - 1 {
            let from = shelf.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.3))
            from.press(forDuration: 0, thenDragTo: shelf.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.3)))
        }
        pressVisibleCentre(of: card, in: app, duration: 1.2)
        let action = app.buttons["mappin.and.ellipse"]
        XCTAssertTrue(action.waitForExistence(timeout: 5), "\(title): the shelf menu offers Where I read")
        action.tap()
        XCTAssertTrue(app.descendants(matching: .any)["whereIRead"].firstMatch.waitForExistence(timeout: 10), title)
    }

    @MainActor func testEveryJourneyBookOpensOnWhereIReadWithItsVisits() {
        continueAfterFailure = false
        let app = launch()
        let books: [(String, String)] = [("Night Ferry", "2 places · 5 visits"), ("The Lantern Keeper", "0 places · 3 visits"),
                                         ("A Hundred Mornings", "2 places · 100 visits"), ("窗边的树", "1 place · 3 visits"),
                                         ("河边的灯", "1 place · 2 visits")]
        for (index, (title, counts)) in books.enumerated() {
            openWhereIRead(title, featured: index == 0, app)
            let header = app.descendants(matching: .any)["whereIReadHeader"].firstMatch
            XCTAssertTrue(header.waitForExistence(timeout: 5))
            XCTAssertTrue(header.label.contains(title), header.label)
            XCTAssertTrue(header.label.contains(counts), "\(title): \(header.label)")
            capture("Where I read, \(title)")
            app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
            XCTAssertTrue(app.buttons["featuredBook"].waitForExistence(timeout: 8))
        }
    }
}
