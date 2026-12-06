import XCTest

final class AnnotationUITests: XCTestCase {
    private var geometryApp: XCUIApplication?
    @MainActor private func orient(_ direction: UIDeviceOrientation) {
        if let app = geometryApp, app.state == .runningForeground { setReaderOrientation(direction, app: app) }
        else { XCUIDevice.shared.orientation = direction }
    }
    @MainActor private func surface(_ app: XCUIApplication) -> XCUIElement {
        app.webViews["bookWebView"].exists ? app.webViews["bookWebView"] : app.descendants(matching: .any)["bookPDFView"].firstMatch
    }
    @MainActor private func openFeatured(_ app: XCUIApplication) {
        tapVisibleLibraryCard(app.buttons["featuredBook"], app: app)
    }
    @MainActor private func openAllBookNotes(_ app: XCUIApplication) {
        let bookmarks = app.tabBars.buttons["Bookmarks"]
        XCTAssertTrue(bookmarks.waitForExistence(timeout: 5))
        let frame = bookmarks.frame.intersection(app.frame)
        let geometry = XCTAttachment(string: "Bookmarks: \(bookmarks.frame); app: \(app.frame); selected before: \(bookmarks.isSelected)")
        geometry.name = "Bookmarks tab measured tap"; geometry.lifetime = .keepAlways; add(geometry)
        XCTAssertGreaterThanOrEqual(frame.width, 44); XCTAssertGreaterThanOrEqual(frame.height, 44)
        // On iOS 27.2 Button.tap opened Discover in failed relaunch checks.
        // Tap the measured center in this app's scene, then verify the destination.
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY)).tap()
        expectation(for: NSPredicate { _, _ in bookmarks.isSelected }, evaluatedWith: bookmarks)
        waitForExpectations(timeout: 5)
        XCTAssertTrue(app.navigationBars["Bookmarks"].waitForExistence(timeout: 5))
        let filter = app.segmentedControls["librarySavedPassageFilter"]
        XCTAssertTrue(filter.waitForExistence(timeout: 5))
        filter.buttons["Highlights & notes"].tap()
    }
    @MainActor private func settleNoteAnimation() {
        // The accessibility label updates before the native Play/Pause
        // crossfade finishes. Capture its resting appearance, not that blend.
        let settled = expectation(description: "Note controls finish their native transition")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { settled.fulfill() }
        wait(for: [settled], timeout: 3)
    }
    @MainActor private func controls(_ app: XCUIApplication) {
        XCTAssertTrue(surface(app).waitForExistence(timeout: 15))
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.staticTexts["Opening your book…"])
        waitForExpectations(timeout: 20)
        if !app.buttons["closeBook"].exists {
            surface(app).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            if !app.buttons["closeBook"].waitForExistence(timeout: 2) {
                capture("Reader controls setup after rotation")
                surface(app).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap()
            }
        }
        XCTAssertTrue(app.buttons["closeBook"].waitForExistence(timeout: 5))
    }
    @MainActor private func appearance(_ app: XCUIApplication, theme: String, flow: String? = nil) {
        controls(app); app.buttons["Appearance"].tap()
        if let flow {
            app.segmentedControls["appearanceTabs"].buttons["Layout"].tap()
            app.segmentedControls["readingFlow"].buttons[flow].tap()
        }
        app.segmentedControls["appearanceTabs"].buttons["Themes"].tap()
        app.buttons[theme + " theme"].tap()
        app.navigationBars["Appearance"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)))
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.segmentedControls["appearanceTabs"])
        waitForExpectations(timeout: 5)
    }
    @MainActor private func select(_ action: String, app: XCUIApplication, pdf: Bool) {
        let paragraph = surface(app).staticTexts.containing(NSPredicate(format: "label CONTAINS %@", pdf ? "Before the town" : "Attention is a way")).firstMatch
        XCTAssertTrue(paragraph.waitForExistence(timeout: 8))
        let point = paragraph.coordinate(withNormalizedOffset: CGVector(dx: pdf ? 0.15 : 0.3, dy: pdf ? 0.25 : 0.1))
        point.press(forDuration: 1.2)
        let menu = app.menuItems[action]
        let button = app.buttons.matching(NSPredicate(format: "label == %@", action)).firstMatch
        // The native selection menu paginates when Listen from here is added.
        // Follow its actual Forward control rather than assuming every action
        // fits on the first page on every device/flow.
        for _ in 0..<3 where !menu.exists && !button.exists {
            let forward = app.buttons["Forward"]
            guard forward.waitForExistence(timeout: 2), forward.isHittable else { break }
            forward.tap()
            _ = menu.waitForExistence(timeout: 2)
        }
        if !menu.waitForExistence(timeout: 2) && !button.exists {
            capture("Missing " + action + " selection action")
            let state = XCTAttachment(string: app.debugDescription); state.name = "Selection hierarchy"; state.lifetime = .keepAlways; add(state)
        }
        let row = app.scrollViews["expandedSelectionMenu"]
        for _ in 0..<3 where row.exists && (!button.isHittable || !row.frame.insetBy(dx: -1, dy: 0).contains(button.frame)) { row.swipeLeft() }
        let target = menu.exists ? menu : button
        XCTAssertTrue(target.waitForExistence(timeout: 3)); target.tap()
    }
    @MainActor private func chatInput(_ app: XCUIApplication) -> XCUIElement {
        app.textFields["readerChatInput"].exists ? app.textFields["readerChatInput"] : app.textViews["readerChatInput"]
    }
    @MainActor private func revealAnnotationControl(_ control: XCUIElement, app: XCUIApplication) {
        let form = app.descendants(matching: .any)["annotationForm"].firstMatch
        XCTAssertTrue(form.waitForExistence(timeout: 5))
        for _ in 0..<4 where !control.isHittable {
            // Scroll the form beside the text editor, whose own scrolling must stay independent.
            form.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.85))
                .press(forDuration: 0.1, thenDragTo: form.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.2)))
        }
        XCTAssertTrue(control.isHittable)
    }
    @MainActor func testHighlightsAndNotesInPages() { verify(flow: "Pages") }
    @MainActor func testHighlightsAndNotesInScroll() { verify(flow: "Scroll") }
    @MainActor func testHighlightsAndNotesInPDF() { verify(flow: "PDF") }

    @MainActor func testFindSavedPassagesInPages() { verifySavedSearch(scrolling: false) }
    @MainActor func testFindSavedPassagesInLandscapeScroll() { verifySavedSearch(scrolling: true) }

    @MainActor private func verifySavedSearch(scrolling: Bool) {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launchEnvironment = ["LEAF_UI_TEST_ID": UUID().uuidString, "LEAF_UI_SYNC_FIXTURE": "1",
                                 "LEAF_UI_SAVED_SEARCH_FIXTURE": "1", "LEAF_UI_ZLIB_MOCK": "1", "LEAF_UI_CHAT_MOCK": "1"]
        if scrolling { app.launchEnvironment["LEAF_UI_SCENE_GEOMETRY_FIXTURE"] = "1" }
        orient(.portrait)
        app.launch(); geometryApp = app; orient(.portrait)
        addTeardownBlock { @MainActor in
            if app.state == .runningForeground { self.setReaderOrientation(.portrait, app: app) }
            app.terminate()
        }

        if scrolling {
            openFeatured(app)
            appearance(app, theme: "Night", flow: "Scroll")
            controls(app); app.buttons["closeBook"].tap()
        }
        app.selectTab("Bookmarks")
        if scrolling { orient(.landscapeLeft) }

        let local = app.buttons["savedSearchResult-The Art of Noticing"]
        let cloud = app.buttons["savedSearchResult-Harbour Almanac"]
        let noResults = app.descendants(matching: .any)["savedSearchNoResults"].firstMatch
        searchSaved(app, for: "words not present")
        XCTAssertTrue(noResults.waitForExistence(timeout: 5))
        capture(scrolling ? "Landscape search with no results" : "Saved passage search with no results")

        searchSaved(app, for: "quiet observation")
        XCTAssertTrue(local.waitForExistence(timeout: 12))
        XCTAssertTrue(local.label.contains("quiet observation"))
        XCTAssertTrue(local.label.contains("Written note"))
        XCTAssertTrue(local.label.contains("The ordinary world"))
        capture(scrolling ? "Landscape Scroll written note match" : "Written note match with its chapter")

        if !scrolling {
            searchSaved(app, for: "familiar street")
            XCTAssertTrue(local.waitForExistence(timeout: 5))
            XCTAssertTrue(cloud.waitForExistence(timeout: 5))
            XCTAssertFalse(noResults.exists)
            XCTAssertEqual(cloud.value as? String, "Book needs downloading")
            XCTAssertTrue(app.descendants(matching: .any)["savedSearchNeedsDownload-Harbour Almanac"].firstMatch.exists)
            capture("Saved phrase grouped by book with download status")

            let export = app.buttons["libraryExportAnnotations-The Art of Noticing"]
            tapVisibleCentre(of: export, in: app)
            XCTAssertTrue(app.navigationBars["Review export"].waitForExistence(timeout: 5))
            app.navigationBars["Review export"].buttons["Cancel"].tap()
            XCTAssertTrue(local.waitForExistence(timeout: 5))
        }

        let launcher = app.buttons["openLibraryChat"]
        XCTAssertTrue(launcher.waitForExistence(timeout: 5))
        launcher.tap()
        let draft = chatInput(app)
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        draft.tap(); draft.typeText("Keep this search draft")
        app.otherElements["readerChatHeader"].buttons["Hide keyboard"].tap()
        app.buttons["closeReaderChat"].tap()

        tapVisibleCentre(of: local, in: app)
        let street = app.webViews["bookWebView"].staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "A familiar street contains more than memory allows")).firstMatch
        XCTAssertTrue(street.waitForExistence(timeout: 15), "Search opens the saved line in the second EPUB chapter")
        controls(app); app.buttons["closeBook"].tap()
        XCTAssertTrue(local.waitForExistence(timeout: 5), "Closing the book returns to the same search")
        launcher.tap()
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        XCTAssertEqual(draft.value as? String, "Keep this search draft")
        app.buttons["closeReaderChat"].tap()

        if !scrolling {
            searchSaved(app, for: "quiet harbour")
            XCTAssertTrue(cloud.waitForExistence(timeout: 5))
            XCTAssertEqual(cloud.value as? String, "Book needs downloading")
            tapVisibleCentre(of: cloud, in: app)
            let dock = app.webViews["bookWebView"].staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "quiet harbour")).firstMatch
            XCTAssertTrue(dock.waitForExistence(timeout: 15), "Tapping an offloaded book downloads it and opens its saved place")
            controls(app); app.buttons["closeBook"].tap()
            XCTAssertTrue(cloud.waitForExistence(timeout: 5))
            XCTAssertNotEqual(cloud.value as? String, "Book needs downloading")

            searchSaved(app, for: "Before the town")
            let pdf = app.buttons["savedSearchResult-Notes from the Coast"]
            XCTAssertTrue(pdf.waitForExistence(timeout: 5))
            XCTAssertTrue(pdf.label.contains("Page 2"))
            tapVisibleCentre(of: pdf, in: app)
            let town = surface(app).staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Before the town")).firstMatch
            XCTAssertTrue(town.waitForExistence(timeout: 15), "Search opens the saved PDF page")
            controls(app); app.buttons["closeBook"].tap()

            app.terminate()
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
            app.launch()
            app.selectTab("Bookmarks")
            searchSaved(app, for: "Noticing")
            XCTAssertTrue(local.waitForExistence(timeout: 5))
            let field = app.textFields["savedPassageSearch"]
            XCTAssertEqual(field.label, "Search saved passages")
            XCTAssertTrue(local.label.contains("The ordinary world"))
            capture("Title match at the largest Dynamic Type size")
            app.buttons["clearSavedPassageSearch"].tap()
            app.segmentedControls["librarySavedPassageFilter"].buttons["Highlights & notes"].tap()
            XCTAssertTrue(app.buttons["libraryExportAnnotations-The Art of Noticing"].waitForExistence(timeout: 5))
        }
    }

    @MainActor private func searchSaved(_ app: XCUIApplication, for phrase: String) {
        let clear = app.buttons["clearSavedPassageSearch"]
        if clear.exists { clear.tap() }
        let field = app.textFields["savedPassageSearch"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(phrase + "\n")
    }

    @MainActor func testExportHighlightsInPages() { verifyExport(flow: "Pages") }
    @MainActor func testExportHighlightsInScrollLandscape() { verifyExport(flow: "Scroll") }
    @MainActor func testExportHighlightsInPDF() { verifyExport(flow: "PDF") }

    @MainActor private func verifyExport(flow: String) {
        continueAfterFailure = false
        let app = XCUIApplication()
        let pdf = flow == "PDF"
        app.launchArguments = ["--ui-testing"]
        app.launchEnvironment = ["LEAF_UI_TEST_ID": UUID().uuidString, "LEAF_UI_ZLIB_MOCK": "1"]
        if !pdf { app.launchEnvironment["LEAF_UI_CHAT_MOCK"] = "1" }
        if flow == "Scroll" { app.launchEnvironment["LEAF_UI_SCENE_GEOMETRY_FIXTURE"] = "1" }
        orient(.portrait)
        app.launch(); geometryApp = app; orient(.portrait)
        XCTAssertGreaterThan(app.frame.height, app.frame.width)
        addTeardownBlock { @MainActor in
            if app.state == .runningForeground { self.setReaderOrientation(.portrait, app: app) }
            app.terminate()
        }

        if pdf {
            let field = app.textFields["librarySearch"]
            XCTAssertTrue(field.waitForExistence(timeout: 10))
            field.tap(); field.typeText("Coast"); tapVisibleLibraryCard(app.buttons["book-Notes from the Coast"], app: app)
            controls(app); app.buttons["nextPage"].tap()
        } else {
            openFeatured(app)
            if flow == "Scroll" { appearance(app, theme: "Night", flow: flow) }
        }

        select("Add Note", app: app, pdf: pdf)
        let quote = app.staticTexts["annotationQuote"]
        XCTAssertTrue(quote.waitForExistence(timeout: 5))
        let selectedText = quote.label
        let note = app.textViews["annotationNote"]
        revealAnnotationControl(note, app: app)
        note.tap(); note.typeText("A private note")
        app.buttons["saveAnnotation"].tap()

        if flow == "Scroll" {
            orient(.landscapeLeft)
            expectation(for: NSPredicate { _, _ in app.frame.width > app.frame.height }, evaluatedWith: app)
            waitForExpectations(timeout: 10)
        }
        if !pdf {
            XCTAssertTrue(app.buttons["openReaderChat"].waitForExistence(timeout: 10))
            app.buttons["openReaderChat"].tap()
            let input = chatInput(app)
            XCTAssertTrue(input.waitForExistence(timeout: 5))
            input.tap(); input.typeText("Keep this draft")
            app.otherElements["readerChatHeader"].buttons["Hide keyboard"].tap()
            // Closing Ask Leaf exposes the reader's Saved button. The draft must survive both sheets.
            app.buttons["closeReaderChat"].tap()
        }

        controls(app)
        let progress = app.sliders["readingProgress"].value as? String
        app.buttons["Saved"].tap()
        let filter = app.segmentedControls["savedPassageFilter"].buttons["Highlights & notes"]
        XCTAssertTrue(filter.waitForExistence(timeout: 5))
        if !filter.isSelected { filter.tap() }
        let entry = app.buttons["readerExportAnnotations"]
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        capture(flow + " Saved places export entry")
        entry.tap()
        let includesNotes = app.switches["exportIncludesWrittenNotes"]
        XCTAssertTrue(includesNotes.waitForExistence(timeout: 5))
        XCTAssertEqual(includesNotes.label, "Include my written notes")
        XCTAssertEqual(includesNotes.value as? String, "0")
        let preview = app.buttons["exportPreview"]
        XCTAssertTrue(preview.isEnabled)
        // The saved passage list under the modal still exposes the original note to XCTest.
        let markdownBlocks = app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH %@", "exportMarkdownBlock-"))
        let privateNote = markdownBlocks.matching(NSPredicate(format: "label CONTAINS %@", "A private note")).firstMatch
        let markdown = markdownBlocks.matching(NSPredicate(format: "label CONTAINS %@", "> " + selectedText)).firstMatch
        if flow != "Pages" {
            capture(flow + " review export with notes off")
            preview.tap()
            XCTAssertTrue(markdown.waitForExistence(timeout: 5))
            XCTAssertFalse(privateNote.exists)
            XCTAssertTrue(app.buttons["exportShare"].isEnabled)
            capture(flow + " Markdown preview with notes off")
            returnFromExport(app, readerEntry: entry, progress: progress, verifyDraft: !pdf)
            return
        }
        app.buttons["exportSelectNone"].tap()
        XCTAssertFalse(preview.isEnabled)
        // The row exposes its checkbox state to assistive technologies.
        let passage = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "exportPassage-")).firstMatch
        let review = app.collectionViews.firstMatch
        for _ in 0..<3 where !passage.isHittable { review.swipeUp(velocity: .slow) }
        XCTAssertEqual(passage.value as? String, "Not selected")
        passage.tap()
        XCTAssertEqual(passage.value as? String, "Selected")
        XCTAssertTrue(preview.isEnabled)
        capture(flow + " review export with notes off")
        preview.tap()
        XCTAssertTrue(markdown.waitForExistence(timeout: 5))
        capture(flow + " Markdown preview with notes off")
        XCTAssertFalse(privateNote.exists)
        app.navigationBars["Markdown preview"].buttons.firstMatch.tap()
        XCTAssertTrue(includesNotes.waitForExistence(timeout: 5))
        for _ in 0..<3 where !includesNotes.isHittable { review.swipeDown(velocity: .slow) }
        includesNotes.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertEqual(includesNotes.value as? String, "1")
        preview.tap()
        for _ in 0..<3 where !privateNote.exists { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(privateNote.exists)
        capture(flow + " Markdown preview with written note")

        let share = app.buttons["exportShare"]
        share.tap()
        let sheet = app.otherElements["ActivityListView"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 8), "Share opens the system share sheet")
        capture(flow + " Markdown share sheet")
        let close = sheet.buttons["Close"]
        if close.exists { close.tap() }
        else {
            sheet.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08))
                .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)))
        }
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 8))
        XCTAssertTrue(share.isEnabled, "Cancelling the share sheet allows retry")
        returnFromExport(app, readerEntry: entry, progress: progress, verifyDraft: true)
        controls(app); app.buttons["closeBook"].tap()

        // Relaunch the same isolated library at the largest accessibility text size.
        app.terminate(); orient(.portrait)
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch(); orient(.portrait)
        openAllBookNotes(app)
        let export = app.buttons["libraryExportAnnotations-The Art of Noticing"]
        XCTAssertTrue(export.waitForExistence(timeout: 5))
        XCTAssertTrue(export.label.hasPrefix("Export highlights and notes for "))
        capture(flow + " Bookmarks section export entry at accessibility text size")
        export.tap()
        XCTAssertTrue(includesNotes.waitForExistence(timeout: 5))
        XCTAssertEqual(includesNotes.value as? String, "1", "The explicit notes choice survives relaunch and applies to both entry points")
        capture(flow + " Review export at accessibility text size")
        app.navigationBars["Review export"].buttons["Cancel"].tap()
        XCTAssertTrue(export.waitForExistence(timeout: 5))
    }

    @MainActor private func returnFromExport(_ app: XCUIApplication, readerEntry: XCUIElement,
                                              progress: String?, verifyDraft: Bool) {
        app.navigationBars["Markdown preview"].buttons.firstMatch.tap()
        app.navigationBars["Review export"].buttons["Cancel"].tap()
        XCTAssertTrue(readerEntry.waitForExistence(timeout: 5))
        app.buttons["Done"].tap()
        controls(app)
        XCTAssertNotNil(progress)
        XCTAssertEqual(app.sliders["readingProgress"].value as? String, progress, "Export keeps the current reading place")
        if verifyDraft {
            app.buttons["openReaderChat"].tap()
            XCTAssertTrue(app.buttons["closeReaderChat"].waitForExistence(timeout: 5))
            XCTAssertEqual(chatInput(app).value as? String, "Keep this draft")
            app.buttons["closeReaderChat"].tap()
        }
    }

    @MainActor func testVoiceNotesInPages() { verifyVoice(flow: "Pages") }
    @MainActor func testVoiceNotesInScroll() { verifyVoice(flow: "Scroll") }
    @MainActor func testVoiceNotesInPDF() { verifyVoice(flow: "PDF") }

    @MainActor private func launchVoice(flow: String, denied: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launchEnvironment = ["LEAF_UI_TEST_ID": UUID().uuidString, "LEAF_UI_CHAT_MOCK": "1", "LEAF_UI_ZLIB_MOCK": "1",
                                 "LEAF_UI_SCENE_GEOMETRY_FIXTURE": "1", "LEAF_UI_VOICE_NOTES": "1"]
        if denied { app.launchEnvironment["LEAF_UI_VOICE_NOTE_PERMISSION"] = "denied" }
        app.launch(); geometryApp = app; orient(.portrait)
        addTeardownBlock { @MainActor in
            if app.state == .runningForeground { self.setReaderOrientation(.portrait, app: app) }
            app.terminate()
        }
        if flow == "PDF" {
            let search = app.textFields["librarySearch"]; XCTAssertTrue(search.waitForExistence(timeout: 10))
            search.tap(); search.typeText("Coast"); tapVisibleLibraryCard(app.buttons["book-Notes from the Coast"], app: app)
            controls(app); app.buttons["nextPage"].tap()
        } else { openFeatured(app); appearance(app, theme: "Day", flow: flow) }
        return app
    }

    @MainActor private func recordVoice(_ app: XCUIApplication, name: String, background: Bool = false) {
        let record = app.buttons["recordVoiceNote"]
        revealAnnotationControl(record, app: app); record.tap()
        XCTAssertTrue(app.buttons["stopVoiceNote"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["saveAnnotation"].isEnabled, "A running recording cannot be saved halfway through encoding")
        capture(name + " recording")
        if background {
            XCUIDevice.shared.press(.home); app.activate()
        } else { app.buttons["stopVoiceNote"].tap() }
        XCTAssertTrue(app.buttons["playVoiceNote"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["saveAnnotation"].isEnabled)
        XCTAssertFalse(app.buttons["stopVoiceNote"].exists)
    }

    @MainActor private func previewVoice(_ app: XCUIApplication) {
        let play = app.buttons["playVoiceNote"]
        XCTAssertTrue(play.waitForExistence(timeout: 5)); play.tap()
        expectation(for: NSPredicate(format: "label == %@", "Pause voice note"), evaluatedWith: play)
        waitForExpectations(timeout: 5)
        XCTAssertTrue(app.progressIndicators["voiceNotePlaybackProgress"].waitForExistence(timeout: 3))
        play.tap()
        XCTAssertEqual(play.label, "Play voice note")
        settleNoteAnimation()
    }

    @MainActor private func editFirstVoice(_ app: XCUIApplication) {
        let edit = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "editAnnotation-")).firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 5)); edit.tap()
        XCTAssertTrue(app.buttons["removeVoiceNote"].waitForExistence(timeout: 5))
    }

    @MainActor private func verifyVoice(flow: String) {
        let app = launchVoice(flow: flow), pdf = flow == "PDF", marker = "A spoken thought with " + flow + " text"
        app.buttons["openReaderChat"].tap()
        chatInput(app).tap(); chatInput(app).typeText("Keep my voice note question"); app.buttons["Hide keyboard"].tap()
        select("Voice Note", app: app, pdf: pdf)
        XCTAssertTrue(app.buttons["recordVoiceNote"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["stopVoiceNote"].exists, "Opening the editor must not start the microphone")
        XCTAssertFalse(app.buttons["saveAnnotation"].isEnabled)
        capture(flow + " voice note editor before recording")
        app.buttons["cancelAnnotation"].tap()
        XCTAssertTrue(app.buttons["closeReaderChat"].waitForExistence(timeout: 5))
        XCTAssertEqual(chatInput(app).value as? String, "Keep my voice note question")

        select("Voice Note", app: app, pdf: pdf)
        recordVoice(app, name: flow, background: flow == "Scroll")
        previewVoice(app)
        let note = app.textViews["annotationNote"]
        revealAnnotationControl(note, app: app); note.tap(); note.typeText(marker)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        capture(flow + " optional text with audio")
        app.buttons["saveAnnotation"].tap()
        XCTAssertTrue(app.buttons["closeReaderChat"].waitForExistence(timeout: 8))
        XCTAssertEqual(chatInput(app).value as? String, "Keep my voice note question")
        app.buttons["closeReaderChat"].tap()

        if !pdf { appearance(app, theme: "Paper") }
        controls(app); app.buttons["Saved"].tap()
        let saved = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", marker)).firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 5))
        previewVoice(app); capture(flow + " saved audio and text")
        editFirstVoice(app)
        revealAnnotationControl(app.buttons["removeVoiceNote"], app: app); app.buttons["removeVoiceNote"].tap()
        XCTAssertTrue(app.buttons["recordVoiceNote"].exists)
        app.buttons["cancelAnnotation"].tap()
        controls(app); app.buttons["Saved"].tap()
        XCTAssertTrue(app.buttons["playVoiceNote"].waitForExistence(timeout: 5), "Cancel must preserve the original saved audio")
        app.buttons["Done"].tap()

        if !pdf { appearance(app, theme: "Night") }
        orient(.landscapeLeft)
        expectation(for: NSPredicate { _, _ in app.frame.width > app.frame.height }, evaluatedWith: app)
        waitForExpectations(timeout: 10)
        controls(app); app.buttons["Saved"].tap()
        XCTAssertTrue(saved.waitForExistence(timeout: 5))
        expectation(for: NSPredicate { _, _ in saved.frame.intersection(app.frame).height >= 44 }, evaluatedWith: saved)
        waitForExpectations(timeout: 5)
        settleNoteAnimation()
        capture(flow + " landscape saved voice note")
        editFirstVoice(app)
        revealAnnotationControl(app.buttons["removeVoiceNote"], app: app); app.buttons["removeVoiceNote"].tap()
        recordVoice(app, name: flow + " landscape replacement")
        previewVoice(app); capture(flow + " landscape audio preview")
        app.buttons["saveAnnotation"].tap()
        controls(app); app.buttons["closeBook"].tap()
        app.terminate(); orient(.portrait); app.launch(); orient(.portrait)

        openAllBookNotes(app)
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        previewVoice(app); capture(flow + " audio survives relaunch in all-book notes")
        saved.tap(); controls(app); app.buttons["Saved"].tap()
        XCTAssertTrue(saved.waitForExistence(timeout: 5))
        editFirstVoice(app)
        revealAnnotationControl(app.buttons["removeVoiceNote"], app: app); app.buttons["removeVoiceNote"].tap()
        app.buttons["saveAnnotation"].tap()
        controls(app); app.buttons["Saved"].tap()
        XCTAssertTrue(saved.waitForExistence(timeout: 5), "Removing audio keeps the written note and passage")
        XCTAssertFalse(app.buttons["playVoiceNote"].exists)
        capture(flow + " text remains after audio removal")
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "editAnnotation-")).firstMatch.tap()
        revealAnnotationControl(app.buttons["deleteAnnotation"], app: app); app.buttons["deleteAnnotation"].tap()
        controls(app); app.buttons["Saved"].tap()
        XCTAssertFalse(saved.exists)
    }

    @MainActor func testDeniedVoiceNotePermissionKeepsSelectionAndAllowsCancel() {
        let app = launchVoice(flow: "Pages", denied: true)
        select("Voice Note", app: app, pdf: false)
        let quote = app.staticTexts["annotationQuote"].label
        app.buttons["recordVoiceNote"].tap()
        XCTAssertTrue(app.staticTexts["voiceNoteError"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["voiceNoteSettings"].exists)
        XCTAssertTrue(app.buttons["recordVoiceNote"].exists)
        XCTAssertFalse(app.buttons["saveAnnotation"].isEnabled)
        XCTAssertEqual(app.staticTexts["annotationQuote"].label, quote)
        capture("Denied microphone keeps the selected passage unsaved")
        app.buttons["cancelAnnotation"].tap(); controls(app); app.buttons["Saved"].tap()
        app.segmentedControls["savedPassageFilter"].buttons["Highlights & notes"].tap()
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "savedAnnotation-")).firstMatch.exists)
    }

    @MainActor private func verify(flow: String) {
        continueAfterFailure = false
        orient(.portrait)
        defer { orient(.portrait) }
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launchEnvironment = ["LEAF_UI_TEST_ID": UUID().uuidString, "LEAF_UI_CHAT_MOCK": "1", "LEAF_UI_ZLIB_MOCK": "1", "LEAF_UI_SCENE_GEOMETRY_FIXTURE": "1"]
        app.launch()
        geometryApp = app; orient(.portrait)
        addTeardownBlock { @MainActor in
            if app.state == .runningForeground { self.setReaderOrientation(.portrait, app: app) }
            app.terminate()
        }

        let pdf = flow == "PDF"
        if pdf {
            let field = app.textFields["librarySearch"]; XCTAssertTrue(field.waitForExistence(timeout: 10))
            field.tap(); field.typeText("Coast"); tapVisibleLibraryCard(app.buttons["book-Notes from the Coast"], app: app)
            controls(app); app.buttons["nextPage"].tap()
        } else { openFeatured(app); appearance(app, theme: "Day", flow: flow) }
        XCTAssertTrue(app.buttons["openReaderChat"].waitForExistence(timeout: 10))
        app.buttons["openReaderChat"].tap()
        chatInput(app).tap(); chatInput(app).typeText("Keep my reading question")
        app.buttons["Hide keyboard"].tap()
        select("Add Note", app: app, pdf: pdf)
        XCTAssertTrue(app.staticTexts["annotationQuote"].waitForExistence(timeout: 5))
        capture(flow + " selected passage in note editor")
        app.buttons["cancelAnnotation"].tap()
        XCTAssertTrue(app.buttons["closeReaderChat"].waitForExistence(timeout: 5))
        XCTAssertEqual(chatInput(app).value as? String, "Keep my reading question")

        select("Highlight", app: app, pdf: pdf)
        XCTAssertTrue(app.buttons["closeReaderChat"].exists)
        XCTAssertEqual(chatInput(app).value as? String, "Keep my reading question")
        capture(flow + " highlighted text with chat open")
        select("Add Note", app: app, pdf: pdf)
        let note = app.textViews["annotationNote"]
        XCTAssertTrue(note.waitForExistence(timeout: 5)); note.tap()
        let marker = "My " + flow + " reading note"
        note.typeText(marker)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        capture(flow + " composing a persistent note")
        app.buttons["Green highlight"].tap(); app.buttons["saveAnnotation"].tap()
        XCTAssertTrue(app.buttons["closeReaderChat"].waitForExistence(timeout: 5))
        XCTAssertEqual(chatInput(app).value as? String, "Keep my reading question")
        app.buttons["closeReaderChat"].tap()

        if !pdf { appearance(app, theme: "Paper") }
        controls(app); app.buttons["Saved"].tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", marker)).firstMatch.waitForExistence(timeout: 5))
        capture(flow + " saved highlight and note")
        app.buttons["Done"].tap()
        if !pdf { appearance(app, theme: "Night") }
        orient(.landscapeLeft)

        expectation(for: NSPredicate { _, _ in app.frame.width > app.frame.height }, evaluatedWith: app)
        waitForExpectations(timeout: 10)
        capture(flow + " highlight after theme and landscape change")
        controls(app); app.buttons["Saved"].tap()
        let edit = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "editAnnotation-")).firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 5)); edit.tap()
        XCTAssertTrue(app.buttons["saveAnnotation"].waitForExistence(timeout: 5))
        app.buttons["Blue highlight"].tap()
        revealAnnotationControl(app.textViews["annotationNote"], app: app)
        XCTAssertEqual(app.textViews["annotationNote"].value as? String, marker)
        capture(flow + " landscape note editor")
        app.buttons["saveAnnotation"].tap()
        controls(app); app.buttons["closeBook"].tap()
        app.terminate(); orient(.portrait); app.launch()


        openAllBookNotes(app)
        let saved = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", marker)).firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        capture(flow + " note survives app relaunch")
        saved.tap()
        XCTAssertTrue(surface(app).waitForExistence(timeout: 15))
        controls(app); app.buttons["Saved"].tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", marker)).firstMatch.waitForExistence(timeout: 5))
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "editAnnotation-")).firstMatch.tap()
        let remove = app.buttons["deleteAnnotation"]
        revealAnnotationControl(remove, app: app); remove.tap()
        controls(app); app.buttons["Saved"].tap()
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", marker)).firstMatch.exists)
        capture(flow + " saved note removed")
    }
}
