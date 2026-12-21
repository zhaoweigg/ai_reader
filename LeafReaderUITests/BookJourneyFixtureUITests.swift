import XCTest

/// Book journey's fixture (`LEAF_UI_JOURNEY_FIXTURE`, see `UITestJourneyFixture`) loads in the
/// app: each made-up book is on the Continue reading shelf and its Where I read page counts the
/// places and visits the player and the card (parts 2 and 3) will start from.
final class BookJourneyFixtureUITests: XCTestCase {
    @MainActor private func launch(theme: String = "day", language: String = "en", largest: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "-reader.theme", theme, "-AppleLanguages", "(\(language))"]
        if largest { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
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

    @MainActor private func city(_ name: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier == 'bookJourneyCity' AND label == %@", name)).firstMatch
    }

    @MainActor private func tapChip(_ chip: XCUIElement, in scroll: XCUIElement) {
        for _ in 0..<4 where !chip.isHittable { scroll.swipeUp() }
        XCTAssertTrue(chip.isHittable, chip.debugDescription)
        chip.tap()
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

    @MainActor func testShareAnEnglishCardFromAFilteredPageThenCancelAndRetry() {
        continueAfterFailure = false
        let app = launch()
        openWhereIRead("Night Ferry", featured: true, app)
        let share = app.buttons["bookJourneyShare"]
        XCTAssertEqual(share.label, "Share card")
        // The map and chapter strip both own gestures in their bounds. Scroll the page
        // from its left margin, then pick a visible chapter in the horizontally scrolled strip.
        func scrollPage(from: CGFloat, to: CGFloat) {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.025, dy: from))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.025, dy: to))
            start.press(forDuration: 0, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0)
        }
        let tiles = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "timelineCell-"))
        func visibleTile() -> XCUIElement? {
            tiles.allElementsBoundByIndex.first {
                let frame = visibleFrame(of: $0, in: app)
                return frame.width >= 40 && frame.height >= 40
            }
        }
        for _ in 0..<5 where visibleTile() == nil { scrollPage(from: 0.68, to: 0.38) }
        guard let tile = visibleTile() else { return XCTFail("No visible chapter tile") }
        tapVisibleCentre(of: tile, in: app)
        for _ in 0..<5 where visibleFrame(of: share, in: app).height < 34 {
            scrollPage(from: 0.37, to: 0.72)
        }
        XCTAssertEqual(share.label, "Share book card")
        capture("Where I read with Share book card")
        tapVisibleCentre(of: share, in: app)

        let card = app.images["bookJourneyCardImage"]
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        XCTAssertTrue(card.label.contains("Night Ferry. Aiko Maren. 5 days with this book"), card.label)
        XCTAssertTrue(card.label.contains("Both"), card.label)
        XCTAssertTrue(card.label.hasSuffix("Ch. 12"), card.label)
        for privateName in ["Tokyo", "Kyoto", "Café by the river", "November"] {
            XCTAssertFalse(card.label.contains(privateName), card.label)
        }
        let note = app.descendants(matching: .any)["bookJourneyCardPrivacyNote"].firstMatch
        XCTAssertTrue(note.label.contains("No cities selected. Only the card is shared."), note.label)
        XCTAssertTrue(note.label.contains("No map, dates or personal place names."), note.label)
        let kyoto = city("Kyoto", in: app)
        let tokyo = city("Tokyo", in: app)
        XCTAssertTrue(kyoto.exists && tokyo.exists)
        XCTAssertFalse(kyoto.isSelected || tokyo.isSelected)
        XCTAssertEqual(app.buttons.matching(identifier: "bookJourneyCity").count, 2)
        let scroll = app.scrollViews["bookJourneyPortraitDetails"]
        let send = app.buttons["bookJourneyShareImage"]
        for count in 0...2 {
            if count == 1 {
                tapChip(tokyo, in: scroll)
                XCTAssertTrue(tokyo.isSelected)
                XCTAssertTrue(card.label.hasSuffix("Ch. 12. Tokyo"), card.label)
            } else if count == 2 {
                tapChip(kyoto, in: scroll)
                XCTAssertTrue(kyoto.isSelected)
                XCTAssertTrue(card.label.hasSuffix("Ch. 12. Kyoto. Tokyo"), card.label)
            }
            if count > 0 { XCTAssertTrue(note.label.contains("These city names will be visible to others."), note.label) }
            capture("Share preview in Day, \(count) cities")
            send.tap()
            let sheet = app.otherElements["ActivityListView"]
            XCTAssertTrue(sheet.waitForExistence(timeout: 8), "The system share sheet opens")
            let copy = sheet.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Copy")).firstMatch
            let save = sheet.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Save Image")).firstMatch
            XCTAssertTrue(copy.waitForExistence(timeout: 5), "The system offers Copy")
            XCTAssertTrue(save.waitForExistence(timeout: 5), "The system offers Save Image")
            capture("System share sheet, \(count) cities")
            let close = sheet.buttons["Close"]
            if close.exists {
                close.tap()
            } else {
                sheet.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08))
                    .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)))
            }
            XCTAssertTrue(sheet.waitForNonExistence(timeout: 8))
            XCTAssertTrue(send.isHittable)
        }

        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(card.waitForExistence(timeout: 8))
        XCTAssertTrue(card.label.hasSuffix("Ch. 12"), card.label)
        tapChip(kyoto, in: scroll)
        app.buttons["bookJourneyCardClose"].tap()
        XCTAssertTrue(share.waitForExistence(timeout: 5))
        XCTAssertEqual(share.label, "Share book card")
        tapVisibleCentre(of: share, in: app)
        XCTAssertTrue(card.waitForExistence(timeout: 8))
        XCTAssertTrue(card.label.hasSuffix("Ch. 12"), card.label)
        XCTAssertFalse(kyoto.isSelected || tokyo.isSelected)
        capture("Share preview reopens with no cities")
    }

    @MainActor func testShareChineseCardControlsAtLargestSizeInNightAndLandscape() {
        continueAfterFailure = false
        let app = launch(theme: "night", language: "zh-Hans", largest: true)
        openWhereIRead("河边的灯", featured: false, app)
        let share = app.buttons["bookJourneyShare"]
        XCTAssertEqual(share.label, "分享卡片")
        tapVisibleCentre(of: share, in: app)
        let card = app.images["bookJourneyCardImage"]
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        XCTAssertTrue(card.label.contains("河边的灯。沈禾"), card.label)
        XCTAssertTrue(card.label.contains("开始"), card.label)
        XCTAssertTrue(card.label.hasSuffix("结束"), card.label)
        XCTAssertFalse(card.label.contains("晨雾"))
        XCTAssertEqual(app.buttons["bookJourneyShareImage"].label, "分享图片…")
        let kyoto = city("京都", in: app)
        XCTAssertFalse(kyoto.isSelected)
        tapChip(kyoto, in: app.scrollViews["bookJourneyPortraitDetails"])
        XCTAssertTrue(kyoto.isSelected)
        XCTAssertTrue(card.label.hasSuffix("结束。京都"), card.label)
        capture("City picker in Night, Simplified Chinese, largest text, portrait")
        setReaderOrientation(.landscapeLeft, app: app)
        XCTAssertTrue(card.waitForExistence(timeout: 6))
        capture("Share preview in Night, Simplified Chinese, largest text, landscape")
        let image = card.frame
        let button = app.buttons["bookJourneyShareImage"]
        XCTAssertGreaterThan(app.frame.width, app.frame.height)
        // The page's tab bar remains in the accessibility tree behind this full-screen preview.
        // The preview's navigation bar and Share image button are its actual boundaries.
        XCTAssertTrue(app.frame.contains(image), "Card \(image) in landscape window \(app.frame)")
        XCTAssertGreaterThanOrEqual(image.minY, app.navigationBars["分享预览"].frame.maxY - 1)
        XCTAssertEqual(image.width / max(1, image.height), 0.8, accuracy: 0.01)
        XCTAssertFalse(image.intersects(button.frame))
        XCTAssertTrue(button.isHittable)
        let details = app.scrollViews["bookJourneyLandscapeDetails"]
        let note = app.descendants(matching: .any)["bookJourneyCardPrivacyNote"].firstMatch
        XCTAssertTrue(kyoto.isSelected)
        XCTAssertTrue(note.label.contains("其他人会看到这些城市的名称。"), note.label)
        XCTAssertTrue(note.label.contains("不含地图、日期或你给地点取的名字。"), note.label)
        for _ in 0..<4 where note.frame.maxY > details.frame.maxY + 1 { details.swipeUp() }
        XCTAssertLessThanOrEqual(note.frame.maxY, details.frame.maxY + 1, "The exclusion text fits above the share action")
        XCTAssertFalse(note.frame.intersects(button.frame))
        capture("Landscape share privacy wording at largest text")
        app.terminate()

        let traditional = launch(language: "zh-Hant", largest: true)
        openWhereIRead("Night Ferry", featured: true, traditional)
        traditional.buttons["bookJourneyShare"].tap()
        XCTAssertTrue(traditional.images["bookJourneyCardImage"].waitForExistence(timeout: 8))
        XCTAssertTrue(traditional.navigationBars["分享預覽"].exists)
        XCTAssertEqual(traditional.buttons["bookJourneyShareImage"].label, "分享圖片…")
        XCTAssertEqual(traditional.staticTexts["bookJourneyChooseCities"].label, "在卡片上添加城市")
        let kyotoTraditional = city("Kyoto", in: traditional)
        let tokyoTraditional = city("Tokyo", in: traditional)
        tapChip(kyotoTraditional, in: traditional.scrollViews["bookJourneyPortraitDetails"])
        XCTAssertTrue(kyotoTraditional.isSelected)
        XCTAssertGreaterThan(tokyoTraditional.frame.minY, kyotoTraditional.frame.minY)
        capture("Share preview in Day, Traditional Chinese, largest text")
    }

    @MainActor func testChineseBookOnEnglishPhoneAndAnUnplacedBookWithoutAPicker() {
        continueAfterFailure = false
        let app = launch()
        let share = app.buttons["bookJourneyShare"]
        let card = app.images["bookJourneyCardImage"]
        openWhereIRead("The Lantern Keeper", featured: false, app)
        tapVisibleCentre(of: share, in: app)
        XCTAssertTrue(card.waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["bookJourneyChooseCities"].exists)
        XCTAssertEqual(app.buttons.matching(identifier: "bookJourneyCity").count, 0)
        XCTAssertTrue(app.descendants(matching: .any)["bookJourneyCardPrivacyNote"].firstMatch.label.contains("Only this card is shared"))
        capture("Share preview without an eligible city")
        app.buttons["bookJourneyCardClose"].tap()
        app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()

        // Continue from the earlier book to the later one as the shelf scrolls right.
        openWhereIRead("河边的灯", featured: false, app)
        tapVisibleCentre(of: share, in: app)
        XCTAssertTrue(card.waitForExistence(timeout: 8))
        XCTAssertTrue(card.label.hasPrefix("河边的灯. 沈禾"), card.label)
        XCTAssertTrue(card.label.hasSuffix("End"), card.label)
        XCTAssertFalse(card.label.contains("晨雾"))
        tapChip(city("京都", in: app), in: app.scrollViews["bookJourneyPortraitDetails"])
        XCTAssertTrue(card.label.hasSuffix("End. 京都"), card.label)
        capture("Chinese book and city on an English phone")
    }

    @MainActor func testPrivacyCoverAndJournalChangesWhilePreviewIsOpen() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "-AppleLanguages", "(en)"]
        app.launchEnvironment = ["LEAF_UI_TEST_ID": UUID().uuidString, "LEAF_UI_JOURNEY_CARD_PRIVACY_FIXTURE": "1"]
        app.launch()
        let open = app.buttons["fixtureOpenJourneyCard"]
        XCTAssertTrue(open.waitForExistence(timeout: 12))
        open.tap()
        let card = app.images["bookJourneyCardImage"]
        let send = app.buttons["bookJourneyShareImage"]
        let cover = app.descendants(matching: .any)["readingPlacesPrivacyCover"].firstMatch
        func expectDays(_ days: Int) {
            XCTAssertTrue(card.waitForExistence(timeout: 8))
            let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "\(days) days with this book"), object: card)
            XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 5), .completed, card.label)
        }
        let scroll = app.scrollViews["bookJourneyPortraitDetails"]
        let kyoto = city("Kyoto", in: app)
        let tokyo = city("Tokyo", in: app)
        let third = city("Nara", in: app)
        func chooseKyoto() {
            tapChip(kyoto, in: scroll)
            XCTAssertTrue(kyoto.isSelected)
            XCTAssertTrue(card.label.hasSuffix("Kyoto"), card.label)
        }
        func expectNone() {
            XCTAssertTrue(card.label.hasSuffix("Ch. 12"), card.label)
            XCTAssertFalse(kyoto.isSelected || tokyo.isSelected || third.isSelected)
        }
        expectDays(5)
        XCTAssertEqual(app.buttons.matching(identifier: "bookJourneyCity").count, 3)
        XCTAssertTrue(third.isEnabled)
        chooseKyoto()
        tapChip(tokyo, in: scroll)
        XCTAssertTrue(tokyo.isSelected)
        XCTAssertFalse(third.isEnabled)
        capture("Two selected cities and the third unavailable")
        tapChip(tokyo, in: scroll)
        XCTAssertTrue(third.isEnabled)
        capture("Third city is available after unticking one")
        for mode in ["mirrorCard", "lockCard"] {
            if !kyoto.isSelected { chooseKyoto() }
            app.buttons[mode].tap()
            XCTAssertTrue(cover.waitForExistence(timeout: 6))
            XCTAssertFalse(card.exists)
            XCTAssertFalse(send.exists)
            XCTAssertFalse(app.buttons["revealReadingPlaces"].exists)
            capture("Share preview covered, \(mode)")
            app.buttons[mode].tap()
            expectDays(5)
            expectNone()
        }
        chooseKyoto()
        app.buttons["renameCardPlace"].tap()
        expectDays(5)
        expectNone()
        XCTAssertFalse(card.label.contains("Private renamed café"))
        chooseKyoto()
        app.buttons["hideCardPlace"].tap()
        expectDays(4)
        expectNone()
        chooseKyoto()
        app.buttons["restoreCardJournal"].tap()
        expectDays(5)
        expectNone()
        chooseKyoto()
        app.buttons["deleteCardJournal"].tap()
        XCTAssertTrue(open.waitForExistence(timeout: 8))
        XCTAssertFalse(card.exists)
        XCTAssertFalse(send.exists)
    }
}
