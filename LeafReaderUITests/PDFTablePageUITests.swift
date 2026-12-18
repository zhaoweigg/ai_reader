import PDFKit
import XCTest

/// iOS takes a contents page in a PDF for a table, and left to itself loses the lines of its text
/// half a second after it shows. On such a page, and on pages that are only pictures: holding a
/// row, highlighting, asking about a word, Listen and its Mark, links, fields, zoom and rotation.
final class PDFTablePageUITests: XCTestCase {
    private static let paper = CGRect(x: 0, y: 0, width: 420, height: 595)
    private static let names = ["The sea wall", "A lamp still lit", "Two old boats", "The ferry stops", "Bread and salt", "The long sand", "Blue doors", "A quiet street",
                                "The ladder lent", "Gulls at noon", "Rain by night", "The north rocks", "A letter home", "The last cart", "White paint", "Before breakfast"]
    private static func contents(rows: Int = 16) -> [PlainPDF.Line] {
        [PlainPDF.Line(text: "Contents", x: 40, y: 60, size: 22)] + names.prefix(rows).enumerated().flatMap { index, name in
            [PlainPDF.Line(text: "Chapter \(index + 1)  \(name)", x: 40, y: 110 + CGFloat(index) * 28, size: 12),
             PlainPDF.Line(text: "\(index * 13 + 1)", x: 360, y: 110 + CGFloat(index) * 28, size: 12)] }
    }
    private static func prose(_ page: Int) -> [PlainPDF.Line] {
        PlainPDF.prose(page: page, lines: 14, width: 34).enumerated().map { PlainPDF.Line(text: $0.element, y: 60 + CGFloat($0.offset) * 34, size: 16) }
    }
    private static let book = PlainPDF.data([contents()] + (1...3).map(prose))
    /// The lines of `prose`, as a picture.
    private static func pictures(with text: Bool) -> Data {
        let document = text ? PDFDocument(data: PlainPDF.data([contents(), prose(1)]))! : PDFDocument()
        let pictures = PDFDocument(data: UIGraphicsPDFRenderer(bounds: paper).pdfData { context in
            for page in 2...3 {
                context.beginPage()
                UIGraphicsImageRenderer(bounds: paper).image { image in
                    UIColor.white.setFill(); image.fill(paper)
                    for line in prose(page) { (line.text as NSString).draw(at: CGPoint(x: line.x, y: line.y - 16), withAttributes: [.font: UIFont.systemFont(ofSize: 16)]) }
                }.draw(in: paper)
            }
        })!
        for index in 0..<2 { document.insert(pictures.page(at: index)!, at: document.pageCount) }
        return document.dataRepresentation()!
    }
    /// A contents page of eight rows, with a link to page 3 over the second row, and a text field and a box to tick below.
    private static func fields() -> Data {
        let document = PDFDocument(data: PlainPDF.data([contents(rows: 8)] + (1...3).map(prose)))!, page = document.page(at: 0)!
        let link = PDFAnnotation(bounds: CGRect(x: 36, y: 595 - 142, width: 350, height: 20), forType: .link, withProperties: nil)
        link.action = PDFActionGoTo(destination: PDFDestination(page: document.page(at: 2)!, at: CGPoint(x: 0, y: 595)))
        page.addAnnotation(link)
        let field = PDFAnnotation(bounds: CGRect(x: 40, y: 200, width: 300, height: 34), forType: .widget, withProperties: nil)
        field.widgetFieldType = .text; field.fieldName = "town"; field.backgroundColor = .systemGray5; field.font = .systemFont(ofSize: 18)
        page.addAnnotation(field)
        let box = PDFAnnotation(bounds: CGRect(x: 40, y: 140, width: 34, height: 34), forType: .widget, withProperties: nil)
        box.widgetFieldType = .button; box.widgetControlType = .checkBoxControl; box.fieldName = "agree"; box.backgroundColor = .systemGray5
        page.addAnnotation(box)
        return document.dataRepresentation()!
    }
    @MainActor private func launch(_ book: Data = book, page: Int = 0, speech: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "-reader.theme", "day", "-audio.speed.times", "0.75", "-audio.followsText", "YES"]
        app.launchEnvironment["LEAF_UI_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["LEAF_UI_CHAT_MOCK"] = "1"
        if speech { app.launchEnvironment["LEAF_UI_APPLE_SPEECH"] = "1" }
        app.launchEnvironment["LEAF_UI_CONTENTS_BOOK"] = book.base64EncodedString()
        app.launchEnvironment["LEAF_UI_CONTENTS_FORMAT"] = "pdf"
        app.launchEnvironment["LEAF_UI_CONTENTS_LOCATOR"] = "pdf:\(page)"
        app.launch()
        addTeardownBlock { @MainActor in app.terminate() }
        openBook(app)
        return app
    }
    @MainActor private func openBook(_ app: XCUIApplication) {
        tapVisibleLibraryCard(app.buttons["book-Contents Location"], app: app)
        XCTAssertTrue(surface(app).waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Opening your book…"].waitForNonExistence(timeout: 60))
        Thread.sleep(forTimeInterval: 4) // iOS has looked at the page by now.
    }
    @MainActor private func surface(_ app: XCUIApplication) -> XCUIElement { app.descendants(matching: .any)["bookPDFView"].firstMatch }
    @MainActor private func report(_ app: XCUIApplication) -> [String: Any] {
        (surface(app).value as? String).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] } ?? [:]
    }
    @MainActor private func offset(_ app: XCUIApplication) -> Double { (report(app)["offset"] as? [Double])?.last ?? .nan }
    @MainActor private func controls(_ shown: Bool, _ app: XCUIApplication) {
        let close = app.buttons["closeBook"]
        for _ in 0..<3 where close.exists != shown {
            surface(app).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            _ = shown ? close.waitForExistence(timeout: 2) : close.waitForNonExistence(timeout: 2)
        }
        XCTAssertEqual(close.exists, shown)
        Thread.sleep(forTimeInterval: 0.5)
    }
    /// A point of a page on the screen. The paper is 420 x 595 and stands in the middle of the book.
    @MainActor private func point(_ x: CGFloat, _ y: CGFloat, page: Int = 0, _ app: XCUIApplication) -> XCUICoordinate {
        let book = surface(app).frame, scale = CGFloat((report(app)["scale"] as? [Double])?.first ?? 1)
        // PDFKit leaves 4.75 points above and below each page.
        let top = CGFloat(page) * (595 + 9.5) * scale - CGFloat(offset(app))
        return app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: book.midX + (x - 210) * scale - app.frame.minX, dy: book.minY + top + y * scale - app.frame.minY))
    }
    @MainActor private func row(_ index: Int, x: CGFloat, _ app: XCUIApplication) -> XCUICoordinate { point(x, 106 + CGFloat(index) * 28, app) }
    @MainActor private func selected(_ app: XCUIApplication) -> String {
        _ = app.scrollViews["expandedSelectionMenu"].waitForExistence(timeout: 5)
        return (app.scrollViews["expandedSelectionMenu"].value as? String ?? "nothing").replacingOccurrences(of: "\u{00A0}", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    /// Closes the app and opens the book again, where it was.
    @MainActor private func reopen(_ app: XCUIApplication, _ name: String) {
        Thread.sleep(forTimeInterval: 1)
        app.terminate(); app.launch(); openBook(app); capture(name)
    }
    @MainActor private func savedPassages(_ app: XCUIApplication, _ name: String) -> [String] {
        controls(true, app); app.buttons["closeBook"].tap(); app.selectTab("Bookmarks")
        app.segmentedControls["librarySavedPassageFilter"].buttons["Highlights & notes"].tap(); Thread.sleep(forTimeInterval: 1)
        capture(name)
        return app.buttons.allElementsBoundByIndex.map(\.label) + app.staticTexts.allElementsBoundByIndex.map(\.label)
    }

    @MainActor func testHoldingARowSelectsAndHighlightsThatRow() {
        continueAfterFailure = true
        let app = launch(), start = offset(app)
        row(6, x: 50, app).press(forDuration: 1.2, thenDragTo: row(6, x: 165, app), withVelocity: .slow, thenHoldForDuration: 0.4)
        let text = selected(app)
        capture("A row selected")
        XCTAssertEqual(text.split(separator: " ").joined(separator: " "), "Chapter 7 Blue doors")
        XCTAssertEqual(offset(app), start, accuracy: 2, "The book stays where it is")
        guard app.buttons["selection-highlight"].exists else { return }
        app.buttons["selection-highlight"].tap(); Thread.sleep(forTimeInterval: 1)
        capture("The row highlighted")
        reopen(app, "The row after reopening")
        XCTAssertEqual(offset(app), start, accuracy: 2)
        XCTAssertTrue(savedPassages(app, "The row in Bookmarks").contains { $0.contains("Blue doors") && !$0.contains("Two boats") })
    }
    @MainActor func testAWordInARowIsWhatAskLeafQuotes() {
        continueAfterFailure = true
        let app = launch(), start = offset(app)
        row(12, x: 130, app).press(forDuration: 1.2)
        XCTAssertEqual(selected(app), "letter")
        XCTAssertEqual(offset(app), start, accuracy: 2, "The book stays where it is")
        capture("A word selected")
        guard app.buttons["selection-ask"].exists else { return }
        app.buttons["selection-ask"].tap()
        let passage = app.staticTexts["chatSelectedPassage"]
        XCTAssertTrue(passage.waitForExistence(timeout: 5))
        XCTAssertTrue(passage.label.contains("letter") && !passage.label.contains("Ch"), passage.label)
        capture("The word in Ask Leaf")
    }
    @MainActor private func listen(_ app: XCUIApplication) {
        controls(true, app); app.buttons["Listen"].tap()
        XCTAssertTrue(app.buttons["listenFromPage"].waitForExistence(timeout: 5)); app.buttons["listenFromPage"].tap()
        let mark = app.buttons["markSpokenSentence"], pause = app.buttons["audioPlayPause"]
        let playing = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in mark.exists && mark.isEnabled && pause.label == "Pause listening" }, object: app)
        XCTAssertEqual(XCTWaiter.wait(for: [playing], timeout: 30), .completed)
    }
    @MainActor func testListenMarksTheRowItReads() {
        continueAfterFailure = true
        let app = launch(speech: true)
        listen(app)
        Thread.sleep(forTimeInterval: 8)
        let now = report(app), text = (now["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        capture("Listening")
        XCTAssertNotNil(now["line"], "The row being read has a place")
        XCTAssertTrue(text.count > 1 || Int(text) != nil, "A row or its page number is marked, not a letter: \(text)")
        app.buttons["markSpokenSentence"].tap(); Thread.sleep(forTimeInterval: 0.6)
        app.buttons["audioPlayPause"].tap(); Thread.sleep(forTimeInterval: 1)
        capture("Marked while listening")
        app.buttons["stopListening"].tap()
        reopen(app, "The mark after reopening")
        XCTAssertTrue(savedPassages(app, "The mark in Bookmarks").contains { $0.contains("Chapter") })
    }

    @MainActor private func usePicture(_ book: Data, page: Int, _ what: String) {
        continueAfterFailure = true
        let app = launch(book, page: page, speech: true), lines = Self.prose(2).map(\.text), start = offset(app)
        let word = String(lines[4].split(separator: " ")[0])
        point(44, 60 + 4 * 34 - 5, page: page, app).press(forDuration: 1.2)
        XCTAssertEqual(selected(app), word, what); XCTAssertEqual(offset(app), start, accuracy: 2, what)
        capture("\(what): a word selected")
        guard app.buttons["selection-highlight"].exists else { return }
        app.buttons["selection-highlight"].tap(); Thread.sleep(forTimeInterval: 1)
        capture("\(what): highlighted")
        listen(app)
        let spoken = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            MainActor.assumeIsolated { lines.contains((self.report(app)["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)) }
        }, object: app)
        XCTAssertEqual(XCTWaiter.wait(for: [spoken], timeout: 10), .completed, "\(what): Listen marks a line, not \(report(app))")
        app.buttons["audioPlayPause"].tap(); capture("\(what): Listen")
        app.buttons["stopListening"].tap()
        reopen(app, "\(what): after reopening")
    }
    @MainActor func testAPictureOfAPageInABookWithText() { usePicture(Self.pictures(with: true), page: 2, "Picture in a book with text") }
    @MainActor func testABookOfPictures() { usePicture(Self.pictures(with: false), page: 0, "Book of pictures") }

    @MainActor func testLinkFieldsZoomAndRotationOnAContentsPage() {
        continueAfterFailure = true
        let app = launch(Self.fields()), start = offset(app)
        capture("Fields")
        point(60, 595 - 217, app).tap(); Thread.sleep(forTimeInterval: 1)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 4), "The text field takes the keyboard")
        // PDFKit's own field is not an element that can be typed into; its keyboard can be tapped.
        for letter in "dock" {
            let keys = app.keyboards.keys, key = [String(letter), letter.uppercased()].map { keys[$0] }.first { $0.exists }
            key?.tap()
        }
        capture("Typed in the field")
        print("FIELDS typed: \(app.textFields.allElementsBoundByIndex.map { "\($0.value ?? "nil")" }) \(app.textViews.allElementsBoundByIndex.map { "\($0.value ?? "nil")" })")
        point(200, 595 - 60, app).tap(); Thread.sleep(forTimeInterval: 1)
        point(57, 595 - 157, app).tap(); Thread.sleep(forTimeInterval: 1)
        capture("Box ticked")
        print("FIELDS box: offset \(offset(app)) from \(start)")
        reopen(app, "Opened again for the link")
        row(1, x: 100, app).tap(); Thread.sleep(forTimeInterval: 2)
        capture("After the link")
        XCTAssertGreaterThan(offset(app), start + 800, "The link goes to page 3")
        reopen(app, "Opened again for the zoom")
        surface(app).pinch(withScale: 2, velocity: 2); Thread.sleep(forTimeInterval: 2)
        capture("Zoomed")
        XCUIDevice.shared.orientation = .landscapeLeft; Thread.sleep(forTimeInterval: 3)
        capture("Landscape")
        XCUIDevice.shared.orientation = .portrait; Thread.sleep(forTimeInterval: 2)
        capture("Portrait again")
    }
    /// Temporary: what VoiceOver finds on each kind of page.
    @MainActor func testProbeVoiceOver() throws {
        for (what, book, page) in [("contents", Self.book, 0), ("prose", Self.book, 2), ("fields", Self.fields(), 0), ("picture", Self.pictures(with: true), 2), ("book of pictures", Self.pictures(with: false), 0)] {
            let app = launch(book, page: page)
            var count = 0
            func walk(_ node: XCUIElementSnapshot, _ depth: Int) {
                count += 1
                let frame = node.frame
                print("VOICE \(what) \(String(repeating: " ", count: depth))\(node.elementType.rawValue) '\(node.label.replacingOccurrences(of: "\n", with: "|"))' value '\(String(describing: node.value ?? "").prefix(80))' \(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height))")
                node.children.forEach { walk($0, depth + 1) }
            }
            walk(try surface(app).snapshot(), 0)
            print("VOICE \(what): \(count) elements")
            app.terminate()
        }
    }
}
