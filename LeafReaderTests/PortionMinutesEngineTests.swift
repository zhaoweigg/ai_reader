import XCTest
import SwiftUI
import WebKit
@testable import LeafReader

/// Today's portion, minutes in flowing text (TP-4): the reader's model as the sheet's source,
/// and `ReaderPortion` keeping the open book's stop. Books rendered by the real reader engine.
@MainActor
final class PortionMinutesEngineTests: XCTestCase {
    private var window: UIWindow?
    private var model: ReaderModel?
    private var store: LibraryStore?
    private var portions: ReadingPortionStore?
    private var defaults: UserDefaults!
    private let preferences = ReaderPreferences(fontSize: 19, lineHeight: 1.65, font: "Georgia", theme: .day, scrolling: false)
    private static let portrait = CGSize(width: 390, height: 720)
    private static let landscape = CGSize(width: 844, height: 390)

    override func setUp() async throws {
        let suite = "portion-minutes-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        // 30 words a minute keeps ten minutes inside the sample's first chapter (367 words).
        defaults.set(30.0, forKey: PortionSettings.latinPaceKey)
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
    }

    // MARK: Opening books

    private func prepare(_ name: String) throws -> (Book, URL) {
        let source = try XCTUnwrap(Bundle.main.url(forResource: name, withExtension: nil, subdirectory: "Samples"), "Missing sample: \(name)")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let disk = try LibraryDisk(root: directory)
        let book = try disk.prepareImport(source, existing: [])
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
    private func show(_ book: Book, url: URL, preferences: ReaderPreferences? = nil, size: CGSize = portrait) async throws -> ReaderModel {
        close()
        let model = ReaderModel(bookID: book.id, library: try XCTUnwrap(store), initialLocator: nil)
        self.model = model
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = UIHostingController(rootView: WebBookSurface(model: model, url: url, preferences: preferences ?? self.preferences))
        window.makeKeyAndVisible()
        self.window = window
        try await waitUntil("book opens", timeout: 60) { model.isReady || model.error != nil }
        XCTAssertNil(model.error)
        try await waitUntil("first place") { !model.locator.isEmpty }
        try await Task.sleep(for: .milliseconds(400))
        let helper = try XCTUnwrap(Bundle(for: type(of: self)).url(forResource: "portion-check", withExtension: "js", subdirectory: "Fixtures"))
        _ = try await model.webView?.evaluateJavaScript(String(contentsOf: helper, encoding: .utf8))
        return model
    }
    /// The book's portion keeper, as the reader screen makes it once the book is open.
    private func keeper(_ book: Book, _ model: ReaderModel, today: PortionDay? = nil) -> (ReaderPortion, () -> [String]) {
        let portion = ReaderPortion(store: portions, fingerprint: book.fingerprint)
        if let today { portion.today = { today } }
        var spoken: [String] = []
        portion.announce = { spoken.append($0) }
        portion.open(model)
        return (portion, { spoken })
    }
    private func waitUntil(_ what: String, timeout: TimeInterval = 20, file: StaticString = #filePath, line: UInt = #line,
                           _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(condition(), "Timed out waiting for: \(what). Reader error: \(model?.error ?? "none")", file: file, line: line)
    }
    private func settle(_ model: ReaderModel) async throws {
        var place = model.locator, since = Date()
        let deadline = Date().addingTimeInterval(10)
        while Date().timeIntervalSince(since) < 0.5, Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
            if model.locator != place { place = model.locator; since = Date() }
        }
    }
    @discardableResult
    private func js(_ model: ReaderModel, _ body: String, _ arguments: [String: Any] = [:]) async throws -> Any? {
        try await XCTUnwrap(model.webView).callAsyncJavaScript(body, arguments: arguments, in: nil, contentWorld: .page)
    }
    private func turn(_ model: ReaderModel, _ action: String = "next") async throws {
        let before = model.locator
        _ = try await js(model, "await window.Leaf.command({action});", ["action": action])
        try await waitUntil("page turn \(action)") { model.locator != before }
        try await settle(model)
    }
    /// Previews and marks `minutes` from the screen, and waits for the stroke.
    private func mark(_ minutes: Int, _ book: Book, _ model: ReaderModel, _ portion: ReaderPortion,
                      basis: TodaysPortion.Basis = .plan) async throws -> PortionPreview {
        let from = try await model.portionFrom(.screen)
        let preview = try await model.previewMinutes(minutes, from: from, startKind: .screen, defaults: defaults)
        try model.markPortion(preview, basis: basis, listenPauses: nil)
        try await waitUntil("stop painted") { model.portionStop == preview.stop && model.portionStopState != nil }
        return preview
    }
    private func today(_ book: Book) -> TodaysPortion? { portions?.today(book.fingerprint) }

    // MARK: The preview and the mark

    func testPreviewChangesNothingAndTheMarkStaysOnTheSameSentenceAcrossSizesMarginsThemesFlowsRotationAndReopening() async throws {
        let (book, url) = try prepare("The Art of Noticing.epub")
        let model = try await show(book, url: url)
        let (portion, spoken) = keeper(book, model)
        let place = model.locator

        let from = try await model.portionFrom(.screen)
        let preview = try await model.previewMinutes(10, from: from, startKind: .screen, defaults: defaults)
        XCTAssertEqual(model.locator, place, "A preview never moves the page")
        XCTAssertNil(portions?.record(book.fingerprint), "A preview stores nothing")
        XCTAssertNil(model.portionStop, "A preview paints nothing")
        // The placer stops at a paragraph end in the amount's last tenth, rounded to whole minutes.
        let about = try XCTUnwrap(preview.aboutMinutes)
        XCTAssertTrue((9...10).contains(about), "Ten minutes at 30 words a minute: about \(about)")
        XCTAssertEqual(preview.endsAt, "the end of a paragraph")
        XCTAssertFalse(preview.toEnd)
        XCTAssertGreaterThan(preview.stop.progress, from.progress)
        XCTAssertEqual(ReaderModel.placeSection(of: preview.stop.locator), ReaderModel.placeSection(of: from.locator))
        XCTAssertEqual(model.portionPaceNote(defaults: defaults), "Based on 30 words a minute")

        try model.markPortion(preview, basis: .plan, listenPauses: nil)
        try await waitUntil("stop painted") { model.portionStop == preview.stop && model.portionStopState == .ahead }
        let stored = try XCTUnwrap(today(book))
        XCTAssertEqual(stored.stop, preview.stop)
        XCTAssertEqual(stored.aboutMinutes, preview.aboutMinutes)
        XCTAssertEqual(stored.basis, .plan)
        // From the screen where it was marked, the line reads the whole estimate.
        XCTAssertEqual(portion.line(state: model.portionStopState, progress: model.pageStartFraction), .before(.minutes(about), finishBy: nil))
        XCTAssertEqual(model.locator, place, "Marking never moves the page")

        // The same characters end the portion at every size, in both flows, with other margins and themes.
        model.send("navigate", value: preview.stop.locator)
        try await waitUntil("at the stop") { model.portionStopState == .showing }
        try await settle(model)
        let referenceValue = try await js(model, "return await PortionCheck.around(locator);", ["locator": preview.stop.locator])
        let reference = try XCTUnwrap(referenceValue as? [String: Any])
        let sweep = try await js(model, """
            const sleep = ms => new Promise(resolve => setTimeout(resolve, ms)), rows = [];
            for (const scrolling of [false, true]) {
                for (let size = 12; size <= 32; size += 2) {
                    for (const [horizontalMargin, verticalMargin] of [[20, 12], [8, 0], [48, 48]]) {
                        window.Leaf.applyPreferences({ ...base, scrolling, fontSize: size, horizontalMargin, verticalMargin });
                        await sleep(140);
                        await window.Leaf.command({ action: 'navigate', value: locator });
                        await sleep(140);
                        const around = await PortionCheck.around(locator), mark = PortionCheck.beside(locator);
                        rows.push({ scrolling, size, horizontalMargin, before: around.before, after: around.after, ...mark });
                    }
                }
            }
            return rows;
            """, ["base": preferences.payload, "locator": preview.stop.locator])
        let rows = try XCTUnwrap(sweep as? [[String: Any]])
        XCTAssertEqual(rows.count, 2 * 11 * 3)
        for row in rows {
            let context = "\(row)"
            XCTAssertEqual(row["before"] as? String, reference["before"] as? String, context)
            XCTAssertEqual(row["after"] as? String, reference["after"] as? String, context)
            XCTAssertEqual(row["painted"] as? Bool, true, context)
            XCTAssertEqual(row["sameLine"] as? Bool, true, context)
            XCTAssertEqual((row["covers"] as? NSNumber)?.intValue, 0, context)
        }
        for theme in [ReadingTheme.day, .paper, .night] {
            var layout = preferences; layout.theme = theme
            let fill = try await js(model, """
                window.Leaf.applyPreferences(base);
                await new Promise(resolve => setTimeout(resolve, 160));
                return PortionCheck.stroke()[0]?.fill ?? null;
                """, ["base": layout.payload]) as? String
            XCTAssertEqual(fill, theme.accentHex, "\(theme)")
        }
        XCTAssertEqual(spoken(), ["Today's stop"], "Announced once, however often the stop shows")
        XCTAssertNil(today(book)?.passedAt, "Reflow, navigation and size changes never pass the stop")

        // Rotation, and the book opened again in a new reader: the stored stop is painted at the same characters.
        for size in [Self.landscape, Self.portrait] {
            var layout = preferences; layout.scrolling = size == Self.landscape
            let reopened = try await show(book, url: url, preferences: layout, size: size)
            let (again, _) = keeper(book, reopened)
            try await waitUntil("stop painted on reopening") { reopened.portionStop == preview.stop && reopened.portionStopState != nil }
            XCTAssertFalse(again.unmatched)
            reopened.send("navigate", value: preview.stop.locator)
            try await waitUntil("at the stop after reopening") { reopened.portionStopState == .showing }
            let readValue = try await js(reopened, "return await PortionCheck.around(locator);", ["locator": preview.stop.locator])
            let read = try XCTUnwrap(readValue as? [String: Any])
            XCTAssertEqual(read["before"] as? String, reference["before"] as? String, "\(size)")
            let besideValue = try await js(reopened, "return PortionCheck.beside(locator);", ["locator": preview.stop.locator])
            let beside = try XCTUnwrap(besideValue as? [String: Any])
            XCTAssertEqual(beside["sameLine"] as? Bool, true, "\(size) \(beside)")
        }
    }

    // MARK: Passing the stop

    /// Reading through counts once; reading back and forward again does not count again.
    func testReadingThroughPassesOnceAndReadingBackDoesNotRepeatIt() async throws {
        for scrolling in [false, true] {
            let (book, url) = try prepare("The Art of Noticing.epub")
            var layout = preferences; layout.scrolling = scrolling
            let model = try await show(book, url: url, preferences: layout)
            let (portion, _) = keeper(book, model)
            let preview = try await mark(5, book, model, portion)
            var turns = 0
            while today(book)?.passedAt == nil, turns < 30 { try await turn(model); turns += 1 }
            let passed = try XCTUnwrap(today(book)?.passedAt, "scrolling=\(scrolling): reading through passes the stop")
            XCTAssertEqual(portion.line(state: model.portionStopState, progress: model.pageStartFraction), .passed(another: .minutes(5)))
            // Back until the stop shows again (never before the book's first page), then on past it.
            var back = 0
            while model.portionStopState == .past, back < 4 { try await turn(model, "previous"); back += 1 }
            XCTAssertNotEqual(model.portionStopState, .past, "scrolling=\(scrolling): read back to the stop")
            var forward = 0
            while model.portionStopState != .past, forward < 6 { try await turn(model); forward += 1 }
            XCTAssertEqual(model.portionStopState, .past, "scrolling=\(scrolling): read on past the stop")
            XCTAssertEqual(today(book)?.passedAt, passed, "scrolling=\(scrolling): passing is kept, never repeated")

            // "Another 5 min" starts at the stop just passed, not at the top of the page.
            model.send("navigate", value: preview.stop.locator)
            try await waitUntil("back at the stop") { model.portionStopState == .showing }
            try await settle(model)
            XCTAssertTrue(model.portionContinues)
            let from = try await model.portionFrom(.screen)
            XCTAssertEqual(from, preview.stop, "scrolling=\(scrolling): another portion starts at the last stop")
            let another = try await model.previewMinutes(5, from: from, startKind: .screen, defaults: defaults)
            XCTAssertGreaterThan(another.stop.progress, preview.stop.progress)
            try model.markPortion(another, basis: .another, listenPauses: nil)
            try await waitUntil("another stop painted") { model.portionStop == another.stop }
            XCTAssertEqual(today(book)?.basis, .another)
            XCTAssertNil(today(book)?.passedAt)
            XCTAssertEqual(portion.line(state: model.portionStopState, progress: model.pageStartFraction)?.text.hasPrefix("Today · about"), true)
        }
    }

    /// Opening past the stop, the slider, a Contents jump, a reflow and a synced place never pass it.
    func testOpeningTheSliderAJumpAReflowAndASyncedPlaceNeverPassTheStop() async throws {
        let (book, url) = try prepare("The Art of Noticing.epub")
        var model = try await show(book, url: url)
        var (portion, _) = keeper(book, model)
        let preview = try await mark(5, book, model, portion)

        // The slider past it: a jump, with a way back; reading on from there does not count.
        model.send("seek", value: 0.8)
        try await waitUntil("seeked past the stop") { model.portionStopState == .past }
        try await settle(model)
        XCTAssertNotNil(model.returnPoint)
        try await turn(model)
        XCTAssertNil(today(book)?.passedAt, "The slider never passes the stop")
        XCTAssertEqual(portion.line(state: model.portionStopState, progress: model.pageStartFraction), .beyond(stopProgress: preview.stop.progress))
        model.returnToReadingPoint()
        try await waitUntil("way back") { model.portionStopState == .ahead && model.returnPoint == nil }
        try await settle(model)

        // A Contents jump into a later chapter, with the way back dismissed, then reading on there.
        let chapter = try XCTUnwrap(model.chapters.last)
        model.send("navigate", value: chapter.href)
        try await waitUntil("jumped") { model.portionStopState == .past }
        try await settle(model)
        model.dismissReturnPoint()
        try await turn(model)
        XCTAssertNil(today(book)?.passedAt, "A jump never passes the stop")

        // A reflow that moves the stop off the page.
        model.send("navigate", value: preview.stop.locator)
        try await waitUntil("at the stop") { model.portionStopState == .showing }
        try await settle(model)
        model.dismissReturnPoint()
        for size in [32.0, 12.0, 19.0] {
            var layout = preferences; layout.fontSize = size
            model.applyPreferences(layout)
            try await Task.sleep(for: .milliseconds(400))
        }
        XCTAssertNil(today(book)?.passedAt, "A reflow never passes the stop")

        // A place and a record that arrive from another device move nothing and pass nothing.
        let place = model.locator
        var synced = try XCTUnwrap(store?.books.first)
        synced.locator = preview.stop.locator; synced.progress = 0.95
        store?.adoptSynced([synced])
        var record = try XCTUnwrap(portions?.record(book.fingerprint))
        record.reached = PortionPlace(locator: preview.stop.locator, progress: 0.9); record.reachedAt = Date()
        portions?.adopt([book.fingerprint: record])
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(model.locator, place, "A synced place never moves the open page")
        XCTAssertNil(today(book)?.passedAt, "A synced place never passes the stop")

        // Opening the book past the stop, then reading on: still not passed. Halfway, so a turn
        // cannot reach the last page, which finishes the book and ends the plan.
        model.send("seek", value: 0.5)
        try await waitUntil("past") { model.portionStopState == .past }
        try await settle(model)
        model.dismissReturnPoint()
        model = try await show(book, url: url)
        (portion, _) = keeper(book, model)
        try await waitUntil("painted on opening") { model.portionStop == preview.stop && model.portionStopState == .past }
        try await turn(model)
        XCTAssertNil(today(book)?.passedAt, "Opening past the stop never passes it")
        XCTAssertEqual(portion.line(state: model.portionStopState, progress: model.pageStartFraction), .beyond(stopProgress: preview.stop.progress))
    }

    // MARK: The day, the end of the book, a stop that cannot be placed

    /// A sitting that began before midnight: a stop marked after midnight is today's here, painted,
    /// never shown as marked on another device for a later day.
    func testAStopMarkedAfterMidnightInASittingThatBeganBeforeIsPainted() async throws {
        let (book, url) = try prepare("The Art of Noticing.epub")
        let model = try await show(book, url: url)
        // The book opened "yesterday"; marking stamps the stop with today's day.
        let (portion, _) = keeper(book, model, today: PortionClock.today.adding(days: -1))
        let preview = try await mark(5, book, model, portion)
        XCTAssertEqual(model.portionStop, preview.stop)
        XCTAssertNil(portion.markedFor)
        XCTAssertEqual(portion.sittingDay, PortionClock.today)
        XCTAssertEqual(portion.line(state: model.portionStopState, progress: model.pageStartFraction)?.text.hasPrefix("Today · about"), true)
    }

    func testAMinutesPortionFromAnEarlierDayIsClearedOnOpeningAndTheLastPageRunsToTheEnd() async throws {
        let (book, url) = try prepare("The Art of Noticing.epub")
        var model = try await show(book, url: url)
        var (portion, _) = keeper(book, model)
        let preview = try await mark(5, book, model, portion)
        XCTAssertNotNil(today(book))

        // Tomorrow, opening the book: the minutes portion ended with its day.
        model = try await show(book, url: url)
        (portion, _) = keeper(book, model, today: PortionClock.today.adding(days: 1))
        try await waitUntil("cleared") { self.portions?.record(book.fingerprint)?.plan == nil }
        XCTAssertNil(today(book))
        XCTAssertEqual(portion.line(state: model.portionStopState, progress: model.pageStartFraction), PortionLine.none)
        try await waitUntil("nothing painted") { model.portionStop == nil }
        XCTAssertEqual(portions?.record(book.fingerprint)?.ended.count, 1, "The ended plan keeps its tombstone")
        _ = preview

        // Near the end, ten minutes run to the end of the book.
        model.send("seek", value: 0.97)
        try await waitUntil("near the end") { model.fraction > 0.9 }
        try await settle(model)
        let end = try await model.previewMinutes(10, from: try await model.portionFrom(.screen), startKind: .screen, defaults: defaults)
        XCTAssertTrue(end.toEnd)
        XCTAssertEqual(end.endsAt, "the end of the book")
    }

    func testAStopThatCannotBePlacedPaintsNothingAndOffersRetryAndEndPlanClearsIt() async throws {
        let (book, url) = try prepare("The Art of Noticing.epub")
        let model = try await show(book, url: url)
        let day = PortionClock.today
        var record = PortionRecord(fingerprint: book.fingerprint)
        let plan = PortionPlan(id: UUID(), revision: 1, editedAt: Date(), amount: .minutes(10), startDay: day,
                               start: PortionPlace(locator: "", progress: 0))
        record.plan = plan
        record.today = TodaysPortion(id: UUID(), planID: plan.id, planRevision: 1, basis: .plan, day: day, timeZone: TimeZone.current.identifier,
                                     madeAt: Date(), amount: .minutes(10), from: plan.start,
                                     stop: PortionPlace(locator: "epubcfi(/6/40!/4/2/1:0)", progress: 0.3), toEnd: false,
                                     aboutMinutes: 10, spoken: false, passedAt: nil)
        portions?.adopt([book.fingerprint: record])
        let (portion, spoken) = keeper(book, model)
        try await waitUntil("unmatched") { portion.unmatched }
        XCTAssertEqual(portion.line(state: model.portionStopState, progress: model.pageStartFraction), .unmatched)
        let painted = try await js(model, "return PortionCheck.stroke().length;") as? Int
        XCTAssertEqual(painted, 0)
        portion.retry()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(portion.unmatched, "Retry in the same copy stays unmatched")
        XCTAssertNotNil(portions?.record(book.fingerprint)?.plan, "A failed placement keeps the stored plan")
        XCTAssertTrue(spoken().isEmpty)
        try portion.endPlan()
        try await waitUntil("ended") { portion.line(state: model.portionStopState, progress: model.pageStartFraction) == PortionLine.none }
        XCTAssertNil(portions?.record(book.fingerprint)?.plan)
    }

    // MARK: Long text

    func testTenMinutesInAChineseTXTAndInTheLongTXTAreCountedByTheirOwnScripts() async throws {
        // A Chinese TXT, labelled English like every TXT: counted in characters.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let paragraph = "他在码头上等了很久，雾一点一点地散开，远处的灯一盏接一盏亮起来。"
        let text = Array(repeating: paragraph, count: 600).joined(separator: "\n\n")
        let file = directory.appendingPathComponent("Long Chinese.txt")
        try text.write(to: file, atomically: true, encoding: .utf8)
        let disk = try LibraryDisk(root: directory)
        let book = try disk.prepareImport(file, existing: [])
        try disk.save([book])
        store = LibraryStore(root: directory, seedSamples: false)
        portions = ReadingPortionStore(directory: ReadingPortionStore.directory(in: directory))
        store?.portions = portions
        addTeardownBlock { @MainActor [weak self] in self?.close(); try? FileManager.default.removeItem(at: directory) }
        let model = try await show(book, url: disk.fileURL(book))
        let from = try await model.portionFrom(.screen)
        let preview = try await model.previewMinutes(10, from: from, startKind: .screen, defaults: defaults)
        let placement = try XCTUnwrap(model.lastPortionPlacement)
        XCTAssertEqual(placement.latinWords, 0)
        XCTAssertGreaterThan(placement.cjkCharacters, 2_700, "Ten minutes at 300 characters a minute, never past 3,000")
        XCTAssertLessThanOrEqual(placement.cjkCharacters, 3_000)
        XCTAssertEqual(model.portionPaceNote(defaults: defaults), "Based on 300 characters a minute")
        XCTAssertEqual(preview.endsAt, "the end of a paragraph")
    }
}
