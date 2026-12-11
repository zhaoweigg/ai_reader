import XCTest
import SwiftUI
import WebKit
@testable import LeafReader

/// Recap against books rendered by the real reader engine: where the reading stop is
/// recorded, and that the text a recap may send ends immediately before that page.
@MainActor
final class RecapEngineTests: XCTestCase {
    private var window: UIWindow?
    private var model: ReaderModel?
    private var store: LibraryStore?
    private let preferences = ReaderPreferences(fontSize: 19, lineHeight: 1.65, font: "Georgia", theme: .day, scrolling: false)

    private func prepare(_ name: String, fixtures: Bool = false) throws -> (Book, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let disk = try LibraryDisk(root: directory)
        let source = fixtures
            ? Bundle(for: type(of: self)).url(forResource: name, withExtension: nil, subdirectory: "Fixtures")
            : Bundle.main.url(forResource: name, withExtension: nil, subdirectory: "Samples")
        let book = try disk.prepareImport(try XCTUnwrap(source, "Missing test book: \(name)"), existing: [])
        try disk.save([book])
        store = LibraryStore(root: directory, seedSamples: false)
        addTeardownBlock { @MainActor [weak self] in
            self?.close(); self?.store = nil
            try? FileManager.default.removeItem(at: directory)
        }
        return (book, disk.fileURL(book))
    }
    private func close() {
        model?.webView?.stopLoading(); window?.isHidden = true; window = nil; model = nil
    }
    /// Opens the book as the reader screen does, at its saved place unless `locator` is given.
    private func show(_ book: Book, url: URL, locator: String? = nil, preferences: ReaderPreferences, size: CGSize = CGSize(width: 390, height: 720),
                      preview: Bool = false, returnsToSaved: Bool = false) async throws -> ReaderModel {
        close()
        let model = ReaderModel(bookID: book.id, library: try XCTUnwrap(store), initialLocator: locator, isPreview: preview, returnsToSaved: returnsToSaved)
        self.model = model
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = UIHostingController(rootView: WebBookSurface(model: model, url: url, preferences: preferences))
        window.makeKeyAndVisible()
        self.window = window
        try await waitUntil("book opens") { model.isReady || model.error != nil }
        XCTAssertNil(model.error)
        // The opening relocation has arrived when the reader reports where it is.
        try await waitUntil("first place") { model.locator.contains("epubcfi(") }
        try await Task.sleep(for: .milliseconds(300))
        return model
    }
    private func waitUntil(_ what: String, timeout: TimeInterval = 20, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(condition(), "Timed out waiting for: \(what). Reader error: \(model?.error ?? "none")", file: file, line: line)
    }
    private func marker(_ book: Book) -> ReadingMarker? { store?.book(book.id)?.readingMarker }
    /// Waits until the reader has stayed at one place for a moment: a scrolled screen
    /// reports places on its way.
    private func settle(_ model: ReaderModel) async throws {
        var place = model.locator, since = Date()
        let deadline = Date().addingTimeInterval(10)
        while Date().timeIntervalSince(since) < 0.5, Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
            if model.locator != place { place = model.locator; since = Date() }
        }
    }
    /// Turns pages (or scrolls a screen) with the reader's own page command, until the reader
    /// is at a new place and, unless a jump is open, has recorded it as the reading stop.
    private func turn(_ model: ReaderModel, _ steps: Int, back: Bool = false, duringJump: Bool = false) async throws {
        for _ in 0..<steps {
            let before = model.locator
            // The command the reader's page controls send, waited for until the turn is over.
            _ = try await model.webView?.callAsyncJavaScript("await window.Leaf.command({action});",
                                                             arguments: ["action": back ? "previous" : "next"], in: nil, contentWorld: .page)
            try await waitUntil("page turn") { model.locator != before }
            try await settle(model)
            if !duringJump {
                try await waitUntil("reading stop at the new page") { self.store?.book(model.bookID)?.readingMarker?.locator == model.locator }
            }
        }
    }
    /// The text of the page now shown, as the engine reports it.
    private func pageText(_ model: ReaderModel) async throws -> String {
        let text = try await model.webView?.evaluateJavaScript("document.querySelector('foliate-view').lastLocation.range.toString()") as? String
        return try XCTUnwrap(text)
    }
    private func squeezed(_ text: String) -> String { String(text.filter { !$0.isWhitespace }) }
    private func failure(_ model: ReaderModel, limit: Int = RecapPolicy.windowCharacters) async -> RecapError? {
        do { _ = try await model.recapSource(limit: limit); return nil } catch { return error as? RecapError }
    }

    /// Checks a recap's text against the book: every block is the book's own text at its
    /// place, in order, from the stop's section and at most one before it, and the last
    /// block ends where the page the reader stopped on begins.
    private func verify(_ source: RecapSource, in model: ReaderModel, pageStartsWith page: String, limit: Int, context: String) async throws {
        let cutoff = BookTextBoundary(section: source.cutoff.section, offset: source.cutoff.offset)
        let whole = BookTextBoundary(section: cutoff.section + 1, offset: 0)
        XCTAssertFalse(source.blocks.isEmpty, context)
        XCTAssertLessThanOrEqual(source.characters, limit, context)
        XCTAssertLessThanOrEqual(Set(source.blocks.map(\.section)).count, 2, "At most the current and the preceding section: \(context)")
        XCTAssertTrue(source.blocks.allSatisfy { $0.section <= cutoff.section }, context)
        var end = (section: -1, offset: 0)
        for block in source.blocks {
            try await model.bookText.prepareSection(block.section)
            let saved = model.bookText.read(section: block.section, position: block.start, length: block.text.utf16.count, within: whole)?.text
            XCTAssertEqual(saved, block.text, "Block \(block.id) is not the book's text at its place: \(context)")
            XCTAssertTrue(block.section > end.section || block.start >= end.offset, "Blocks out of order: \(context)")
            if block.section == cutoff.section {
                XCTAssertLessThanOrEqual(block.start + block.text.utf16.count, cutoff.offset, "Block \(block.id) reaches the page the reader stopped on: \(context)")
            }
            end = (block.section, block.start + block.text.utf16.count)
        }
        // Between the last block and the stop there is nothing but white space…
        if end.section == cutoff.section {
            let gap = model.bookText.read(section: cutoff.section, position: end.offset, length: cutoff.offset - end.offset, within: cutoff)?.text ?? "?"
            XCTAssertTrue(gap.allSatisfy(\.isWhitespace), "The window does not end immediately before the stop: '\(gap.prefix(80))' \(context)")
        } else {
            XCTAssertTrue((model.bookText.read(section: cutoff.section, position: 0, length: cutoff.offset, within: cutoff)?.text ?? "?").allSatisfy(\.isWhitespace), context)
        }
        // …and the stop is the first text of the page the reader stopped on.
        let after = squeezed(model.bookText.read(section: cutoff.section, position: cutoff.offset, length: 400, within: whole)?.text ?? "")
        let shown = squeezed(page)
        XCTAssertGreaterThan(shown.count, 40, context)
        XCTAssertTrue(after.hasPrefix(shown.prefix(80)), "The cutoff is not the start of the saved page.\nAfter the cutoff: \(after.prefix(100))\nPage: \(shown.prefix(100))\n\(context)")
    }

    func testReadingStopFollowsPageTurnsNotOpeningOrJumpsAndRecapTextEndsBeforeItInBothFlows() async throws {
        for scrolling in [false, true] {
            let (book, url) = try prepare("The Art of Noticing.epub"), context = "scrolling=\(scrolling)"
            var prefs = preferences; prefs.scrolling = scrolling
            var model = try await show(book, url: url, preferences: prefs)

            // Opening a book is not reading it, and a jump from Contents is not either.
            XCTAssertNil(marker(book), context)
            let noStop = await failure(model)
            XCTAssertEqual(noStop, .noStop, context)
            let opened = model.locator
            model.send("navigate", value: try XCTUnwrap(model.chapters.dropFirst().first?.href))
            try await waitUntil("jump to chapter 2") { model.locator != opened && model.returnPoint != nil }
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertNil(marker(book), context)
            // Dismissing the way back keeps the new place: reading goes on from here.
            model.dismissReturnPoint()
            XCTAssertEqual(marker(book)?.locator, model.locator, context)

            // Page turns move the stop to the page now shown.
            try await turn(model, 2)
            var stop = try XCTUnwrap(marker(book), context)
            XCTAssertEqual(stop.locator, model.locator, context); XCTAssertEqual(stop.edition, book.fingerprint)
            XCTAssertEqual(stop.progress, model.fraction, accuracy: 0.0001, context); XCTAssertEqual(stop.chapter, model.chapterTitle, context)
            XCTAssertFalse(stop.jumpPending, context); XCTAssertLessThan(abs(stop.readAt.timeIntervalSinceNow), 30, context)

            let page = try await pageText(model)
            let source = try await model.recapSource(limit: RecapPolicy.windowCharacters)
            XCTAssertEqual(source.stop, stop, context); XCTAssertEqual(source.edition, book.fingerprint, context)
            XCTAssertEqual(source.cutoff.progress, stop.progress, context)
            try await verify(source, in: model, pageStartsWith: page, limit: RecapPolicy.windowCharacters, context: context)
            // A lower passage limit bounds the window, and the smaller window is the end of the larger one.
            let small = try await model.recapSource(limit: 2_000)
            try await verify(small, in: model, pageStartsWith: page, limit: 2_000, context: "\(context), limit 2000")
            XCTAssertTrue(source.blocks.map(\.text).joined().hasSuffix(try XCTUnwrap(small.blocks.last).text), context)
            let start = try await model.textStart(of: stop.locator)
            let cutoff = try XCTUnwrap(start, context)
            XCTAssertEqual(BookTextBoundary(section: source.cutoff.section, offset: source.cutoff.offset), cutoff, context)
            let shown = try await model.textSpan(of: model.locator)
            let stopScreen = try XCTUnwrap(shown, context)
            XCTAssertTrue(stopScreen.shows(cutoff), "\(stopScreen) \(cutoff) \(context)"); XCTAssertGreaterThan(stopScreen.end, stopScreen.start, context)
            let recap = ChatRecap(cutoff: source.cutoff, chapter: source.chapter, points: [])
            XCTAssertFalse(recap.isAhead(of: stopScreen, progress: nil), context)

            // Turning back moves the stop back: the recap then ends earlier.
            try await turn(model, 1, back: true)
            let earlier = try XCTUnwrap(marker(book), context)
            XCTAssertEqual(earlier.locator, model.locator, context)
            let earlierStart = try await model.textStart(of: earlier.locator)
            let earlierCutoff = try XCTUnwrap(earlierStart, context)
            XCTAssertTrue(earlierCutoff.section < cutoff.section || earlierCutoff.offset < cutoff.offset, "\(earlierCutoff) vs \(cutoff), \(context)")
            // The page before the stop ends where the recap ends: nothing in the recap is
            // later than what this screen shows.
            let before = try await model.textSpan(of: earlier.locator)
            let earlierScreen = try XCTUnwrap(before, context)
            // (A screen scrolled back can end a line short of the stop: its edges are margins.)
            if !scrolling, earlierScreen.section == cutoff.section {
                XCTAssertEqual(earlierScreen.end, cutoff.offset, "In Pages one page ends where the next begins: \(context)")
                XCTAssertFalse(recap.isAhead(of: earlierScreen, progress: nil), "\(earlierScreen) \(cutoff) \(context)")
            }
            let earlierPage = try await pageText(model)
            let earlierSource = try await model.recapSource(limit: RecapPolicy.windowCharacters)
            try await verify(earlierSource, in: model, pageStartsWith: earlierPage, limit: RecapPolicy.windowCharacters, context: "\(context), turned back")
            try await turn(model, 1)
            stop = try XCTUnwrap(marker(book), context)

            // A jump keeps the last ordinary stop, also while the reader pages around over there…
            let last = try XCTUnwrap(model.chapters.last?.href)
            model.send("navigate", value: last)
            try await waitUntil("jump to the last chapter") { model.locator != stop.locator && model.returnPoint != nil }
            try await Task.sleep(for: .milliseconds(300))
            var kept = try XCTUnwrap(marker(book), context)
            XCTAssertTrue(kept.jumpPending, context); XCTAssertEqual(kept.locator, stop.locator, context); XCTAssertEqual(kept.readAt, stop.readAt, context)
            try await turn(model, 1, back: true, duringJump: true)
            XCTAssertEqual(marker(book)?.locator, stop.locator, context)
            let duringJump = try await model.recapSource(limit: RecapPolicy.windowCharacters)
            XCTAssertEqual(duringJump.cutoff, source.cutoff, "A recap asked for during a jump still ends at the reading stop: \(context)")
            XCTAssertEqual(duringJump.blocks, source.blocks, context)
            // …until they come back.
            model.returnToReadingPoint()
            try await waitUntil("return") { model.returnPoint == nil && abs(model.fraction - stop.progress) < 0.01 }
            kept = try XCTUnwrap(marker(book), context)
            XCTAssertFalse(kept.jumpPending, context); XCTAssertEqual(kept.locator, stop.locator, context)

            // Reopening with other type and the other flow reflows the page: the stop is the same
            // text position, and opening neither moves it nor offers a recap so soon after reading.
            try await Task.sleep(for: .milliseconds(300))
            store?.flush()
            var reflowed = prefs; reflowed.scrolling = !scrolling; reflowed.fontSize = 28
            model = try await show(book, url: url, preferences: reflowed, size: CGSize(width: 720, height: 390))
            XCTAssertEqual(marker(book), kept, context)
            let reflowedStart = try await model.textStart(of: kept.locator)
            XCTAssertEqual(reflowedStart, cutoff, "The stop moved in the text after a reflow: \(context)")
            let reopened = try await model.textSpan(of: model.locator)
            XCTAssertTrue(try XCTUnwrap(reopened, context).shows(cutoff), "The reopened screen shows the stop: \(String(describing: reopened)) \(cutoff) \(context)")
            let reflowedSource = try await model.recapSource(limit: RecapPolicy.windowCharacters)
            XCTAssertEqual(reflowedSource.blocks, source.blocks, context)
            try await Task.sleep(for: .milliseconds(500))
            XCTAssertNil(model.recapInvitation, context)
        }
    }

    func testRecapIsOfferedOnlyWhenTheBookReopensAtAnOldReadingStopInBothFlows() async throws {
        for scrolling in [false, true] {
            let (book, url) = try prepare("The Art of Noticing.epub"), context = "scrolling=\(scrolling)"
            var prefs = preferences; prefs.scrolling = scrolling
            var model = try await show(book, url: url, locator: "section:1", preferences: prefs)
            try await turn(model, 2)
            let fresh = try XCTUnwrap(marker(book), context)
            let elsewhere = try XCTUnwrap(model.chapters.last?.href)
            store?.flush()
            // Four days later, in landscape with larger type: the page is saved under another
            // location, and it is still where reading stopped.
            var old = fresh; old.readAt = Date().addingTimeInterval(-RecapPolicy.offerAfter - 3_600)
            store?.setReadingMarker(book.id, old)
            var reflowed = prefs; reflowed.fontSize = 24
            model = try await show(book, url: url, preferences: reflowed, size: CGSize(width: 720, height: 390))
            try await waitUntil("offer") { model.recapInvitation != nil }
            XCTAssertEqual(model.recapInvitation, old, context)
            XCTAssertEqual(marker(book), old, "Opening must not renew the stop: \(context)")
            // Reading on takes the offer away and makes a new stop.
            try await turn(model, 1)
            XCTAssertNil(model.recapInvitation, context)
            XCTAssertLessThan(abs(try XCTUnwrap(marker(book)?.readAt).timeIntervalSinceNow), 30, context)

            // Reopened so soon after reading: no offer.
            store?.flush()
            model = try await show(book, url: url, preferences: prefs)
            try await Task.sleep(for: .milliseconds(800))
            XCTAssertNil(model.recapInvitation, context)

            // An old stop, but the reader jumped away from it and never came back: no offer…
            old = try XCTUnwrap(marker(book)); old.readAt = Date().addingTimeInterval(-RecapPolicy.offerAfter - 3_600)
            store?.setReadingMarker(book.id, old)
            model.send("navigate", value: elsewhere)
            try await waitUntil("jump") { model.returnPoint != nil && model.locator != old.locator }
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertEqual(marker(book)?.jumpPending, true, context)
            store?.flush()
            model = try await show(book, url: url, preferences: prefs)
            try await Task.sleep(for: .milliseconds(800))
            XCTAssertNil(model.recapInvitation, context)
            // …and none when the saved place was moved without a jump (listening, another device).
            var settled = old; settled.jumpPending = false
            store?.setReadingMarker(book.id, settled); store?.flush()
            model = try await show(book, url: url, preferences: prefs)
            try await Task.sleep(for: .milliseconds(800))
            XCTAssertNil(model.recapInvitation, "The book reopened somewhere else than the stop: \(context)")
            // The manual action still ends at the stop.
            let manual = try await model.recapSource(limit: RecapPolicy.windowCharacters)
            XCTAssertEqual(manual.stop, settled, context)

            // Opened at a bookmark or a search result: that is a jump, not a resume.
            model = try await show(book, url: url, locator: settled.locator, preferences: prefs)
            try await Task.sleep(for: .milliseconds(800))
            XCTAssertNil(model.recapInvitation, context)
        }
    }

    func testRecapTextInAKindleFileEndsBeforeTheReadingStopInBothFlows() async throws {
        for scrolling in [false, true] {
            let (book, url) = try prepare("RecapChapters.mobi", fixtures: true), context = "mobi scrolling=\(scrolling)"
            XCTAssertEqual(book.format, .mobi)
            var prefs = preferences; prefs.scrolling = scrolling
            let model = try await show(book, url: url, preferences: prefs)
            XCTAssertNil(marker(book), context)
            try await turn(model, 1)
            var stop = try XCTUnwrap(marker(book), context)
            XCTAssertEqual(stop.locator, model.locator, context)
            // Read on into the second chapter.
            var turns = 0
            while turns < 40 {
                let shown = try await pageText(model)
                if shown.contains("Chapter 2, paragraph") { break }
                try await turn(model, 1); turns += 1
            }
            // The first page of a chapter is a reading stop like any other.
            XCTAssertEqual(marker(book)?.locator, model.locator, context)
            XCTAssertLessThan(turns, 40, context)
            try await turn(model, 1)
            stop = try XCTUnwrap(marker(book), context)
            XCTAssertEqual(stop.locator, model.locator, context)
            let page = try await pageText(model)
            let source = try await model.recapSource(limit: RecapPolicy.windowCharacters)
            try await verify(source, in: model, pageStartsWith: page, limit: RecapPolicy.windowCharacters, context: context)
            let sent = source.blocks.map(\.text).joined(separator: "\n")
            XCTAssertTrue(sent.contains("Chapter 2, paragraph 1."), context)
            XCTAssertFalse(sent.contains("Chapter 3"), "Text after the stop was included: \(context)")
            // The window reaches back into the first chapter and no further.
            XCTAssertEqual(Set(source.blocks.map(\.section)), [source.cutoff.section - 1, source.cutoff.section], context)
            XCTAssertTrue(sent.contains("Chapter 1, paragraph 40."), context)
        }
    }

    /// Found by the recap flow: moving the progress bar while an earlier move was still
    /// loading its chapter ended in "This book could not be opened".
    func testAJumpOvertakenByAnotherLeavesTheBookOpenInPages() async throws {
        let (book, url) = try prepare("The Art of Noticing.epub")
        let model = try await show(book, url: url, locator: "section:1", preferences: preferences)
        try await turn(model, 2)
        for targets in [[0.0, 0.0], [0.9, 0.5], [0.2, 0.7, 0.0]] {
            let before = model.locator
            for target in targets { model.send("seek", value: target) }
            try await waitUntil("a new place after \(targets)") { model.locator != before || model.error != nil }
            try await settle(model)
            try await Task.sleep(for: .milliseconds(700))
            XCTAssertNil(model.error, "\(targets)")
        }
        // The reader still goes where it is sent.
        let last = model.locator
        model.send("seek", value: 0.45)
        try await waitUntil("one more jump") { model.locator != last || model.error != nil }
        try await settle(model)
        XCTAssertNil(model.error); XCTAssertEqual(model.fraction, 0.45, accuracy: 0.15)
        let text = try await pageText(model)
        XCTAssertGreaterThan(squeezed(text).count, 40)
    }

    func testPlacesWithoutAReliableStopAreRefusedInWords() async throws {
        let (book, url) = try prepare("The Art of Noticing.epub")
        let model = try await show(book, url: url, preferences: preferences)
        // A stop that belongs to another copy of the book, and one that this copy cannot place.
        store?.setReadingMarker(book.id, ReadingMarker(edition: "another-file", locator: model.locator, progress: 0.1, chapter: "", readAt: Date()))
        let otherCopy = await failure(model)
        XCTAssertEqual(otherCopy, .noStop)
        store?.setReadingMarker(book.id, ReadingMarker(edition: book.fingerprint, locator: "epubcfi(/6/998!/4/2/1:0)", progress: 0.1, chapter: "", readAt: Date()))
        let unplaced = await failure(model)
        XCTAssertEqual(unplaced, .unmatched)
        // The very first page: nothing before it to recap.
        store?.setReadingMarker(book.id, ReadingMarker(edition: book.fingerprint, locator: model.locator, progress: 0, chapter: "", readAt: Date()))
        let first = await failure(model)
        XCTAssertEqual(first, .tooLittle)
        for reason in [RecapError.noStop, .unmatched, .tooLittle, .unsupported, .sharingOff, .unsupportedAnswer] {
            XCTAssertFalse(reason.localizedDescription.isEmpty)
            XCTAssertFalse(reason.localizedDescription.contains("epubcfi"))
        }
    }

    // MARK: Continue reading and Finished

    /// Reading on to the end finishes a book; a slider jump to the end does not, and
    /// opening it is not reading. The last-read time follows page turns and scrolling only.
    func testReadingToTheEndFinishesTheBookButAJumpThereDoesNotInBothFlows() async throws {
        for scrolling in [false, true] {
            let (book, url) = try prepare("The Art of Noticing.epub"), context = "scrolling=\(scrolling)"
            var prefs = preferences; prefs.scrolling = scrolling
            let model = try await show(book, url: url, preferences: prefs)
            XCTAssertNil(store?.book(book.id)?.lastReadAt, "Opening is not reading, \(context)")

            model.send("seek", value: 1.0)
            try await waitUntil("jump to the end") { model.fraction >= 0.9 }
            try await settle(model)
            XCTAssertFalse(store?.book(book.id)?.isFinished == true, "A jump to the end does not finish, \(context)")
            XCTAssertNil(store?.book(book.id)?.lastReadAt, "A jump is not reading, \(context)")
            XCTAssertNotEqual(model.positionLabel, "100%", context)

            model.send("seek", value: 0.9)
            try await waitUntil("back from the end") { model.fraction < 0.95 }
            try await settle(model)
            model.dismissReturnPoint()
            for _ in 0..<40 where store?.book(book.id)?.isFinished != true {
                let before = model.locator
                _ = try await model.webView?.callAsyncJavaScript("await window.Leaf.command({action});",
                                                                 arguments: ["action": "next"], in: nil, contentWorld: .page)
                try await settle(model)
                if model.locator == before && model.fraction >= 0.995 { try await Task.sleep(for: .milliseconds(400)) }
            }
            XCTAssertTrue(store?.book(book.id)?.isFinished == true, "Reading to the end finishes, \(context), at \(model.fraction)")
            XCTAssertNotNil(store?.book(book.id)?.lastReadAt, context)
            XCTAssertEqual(model.positionLabel, "100%", context)
        }
    }

    // MARK: Where I read

    /// What a preview must leave alone: the saved place and everything that follows reading.
    private struct ReadingState: Equatable {
        let locator: String, progress: Double, lastOpenedAt: Date?, lastReadAt: Date?, positionUpdatedAt: Date?
        let marker: ReadingMarker?, finishedAt: Date?
        init?(_ book: Book?) {
            guard let book else { return nil }
            locator = book.locator; progress = book.progress; lastOpenedAt = book.lastOpenedAt; lastReadAt = book.lastReadAt
            positionUpdatedAt = book.positionUpdatedAt; marker = book.readingMarker; finishedAt = book.finishedAt
        }
    }

    func testAPreviewShowsTheBookAndTurningItsPagesChangesNothingInBothFlows() async throws {
        for scrolling in [false, true] {
            let (book, url) = try prepare("The Art of Noticing.epub"), context = "scrolling=\(scrolling)"
            var prefs = preferences; prefs.scrolling = scrolling
            // Read a little first, so there is a saved place, a last-read time and a Recap stop to keep.
            let reader = try await show(book, url: url, preferences: prefs)
            try await turn(reader, 2)
            store?.flush()
            let before = try XCTUnwrap(ReadingState(store?.book(book.id)), context)
            XCTAssertNotNil(before.marker, context)

            let preview = try await show(book, url: url, locator: before.locator, preferences: prefs, preview: true)
            preview.send("seek", value: 0.5)
            try await waitUntil("preview jump") { preview.fraction > 0.4 }
            try await settle(preview)
            for _ in 0..<3 {
                let place = preview.locator
                _ = try await preview.webView?.callAsyncJavaScript("await window.Leaf.command({action});", arguments: ["action": "next"], in: nil, contentWorld: .page)
                try await waitUntil("preview page turn") { preview.locator != place }
                try await settle(preview)
            }
            store?.flush()
            XCTAssertEqual(ReadingState(store?.book(book.id)), before, "A preview changes nothing, \(context)")
            XCTAssertNotEqual(preview.locator, before.locator, "The preview did move, \(context)")
        }
    }

    func testReadFromHereOffersTheWayBackToTheSavedPlace() async throws {
        let (book, url) = try prepare("The Art of Noticing.epub")
        let reader = try await show(book, url: url, preferences: preferences)
        try await turn(reader, 2)
        store?.flush()
        let saved = try XCTUnwrap(store?.book(book.id)?.locator)
        // A passage further on, found the way the places preview finds it: without moving the saved place.
        let preview = try await show(book, url: url, locator: saved, preferences: preferences, preview: true)
        preview.send("seek", value: 0.6)
        try await waitUntil("far place") { preview.fraction > 0.5 }
        try await settle(preview)
        let passage = preview.locator
        XCTAssertEqual(store?.book(book.id)?.locator, saved)

        let opened = try await show(book, url: url, locator: passage, preferences: preferences, returnsToSaved: true)
        XCTAssertEqual(opened.returnPoint?.locator, saved, "Back to the place saved before Read from here")
        XCTAssertGreaterThan(opened.fraction, 0.5)
        // Reading on from here is ordinary reading: the saved place follows.
        try await turn(opened, 1, duringJump: true)
        store?.flush()
        try await waitUntil("saved place follows") { self.store?.book(book.id)?.locator == opened.locator }
    }
}
