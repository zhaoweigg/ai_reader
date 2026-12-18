import Combine
import PDFKit
import SwiftUI
import XCTest
@testable import LeafReader

/// Follow the spoken passage in a PDF, in the book surface the reader shows, with a silent voice:
/// a page the narration turned is not a page the reader turned, as in an EPUB. Only a page the
/// reader turns to is reading, and only the last page reached that way finishes the book.
@MainActor
final class PDFListenFollowTests: XCTestCase {
    @MainActor private struct Rig {
        let book: Book
        let library: LibraryStore
        let model: ReaderModel
        let view: PDFView
        let session: ReadAloudSession
        let speaker: RecordingSpeaker
        let history: RecordingHistory
        let clock: ReadingClock
        let goals: ReadingGoalStore
        let journal: ReadingPlaceJournal
        let last: Int
        let reports: Reports

        var isFinished: Bool? { library.book(book.id)?.isFinished }
        var shownPage: Int? { PDFLocator.pageIndex(model.locator) }
        var spokenPage: Int? { session.passage.flatMap { PDFLocator.pageIndex($0.locator) } }
        var counted: Int? {
            goals.summary(year: Calendar.current.component(.year, from: Date()), library: library.books)?.count
        }
        var visits: [String] {
            journal.contents.visits.map { "\($0.mode.rawValue) \($0.range.display)\($0.finishedHere ? " finished" : "")" }
        }
    }
    private var window: UIWindow?

    /// A PDF of four pages of text, opened in a window as the reader opens one, with Listen, Reading
    /// statistics, the reading goal and Where I read connected as `ReaderView` connects them.
    private func open(pages: Int = 4, size: CGSize = CGSize(width: 420, height: 595), fontSize: CGFloat = 14) async throws -> Rig {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let disk = try LibraryDisk(root: root)
        let source = root.appendingPathComponent("Narrated pages.pdf")
        try UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: size)).writePDF(to: source) { context in
            for page in 1...pages {
                context.beginPage()
                for line in 0..<12 {
                    ("Page \(page), line \(line + 1): the boats move over the water." as NSString)
                        .draw(at: CGPoint(x: 40, y: 50 + line * 42), withAttributes: [.font: UIFont.systemFont(ofSize: fontSize)])
                }
            }
        }
        let book = try disk.prepareImport(source, existing: [])
        try disk.save([book])
        let library = LibraryStore(root: root, seedSamples: false)
        let history = RecordingHistory(), clock = ReadingClock(store: history)
        library.clock = clock
        let goals = ReadingGoalStore(directory: ReadingGoalStore.directory(in: root))
        library.goals = goals
        try goals.setGoal(year: Calendar.current.component(.year, from: Date()), target: 12, count: [], leaveOut: [])
        let suite = "PDFListenFollowTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set(true, forKey: ReadingPlaceCapture.Keys.enabled)
        let journal = ReadingPlaceJournal(), locator = ScriptedPlaceLocator()
        locator.answer = { PlaceFix(latitude: 35.0052, longitude: 135.7716, accuracy: 20, timestamp: Date()) }
        var schedule = ReadingPlaceCapture.Schedule()
        schedule.second = 0; schedule.spacing = 0; schedule.ceiling = 100_000; schedule.saveInterval = 0
        library.places = ReadingPlaceCapture(journal: journal, locator: locator, defaults: defaults, schedule: schedule, observesApp: false)

        let reports = Reports()
        let model = ReaderModel(bookID: book.id, library: library, initialLocator: nil)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 720)
        window.rootViewController = UIHostingController(rootView: PDFBookSurface(model: model, url: disk.fileURL(book), theme: .day))
        window.makeKeyAndVisible()
        self.window = window
        try await waitUntil("the PDF opens") { model.isReady && model.pdfView?.currentPage != nil && PDFLocator.pageIndex(model.locator) == 0 }
        try await Task.sleep(for: .milliseconds(400))

        let speaker = RecordingSpeaker()
        let session = ReadAloudSession(defaults: defaults, speaker: speaker, nowPlaying: RecordingNowPlaying())
        session.source = { [weak model] locator, stop in try await model?.readAloudPassage(at: locator, stop: stop) }
        session.highlight = { [weak model] passage, range, follow in model?.highlightReadAloud(passage, range: range, follow: follow) }
        session.onSpoken = { [weak model] spoken in
            model?.noteListening(); model?.notePlaceListening(spoken); model?.noteHistorySpoken(spoken)
        }
        session.onJump = { [weak model] in library.places?.jump(); model?.noteHistoryListenJump() }
        model.attachHistoryListen(session)
        // `ReaderView` follows `isPlaying` the same way, once it has changed.
        let playing = session.$state.map { $0 == .playing || $0 == .loading }.removeDuplicates().dropFirst()
            .receive(on: DispatchQueue.main).sink { [weak model] in model?.isListening = $0; library.places?.stop() }
        addTeardownBlock { @MainActor [weak self] in
            playing.cancel(); session.stop()
            self?.window?.isHidden = true; self?.window = nil
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        return Rig(book: book, library: library, model: model, view: try XCTUnwrap(model.pdfView), session: session, speaker: speaker,
                   history: history, clock: clock, goals: goals, journal: journal, last: pages - 1, reports: reports)
    }
    private func waitUntil(_ what: String, timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line,
                           _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { try await Task.sleep(for: .milliseconds(30)) }
        XCTAssertTrue(condition(), "Timed out waiting for: \(what)", file: file, line: line)
    }
    /// Speaks the passage word by word, as a voice reports it.
    private func speakPassage(_ rig: Rig) async throws {
        let length = try XCTUnwrap(rig.session.passage?.text.utf16.count)
        for start in stride(from: 0, to: length - 4, by: 40) {
            rig.speaker.progressed?(NSRange(location: start, length: 4))
            try await Task.sleep(for: .milliseconds(20))
        }
    }
    private func start(_ rig: Rig, page: Int = 0) async throws {
        rig.session.start(at: PDFLocator.position(page: page, offset: 0))
        try await waitUntil("Listen plays") { rig.session.state == .playing && rig.model.isListening }
    }
    /// Moves the book as a finger does: the page's scroll view moves, and PDFKit reports the page.
    private func swipe(_ rig: Rig, to page: Int) async throws {
        let scroll = try XCTUnwrap(Self.scrollView(in: rig.view))
        let target = try XCTUnwrap(rig.view.document?.page(at: page))
        let top = rig.view.convert(target.bounds(for: rig.view.displayBox), from: target).minY + scroll.contentOffset.y
        let bottom = max(0, scroll.contentSize.height - scroll.bounds.height)
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: min(bottom, max(0, top))), animated: false)
        try await waitUntil("page \(page + 1) is shown") { rig.shownPage == page }
        try await Task.sleep(for: .milliseconds(100))
    }
    private static func scrollView(in view: UIView) -> UIScrollView? {
        (view as? UIScrollView) ?? view.subviews.lazy.compactMap(scrollView(in:)).first
    }

    func testListeningToTheLastPageFinishesNothingAndASwipeThereStillDoes() async throws {
        let rig = try await open()
        let countedBefore = rig.counted
        try await start(rig)
        for _ in 0..<40 where rig.session.state != .finished {
            try await speakPassage(rig)
            let before = rig.session.passage?.locator
            rig.speaker.finished?()
            try await waitUntil("the voice goes on") {
                rig.session.state == .finished || (rig.session.state == .playing && rig.session.passage?.locator != before)
            }
        }
        XCTAssertEqual(rig.session.state, .finished)
        try await waitUntil("Follow shows the last page") { rig.shownPage == rig.last }
        try await waitUntil("Listen has ended") { !rig.model.isListening }
        XCTAssertEqual(rig.isFinished, false, "Listening to the end does not finish the book")
        XCTAssertEqual(rig.counted, countedBefore, "Nothing is counted toward the goal")
        XCTAssertTrue(rig.history.finishes.isEmpty)
        XCTAssertEqual(rig.clock.confirmations, 0, "No page was turned by the reader")
        XCTAssertEqual(rig.clock.ignoredTurns, 0, "The voice's page is not reported as a turn")
        XCTAssertFalse(rig.history.spans.contains { $0.mode == .read })
        XCTAssertTrue(rig.history.spans.contains { $0.mode == .listened }, "Listening time is kept")
        XCTAssertEqual(rig.visits, ["listened pp. 1–4"], "Where I read keeps the listening, and no reading")
        XCTAssertNotNil(rig.library.book(rig.book.id)?.lastReadAt, "Continue reading knows the book was listened to")

        // The same page, reached by the reader.
        try await swipe(rig, to: rig.last - 1)
        XCTAssertEqual(rig.isFinished, false)
        try await swipe(rig, to: rig.last)
        XCTAssertEqual(rig.isFinished, true, "Swiping to the last page finishes the book")
        XCTAssertEqual(rig.counted, (countedBefore ?? 0) + 1)
        XCTAssertEqual(rig.history.finishes.map(\.kind), [.byReading])
        XCTAssertEqual(rig.clock.confirmations, 2)
    }

    /// A link is a jump, as in an EPUB: following one to the last page finishes nothing.
    func testALinkToTheLastPageIsNotReading() async throws {
        let rig = try await open()
        let page = try XCTUnwrap(rig.view.document?.page(at: rig.last))
        rig.view.perform(PDFActionGoTo(destination: PDFDestination(page: page, at: CGPoint(x: 0, y: 595))))
        try await waitUntil("the link's page is shown") { rig.shownPage == rig.last }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(rig.isFinished, false)
        XCTAssertEqual(rig.clock.confirmations, 0)
        XCTAssertTrue(rig.history.finishes.isEmpty)
        // Reading on from there counts.
        try await swipe(rig, to: rig.last - 1)
        XCTAssertEqual(rig.clock.confirmations, 1)
        try await swipe(rig, to: rig.last)
        XCTAssertEqual(rig.isFinished, true)
    }

    /// Of wide pages, several fit on the screen: PDFKit then reports a later page than the one it
    /// was sent to, soon after the PDF opens and after a jump near the end. Neither is a page turned.
    private static let shapes = [("tall", CGSize(width: 420, height: 595)), ("wide", CGSize(width: 595, height: 335)),
                                 ("strip", CGSize(width: 595, height: 200))]
    func testOpeningAPDFIsNotReadingAndTurningItsPageIs() async throws {
        for (shape, size) in Self.shapes {
            for pages in [3, 8] {
                let rig = try await open(pages: pages, size: size)
                try await settle(rig)
                print("PDF-JUMP open \(shape) of \(pages): reported \(rig.reports.pages), shown \(rig.shownPage ?? -1)")
                assertNothingRead(rig, "opening \(pages) \(shape) pages")
                guard pages == 8 else { continue }
                rig.model.send("next")
                try await settle(rig)
                print("PDF-JUMP next \(shape): reported \(rig.reports.pages), shown \(rig.shownPage ?? -1)")
                XCTAssertEqual(rig.clock.confirmations, 1, "Going on a page in \(shape) pages is reading")
            }
        }
    }
    func testAJumpToThePageBeforeTheLastIsNotReading() async throws {
        for (shape, size) in Self.shapes {
            for way in ["contents", "search", "slider", "place"] {
                let rig = try await open(pages: 8, size: size)
                try await settle(rig)
                let target = rig.last - 1, before = rig.reports.pages.count
                switch way {
                case "contents": rig.model.send("navigate", value: rig.model.chapters[target].href)
                case "search":
                    rig.model.search("Page \(target + 1), line 1:")
                    let result = try XCTUnwrap(rig.model.searchResults.first)
                    XCTAssertEqual(PDFLocator.pageIndex(result.locator), target)
                    rig.model.send("navigate", value: result.locator)
                case "slider": rig.model.send("seek", value: Double(target) / Double(rig.last))
                default:
                    // A saved listening place: a line well down the page.
                    let text = try XCTUnwrap(rig.view.document?.page(at: target)?.string) as NSString
                    let line = text.range(of: "line \(size.height > 400 ? 9 : 3):").location
                    XCTAssertNotEqual(line, NSNotFound)
                    rig.model.send("navigate", value: PDFLocator.position(page: target, offset: line))
                }
                try await waitUntil("\(shape) \(way): the jump is made") { (rig.shownPage ?? 0) >= target }
                try await settle(rig)
                print("PDF-JUMP \(shape) \(way): asked for \(target), reported \(rig.reports.pages.dropFirst(before)), shown \(rig.shownPage ?? -1)")
                assertNothingRead(rig, "\(shape) \(way)")
                guard rig.shownPage == target else { continue }
                rig.model.send("next")
                try await waitUntil("\(shape) \(way): the last page") { rig.shownPage == rig.last }
                XCTAssertEqual(rig.isFinished, true, "\(shape) \(way): going on to the last page finishes the book")
            }
        }
    }
    /// PDFKit looks at the page again on its next passes over the view.
    private func settle(_ rig: Rig) async throws {
        for _ in 0..<5 {
            rig.view.highlightedSelections = nil
            rig.view.setNeedsLayout(); rig.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(80))
        }
    }
    private func assertNothingRead(_ rig: Rig, _ what: String, line: UInt = #line) {
        XCTAssertEqual(rig.isFinished, false, "\(what) does not finish the book", line: line)
        XCTAssertEqual(rig.clock.confirmations, 0, "\(what) is not a page turned", line: line)
        XCTAssertTrue(rig.history.finishes.isEmpty, what, line: line)
        XCTAssertFalse(rig.journal.contents.visits.contains { $0.mode == .read }, "\(what) adds no reading to Where I read", line: line)
    }
    /// The pages PDFKit reports, in order.
    @MainActor private final class Reports {
        private(set) var pages: [Int] = []
        private var token: NSObjectProtocol?
        init() {
            token = NotificationCenter.default.addObserver(forName: .PDFViewPageChanged, object: nil, queue: nil) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let view = note.object as? PDFView, let page = view.currentPage, let index = view.document?.index(for: page) else { return }
                    self?.pages.append(index)
                }
            }
        }
        deinit { if let token { NotificationCenter.default.removeObserver(token) } }
    }

    func testAPageSwipedToWhileTheVoiceSpeaksIsStillReading() async throws {
        let rig = try await open()
        try await start(rig)
        // Follow has moved the book to the line being spoken, some of the way down the page.
        try await speakPassage(rig)
        let turns = rig.clock.ignoredTurns
        try await swipe(rig, to: 2)
        XCTAssertEqual(rig.session.state, .playing)
        XCTAssertEqual(rig.clock.ignoredTurns, turns + 1, "Reported as a turn; the listening span takes it in")
        XCTAssertEqual(rig.isFinished, false)
        try await swipe(rig, to: rig.last)
        XCTAssertEqual(rig.session.state, .playing)
        XCTAssertEqual(rig.isFinished, true, "The reader went to the last page; what the voice does meanwhile changes nothing")

        // The voice takes the book back to its own line: not a page turned either.
        let after = rig.clock.ignoredTurns
        rig.speaker.progressed?(NSRange(location: 2, length: 4))
        try await waitUntil("Follow shows the spoken page") { rig.shownPage == rig.spokenPage }
        XCTAssertEqual(rig.clock.ignoredTurns, after)
    }

    func testComingBackToAPausedVoiceOnTheLastPageIsNotReading() async throws {
        let rig = try await open()
        try await start(rig)
        rig.speaker.progressed?(NSRange(location: 2, length: 4))
        // Locked: the voice goes on to the last page and the screen does not follow.
        rig.session.setForeground(false)
        for _ in 0..<40 where rig.spokenPage != rig.last {
            let before = rig.session.passage?.locator
            rig.speaker.finished?()
            try await waitUntil("the next passage") { rig.session.state == .playing && rig.session.passage?.locator != before }
        }
        rig.speaker.progressed?(NSRange(location: 2, length: 4))
        rig.session.pause()
        try await waitUntil("paused") { !rig.model.isListening }
        XCTAssertEqual(rig.shownPage, 0)
        let visits = rig.visits
        rig.session.setForeground(true)
        try await waitUntil("the page catches up") { rig.shownPage == rig.last }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(rig.isFinished, false)
        XCTAssertEqual(rig.clock.confirmations, 0)
        XCTAssertEqual(rig.visits, visits, "Catching up with the voice adds no reading")
        XCTAssertTrue(rig.history.finishes.isEmpty)
        // Reading on from there, with no stale mark left behind, counts at once.
        try await swipe(rig, to: rig.last - 1)
        XCTAssertEqual(rig.clock.confirmations, 1)
        try await swipe(rig, to: rig.last)
        XCTAssertEqual(rig.isFinished, true)
    }

    // MARK: The spoken line and what covers the book

    /// Speaks the line `offset` characters into a page, and says where it is on the screen.
    @discardableResult
    private func speakLine(_ rig: Rig, page index: Int, offset: Int, follow: Bool = true) async throws -> CGRect {
        let document = try XCTUnwrap(rig.view.document)
        let passage = try await PDFReadAloudSource.passage(in: document, at: PDFLocator.position(page: index, offset: offset))
        rig.model.highlightReadAloud(try XCTUnwrap(passage), range: NSRange(location: 0, length: 4), follow: follow)
        rig.view.layoutIfNeeded()
        return try spokenLine(rig)
    }
    private func speakBreak(_ rig: Rig, page index: Int, offset: Int) async throws {
        let document = try XCTUnwrap(rig.view.document), text = try XCTUnwrap(document.page(at: index)?.string) as NSString
        XCTAssertEqual(text.substring(with: NSRange(location: offset, length: 1)).trimmingCharacters(in: .whitespacesAndNewlines), "")
        let passage = ReadAloudPassage(text: "\n", locator: PDFLocator.position(page: index, offset: offset), nextLocator: "", language: "", label: "")
        rig.model.highlightReadAloud(passage, range: NSRange(location: 0, length: 1), follow: true)
    }
    private func spokenLine(_ rig: Rig) throws -> CGRect {
        let selection = try XCTUnwrap(rig.view.highlightedSelections?.first), page = try XCTUnwrap(selection.pages.first)
        return rig.view.convert(selection.bounds(for: page), from: page)
    }
    /// Where each line of a page begins in its text.
    private func lineStarts(_ rig: Rig, page index: Int) throws -> [Int] {
        let text = try XCTUnwrap(rig.view.document?.page(at: index)?.string) as NSString
        return (1...12).map { text.range(of: "Page \(index + 1), line \($0):").location }.filter { $0 != NSNotFound }
    }

    func testFollowKeepsTheSpokenLineAboveThePlayer() async throws {
        let rig = try await open()
        let scroll = try XCTUnwrap(Self.scrollView(in: rig.view))
        // The player above the bottom controls.
        let covered: CGFloat = 240
        rig.model.spokenBottomClearance = covered
        for page in [0, 1, rig.last] {
            for offset in try lineStarts(rig, page: page) {
                let line = try await speakLine(rig, page: page, offset: offset)
                let place = "page \(page + 1), character \(offset): \(line) in \(rig.view.bounds.size)"
                XCTAssertGreaterThanOrEqual(line.minY, -1, place)
                XCTAssertLessThanOrEqual(line.maxY, rig.view.bounds.height - covered + 1, "Behind the player: \(place)")
                // Another word of a line in clear view moves nothing.
                let before = scroll.contentOffset
                try await speakLine(rig, page: page, offset: offset + 8)
                XCTAssertEqual(scroll.contentOffset, before, place)
                // Neither does the line break after it, which has no letter on the page.
                let text = try XCTUnwrap(rig.view.document?.page(at: page)?.string) as NSString
                let end = text.range(of: "\n", range: NSRange(location: offset, length: text.length - offset)).location
                if end != NSNotFound { try await speakBreak(rig, page: page, offset: end) }
                XCTAssertEqual(scroll.contentOffset, before, place)
            }
        }
    }

    /// With Ask Leaf open the player is at the top, and the first line of the document comes out
    /// from under it, as the last one comes out from behind Ask Leaf.
    func testFollowClearsWhatCoversTheBookFromAboveToo() async throws {
        let rig = try await open()
        let scroll = try XCTUnwrap(Self.scrollView(in: rig.view))
        let top: CGFloat = 170, bottom: CGFloat = 330
        rig.model.spokenBottomClearance = bottom
        rig.model.spokenTopClearance = top
        func assertClear(_ line: CGRect, _ what: String, at: UInt = #line) {
            XCTAssertGreaterThanOrEqual(line.minY, top - 1, what, line: at)
            XCTAssertLessThanOrEqual(line.maxY, rig.view.bounds.height - bottom + 1, what, line: at)
        }
        for page in 0...rig.last {
            for offset in try lineStarts(rig, page: page) {
                assertClear(try await speakLine(rig, page: page, offset: offset), "page \(page + 1), character \(offset)")
            }
        }
        let first = try await speakLine(rig, page: 0, offset: 0)
        assertClear(first, "the first line again")
        XCTAssertLessThan(scroll.contentOffset.y, 0, "There is room above the first page for it")
        // The voice moved the book, all the way to the last page and back: nothing was read.
        try await settle(rig)
        assertNothingRead(rig, "Follow")
        // Listen stops: the room goes, and the page is as it was.
        rig.model.highlightReadAloud(nil, range: NSRange(location: NSNotFound, length: 0), follow: false)
        rig.model.spokenTopClearance = 0; rig.model.spokenBottomClearance = 0
        try await settle(rig)
        XCTAssertEqual(scroll.contentInset, .zero)
        XCTAssertGreaterThanOrEqual(scroll.contentOffset.y, 0)
        assertNothingRead(rig, "stopping Listen")
    }

    /// What comes up over the spoken line moves the book by just enough, and only if the reader
    /// was looking at that line. Going away again, it moves nothing.
    func testFollowKeepsTheSpokenLineInViewWhenThePlayerGrows() async throws {
        let rig = try await open()
        let scroll = try XCTUnwrap(Self.scrollView(in: rig.view))
        rig.model.spokenBottomClearance = 130
        let lines = try lineStarts(rig, page: 1)
        try await speakLine(rig, page: 1, offset: lines[0])
        let low = try await speakLine(rig, page: 1, offset: lines[11])
        XCTAssertGreaterThan(low.maxY, rig.view.bounds.height - 260, "Low on the page")
        let before = scroll.contentOffset.y
        rig.model.spokenBottomClearance = 260
        XCTAssertEqual(try spokenLine(rig).maxY, rig.view.bounds.height - 260, accuracy: 1.5)
        let moved = scroll.contentOffset.y
        XCTAssertGreaterThan(moved, before)
        rig.model.spokenBottomClearance = 130
        XCTAssertEqual(scroll.contentOffset.y, moved, accuracy: 0.5)
        // The reader looks at another place: it stays there until the voice goes on.
        scroll.contentOffset.y = 0
        rig.model.spokenBottomClearance = 260
        XCTAssertEqual(scroll.contentOffset.y, 0, accuracy: 0.5)
    }

    func testFollowKeepsTheZoomAndTheSidewaysPlace() async throws {
        let rig = try await open()
        let scroll = try XCTUnwrap(Self.scrollView(in: rig.view))
        rig.model.spokenBottomClearance = 240
        rig.view.scaleFactor *= 2.5
        rig.view.layoutIfNeeded()
        let scale = rig.view.scaleFactor
        scroll.contentOffset.x = 200
        for page in [0, rig.last] {
            for offset in try lineStarts(rig, page: page) {
                let line = try await speakLine(rig, page: page, offset: offset)
                XCTAssertGreaterThanOrEqual(line.minY, -1)
                XCTAssertLessThanOrEqual(line.maxY, rig.view.bounds.height - 240 + 1, "page \(page + 1), character \(offset)")
                XCTAssertEqual(scroll.contentOffset.x, 200, accuracy: 0.5)
            }
        }
        XCTAssertEqual(rig.view.scaleFactor, scale, accuracy: 0.001)
        // Nothing of the line shows, as when the voice goes on to the next column: then it is brought in.
        scroll.contentOffset.x = scroll.contentSize.width - scroll.bounds.width
        let start = try lineStarts(rig, page: 1)[3]
        rig.model.highlightReadAloud(nil, range: NSRange(location: NSNotFound, length: 0), follow: false)
        let line = try await speakLine(rig, page: 1, offset: start)
        XCTAssertGreaterThan(line.intersection(rig.view.bounds).width, 0)
        XCTAssertEqual(rig.view.scaleFactor, scale, accuracy: 0.001)
    }

    func testWithFollowOffTheBookStaysWhereItIs() async throws {
        let rig = try await open()
        let scroll = try XCTUnwrap(Self.scrollView(in: rig.view))
        let before = scroll.contentOffset
        rig.model.spokenBottomClearance = 240
        for page in [0, 1, rig.last] {
            for offset in try lineStarts(rig, page: page) {
                try await speakLine(rig, page: page, offset: offset, follow: false)
                XCTAssertEqual(scroll.contentOffset, before)
            }
        }
        rig.model.spokenTopClearance = 170; rig.model.spokenBottomClearance = 330
        XCTAssertEqual(scroll.contentOffset, before)
        rig.model.spokenTopClearance = 0; rig.model.spokenBottomClearance = 0
        XCTAssertEqual(scroll.contentOffset, before)
    }

    /// A document shorter than the screen: PDFKit centres it, so its last line can be behind the
    /// player with nothing to scroll.
    func testFollowClearsThePlayerInADocumentShorterThanTheScreen() async throws {
        for (pages, size) in [(1, CGSize(width: 420, height: 300)), (1, CGSize(width: 420, height: 595)), (2, CGSize(width: 595, height: 200))] {
            let rig = try await open(pages: pages, size: size)
            let scroll = try XCTUnwrap(Self.scrollView(in: rig.view)); try await settle(rig)
            let page = try XCTUnwrap(rig.view.document?.page(at: pages - 1)), paper = page.bounds(for: .cropBox)
            let lines = try lineStarts(rig, page: pages - 1).filter { paper.contains(page.characterBounds(at: $0)) }
            for (top, bottom) in [(CGFloat(0), CGFloat(130)), (0, 240), (0, 300), (170, 330)] {
                rig.model.spokenTopClearance = top; rig.model.spokenBottomClearance = bottom; try await settle(rig)
                for offset in [try XCTUnwrap(lines.last), lines[0]] {
                    try await speakLine(rig, page: pages - 1, offset: offset); try await settle(rig)
                    let line = try await speakLine(rig, page: pages - 1, offset: offset)
                    let what = "\(pages) pages of \(size), covered \(top) and \(bottom), character \(offset): \(line) in \(rig.view.bounds.size), offset \(scroll.contentOffset), inset \(scroll.contentInset), paper \(rig.view.convert(paper, from: page))"
                    print("SHORT \(what)")
                    XCTAssertGreaterThanOrEqual(line.minY, top - 1, what)
                    XCTAssertLessThanOrEqual(line.maxY, rig.view.bounds.height - bottom + 1, what)
                }
            }
        }
    }

    /// The whole line is marked, on every page, as soon as Listen starts from the page on screen.
    func testTheWholeSpokenLineIsMarkedOnEveryPage() async throws {
        for fontSize: CGFloat in [14, 20] {
            let rig = try await open(fontSize: fontSize)
            rig.session.start(at: rig.model.visiblePDFListeningPosition())
            try await waitUntil("Listen plays") { rig.session.state == .playing }
            for page in 0...rig.last {
                for offset in try lineStarts(rig, page: page) {
                    for step in [0, 5, 13] {
                        let line = try await speakLine(rig, page: page, offset: offset + step)
                        let text = rig.view.highlightedSelections?.first?.string ?? ""
                        XCTAssertTrue(text.contains("water") && line.width > 100, "\(fontSize) pt, page \(page + 1), \(offset)+\(step): \(text) \(line)")
                    }
                }
            }
        }
    }

    func testProbeLines() async throws {
        func look(_ page: PDFPage, _ what: String) {
            let text = (page.string ?? "") as NSString
            var bad: [Int] = [], sample = ""
            for index in 0..<min(text.length, 400) {
                guard let selection = page.selection(for: NSRange(location: index, length: 1)) else { bad.append(index); continue }
                let own = page.characterBounds(at: index)
                selection.extendForLineBoundaries()
                let line = selection.bounds(for: page)
                if line.isNull || line.width < own.width * 1.5 {
                    bad.append(index)
                    if sample.isEmpty { sample = "at \(index) own \(own) extended \(line) string \(String(describing: selection.string)) pages \(selection.pages.count) byPoint \(String(describing: page.selectionForLine(at: CGPoint(x: own.midX, y: own.midY))?.bounds(for: page)))" }
                }
            }
            print("LINES \(what): \(text.length) characters, bad \(bad.count) \(bad.prefix(12)) \(sample)")
        }
        let sea = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 420, height: 595)).pdfData { context in
            for page in 1...3 {
                context.beginPage()
                for line in 1...14 { ("Page \(page), line \(line), by the sea." as NSString).draw(at: CGPoint(x: 40, y: 26 + (line - 1) * 40), withAttributes: [.font: UIFont.systemFont(ofSize: 20)]) }
            }
        }
        for page in 0..<3 { look(try XCTUnwrap(PDFDocument(data: sea)?.page(at: page)), "sea, document gone, page \(page + 1)") }
        let held = try XCTUnwrap(PDFDocument(data: sea))
        for page in 0..<3 { look(try XCTUnwrap(held.page(at: page)), "sea, document held, page \(page + 1)") }
        let first = try XCTUnwrap(held.page(at: 0))
        _ = first.thumbnail(of: CGSize(width: 300, height: 440), for: .cropBox); look(first, "sea after a thumbnail")
        _ = first.selection(for: first.bounds(for: .cropBox)); look(first, "sea after a page selection")
        if let sample = Bundle.main.urls(forResourcesWithExtension: "pdf", subdirectory: nil)?.first ?? Bundle.main.url(forResource: "Notes from the Coast", withExtension: "pdf", subdirectory: "Samples"), let coast = PDFDocument(url: sample) {
            for page in 0..<coast.pageCount { look(try XCTUnwrap(coast.page(at: page)), "\(sample.lastPathComponent) page \(page + 1)") }
        } else { print("LINES no sample") }
        // In the reader, as it opens and as Listen starts.
        let rig = try await open()
        let shown = try XCTUnwrap(rig.view.document?.page(at: 0))
        look(shown, "reader, open")
        _ = rig.model.visiblePDFListeningPosition(); look(shown, "reader, after the visible place")
        rig.model.synchronizeAnnotations(); look(shown, "reader, annotations")
        rig.session.start(at: PDFLocator.position(page: 0, offset: 0)); try await Task.sleep(for: .milliseconds(400)); look(shown, "reader, Listen started")
        rig.view.highlightedSelections = nil; look(shown, "reader, no highlight")
        try await Task.sleep(for: .seconds(2)); look(shown, "reader, later")
    }
}
