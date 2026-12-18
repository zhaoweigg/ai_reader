import XCTest
import UIKit

final class ZLibraryUITests: XCTestCase {
    @MainActor private func launch(feedFailure: Bool = false, details: String? = nil, sceneGeometry: Bool = false, recommendations: String? = nil, shelf: Bool = false, threeColumnGrid: Bool = false, thumbnails: Bool = false, asyncDetails: Bool = false, summary: String? = nil, slowDownload: Bool = false) -> XCUIApplication {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication();app.launchArguments = ["--ui-testing"]
        app.launchEnvironment["LEAF_UI_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["LEAF_UI_ZLIB_MOCK"] = "1";app.launchEnvironment["LEAF_UI_CHAT_MOCK"] = "1"
        if feedFailure { app.launchEnvironment["LEAF_UI_ZLIB_FEED_FAILURE"] = "1" }
        if let details { app.launchEnvironment["LEAF_UI_ZLIB_DETAILS"] = details }
        if sceneGeometry { app.launchEnvironment["LEAF_UI_SCENE_GEOMETRY_FIXTURE"] = "1" }
        if let recommendations { app.launchEnvironment["LEAF_UI_ZLIB_RECOMMENDATIONS_" + recommendations.uppercased()] = "1" }
        if shelf { app.launchEnvironment["LEAF_UI_ZLIB_SHELF"] = "1" }
        if threeColumnGrid { app.launchEnvironment["LEAF_UI_ZLIB_GRID"] = "1" }
        if thumbnails { app.launchEnvironment["LEAF_UI_ZLIB_THUMBNAILS"] = "1" }
        if let summary { app.launchEnvironment["LEAF_UI_ZLIB_SUMMARY"] = summary }
        if asyncDetails { app.launchEnvironment["LEAF_UI_ZLIB_ASYNC_DETAILS"] = "1" }
        if slowDownload { app.launchEnvironment["LEAF_UI_ZLIB_SLOW_DOWNLOAD"] = "1" }
        app.launch()
        if sceneGeometry {
            registerSceneGeometryCleanup(app: app)
            setReaderOrientation(.portrait, app: app)
        }
        return app
    }
    @MainActor private func openDiscover(_ app: XCUIApplication) {
        let tab = app.tabBars.buttons["Discover"]
        XCTAssertTrue(tab.waitForExistence(timeout: 10)); tab.leafTapVisible(in: app)
        XCTAssertTrue(tab.isSelected)
    }
    @MainActor private func openSummaryBook(_ app:XCUIApplication) {
        openDiscover(app)
        let book = app.buttons["catalogBook-sample"]
        XCTAssertTrue(book.waitForExistence(timeout:10)); book.leafTapVisible(in: app)
        XCTAssertTrue(app.staticTexts["catalogSummaryHeading"].waitForExistence(timeout:5))
    }
    @MainActor private func revealSummaryControl(_ control:XCUIElement,app:XCUIApplication) {
        let scroll = app.scrollViews["catalogDetailsScroll"]
        // ScrollView's AX frame extends behind the fixed footer. Generic swipes
        // start on that footer in landscape, so drag only within visible text.
        let top = max(scroll.frame.minY,app.navigationBars.firstMatch.frame.maxY) + 8
        let bottom = min(scroll.frame.maxY,app.buttons["catalogAddBook"].frame.minY - 24)
        XCTAssertGreaterThan(bottom - top,50)
        let origin = app.coordinate(withNormalizedOffset:.zero)
        for _ in 0..<16 {
            let rect = control.frame
            if rect.width > 1 && rect.height > 1 && rect.minY >= top && rect.maxY <= bottom { return }
            let upwards = rect.maxY > bottom
            let remaining = upwards ? rect.maxY - bottom : top - rect.minY
            let distance = max(18,min((bottom - top) * 0.6,remaining + 8))
            let startY = upwards ? bottom - 8 : top + 8
            let start = origin.withOffset(CGVector(dx:scroll.frame.midX - app.frame.minX,dy:startY - app.frame.minY))
            let end = start.withOffset(CGVector(dx:0,dy:upwards ? -distance : distance))
            start.press(forDuration:0.05,thenDragTo:end,withVelocity:.slow,thenHoldForDuration:0.15)
        }
        XCTFail("Summary control must be fully reachable above the footer: \(control.frame), visible y \(top)...\(bottom)")
    }
    @MainActor func testBookDescriptionInDay() { verifyBookDescription(theme:"Day") }
    @MainActor func testBookDescriptionInPaper() { verifyBookDescription(theme:"Paper") }
    @MainActor func testBookDescriptionInNight() { verifyBookDescription(theme:"Night") }
    @MainActor private func verifyBookDescription(theme:String) {
        continueAfterFailure = false
        let app = launch(sceneGeometry:true,summary:"long")
        defer { setReaderOrientation(.portrait,app:app); app.terminate() }
        app.tabBars.buttons["Settings"].leafTapVisible(in: app); XCTAssertTrue(app.tabBars.buttons["Settings"].isSelected)
        app.buttons[theme + " theme"].leafTapVisible(in: app)
        openSummaryBook(app)
        let summary = app.staticTexts["catalogBookSummary"], toggle = app.buttons["toggleCatalogSummary"]
        XCTAssertTrue(toggle.waitForExistence(timeout:10)); XCTAssertEqual(toggle.value as? String,"Collapsed")
        XCTAssertTrue(summary.label.hasSuffix("The final passage brings those observations together."))
        let collapsed = summary.frame.height
        XCTAssertLessThanOrEqual(collapsed,app.staticTexts["catalogDetailAuthor"].frame.height * 4.4)
        XCTAssertGreaterThan(summary.frame.minY,app.staticTexts["catalogSummaryHeading"].frame.maxY)
        let cover = app.descendants(matching:.any)["catalogDetailCover"].firstMatch
        // AX includes clipped decorative circles in the placeholder's bounds.
        // Inspect its rendered size in the screenshots instead of that union.
        XCTAssertTrue(cover.exists)
        let footer = app.buttons["catalogAddBook"]
        XCTAssertTrue(footer.isEnabled); XCTAssertTrue(app.frame.contains(footer.frame)); XCTAssertGreaterThanOrEqual(footer.frame.height, 44)
        capture(theme + " compact catalog description portrait")
        toggle.leafTapVisible(in: app)
        expectation(for:NSPredicate { _, _ in summary.frame.height > collapsed + 60 },evaluatedWith:summary); waitForExpectations(timeout:5)
        XCTAssertEqual(toggle.value as? String,"Expanded")
        capture(theme + " expanded catalog description portrait")
        revealSummaryControl(toggle,app:app); toggle.leafTapVisible(in: app)
        expectation(for:NSPredicate { _, _ in abs(summary.frame.height - collapsed) < 2 },evaluatedWith:summary); waitForExpectations(timeout:5)
        setReaderOrientation(.landscapeLeft,app:app)
        revealSummaryControl(toggle,app:app)
        XCTAssertEqual(toggle.value as? String,"Collapsed")
        XCTAssertGreaterThan(app.frame.width,app.frame.height)
        XCTAssertTrue(footer.isEnabled); XCTAssertTrue(app.frame.contains(footer.frame)); XCTAssertGreaterThanOrEqual(footer.frame.height, 44)
        capture(theme + " compact catalog description landscape")
        toggle.leafTapVisible(in: app); XCTAssertEqual(toggle.value as? String,"Expanded")
        revealSummaryControl(toggle,app:app)
        capture(theme + " expanded catalog description landscape")
        toggle.leafTapVisible(in: app); setReaderOrientation(.portrait,app:app)
        app.navigationBars.buttons["Z-Library"].leafTapVisible(in: app)
        XCTAssertTrue(app.buttons["catalogBook-sample"].waitForExistence(timeout:5)); app.buttons["catalogBook-sample"].leafTapVisible(in: app)
        XCTAssertTrue(toggle.waitForExistence(timeout:5)); XCTAssertEqual(toggle.value as? String,"Collapsed")
        XCTAssertTrue(summary.label.hasSuffix("The final passage brings those observations together."))
    }
    @MainActor func testShortAndMissingCatalogDescriptions() {
        continueAfterFailure = false
        for mode in ["short","missing"] {
            let app = launch(summary:mode)
            defer { app.terminate() }
            openSummaryBook(app)
            let text = mode == "short" ? app.staticTexts["catalogBookSummary"] : app.staticTexts["catalogSummaryEmpty"]
            XCTAssertTrue(text.waitForExistence(timeout:10))
            XCTAssertFalse(app.buttons["toggleCatalogSummary"].exists)
            XCTAssertFalse(app.staticTexts["catalogSummaryError"].exists)
            XCTAssertTrue(app.buttons["catalogAddBook"].isEnabled)
            capture("Catalog description " + mode)
        }
    }
    @MainActor func testCatalogDescriptionLoadingAndRetryLeaveEditionUsable() {
        continueAfterFailure = false
        for mode in ["loading","retry"] {
            let app = launch(summary:mode)
            defer { app.terminate() }
            openSummaryBook(app)
            if mode == "loading" {
                XCTAssertTrue(app.descendants(matching:.any)["catalogSummaryLoading"].firstMatch.waitForExistence(timeout:5))
                XCTAssertTrue(app.buttons["catalogAddBook"].isEnabled)
                capture("Catalog description loading with usable edition")
            } else {
                XCTAssertTrue(app.staticTexts["catalogSummaryError"].waitForExistence(timeout:10))
                XCTAssertFalse(app.staticTexts["catalogDetailsError"].exists)
                XCTAssertTrue(app.buttons["catalogAddBook"].isEnabled)
                capture("Catalog description retry keeps add action")
                app.buttons["retryCatalogSummary"].tap()
            }
            XCTAssertTrue(app.buttons["toggleCatalogSummary"].waitForExistence(timeout:15))
            XCTAssertFalse(app.staticTexts["catalogSummaryError"].exists)
            capture("Catalog description " + mode + " resolved")
        }
    }
    @MainActor func testChineseCatalogDescriptionUsesRealLineClamping() {
        continueAfterFailure = false
        let app = launch(summary:"chinese")
        defer { app.terminate() }
        openSummaryBook(app)
        let summary = app.staticTexts["catalogBookSummary"], toggle = app.buttons["toggleCatalogSummary"]
        XCTAssertTrue(toggle.waitForExistence(timeout:10))
        XCTAssertTrue(summary.label.hasSuffix("最后一段将这些观察串联起来。"))
        let collapsed = summary.frame.height
        toggle.tap()
        expectation(for:NSPredicate { _, _ in summary.frame.height > collapsed + 60 },evaluatedWith:summary); waitForExpectations(timeout:5)
        capture("Chinese catalog description expanded")
        revealSummaryControl(toggle,app:app); toggle.tap()
        expectation(for:NSPredicate { _, _ in abs(summary.frame.height - collapsed) < 2 },evaluatedWith:summary); waitForExpectations(timeout:5)
        capture("Chinese catalog description four lines")
    }
    @MainActor func testVisibleBookDetailsLoadInBackgroundAcrossBrowsingSearchingAndRecommendations() {
        continueAfterFailure = false
        let app = launch(sceneGeometry: true, asyncDetails: true)
        openDiscover(app)
        func loaded(_ id: String) -> XCUIElement {
            let card = app.buttons["catalogBook-\(id)"]
            XCTAssertTrue(card.waitForExistence(timeout: 10))
            expectation(for: NSPredicate { _, _ in card.label.contains("EPUB · 1 MB") && card.label.contains("42 ratings") }, evaluatedWith: card)
            waitForExpectations(timeout: 10)
            return card
        }
        let first = loaded("async1")
        XCTAssertTrue(app.staticTexts["zlibraryFeedTitle"].exists, "Details must load while still on the grid")
        capture("Async metadata popular Day portrait")
        let later = app.buttons["catalogBook-async10"]
        for _ in 0..<7 where !later.exists || !app.leafContentViewport.contains(later.frame) { app.leafDragContent(up: true) }
        _ = loaded("async10")
        for _ in 0..<7 where !app.leafContentViewport.contains(first.frame) { app.leafDragContent(up: false) }
        search("background", app: app)
        _ = loaded("async1")
        app.buttons["zlibraryClearSearch"].leafTapVisible(in: app)
        browse("Recommended", app: app)
        app.buttons["connectZLibrary"].leafTapVisible(in: app); app.buttons["zlibraryPreviewConnect"].leafTapVisible(in: app)
        _ = loaded("async1")
        capture("Async metadata recommended Day portrait")
        setReaderOrientation(.landscapeLeft, app: app)
        // A tall cover cannot fit wholly in the short landscape viewport.
        // Reveal the actual metadata, rather than asserting the entire card fits.
        let landscapeCard = app.buttons["catalogBook-async1"]
        func revealMetadata(_ label: XCUIElement) {
            let scroll = app.scrollViews.containing(.textField, identifier: "zlibrarySearchField").firstMatch
            let top = app.navigationBars["Z-Library"].frame.maxY + 8
            let bottom = app.tabBars.firstMatch.frame.minY - 8
            for _ in 0..<8 {
                let frame = label.frame
                if frame.width > 1 && frame.height > 1 && frame.minY >= top && frame.maxY <= bottom { break }
                let up = frame.maxY > bottom
                app.leafDragContent(up: up, in: scroll)
            }
            XCTAssertGreaterThan(label.frame.width, 1)
            XCTAssertGreaterThanOrEqual(label.frame.minY, top)
            XCTAssertLessThanOrEqual(label.frame.maxY, bottom)
        }
        let file = landscapeCard.staticTexts["EPUB · 1 MB"]
        XCTAssertTrue(file.waitForExistence(timeout: 5))
        revealMetadata(file)
        let rating = landscapeCard.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "42 ratings")).firstMatch
        XCTAssertTrue(rating.waitForExistence(timeout: 5))
        revealMetadata(rating)
        _ = loaded("async1")
        capture("Async metadata recommended Day landscape")
        setReaderOrientation(.portrait, app: app)
        app.tabBars.buttons["Settings"].leafTapVisible(in: app); app.buttons["Night theme"].leafTapVisible(in: app)
        openDiscover(app)
        _ = loaded("async1")
        capture("Async metadata Night portrait")
        let selected = app.buttons["catalogBook-async1"]
        revealCatalogElement(selected, app: app); selected.leafTapVisible(in: app)
        let details = app.navigationBars["Book details"]
        XCTAssertTrue(details.waitForExistence(timeout: 8))
        app.scrollViews["catalogDetailsScroll"].swipeUp()
        let score = app.descendants(matching: .any).matching(identifier: "bookRating-zlibrary").firstMatch
        XCTAssertTrue(score.waitForExistence(timeout: 5))
        XCTAssertTrue(score.label.contains("Z-Library, 4.8, 42 ratings"), score.label)
        capture("Background-loaded edition opens with cached details")
        details.buttons["Z-Library"].leafTapVisible(in: app)
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: details); waitForExpectations(timeout: 8)
        _ = loaded("async1")
        app.terminate()
    }
    @MainActor func testBackgroundMetadataFailureKeepsGridUsableAndSelectedDetailsCanRetry() {
        continueAfterFailure = false
        let app = launch(details: "failure", asyncDetails: true)
        openDiscover(app)
        let card = app.buttons["catalogBook-async1"]
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        expectation(for: NSPredicate { _, _ in card.label.contains("Details unavailable") && card.label.contains("Rating unavailable") }, evaluatedWith: card)
        waitForExpectations(timeout: 10)
        XCTAssertFalse(app.staticTexts["Could not load popular books"].exists)
        XCTAssertTrue(app.textFields["zlibrarySearchField"].isEnabled)
        capture("Async metadata failure leaves grid usable")
        revealCatalogElement(card, app: app); card.tap()
        XCTAssertTrue(app.buttons["retryCatalogDetails"].waitForExistence(timeout: 10))
        app.buttons["retryCatalogDetails"].tap()
        XCTAssertTrue(app.buttons["retryCatalogDetails"].waitForExistence(timeout: 10))
        app.terminate()
    }
    @MainActor func testCatalogThumbnailsStayLoadedAcrossScrollingDetailsFeedsAndSearch() {
        continueAfterFailure = false
        let app = launch(sceneGeometry: true, shelf: true, threeColumnGrid: true, thumbnails: true)
        openDiscover(app)
        let metrics = app.staticTexts["zlibraryThumbnailTransfers"]
        func value(_ key: String) -> Int {
            let pair = metrics.label.split(separator: ";").first { $0.hasPrefix(key + "=") }
            return pair.flatMap { Int($0.split(separator: "=").last ?? "") } ?? -1
        }
        var originalFirstTransfers: Int?
        func settled() {
            XCTAssertTrue(metrics.waitForExistence(timeout: 5))
            expectation(for: NSPredicate { _, _ in value("active") == 0 && value("first") > 0 }, evaluatedWith: metrics)
            waitForExpectations(timeout: 10)
            if originalFirstTransfers == nil { originalFirstTransfers = value("first") }
            XCTAssertEqual(value("first"), originalFirstTransfers, "A loaded first cover must not be downloaded again: \(metrics.label)")
        }
        func top() {
            let field = app.textFields["zlibrarySearchField"]
            let scroll = app.scrollViews.containing(.textField, identifier: "zlibrarySearchField").firstMatch
            for _ in 0..<12 where visibleFrame(of: field, in: app).height < field.frame.height - 1 { scroll.swipeDown() }
            assertOnScreen(field, in: app, "Back at the top, the search field is fully shown"); settled()
        }
        settled()
        capture("Thumbnail cache popular cold Day portrait")
        let scroll = app.scrollViews.containing(.textField, identifier: "zlibrarySearchField").firstMatch
        for pass in 0..<3 {
            for _ in 0..<4 { scroll.swipeUp() }
            capture("Thumbnail cache scrolled pass \(pass + 1)")
            top()
            assertOnScreen(app.buttons["catalogBook-cover0"], in: app, "The first cover is shown again at the top")
            XCTAssertEqual(value("first"), originalFirstTransfers)
        }
        capture("Thumbnail cache returned first row")
        app.buttons["catalogBook-cover0"].tap()
        XCTAssertTrue(app.navigationBars["Book details"].waitForExistence(timeout: 5))
        capture("Thumbnail cache detail reuses grid cover")
        app.navigationBars.buttons["Z-Library"].tap(); settled()
        search("covers", app: app)
        XCTAssertTrue(app.buttons["catalogBook-cover0"].waitForExistence(timeout: 10)); settled()
        capture("Thumbnail cache search shares loaded cover")
        app.buttons["zlibraryClearSearch"].tap(); settled()
        app.buttons["Z-Library connection"].tap(); app.buttons["zlibraryPreviewConnect"].tap()
        browse("Recommended", app: app); settled()
        XCTAssertTrue(app.buttons["catalogBook-cover0"].exists)
        setReaderOrientation(.landscapeLeft, app: app); settled()
        capture("Thumbnail cache recommended Day landscape")
        setReaderOrientation(.portrait, app: app)
        app.selectTab("Settings"); app.buttons["Night theme"].tap()
        app.selectTab("Library")
        XCTAssertTrue(app.staticTexts["discoverShelfTitle"].waitForExistence(timeout: 10))
        capture("Thumbnail cache library shelf Night")
        openDiscover(app); settled()
        browse("Most popular", app: app); settled()
        capture("Thumbnail cache popular Night portrait")
        tapRefresh(app); waitForCatalogLoad(app); settled()
        XCTAssertEqual(value("first"), originalFirstTransfers)
        app.terminate()
    }
    @MainActor func testThreeBooksPerRowAcrossCatalogFeedsAndSearch() {
        continueAfterFailure = false
        let app = launch(sceneGeometry: true, threeColumnGrid: true)
        openDiscover(app)
        func assertRow(_ ids: [String], next: String? = nil) {
            let cards = ids.map { app.buttons["catalogBook-\($0)"] }
            for card in cards { XCTAssertTrue(card.waitForExistence(timeout: 10)) }
            let frames = cards.map(\.frame)
            XCTAssertEqual(frames[0].minY, frames[1].minY, accuracy: 2)
            XCTAssertEqual(frames[1].minY, frames[2].minY, accuracy: 2)
            XCTAssertEqual(frames[0].width, frames[2].width, accuracy: 2)
            XCTAssertGreaterThanOrEqual(frames[1].minX - frames[0].maxX, 12)
            XCTAssertGreaterThanOrEqual(frames[2].minX - frames[1].maxX, 12)
            XCTAssertGreaterThanOrEqual(frames[0].minX, app.frame.minX)
            XCTAssertLessThanOrEqual(frames[2].maxX, app.frame.maxX)
            if let next {
                let fourth = app.buttons["catalogBook-\(next)"]
                XCTAssertTrue(fourth.exists)
                XCTAssertGreaterThan(fourth.frame.minY, frames[0].maxY)
            }
        }
        let firstRow = ["sample", "sample2", "grid3"]
        assertRow(firstRow, next: "grid4")
        XCTAssertTrue(app.buttons["catalogBook-sample"].label.contains("1.8 MB"))
        XCTAssertTrue(app.buttons["catalogBook-sample"].label.contains("52 ratings"))
        capture("Three column popular Day portrait")
        app.buttons["catalogBook-grid3"].leafTapVisible(in: app)
        XCTAssertTrue(app.navigationBars["Book details"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["墓碑：中国六十年代大饥荒纪实"].exists)
        app.navigationBars.buttons["Z-Library"].leafTapVisible(in: app)
        search("books", app: app)
        assertRow(firstRow, next: "grid4")
        capture("Three column search results Day portrait")
        app.buttons["Z-Library connection"].leafTapVisible(in: app); app.buttons["zlibraryPreviewConnect"].leafTapVisible(in: app)
        browse("Recommended", app: app)
        assertRow(["recommended", "sample", "sample2"], next: "grid3")
        capture("Three column recommended Day portrait")
        setReaderOrientation(.landscapeLeft, app: app)
        let scroll = app.scrollViews.containing(.textField, identifier: "zlibrarySearchField").firstMatch
        scroll.swipeUp()
        assertRow(["recommended", "sample", "sample2"])
        capture("Three column recommended Day landscape")
        setReaderOrientation(.portrait, app: app)
        app.tabBars.buttons["Settings"].leafTapVisible(in: app); app.buttons["Night theme"].leafTapVisible(in: app)
        openDiscover(app)
        browse("Most popular", app: app)
        assertRow(firstRow, next: "grid4")
        capture("Three column popular Night portrait")
        app.terminate()
    }
    @MainActor private func assertWebsiteFixtureHasVisibleText(_ app: XCUIApplication) {
        let heading = app.webViews.staticTexts["Offline connection fixture"]
        XCTAssertTrue(heading.waitForExistence(timeout: 10))
        XCTAssertTrue(heading.isHittable)
        let image = app.screenshot().image
        guard let source = image.cgImage else { return XCTFail("Missing screenshot pixels") }
        let frame = heading.frame.intersection(app.webViews.firstMatch.frame).intersection(app.frame)
        guard frame.width > 20, frame.height > 10 else { return XCTFail("Website heading is outside the visible browser") }
        let scaleX = CGFloat(source.width) / app.frame.width, scaleY = CGFloat(source.height) / app.frame.height
        let rect = CGRect(x: (frame.minX - app.frame.minX) * scaleX, y: (frame.minY - app.frame.minY) * scaleY,
                          width: frame.width * scaleX, height: frame.height * scaleY)
        guard let crop = source.cropping(to: rect) else { return XCTFail("Missing website heading crop") }
        let width = crop.width, height = crop.height
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        let ink = pixels.withUnsafeMutableBytes { buffer -> Int in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return 0 }
            context.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
            let bytes = buffer.bindMemory(to: UInt8.self)
            return stride(from: 0, to: bytes.count, by: 4).reduce(0) { count, i in
                count + (bytes[i] < 128 && bytes[i + 1] < 128 && bytes[i + 2] < 128 ? 1 : 0)
            }
        }
        XCTAssertGreaterThan(ink, width * height / 200, "Accessibility text must also be visibly rendered in the website")
    }
    @MainActor private func revealCatalogElement(_ element: XCUIElement, app: XCUIApplication) {
        XCTAssertTrue(element.exists)
        let scroll = app.scrollViews.containing(.textField, identifier: "zlibrarySearchField").firstMatch
        for _ in 0..<12 {
            guard element.exists else {
                let trace = app.descendants(matching: .any)["zlibraryLoadTrace"].firstMatch
                return XCTFail("Catalog element disappeared while revealing it. Load trace: \(trace.exists ? trace.label : "unavailable")")
            }
            let rect = element.frame, viewport = app.leafContentViewport
            if rect.width > 1 && rect.height > 1 && viewport.contains(rect) { return }
            app.leafDragContent(up: rect.maxY > viewport.maxY, in: scroll)
        }
        XCTFail("Catalog element remains outside visible content: \(element.frame), viewport \(app.leafContentViewport)")
    }
    /// Taps Refresh after scrolling it clear of the floating Ask Leaf button, which sits
    /// over scrolling content and can cover it in landscape. Zero-hold drags scroll.
    @MainActor private func tapRefresh(_ app: XCUIApplication) {
        let refresh = app.buttons["zlibraryRefresh"]
        revealCatalogElement(refresh, app: app)
        let scroll = app.scrollViews.containing(.textField, identifier: "zlibrarySearchField").firstMatch
        func covered() -> Bool { ["openLibraryChat", "openLibraryThemes"].contains { app.buttons[$0].exists && app.buttons[$0].frame.intersects(refresh.frame.insetBy(dx: -4, dy: -4)) } }
        for _ in 0..<4 where covered() {
            scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.7))
                .press(forDuration: 0, thenDragTo: scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5)), withVelocity: .slow, thenHoldForDuration: 0)
        }
        XCTAssertFalse(covered(), "Refresh stays under Ask Leaf: \(refresh.frame)")
        revealCatalogElement(refresh, app: app)
        refresh.leafTapVisible(in: app)
    }
    @MainActor private func search(_ query: String, app: XCUIApplication) {
        let field = app.textFields["zlibrarySearchField"]
        XCTAssertTrue(field.waitForExistence(timeout:5)); revealCatalogElement(field, app: app)
        // Tapping a long query places the caret in its middle. Use the product's clear
        // control instead of assuming repeated backspace starts at the end of the text.
        if app.buttons["zlibraryClearSearch"].exists { app.buttons["zlibraryClearSearch"].leafTapVisible(in: app) }
        field.leafTapVisible(in: app)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        field.typeText(query)
        expectation(for: NSPredicate(format: "value == %@", query), evaluatedWith: field); waitForExpectations(timeout: 8)
        XCTAssertEqual(field.value as? String,query)
        // The floating Ask Leaf button rises above the keyboard so it stays reachable
        // while typing; in landscape that can put it over the Search button. Submit
        // with the keyboard's Search key then, as a reader would.
        let submit = app.buttons["zlibrarySubmitSearch"]
        let covered = ["openLibraryChat", "openLibraryThemes"].contains { app.buttons[$0].exists && app.buttons[$0].frame.intersects(submit.frame) }
        if covered { field.typeText("\n") } else { submit.leafTapVisible(in: app) }
    }
    @MainActor private func chooseOrder(_ title:String, app:XCUIApplication) {
        let menu = app.buttons["zlibrarySearchOrder"]
        XCTAssertTrue(menu.waitForExistence(timeout:5));menu.tap()
        let option = app.buttons[title].firstMatch
        XCTAssertTrue(option.waitForExistence(timeout:5));option.tap()
        expectation(for:NSPredicate { _,_ in menu.label.contains(title) },evaluatedWith:menu)
        waitForExpectations(timeout:5)
    }
    @MainActor private func browse(_ title: String, app: XCUIApplication) {
        let chip = app.leafDiscoverChip(title == "Recommended" ? "recommended" : "popular")
        XCTAssertTrue(chip.waitForExistence(timeout: 5))
        revealCatalogElement(chip, app: app)
        // The chips carry short labels; the heading below keeps the feed's full name.
        chip.leafTapVisible(in: app)
        expectation(for: NSPredicate(format: "label == %@", title), evaluatedWith: app.staticTexts["zlibraryFeedTitle"])
        waitForExpectations(timeout: 5)
        waitForCatalogLoad(app)
        XCTAssertFalse(app.buttons["zlibrarySearchOrder"].exists)
    }
    @MainActor private func waitForCatalogLoad(_ app: XCUIApplication) {
        // Changing feeds may request a fresh account-scoped list. The heading
        // updates before that request finishes; wait for completion, not just its title.
        expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: app.buttons["zlibraryRefresh"])
        waitForExpectations(timeout: 15)
    }
    @MainActor func testRecommendationsConnectSearchDetailsRefreshAndRelaunch() {
        continueAfterFailure = false
        let app = launch(sceneGeometry: true)
        openDiscover(app)
        browse("Recommended", app: app)
        XCTAssertTrue(app.staticTexts["Connect for recommendations"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["catalogBook-recommended"].exists)
        capture("Recommendations require connection Day portrait")
        app.buttons["connectZLibrary"].tap(); app.buttons["zlibraryPreviewConnect"].tap()
        let card = app.buttons["catalogBook-recommended"]
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["TXT · 18 KB"].exists)
        capture("Personal recommendations Day portrait")
        revealCatalogElement(card, app: app); card.tap()
        XCTAssertTrue(app.buttons["catalogAddBook"].waitForExistence(timeout: 5))
        capture("Recommended book details")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        search("墓碑", app: app)
        XCTAssertTrue(app.buttons["zlibrarySearchOrder"].waitForExistence(timeout: 5))
        app.buttons["zlibraryClearSearch"].tap()
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["zlibraryFeedTitle"].label, "Recommended")
        browse("Most popular", app: app)
        XCTAssertTrue(app.buttons["catalogBook-sample"].waitForExistence(timeout: 5))
        browse("Recommended", app: app)
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        tapRefresh(app)
        waitForCatalogLoad(app)
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        app.terminate(); app.launch(); setReaderOrientation(.portrait, app: app)
        openDiscover(app)
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["zlibraryFeedTitle"].label, "Recommended")
        XCTAssertFalse(app.staticTexts["Connect for recommendations"].exists)
        capture("Recommendations restored after relaunch")
    }
    @MainActor func testRecommendationAccessFailureKeepsConnectionAndPopularWorksInNightLandscape() {
        continueAfterFailure = false
        let app = launch(sceneGeometry: true, recommendations: "failure")
        app.selectTab("Settings"); app.buttons["Night theme"].tap(); app.selectTab("Library")
        openDiscover(app)
        browse("Recommended", app: app)
        app.buttons["connectZLibrary"].tap(); app.buttons["zlibraryPreviewConnect"].tap()
        XCTAssertTrue(app.staticTexts["Could not load recommendations"].waitForExistence(timeout: 10))
        app.buttons["Request details"].tap()
        let details = app.staticTexts["zlibraryRequestDiagnostic"]
        XCTAssertTrue(details.waitForExistence(timeout: 5))
        XCTAssertTrue(details.label.contains("/eapi/user/book/recommended"))
        XCTAssertFalse(details.label.contains("preview-only"))
        capture("Recommendation access failure Night portrait")
        setReaderOrientation(.landscapeLeft, app: app)
        XCTAssertGreaterThan(app.frame.width, app.frame.height)
        capture("Recommendation access failure Night landscape")
        browse("Most popular", app: app)
        XCTAssertTrue(app.buttons["catalogBook-sample"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["connectZLibrary"].exists)
        capture("Popular remains available Night landscape")
    }
    @MainActor func testEmptyRecommendationsStayHonestAndCanSwitchToPopularInDusk() {
        continueAfterFailure = false
        let app = launch(recommendations: "empty")
        app.selectTab("Settings"); app.buttons["Dusk theme"].tap(); app.selectTab("Library")
        openDiscover(app)
        browse("Recommended", app: app)
        app.buttons["connectZLibrary"].tap(); app.buttons["zlibraryPreviewConnect"].tap()
        XCTAssertTrue(app.staticTexts["No recommendations yet"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["catalogBook-sample"].exists)
        capture("Empty recommendations Dusk portrait")
        browse("Most popular", app: app)
        XCTAssertTrue(app.buttons["catalogBook-sample"].waitForExistence(timeout: 5))
        browse("Recommended", app: app)
        XCTAssertTrue(app.staticTexts["No recommendations yet"].waitForExistence(timeout: 5))
    }
    @MainActor func testSearchOrderMenuAllOptionsPaginationAndDetailsPreserveSelection() {
        let app = launch()
        openDiscover(app)
        XCTAssertTrue(app.staticTexts["Most popular"].waitForExistence(timeout:10))
        XCTAssertFalse(app.buttons["zlibrarySearchOrder"].exists)
        capture("Popular feed without search sorting Day")
        let field = app.textFields["zlibrarySearchField"]
        field.tap();field.typeText("墓碑")
        XCTAssertFalse(app.buttons["zlibrarySearchOrder"].exists)
        app.buttons["zlibrarySubmitSearch"].tap()
        XCTAssertTrue(app.buttons["zlibrarySearchOrder"].waitForExistence(timeout:5))
        app.buttons["zlibrarySearchOrder"].tap()
        for title in ["Most popular","Best match","Recently added","Title (A–Z)","Title (Z–A)","Year","File size ↓","File size ↑"] {
            XCTAssertTrue(app.buttons[title].firstMatch.exists)
        }
        capture("Search order menu Day portrait")
        app.buttons["Most popular"].firstMatch.tap()
        for (title,id) in [("Most popular","sample"),("Best match","sample"),("Recently added","sample2"),("Title (A–Z)","sample2"),("Title (Z–A)","sample"),("Year","sample"),("File size ↓","sample2"),("File size ↑","sample")] {
            chooseOrder(title,app:app)
            XCTAssertTrue(app.buttons["catalogBook-\(id)"].waitForExistence(timeout:5))
            XCTAssertFalse(app.buttons["catalogBook-\(id == "sample" ? "sample2" : "sample")"].exists)
            XCTAssertEqual(app.textFields["zlibrarySearchField"].value as? String,"墓碑")
        }
        chooseOrder("File size ↓",app:app)
        app.buttons["zlibraryLoadMore"].tap()
        XCTAssertTrue(app.buttons["catalogBook-sample"].waitForExistence(timeout:5))
        XCTAssertTrue(app.buttons["catalogBook-sample2"].exists)
        chooseOrder("Best match",app:app)
        XCTAssertTrue(app.buttons["catalogBook-sample"].waitForExistence(timeout:5))
        XCTAssertFalse(app.buttons["catalogBook-sample2"].exists)
        app.buttons["catalogBook-sample"].tap()
        XCTAssertTrue(app.navigationBars["Book details"].waitForExistence(timeout:5))
        app.navigationBars.buttons["Z-Library"].tap()
        XCTAssertTrue(app.buttons["zlibrarySearchOrder"].label.contains("Best match"))
        capture("Sorted search results Day portrait")
        app.buttons["zlibraryClearSearch"].tap()
        XCTAssertTrue(app.staticTexts["Most popular"].waitForExistence(timeout:5))
        XCTAssertFalse(app.buttons["zlibrarySearchOrder"].exists)
    }
    @MainActor func testSearchOrderInNightLandscapeFailureRetryAndRelaunch() {
        continueAfterFailure = false
        let app = launch(sceneGeometry: true)
        app.selectTab("Settings");app.buttons["Night theme"].tap();app.selectTab("Library")
        openDiscover(app)
        XCTAssertTrue(app.staticTexts["Most popular"].waitForExistence(timeout:10))
        XCTAssertFalse(app.buttons["zlibrarySearchOrder"].exists)
        search("unavailable",app:app)
        chooseOrder("Year",app:app)
        XCTAssertTrue(app.staticTexts["Could not search books"].waitForExistence(timeout:5))
        app.buttons["Try again"].tap()
        XCTAssertTrue(app.staticTexts["Could not search books"].waitForExistence(timeout:5))
        XCTAssertTrue(app.buttons["zlibrarySearchOrder"].label.contains("Year"))
        capture("Sorted search failure Night portrait")
        app.buttons["zlibraryClearSearch"].tap()
        XCTAssertTrue(app.staticTexts["Most popular"].waitForExistence(timeout:5))
        XCTAssertFalse(app.buttons["zlibrarySearchOrder"].exists)
        setReaderOrientation(.landscapeLeft, app: app)
        expectation(for:NSPredicate { _,_ in app.frame.width > app.frame.height },evaluatedWith:app);waitForExpectations(timeout:5)
        XCTAssertFalse(app.buttons["zlibrarySearchOrder"].exists)
        capture("Popular feed without search sorting Night landscape")
        search("books",app:app)
        XCTAssertTrue(app.buttons["zlibrarySearchOrder"].waitForExistence(timeout:5))
        app.buttons["zlibrarySearchOrder"].tap()
        XCTAssertTrue(app.buttons["Best match"].firstMatch.waitForExistence(timeout:5))
        capture("Search order menu Night landscape")
        app.buttons["Best match"].firstMatch.tap()
        XCTAssertTrue(app.buttons["zlibrarySearchOrder"].label.contains("Best match"))
        app.terminate();app.launch();setReaderOrientation(.portrait, app: app)
        openDiscover(app)
        XCTAssertTrue(app.staticTexts["Most popular"].waitForExistence(timeout:10))
        XCTAssertFalse(app.buttons["zlibrarySearchOrder"].exists)
        XCTAssertEqual(app.textFields["zlibrarySearchField"].value as? String,"Title, author, or ISBN")
        search("stars",app:app)
        XCTAssertTrue(app.buttons["zlibrarySearchOrder"].waitForExistence(timeout:5))
        XCTAssertTrue(app.buttons["zlibrarySearchOrder"].label.contains("Best match"))
        capture("Saved search order Night portrait")
    }
    @MainActor func testPopularCatalogConnectsImportsAndPreservesExistingBook() {
        let app = launch()
        openDiscover(app)
        XCTAssertTrue(app.staticTexts["Most popular"].waitForExistence(timeout:10))
        XCTAssertTrue(app.textFields["zlibrarySearchField"].exists)
        XCTAssertTrue(app.buttons["catalogBook-sample"].waitForExistence(timeout:10))
        capture("Most popular portrait")
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.buttons["catalogBook-sample"].waitForExistence(timeout:5));capture("Most popular landscape")
        XCUIDevice.shared.orientation = .portrait
        search("The Art of Noticing",app:app)
        XCTAssertTrue(app.staticTexts["Search results"].waitForExistence(timeout:5))
        XCTAssertTrue(app.buttons["catalogBook-sample"].waitForExistence(timeout:5))
        app.buttons["catalogBook-sample"].tap()
        XCTAssertTrue(app.buttons["catalogAddBook"].waitForExistence(timeout:5));app.buttons["catalogAddBook"].tap()
        XCTAssertTrue(app.buttons["zlibraryPreviewConnect"].waitForExistence(timeout:5));app.buttons["zlibraryPreviewConnect"].tap()
        XCTAssertTrue(app.buttons["catalogAddBook"].waitForExistence(timeout:5))
        expectation(for:NSPredicate(format:"label == %@ AND hittable == true","Add to library"),evaluatedWith:app.buttons["catalogAddBook"])
        waitForExpectations(timeout:5)
        app.buttons["catalogAddBook"].tap()
        XCTAssertTrue(app.staticTexts["catalogAdded"].waitForExistence(timeout:15))
        capture("Book added")
        app.navigationBars.buttons["Z-Library"].tap()
        let addedCard = app.buttons["catalogBook-sample"]
        XCTAssertTrue(addedCard.waitForExistence(timeout:5))
        XCTAssertTrue(addedCard.label.contains("In library"))
        XCTAssertTrue(addedCard.label.contains("1.8 MB"))
        XCTAssertTrue(addedCard.label.contains("52 ratings"))
        addedCard.tap()
        XCTAssertTrue(app.buttons["catalogViewLibrary"].waitForExistence(timeout:5))
        app.buttons["catalogViewLibrary"].tap()
        XCTAssertTrue(app.buttons["importBooks"].waitForExistence(timeout:5))
        // The same EPUB already exists in the seeded library; it must not be duplicated.
        app.swipeUp()
        XCTAssertEqual(app.buttons.matching(identifier:"book-The Art of Noticing").count,1)
        app.buttons["book-The Art of Noticing"].tap()
        let surface = app.webViews["bookWebView"]
        XCTAssertTrue(surface.waitForExistence(timeout:15))
        expectation(for:NSPredicate(format:"exists == false"),evaluatedWith:app.staticTexts["Opening your book…"])
        waitForExpectations(timeout:20)
        XCTAssertFalse(app.otherElements["readerError"].exists)
        for flow in ["Pages","Scroll"] {
            if !app.buttons["closeBook"].exists { surface.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.5)).tap() }
            XCTAssertTrue(app.buttons["Appearance"].waitForExistence(timeout:5))
            expectation(for:NSPredicate(format:"enabled == true"),evaluatedWith:app.buttons["Appearance"]);waitForExpectations(timeout:20)
            app.buttons["Appearance"].tap()
            app.segmentedControls["appearanceTabs"].buttons["Layout"].tap()
            app.segmentedControls["readingFlow"].buttons[flow].tap()
            let reader = app.webViews["bookWebView"]
            reader.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.2)).tap()
            capture("Imported book \(flow)")
        }
    }
    @MainActor func testBookCardsShowSizesRatingsAndHonestMissingDataInDarkAppearance() {
        continueAfterFailure = false
        let app = launch(sceneGeometry: true)
        app.selectTab("Settings")
        app.buttons["Night theme"].tap()
        XCTAssertTrue(app.buttons["Night theme"].isSelected)
        app.selectTab("Library")
        openDiscover(app)
        let rated = app.buttons["catalogBook-sample"], unrated = app.buttons["catalogBook-sample2"]
        XCTAssertTrue(rated.waitForExistence(timeout:10))
        XCTAssertTrue(rated.label.contains("EPUB · 1.8 MB"))
        XCTAssertTrue(rated.label.contains("English · 2026"))
        XCTAssertTrue(rated.label.contains("52 ratings"))
        XCTAssertTrue(unrated.label.contains("PDF · 2.4 MB"))
        XCTAssertTrue(unrated.label.contains("No rating provided"))
        capture("Catalog metadata dark portrait")
        setReaderOrientation(.landscapeLeft, app: app)
        expectation(for:NSPredicate { _,_ in app.frame.width > app.frame.height },evaluatedWith:app)
        waitForExpectations(timeout:5)
        let scroll = app.scrollViews.firstMatch
        let start = scroll.coordinate(withNormalizedOffset:CGVector(dx:0.25,dy:0.8))
        let end = scroll.coordinate(withNormalizedOffset:CGVector(dx:0.25,dy:0.2))
        start.press(forDuration:0.05,thenDragTo:end)
        start.press(forDuration:0.05,thenDragTo:end)
        // The bottom of each card contains its metadata. Existence alone also
        // passes when those lines are below the landscape viewport.
        for card in [rated,unrated] {
            XCTAssertGreaterThan(card.frame.maxY,scroll.frame.minY + 100)
            XCTAssertLessThanOrEqual(card.frame.maxY,scroll.frame.maxY - 4)
        }
        capture("Catalog metadata dark landscape")
        setReaderOrientation(.portrait, app: app)
        expectation(for:NSPredicate { _,_ in app.frame.height > app.frame.width },evaluatedWith:app)
        waitForExpectations(timeout:5)
        app.swipeDown()
        search("The Art of Noticing",app:app)
        XCTAssertTrue(rated.waitForExistence(timeout:5));XCTAssertTrue(rated.label.contains("52 ratings"))
        capture("Search metadata dark portrait")
        rated.tap()
        XCTAssertTrue(app.staticTexts["Ratings & reviews"].waitForExistence(timeout:5))
        app.swipeUp()
        // Z-Library's own score stays with its count and file quality, beside the other sites'.
        let score = app.descendants(matching:.any).matching(identifier:"bookRating-zlibrary").firstMatch
        XCTAssertTrue(score.waitForExistence(timeout:5))
        XCTAssertTrue(score.label.contains("Z-Library, 4.6, 52 ratings, File quality 4.2"), score.label)
        let library = app.descendants(matching:.any).matching(identifier:"bookRating-openLibrary").firstMatch
        XCTAssertTrue(library.waitForExistence(timeout:8))
        capture("Book rating and file quality details")
    }
    /// Three sites' scores used to sit in a two-column grid, each card as tall as its own
    /// text, which left holes beside the short ones.
    @MainActor func testThreeScoreCardsShareOneHeightAndTheThirdIsSwipedTo() {
        let app = launch(sceneGeometry: true, threeColumnGrid: true); openDiscover(app)
        let book = app.buttons["catalogBook-grid3"]
        XCTAssertTrue(book.waitForExistence(timeout: 10)); book.leafTapVisible(in: app)
        XCTAssertTrue(app.navigationBars["Book details"].waitForExistence(timeout: 5))
        func part(_ identifier: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: identifier).firstMatch }
        let douban = part("bookRating-douban"), weread = part("bookRating-weread"), catalog = part("bookRating-zlibrary")
        for card in [douban, weread, catalog] { XCTAssertTrue(card.waitForExistence(timeout: 10)) }
        XCTAssertTrue(douban.label.hasPrefix("豆瓣读书, 8.6 out of 10, 12,345 ratings"), douban.label)
        XCTAssertTrue(catalog.label.hasPrefix("Z-Library, 4.8, 123 ratings"), "Z-Library does not say what its score is out of: " + catalog.label)
        let section = part("bookReviewsSection")
        func assertOneRow(_ moment: String) {
            for card in [weread, catalog] {
                XCTAssertEqual(card.frame.minY, douban.frame.minY, accuracy: 1, moment)
                XCTAssertEqual(card.frame.height, douban.frame.height, accuracy: 1, moment)
            }
            // Readers' scores come first, the catalog's own last.
            XCTAssertLessThan(douban.frame.maxX, weread.frame.minX, moment); XCTAssertLessThan(weread.frame.maxX, catalog.frame.minX, moment)
        }
        // A card cut off at the edge may report only the part that shows, so a whole card is
        // also as wide as the first one was before anything was swiped.
        var cardWidth: CGFloat = 0
        func whole(_ card: XCUIElement) -> Bool {
            card.frame.minX >= section.frame.minX && card.frame.maxX <= section.frame.maxX && abs(card.frame.width - cardWidth) <= 1
        }
        revealSummaryControl(douban, app: app); cardWidth = douban.frame.width
        XCTAssertTrue(part("bookRatingsScroll").exists)
        assertOneRow("portrait")
        XCTAssertTrue(whole(douban) && whole(weread), "The first two cards are whole: \(douban.frame) \(weread.frame) in \(section.frame)")
        XCTAssertFalse(whole(catalog), "The third card is swiped to")
        XCTAssertLessThan(catalog.frame.minX, section.frame.maxX - 24, "The third card shows at the edge")
        capture("Three score cards portrait")
        let top = douban.frame.minY
        let start = weread.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: -220, dy: 0)))
        expectation(for: NSPredicate { _, _ in whole(catalog) }, evaluatedWith: catalog); waitForExpectations(timeout: 5)
        XCTAssertEqual(douban.frame.minY, top, accuracy: 2, "A sideways swipe leaves the page where it was")
        XCTAssertEqual(catalog.frame.height, weread.frame.height, accuracy: 1)
        capture("Third score card after a sideways swipe")
        // With room for all three they share the width and nothing is swiped.
        setReaderOrientation(.landscapeLeft, app: app)
        expectation(for: NSPredicate { _, _ in app.frame.width > app.frame.height }, evaluatedWith: app); waitForExpectations(timeout: 5)
        // Sideways the page shows about 130 pt between the bar and the footer, less than a
        // card: bring the cards' tops just under the bar.
        let page = app.scrollViews["catalogDetailsScroll"], origin = app.coordinate(withNormalizedOffset: .zero)
        let bandTop = max(page.frame.minY, app.navigationBars.firstMatch.frame.maxY) + 8
        for _ in 0..<14 where abs(douban.frame.minY - bandTop) > 24 {
            let up = douban.frame.minY > bandTop, distance = max(18, min(90, abs(douban.frame.minY - bandTop)))
            let start = origin.withOffset(CGVector(dx: page.frame.midX - app.frame.minX, dy: bandTop + (up ? 100 : 10) - app.frame.minY))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: up ? -distance : distance)), withVelocity: .slow, thenHoldForDuration: 0.15)
        }
        XCTAssertEqual(douban.frame.minY, bandTop, accuracy: 24, "The cards' tops are under the bar")
        cardWidth = douban.frame.width
        assertOneRow("landscape")
        for card in [douban, weread, catalog] { XCTAssertTrue(whole(card), "landscape \(card.frame) in \(section.frame)") }
        XCTAssertFalse(part("bookRatingsScroll").exists)
        capture("Three score cards landscape")
        setReaderOrientation(.portrait, app: app)
        expectation(for: NSPredicate { _, _ in app.frame.height > app.frame.width }, evaluatedWith: app); waitForExpectations(timeout: 5)
    }
    @MainActor func testConnectionRejectsUnsafeAddressAndCancellingKeepsCatalog() {
        let app = launch(); openDiscover(app)
        XCTAssertTrue(app.buttons["Z-Library connection"].waitForExistence(timeout:10));app.buttons["Z-Library connection"].tap()
        let address = app.textFields["zlibraryAddress"]
        XCTAssertTrue(address.waitForExistence(timeout:5));address.tap()
        if let value = address.value as? String { address.typeText(String(repeating:XCUIKeyboardKey.delete.rawValue,count:value.count)) }
        address.typeText("http://wrong.example")
        app.buttons["Save website address"].tap()
        XCTAssertTrue(app.staticTexts["Enter an HTTPS website address without a path, port, or sign-in details."].waitForExistence(timeout:5))
        app.buttons["Close connection"].tap()
        XCTAssertTrue(app.staticTexts["Most popular"].waitForExistence(timeout:5))
        XCTAssertTrue(app.buttons["catalogBook-sample"].exists)
    }
    @MainActor func testDownloadButtonStaysLegibleWhileAddingInLightAndDarkThemes() {
        continueAfterFailure = false
        for theme in ["Night", "Black", "Paper"] {
            let app = launch(details: "success", slowDownload: true)
            app.selectTab("Settings")
            app.buttons[theme + " theme"].leafTapVisible(in: app)
            XCTAssertTrue(app.buttons[theme + " theme"].isSelected)
            openSummaryBook(app)

            let add = app.buttons["catalogAddBook"]
            add.leafTapVisible(in: app)
            let connect = app.buttons["zlibraryPreviewConnect"]
            XCTAssertTrue(connect.waitForExistence(timeout: 5))
            connect.tap()
            expectation(for: NSPredicate(format: "label == %@ AND enabled == true", "Add to library"), evaluatedWith: add)
            waitForExpectations(timeout: 5)
            capture("\(theme) Add to library")
            add.tap()

            expectation(for: NSPredicate(format: "label == %@ AND enabled == false", "Adding to library…"), evaluatedWith: add)
            waitForExpectations(timeout: 5)
            let screenshot = app.screenshot()
            assertBusyDownloadContrast(screenshot, app: app, button: add, theme: theme)
            let attachment = XCTAttachment(screenshot: screenshot)
            attachment.name = "\(theme) Adding to library"
            attachment.lifetime = .keepAlways
            self.add(attachment)
            app.terminate()
        }
    }

    @MainActor private func assertBusyDownloadContrast(_ screenshot: XCUIScreenshot, app: XCUIApplication, button: XCUIElement, theme: String) {
        guard let source = screenshot.image.cgImage else { return XCTFail("Missing download button screenshot") }
        let frame = button.frame.insetBy(dx: button.frame.width * 0.20, dy: button.frame.height * 0.27)
        let scaleX = CGFloat(source.width) / app.frame.width, scaleY = CGFloat(source.height) / app.frame.height
        let rect = CGRect(x: (frame.minX - app.frame.minX) * scaleX, y: (frame.minY - app.frame.minY) * scaleY,
                          width: frame.width * scaleX, height: frame.height * scaleY).integral
        guard app.frame.contains(frame), let crop = source.cropping(to: rect) else {
            return XCTFail("Download button label lies outside the visible screen")
        }
        var pixels = [UInt8](repeating: 0, count: crop.width * crop.height * 4)
        // The center of the pill contains only the label and its opaque fill. Require enough
        // contrasting pixels to demonstrate rendered text, not just an accessibility label.
        let contrast: Double = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: crop.width, height: crop.height, bitsPerComponent: 8,
                                          bytesPerRow: crop.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return 0 }
            context.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
            let bytes = buffer.bindMemory(to: UInt8.self)
            let linear = (0...255).map { component in
                let value = Double(component) / 255
                return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            let luminance = stride(from: 0, to: bytes.count, by: 4).map { i in
                0.2126 * linear[Int(bytes[i])] + 0.7152 * linear[Int(bytes[i + 1])] + 0.0722 * linear[Int(bytes[i + 2])]
            }.sorted()
            let fill = luminance[luminance.count / 2]
            let ink = luminance[theme == "Paper" ? luminance.count / 100 : luminance.count * 99 / 100]
            return (max(ink, fill) + 0.05) / (min(ink, fill) + 0.05)
        }
        XCTAssertGreaterThanOrEqual(contrast, 4.5, "The busy download label needs readable contrast in \(theme)")
    }
    @MainActor func testSparsePopularEntryResolvesDetailsThenImportsWithoutSearch() {
        let app = launch(details: "success")
        app.selectTab("Settings"); app.buttons["Sage theme"].tap()
        app.selectTab("Library")
        openDiscover(app)
        XCTAssertTrue(app.buttons["catalogBook-sample"].waitForExistence(timeout:10))
        app.buttons["catalogBook-sample"].tap()
        XCTAssertTrue(app.buttons["catalogAddBook"].waitForExistence(timeout:10))
        XCTAssertTrue(app.staticTexts["EPUB · 1 MB"].exists)
        XCTAssertFalse(app.staticTexts["Leaf does not support this edition’s format. Choose another book or edition."].exists)
        capture("Sparse popular book resolved Sage portrait")
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.buttons["catalogAddBook"].waitForExistence(timeout:5))
        capture("Sparse popular download action landscape")
        XCUIDevice.shared.orientation = .portrait
        app.buttons["catalogAddBook"].tap()
        XCTAssertTrue(app.buttons["zlibraryPreviewConnect"].waitForExistence(timeout:5));app.buttons["zlibraryPreviewConnect"].tap()
        expectation(for:NSPredicate(format:"label == %@ AND hittable == true","Add to library"),evaluatedWith:app.buttons["catalogAddBook"])
        waitForExpectations(timeout:5)
        app.buttons["catalogAddBook"].tap()
        XCTAssertTrue(app.staticTexts["catalogAdded"].waitForExistence(timeout:15))
        capture("Sparse popular book added without search")
        app.buttons["catalogViewLibrary"].tap();app.swipeUp()
        XCTAssertEqual(app.buttons.matching(identifier:"book-The Art of Noticing").count,1)
        app.buttons["book-The Art of Noticing"].tap()
        let surface = app.webViews["bookWebView"]
        XCTAssertTrue(surface.waitForExistence(timeout:15))
        expectation(for:NSPredicate(format:"exists == false"),evaluatedWith:app.staticTexts["Opening your book…"])
        waitForExpectations(timeout:20)
        for flow in ["Pages", "Scroll"] {
            if !app.buttons["closeBook"].exists { surface.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.5)).tap() }
            XCTAssertTrue(app.buttons["Appearance"].waitForExistence(timeout:5))
            expectation(for:NSPredicate(format:"enabled == true"),evaluatedWith:app.buttons["Appearance"]);waitForExpectations(timeout:20)
            app.buttons["Appearance"].tap()
            app.segmentedControls["appearanceTabs"].buttons["Layout"].tap()
            app.segmentedControls["readingFlow"].buttons[flow].tap()
            surface.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.2)).tap()
            XCTAssertFalse(app.otherElements["readerError"].exists)
            capture("Sparse popular import opened in \(flow)")
        }
    }
    @MainActor func testSparsePopularDetailsFailureCanRetryAndUnsupportedIsDistinct() {
        for scenario in ["failure", "unsupported"] {
            let app = launch(details:scenario)
            openDiscover(app)
            XCTAssertTrue(app.buttons["catalogBook-sample"].waitForExistence(timeout:10));app.buttons["catalogBook-sample"].tap()
            if scenario == "failure" {
                XCTAssertTrue(app.staticTexts["catalogDetailsError"].waitForExistence(timeout:10))
                XCTAssertFalse(app.staticTexts["Leaf does not support this edition’s format. Choose another book or edition."].exists)
                app.buttons["retryCatalogDetails"].tap()
                XCTAssertTrue(app.staticTexts["catalogDetailsError"].waitForExistence(timeout:10))
                XCTAssertTrue(app.buttons["retryCatalogDetails"].isEnabled)
            } else {
                XCTAssertTrue(app.staticTexts["Leaf does not support this edition’s format. Choose another book or edition."].waitForExistence(timeout:10))
                XCTAssertFalse(app.buttons["retryCatalogDetails"].exists)
            }
            XCTAssertFalse(app.buttons["catalogAddBook"].exists)
            capture("Sparse popular details \(scenario)")
            app.navigationBars.buttons["Z-Library"].tap()
            XCTAssertTrue(app.staticTexts["Most popular"].waitForExistence(timeout:5))
            app.terminate()
        }
    }
    @MainActor func testWebsiteDismissalCapturesContextWithoutCheckConnectionAndSurvivesRelaunch() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launchEnvironment = ["LEAF_UI_TEST_ID": UUID().uuidString, "LEAF_UI_ZLIB_MOCK": "1", "LEAF_UI_ZLIB_WEBSITE_FIXTURE": "1"]
        // Strict portrait workflow: do not change device orientation while another slot rotates.
        app.launch()
        openDiscover(app)
        XCTAssertTrue(app.buttons["Z-Library connection"].waitForExistence(timeout: 10))
        app.buttons["Z-Library connection"].tap(); app.buttons["zlibraryPreviewConnect"].tap()
        XCTAssertTrue(app.buttons["zlibraryCheckWebsite"].waitForExistence(timeout: 10))
        app.buttons["zlibraryCheckWebsite"].tap()
        XCTAssertTrue(app.webViews.staticTexts["Offline connection fixture"].waitForExistence(timeout: 10))
        let check = app.buttons["Check connection"]
        expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: check); waitForExpectations(timeout: 10)
        assertWebsiteFixtureHasVisibleText(app)
        capture("Website identity ready before connection check")
        app.buttons["Cancel"].tap() // Refresh an already verified account without Check connection.
        XCTAssertTrue(app.buttons["catalogBook-sample"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["zlibraryCheckWebsite"].exists)
        capture("Catalog recovered by closing website")
        app.terminate(); app.launch()
        openDiscover(app)
        XCTAssertTrue(app.buttons["catalogBook-sample"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["zlibraryCheckWebsite"].exists)
        XCTAssertFalse(app.buttons["connectZLibrary"].exists)
        capture("Refreshed website session restored after relaunch")
    }
    @MainActor func testSavedConnectionLoadsWithoutWebsiteAfterRepeatedRelaunch() {
        let app = launch()
        openDiscover(app)
        XCTAssertTrue(app.buttons["Z-Library connection"].waitForExistence(timeout: 10))
        app.buttons["Z-Library connection"].tap()
        app.buttons["zlibraryPreviewConnect"].tap()
        XCTAssertTrue(app.buttons["catalogBook-sample"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["connectZLibrary"].exists)
        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
            app.terminate(); XCUIDevice.shared.orientation = orientation; app.launch()
            openDiscover(app)
            XCTAssertTrue(app.buttons["catalogBook-sample"].waitForExistence(timeout: 10))
            XCTAssertFalse(app.buttons["connectZLibrary"].exists)
            XCTAssertFalse(app.buttons["zlibraryCheckWebsite"].exists)
            app.buttons["Z-Library connection"].tap()
            XCTAssertTrue(app.staticTexts["Account connected"].waitForExistence(timeout: 5))
            capture("Restored catalog account \(orientation.rawValue)")
            app.buttons["Close connection"].tap()
            expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.staticTexts["Loading popular books…"])
            waitForExpectations(timeout: 10)
            XCTAssertTrue(app.buttons["catalogBook-sample"].waitForExistence(timeout: 10))
            capture("Restored popular catalog \(orientation.rawValue)")
        }
        XCUIDevice.shared.orientation = .portrait
    }
    @MainActor func testClosingAndReopeningWebsiteKeepsItsBrowserDocument() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launchEnvironment = ["LEAF_UI_TEST_ID": UUID().uuidString, "LEAF_UI_ZLIB_MOCK": "1", "LEAF_UI_ZLIB_WEBSITE_FIXTURE": "1"]
        // Strict portrait workflow: do not change device orientation while another slot rotates.
        app.launch()
        openDiscover(app)
        XCTAssertTrue(app.buttons["Z-Library connection"].waitForExistence(timeout: 10))
        app.buttons["Z-Library connection"].tap(); app.buttons["zlibraryPreviewConnect"].tap()
        XCTAssertTrue(app.buttons["zlibraryCheckWebsite"].waitForExistence(timeout: 10))
        app.buttons["zlibraryCheckWebsite"].tap()
        let draft = app.webViews.textFields["Website draft"]
        XCTAssertTrue(draft.waitForExistence(timeout: 10))
        draft.tap(); draft.typeText("Keep my website draft")
        assertWebsiteFixtureHasVisibleText(app)
        capture("Offline website draft before closing")
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["catalogBook-sample"].waitForExistence(timeout: 10))
        app.buttons["Z-Library connection"].tap()
        app.buttons["zlibrarySignIn"].tap()
        XCTAssertTrue(draft.waitForExistence(timeout: 10))
        XCTAssertEqual(draft.value as? String, "Keep my website draft")
        assertWebsiteFixtureHasVisibleText(app)
        capture("Retained website document after reopening")
        app.buttons["Check connection"].tap()
        XCTAssertTrue(app.staticTexts["Account connected"].waitForExistence(timeout: 10))
        app.buttons["Close connection"].tap()
        XCTAssertTrue(app.buttons["catalogBook-sample"].waitForExistence(timeout: 10))
    }
    /// Opens the offline website sheet of a verified preview account.
    @MainActor private func openWebsiteFixture(processEnd: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launchEnvironment = ["LEAF_UI_TEST_ID": UUID().uuidString, "LEAF_UI_ZLIB_MOCK": "1", "LEAF_UI_ZLIB_WEBSITE_FIXTURE": "1"]
        if processEnd { app.launchEnvironment["LEAF_UI_ZLIB_WEBSITE_PROCESS_END"] = "1" }
        // Strict portrait workflow: do not change device orientation while another slot rotates.
        app.launch()
        openDiscover(app)
        XCTAssertTrue(app.buttons["Z-Library connection"].waitForExistence(timeout: 10))
        app.buttons["Z-Library connection"].tap(); app.buttons["zlibraryPreviewConnect"].tap()
        XCTAssertTrue(app.buttons["zlibraryCheckWebsite"].waitForExistence(timeout: 10))
        app.buttons["zlibraryCheckWebsite"].tap()
        XCTAssertTrue(app.webViews.staticTexts["Offline connection fixture"].waitForExistence(timeout: 10))
        expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: app.buttons["Check connection"]); waitForExpectations(timeout: 10)
        return app
    }
    @MainActor func testWebsiteAddressReceiptAndLogBeforeConnectionCheck() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launchEnvironment = ["LEAF_UI_TEST_ID": UUID().uuidString, "LEAF_UI_ZLIB_MOCK": "1",
                                 "LEAF_UI_ZLIB_WEBSITE_FIXTURE": "1"]
        app.launch()
        openDiscover(app)
        app.buttons["Z-Library connection"].tap()
        let address = app.textFields["zlibraryAddress"]
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        address.tap()
        address.typeText(".test")
        let save = app.buttons["Save website address"]
        save.leafTapVisible(in: app)
        XCTAssertTrue(app.staticTexts["Website address saved"].waitForExistence(timeout: 8))
        capture("Website address save receipt")
        address.tap()
        address.typeText("/invalid")
        save.leafTapVisible(in: app)
        XCTAssertTrue(app.staticTexts["Enter an HTTPS website address without a path, port, or sign-in details."].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Website address saved"].exists)
        capture("Invalid website address and validation message")

        app.buttons["Close connection"].tap()
        app.buttons["Z-Library connection"].tap()
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        XCTAssertEqual(address.value as? String, "https://catalog.example.test")
        let signIn = app.buttons["zlibrarySignIn"]
        signIn.leafTapVisible(in: app)
        XCTAssertTrue(app.webViews.staticTexts["Offline connection fixture"].waitForExistence(timeout: 10))
        let log = app.buttons["zlibraryWebsiteLog"]
        XCTAssertTrue(log.waitForExistence(timeout: 5))
        capture("Connection website with Website log available before a check")
        log.tap()
        XCTAssertTrue(app.staticTexts["zlibraryWebsiteLogText"].waitForExistence(timeout: 5))
        capture("Website log opened without checking the connection")
    }

    @MainActor private func revealLibraryCatalogControl(_ control: XCUIElement, near fraction: CGFloat = 0.35,
                                                         app: XCUIApplication) {
        XCTAssertTrue(control.waitForExistence(timeout: 10))
        let target = app.frame.height * fraction
        for _ in 0..<12 {
            let distance = target - control.frame.midY
            if abs(distance) < 45, visibleFrame(of: control, in: app).height >= 25 { return }
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.51, dy: distance < 0 ? 0.50 : 0.28))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: max(-175, min(175, distance)))),
                        withVelocity: .slow, thenHoldForDuration: 0.1)
        }
    }

    @MainActor private func revealLibraryCatalogShelf(_ app: XCUIApplication) {
        revealLibraryCatalogControl(app.staticTexts["discoverShelfTitle"], app: app)
    }

    @MainActor func testLibraryDetailAddsFromColdSavedAccount() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launchEnvironment = ["LEAF_UI_TEST_ID": UUID().uuidString, "LEAF_UI_ZLIB_MOCK": "1",
                                 "LEAF_UI_BESTSELLERS_MOCK": "1", "LEAF_UI_ZLIB_SHELF": "1",
                                 "LEAF_UI_BESTSELLERS_SLOW_DOWNLOAD": "1"]
        app.launch()
        revealLibraryCatalogShelf(app)
        XCTAssertEqual(app.staticTexts["discoverShelfTitle"].label, "Recommended for you")
        let shelfBook = app.buttons["discoverShelfBook-best-nonfiction6"]
        XCTAssertTrue(shelfBook.waitForExistence(timeout: 10))
        tapVisibleCentre(of: shelfBook, in: app)
        let add = app.buttons["catalogAddBook"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        XCTAssertEqual(add.label, "Add to library")
        capture("Library catalog detail before saved-account verification")
        add.tap()
        let notice = app.staticTexts["Keep this page open while the book downloads."]
        XCTAssertTrue(notice.waitForExistence(timeout: 5))
        capture("Library catalog detail during download")
        // The detail sheet covers the Library tab bar behind it.
        XCTAssertTrue(app.frame.contains(notice.frame), "The download notice is in the sheet")
        XCTAssertGreaterThanOrEqual(notice.frame.minY, add.frame.maxY - 1)
        XCTAssertTrue(app.buttons["catalogViewLibrary"].waitForExistence(timeout: 30))
    }

    // The phone showed a blank sheet, "The website stopped responding" and a disabled Check
    // connection: the page's process had ended and nothing loaded the website again.
    @MainActor func testWebsiteSheetLoadsAgainAfterItsPageStopsAndReloadStartsOver() {
        continueAfterFailure = false
        let app = openWebsiteFixture(processEnd: true)
        let heading = app.webViews.staticTexts["Offline connection fixture"], check = app.buttons["Check connection"]
        let end = app.buttons["zlibraryWebsiteEndProcess"], enabled = NSPredicate(format: "enabled == true")
        XCTAssertTrue(app.buttons["zlibraryWebsiteReload"].exists, "Reload is offered before anything goes wrong")
        // Each load of the fixture page writes its own time, so a new page is told from the old one.
        let load = app.webViews.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Fixture load'")).firstMatch
        XCTAssertTrue(load.waitForExistence(timeout: 5))
        let first = load.label
        capture("Website sheet before its page stops")
        end.tap()
        // Once is recovered without the reader doing anything.
        expectation(for: NSPredicate(format: "exists == true AND label != %@", first), evaluatedWith: load); waitForExpectations(timeout: 15)
        XCTAssertTrue(heading.exists, "The website is loaded again")
        expectation(for: enabled, evaluatedWith: check); waitForExpectations(timeout: 10)
        XCTAssertFalse(app.staticTexts["zlibraryWebsiteMessage"].exists)
        assertWebsiteFixtureHasVisibleText(app)
        let second = load.label
        capture("Website sheet loaded again by itself")
        // Twice in a row is not repeated for ever: the sheet says so and Reload starts over.
        end.tap()
        let message = app.staticTexts["zlibraryWebsiteMessage"]
        XCTAssertTrue(message.waitForExistence(timeout: 10))
        XCTAssertTrue(message.label.contains("Reload"), message.label)
        XCTAssertFalse(check.isEnabled)
        XCTAssertFalse(heading.exists)
        capture("Website sheet after its page stopped twice")
        app.buttons["zlibraryWebsiteReload"].tap()
        expectation(for: NSPredicate(format: "exists == true AND label != %@", second), evaluatedWith: load); waitForExpectations(timeout: 15)
        XCTAssertTrue(heading.exists)
        expectation(for: enabled, evaluatedWith: check); waitForExpectations(timeout: 10)
        XCTAssertFalse(message.exists)
        assertWebsiteFixtureHasVisibleText(app)
        capture("Website sheet after Reload")
        // The reader can finish connecting.
        check.tap()
        XCTAssertTrue(app.buttons["catalogBook-sample"].waitForExistence(timeout: 10))
    }
    /// Opens the offline website sheet of a verified preview account while its first load never starts.
    @MainActor private func openStalledWebsite(theme: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launchEnvironment = ["LEAF_UI_TEST_ID": UUID().uuidString, "LEAF_UI_ZLIB_MOCK": "1", "LEAF_UI_ZLIB_WEBSITE_FIXTURE": "1", "LEAF_UI_ZLIB_WEBSITE_STALL": "1"]
        app.launch()
        chooseTheme(theme, in: app)
        openDiscover(app)
        XCTAssertTrue(app.buttons["Z-Library connection"].waitForExistence(timeout: 10))
        app.buttons["Z-Library connection"].tap(); app.buttons["zlibraryPreviewConnect"].tap()
        XCTAssertTrue(app.buttons["zlibraryCheckWebsite"].waitForExistence(timeout: 10))
        app.buttons["zlibraryCheckWebsite"].tap()
        XCTAssertTrue(app.buttons["Check connection"].waitForExistence(timeout: 10))
        return app
    }
    @MainActor private func chooseTheme(_ theme: String, in app: XCUIApplication) {
        app.tabBars.buttons["Settings"].leafTapVisible(in: app); XCTAssertTrue(app.tabBars.buttons["Settings"].isSelected)
        app.buttons[theme + " theme"].leafTapVisible(in: app)
    }
    /// How clearly a button's label stands out from its fill, measured on its rendered pixels:
    /// the WCAG contrast ratio between the commonest brightness in the middle of the button
    /// (the fill) and the brightness furthest from it that at least 1 % of that area has (the label).
    @MainActor private func labelContrast(of button: XCUIElement, _ name: String) -> Double {
        guard let image = button.screenshot().image.cgImage else { XCTFail("Missing button pixels"); return 0 }
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { XCTFail("Missing bitmap"); return 0 }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        func linear(_ value: UInt8) -> Double { let v = Double(value) / 255; return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        var buckets = [Int](repeating: 0, count: 101), sums = [Double](repeating: 0, count: 101), total = 0
        // The middle of the button: its label, clear of the rounded ends and the edge.
        for y in (height * 3 / 10)..<(height * 7 / 10) {
            for x in (width / 4)..<(width * 3 / 4) {
                let i = (y * width + x) * 4
                let luminance = 0.2126 * linear(pixels[i]) + 0.7152 * linear(pixels[i + 1]) + 0.0722 * linear(pixels[i + 2])
                let bucket = min(100, Int(luminance * 100))
                buckets[bucket] += 1; sums[bucket] += luminance; total += 1
            }
        }
        guard total > 0, let fill = buckets.indices.max(by: { buckets[$0] < buckets[$1] }) else { XCTFail("Empty button"); return 0 }
        let label = buckets.indices.filter { buckets[$0] * 100 >= total }.max { abs($0 - fill) < abs($1 - fill) } ?? fill
        let a = sums[fill] / Double(buckets[fill]), b = sums[label] / Double(max(1, buckets[label]))
        let ratio = (max(a, b) + 0.05) / (min(a, b) + 0.05)
        let note = XCTAttachment(string: String(format: "%@: label-to-fill contrast %.2f (fill brightness %.3f, label brightness %.3f)", name, ratio, a, b))
        note.name = "Contrast: " + name; note.lifetime = .keepAlways; add(note)
        return ratio
    }
    // 1.47.7 on the phone: the sheet stayed blank on "Loading…" and Check connection was dark
    // text on a dark button. Whatever WebKit does or does not report, the sheet says in time
    // that it is waiting, offers what its browser did to read and copy, and Reload starts over.
    @MainActor func testWebsiteThatNeverStartsLoadingSaysSoShowsItsLogAndReloads() {
        continueAfterFailure = false
        let app = openStalledWebsite(theme: "Night")
        let check = app.buttons["Check connection"], message = app.staticTexts["zlibraryWebsiteMessage"]
        XCTAssertFalse(check.isEnabled)
        XCTAssertTrue(app.descendants(matching: .any)["zlibraryWebsiteLoading"].waitForExistence(timeout: 3), "A waiting sheet says it is loading")
        capture("Night website sheet waiting")
        XCTAssertGreaterThanOrEqual(labelContrast(of: check, "Night, button off"), 3, "The label of the button that is off can be read")
        XCTAssertTrue(message.waitForExistence(timeout: 12), "The wait is announced although no load was ever reported")
        XCTAssertTrue(message.label.contains("taking a long time"), message.label)
        XCTAssertTrue(message.label.contains("Details: 0 loads"), message.label)
        XCTAssertFalse(app.descendants(matching: .any)["zlibraryWebsiteLoading"].exists)
        XCTAssertFalse(check.isEnabled)
        capture("Night website sheet after waiting too long")
        app.buttons["zlibraryWebsiteLog"].tap()
        let log = app.staticTexts["zlibraryWebsiteLogText"]
        XCTAssertTrue(log.waitForExistence(timeout: 5))
        for line in ["Z-Library website log", "sheet opened", "load asked", "waited too long"] { XCTAssertTrue(log.label.contains(line), "\(line): \(log.label)") }
        XCTAssertFalse(log.label.contains("refreshed-preview"), "No cookie value is in the log")
        XCTAssertTrue(log.label.contains("browser · Mozilla"), "The log says what Leaf’s browser calls itself: \(log.label)")
        // The connection test: here a fixture, which loads nothing.
        app.buttons["zlibraryWebsiteTest"].tap()
        let reading = app.staticTexts["zlibraryWebsiteTestReading"]
        XCTAssertTrue(reading.waitForExistence(timeout: 5))
        XCTAssertTrue(reading.label.contains("fixture"), reading.label)
        XCTAssertTrue(log.label.contains("test finished"), log.label)
        let copy = app.buttons["zlibraryWebsiteLogCopy"]
        copy.tap()
        expectation(for: NSPredicate(format: "label == 'Copied'"), evaluatedWith: copy); waitForExpectations(timeout: 5)
        capture("Night website log")
        app.buttons["Done"].tap()
        app.buttons["zlibraryWebsiteReload"].tap()
        XCTAssertTrue(app.webViews.staticTexts["Offline connection fixture"].waitForExistence(timeout: 10))
        expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: check); waitForExpectations(timeout: 10)
        XCTAssertFalse(message.exists)
        assertWebsiteFixtureHasVisibleText(app)
        capture("Night website sheet after Reload")
        XCTAssertGreaterThanOrEqual(labelContrast(of: check, "Night, button on"), 3)
    }
    // Check connection in every theme, on and off.
    @MainActor func testCheckConnectionCanBeReadInEveryTheme() {
        continueAfterFailure = false
        let app = openStalledWebsite(theme: "Day")
        let check = app.buttons["Check connection"], heading = app.webViews.staticTexts["Offline connection fixture"]
        XCTAssertFalse(check.isEnabled)
        capture("Day website sheet, button off")
        XCTAssertGreaterThanOrEqual(labelContrast(of: check, "Day, button off"), 3, "The label of the button that is off can be read")
        app.buttons["zlibraryWebsiteReload"].tap()
        for theme in ["Day", "Paper", "Sepia", "Sage", "Night", "Dusk", "Black"] {
            if theme != "Day" {
                // Closing the website lets the catalog recover, so from here the sheet is
                // opened from Connection, where it sits on top of the Connection sheet.
                app.buttons["Cancel"].tap()
                if app.buttons["Close connection"].waitForExistence(timeout: 2) { app.buttons["Close connection"].tap() }
                XCTAssertTrue(app.buttons["catalogBook-sample"].waitForExistence(timeout: 10), theme)
                chooseTheme(theme, in: app)
                openDiscover(app)
                XCTAssertTrue(app.buttons["Z-Library connection"].waitForExistence(timeout: 10), theme)
                app.buttons["Z-Library connection"].tap()
                XCTAssertTrue(app.buttons["zlibrarySignIn"].waitForExistence(timeout: 10), theme)
                app.buttons["zlibrarySignIn"].tap()
            }
            XCTAssertTrue(heading.waitForExistence(timeout: 10), theme)
            expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: check); waitForExpectations(timeout: 10)
            capture(theme + " website sheet, button on")
            XCTAssertGreaterThanOrEqual(labelContrast(of: check, theme + ", button on"), 3, theme)
        }
    }
    @MainActor func testRepeatedSearchPopularNavigationReusesResultsAndRefreshShowsAccessCheck() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launchEnvironment = ["LEAF_UI_TEST_ID": UUID().uuidString, "LEAF_UI_ZLIB_MOCK": "1", "LEAF_UI_ZLIB_REPEAT_GUARD": "1", "LEAF_UI_SCENE_GEOMETRY_FIXTURE": "1"]
        registerSceneGeometryCleanup(app: app)
        for landscape in [false, true] {
            app.launch()
            setReaderOrientation(landscape ? .landscapeRight : .portrait, app: app)
            if landscape {
                expectation(for: NSPredicate { _, _ in app.windows.firstMatch.frame.width > app.windows.firstMatch.frame.height }, evaluatedWith: app)
                waitForExpectations(timeout: 10)
            }
            openDiscover(app)
            let loaded = app.buttons["catalogBook-sample2"].waitForExistence(timeout: 10)
            if !loaded { capture("Initial catalog failure"); print(app.debugDescription) }
            XCTAssertTrue(loaded)
            for _ in 0..<5 {
                search("books", app: app)
                XCTAssertTrue(app.buttons["catalogBook-sample"].waitForExistence(timeout: 5))
                XCTAssertFalse(app.buttons["catalogBook-sample2"].exists)
                XCTAssertFalse(app.buttons["zlibraryCheckWebsite"].exists)
                app.buttons["zlibraryClearSearch"].tap()
                XCTAssertTrue(app.buttons["catalogBook-sample2"].waitForExistence(timeout: 5))
                XCTAssertTrue(app.staticTexts["zlibrarySavedResults"].exists)
                XCTAssertFalse(app.buttons["zlibraryCheckWebsite"].exists)
            }
            capture("Saved lists after ten view switches \(landscape ? "landscape" : "portrait")")
            // A deliberate refresh still performs a request and presents the real failure.
            tapRefresh(app)
            XCTAssertTrue(app.buttons["zlibraryCheckWebsite"].waitForExistence(timeout: 10))
            XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "browser access check")).firstMatch.exists)
            let message = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "browser access check")).firstMatch
            let catalogScroll = app.scrollViews.containing(.textField, identifier: "zlibrarySearchField").firstMatch
            revealCatalogElement(message, app: app)
            capture("Explicit refresh access check retains loaded books \(landscape ? "landscape" : "portrait")")
            catalogScroll.swipeUp()
            XCTAssertTrue(app.buttons["catalogBook-sample2"].waitForExistence(timeout: 5))
            capture("Loaded books retained after explicit refresh failure \(landscape ? "landscape" : "portrait")")
            app.terminate()
        }
        XCUIDevice.shared.orientation = .portrait
    }
    @MainActor func testSearchSucceedsWhilePopularRedirectDiagnosisRemainsReadable() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launchEnvironment = ["LEAF_UI_TEST_ID": UUID().uuidString, "LEAF_UI_ZLIB_MOCK": "1", "LEAF_UI_ZLIB_POPULAR_REDIRECT": "1", "LEAF_UI_SCENE_GEOMETRY_FIXTURE": "1", "LEAF_UI_ZLIB_TRACE": "1"]
        registerSceneGeometryCleanup(app: app)
        app.launch(); setReaderOrientation(.portrait, app: app)
        openDiscover(app)
        XCTAssertTrue(app.buttons["catalogBook-sample"].waitForExistence(timeout: 10))
        app.buttons["Z-Library connection"].tap(); app.buttons["zlibraryPreviewConnect"].tap()
        XCTAssertTrue(app.buttons["zlibraryCheckWebsite"].waitForExistence(timeout: 10))
        search("The Art of Noticing", app: app)
        XCTAssertTrue(app.buttons["catalogBook-sample"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["zlibraryCheckWebsite"].exists)
        app.buttons["zlibraryClearSearch"].tap()
        XCTAssertTrue(app.buttons["zlibraryCheckWebsite"].waitForExistence(timeout: 10))
        app.buttons["Request details"].tap()
        let details = app.staticTexts["zlibraryRequestDiagnostic"]
        XCTAssertTrue(details.waitForExistence(timeout: 5))
        XCTAssertTrue(details.label.contains("HTTP 307"))
        XCTAssertTrue(details.label.contains("Redirect target: same URL · reason: same URL refused"))
        XCTAssertTrue(details.label.contains("access-check marker: DiamWall"))
        XCTAssertFalse(details.label.contains("fixture-only"))
        capture("Popular307 diagnostic after successful search portrait")
        // Request actual scene geometry after relaunch; keep the window assertion
        // independent of the simulator's physical-device motion delivery.
        app.terminate()
        app.launch()
        setReaderOrientation(.landscapeRight, app: app)
        let window = app.windows.firstMatch
        expectation(for: NSPredicate { _, _ in window.frame.width > window.frame.height }, evaluatedWith: window)
        waitForExpectations(timeout: 10)
        openDiscover(app)
        XCTAssertTrue(app.buttons["zlibraryCheckWebsite"].waitForExistence(timeout: 10))
        search("The Art of Noticing", app: app)
        XCTAssertTrue(app.buttons["catalogBook-sample"].waitForExistence(timeout: 10))
        app.buttons["zlibraryClearSearch"].tap()
        XCTAssertTrue(app.buttons["zlibraryCheckWebsite"].waitForExistence(timeout: 10))
        revealCatalogElement(app.buttons["Request details"], app: app)
        app.buttons["Request details"].tap()
        let landscapeDetails = app.staticTexts["zlibraryRequestDiagnostic"]
        XCTAssertTrue(landscapeDetails.waitForExistence(timeout: 5))
        revealCatalogElement(landscapeDetails, app: app)
        XCTAssertTrue(landscapeDetails.label.contains("reason: same URL refused"))
        XCTAssertFalse(landscapeDetails.label.contains("fixture-only"))
        capture("Popular307 diagnostic landscape")
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
    }
    @MainActor func testVerifiedAccountWithUnavailableFeedShowsWebsiteAccessWithoutSigningOut() {
        let app = launch(feedFailure:true)
        openDiscover(app)
        XCTAssertTrue(app.buttons["Z-Library connection"].waitForExistence(timeout:10))
        app.buttons["Z-Library connection"].tap()
        XCTAssertTrue(app.buttons["zlibraryPreviewConnect"].waitForExistence(timeout:5))
        app.buttons["zlibraryPreviewConnect"].tap()
        XCTAssertTrue(app.staticTexts["Your account is connected, but the website did not return popular-book data. Open the website to check access, then try again."].waitForExistence(timeout:10))
        XCTAssertTrue(app.buttons["zlibraryCheckWebsite"].exists)
        XCTAssertFalse(app.buttons["connectZLibrary"].exists)
        app.buttons["Request details"].tap()
        XCTAssertTrue(app.staticTexts["zlibraryRequestDiagnostic"].waitForExistence(timeout:5))
        capture("Verified account with feed unavailable portrait")
        XCUIDevice.shared.orientation = .landscapeLeft
        capture("Verified account with feed unavailable landscape")
        XCUIDevice.shared.orientation = .portrait
        app.buttons["Z-Library connection"].tap()
        XCTAssertTrue(app.staticTexts["Account connected"].waitForExistence(timeout:5))
        XCTAssertTrue(app.staticTexts["Preview account"].exists)
        app.buttons["Close connection"].tap()
        app.terminate();app.launch()
        openDiscover(app)
        XCTAssertTrue(app.buttons["zlibraryCheckWebsite"].waitForExistence(timeout:10))
        XCTAssertFalse(app.buttons["connectZLibrary"].exists)
    }
    @MainActor func testSearchPaginationEmptyStateRetryAndReturnToPopular() {
        let app = launch()
        openDiscover(app)
        XCTAssertTrue(app.buttons["catalogBook-sample"].waitForExistence(timeout:10))
        let field = app.textFields["zlibrarySearchField"]
        field.tap();field.typeText("9781234567890 + C++")
        capture("Catalog search composing")
        app.buttons["zlibrarySubmitSearch"].tap()
        XCTAssertTrue(app.staticTexts["Search results"].waitForExistence(timeout:5))
        XCTAssertTrue(app.buttons["catalogBook-sample"].waitForExistence(timeout:5))
        XCTAssertFalse(app.buttons["catalogBook-sample2"].exists)
        capture("Catalog search results portrait")
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.buttons["catalogBook-sample"].waitForExistence(timeout:5))
        capture("Catalog search results landscape")
        XCUIDevice.shared.orientation = .portrait
        app.buttons["catalogBook-sample"].tap()
        XCTAssertTrue(app.navigationBars["Book details"].waitForExistence(timeout:5))
        app.navigationBars.buttons["Z-Library"].tap()
        XCTAssertTrue(app.staticTexts["Search results"].waitForExistence(timeout:5))
        XCTAssertEqual(field.value as? String,"9781234567890 + C++")
        XCTAssertTrue(app.buttons["zlibraryLoadMore"].waitForExistence(timeout:5))
        app.buttons["zlibraryLoadMore"].tap()
        XCTAssertTrue(app.buttons["catalogBook-sample2"].waitForExistence(timeout:5))
        XCTAssertEqual(app.buttons.matching(identifier:"catalogBook-sample").count,1)
        XCTAssertFalse(app.buttons["zlibraryLoadMore"].exists)
        search("no matches",app:app)
        XCTAssertTrue(app.staticTexts["No books found"].waitForExistence(timeout:5))
        XCTAssertFalse(app.buttons["catalogBook-sample"].exists)
        capture("Catalog search no results")
        search("unavailable",app:app)
        XCTAssertTrue(app.staticTexts["Could not search books"].waitForExistence(timeout:5))
        app.buttons["Request details"].tap()
        XCTAssertTrue(app.staticTexts["zlibraryRequestDiagnostic"].label.hasPrefix("POST /eapi/book/search"))
        app.buttons["Try again"].tap()
        XCTAssertTrue(app.staticTexts["Could not search books"].waitForExistence(timeout:5))
        XCTAssertEqual(field.value as? String,"unavailable")
        capture("Catalog search failure")
        app.buttons["zlibraryClearSearch"].tap()
        XCTAssertTrue(app.staticTexts["Most popular"].waitForExistence(timeout:5))
        XCTAssertTrue(app.buttons["catalogBook-sample2"].waitForExistence(timeout:5))
        XCTAssertFalse(app.staticTexts["Could not search books"].exists)
    }
    @MainActor func testCatalogAndConnectionUseTheSelectedAppTheme() {
        let app = launch()
        app.selectTab("Settings")
        app.buttons["Dusk theme"].tap()
        XCTAssertTrue(app.buttons["Dusk theme"].isSelected)
        app.selectTab("Library")
        openDiscover(app)
        XCTAssertTrue(app.buttons["catalogBook-sample"].waitForExistence(timeout: 10))
        capture("Dusk catalog")
        let search = app.textFields["zlibrarySearchField"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap(); search.typeText("stars")
        app.buttons["zlibrarySubmitSearch"].tap()
        XCTAssertTrue(app.staticTexts["Search results"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["catalogBook-sample"].waitForExistence(timeout: 5))
        capture("Dusk catalog search results")
        app.buttons["catalogBook-sample"].tap()
        XCTAssertTrue(app.buttons["catalogAddBook"].waitForExistence(timeout: 5))
        capture("Dusk book details and filled action")
        app.buttons["catalogAddBook"].tap()
        XCTAssertTrue(app.textFields["zlibraryAddress"].waitForExistence(timeout: 5))
        capture("Dusk catalog connection")
    }
    @MainActor func testLibraryManualCatalogSearchStillWorksWithAnOwnedMatch() {
        continueAfterFailure = false
        let app = launch(shelf: true)
        let search = app.textFields["librarySearch"]
        revealLibraryCatalogControl(search, app: app)
        tapVisibleCentre(of: search, in: app)
        search.typeText("The Art of Noticing")
        let manual = app.buttons["librarySearchZLibrary"]
        XCTAssertTrue(manual.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["librarySearchMatch-sample"].exists)
        revealLibraryCatalogControl(manual, near: 0.33, app: app)
        capture("Library manual Z-Library search remains available for an owned title")
        tapVisibleCentre(of: manual, in: app)
        XCTAssertTrue(app.staticTexts["Search results"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.textFields["zlibrarySearchField"].value as? String, "The Art of Noticing")
        XCTAssertTrue(app.buttons["catalogBook-sample"].waitForExistence(timeout: 10))
    }

    @MainActor func testLibraryShelfSeeAllSearchFallbackRecommendationsAndRelaunch() {
        continueAfterFailure = false
        let app = launch(sceneGeometry: true, shelf: true)
        let title = app.staticTexts["discoverShelfTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertEqual(title.label, "Popular on Z-Library")
        let popular = app.buttons["discoverShelfBook-sample2"]
        revealLibraryCatalogShelf(app)
        XCTAssertTrue(popular.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["addFromZLibrary"].exists)
        XCTAssertTrue(app.buttons["importBooks"].label.contains("Import"))
        capture("Library popular shelf Day portrait")
        popular.tap()
        XCTAssertTrue(app.buttons["catalogAddBook"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.buttons["catalogAddBook"].label, "Connect to add book")
        capture("Shelf book details sheet")
        app.buttons["closeCatalogBook"].tap()
        XCTAssertTrue(popular.waitForExistence(timeout: 5))
        app.buttons["discoverSeeAll"].tap()
        XCTAssertTrue(app.tabBars.buttons["Discover"].isSelected)
        expectation(for: NSPredicate(format: "label == %@", "Most popular"), evaluatedWith: app.staticTexts["zlibraryFeedTitle"])
        waitForExpectations(timeout: 10)
        XCTAssertTrue(app.buttons["catalogBook-sample2"].waitForExistence(timeout: 10))
        capture("See all opens Discover popular")
        app.selectTab("Library")
        let field = app.textFields["librarySearch"]
        revealLibraryCatalogControl(field, app: app)
        tapVisibleCentre(of: field, in: app)
        field.typeText("Coast tides")
        // Typing keeps the field on screen; the shelves stay above it.
        assertOnScreen(field, in: app, "The library search field stays on screen while typing")
        XCTAssertGreaterThan(field.frame.minY, app.navigationBars.firstMatch.frame.maxY - 1)
        let fallback = app.buttons["librarySearchZLibrary"]
        XCTAssertTrue(fallback.waitForExistence(timeout: 5))
        XCTAssertTrue(fallback.label.contains("Coast tides"))
        XCTAssertTrue(app.buttons["librarySearchMatch-sample"].waitForExistence(timeout: 10))
        capture("Library search falls back to Z-Library")
        fallback.tap()
        XCTAssertTrue(app.tabBars.buttons["Discover"].isSelected)
        expectation(for: NSPredicate(format: "label == %@", "Search results"), evaluatedWith: app.staticTexts["zlibraryFeedTitle"])
        waitForExpectations(timeout: 10)
        XCTAssertEqual(app.textFields["zlibrarySearchField"].value as? String, "Coast tides")
        XCTAssertTrue(app.buttons["catalogBook-sample"].waitForExistence(timeout: 10))
        capture("Fallback search in Discover")
        app.buttons["Z-Library connection"].tap(); app.buttons["zlibraryPreviewConnect"].tap()
        XCTAssertTrue(app.buttons["catalogBook-sample"].waitForExistence(timeout: 10))
        app.selectTab("Settings"); app.buttons["Night theme"].tap(); app.selectTab("Library")
        app.buttons["libraryClearSearch"].tap()
        expectation(for: NSPredicate(format: "label == %@", "Recommended for you"), evaluatedWith: title)
        waitForExpectations(timeout: 10)
        let recommended = app.buttons["discoverShelfBook-recommended"]
        XCTAssertTrue(recommended.waitForExistence(timeout: 5))
        capture("Library recommendations shelf Night portrait")
        setReaderOrientation(.landscapeLeft, app: app)
        expectation(for: NSPredicate { _, _ in app.frame.width > app.frame.height }, evaluatedWith: app); waitForExpectations(timeout: 5)
        XCTAssertTrue(recommended.waitForExistence(timeout: 5))
        let library = app.scrollViews.firstMatch
        // Geometry, not isHittable: a fully shown shelf card can report unhittable on iOS 27.2.
        // Clearing the search leaves the page where it was, so the shelf may be above or below.
        for _ in 0..<8 where visibleFrame(of: recommended, in: app).height < 44 {
            let up = recommended.frame.midY < app.frame.midY
            library.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? 0.45 : 0.7)).press(forDuration: 0, thenDragTo: library.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? 0.7 : 0.45)))
        }
        let shown = visibleFrame(of: recommended, in: app)
        XCTAssertTrue(shown.width >= 44 && shown.height >= 44, "The recommended shelf book is on screen in landscape: \(recommended.frame), visible \(shown)")
        capture("Library recommendations shelf Night landscape")
        setReaderOrientation(.portrait, app: app)
        app.terminate(); app.launch(); setReaderOrientation(.portrait, app: app)
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertEqual(title.label, "Recommended for you")
        XCTAssertTrue(recommended.waitForExistence(timeout: 5))
        app.buttons["discoverSeeAll"].tap()
        expectation(for: NSPredicate(format: "label == %@", "Recommended"), evaluatedWith: app.staticTexts["zlibraryFeedTitle"])
        waitForExpectations(timeout: 10)
        app.selectTab("Library")
        recommended.tap()
        let add = app.buttons["catalogAddBook"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        expectation(for: NSPredicate(format: "label == %@ AND hittable == true", "Add to library"), evaluatedWith: add); waitForExpectations(timeout: 10)
        add.tap()
        XCTAssertTrue(app.buttons["catalogViewLibrary"].waitForExistence(timeout: 15))
        app.buttons["catalogViewLibrary"].tap()
        // A book already in the library leaves the shelf; an empty shelf is hidden.
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: recommended); waitForExpectations(timeout: 5)
        XCTAssertFalse(title.exists)
        capture("Added recommendation leaves the shelf")
    }

}
