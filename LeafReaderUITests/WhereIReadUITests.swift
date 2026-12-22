import XCTest

/// Where I read for one book (mocks s1, s2), on `LEAF_UI_PLACES_FIXTURE` (see `UITestPlacesFixture`):
/// Night Ferry read to 64 % in chapter 9 at Home, Tokyo and two Kyoto areas; Garden Notes, an
/// 80-page PDF. A chapter lights its places, a place lights its chapters, a visit opens its detail,
/// Preview passage shows the book without moving the saved place, and only Read from here opens it.
final class WhereIReadUITests: XCTestCase {
    @MainActor private func launch(chinese: Bool = false, largestText: Bool = false, textSize: String? = nil, theme: String? = nil,
                                   bothell: Bool = false, frontMatter: Bool = false, remote: Bool = false, menuFixture: Bool = false,
                                   traditional: Bool = false, removedHighlight: Bool = false, lockedPDF: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        if chinese { app.launchArguments += traditional ? ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW"] : ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"] }
        if removedHighlight { app.launchEnvironment["LEAF_UI_PLACES_REMOVED_HIGHLIGHT"] = "1" }
        if let size = largestText ? "UICTContentSizeCategoryAccessibilityXXXL" : textSize { app.launchArguments += ["-UIPreferredContentSizeCategoryName", size] }
        if bothell { app.launchEnvironment["LEAF_UI_PLACES_BOTHELL"] = "1" }
        if frontMatter { app.launchEnvironment["LEAF_UI_PLACES_FRONT_MATTER"] = "1" }
        if remote { app.launchEnvironment["LEAF_UI_PLACES_REMOTE"] = "1" }
        if let theme { app.launchArguments += ["-reader.theme", theme] }
        app.launchEnvironment["LEAF_UI_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["LEAF_UI_ZLIB_MOCK"] = "1"
        app.launchEnvironment["LEAF_UI_CHAT_MOCK"] = "1"
        app.launchEnvironment["LEAF_UI_SCENE_GEOMETRY_FIXTURE"] = "1"
        app.launchEnvironment["LEAF_UI_PLACES_FIXTURE"] = "1"
        if lockedPDF { app.launchEnvironment["LEAF_UI_PLACES_LOCKED_PDF"] = "1" }
        if menuFixture { app.launchEnvironment["LEAF_UI_PLACES_MENU_FIXTURE"] = "1" }
        if chinese { app.launchEnvironment["LEAF_UI_PLACES_LANGUAGE"] = "zh" }
        app.launch()
        setReaderOrientation(.portrait, app: app)
        registerSceneGeometryCleanup(app: app)
        XCTAssertTrue(app.buttons["featuredBook"].waitForExistence(timeout: 15))
        return app
    }

    @MainActor private func shelfButton(_ title: String, _ app: XCUIApplication) -> XCUIElement {
        title == "Garden Notes" ? app.buttons["continueReading-\(title)"] : app.buttons["featuredBook"]
    }
    @MainActor private func menu(_ title: String, _ app: XCUIApplication) {
        let card = shelfButton(title, app)
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        let shelf = app.scrollViews["continueReadingShelf"]
        for _ in 0..<4 where visibleFrame(of: shelf, in: app).height < 100 && shelf.frame.midY > app.frame.midY {
            app.scrollViews.firstMatch.swipeUp()
        }
        for _ in 0..<4 where visibleFrame(of: card, in: app).width < card.frame.width - 1 {
            let from = shelf.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.3))
            from.press(forDuration: 0, thenDragTo: shelf.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.3)))
        }
        pressVisibleCentre(of: card, in: app, duration: 1.2)
    }
    /// The shelf card's long-press menu → Where I read.
    @MainActor private func openFromShelf(_ title: String, _ app: XCUIApplication) {
        menu(title, app)
        let action = app.buttons["mappin.and.ellipse"]
        XCTAssertTrue(action.waitForExistence(timeout: 5), "The shelf menu offers Where I read")
        action.tap()
        XCTAssertTrue(screen(app).waitForExistence(timeout: 10))
    }
    @MainActor private func screen(_ app: XCUIApplication) -> XCUIElement { app.descendants(matching: .any)["whereIRead"].firstMatch }
    @MainActor private func header(_ app: XCUIApplication) -> String { app.descendants(matching: .any)["whereIReadHeader"].firstMatch.label }

    @MainActor private func openGridMenu(_ book: XCUIElement, _ app: XCUIApplication) {
        for _ in 0..<6 where visibleLibraryCardFrame(book, app: app).height < 85 {
            app.scrollViews.firstMatch.swipeUp()
        }
        pressVisibleCentre(of: book, in: app, duration: 1.2)
    }

    /// The native menu is scrollable when its largest accessibility labels fill the viewport.
    @MainActor private func revealMenuAction(_ action: XCUIElement, app: XCUIApplication) {
        let menu = app.collectionViews.containing(.button, identifier: "info.circle").firstMatch
        XCTAssertTrue(menu.exists)
        // The collection's accessibility frame includes content below the popup.
        // Start the drag in the first row's visible portion instead.
        let first = menu.buttons.firstMatch.frame
        let travel = min(135, first.height * 0.75)
        let start = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: first.midX - app.frame.minX,
                                 dy: first.minY - app.frame.minY + travel + 12))
        let end = start.withOffset(CGVector(dx: 0, dy: -travel))
        for _ in 0..<6 where !action.isHittable {
            start.press(forDuration: 0, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0)
        }
        XCTAssertTrue(action.isHittable, "The menu action becomes tappable after scrolling")
    }

    @MainActor private func checkBookMenu(_ context: String, title: String, visits: Bool, chinese: Bool,
                                         largest: Bool = false, app: XCUIApplication) {
        let about = app.buttons["About this book"]
        XCTAssertTrue(about.waitForExistence(timeout: 5))
        capture("\(context) menu, \(title)")
        XCTAssertFalse(app.buttons["Read"].exists)
        let places = app.buttons["mappin.and.ellipse"]
        if visits {
            XCTAssertTrue(places.exists)
            XCTAssertEqual(places.label, chinese ? "阅读地点" : "Where I read")
            XCTAssertGreaterThan(places.frame.midY, about.frame.midY)
            let series = app.buttons[chinese ? "查看系列" : "View series"]
            XCTAssertTrue(series.exists)
            XCTAssertLessThan(places.frame.midY, series.frame.midY)
        } else {
            XCTAssertFalse(places.exists)
        }
        if largest {
            revealMenuAction(visits ? places : about, app: app)
            capture("\(context) menu action visible, \(title)")
        }
        if visits {
            places.tap()
            XCTAssertTrue(screen(app).waitForExistence(timeout: 10))
            XCTAssertTrue(header(app).contains(title), header(app))
            capture("\(context) opens reading places, \(title)")
            app.buttons["closeWhereIRead"].tap()
            XCTAssertTrue(screen(app).waitForNonExistence(timeout: 5))
        } else {
            about.tap()
            let close = app.buttons["closeBookAbout"]
            XCTAssertTrue(close.waitForExistence(timeout: 5))
            close.tap()
            XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        }
    }

    @MainActor private func checkLibraryBookMenus(chinese: Bool = false, largest: Bool = false) {
        continueAfterFailure = false
        let app = launch(chinese: chinese, largestText: largest, menuFixture: true)
        let title = chinese ? "夜渡" : "Night Ferry"
        let book = app.buttons["book-\(title)"]
        let otherBook = app.buttons["book-Garden Notes"]
        menu(title, app)
        checkBookMenu("Continue reading", title: title, visits: true, chinese: chinese, largest: largest, app: app)
        menu("Garden Notes", app)
        checkBookMenu("Continue reading", title: "Garden Notes", visits: false, chinese: chinese, largest: largest, app: app)

        openGridMenu(book, app)
        checkBookMenu("Library grid", title: title, visits: true, chinese: chinese, largest: largest, app: app)
        openGridMenu(otherBook, app)
        checkBookMenu("Library grid", title: "Garden Notes", visits: false, chinese: chinese, largest: largest, app: app)

        if !chinese && !largest {
            let search = app.textFields["librarySearch"]
            for _ in 0..<5 where visibleFrame(of: search, in: app).height < 24 { app.scrollViews.firstMatch.swipeDown() }
            tapVisibleCentre(of: search, in: app)
            search.typeText(title)
            XCTAssertTrue(otherBook.waitForNonExistence(timeout: 5))
            openGridMenu(book, app)
            checkBookMenu("Library search", title: title, visits: true, chinese: false, app: app)
            XCTAssertTrue(app.buttons["libraryClearSearch"].exists)
            XCTAssertTrue(book.exists)

            tapVisibleLibraryCard(book, app: app)
            let web = app.webViews["bookWebView"]
            XCTAssertTrue(web.waitForExistence(timeout: 15))
            XCTAssertTrue(app.staticTexts["Opening your book…"].waitForNonExistence(timeout: 30))
            XCTAssertTrue(web.staticTexts.firstMatch.waitForExistence(timeout: 10))
            if !app.buttons["closeBook"].exists { web.tap() }
            XCTAssertTrue(app.staticTexts["readerBookTitle"].waitForExistence(timeout: 5))
            XCTAssertEqual(app.staticTexts["readerBookTitle"].label, title)
        }
    }

    @MainActor func testLibraryBookMenusInEnglish() { checkLibraryBookMenus() }
    @MainActor func testLibraryBookMenusInEnglishAtLargestText() { checkLibraryBookMenus(largest: true) }
    @MainActor func testLibraryBookMenusInChinese() { checkLibraryBookMenus(chinese: true) }
    @MainActor func testLibraryBookMenusInChineseAtLargestText() { checkLibraryBookMenus(chinese: true, largest: true) }
    @MainActor private func visitRow(_ text: String, _ app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'visitRow-' AND label CONTAINS %@", text)).firstMatch
    }
    @MainActor private func visitRows(_ app: XCUIApplication) -> [String] {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'visitRow-'")).allElementsBoundByIndex.map(\.label)
    }
    /// The part of `element` a reader sees on this sheet: below its bar (the Close button's bottom)
    /// and above the home indicator. The shared `visibleFrame` also cuts at Library's tab bar,
    /// which this sheet covers.
    @MainActor private func shown(_ element: XCUIElement, _ app: XCUIApplication) -> CGRect {
        guard element.exists else { return .zero }
        let close = app.buttons["closeWhereIRead"]
        let top = close.exists && close.frame.maxY < app.frame.midY ? close.frame.maxY + 4 : app.frame.minY
        let visible = element.frame.intersection(CGRect(x: app.frame.minX, y: top, width: app.frame.width, height: app.frame.maxY - 16 - top))
        return visible.isNull ? .zero : visible
    }
    @MainActor private func assertShown(_ element: XCUIElement, _ app: XCUIApplication, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        let visible = shown(element, app), frame = element.frame
        let note = XCTAttachment(string: "\(message)\nelement \(element.identifier): \(frame); shown: \(visible); app: \(app.frame)")
        note.name = "Sheet geometry \(message)"; note.lifetime = .keepAlways; add(note)
        XCTAssertEqual(visible.width, frame.width, accuracy: 1, "\(message) (clipped horizontally)", file: file, line: line)
        XCTAssertEqual(visible.height, frame.height, accuracy: 1, "\(message) (clipped vertically)", file: file, line: line)
    }
    /// Points between a row's last line of text and its bottom edge, from its picture: a line cut to
    /// "Northern Territ…" keeps the height of the lines it should have wrapped to.
    @MainActor private func emptyBelowText(_ image: UIImage) -> CGFloat {
        guard let picture = image.cgImage else { return .infinity }
        let width = picture.width, height = picture.height
        var pixels = [UInt8](repeating: 0, count: width * height)
        guard let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return .infinity }
        context.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
        // Past the rounded corners and the divider, short of the chevron.
        let columns = width / 20..<width * 4 / 5, edge = Int(3 * image.scale)
        let last = (edge..<height - edge).last { y in
            let line = columns.map { pixels[y * width + $0] }
            return line.max()! - line.min()! > 60
        }
        return last.map { CGFloat(height - $0) / image.scale } ?? .infinity
    }
    /// One page drag that starts and ends inside the window and starts off the map (a drag that
    /// starts on the map pans it). With a visit open, the drag runs on its sheet.
    @MainActor private func scrollPage(_ app: XCUIApplication, down: Bool, by distance: CGFloat = 200) {
        let detail = app.descendants(matching: .any)["visitDetail"].firstMatch
        let map = app.descendants(matching: .any)["whereIReadMap"].firstMatch
        let area = detail.exists ? shown(detail, app) : shown(app.descendants(matching: .any)["whereIRead"].firstMatch, app)
        let avoid = !detail.exists && map.exists ? map.frame.insetBy(dx: 0, dy: -6) : .null
        let travel = min(distance, max(40, area.height - 40))
        // Starts low for an upward drag and high for a downward one, so the end stays in view.
        let starts = stride(from: 0.0, through: 1.0, by: 0.1).map { step -> CGFloat in
            down ? area.maxY - 10 - (area.height - 20 - travel) * step : area.minY + 10 + (area.height - 20 - travel) * step
        }
        let y = starts.first { !avoid.contains(CGPoint(x: app.frame.midX, y: $0)) } ?? starts[0]
        let start = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: app.frame.midX, dy: y))
        // Zero-hold drags: a held press scrolls nothing on iOS 27.2 (memory xcuitest-form-scrolling).
        start.press(forDuration: 0, thenDragTo: start.withOffset(CGVector(dx: 0, dy: down ? -travel : travel)), withVelocity: .slow, thenHoldForDuration: 0)
    }
    /// Scrolls the screen until `element` is in view below the navigation bar.
    @MainActor private func reveal(_ element: XCUIElement, _ app: XCUIApplication, down: Bool = true) {
        XCTAssertTrue(element.waitForExistence(timeout: 8), "Missing \(element.identifier)")
        // All of it when it fits between the bars, else enough to tap; the way it lies decides the direction.
        for _ in 0..<10 where shown(element, app).height < min(element.frame.height - 1, app.frame.height - 160) {
            let below = element.frame.maxY > app.frame.maxY - 16, above = shown(element, app).minY > element.frame.minY
            let goDown = below == above ? down : below
            let hidden = goDown ? element.frame.maxY - (app.frame.maxY - 40) : app.frame.minY + 130 - element.frame.minY
            scrollPage(app, down: goDown, by: min(300, max(60, hidden)))
        }
    }
    /// Brings a timeline cell into view: down the screen, then along the row.
    @MainActor private func cell(_ number: String, _ app: XCUIApplication) -> XCUIElement {
        let cell = app.buttons["timelineCell-\(number)"]
        let row = app.descendants(matching: .any)["whereIReadTimeline"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        // The whole row on screen first, so a sideways drag lands on it.
        reveal(row, app, down: row.frame.midY > app.frame.midY)
        // All of the cell, inside the row too (the row starts in from the screen's edge): at the
        // largest text a cell is wider than a nudge brings in.
        func outside() -> CGFloat { max(0, row.frame.minX - cell.frame.minX) + max(0, cell.frame.maxX - row.frame.maxX) }
        for _ in 0..<8 where shown(cell, app).width < cell.frame.width - 1 || outside() > 0.5 {
            let left = cell.frame.midX < app.frame.midX, seen = shown(cell, app).width
            let distance = seen > 0 ? min(180, max(cell.frame.width - seen, outside()) + 24) : 180
            let from = row.coordinate(withNormalizedOffset: CGVector(dx: left ? 0.2 : 0.8, dy: 0.4))
            from.press(forDuration: 0, thenDragTo: from.withOffset(CGVector(dx: left ? distance : -distance, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        return cell
    }
    /// A timeline cell all on screen and inside its row: its outline is drawn inside it, so
    /// nothing of it is cut off.
    @MainActor private func assertWhole(_ cell: XCUIElement, _ app: XCUIApplication, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        let row = app.descendants(matching: .any)["whereIReadTimeline"].firstMatch
        let note = XCTAttachment(string: "\(message)\ncell \(cell.identifier): \(cell.frame); row: \(row.frame)")
        note.name = "Timeline geometry \(message)"; note.lifetime = .keepAlways; add(note)
        XCTAssertGreaterThanOrEqual(cell.frame.minX, row.frame.minX - 0.5, "\(message): starts inside the row", file: file, line: line)
        XCTAssertLessThanOrEqual(cell.frame.maxX, row.frame.maxX + 0.5, "\(message): ends inside the row", file: file, line: line)
        assertShown(cell, app, message, file: file, line: line)
    }
    /// Chooses a place from the Places list.
    @MainActor private func selectPlace(_ title: String, _ app: XCUIApplication) {
        let list = app.descendants(matching: .any)["whereIReadPlacesList"].firstMatch
        let row = app.buttons["placeRow-\(title)"]
        reveal(list, app, down: false)
        if !row.exists { list.buttons.firstMatch.leafTapVisible(in: app) }
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        reveal(row, app)
        row.leafTapVisible(in: app)
        XCTAssertTrue(app.staticTexts["\(title) selected"].waitForExistence(timeout: 5))
    }
    @MainActor private func wait(_ element: XCUIElement, label: String, timeout: TimeInterval = 5) -> Bool {
        let match = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", label), object: element)
        return XCTWaiter.wait(for: [match], timeout: timeout) == .completed
    }
    @MainActor private func openVisit(_ text: String, _ app: XCUIApplication) {
        let row = visitRow(text, app)
        reveal(row, app)
        row.leafTapVisible(in: app)
        XCTAssertTrue(app.descendants(matching: .any)["visitDetail"].firstMatch.waitForExistence(timeout: 5))
    }
    @MainActor private func closeVisit(_ app: XCUIApplication) {
        let detail = app.descendants(matching: .any)["visitDetail"].firstMatch
        // A sheet scrolled down (the largest text) first scrolls back to its top, then goes.
        for _ in 0..<4 where detail.exists {
            let top = detail.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.02))
            top.press(forDuration: 0, thenDragTo: top.withOffset(CGVector(dx: 0, dy: 600)), withVelocity: .fast, thenHoldForDuration: 0)
            _ = detail.waitForNonExistence(timeout: 2)
        }
        XCTAssertTrue(detail.waitForNonExistence(timeout: 5))
    }
    @MainActor private func preview(_ app: XCUIApplication, pdf: Bool = false) {
        let action = app.buttons["visitPreview"]
        reveal(action, app)
        action.leafTapVisible(in: app)
        let book = app.descendants(matching: .any)["placePreviewBook"].firstMatch
        XCTAssertTrue(book.waitForExistence(timeout: 15), "The preview shows the book")
        if !pdf {
            XCTAssertTrue(app.staticTexts["Opening your book…"].waitForNonExistence(timeout: 60))
            XCTAssertTrue(app.webViews.firstMatch.staticTexts.firstMatch.waitForExistence(timeout: 10), "The passage is on the page")
        }
        XCTAssertFalse(app.descendants(matching: .any)["placePreviewUnavailable"].exists)
        XCTAssertTrue(app.buttons["placePreviewReadFromHere"].exists)
        XCTAssertTrue(app.staticTexts["Previewing doesn't move your place."].exists)
    }

    @MainActor func testAChapterLightsItsPlacesAPlaceItsChaptersAndAPreviewChangesNothing() {
        continueAfterFailure = false
        let app = launch()
        XCTAssertTrue(app.buttons["featuredBook"].label.contains("64% read"))
        openFromShelf("Night Ferry", app)
        XCTAssertTrue(header(app).contains("Night Ferry"), header(app))
        XCTAssertTrue(header(app).contains("3 places · 7 visits"), header(app))
        XCTAssertTrue(app.descendants(matching: .any)["readingMapPin-Kyoto"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["readingMapPin-Home"].firstMatch.exists)
        XCTAssertEqual(visitRows(app).count, 7)
        capture("Where I read, Night Ferry")
        let current = cell("9", app)
        XCTAssertTrue(current.label.contains("you are here"), current.label)
        XCTAssertTrue(current.label.contains("mapped"), current.label)
        XCTAssertTrue(cell("7", app).label.contains("no reading record"), cell("7", app).label)

        // A chapter lights its places: chapter 4 was read in Kyoto, and on the train with no place.
        let four = cell("4", app)
        XCTAssertTrue(four.label.hasPrefix("Chapter 4, 3 visits, mapped"), four.label)
        four.leafTapVisible(in: app)
        XCTAssertTrue(app.staticTexts["Chapter 4 selected"].waitForExistence(timeout: 5))
        XCTAssertTrue(four.isSelected)
        XCTAssertTrue(visitRow("Café by the river", app).exists)
        XCTAssertTrue(visitRow("Train to Osaka", app).exists)
        XCTAssertTrue(visitRow("no place", app).exists, "The train ride says it has no place: \(visitRows(app))")
        XCTAssertFalse(visitRow("Tokyo", app).exists, "Tokyo was chapter 3: \(visitRows(app))")
        let cafe = visitRow("Café by the river", app).label
        XCTAssertTrue(cafe.contains("Kyoto") && cafe.contains("Chapter 4, 31–35%") && cafe.contains("Read") && cafe.contains("2 highlights"), cafe)
        // Where the place is in the world: Kyoto's region is Kyoto, so the country alone.
        XCTAssertTrue(cafe.contains("Kyoto · Japan"), cafe)
        capture("Where I read, chapter 4 selected")

        // A place lights its chapters, chosen from the Places list (the map's VoiceOver alternative).
        let list = app.descendants(matching: .any)["whereIReadPlacesList"].firstMatch
        reveal(list, app, down: false)
        list.buttons.firstMatch.leafTapVisible(in: app)
        let kyotoRow = app.buttons["placeRow-Kyoto"]
        XCTAssertTrue(kyotoRow.waitForExistence(timeout: 5))
        XCTAssertTrue(kyotoRow.label.contains("Ch. 4"), kyotoRow.label)
        XCTAssertTrue(kyotoRow.label.contains("Japan"), kyotoRow.label)
        let homeRow = app.buttons["placeRow-Home"]
        XCTAssertTrue(homeRow.label.contains("Portland, Oregon, United States"), homeRow.label)
        kyotoRow.leafTapVisible(in: app)
        XCTAssertTrue(app.staticTexts["Kyoto selected"].waitForExistence(timeout: 5))
        XCTAssertTrue(kyotoRow.isSelected)
        XCTAssertTrue(cell("4", app).label.contains("read at the selected place"), cell("4", app).label)
        XCTAssertFalse(cell("9", app).label.contains("read at the selected place"))
        XCTAssertEqual(visitRows(app).count, 2, "The café and the hotel: \(visitRows(app))")
        XCTAssertTrue(visitRow("Hotel", app).exists)
        capture("Where I read, Kyoto selected")

        // The visit, its preview, and back to the same selection.
        openVisit("Café by the river", app)
        XCTAssertTrue(app.staticTexts["Café by the river"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["visitTile-Highlights"].firstMatch.label.contains("2"))
        XCTAssertEqual(app.buttons.matching(identifier: "visitHighlight").count, 2, "Both highlights made here")
        XCTAssertTrue(app.buttons["visitActions"].exists)
        capture("Visit detail, café")
        preview(app)
        capture("Preview passage, café")
        app.buttons["closePlacePreview"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["visitDetail"].firstMatch.waitForExistence(timeout: 5), "Close returns to the visit")
        closeVisit(app)
        XCTAssertTrue(app.staticTexts["Kyoto selected"].exists, "The same selection after the preview")

        // Exploring changed nothing: Continue reading is still at 64 % in chapter 9.
        app.buttons["closeWhereIRead"].tap()
        XCTAssertTrue(screen(app).waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["featuredBook"].label.contains("Night Ferry"), app.buttons["featuredBook"].label)
        XCTAssertTrue(app.buttons["featuredBook"].label.contains("64% read"), app.buttons["featuredBook"].label)

        // Read from here opens the book at the visit, with the way back to the saved place.
        openFromShelf("Night Ferry", app)
        openVisit("Café by the river", app)
        app.buttons["visitReadFromHere"].leafTapVisible(in: app)
        let surface = app.webViews["bookWebView"]
        XCTAssertTrue(surface.waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["Opening your book…"].waitForNonExistence(timeout: 60))
        let back = app.buttons["returnToReading"]
        XCTAssertTrue(back.waitForExistence(timeout: 10), "Read from here offers the way back")
        XCTAssertTrue(back.label.contains("64%"), back.label)
        if !app.buttons["closeBook"].exists { surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
        XCTAssertTrue(app.staticTexts["readerChapterTitle"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["readerChapterTitle"].label, "Chapter 4")
        capture("Read from here, chapter 4 with Back")
    }

    @MainActor func testVisitActionsRenameTheAreaAndDeleteOnlyTheSelectedVisit() {
        continueAfterFailure = false
        let app = launch()
        openFromShelf("Night Ferry", app)
        openVisit("Café by the river", app)
        let actions = app.buttons["visitActions"]
        XCTAssertTrue(actions.waitForExistence(timeout: 5))
        actions.tap()
        app.buttons["Rename place"].tap()
        let name = app.textFields["readingPlacePersonalName"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertEqual(name.value as? String, "Café by the river")
        name.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.5)).tap()
        name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "Café by the river".count) + "Oak Bench")
        app.buttons["saveReadingPlaceName"].tap()
        XCTAssertTrue(app.staticTexts["Oak Bench"].waitForExistence(timeout: 5))
        capture("Renamed café in visit detail")

        actions.tap()
        app.buttons["Delete this visit"].tap()
        let confirm = app.buttons["Delete visit"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(actions.waitForNonExistence(timeout: 5))
        XCTAssertFalse(visitRow("Oak Bench", app).exists)
        XCTAssertTrue(visitRow("Hotel", app).exists)
        XCTAssertTrue(header(app).contains("6 visits"), header(app))
        capture("Delete visit leaves the other Kyoto visit")

        let bookActions = app.buttons["bookReadingPlacesActions"]
        XCTAssertTrue(bookActions.waitForExistence(timeout: 5))
        bookActions.tap()
        app.buttons["Delete this book’s reading places"].tap()
        app.buttons["Delete reading places"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["whereIReadEmpty"].firstMatch.waitForExistence(timeout: 5))
        app.buttons["closeWhereIRead"].tap()
        XCTAssertTrue(app.buttons["featuredBook"].waitForExistence(timeout: 6))
    }

    /// One of the café's two highlights was removed on another device: the visit's row, its tile and
    /// its list, and the Library's place sheet, all count the one the book still has.
    @MainActor func testAHighlightRemovedElsewhereIsCountedNowhere() {
        continueAfterFailure = false
        let app = launch(removedHighlight: true)
        openFromShelf("Night Ferry", app)
        let row = visitRow("Café by the river", app)
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("1 highlight") && !row.label.contains("highlights"), row.label)
        openVisit("Café by the river", app)
        let tile = app.descendants(matching: .any)["visitTile-Highlights"].firstMatch
        XCTAssertTrue(tile.label.contains("1"), tile.label)
        XCTAssertEqual(app.buttons.matching(identifier: "visitHighlight").count, 1)
        XCTAssertFalse(app.staticTexts["visitHighlightsUnavailable"].exists)
        capture("Visit detail, one of two highlights removed elsewhere")
        closeVisit(app)
        app.buttons["closeWhereIRead"].tap()
        XCTAssertTrue(screen(app).waitForNonExistence(timeout: 5))

        app.buttons["openReadingPlaces"].firstMatch.leafTapVisible(in: app)
        // From the list: on a narrow phone Tokyo's pin lies over Kyoto's.
        let list = app.buttons["Places list"]
        XCTAssertTrue(list.waitForExistence(timeout: 8))
        list.tap()
        app.buttons["readingPlacesRow-area:fixture-kyoto-cafe"].leafTapVisible(in: app)
        let book = app.buttons["readingPlaceBook-Night Ferry"]
        XCTAssertTrue(book.waitForExistence(timeout: 6))
        let value = book.value as? String ?? ""
        XCTAssertTrue(value.contains("1 highlight") && !value.contains("highlights"), value)
        capture("Café sheet, one of two highlights removed elsewhere")
    }

    /// The map's buttons and scale are in the phone's language on both maps: the Library's, which
    /// used to say "Zoom in" and "km" whatever the language, and the book's.
    @MainActor func testBothMapsNameTheirButtonsAndScaleInSimplifiedAndTraditionalChinese() {
        for traditional in [false, true] {
            let name = traditional ? "Traditional Chinese" : "Simplified Chinese"
            let app = launch(chinese: true, traditional: traditional)
            func check(_ map: String) {
                XCTAssertTrue(app.buttons["readingMapZoomIn"].waitForExistence(timeout: 8), "\(map), \(name)")
                XCTAssertEqual(app.buttons["readingMapZoomIn"].label, "放大", map)
                XCTAssertEqual(app.buttons["readingMapZoomOut"].label, traditional ? "縮小" : "缩小", map)
                XCTAssertEqual(app.buttons["readingMapFit"].label, traditional ? "顯示所有地點" : "显示所有地点", map)
                let scale = app.descendants(matching: .any)["readingMapScale"].firstMatch
                XCTAssertEqual(scale.label, traditional ? "地圖比例尺" : "地图比例尺", map)
                XCTAssertTrue((scale.value as? String ?? "").hasSuffix("公里"), "\(map), \(name): \(String(describing: scale.value))")
                capture("\(map), \(name)")
            }
            app.buttons["openReadingPlaces"].firstMatch.leafTapVisible(in: app)
            check("The Library's map")
            // Metres, when the map is close enough.
            let scale = app.descendants(matching: .any)["readingMapScale"].firstMatch
            for _ in 0..<16 where (scale.value as? String ?? "").hasSuffix("公里") { app.buttons["readingMapZoomIn"].tap(); Thread.sleep(forTimeInterval: 0.7) }
            XCTAssertTrue((scale.value as? String ?? "").hasSuffix(traditional ? "公尺" : "米"), "\(name): \(String(describing: scale.value))")
            app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
            XCTAssertTrue(app.buttons["featuredBook"].waitForExistence(timeout: 8))
            openFromShelf("Night Ferry", app)
            check("The book's map")
            app.terminate()
        }
    }

    /// About this book → Where I read for the PDF, also once it is finished: pages in bands, pp. 48–51.
    @MainActor func testAFinishedPDFFromAboutShowsPagesAndPreviewsTheCafePages() {
        continueAfterFailure = false
        let app = launch()
        menu("Garden Notes", app)
        app.buttons["About this book"].tap()
        let finished = app.buttons["aboutFinished"]
        for _ in 0..<3 where !finished.waitForExistence(timeout: 3) { app.swipeUp() }
        finished.leafTapVisible(in: app)
        XCTAssertTrue(wait(finished, label: "Mark as unfinished"), finished.label)
        let entry = app.buttons["aboutWhereIRead"]
        reveal(entry, app)
        entry.leafTapVisible(in: app)
        XCTAssertTrue(screen(app).waitForExistence(timeout: 10))
        XCTAssertTrue(header(app).contains("1 place · 2 visits"), header(app))
        XCTAssertTrue(header(app).contains("Finished"), header(app))
        let pin = app.descendants(matching: .any)["readingMapPin-Kyoto"].firstMatch
        XCTAssertTrue(pin.waitForExistence(timeout: 5))
        XCTAssertTrue(pin.label.contains("pp. 48–51, pp. 60–72 · 2 visits"), "The pin names the pages read there: \(pin.label)")
        let cafe = visitRow("pp. 48–51", app)
        XCTAssertTrue(cafe.waitForExistence(timeout: 5))
        XCTAssertTrue(cafe.label.contains("Café by the river") && cafe.label.contains("1 highlight"), cafe.label)
        XCTAssertTrue(visitRow("pp. 60–72", app).label.contains("Train"))
        let band = cell("49", app)
        XCTAssertTrue(band.label.hasPrefix("Pages 49 to 52, 1 visit, mapped"), band.label)
        capture("Where I read, Garden Notes from About")
        openVisit("pp. 48–51", app)
        preview(app, pdf: true)
        capture("Preview passage, Garden Notes pages 48 to 51")
        app.buttons["closePlacePreview"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["visitDetail"].firstMatch.waitForExistence(timeout: 5))
    }

    @MainActor func testPreviewSelectionInEPUB() { verifyPreviewSelection(pdf: false) }
    @MainActor func testPreviewSelectionInPDF() { verifyPreviewSelection(pdf: true) }

    @MainActor private func verifyPreviewSelection(pdf: Bool) {
        continueAfterFailure = false
        let app = launch(theme: pdf ? "paper" : "night")
        let title = pdf ? "Garden Notes" : "Night Ferry"
        let visit = pdf ? "pp. 48–51" : "Café by the river"
        let savedPosition = shelfButton(title, app).label
        openFromShelf(title, app)
        openVisit(visit, app)
        let highlights = app.buttons.matching(identifier: "visitHighlight").count
        XCTAssertGreaterThan(highlights, 0)
        preview(app, pdf: pdf)
        let menu = app.scrollViews["expandedSelectionMenu"]
        let copy = menu.buttons["selection-copy"]
        let surface = pdf ? app.descendants(matching: .any)["placePreviewBook"].firstMatch : app.webViews.firstMatch
        XCTAssertTrue(surface.waitForExistence(timeout: 10))
        for y in (pdf ? [0.113, 0.15, 0.19, 0.228] : [0.12, 0.21, 0.32, 0.42]) where !copy.exists {
            surface.coordinate(withNormalizedOffset: CGVector(dx: 0.17, dy: y)).press(forDuration: 1.15)
            _ = copy.waitForExistence(timeout: 2)
        }
        XCTAssertTrue(copy.waitForExistence(timeout: 5))
        let lookup = menu.buttons["selection-lookup"]
        XCTAssertTrue(lookup.exists)
        for identifier in ["ask", "listen", "translate", "highlight", "note", "voiceNote", "earlier-mentions"] {
            XCTAssertFalse(menu.buttons["selection-\(identifier)"].exists)
        }
        capture("\(title) preview selection")
        lookup.tap()
        let done = app.buttons["Done"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 8))
        done.tap()
        XCTAssertTrue(copy.waitForExistence(timeout: 5))
        let selected = menu.value as? String ?? ""
        XCTAssertFalse(selected.isEmpty)
        copy.tap()
        XCTAssertTrue(copy.waitForNonExistence(timeout: 5))
        app.buttons["closePlacePreview"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["visitDetail"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(identifier: "visitHighlight").count, highlights)
        closeVisit(app)
        app.buttons["closeWhereIRead"].tap()
        XCTAssertTrue(screen(app).waitForNonExistence(timeout: 5))
        XCTAssertTrue(shelfButton(title, app).waitForExistence(timeout: 5))
        XCTAssertEqual(shelfButton(title, app).label, savedPosition)
        let search = app.textFields["librarySearch"]
        let libraryScroll = app.scrollViews.firstMatch
        for _ in 0..<8 where visibleFrame(of: search, in: app).height < 20 {
            if search.exists, search.frame.midY < app.frame.midY { libraryScroll.swipeDown() }
            else { libraryScroll.swipeUp() }
        }
        search.leafTapVisible(in: app)
        search.press(forDuration: 1.2)
        let paste = app.menuItems["Paste"].exists ? app.menuItems["Paste"] : app.buttons["Paste"]
        XCTAssertTrue(paste.waitForExistence(timeout: 5))
        paste.tap()
        XCTAssertEqual(search.value as? String, selected, "Copy preserves the native selection in a read-only preview")
    }

    @MainActor func testLockedPDFPreviewOffersTheUnlockScreenInTheBook() {
        continueAfterFailure = false
        let app = launch(largestText: true, lockedPDF: true)
        openFromShelf("Garden Notes", app)
        openVisit("pp. 48–51", app)
        preview(app, pdf: true)
        XCTAssertTrue(app.staticTexts["This PDF is locked"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Open the book to enter its password."].exists)
        XCTAssertFalse(app.secureTextFields["PDF password"].exists)
        capture("Locked PDF passage preview, largest type")
        let open = app.buttons["placePreviewReadFromHere"]
        XCTAssertEqual(open.label, "Open Garden Notes")
        open.tap()
        XCTAssertTrue(app.secureTextFields["PDF password"].waitForExistence(timeout: 10))
        capture("Locked PDF opened in the reader")
    }

    /// The system language set to Chinese, with Chinese place names: locale dates, the map's own
    /// Chinese, and the same selection by touch.
    @MainActor func testChinesePlaceNamesAndDates() {
        continueAfterFailure = false
        let app = launch(chinese: true)
        openFromShelf("Night Ferry", app)
        XCTAssertTrue(header(app).contains("3 places · 7 visits"), header(app))
        XCTAssertTrue(app.descendants(matching: .any)["readingMapPin-京都"].firstMatch.waitForExistence(timeout: 5))
        let cafe = visitRow("鸭川边的咖啡馆", app)
        reveal(cafe, app)
        XCTAssertTrue(cafe.label.contains("京都") && cafe.label.contains("11月12日"), cafe.label)
        XCTAssertTrue(cafe.label.contains("日本"), "The country in the system language: \(cafe.label)")
        XCTAssertTrue(visitRow("去大阪的火车", app).exists)
        capture("Where I read, Chinese")
        cell("4", app).leafTapVisible(in: app)
        XCTAssertTrue(app.staticTexts["Chapter 4 selected"].waitForExistence(timeout: 5))
        XCTAssertFalse(visitRow("东京", app).exists)
        openVisit("鸭川边的咖啡馆", app)
        XCTAssertTrue(app.staticTexts["鸭川边的咖啡馆"].exists)
        capture("Visit detail, Chinese")
    }

    /// The largest text in Day and Night, and landscape: nothing cut off, every control reachable.
    @MainActor func testTheLargestTextInDayAndNightAndLandscape() {
        for theme in ["day", "night"] {
            let app = launch(largestText: true, theme: theme)
            openFromShelf("Night Ferry", app)
            XCTAssertTrue(header(app).contains("3 places · 7 visits"), header(app))
            capture("Where I read, largest text, \(theme)")
            // A page drag that starts just above the map scrolls the page; the map keeps its view.
            let map = app.descendants(matching: .any)["whereIReadMap"].firstMatch
            let scale = app.descendants(matching: .any)["readingMapScale"].firstMatch
            let header = app.descendants(matching: .any)["whereIReadHeader"].firstMatch
            let home = app.descendants(matching: .any)["readingMapPin-Home"].firstMatch
            let pinInMap = { CGPoint(x: home.frame.midX - map.frame.minX, y: home.frame.midY - map.frame.minY) }
            let (scaleBefore, headerBefore, pinBefore) = (scale.value as? String, header.frame.minY, pinInMap())
            let edge = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: app.frame.midX, dy: map.frame.minY - 8))
            edge.press(forDuration: 0, thenDragTo: edge.withOffset(CGVector(dx: 0, dy: -150)), withVelocity: .default, thenHoldForDuration: 0)
            XCTAssertLessThan(header.frame.minY, headerBefore - 50, "A drag just above the map scrolls the page, \(theme)")
            XCTAssertEqual(scale.value as? String, scaleBefore, "The map did not zoom, \(theme)")
            XCTAssertEqual(pinInMap().x, pinBefore.x, accuracy: 1, "The map did not pan, \(theme)")
            XCTAssertEqual(pinInMap().y, pinBefore.y, accuracy: 1, "The map did not pan, \(theme)")
            let four = cell("4", app)
            assertShown(four, app, "Chapter 4 is reachable at the largest text, \(theme)")
            four.leafTapVisible(in: app)
            XCTAssertTrue(app.staticTexts["Chapter 4 selected"].waitForExistence(timeout: 5))
            let row = visitRow("Café by the river", app)
            reveal(row, app)
            assertShown(row, app, "The café visit shows at the largest text, \(theme)")
            capture("Where I read, largest text, chapter 4, \(theme)")
            openVisit("Café by the river", app)
            reveal(app.buttons["visitReadFromHere"], app)
            // The visit sheet sits over the tab bar, so the window's edge is the limit here.
            for id in ["visitPreview", "visitReadFromHere"] {
                let frame = app.buttons[id].frame, sheet = app.descendants(matching: .any)["visitDetail"].firstMatch.frame
                XCTAssertGreaterThanOrEqual(frame.minY, sheet.minY - 1, "\(id) is not under the sheet's top, \(theme)")
                XCTAssertLessThanOrEqual(frame.maxY, app.frame.maxY - 16, "\(id) is above the home indicator, \(theme)")
            }
            capture("Visit detail, largest text, \(theme)")
            if theme == "night" {
                closeVisit(app)
                setReaderOrientation(.landscapeLeft, app: app)
                XCTAssertTrue(screen(app).waitForExistence(timeout: 5))
                let map = app.descendants(matching: .any)["whereIReadMap"].firstMatch
                reveal(map, app, down: false)
                capture("Where I read, landscape, \(theme)")
                let nine = cell("9", app)
                assertShown(nine, app, "The timeline is reachable in landscape")
                capture("Where I read, landscape timeline, \(theme)")
                setReaderOrientation(.portrait, app: app)
            }
            app.terminate()
        }
    }

    /// Reading far from towns, in a journal 1.85 left unnamed: opening it names the settlement, the
    /// park with its settlement, and "Near" the closest town, with region and country; a name the
    /// reader gave stays and the open ocean has none. The share card offers only the real town.
    @MainActor private func checkRemotePlaces(size: String? = nil, theme: String, chinese: Bool = false, traditional: Bool = false) {
        continueAfterFailure = false
        let name = "\(chinese ? traditional ? "Traditional Chinese" : "Simplified Chinese" : "English"), \(size == nil ? "default" : "largest"), \(theme)"
        let app = launch(chinese: chinese, textSize: size, theme: theme, remote: true, traditional: traditional)
        openFromShelf("Night Ferry", app)
        XCTAssertTrue(header(app).contains("6 places · 6 visits"), "\(name): \(header(app))")
        capture("Remote places, \(name)")
        let rows = !chinese ? ["Near Alice Springs · Northern Territory, Australia", "Furnace Creek, Death Valley National Park · California, United States",
                               "Birdsville · Queensland, Australia", "Desert camp", "Unnamed place"]
            : traditional ? ["愛麗斯泉附近 · 澳洲北領地", "Desert camp"]
            : ["艾丽斯斯普林斯附近 · 澳大利亚北领地", "死亡谷国家公园弗尼斯克里克 · 美国加利福尼亚州", "Desert camp"]
        for text in rows {
            let row = visitRow(text, app)
            reveal(row, app)
            // At the largest text a row can be taller than the space between the bars.
            let visible = shown(row, app)
            XCTAssertEqual(visible.width, row.frame.width, accuracy: 1, "\(text), \(name) (clipped horizontally)")
            XCTAssertGreaterThanOrEqual(visible.height, min(row.frame.height - 1, app.frame.height - 160), "\(text), \(name) (clipped vertically)")
            if size != nil { capture("Remote visit row, \(text), \(name)") } else {
                XCTAssertLessThan(emptyBelowText(row.screenshot().image), 28, "\(text), \(name): a line was cut short and left its room empty")
            }
        }
        capture("Remote visits, \(name)")
        openVisit(rows[0], app)
        let title = rows[0].components(separatedBy: " · ")
        XCTAssertTrue(app.staticTexts[title[0]].exists, name)
        // The heading's own element carries the identifier too.
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "identifier == 'visitWhere' AND label == %@", title[1])).firstMatch.exists, name)
        capture("Remote visit, \(name)")
        closeVisit(app)
        guard size == nil else { app.terminate(); return }
        openVisit("Desert camp", app)
        capture("Remote named visit, \(name)")
        closeVisit(app)

        // The book's own list of places, then every caption of Play journey.
        let list = app.descendants(matching: .any)["whereIReadPlacesList"].firstMatch
        reveal(list, app, down: false)
        list.buttons.firstMatch.leafTapVisible(in: app)
        let last = app.buttons["placeRow-Desert camp"]
        XCTAssertTrue(last.waitForExistence(timeout: 5), name)
        reveal(last, app)
        capture("Remote places opened, \(name)")
        let play = app.buttons["playJourney"]
        reveal(play, app, down: false)
        play.leafTapVisible(in: app)
        XCTAssertTrue(app.buttons["journeyPlayPause"].waitForExistence(timeout: 5), name)
        app.buttons["journeyPlayPause"].tap()
        let caption = app.descendants(matching: .any)["journeyCaption"].firstMatch
        // Leaf has the player's words in Simplified Chinese too; a Traditional Chinese phone reads English.
        func counter(_ index: Int) -> String { chinese && !traditional ? "第 \(index) 条，共 6 条" : "Visit \(index) of 6." }
        for _ in 0..<5 where !caption.label.hasPrefix(counter(1)) { app.buttons["journeyPrevious"].tap() }
        for index in 1...6 {
            XCTAssertTrue(wait(caption, label: counter(index)), "\(name): \(caption.label)")
            capture("Remote journey \(index), \(name)")
            if index < 6 { app.buttons["journeyNext"].tap() }
        }
        app.buttons["journeyClose"].tap()
        guard !chinese else { app.terminate(); return }
        let share = app.buttons["bookJourneyShare"]
        reveal(share, app, down: false)
        share.leafTapVisible(in: app)
        XCTAssertTrue(app.buttons["bookJourneyShareImage"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.buttons.matching(identifier: "bookJourneyCity").allElementsBoundByIndex.map(\.label), ["Kyoto"], "Only the town is offered")
        capture("Share card offers only the town, \(name)")
        app.terminate()
    }
    @MainActor func testRemotePlacesInDay() { checkRemotePlaces(theme: "day") }
    @MainActor func testRemotePlacesAtTheLargestTextInNight() { checkRemotePlaces(size: "UICTContentSizeCategoryAccessibilityXXXL", theme: "night") }
    @MainActor func testRemotePlacesInSimplifiedChinese() { checkRemotePlaces(theme: "day", chinese: true) }
    @MainActor func testRemotePlacesInTraditionalChinese() { checkRemotePlaces(theme: "night", chinese: true, traditional: true) }

    /// The owner's book on 1.64.0 (screenshot of 2026-12-11, default text size): one chapter,
    /// opened again and again in Bothell, showed identical visit rows, a tile of "4×" over
    /// a callout of "3 visits", and a tile whose outline was cut off on the left with "you are
    /// here" running past it. The journal merges when it opens; the tile, its outline and its
    /// words stay inside the cell; every count is the rows shown.
    @MainActor func testTheOwnersBothellBookIsOneVisitAndItsTileShowsWhole() {
        let sizes: [(String?, String, String)] = [(nil, "day", "default"), (nil, "night", "default"),
                                                  ("UICTContentSizeCategoryXXL", "day", "xxLarge"),
                                                  ("UICTContentSizeCategoryAccessibilityXXXL", "night", "largest")]
        for (size, theme, sizeName) in sizes {
            let name = "\(sizeName), \(theme)"
            let app = launch(textSize: size, theme: theme, bothell: true)
            openFromShelf("Night Ferry", app)
            XCTAssertTrue(header(app).contains("1 place · 1 visit"), "\(name): \(header(app))")
            XCTAssertEqual(visitRows(app).count, 1, "One Bothell visit, with the last page: \(visitRows(app))")
            XCTAssertEqual(visitRows(app).filter { $0.contains("Bothell") }.count, 1, visitRows(app).joined(separator: " | "))
            let tile = cell("1", app)
            XCTAssertTrue(tile.label.hasPrefix("Chapter 1, 1 visit, mapped"), tile.label)
            XCTAssertTrue(tile.label.contains("you are here"), tile.label)
            assertWhole(tile, app, "The chapter tile, \(name)")
            capture("Bothell, tile, \(name)")

            // Bothell selected, as in the screenshot: the tile is ringed and counts its one visit.
            selectPlace("Bothell", app)
            XCTAssertTrue(app.buttons["placeRow-Bothell"].label.contains("Ch. 1 · 1 visit"), app.buttons["placeRow-Bothell"].label)
            XCTAssertEqual(visitRows(app).count, 1, visitRows(app).joined(separator: " | "))
            let ringed = cell("1", app)
            XCTAssertTrue(ringed.label.hasPrefix("Chapter 1, 1 visit, mapped"), ringed.label)
            XCTAssertTrue(ringed.label.contains("read at the selected place"), ringed.label)
            assertWhole(ringed, app, "The ringed tile, \(name)")
            capture("Bothell selected, tile ringed, \(name)")

            // The chapter selected: its outline, and its one row.
            ringed.leafTapVisible(in: app)
            XCTAssertTrue(app.staticTexts["Chapter 1 selected"].waitForExistence(timeout: 5))
            let selected = cell("1", app)
            XCTAssertTrue(selected.isSelected)
            XCTAssertTrue(selected.label.hasPrefix("Chapter 1, 1 visit"), selected.label)
            XCTAssertEqual(visitRows(app).count, 1)
            assertWhole(selected, app, "The selected tile, \(name)")
            capture("Bothell, chapter 1 selected, \(name)")
            app.terminate()
        }
    }

    /// The owner's book on 1.64.1 (2026-12-11, default text size): three Bothell rows of
    /// "Dec 11 · Ch. 1, 0%" because one fix drifted two kilometres, into an area that does not
    /// touch the others, still in Bothell. One visit per book, place (as its pin shows it), day
    /// and mode, with the pages read after the last fix: header, tile, callout and rows all say 1. Settings › Diagnostics says what the journal
    /// folded when it opened, and that nothing at one place on one day stayed apart.
    @MainActor func testDriftedBothellFixesAreOneVisitAndDiagnosticsSaySo() {
        let app = launch(bothell: true)
        app.selectTab("Settings")
        let link = app.buttons["placesKeptApartSettings"]
        revealSettingsRow(link, app: app)
        link.tap()
        XCTAssertTrue(app.staticTexts["keptApartNone"].waitForExistence(timeout: 5))
        let folded = app.descendants(matching: .any)["keptApartFolded"].firstMatch
        XCTAssertTrue(folded.label.contains("7") || (folded.value as? String)?.contains("7") == true, "Eight visits folded into one: \(folded.label)")
        capture("Diagnostics, visits kept apart")
        app.selectTab("Library")
        openFromShelf("Night Ferry", app)
        XCTAssertTrue(header(app).contains("1 place · 1 visit"), header(app))
        XCTAssertEqual(visitRows(app).count, 1, visitRows(app).joined(separator: " | "))
        XCTAssertEqual(visitRows(app).filter { $0.contains("Bothell") }.count, 1, visitRows(app).joined(separator: " | "))
        XCTAssertTrue(cell("1", app).label.hasPrefix("Chapter 1, 1 visit, mapped"), cell("1", app).label)
        capture("Bothell, one visit")
        selectPlace("Bothell", app)
        XCTAssertTrue(app.buttons["placeRow-Bothell"].label.contains("1 visit"), app.buttons["placeRow-Bothell"].label)
        XCTAssertEqual(visitRows(app).count, 1, visitRows(app).joined(separator: " | "))
        capture("Bothell selected, one visit")
    }

    /// A long row (on the Pro Max): its first and last tiles whole with the row scrolled to
    /// either end, selected and ringed, and "you are here" under chapter 9.
    @MainActor func testALongRowShowsItsEndTilesWholeAtEitherEnd() {
        let app = launch()
        openFromShelf("Night Ferry", app)
        let first = cell("1", app)
        assertWhole(first, app, "Chapter 1 at the start of the row")
        first.leafTapVisible(in: app)
        XCTAssertTrue(app.staticTexts["Chapter 1 selected"].waitForExistence(timeout: 5))
        assertWhole(cell("1", app), app, "Chapter 1 selected")
        capture("Long row, chapter 1 selected")
        let last = cell("12", app)
        assertWhole(last, app, "Chapter 12 at the end of the row")
        last.leafTapVisible(in: app)
        XCTAssertTrue(app.staticTexts["Chapter 12 selected"].waitForExistence(timeout: 5))
        assertWhole(cell("12", app), app, "Chapter 12 selected")
        capture("Long row, chapter 12 selected")
        let here = cell("9", app)
        assertWhole(here, app, "Chapter 9, you are here")
        XCTAssertLessThanOrEqual(cell("8", app).frame.maxX, cell("9", app).frame.minX + 0.5, "Neighbouring cells do not overlap")
        XCTAssertLessThanOrEqual(cell("9", app).frame.maxX, cell("10", app).frame.minX + 0.5, "Neighbouring cells do not overlap")
        capture("Long row, you are here")
        // Kyoto: its tiles are ringed and count the visits made there, the rows shown.
        selectPlace("Kyoto", app)
        XCTAssertEqual(visitRows(app).count, 2)
        let four = cell("4", app)
        XCTAssertTrue(four.label.hasPrefix("Chapter 4, 2 visits, mapped"), four.label)
        assertWhole(four, app, "Chapter 4 ringed for Kyoto")
        capture("Long row, Kyoto selected")
        assertWhole(cell("1", app), app, "Chapter 1, back at the start")
        capture("Long row, back at the start, Kyoto selected")
    }

    /// The owner's memoir on 1.65.2 (2026-12-13): six contents entries of front matter before
    /// Chapter 1, read a little at its start in Bothell, showed "Ch. 7" on the tile, the row and
    /// the place list, and "6%" beside the header's "5% read". Every name is now the book's own
    /// ("Cover", "Ch. 1", "Chapter 1, 5%"), in English and Chinese, at the default and the
    /// largest text; the front matter's tiles say what they are, with no record.
    @MainActor func testAMemoirsFrontMatterIsNamedNotCountedAsChapters() {
        let runs: [(Bool, Bool)] = [(false, false), (false, true), (true, false), (true, true)]
        for (chinese, largest) in runs {
            let name = "\(chinese ? "Chinese" : "English"), \(largest ? "largest" : "default")"
            let (cover, chapter, town) = chinese ? ("封面", "第一章", "博塞尔") : ("Cover", "Chapter 1", "Bothell")
            let short = chinese ? "第一章" : "Ch. 1"
            let app = launch(chinese: chinese, largestText: largest, frontMatter: true)
            openFromShelf("Night Ferry", app)
            XCTAssertTrue(header(app).contains("1 place · 1 visit"), "\(name): \(header(app))")
            XCTAssertTrue(header(app).contains("5% read"), "\(name): \(header(app))")
            let rows = visitRows(app)
            XCTAssertEqual(rows.count, 1, rows.joined(separator: " | "))
            XCTAssertTrue(rows.first?.contains("\(chapter), 5%") == true, "\(name): the reader's chapter and percent: \(rows)")
            XCTAssertFalse(rows.first?.contains("Ch. 7") == true, "\(name): \(rows)")
            capture("Front matter, \(name)")
            let read = cell("7", app)
            XCTAssertTrue(read.label.hasPrefix("\(chapter), 1 visit, mapped"), "\(name): \(read.label)")
            XCTAssertTrue(read.label.contains("you are here"), read.label)
            assertWhole(read, app, "Chapter 1's tile, \(name)")
            capture("Front matter, Chapter 1's tile, \(name)")
            let first = cell("1", app)
            XCTAssertTrue(first.label.hasPrefix("\(cover), no reading record"), "\(name): \(first.label)")
            assertWhole(first, app, "The cover's tile, \(name)")
            capture("Front matter, the cover's tile, \(name)")
            first.leafTapVisible(in: app)
            XCTAssertTrue(app.staticTexts["\(cover) selected"].waitForExistence(timeout: 5), name)
            XCTAssertEqual(visitRows(app).count, 0, "Nothing was read in the front matter")
            app.buttons["whereIReadShowAll"].tap()
            selectPlace(town, app)
            let place = app.buttons["placeRow-\(town)"]
            XCTAssertTrue(place.label.contains("\(short) · 1 visit"), "\(name): \(place.label)")
            capture("Front matter, \(town) selected, \(name)")
            app.terminate()
        }
    }
}
