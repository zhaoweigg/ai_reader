import XCTest

final class AskLeafCounterUITests: XCTestCase {
    @MainActor func testQuestionInPagesKeepsAskLeafOpen() { askInReader(flow: "Pages") }
    @MainActor func testQuestionInScrollKeepsAskLeafOpen() { askInReader(flow: "Scroll") }

    @MainActor func testGeneralQuestionAndClearConversationDisclosure() {
        let app = launch()
        app.buttons["openLibraryChat"].tap()
        XCTAssertEqual(app.buttons["chooseLibraryConversation"].value as? String, "General chat")
        send("Outside a book question", in: app)
        XCTAssertFalse(app.webViews["bookWebView"].exists)
        capture("Library Ask Leaf after a counted question")
        app.buttons["chatOptions"].tap()
        app.buttons["requestClearConversation"].tap()
        let message = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Reading history keeps its counts of your questions.")).firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        XCTAssertTrue(message.label.contains("here and on synced devices"))
        XCTAssertTrue(message.label.contains("Book conversations are kept"))
        capture("Clear conversation explains that reading history keeps counts")
        app.buttons["confirmClearConversation"].firstMatch.tap()
        let question = app.textViews.containing(NSPredicate(format: "label == %@", "Outside a book question")).firstMatch
        XCTAssertTrue(question.waitForNonExistence(timeout: 5))
    }

    @MainActor private func launch() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        let id = UUID().uuidString
        app.launchArguments = ["--ui-testing"]
        app.launchEnvironment = [
            "LEAF_UI_TEST_ID": id, "LEAF_UI_CHAT_MOCK": "1", "LEAF_UI_HISTORY_FIXTURE": "week",
            "LEAF_UI_SCENE_GEOMETRY_FIXTURE": "1"
        ]
        let attachment = XCTAttachment(string: id)
        attachment.name = "Reading history sandbox ID"; attachment.lifetime = .keepAlways
        add(attachment)
        app.launch()
        setReaderOrientation(.portrait, app: app)
        addTeardownBlock { @MainActor in app.terminate() }
        XCTAssertTrue(app.buttons["openLibraryChat"].waitForExistence(timeout: 10))
        return app
    }

    @MainActor private func askInReader(flow: String) {
        let app = launch()
        let featured = app.buttons["featuredBook"]
        XCTAssertTrue(featured.waitForExistence(timeout: 10))
        featured.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let book = app.webViews["bookWebView"]
        XCTAssertTrue(book.waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["Opening your book…"].waitForNonExistence(timeout: 25))
        let appearance = app.buttons["Appearance"]
        if !appearance.exists { book.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap() }
        XCTAssertTrue(appearance.waitForExistence(timeout: 5))
        appearance.tap()
        app.segmentedControls["appearanceTabs"].buttons["Layout"].tap()
        let layout = app.segmentedControls["readingFlow"].buttons[flow]
        XCTAssertTrue(layout.waitForExistence(timeout: 5))
        layout.tap()
        XCTAssertTrue(layout.isSelected)
        app.navigationBars["Appearance"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)))
        XCTAssertTrue(app.segmentedControls["appearanceTabs"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(book.staticTexts.firstMatch.waitForExistence(timeout: 10))

        app.buttons["openReaderChat"].tap()
        let frame = book.frame
        send("Question from \(flow)", in: app)
        XCTAssertEqual(book.frame, frame, "Sending a question preserves the book viewport")
        book.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.24)).tap()
        XCTAssertTrue(app.buttons["closeReaderChat"].exists, "A tap on the book keeps Ask Leaf open")
        capture("\(flow) Ask Leaf answer with the book visible")
    }

    @MainActor private func send(_ question: String, in app: XCUIApplication) {
        let field = app.textFields["readerChatInput"]
        let input = field.exists ? field : app.textViews["readerChatInput"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap(); input.typeText(question)
        let send = app.buttons["sendReaderChat"]
        send.tap()
        expectation(for: NSPredicate(format: "label == %@", "Send message"), evaluatedWith: send)
        waitForExpectations(timeout: 10)
        if app.buttons["Hide keyboard"].exists { app.buttons["Hide keyboard"].tap() }
        let reply = app.textViews.containing(NSPredicate(format: "label CONTAINS %@", "Test reply:")).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["closeReaderChat"].exists)
    }
}
