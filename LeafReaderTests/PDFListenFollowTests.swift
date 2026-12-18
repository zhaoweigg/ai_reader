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

    private static func lines(_ page: Int) -> [String] { PlainPDF.prose(page: page, lines: 12, width: 34) }

    /// A PDF of four pages of text, opened in a window as the reader opens one, with Listen, Reading
    /// statistics, the reading goal and Where I read connected as `ReaderView` connects them.
    private func open(pages: Int = 4, size: CGSize = CGSize(width: 420, height: 595), data: Data? = nil) async throws -> Rig {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let disk = try LibraryDisk(root: root)
        let source = root.appendingPathComponent("Narrated pages.pdf")
        let text = (0..<pages).map(Self.lines)
        try (data ?? PlainPDF.data(text, size: size, fontSize: 14, top: 64, spacing: 42)).write(to: source)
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
                    rig.model.search(Self.lines(target)[0])
                    let result = try XCTUnwrap(rig.model.searchResults.first { PDFLocator.pageIndex($0.locator) == target })
                    XCTAssertEqual(PDFLocator.pageIndex(result.locator), target)
                    rig.model.send("navigate", value: result.locator)
                case "slider": rig.model.send("seek", value: Double(target) / Double(rig.last))
                default:
                    // A saved listening place: a line well down the page.
                    let text = try XCTUnwrap(rig.view.document?.page(at: target)?.string) as NSString
                    let line = text.range(of: Self.lines(target)[size.height > 400 ? 8 : 2]).location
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
        return Self.lines(index).map { text.range(of: $0).location }.filter { $0 != NSNotFound }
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

    /// The way-back pill above the player covers the last line of the document too. When it goes, the
    /// book does not move, and the room for it goes once the book has left it.
    func testFollowClearsTheWayBackPillAndNothingMovesWhenItGoes() async throws {
        let rig = try await open()
        let scroll = try XCTUnwrap(Self.scrollView(in: rig.view)), height = rig.view.bounds.height
        rig.model.spokenBottomClearance = 240
        let lines = try lineStarts(rig, page: rig.last)
        let last = try await speakLine(rig, page: rig.last, offset: lines[11])
        XCTAssertLessThanOrEqual(last.maxY, height - 240 + 1)
        let without = scroll.contentInset.bottom
        // It comes up over the line being spoken.
        rig.model.spokenPillClearance = 300
        XCTAssertLessThanOrEqual(try spokenLine(rig).maxY, height - 300 + 1)
        XCTAssertGreaterThan(scroll.contentInset.bottom, without)
        let before = scroll.contentOffset
        rig.model.spokenPillClearance = 0
        rig.view.layoutIfNeeded(); try await settle(rig)
        XCTAssertEqual(scroll.contentOffset, before, "The pill goes and the book stays")
        try await speakLine(rig, page: rig.last, offset: lines[11] + 8)
        XCTAssertEqual(scroll.contentOffset, before)
        // The book moves on: no room is left for a pill that is not there.
        try await speakLine(rig, page: 0, offset: try lineStarts(rig, page: 0)[0])
        rig.view.setNeedsLayout(); rig.view.layoutIfNeeded()
        XCTAssertEqual(scroll.contentInset.bottom, without, accuracy: 1)
        try await settle(rig)
        assertNothingRead(rig, "Follow")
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
            let lines = try lineStarts(rig, page: pages - 1).filter { paper.contains(page.selection(for: NSRange(location: $0, length: 1))?.bounds(for: page) ?? .null) }
            for (top, bottom) in [(CGFloat(0), CGFloat(130)), (0, 240), (0, 300), (170, 330)] {
                rig.model.spokenTopClearance = top; rig.model.spokenBottomClearance = bottom; try await settle(rig)
                for offset in [try XCTUnwrap(lines.last), lines[0]] {
                    try await speakLine(rig, page: pages - 1, offset: offset); try await settle(rig)
                    let line = try await speakLine(rig, page: pages - 1, offset: offset)
                    let what = "\(pages) pages of \(size), covered \(top) and \(bottom), character \(offset): \(line) in \(rig.view.bounds.size), offset \(scroll.contentOffset), inset \(scroll.contentInset), paper \(rig.view.convert(paper, from: page))"
                    XCTAssertGreaterThanOrEqual(line.minY, top - 1, what)
                    XCTAssertLessThanOrEqual(line.maxY, rig.view.bounds.height - bottom + 1, what)
                }
            }
        }
    }

    /// The whole line is marked, on every page, from the first word Listen speaks.
    func testTheWholeSpokenLineIsMarkedOnEveryPage() async throws {
        let rig = try await open()
        for page in 0...rig.last {
            // PDFKit has read the page by then.
            rig.view.go(to: try XCTUnwrap(rig.view.document?.page(at: page))); try await Task.sleep(for: .milliseconds(1200))
            for (index, offset) in try lineStarts(rig, page: page).enumerated() {
                for step in [0, 5, 13] {
                    try await speakLine(rig, page: page, offset: offset + step)
                    let marked = (rig.view.highlightedSelections?.first?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    XCTAssertEqual(marked, Self.lines(page)[index])
                }
            }
        }
    }

    /// PDFKit loses the places of the lines on some pages, such as a contents page. There is no line
    /// to follow then: the book stays, and goes to the spoken page only when none of it shows.
    func testFollowGoesToAPageWithoutLinesOnlyWhenItIsOffTheScreen() async throws {
        let rig = try await open()
        let scroll = try XCTUnwrap(Self.scrollView(in: rig.view)), view = try XCTUnwrap(rig.view as? ReaderPDFView)
        let page = try XCTUnwrap(view.document?.page(at: 0)), other = try XCTUnwrap(view.document?.page(at: 2))
        let nowhere = CGRect(x: CGFloat.infinity, y: CGFloat.infinity, width: 0, height: 0) // PDFKit's own answer.
        func top(_ page: PDFPage) -> CGFloat { view.convert(page.bounds(for: .cropBox), from: page).minY }
        rig.model.spokenTopClearance = 100; rig.model.spokenBottomClearance = 240
        let start = scroll.contentOffset
        view.followSpoken((nowhere, page))
        XCTAssertEqual(scroll.contentOffset, start, "The page shows")
        view.followSpoken((nowhere, other))
        XCTAssertEqual(top(other), 100, accuracy: 2, "The top of the spoken page is in clear view")
        let there = scroll.contentOffset
        view.followSpoken((nowhere, other))
        XCTAssertEqual(scroll.contentOffset, there)
        view.followSpoken((nowhere, page))
        let back = scroll.contentOffset
        try await speakLine(rig, page: 0, offset: 0)
        XCTAssertEqual(scroll.contentOffset, back, "And back, with the first line of the document in clear view")
        try await settle(rig)
        assertNothingRead(rig, "Follow")
    }

    // MARK: Temporary: what makes PDFKit lose the lines of a page, and whether a public setting prevents it.

    private static func contents(info: String = "") -> Data {
        let names = ["The sea wall", "A lamp still lit", "Two old boats", "The ferry stops", "Bread and salt", "The long sand", "Blue doors", "A quiet street",
                     "The ladder lent", "Gulls at noon", "Rain by night", "The north rocks", "A letter home", "The last cart", "White paint", "Before breakfast"]
        let pages = (1...3).map { page in [PlainPDF.Line(text: "Contents", x: 40, y: 60, size: 22)] + names.enumerated().flatMap { index, name in
            [PlainPDF.Line(text: "Chapter \(index + 1)  \(name)", x: 40, y: 110 + CGFloat(index) * 28, size: 12),
             PlainPDF.Line(text: "\(index * 13 + page)", x: 360, y: 110 + CGFloat(index) * 28, size: 12)] } }
        return PlainPDF.data(pages, info: info)
    }
    /// The letters of a page whose line has no place now, of those that have a letter at all.
    private static func lost(_ page: PDFPage) -> (Int, Int) {
        let text = (page.string ?? "") as NSString; var lost = 0, all = 0
        for index in 0..<min(text.length, 400) where !text.substring(with: NSRange(location: index, length: 1)).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            all += 1
            guard let selection = page.selection(for: NSRange(location: index, length: 1)) else { lost += 1; continue }
            selection.extendForLineBoundaries()
            let place = selection.bounds(for: page)
            if place.isNull || place.isInfinite || !place.minX.isFinite || place.isEmpty { lost += 1 }
        }
        return (lost, all)
    }
    private func watch(_ name: String, _ document: PDFDocument, seconds: Double = 4, _ during: (Double) -> Void = { _ in }) async throws {
        let copy = try XCTUnwrap(PDFDocument(data: XCTUnwrap(document.documentURL.flatMap { try? Data(contentsOf: $0) } ?? document.dataRepresentation())))
        let start = Date(); var changed: [Int: Int] = [:], sounds: [Int: Int] = [:]
        while Date().timeIntervalSince(start) < seconds {
            let now = Int(Date().timeIntervalSince(start) * 1000)
            during(Double(now) / 1000)
            for index in 0..<2 {
                guard let page = document.page(at: index), let first = copy.page(at: index) else { continue }
                if changed[index] == nil, page.string != first.string { changed[index] = now }
                let length = page.numberOfCharacters
                if sounds[index] == nil, length > 100, let letter = page.selection(for: NSRange(location: 60, length: 1)) {
                    letter.extendForLineBoundaries()
                    if !letter.bounds(for: page).minX.isFinite { sounds[index] = now }
                }
            }
            try await Task.sleep(for: .milliseconds(60))
        }
        for index in 0..<2 {
            guard let page = document.page(at: index) else { continue }
            let (lost, all) = Self.lost(page)
            print("LINES \(name), page \(index + 1): \(lost) of \(all) letters without a line; order changed at \(changed[index].map { "\($0) ms" } ?? "never"), line lost at \(sounds[index].map { "\($0) ms" } ?? "never")")
        }
    }
    private func plain(_ document: PDFDocument, _ configure: (PDFView) -> Void = { _ in }) throws -> PDFView {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene); window.frame = CGRect(x: 0, y: 0, width: 390, height: 720)
        let root = UIViewController(); window.rootViewController = root
        let view = PDFView(frame: window.bounds); view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        configure(view); root.view.addSubview(view); view.autoScales = true
        window.makeKeyAndVisible(); self.window = window
        view.document = document
        return view
    }

    func testProbePrevent() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Contents.pdf"); try Self.contents().write(to: url)
        func document() throws -> PDFDocument { try XCTUnwrap(PDFDocument(url: url)) }

        // As Leaf shows it, twice: the first time the analysis may have to load first.
        for turn in 1...2 {
            let rig = try await open(data: Self.contents())
            try await watch("Leaf, time \(turn)", try XCTUnwrap(rig.view.document), seconds: 6)
        }
        let roomy = try await open(data: Self.contents())
        roomy.model.spokenTopClearance = 100; roomy.model.spokenBottomClearance = 240
        try await watch("Leaf, room 100 and 240", try XCTUnwrap(roomy.view.document), seconds: 6)

        var made = try document(), view = try plain(made)
        try await watch("plain PDFView", made)
        let before = try XCTUnwrap(document().page(at: 0)?.string), after = try XCTUnwrap(made.page(at: 0)?.string)
        print("ORDER before <<\(before.prefix(260).replacingOccurrences(of: "\n", with: "|"))>>")
        print("ORDER after <<\(after.prefix(260).replacingOccurrences(of: "\n", with: "|"))>> length \(before.utf16.count)/\(after.utf16.count)")
        for (what, set) in [
            ("markup mode", { $0.isInMarkupMode = true }), ("data detectors on", { $0.setValue(true, forKey: "enableDataDetectors") }),
            ("data detectors off", { $0.setValue(false, forKey: "enableDataDetectors") }),
            ("as a book", { $0.displayMode = .twoUpContinuous; $0.displaysAsBook = true }), ("single page", { $0.displayMode = .singlePage }),
            ("page view controller", { $0.displayMode = .singlePage; $0.usePageViewController(true) }),
            ("no page breaks, crop box", { $0.displaysPageBreaks = false; $0.displayBox = .cropBox }), ("media box", { $0.displayBox = .mediaBox }),
            ("no touches", { $0.isUserInteractionEnabled = false }), ("low quality", { $0.interpolationQuality = .none }),
            ("find interaction", { $0.isFindInteractionEnabled = true }), ("no accessibility", { $0.accessibilityElementsHidden = true }),
        ] as [(String, (PDFView) -> Void)] {
            made = try document(); view = try plain(made, set)
            try await watch(what, made); withExtendedLifetime(view) {}
        }
        made = try XCTUnwrap(PDFDocument(data: Self.contents())); view = try plain(made)
        try await watch("from data", made)
        made = try document()
        for index in 0..<3 { let page = made.page(at: index); _ = page?.string; _ = page?.selection(for: NSRange(location: 0, length: page?.numberOfCharacters ?? 0))?.bounds(for: page!) }
        view = try plain(made)
        try await watch("read before it shows", made)
        made = try document(); view = try plain(made)
        try await watch("markup mode 0.1 s later", made) { if $0 > 0.1 { view.isInMarkupMode = true } }
        // The analysis leaves the PDFs of Calendar alone: the same page with that name on it tells whether it is the analysis.
        made = try XCTUnwrap(PDFDocument(data: Self.contents(info: "/Creator (Calendar) /Producer (iOS Version 27.3)"))); view = try plain(made)
        try await watch("made by Calendar", made)
        made = try XCTUnwrap(PDFDocument(data: Self.contents(info: "/Creator (Pages) /Producer (iOS Version 27.3)"))); view = try plain(made)
        try await watch("made by Pages", made)
        // What has lost its lines: can it have them back?
        made = try document(); view = try plain(made); try await watch("then the page is put away", made)
        view.document = nil; try await Task.sleep(for: .milliseconds(300))
        print("LINES put away: \(Self.lost(try XCTUnwrap(made.page(at: 0))))")
        if let page = made.page(at: 0) {
            page.setBounds(page.bounds(for: .cropBox), for: .cropBox); print("LINES bounds set again: \(Self.lost(page))")
            page.rotation = 90; page.rotation = 0; print("LINES turned and back: \(Self.lost(page))")
            let fresh = try document(); print("LINES opened again: \(Self.lost(try XCTUnwrap(fresh.page(at: 0))))")
        }
    }

    /// A page that is only a picture of text: what PDFKit reads there, when, and whether it reads the same a second time.
    func testProbeScan() async throws {
        let lines = PlainPDF.prose(page: 1, lines: 12, width: 34)
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 840, height: 1190)).image { context in
            UIColor.white.setFill(); context.fill(CGRect(x: 0, y: 0, width: 840, height: 1190))
            for (index, line) in lines.enumerated() { (line as NSString).draw(at: CGPoint(x: 80, y: 100 + CGFloat(index) * 60), withAttributes: [.font: UIFont.systemFont(ofSize: 34)]) }
        }
        let data = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 420, height: 595)).pdfData { context in
            for _ in 0..<2 { context.beginPage(); picture.draw(in: CGRect(x: 0, y: 0, width: 420, height: 595)) }
        }
        var texts: [String] = []
        for turn in 1...2 {
            let rig = try await open(data: data), page = try XCTUnwrap(rig.view.document?.page(at: 0)), start = Date()
            print("SCAN \(turn): \(page.numberOfCharacters) letters at first")
            while page.numberOfCharacters == 0, Date().timeIntervalSince(start) < 12 { try await Task.sleep(for: .milliseconds(100)) }
            print("SCAN \(turn): \(page.numberOfCharacters) letters after \(Int(Date().timeIntervalSince(start) * 1000)) ms, without a line \(Self.lost(page)), <<\((page.string ?? "").prefix(160).replacingOccurrences(of: "\n", with: "|"))>>")
            texts.append(page.string ?? "")
        }
        print("SCAN the same both times: \(texts[0] == texts[1])")
    }

    /// On a page that has lost its lines: what each way of asking PDFKit answers, beside a copy never shown.
    func testProbeOrder() async throws {
        let table = (1...2).map { page in (0..<14).flatMap { row in
            [PlainPDF.Line(text: ["Lantern", "Rope", "Anchor", "Net", "Oar", "Sail", "Lamp oil", "Salt", "Bread", "Paint", "Nails", "Canvas", "Tar", "Twine"][row], x: 40, y: 80 + CGFloat(row) * 30, size: 12),
             PlainPDF.Line(text: "\(row * 3 + page) pieces", x: 180, y: 80 + CGFloat(row) * 30, size: 12),
             PlainPDF.Line(text: "\(row * 7 + 2) pounds", x: 310, y: 80 + CGFloat(row) * 30, size: 12)] } }
        for (name, data, word) in [("contents", Self.contents(), "Blue doors"), ("table", PlainPDF.data(table), "Canvas")] {
            let rig = try await open(data: data)
            try await Task.sleep(for: .seconds(4))
            let document = try XCTUnwrap(rig.view.document), page = try XCTUnwrap(document.page(at: 0))
            let unseen = try XCTUnwrap(PDFDocument(url: XCTUnwrap(document.documentURL))), copy = try XCTUnwrap(unseen.page(at: 0))
            let text = (page.string ?? "") as NSString, first = (copy.string ?? "") as NSString
            print("WAYS \(name): lost \(Self.lost(page)), text the same \(text == first), length \(text.length)")
            func show(_ rect: CGRect) -> String { rect.minX.isFinite ? "\(Int(rect.minX)),\(Int(rect.minY)) \(Int(rect.width))x\(Int(rect.height))" : "no place" }
            func clean(_ string: String?) -> String { (string ?? "nil").replacingOccurrences(of: "\n", with: "|") }
            func tell(_ what: String, _ selection: PDFSelection?, _ on: PDFPage) {
                guard let selection else { print("WAYS \(name), \(what): none"); return }
                let own = (on.string ?? "") as NSString
                let ranges = (0..<selection.numberOfTextRanges(on: on)).map { selection.range(at: $0, on: on) }
                let means = ranges.map { NSMaxRange($0) <= own.length ? clean(own.substring(with: $0)) : "out of range" }
                print("WAYS \(name), \(what): text <<\(clean(selection.string).prefix(90))>> ranges \(ranges.map { "\($0.location)+\($0.length)" }.prefix(6)) which are <<\(means.prefix(6).joined(separator: "><").prefix(120))>> place \(show(selection.bounds(for: on))) by line \(selection.selectionsByLine().prefix(4).map { "'" + clean($0.string).prefix(34) + "' " + show($0.bounds(for: on)) })")
            }
            var letter = 0, number = 0, all = 0, own = 0
            for index in 0..<text.length where !text.substring(with: NSRange(location: index, length: 1)).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                all += 1
                let here = page.selection(for: NSRange(location: index, length: 1)), there = copy.selection(for: NSRange(location: index, length: 1))
                if here?.string == there?.string { letter += 1 }
                if let here, here.numberOfTextRanges(on: page) > 0, here.range(at: 0, on: page).location == index { number += 1 }
                let a = page.characterBounds(at: index), b = copy.characterBounds(at: index)
                if abs(a.midX - b.midX) < 1, abs(a.midY - b.midY) < 1 { own += 1 }
            }
            print("WAYS \(name): of \(all) letters, same letter \(letter), same number \(number), same characterBounds \(own)")
            let range = first.range(of: word), line = first.lineRange(for: range)
            for (whose, on) in [("copy", copy), ("shown", page)] { tell("\(whose) word by number", on.selection(for: range), on); tell("\(whose) line by number", on.selection(for: line), on) }
            let place = try XCTUnwrap(copy.selection(for: range)).bounds(for: copy), row = try XCTUnwrap(copy.selection(for: line)).bounds(for: copy)
            let middle = CGPoint(x: place.midX, y: place.midY)
            for (whose, on) in [("copy", copy), ("shown", page)] {
                tell("\(whose) word by rectangle", on.selection(for: place), on); tell("\(whose) line by rectangle", on.selection(for: row), on)
                tell("\(whose) word at point", on.selectionForWord(at: middle), on); tell("\(whose) line at point", on.selectionForLine(at: middle), on)
                tell("\(whose) dragged along the row", on.selection(from: CGPoint(x: row.minX + 1, y: row.midY), to: CGPoint(x: row.maxX - 1, y: row.midY)), on)
                tell("\(whose) dragged over three rows", on.selection(from: CGPoint(x: row.minX + 1, y: row.midY), to: CGPoint(x: place.maxX, y: row.midY - 58)), on)
                print("WAYS \(name), \(whose) index at point \(on.characterIndex(at: middle)), by number \(range.location)")
            }
            for (whose, doc, on) in [("copy", unseen, copy), ("shown", document, page)] { tell("\(whose) found", doc.findString(word, withOptions: [.caseInsensitive]).first, on) }
            // What Leaf makes of a selection there, and where its position lands.
            rig.view.setCurrentSelection(page.selectionForWord(at: middle), animate: false)
            let context = rig.model.selectedReadingContext(), saved = rig.model.selectedAnnotationSelection()
            print("WAYS \(name), Leaf: text <<\(clean(context?.text))>> at \(context?.locator ?? "nil"), before <<\(clean(context?.precedingText).suffix(40))>> after <<\(clean(context?.followingText).prefix(40))>>; highlight <<\(clean(saved?.text))>> \(saved?.pdfRanges.map { "\($0.location)+\($0.length)" } ?? []), right is \(range.location)+\(range.length); listen from \(rig.model.listeningSelectionPosition() ?? "nil"); top of the screen \(rig.model.visiblePDFListeningPosition())")
            print("WAYS \(name), room: whole text \(show(page.selection(for: NSRange(location: 0, length: text.length))?.bounds(for: page) ?? .null)), copy \(show(copy.selection(for: NSRange(location: 0, length: text.length))?.bounds(for: copy) ?? .null))")
            rig.view.clearSelection()
            // A highlight with the numbers of the first order, as one saved before the change.
            try rig.library.saveAnnotation(BookAnnotation(text: first.substring(with: line), locator: PDFLocator.page(0), chapter: "Page 1", fraction: 0, pdfRanges: [PDFAnnotationRange(page: 0, location: line.location, length: line.length - 1)]), bookID: rig.book.id)
            rig.model.synchronizeAnnotations()
            try await Task.sleep(for: .seconds(1))
            print("WAYS \(name), highlight of the first order: drawn at \(page.annotations.map { show($0.bounds) }), its line is at \(show(row))")
            let picture = XCTAttachment(image: UIGraphicsImageRenderer(bounds: rig.view.bounds).image { _ in rig.view.drawHierarchy(in: rig.view.bounds, afterScreenUpdates: true) })
            picture.name = "Highlight of the first order, \(name)"; picture.lifetime = .keepAlways; add(picture)
        }
    }

    private static func scan(_ seed: Int) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 840, height: 1190)).image { context in
            UIColor.white.setFill(); context.fill(CGRect(x: 0, y: 0, width: 840, height: 1190))
            for (index, line) in PlainPDF.prose(page: seed, lines: 12, width: 34).enumerated() {
                (line as NSString).draw(at: CGPoint(x: 80, y: 100 + CGFloat(index) * 60), withAttributes: [.font: UIFont.systemFont(ofSize: 34)]) }
        }
    }
    /// Page 1 and 3 are scans, page 2 and 4 contents pages.
    private static func mixed() -> Data {
        UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 420, height: 595)).pdfData { context in
            for page in 1...4 {
                context.beginPage()
                if page % 2 == 1 { scan(page).draw(in: CGRect(x: 0, y: 0, width: 420, height: 595)); continue }
                ("Contents" as NSString).draw(at: CGPoint(x: 40, y: 40), withAttributes: [.font: UIFont.systemFont(ofSize: 22)])
                for index in 0..<16 {
                    ("Chapter \(index + 1)  The long sand" as NSString).draw(at: CGPoint(x: 40, y: 98 + CGFloat(index) * 28), withAttributes: [.font: UIFont.systemFont(ofSize: 12)])
                    ("\(index * 13 + page)" as NSString).draw(at: CGPoint(x: 360, y: 98 + CGFloat(index) * 28), withAttributes: [.font: UIFont.systemFont(ofSize: 12)])
                }
            }
        }
    }
    private static func unhook(_ view: PDFView) { NotificationCenter.default.removeObserver(view, name: .PDFViewVisiblePagesChanged, object: view) }

    /// The view asks for the analysis through its own notice. Without that, what is kept and what is lost?
    func testProbeUnhook() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func file(_ name: String, _ data: Data) throws -> URL { let url = folder.appendingPathComponent(name + ".pdf"); try data.write(to: url); return url }
        func state(_ document: PDFDocument) -> String { (0..<min(4, document.pageCount)).map { index in document.page(at: index).map { "p\(index + 1) \($0.numberOfCharacters) letters, lost \(Self.lost($0))" } ?? "" }.joined(separator: "; ") }

        // The order of the letters, on the pages of the earlier notes.
        let names = ["The long sand", "The old pier", "Two boats on their sides", "A dog after the gulls", "The first of the fishermen", "His lamp still lit", "A sign of rain", "The harbor wall"]
        let earlier = (1...4).map { page in [PlainPDF.Line(text: "Contents", y: 60, size: 22)] + (0..<16).flatMap { index in
            [PlainPDF.Line(text: "Chapter \(index + 1)  \(names[(index * 3 + page) % names.count])", y: 110 + CGFloat(index) * 28, size: 12),
             PlainPDF.Line(text: "\(index * 13 + page)", x: 360, y: 110 + CGFloat(index) * 28, size: 12)] } }
        let alike = (1...3).map { page in (1...14).map { "Page \(page), line \($0), by the sea." } }
        for (name, data) in [("earlier contents", PlainPDF.data(earlier)), ("lines alike", PlainPDF.data(alike, fontSize: 20, top: 44, spacing: 40))] {
            let url = try file(name, data), document = try XCTUnwrap(PDFDocument(url: url)), unseen = try XCTUnwrap(PDFDocument(url: url))
            let first = document.page(at: 0)?.string ?? "", view = try plain(document)
            try await Task.sleep(for: .seconds(3))
            let page = try XCTUnwrap(document.page(at: 0)), copy = try XCTUnwrap(unseen.page(at: 0)), now = page.string ?? ""
            print("ORDER \(name): lost \(Self.lost(page)); text as before \(now == first), as a copy's \(now == copy.string), later copy's as before \(copy.string == first)")
            if now != first { print("ORDER \(name) before <<\(first.prefix(220).replacingOccurrences(of: "\n", with: "|"))>> after <<\(now.prefix(220).replacingOccurrences(of: "\n", with: "|"))>>") }
            var wrong = 0, moved = 0, sample = ""
            for index in 0..<(now as NSString).length {
                let range = NSRange(location: index, length: 1), here = page.selection(for: range)?.string, there = copy.selection(for: range)?.string
                if here != there { wrong += 1; if sample.isEmpty { sample = "\(index): '\(here ?? "nil")' for '\(there ?? "nil")'" } }
                if abs(page.characterBounds(at: index).midX - copy.characterBounds(at: index).midX) > 1 { moved += 1 }
            }
            let some = NSRange(location: 160, length: 24)
            print("ORDER \(name): letters that differ from a copy's \(wrong) \(sample), characterBounds that differ \(moved); 160+24 is '\(page.selection(for: some)?.string ?? "nil")' shown, '\(copy.selection(for: some)?.string ?? "nil")' in a copy, '\((now as NSString).substring(with: some))' in the text")
            withExtendedLifetime(view) {}
        }

        // Without the notice.
        for (name, data) in [("contents", Self.contents()), ("mixed", Self.mixed())] {
            for off in [false, true] {
                let document = try XCTUnwrap(PDFDocument(url: file(name + (off ? "1" : "0"), data))), view = try plain(document) { if off { Self.unhook($0) } }
                try await Task.sleep(for: .seconds(3))
                print("UNHOOK \(name), \(off ? "without" : "with") the notice, page 1 shown: \(state(document))")
                if let last = document.page(at: 2) { view.go(to: last) }
                try await Task.sleep(for: .seconds(3))
                print("UNHOOK \(name), \(off ? "without" : "with") the notice, page 3 shown: \(state(document))")
                if off, let page = document.page(at: name == "contents" ? 0 : 1) {
                    let at = CGPoint(x: 110, y: 595 - 110 + 4)
                    print("UNHOOK \(name): word at a point '\(page.selectionForWord(at: at)?.string ?? "nil")', line '\(page.selectionForLine(at: at)?.string ?? "nil")'")
                }
            }
        }
        // A scan read on its own, by a view that is not on the screen and shows that page alone.
        for way in ["same document", "page copied"] {
            let document = try XCTUnwrap(PDFDocument(url: file("helped " + way, Self.mixed()))), view = try plain(document) { Self.unhook($0) }
            try await Task.sleep(for: .seconds(1))
            let offset = view.currentDestination?.point, helper = PDFView(frame: CGRect(x: 0, y: 0, width: 200, height: 280))
            helper.displayMode = .singlePage; helper.autoScales = true
            if way == "same document" { helper.document = document; if let page = document.page(at: 0) { helper.go(to: page) } }
            else if let copy = document.page(at: 0)?.copy() as? PDFPage { let alone = PDFDocument(); alone.insert(copy, at: 0); helper.document = alone }
            helper.layoutIfNeeded()
            let start = Date(); while (document.page(at: 0)?.numberOfCharacters ?? 0) == 0, Date().timeIntervalSince(start) < 4 { try await Task.sleep(for: .milliseconds(50)) }
            print("HELPER \(way): after \(Int(Date().timeIntervalSince(start) * 1000)) ms \(state(document)); the helper's own \(helper.document?.page(at: 0)?.numberOfCharacters ?? -1); view at \(String(describing: offset)) then \(String(describing: view.currentDestination?.point)), visible \(view.visiblePages.map { document.index(for: $0) })")
            helper.document = nil
            try await Task.sleep(for: .milliseconds(500))
            print("HELPER \(way), put away: \(state(document)); visible \(view.visiblePages.map { document.index(for: $0) })")
            let picture = XCTAttachment(image: UIGraphicsImageRenderer(bounds: view.bounds).image { _ in view.drawHierarchy(in: view.bounds, afterScreenUpdates: true) })
            picture.name = "After the helper, \(way)"; picture.lifetime = .keepAlways; add(picture)
        }
    }
}
