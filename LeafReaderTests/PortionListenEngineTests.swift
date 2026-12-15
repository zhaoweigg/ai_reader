import PDFKit
import XCTest
import SwiftUI
import WebKit
@testable import LeafReader

/// Today's portion with Listen (TP-9): a portion set while listening, the pause after a whole
/// sentence, carrying on, Next past the stop, a stop from another device, "Pause there", and a
/// date plan's reached place from speech. Real books in the real reader engine; the speaker is a
/// recording fake, so each finished stretch of speech is reported by the test.
@MainActor
final class PortionListenEngineTests: XCTestCase {
    private var window: UIWindow?
    private var model: ReaderModel?
    private var store: LibraryStore?
    private var portions: ReadingPortionStore?
    private var suite: UserDefaults!
    private let preferences = ReaderPreferences(fontSize: 19, lineHeight: 1.65, font: "Georgia", theme: .day, scrolling: false)

    override func setUp() async throws {
        let name = "portion-listen-\(UUID().uuidString)"
        suite = UserDefaults(suiteName: name)
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        // Pause choices are kept in the reader's own defaults: forget the ones these tests made.
        addTeardownBlock { @MainActor in
            let defaults = ReaderModel.portionDefaults
            for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(PortionListenChoice.prefix) { defaults.removeObject(forKey: key) }
        }
    }

    // MARK: Opening books

    private func prepare(_ name: String, fixtures: Bool = false) throws -> (Book, URL) {
        let source = fixtures
            ? Bundle(for: type(of: self)).url(forResource: name, withExtension: nil, subdirectory: "Fixtures")
            : Bundle.main.url(forResource: name, withExtension: nil, subdirectory: "Samples")
        return try prepare(file: try XCTUnwrap(source, "Missing book: \(name)"))
    }
    private func prepare(file: URL) throws -> (Book, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let disk = try LibraryDisk(root: directory)
        let book = try disk.prepareImport(file, existing: [])
        try disk.save([book])
        let library = LibraryStore(root: directory, seedSamples: false)
        let portions = ReadingPortionStore(directory: ReadingPortionStore.directory(in: directory))
        library.portions = portions
        store = library; self.portions = portions
        addTeardownBlock { @MainActor [weak self] in
            self?.close(); self?.store = nil; self?.portions = nil
            try? FileManager.default.removeItem(at: directory)
        }
        return (book, disk.fileURL(book))
    }
    private func close() {
        model?.webView?.stopLoading(); window?.isHidden = true; window = nil; model = nil
    }
    private func show(_ book: Book, url: URL, locator: String? = nil, scrolling: Bool = false, timeout: TimeInterval = 60) async throws -> ReaderModel {
        close()
        let model = ReaderModel(bookID: book.id, library: try XCTUnwrap(store), initialLocator: locator)
        self.model = model
        var preferences = self.preferences; preferences.scrolling = scrolling
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 720)
        window.rootViewController = UIHostingController(rootView: WebBookSurface(model: model, url: url, preferences: preferences))
        window.makeKeyAndVisible()
        self.window = window
        try await waitUntil("book opens", timeout: timeout) { model.isReady || model.error != nil }
        XCTAssertNil(model.error)
        try await waitUntil("first place") { !model.locator.isEmpty }
        try await Task.sleep(for: .milliseconds(400))
        return model
    }
    private func waitUntil(_ what: String, timeout: TimeInterval = 20, file: StaticString = #filePath, line: UInt = #line,
                           _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(condition(), "Timed out waiting for: \(what). Reader error: \(model?.error ?? "none")", file: file, line: line)
    }

    /// Listen for the open book, wired as the reader screen wires it.
    private struct Listening {
        let session: ReadAloudSession
        let speaker: RecordingSpeaker
        let nowPlaying: RecordingNowPlaying
        let keeper: ReaderPortion
        let listen: ReaderPortionListen
    }
    private func listening(_ book: Book, _ model: ReaderModel, follows: Bool) -> Listening {
        let speaker = RecordingSpeaker(), nowPlaying = RecordingNowPlaying()
        let session = ReadAloudSession(defaults: suite, speaker: speaker, nowPlaying: nowPlaying)
        session.followsText = follows
        session.source = { [weak model] locator, stop in try await model?.readAloudPassage(at: locator, stop: stop) }
        session.highlight = { [weak model] passage, range, follow in model?.highlightReadAloud(passage, range: range, follow: follow) }
        session.reveal = { [weak model] locator in await model?.revealReadAloud(at: locator) }
        let keeper = ReaderPortion(store: portions, fingerprint: book.fingerprint)
        keeper.announce = { _ in }
        keeper.open(model)
        let listen = ReaderPortionListen()
        listen.attach(audio: session, keeper: keeper, model: model)
        session.onSpoken = { [weak listen] in listen?.noteSpoken($0) }
        addTeardownBlock { @MainActor in session.stop() }
        return Listening(session: session, speaker: speaker, nowPlaying: nowPlaying, keeper: keeper, listen: listen)
    }
    private func today(_ book: Book) -> TodaysPortion? { portions?.today(book.fingerprint) }

    /// Reports each stretch of speech as finished until Listen pauses at the stop, or `limit` passages go by.
    private func speakUntilPaused(_ l: Listening, limit: Int = 12) async throws {
        for _ in 0..<limit {
            if l.session.pausedAtStop { return }
            let before = (l.session.passage?.locator, l.speaker.spoken.count)
            l.speaker.finished?()
            try await waitUntil("speech moves on") {
                l.session.pausedAtStop || (l.session.state == .playing && (l.session.passage?.locator != before.0 || l.speaker.spoken.count != before.1))
                    || l.session.state == .finished
            }
            if l.session.state == .finished { return }
        }
    }
    /// Speech moves past the chapter heading to a passage of several sentences.
    private func speakPastShortPassages(_ l: Listening) async throws {
        for _ in 0..<6 {
            guard let passage = l.session.passage, ReadAloudSentenceSplitter.split(passage.text).count < 3 else { return }
            l.speaker.finished?()
            try await waitUntil("the next passage") { l.session.state == .playing && l.session.passage?.locator != passage.locator }
        }
    }
    /// Speech goes on, passage by passage, until today's stop is heard.
    private func speakUntilHeard(_ book: Book, _ l: Listening, limit: Int = 6) async throws {
        for _ in 0..<limit where today(book)?.passedAt == nil {
            XCTAssertFalse(l.session.pausedAtStop)
            let count = l.speaker.spoken.count
            l.speaker.finished?()
            try await waitUntil("speech moves on") { l.speaker.spoken.count > count || l.session.pausedAtStop || l.session.state == .finished }
        }
    }
    /// The text a preview counts, from its start up to its stop.
    private func portionText(_ model: ReaderModel, _ preview: PortionPreview) async throws -> String {
        let offset = try XCTUnwrap(model.lastPortionPlacement?.offset)
        return try await model.portionText(from: preview.from, limit: offset).text
    }
    private static func squeezed(_ text: String) -> String { text.filter { !$0.isWhitespace } }

    // MARK: Set while listening, the pause, carrying on

    func testASpokenPortionStartsAtTheSentenceBeingSpokenAndPausesOnceAfterAWholeSentenceInBothFlows() async throws {
        let (book, url) = try prepare("The Art of Noticing.epub")
        for scrolling in [false, true] {
            try portions?.endPlan(book.fingerprint)
            let model = try await show(book, url: url, scrolling: scrolling)
            // Follow off in Pages, on in Scroll.
            let l = listening(book, model, follows: scrolling)
            XCTAssertEqual(model.portionStarts, [.screen], "Not listening: the screen")
            l.session.start(at: model.locator)
            try await waitUntil("Listen plays") { l.session.state == .playing }
            try await speakPastShortPassages(l)
            let passage = try XCTUnwrap(l.session.passage)
            let sentences = ReadAloudSentenceSplitter.split(passage.text)
            guard sentences.count > 2 else { return XCTFail("A passage with sentences to choose from: \(passage.text.prefix(60))") }
            // A word in the middle of the second sentence is being spoken.
            let second = sentences[1]
            let word = second.range.location + second.range.length / 2
            l.speaker.progressed?(NSRange(location: word, length: 3))
            XCTAssertEqual(model.portionStarts, [.spoken], "While Listen plays, the sentence being spoken")
            let spokenBefore = l.speaker.spoken
            let recordBefore = portions?.record(book.fingerprint)

            let preview = try await model.previewPortion(.minutes(1), from: .spoken)
            XCTAssertEqual(preview.startKind, .spoken)
            XCTAssertNil(preview.longer)
            XCTAssertNotEqual(preview.endsAt, Placement.Kind.word.endsAt, "Listen pauses only after a whole sentence")
            XCTAssertEqual(l.speaker.spoken, spokenBefore, "A preview never touches narration")
            XCTAssertEqual(l.session.state, .playing)
            XCTAssertEqual(portions?.record(book.fingerprint), recordBefore, "A preview stores nothing")
            // From: the first character of the sentence being spoken, not of the passage or the word.
            let from = try await model.portionText(from: preview.from, limit: 40).text
            XCTAssertTrue(Self.squeezed(from).hasPrefix(Self.squeezed(String(second.text.prefix(30)))), "From \(from) is the sentence \(second.text)")
            // To: within a minute at Leaf's speaking pace (16 a second at 1×), at a sentence end.
            let counted = try await portionText(model, preview)
            XCTAssertLessThanOrEqual(counted.utf16.count, 16 * 60 + 1)
            XCTAssertTrue(counted.trimmingCharacters(in: .whitespacesAndNewlines).last.map { ".!?”\"’…".contains($0) } == true,
                          "The stop follows a sentence end: …\(counted.suffix(30))")
            XCTAssertEqual(preview.aboutMinutes, 1)

            try model.markPortion(preview, basis: .plan, listenPauses: true)
            let stored = try XCTUnwrap(today(book))
            XCTAssertTrue(stored.spoken)
            XCTAssertTrue(PortionListenChoice.pauses(stored.id), "The pause is kept for this portion on this device")
            try await waitUntil("the pause is armed") { l.session.stopLocator == preview.stop.locator && l.session.observedStopLocator == nil }
            try await waitUntil("the player says so") { l.listen.shownStatus == .willPause }

            try await speakUntilPaused(l)
            XCTAssertTrue(l.session.pausedAtStop, "Listen paused at the stop")
            XCTAssertEqual(l.session.state, .paused)
            XCTAssertEqual(l.nowPlaying.shown.last?.isPlaying, false, "The Lock Screen shows the pause")
            let heard = try XCTUnwrap(l.speaker.spoken.last)
            XCTAssertTrue(Self.squeezed(heard).hasSuffix(String(Self.squeezed(counted).suffix(12))),
                          "The last words spoken are the portion's last sentence: …\(heard.suffix(40)) / …\(counted.suffix(40))")
            XCTAssertNotNil(today(book)?.passedAt, "Hearing the stop passes it")
            try await waitUntil("paused at today's stop") { l.listen.shownStatus == .pausedAtStop }

            // Keep listening: the next unheard words, no rewind, and no second pause.
            let paused = try XCTUnwrap(l.session.passage)
            let stopOffset = try XCTUnwrap(paused.stopOffset)
            let spokenAtPause = l.speaker.spoken.count
            l.listen.keepListening()
            XCTAssertFalse(l.session.pausedAtStop)
            if stopOffset < (paused.text as NSString).length {
                XCTAssertEqual(l.session.state, .playing)
                XCTAssertEqual(l.speaker.spoken.last, (paused.text as NSString).substring(from: stopOffset), "Carries on from the next words")
            } else {
                // The stop ended its passage: the next one, not this one again.
                try await waitUntil("the next passage") { l.session.state == .playing && l.speaker.spoken.count > spokenAtPause }
                XCTAssertNotEqual(l.session.passage?.locator, paused.locator, "Carries on with the next passage, no rewind")
            }
            try await waitUntil("past today's stop") { l.listen.shownStatus == .past }
            for _ in 0..<3 {
                let count = l.speaker.spoken.count
                l.speaker.finished?()
                try await waitUntil("next passage") { l.speaker.spoken.count > count || l.session.state == .finished }
                XCTAssertFalse(l.session.pausedAtStop, "Never pauses twice")
            }
            l.session.stop()
        }
    }

    func testTheLongerEndIsOfferedWhenNoWholeSentenceFitsAndMarksWithItsOwnEstimate() async throws {
        let (book, url) = try prepare("ListeningMarks.epub", fixtures: true)
        let model = try await show(book, url: url, locator: "section:0")
        let l = listening(book, model, follows: false)
        let start = try await longParagraph(model)
        l.session.start(at: start.locator)
        try await waitUntil("Listen plays") { l.session.state == .playing }
        l.speaker.progressed?(NSRange(location: 0, length: 3))
        // At one character a second, half speed, a minute holds 30 characters: not even the long sentence fits.
        let slow = ReadAloudPace(stored: ["latin": 1.0, "cjk": 1.0])
        let preview = try await model.previewSpoken(1, from: try await model.portionSpokenFrom(), pace: slow, speed: 0.5)
        let longer = try XCTUnwrap(preview.longer, "No whole sentence fits in a minute")
        XCTAssertNil(preview.aboutMinutes)
        XCTAssertGreaterThan(longer.aboutMinutes ?? 0, 1, "The longer end has its own, longer estimate")
        XCTAssertEqual(longer.startKind, .spoken)
        XCTAssertThrowsError(try model.markPortion(preview, basis: .plan, listenPauses: true), "Nothing is marked silently")
        XCTAssertNil(today(book))
        try model.markPortion(longer, basis: .plan, listenPauses: true)
        XCTAssertEqual(today(book)?.stop, longer.stop)
        XCTAssertEqual(today(book)?.aboutMinutes, longer.aboutMinutes)
    }

    // MARK: A sentence across two passages, Next past the stop

    /// The start of the fixture's long paragraph, and the place after its last character (one sentence of over 800 characters).
    private func longParagraph(_ model: ReaderModel) async throws -> (locator: String, end: String) {
        let web = try XCTUnwrap(model.webView)
        let value = try await web.callAsyncJavaScript("""
            const view = document.querySelector('foliate-view');
            const doc = view.renderer.getContents().find(c => c.index === 0).doc;
            const p = doc.querySelector('#long');
            const range = doc.createRange();
            range.setStart(p.firstChild, 0); range.collapse(true);
            const start = view.getCFI(0, range);
            range.setStart(p.lastChild, p.lastChild.length); range.collapse(true);
            return [start, view.getCFI(0, range)];
            """, arguments: [:], in: nil, contentWorld: .page) as? [String]
        let places = try XCTUnwrap(value)
        return (places[0], places[1])
    }
    /// Marks a spoken portion from the long paragraph's start to its end.
    private func markLongSentence(_ book: Book, _ model: ReaderModel, pauses: Bool?) async throws -> PortionPreview {
        let places = try await longParagraph(model)
        let from = try await XCTUnwrapAsync(try await model.portionPlace(at: places.locator))
        let stop = try await XCTUnwrapAsync(try await model.portionPlace(at: places.end))
        let preview = PortionPreview(amount: .minutes(1), startKind: .spoken, from: from, stop: stop, toEnd: false,
                                     aboutMinutes: 1, endsAt: Placement.Kind.paragraph.endsAt)
        try model.markPortion(preview, basis: .plan, listenPauses: pauses)
        return preview
    }
    private func XCTUnwrapAsync<T>(_ value: T?, file: StaticString = #filePath, line: UInt = #line) async throws -> T {
        try XCTUnwrap(value, file: file, line: line)
    }

    func testASentenceSplitAcrossTwoPassagesPausesOnlyAfterItsEndWithNoWordRanges() async throws {
        let (book, url) = try prepare("ListeningMarks.epub", fixtures: true)
        let model = try await show(book, url: url, locator: "section:0")
        let l = listening(book, model, follows: true)
        let preview = try await markLongSentence(book, model, pauses: true)
        try await waitUntil("armed") { l.session.stopLocator == preview.stop.locator }
        l.session.start(at: try await longParagraph(model).locator)
        try await waitUntil("Listen plays") { l.session.state == .playing }
        // A voice with no word ranges: only `finished` arrives.
        XCTAssertNil(l.session.passage?.stopOffset, "The first passage holds only the sentence's beginning")
        let first = try XCTUnwrap(l.speaker.spoken.last)
        XCTAssertEqual(first, l.session.passage?.text, "The first passage is spoken whole")
        try await speakUntilPaused(l)
        XCTAssertTrue(l.session.pausedAtStop)
        XCTAssertEqual(l.speaker.spoken.count, 2, "Paused in the second passage, after one stretch each")
        XCTAssertTrue(l.speaker.spoken.last?.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("and ended when the rain stopped.") == true,
                      "Paused only once the sentence ended: …\(l.speaker.spoken.last?.suffix(40) ?? "")")
        XCTAssertNotNil(today(book)?.passedAt)
    }

    func testNextPastTheStopNeitherPausesNorCountsAsHearingIt() async throws {
        let (book, url) = try prepare("ListeningMarks.epub", fixtures: true)
        let model = try await show(book, url: url, locator: "section:0")
        let l = listening(book, model, follows: false)
        let preview = try await markLongSentence(book, model, pauses: true)
        try await waitUntil("armed") { l.session.stopLocator == preview.stop.locator }
        l.session.start(at: try await longParagraph(model).locator)
        try await waitUntil("Listen plays") { l.session.state == .playing }
        // Next skips the passage with the stop, then the one after.
        for _ in 0..<2 {
            let before = l.session.passage?.locator
            l.session.next()
            try await waitUntil("next passage") { l.session.state == .playing && l.session.passage?.locator != before }
        }
        XCTAssertFalse(l.session.pausedAtStop)
        XCTAssertNil(today(book)?.passedAt, "Skipping past the stop is not hearing it")
        l.speaker.finished?()
        try await waitUntil("plays on") { l.session.state == .playing || l.session.state == .finished }
        XCTAssertFalse(l.session.pausedAtStop)
        XCTAssertNil(today(book)?.passedAt)
    }

    // MARK: A stop set while reading or on another device

    func testAStopFromAnotherDeviceNeverPausesAndPauseThereArmsItOnThisDevice() async throws {
        let (book, url) = try prepare("ListeningMarks.epub", fixtures: true)
        let model = try await show(book, url: url, locator: "section:0")
        let l = listening(book, model, follows: false)
        let places = try await longParagraph(model)
        let from = try await XCTUnwrapAsync(try await model.portionPlace(at: places.locator))
        let stop = try await XCTUnwrapAsync(try await model.portionPlace(at: places.end))
        // The record arrives from sync: another device marked it, so nothing was chosen here.
        let plan = PortionPlan(id: UUID(), revision: 1, editedAt: Date(), amount: .minutes(10), startDay: PortionClock.today, start: from)
        var record = PortionRecord(fingerprint: book.fingerprint)
        record.plan = plan
        record.today = TodaysPortion(id: UUID(), planID: plan.id, planRevision: 1, basis: .plan, day: PortionClock.today,
                                     timeZone: PortionClock.timeZone.identifier, madeAt: Date(), amount: .minutes(10), from: from, stop: stop,
                                     toEnd: false, aboutMinutes: 10, spoken: true, passedAt: nil)
        portions?.adopt([book.fingerprint: record])
        try await waitUntil("stop shown") { l.keeper.shownStop == stop }
        try await waitUntil("watched, not armed") { l.session.observedStopLocator == stop.locator }
        XCTAssertNil(l.session.stopLocator, "A stop from another device never pauses unless chosen here")

        l.session.start(at: places.locator)
        try await waitUntil("Listen plays") { l.session.state == .playing }
        try await waitUntil("Pause there is offered") { l.listen.shownStatus == .pauseThere }
        try await speakUntilHeard(book, l)
        XCTAssertFalse(l.session.pausedAtStop, "Narration plays on through it")
        XCTAssertNotNil(today(book)?.passedAt, "Hearing it still passes it")
        try await waitUntil("past today's stop") { l.listen.shownStatus == .past }

        // The same stop, set here while reading: it pauses only once Pause there is chosen.
        l.session.stop()
        let reading = PortionPreview(amount: .minutes(10), startKind: .screen, from: from, stop: stop, toEnd: false,
                                     aboutMinutes: 10, endsAt: Placement.Kind.paragraph.endsAt)
        try model.markPortion(reading, basis: .plan, listenPauses: nil)
        let marked = try XCTUnwrap(today(book))
        XCTAssertFalse(PortionListenChoice.pauses(marked.id))
        let again = listening(book, model, follows: false)
        try await waitUntil("a stop set while reading is watched") { again.session.observedStopLocator == stop.locator }
        XCTAssertNil(again.session.stopLocator)
        again.session.start(at: places.locator)
        try await waitUntil("Listen plays") { again.session.state == .playing }
        try await waitUntil("Pause there is offered") { again.listen.shownStatus == .pauseThere }
        again.listen.pauseThere()
        XCTAssertEqual(again.session.stopLocator, stop.locator)
        XCTAssertTrue(PortionListenChoice.pauses(marked.id))
        try await waitUntil("the player says so") { again.listen.shownStatus == .willPause }
        try await speakUntilPaused(again)
        XCTAssertTrue(again.session.pausedAtStop, "Pause there pauses at the stop")
        XCTAssertTrue(again.speaker.spoken.last?.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("and ended when the rain stopped.") == true)
    }

    func testADatePlanKeepsTheReachedPlaceFromSpeech() async throws {
        let (book, url) = try prepare("The Art of Noticing.epub")
        let model = try await show(book, url: url)
        let l = listening(book, model, follows: false)
        l.listen.reachedInterval = 0
        let start = try await XCTUnwrapAsync(try await model.portionStart())
        let plan = PortionPlan(id: UUID(), revision: 1, editedAt: Date(), amount: .finishBy(PortionClock.today.adding(days: 3)),
                               startDay: PortionClock.today, start: start)
        var record = PortionRecord(fingerprint: book.fingerprint); record.plan = plan
        portions?.adopt([book.fingerprint: record])
        l.session.start(at: model.locator)
        try await waitUntil("Listen plays") { l.session.state == .playing }
        try await speakPastShortPassages(l)
        let passage = try XCTUnwrap(l.session.passage)
        let at = (passage.text as NSString).length * 2 / 3
        l.speaker.progressed?(NSRange(location: at, length: 3))
        try await waitUntil("reached follows speech") { self.portions?.record(book.fingerprint)?.reached != nil }
        let reached = try XCTUnwrap(portions?.record(book.fingerprint)?.reached)
        XCTAssertGreaterThan(reached.progress, start.progress, "Reached moves with the spoken words")
        // Next is not listening: reached stays where speech was.
        l.session.next()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(portions?.record(book.fingerprint)?.reached, reached)
    }

    // MARK: The long Chinese TXT

    func testAStopPastFourHundredThousandCharactersInTheLongChineseTXTPausesAfterItsSentence() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let input = directory.appendingPathComponent("Long Chinese TXT.txt")
        let line = "风吹过稻田。" + String(repeating: "山", count: 113) + "\n"
        try String(repeating: line, count: 10_000).write(to: input, atomically: true, encoding: .utf8)
        let (book, url) = try prepare(file: input)
        let model = try await show(book, url: url, timeout: 120)
        let l = listening(book, model, follows: false)
        let web = try XCTUnwrap(model.webView)
        // The start of the line at 450,000 characters.
        let locator = try await web.evaluateJavaScript("""
            (() => {
                const view = document.querySelector('foliate-view');
                const doc = view.renderer.getContents()[0].doc;
                const nodes = [...doc.querySelector('p').childNodes].filter(node => node.nodeType === Node.TEXT_NODE);
                const range = doc.createRange();
                range.setStart(nodes[450000 / 120], 0); range.collapse(true);
                return view.getCFI(0, range);
            })()
            """) as? String
        l.session.start(at: try XCTUnwrap(locator))
        try await waitUntil("Listen plays", timeout: 30) { l.session.state == .playing }
        XCTAssertGreaterThan(l.session.passage?.chapterOffset ?? 0, 400_000)
        // A voice with no word ranges reports the first sentence's start.
        l.speaker.progressed?(NSRange(location: 0, length: 1))
        let preview = try await model.previewPortion(.minutes(1), from: .spoken)
        XCTAssertGreaterThan(preview.from.progress, 0.37)
        // A minute at 4.5 characters a second: 270 characters, so the third line's first sentence.
        let counted = try await portionText(model, preview)
        XCTAssertTrue(counted.hasSuffix("风吹过稻田。"), "…\(counted.suffix(10))")
        XCTAssertEqual(counted.utf16.count, 246)
        try model.markPortion(preview, basis: .plan, listenPauses: true)
        try await waitUntil("armed") { l.session.stopLocator == preview.stop.locator }
        try await waitUntil("the passage holds the stop") { l.session.passage?.stopOffset != nil }
        try await speakUntilPaused(l)
        XCTAssertTrue(l.session.pausedAtStop)
        XCTAssertTrue(l.speaker.spoken.last?.hasSuffix("风吹过稻田。") == true)
        l.listen.keepListening()
        XCTAssertTrue(l.speaker.spoken.last?.hasPrefix("山") == true, "Carries on with the next characters")
    }

    // MARK: A text PDF

    /// A PDF of `pages` pages, each with two sentences of real text, opened as the reader opens one.
    private func openTextPDF(pages: Int) async throws -> (Book, ReaderModel) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("Listening pages.pdf")
        let bounds = CGRect(x: 0, y: 0, width: 300, height: 450)
        try UIGraphicsPDFRenderer(bounds: bounds).writePDF(to: file) { context in
            for page in 1...pages {
                context.beginPage()
                let text = "Page \(page) begins by the harbor. A gull turns above the water and the boats move on page \(page)." as NSString
                text.draw(in: CGRect(x: 30, y: 60, width: 240, height: 300), withAttributes: [.font: UIFont.systemFont(ofSize: 14)])
            }
        }
        let (book, url) = try prepare(file: file)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let model = ReaderModel(bookID: book.id, library: try XCTUnwrap(store), initialLocator: nil)
        self.model = model
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 390, height: 700))
        model.configurePDF(view, url: url)
        try await waitUntil("the PDF is ready") { model.pdfPortionPageCount != nil }
        return (book, model)
    }

    func testATextPDFPausesOnceAtTheEndOfTheStopPageAndCarriesOnToTheNextPage() async throws {
        let (book, model) = try await openTextPDF(pages: 5)
        let l = listening(book, model, follows: false)
        XCTAssertEqual(model.portionStarts, [.screen], "Not listening: the screen")
        l.session.start(at: PDFLocator.position(page: 1, offset: 0))
        try await waitUntil("Listen plays") { l.session.state == .playing }
        l.speaker.progressed?(NSRange(location: 10, length: 5))
        XCTAssertEqual(model.portionStarts, [.spoken], "While Listen plays, the page being read")

        let preview = try await model.previewPortion(.pages(2), from: .spoken)
        XCTAssertEqual(preview.startKind, .spoken)
        XCTAssertEqual(preview.from.locator, "pdf:1", "From the page being read")
        XCTAssertEqual(preview.stop.locator, "pdf:2")
        XCTAssertNil(preview.aboutMinutes, "Pages, not minutes, in a PDF")
        XCTAssertEqual(l.session.state, .playing, "A preview never touches narration")
        try model.markPortion(preview, basis: .plan, listenPauses: true)
        let stored = try XCTUnwrap(today(book))
        XCTAssertTrue(stored.spoken)
        XCTAssertTrue(PortionListenChoice.pauses(stored.id))
        try await waitUntil("the pause is armed") { l.session.stopLocator == "pdf:2" && l.session.observedStopLocator == nil }
        try await waitUntil("the player says so") { l.listen.shownStatus == .willPause }

        try await speakUntilPaused(l)
        XCTAssertTrue(l.session.pausedAtStop, "Listen paused at the end of the stop page")
        let paused = try XCTUnwrap(l.session.passage)
        XCTAssertEqual(PDFLocator.pageIndex(paused.locator), 2)
        XCTAssertEqual(paused.stopOffset, (paused.text as NSString).length, "The last place speech can reach on the page")
        let lastSpoken = try XCTUnwrap(l.speaker.spoken.last)
        XCTAssertTrue(paused.text.hasSuffix(lastSpoken), "Speech reached the end of the page's text: …\(lastSpoken.suffix(30)) / …\(paused.text.suffix(30))")
        XCTAssertNotNil(today(book)?.passedAt, "Hearing the stop passes it")
        try await waitUntil("paused at today's stop") { l.listen.shownStatus == .pausedAtStop }

        // A new portion from here starts after the stop page.
        let next = try await model.previewPortion(.pages(5), from: .spoken)
        XCTAssertEqual(next.from.locator, "pdf:3")

        let spokenAtPause = l.speaker.spoken.count
        l.listen.keepListening()
        try await waitUntil("the next page") { l.session.state == .playing && l.speaker.spoken.count > spokenAtPause }
        XCTAssertEqual(l.session.passage.flatMap { PDFLocator.pageIndex($0.locator) }, 3, "Carries on with the next page, no rewind")
        try await waitUntil("past today's stop") { l.listen.shownStatus == .past }
        let count = l.speaker.spoken.count
        l.speaker.finished?()
        try await waitUntil("the last page") { l.speaker.spoken.count > count || l.session.state == .finished }
        XCTAssertFalse(l.session.pausedAtStop, "Never pauses twice")
        l.session.stop()
    }

    func testAStopOnAPDFPageFromAnotherDeviceNeverPausesAndADatePlanNotesSpokenPages() async throws {
        let (book, model) = try await openTextPDF(pages: 5)
        let l = listening(book, model, follows: false)
        let from = PDFPortionPages.place(index: 0, pageCount: 5), stop = PDFPortionPages.place(index: 1, pageCount: 5)
        let plan = PortionPlan(id: UUID(), revision: 1, editedAt: Date(), amount: .finishBy(PortionClock.today.adding(days: 3)),
                               startDay: PortionClock.today, start: from)
        var record = PortionRecord(fingerprint: book.fingerprint)
        record.plan = plan
        record.today = TodaysPortion(id: UUID(), planID: plan.id, planRevision: 1, basis: .plan, day: PortionClock.today,
                                     timeZone: PortionClock.timeZone.identifier, madeAt: Date(), amount: plan.amount, from: from, stop: stop,
                                     toEnd: false, aboutMinutes: nil, spoken: false, passedAt: nil)
        portions?.adopt([book.fingerprint: record])
        try await waitUntil("watched, not armed") { l.session.observedStopLocator == "pdf:1" }
        XCTAssertNil(l.session.stopLocator, "A stop from another device never pauses unless chosen here")

        l.session.start(at: PDFLocator.position(page: 0, offset: 0))
        try await waitUntil("Listen plays") { l.session.state == .playing }
        try await waitUntil("Pause there is offered") { l.listen.shownStatus == .pauseThere }
        try await speakUntilHeard(book, l)
        XCTAssertFalse(l.session.pausedAtStop, "Narration plays on through it")
        XCTAssertNotNil(today(book)?.passedAt, "Hearing it still passes it")
        // Speaking on page 3 notes it as reached, as turning to it would.
        l.speaker.progressed?(NSRange(location: 4, length: 4))
        try await waitUntil("reached from speech") { portions?.record(book.fingerprint)?.reached?.locator == l.session.passage.flatMap { PDFLocator.pageIndex($0.locator) }.map(PDFLocator.page) }
        l.session.stop()
    }
}
