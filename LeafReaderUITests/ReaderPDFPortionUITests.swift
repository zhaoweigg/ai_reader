import XCTest

final class ReaderPDFPortionUITests: XCTestCase {
    @MainActor private func launch(places: Bool = false, extraEnvironment: [String: String] = [:]) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launchEnvironment["LEAF_UI_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["LEAF_UI_SCENE_GEOMETRY_FIXTURE"] = "1"
        app.launchEnvironment["LEAF_UI_CHAT_MOCK"] = "1"
        if places { app.launchEnvironment["LEAF_UI_PLACES_FIXTURE"] = "1" }
        if !extraEnvironment.isEmpty {
            app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_GB"]
            app.launchEnvironment.merge(extraEnvironment) { _, extra in extra }
        }
        app.launch()
        registerSceneGeometryCleanup(app: app)
        setReaderOrientation(.portrait, app: app)
        return app
    }

    @MainActor private func open(_ title: String, in app: XCUIApplication) -> XCUIElement {
        tapVisibleLibraryCard(app.buttons["book-\(title)"], app: app)
        let pdf = app.descendants(matching: .any)["bookPDFView"].firstMatch
        XCTAssertTrue(pdf.waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["Opening your book…"].waitForNonExistence(timeout: 20))
        return pdf
    }

    @MainActor private func controls(_ app: XCUIApplication, pdf: XCUIElement) {
        let line = app.buttons["portionLine"]
        if !app.buttons["closeBook"].exists {
            pdf.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.34)).tap()
        }
        XCTAssertTrue(line.waitForExistence(timeout: 8), "The displayed PDF controls must include Today's portion")
    }

    @MainActor private func markFivePages(_ app: XCUIApplication, pdf: XCUIElement, to: String) {
        controls(app, pdf: pdf)
        app.buttons["portionLine"].tap()
        XCTAssertTrue(app.buttons["portionPages-5"].waitForExistence(timeout: 10))
        app.buttons["portionPages-5"].tap()
        let preview = app.descendants(matching: .any)["portionPreviewTo"].firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 8))
        XCTAssertTrue(preview.label.contains(to), "Preview: \(preview.label)")
        XCTAssertFalse(app.staticTexts["portionPaceNote"].exists)
        XCTAssertFalse(app.buttons["portionHowIRead"].exists)
        capture("PDF five-page preview")
        app.buttons["portionMark"].tap()
        XCTAssertTrue(app.buttons["portionMark"].waitForNonExistence(timeout: 8))
    }

    @MainActor private func go(to page: Int, in app: XCUIApplication, pdf: XCUIElement, scrollToRow: Bool = false) {
        controls(app, pdf: pdf)
        app.buttons["Contents"].tap()
        let pageRow = app.buttons["contentsChapter-pdf:\(page - 1)"]
        if scrollToRow {
            let contents = app.collectionViews.firstMatch
            XCTAssertTrue(contents.waitForExistence(timeout: 8))
            for _ in 0..<5 {
                if pageRow.isHittable { break }
                contents.swipeUp()
            }
        }
        XCTAssertTrue(pageRow.waitForExistence(timeout: 8))
        pageRow.tap()
        XCTAssertTrue(pageRow.waitForNonExistence(timeout: 8))
    }

    @MainActor private func dragPage(_ pdf: XCUIElement, from bottom: Double, to top: Double) {
        pdf.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: bottom))
            .press(forDuration: 0.05, thenDragTo: pdf.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: top)),
                   withVelocity: .slow, thenHoldForDuration: 0.2)
    }

    @MainActor private func checkCue(page: Int, app: XCUIApplication, pdf: XCUIElement, name: String,
                                     atEnd: Bool = false, above panel: XCUIElement? = nil) throws {
        let cue = app.staticTexts["readerPortionPDFCue"]
        let upperEdge = panel?.frame.minY ?? pdf.frame.maxY
        // After rotating a zoomed PDF, the final page is taller than the landscape
        // viewport. At the book's end a larger swipe can safely reach the bottom.
        let start = atEnd ? min(0.8, (upperEdge - pdf.frame.minY - 20) / pdf.frame.height) : 0.48
        let destination = atEnd ? min(0.21, start / 2) : 0.32
        for _ in 0..<(atEnd ? 10 : 5) {
            if cue.exists, cue.frame.maxY <= upperEdge { break }
            dragPage(pdf, from: start, to: destination)
        }
        XCTAssertTrue(cue.waitForExistence(timeout: 5))
        XCTAssertEqual(cue.label, "Stop after this page")
        let geometry = try XCTUnwrap(cue.value as? String)
        XCTAssertTrue(geometry.hasPrefix("page=\(page);bottom="), geometry)
        let bottom = try XCTUnwrap(Double(geometry.components(separatedBy: "bottom=").last ?? ""))
        XCTAssertGreaterThanOrEqual(cue.frame.minY, bottom + 2, "The cue must start below the PDF page")
        XCTAssertLessThanOrEqual(cue.frame.maxY, upperEdge, "The cue must clear the visible reading area")
        let wayBack = app.buttons["returnToReading"], dismiss = app.buttons["dismissReturnPoint"]
        if wayBack.exists, dismiss.exists {
            // The pill is as high as its label; its close button takes touches 14 points past the end.
            let pill = CGRect(x: wayBack.frame.minX, y: wayBack.frame.minY, width: dismiss.frame.maxX - 14 - wayBack.frame.minX, height: wayBack.frame.height)
            XCTAssertFalse(cue.frame.intersects(pill), "The way-back pill must clear the cue")
        }
        capture(name)
    }

    @MainActor func testFivePagesReachesTheEndOfNotesFromTheCoastWithZoomRotationAndChat() throws {
        let app = launch()
        let pdf = open("Notes from the Coast", in: app)
        XCTAssertFalse(app.staticTexts["readerPortionPDFCue"].exists)
        markFivePages(app, pdf: pdf, to: "the end of the book")
        controls(app, pdf: pdf)
        XCTAssertEqual(app.buttons["portionLine"].label, "Today · through p. 4")
        XCTAssertFalse(app.staticTexts["readerPortionPDFCue"].exists)
        go(to: 4, in: app, pdf: pdf)
        try checkCue(page: 4, app: app, pdf: pdf, name: "Notes from the Coast portrait", atEnd: true)
        let themes = app.buttons["openReaderThemes"]
        for theme in ["paper", "night", "day"] {
            themes.tap()
            let choice = app.buttons["quickTheme-\(theme)"]
            XCTAssertTrue(choice.waitForExistence(timeout: 5))
            choice.tap()
            XCTAssertTrue(choice.waitForNonExistence(timeout: 5))
            XCTAssertEqual(themes.value as? String, theme.capitalized)
            try checkCue(page: 4, app: app, pdf: pdf, name: "Notes from the Coast \(theme)", atEnd: true)
        }
        pdf.pinch(withScale: 1.45, velocity: 1.0)
        try checkCue(page: 4, app: app, pdf: pdf, name: "Notes from the Coast zoomed", atEnd: true)
        setReaderOrientation(.landscapeLeft, app: app)
        try checkCue(page: 4, app: app, pdf: pdf, name: "Notes from the Coast landscape", atEnd: true)
        setReaderOrientation(.portrait, app: app)
        app.buttons["openReaderChat"].tap()
        let close = app.buttons["closeReaderChat"]
        XCTAssertTrue(close.waitForExistence(timeout: 8))
        let panel = app.descendants(matching: .any)["readerChatPanel"].firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 8))
        try checkCue(page: 4, app: app, pdf: pdf, name: "Notes from the Coast with Ask Leaf", atEnd: true, above: panel)
        XCTAssertTrue(close.exists)
    }

    @MainActor func testSwipePastTheFivePageStopOffersAnotherFivePages() throws {
        let app = launch(places: true)
        let pdf = open("Garden Notes", in: app)
        markFivePages(app, pdf: pdf, to: "page 76") // The fixture opens on page 72 of 80.
        controls(app, pdf: pdf)
        XCTAssertEqual(app.buttons["portionLine"].label, "Today · through p. 76")
        go(to: 76, in: app, pdf: pdf)
        try checkCue(page: 76, app: app, pdf: pdf, name: "Garden Notes stop page")
        for _ in 0..<3 where app.staticTexts["readerPortionPDFCue"].exists {
            dragPage(pdf, from: 0.74, to: 0.25)
        }
        controls(app, pdf: pdf)
        XCTAssertEqual(app.buttons["portionLine"].label, "Past today's stop")
        XCTAssertFalse(app.staticTexts["readerPortionPDFCue"].exists)
        let another = app.buttons["portionLineAction"]
        XCTAssertEqual(another.label, "Another 5 pages")
        capture("Garden Notes past the stop")
        another.tap()
        XCTAssertTrue(app.buttons["portionPages-5"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["portionPages-5"].isSelected)
    }

    @MainActor func testPDFDatePlanCountsActualPagesAcrossTwoOpenings() throws {
        let december15 = Date(timeIntervalSince1970: 1_797_336_000)
        let bounds = CGRect(x: 0, y: 0, width: 300, height: 450)
        let fixture = UIGraphicsPDFRenderer(bounds: bounds).pdfData { document in
            for page in 1...120 {
                document.beginPage()
                // A rendered mark identifies each page without adding any PDF text.
                document.cgContext.fill(CGRect(x: 40, y: 100, width: 40 + page, height: 2))
            }
        }
        let app = launch(extraEnvironment: [
            "LEAF_UI_CONTENTS_BOOK": fixture.base64EncodedString(),
            "LEAF_UI_CONTENTS_LOCATOR": "pdf:40",
            "LEAF_UI_PORTION_CLOCK": "\(december15.timeIntervalSinceNow)@UTC"
        ])
        var pdf = open("Contents Location", in: app)
        expectPage(41, in: app, pdf: pdf)

        app.buttons["portionLine"].tap()
        let tabs = app.segmentedControls["portionTab"]
        XCTAssertTrue(tabs.buttons["Pages"].exists)
        tabs.buttons["Finish by"].tap()
        chooseDecember18(in: app)
        assertLabel("4, today included", id: "portionFinishByDays", in: app)
        assertLabel("Today · through p. 60", id: "portionPreviewShare", in: app)
        assertLabel("page 41", id: "portionPreviewFrom", in: app)
        capture("PDF date plan for 20 pages through page 60")
        app.buttons["portionMark"].tap()
        XCTAssertTrue(app.buttons["portionMark"].waitForNonExistence(timeout: 8))
        controls(app, pdf: pdf)
        assertLabel("Today · through p. 60", id: "portionLine", in: app)

        go(to: 60, in: app, pdf: pdf, scrollToRow: true)
        expectPage(60, in: app, pdf: pdf)
        XCTAssertEqual(app.staticTexts["readerProgressLabel"].label, "49%")
        capture("PDF slider reads 49 percent on the stop page")
        let returnToReading = app.buttons["returnToReading"]
        XCTAssertTrue(returnToReading.waitForExistence(timeout: 8))
        returnToReading.tap()
        expectPage(41, in: app, pdf: pdf)
        for firstUnread in 42...51 {
            app.buttons["nextPage"].tap()
            expectPage(firstUnread, in: app, pdf: pdf)
        }
        app.buttons["closeBook"].tap()
        XCTAssertTrue(app.buttons["featuredBook"].waitForExistence(timeout: 8))

        app.terminate()
        let december16 = december15.addingTimeInterval(86_400)
        app.launchEnvironment["LEAF_UI_PORTION_CLOCK"] = "\(december16.timeIntervalSinceNow)@UTC"
        app.launch()
        pdf = open("Contents Location", in: app)
        expectPage(51, in: app, pdf: pdf)
        assertLabel("Today · through p. 74", id: "portionLine", in: app)
        XCTAssertEqual(app.staticTexts["portionLineDate"].label, "Finish by 18 Dec")
        capture("PDF next day through page 74")
        app.buttons["portionLine"].tap()
        assertLabel("On track", id: "portionPlanFinishBy", in: app)
        assertLabel("70 pages · 3 days. 24 pages today, up from 20 at the start", id: "portionPlanNumbers", in: app)
        assertLabel("Through page 74", id: "portionToday", in: app)
        assertLabel("Just for today", id: "portionJustForToday", in: app)
        XCTAssertTrue(app.buttons["portionPages-5"].exists)
        XCTAssertFalse(app.buttons["portionMinutes-10"].exists)
        capture("PDF next-day share and pace")
    }

    @MainActor private func expectPage(_ number: Int, in app: XCUIApplication, pdf: XCUIElement) {
        controls(app, pdf: pdf)
        assertLabel("Page \(number) of 120", id: "readerChapterTitle", in: app)
    }

    @MainActor private func assertLabel(_ text: String, id: String, in app: XCUIApplication,
                                       file: StaticString = #filePath, line: UInt = #line) {
        let item = app.descendants(matching: .any)[id].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 12), id, file: file, line: line)
        let label = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", text), object: item)
        XCTAssertEqual(XCTWaiter.wait(for: [label], timeout: 10), .completed,
                       "\(id): expected \(text), found \(item.label)", file: file, line: line)
    }

    @MainActor private func chooseDecember18(in app: XCUIApplication) {
        let picker = app.descendants(matching: .any)["portionFinishByDate"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        tapVisibleCentre(of: picker, in: app)
        let day = app.datePickers.collectionViews.buttons.matching(NSPredicate(format: "label CONTAINS %@", " 18 ")).firstMatch
        let fallback = app.collectionViews.buttons.matching(NSPredicate(format: "label ENDSWITH %@", " 18")).firstMatch
        let target = day.waitForExistence(timeout: 5) ? day : fallback
        XCTAssertTrue(target.waitForExistence(timeout: 5), "18 December in the calendar")
        target.tap()
        if app.otherElements["PopoverDismissRegion"].waitForExistence(timeout: 2) {
            app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap()
        }
        XCTAssertTrue(app.buttons["DatePicker.NextMonth"].waitForNonExistence(timeout: 8))
    }
}
