import XCTest
@testable import LeafReader

/// The Today's portion store: where records are kept, what changes them, and the library's hooks.
@MainActor
final class PortionStoreTests: XCTestCase {
    private var roots: [URL] = []
    override func tearDown() async throws {
        for root in roots { try? FileManager.default.removeItem(at: root) }
    }

    private func root() -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("LeafPortionTests-\(UUID().uuidString)", isDirectory: true)
        roots.append(root)
        return root
    }

    private let fingerprint = String(repeating: "c4", count: 32)
    private let day15 = PortionDay(year: 2026, month: 12, day: 15)
    private let start = PortionPlace(locator: "epubcfi(/6/4!/4/2/1:0)", progress: 0.2)
    private let stop = PortionPlace(locator: "epubcfi(/6/4!/4/10/1:120)", progress: 0.25)
    private func at(_ seconds: Double) -> Date { Date(timeIntervalSince1970: 1_800_000_000 + seconds) }

    private func preview(_ amount: PortionAmount, stop: PortionPlace? = nil) -> PortionPreview {
        PortionPreview(amount: amount, startKind: .screen, from: start, stop: stop ?? self.stop, toEnd: false,
                       aboutMinutes: { if case .minutes(let m) = amount { return m } else { return nil } }(), endsAt: "a paragraph")
    }

    private func isExcludedFromBackup(_ url: URL) throws -> Bool {
        var url = url
        url.removeAllCachedResourceValues()
        return try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true
    }

    func testRecordsLiveInApplicationSupportOutsideBackupsAndReopen() throws {
        let production = ReadingPortionStore.directory()
        XCTAssertEqual(production.lastPathComponent, "Portions")
        XCTAssertEqual(production.deletingLastPathComponent(),
                       FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0])
        XCTAssertFalse(production.path.contains("/Documents/"), "Not in Documents, which Files shows and backups keep")

        let directory = ReadingPortionStore.directory(in: root())
        let store = ReadingPortionStore(directory: directory)
        let portion = try store.mark(fingerprint, preview: preview(.minutes(10)), basis: .plan, day: day15,
                                     timeZone: TimeZone(identifier: "Asia/Tokyo")!, at: at(0))
        let file = directory.appendingPathComponent(fingerprint + ".json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        XCTAssertTrue(try isExcludedFromBackup(directory), "Kept out of device backups")

        let reopened = ReadingPortionStore(directory: directory)
        XCTAssertEqual(reopened.record(fingerprint), store.record(fingerprint))
        XCTAssertEqual(reopened.today(fingerprint)?.id, portion.id)
        XCTAssertEqual(reopened.today(fingerprint)?.timeZone, "Asia/Tokyo")
        XCTAssertEqual(reopened.today(fingerprint)?.stop, stop)

        // A file that is not a fingerprint's, or not a record, is ignored.
        try Data("{}".utf8).write(to: directory.appendingPathComponent(String(repeating: "d", count: 64) + ".json"))
        try Data("{}".utf8).write(to: directory.appendingPathComponent("notes.json"))
        XCTAssertEqual(ReadingPortionStore(directory: directory).records.keys.sorted(), [fingerprint])
        XCTAssertThrowsError(try store.setPlan("../escape", amount: .minutes(5), start: start, startDay: day15))
    }

    func testMarkingMinutesStartsAPlanForTodayAndARefreshNeverEditsTheDatePlan() throws {
        let store = ReadingPortionStore()
        var changes = 0
        store.onChange = { changes += 1 }
        let minutes = try store.mark(fingerprint, preview: preview(.minutes(10)), basis: .plan, day: day15, at: at(0))
        let plan = try XCTUnwrap(store.plan(fingerprint))
        XCTAssertEqual(plan.amount, .minutes(10))
        XCTAssertEqual(minutes.planID, plan.id)
        XCTAssertEqual(minutes.aboutMinutes, 10)
        XCTAssertEqual(changes, 1, "A change schedules a sync")

        let finishBy = PortionDay(year: 2026, month: 12, day: 18)
        let first = try store.mark(fingerprint, preview: preview(.finishBy(finishBy)), basis: .plan, day: day15, at: at(100))
        let datePlan = try XCTUnwrap(store.plan(fingerprint))
        XCTAssertNotEqual(datePlan.id, plan.id)
        XCTAssertEqual(store.record(fingerprint)?.ended[plan.id], at(100), "The replaced plan is ended")
        XCTAssertEqual(datePlan.startDay, day15)
        XCTAssertEqual(datePlan.start, start)

        // The next day's refresh: a new portion, the same plan, untouched.
        let next = try store.mark(fingerprint, preview: preview(.finishBy(finishBy)), basis: .plan, day: day15.adding(days: 1), at: at(90_000))
        XCTAssertEqual(store.plan(fingerprint), datePlan, "A refresh never changes the plan's revision or edit time")
        XCTAssertNotEqual(next.id, first.id)
        XCTAssertEqual(next.planRevision, datePlan.revision)

        // Just for today: minutes beside the date plan, which stays as it is.
        let extra = try store.mark(fingerprint, preview: preview(.minutes(15)), basis: .justForToday, day: day15.adding(days: 1), at: at(90_100))
        XCTAssertEqual(store.plan(fingerprint), datePlan)
        XCTAssertEqual(extra.basis, .justForToday)
        XCTAssertEqual(extra.amount, .minutes(15))

        XCTAssertThrowsError(try ReadingPortionStore().mark(fingerprint, preview: preview(.minutes(5)), basis: .another),
                             "Another needs a plan to sit beside")
    }

    func testChangingTheDateKeepsTheStartAndDropsTodaysStop() throws {
        let store = ReadingPortionStore()
        try store.mark(fingerprint, preview: preview(.finishBy(PortionDay(year: 2026, month: 12, day: 18))), basis: .plan, day: day15, at: at(0))
        let before = try XCTUnwrap(store.plan(fingerprint))
        let after = try store.changeFinishDate(fingerprint, to: PortionDay(year: 2026, month: 12, day: 22), at: at(500))
        XCTAssertEqual(after.id, before.id)
        XCTAssertEqual(after.revision, before.revision + 1)
        XCTAssertEqual(after.editedAt, at(500))
        XCTAssertEqual(after.startDay, before.startDay, "The starting day stays")
        XCTAssertEqual(after.start, before.start, "and so does the starting place")
        XCTAssertEqual(after.amount, .finishBy(PortionDay(year: 2026, month: 12, day: 22)))
        XCTAssertNil(store.today(fingerprint), "Today's stop belonged to the old date; the reader works out a new one")

        let minutes = ReadingPortionStore()
        try minutes.mark(fingerprint, preview: preview(.minutes(10)), basis: .plan, day: day15)
        XCTAssertThrowsError(try minutes.changeFinishDate(fingerprint, to: day15))
    }

    func testPassingAndTheReachedPlace() throws {
        let store = ReadingPortionStore()
        let minutes = try store.mark(fingerprint, preview: preview(.minutes(10)), basis: .plan, day: day15, at: at(0))
        store.noteReached(fingerprint, place: stop, at: at(10))
        XCTAssertNil(store.record(fingerprint)?.reached, "Kept only for a date plan")

        try store.markPassed(fingerprint, portion: minutes.id, at: at(20))
        try store.markPassed(fingerprint, portion: minutes.id, at: at(30))
        XCTAssertEqual(store.today(fingerprint)?.passedAt, at(20), "Once set it stays")
        try store.markPassed(fingerprint, portion: UUID(), at: at(40))
        XCTAssertEqual(store.today(fingerprint)?.passedAt, at(20), "Only for that portion")

        try store.mark(fingerprint, preview: preview(.finishBy(PortionDay(year: 2026, month: 12, day: 18))), basis: .plan, day: day15, at: at(50))
        store.noteReached(fingerprint, place: stop, at: at(60))
        XCTAssertEqual(store.record(fingerprint)?.reached, stop)
        XCTAssertEqual(store.record(fingerprint)?.reachedAt, at(60))
    }

    func testANewDayClearsMinutesAndAsksForADatePlansStop() throws {
        let store = ReadingPortionStore()
        try store.mark(fingerprint, preview: preview(.minutes(10)), basis: .plan, day: day15, at: at(0))
        let minutesPlan = try XCTUnwrap(store.plan(fingerprint))
        XCTAssertEqual(store.beginDay(fingerprint, today: day15, at: at(10)), .current, "Same day: kept")
        XCTAssertEqual(store.beginDay(fingerprint, today: day15.adding(days: 1), at: at(90_000)), .cleared)
        XCTAssertNil(store.plan(fingerprint))
        XCTAssertNil(store.today(fingerprint), "A minutes portion leaves nothing behind")
        XCTAssertNotNil(store.record(fingerprint)?.ended[minutesPlan.id], "but its tombstone, so another device's copy stays gone")

        try store.mark(fingerprint, preview: preview(.finishBy(PortionDay(year: 2026, month: 12, day: 18))), basis: .plan, day: day15, at: at(100))
        XCTAssertEqual(store.beginDay(fingerprint, today: day15), .current)
        XCTAssertEqual(store.beginDay(fingerprint, today: day15.adding(days: 1)), .newDay)
        XCTAssertNotNil(store.today(fingerprint), "Yesterday's stop stays until today's is worked out")
        XCTAssertEqual(store.beginDay(fingerprint, today: day15.adding(days: -1)), .markedFor(day15),
                       "Another device a day ahead: its date and Refresh, never a silent rework")

        // Just for today over a date plan ends with its day, and the date plan carries on.
        try store.mark(fingerprint, preview: preview(.minutes(10)), basis: .justForToday, day: day15, at: at(200))
        XCTAssertEqual(store.beginDay(fingerprint, today: day15.adding(days: 1)), .newDay)
        XCTAssertNotNil(store.plan(fingerprint))
        XCTAssertEqual(ReadingPortionStore().beginDay(fingerprint, today: day15), .current, "No plan: nothing to do")
    }

    func testEndPlanRemovesThePlanAndItsMarkOnly() throws {
        let store = ReadingPortionStore()
        try store.mark(fingerprint, preview: preview(.finishBy(PortionDay(year: 2026, month: 12, day: 18))), basis: .plan, day: day15, at: at(0))
        store.noteReached(fingerprint, place: stop, at: at(5))
        let plan = try XCTUnwrap(store.plan(fingerprint))
        try store.endPlan(fingerprint, at: at(10))
        XCTAssertNil(store.plan(fingerprint))
        XCTAssertNil(store.today(fingerprint))
        XCTAssertEqual(store.record(fingerprint)?.ended[plan.id], at(10))
    }

    // MARK: The library

    private func library() async throws -> (LibraryStore, ReadingPortionStore, Book) {
        let root = root()
        let library = LibraryStore(root: root, seedSamples: false, metadataLoader: { _, _ in BookMetadata(title: nil, author: nil, cover: nil) })
        let portions = ReadingPortionStore(directory: ReadingPortionStore.directory(in: root))
        library.portions = portions
        let url = try XCTUnwrap(Bundle(for: type(of: self)).url(forResource: "Density.html", withExtension: nil, subdirectory: "Fixtures"))
        await library.importBooks([url])
        let book = try XCTUnwrap(library.books.last)
        library.open(book.id)
        return (library, portions, book)
    }

    func testAFinishEndsThePlanUndoBringsTheSamePlanBackAndReadAgainClearsIt() async throws {
        let (library, portions, book) = try await library()
        let finishBy = PortionDay(year: 2026, month: 12, day: 18)
        try portions.mark(book.fingerprint, preview: preview(.finishBy(finishBy)), basis: .plan, day: day15)
        let plan = try XCTUnwrap(portions.plan(book.fingerprint))

        let undo = try XCTUnwrap(library.markFinished(book.id))
        XCTAssertNil(portions.plan(book.fingerprint), "Finishing ends the plan")
        XCTAssertNil(portions.today(book.fingerprint))
        XCTAssertEqual(portions.record(book.fingerprint)?.restorable, plan)

        library.undo(undo)
        let restored = try XCTUnwrap(portions.plan(book.fingerprint))
        XCTAssertEqual(restored.id, plan.id, "Undo brings the same plan back")
        XCTAssertEqual(restored.revision, plan.revision + 1)
        XCTAssertNil(portions.record(book.fingerprint)?.restorable)
        XCTAssertEqual(portions.record(book.fingerprint)?.merged(with: portions.record(book.fingerprint)!).plan?.id, plan.id,
                       "It survives its own tombstone")

        // Reading to the end finishes the book too; Mark as unfinished takes that back.
        library.noteReading(book.id, at: 1, atEnd: true)
        XCTAssertTrue(try XCTUnwrap(library.book(book.id)).isFinished)
        XCTAssertNil(portions.plan(book.fingerprint))
        library.markUnfinished(book.id)
        XCTAssertEqual(portions.plan(book.fingerprint)?.id, plan.id)

        library.markFinished(book.id)
        library.readAgain(book.id)
        let record = try XCTUnwrap(portions.record(book.fingerprint))
        XCTAssertNil(record.plan, "Read again starts with no plan")
        XCTAssertNil(record.restorable)
        XCTAssertNil(record.today)
        XCTAssertNil(record.reached)
    }

    func testRemovingABookRemovesItsRecord() async throws {
        let (library, portions, book) = try await library()
        try portions.mark(book.fingerprint, preview: preview(.minutes(10)), basis: .plan, day: day15)
        let file = ReadingPortionStore.directory(in: library.disk?.root).appendingPathComponent(book.fingerprint + ".json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        library.remove(book.id)
        XCTAssertNil(portions.record(book.fingerprint))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    // MARK: Sync

    func testAdoptingAMergeKeepsAnEditMadeDuringTheExchangeAndSchedulesNothing() throws {
        let store = ReadingPortionStore(directory: ReadingPortionStore.directory(in: root()))
        var changes = 0
        store.onChange = { changes += 1 }
        let finishBy = PortionDay(year: 2026, month: 12, day: 18)
        try store.mark(fingerprint, preview: preview(.finishBy(finishBy)), basis: .plan, day: day15, at: at(0))
        let snapshot = try XCTUnwrap(store.record(fingerprint))
        // While the exchange ran, the reader passed today's stop here.
        let portion = try XCTUnwrap(store.today(fingerprint))
        try store.markPassed(fingerprint, portion: portion.id, at: at(50))
        changes = 0
        var published: [String] = []
        let watch = store.changes.sink { published.append($0) }
        defer { watch.cancel() }

        // The exchange returns the older snapshot merged with another device's reached place.
        var incoming = snapshot
        incoming.reached = stop; incoming.reachedAt = at(40)
        store.adopt([fingerprint: incoming])
        XCTAssertEqual(store.today(fingerprint)?.passedAt, at(50), "The edit made during the exchange is kept")
        XCTAssertEqual(store.record(fingerprint)?.reached, stop)
        XCTAssertEqual(changes, 0, "Adopting never schedules another sync")
        XCTAssertEqual(published, [fingerprint], "The book's change is published")

        store.adopt([:], removed: [fingerprint])
        XCTAssertNil(store.record(fingerprint))
    }

    func testTheSyncStatusTheSheetShows() {
        XCTAssertEqual(PortionSyncStatus(isConnected: true, status: .upToDate), .connected)
        XCTAssertEqual(PortionSyncStatus(isConnected: true, status: .syncing), .waiting)
        XCTAssertEqual(PortionSyncStatus(isConnected: true, status: .failed("offline")), .waiting)
        XCTAssertEqual(PortionSyncStatus(isConnected: false, status: .off), .local)
        XCTAssertEqual(PortionSyncStatus(isConnected: false, status: .upToDate), .local)
    }

    func testReadingEstimatesSyncAndTheQuestionCountsAndListenPauseStayHere() throws {
        for key in [PortionSettings.latinPaceKey, PortionSettings.cjkPaceKey, PortionSettings.showPaceKey] {
            XCTAssertTrue(SyncedSettings.keys.contains(key), key)
        }
        XCTAssertFalse(SyncedSettings.keys.contains { $0.hasPrefix("portion.") }, "How often it asked, and the pause, stay on the device")
        for key in [PortionSettings.askedLatinKey, PortionSettings.askedCJKKey, PortionSettings.pendingQuestionKey, PortionSettings.listenPauseKey(UUID())] {
            XCTAssertTrue(key.hasPrefix("portion."), key)
        }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "LeafPortionTests.\(UUID())"))
        XCTAssertEqual(PortionSettings.latinPace(defaults), 200)
        XCTAssertEqual(PortionSettings.cjkPace(defaults), 300)
        XCTAssertTrue(PortionSettings.showsPace(defaults))
        defaults.set(230, forKey: PortionSettings.latinPaceKey); defaults.set(-5, forKey: PortionSettings.cjkPaceKey)
        defaults.set(false, forKey: PortionSettings.showPaceKey)
        XCTAssertEqual(PortionSettings.latinPace(defaults), 230)
        XCTAssertEqual(PortionSettings.cjkPace(defaults), 300, "A broken value falls back to the default")
        XCTAssertFalse(PortionSettings.showsPace(defaults))
    }

    /// Reading goals kept their own pace switch until 1.78.1: an "off" moves across once.
    func testTheGoalsOwnPaceSwitchMovesAcrossOnce() throws {
        for (goals, portion, shows) in [(false, nil, false), (false, true, false), (true, nil, true), (true, false, false), (nil, false, false), (nil, nil, true)]
            as [(Bool?, Bool?, Bool)] {
            let defaults = try XCTUnwrap(UserDefaults(suiteName: "LeafPortionTests.\(UUID())"))
            if let goals { defaults.set(goals, forKey: "goals.showPace") }
            if let portion { defaults.set(portion, forKey: "reading.showPace") }
            PortionSettings.adoptGoalPaceSwitch(defaults)
            let name = "goals \(String(describing: goals)), portion \(String(describing: portion))"
            XCTAssertEqual(PortionSettings.showsPace(defaults), shows, name)
            XCTAssertNil(defaults.object(forKey: "goals.showPace"), name)
            if goals != false { XCTAssertEqual(defaults.object(forKey: "reading.showPace") as? Bool, portion, "\(name): nothing written") }
            defaults.set(true, forKey: "reading.showPace")
            PortionSettings.adoptGoalPaceSwitch(defaults)
            XCTAssertTrue(PortionSettings.showsPace(defaults), "\(name): switched on later, it stays on")
        }
    }

    /// About this book and the Library caption name the stop as the reader does: whole percent, rounded down.
    func testTheLibraryRoundsTheStopDownAsTheReaderDoes() throws {
        for (stop, label) in [("0.546", "To 54%"), ("0.549999", "To 54%"), ("0.55", "To 55%"), ("0.29", "To 29%")] {
            let values = UITestPortionFixture.parse("plan=finishBy:+3|start=@0.1|stop=@\(stop)")
            let record = try XCTUnwrap(UITestPortionFixture.record(values, fingerprint: fingerprint, isPDF: false))
            XCTAssertEqual(record.libraryStopLabel(for: try XCTUnwrap(record.plan), on: PortionClock.today), label)
        }
    }

    // MARK: UI test fixtures

    func testTheUITestFixtureDescribesARecordInOneLine() throws {
        let today = PortionClock.today
        let values = UITestPortionFixture.parse("plan=finishBy:+3|revision=2|startDay=-1|start=pdf:40@0.336|today=justForToday|amount=pages:5"
            + "|stop=pdf:44@0.37|passed=-30|reached=pdf:43@0.36|zone=Asia/Tokyo|day=1")
        let record = try XCTUnwrap(UITestPortionFixture.record(values, fingerprint: fingerprint, isPDF: true))
        let plan = try XCTUnwrap(record.plan)
        XCTAssertEqual(plan.amount, .finishBy(today.adding(days: 3)))
        XCTAssertEqual(plan.revision, 2)
        XCTAssertEqual(plan.startDay, today.adding(days: -1))
        XCTAssertEqual(plan.start, PortionPlace(locator: "pdf:40", progress: 0.336))
        let portion = try XCTUnwrap(record.today)
        XCTAssertEqual(portion.basis, .justForToday)
        XCTAssertEqual(portion.amount, .pages(5))
        XCTAssertEqual(portion.planRevision, 2)
        XCTAssertEqual(portion.stop, PortionPlace(locator: "pdf:44", progress: 0.37))
        XCTAssertEqual(portion.day, today.adding(days: 1))
        XCTAssertEqual(portion.timeZone, "Asia/Tokyo")
        XCTAssertNotNil(portion.passedAt)
        XCTAssertEqual(record.reached?.locator, "pdf:43")

        let minutes = try XCTUnwrap(UITestPortionFixture.record([:], fingerprint: fingerprint, isPDF: false))
        XCTAssertEqual(minutes.plan?.amount, .minutes(10))
        XCTAssertEqual(minutes.today?.aboutMinutes, 10)
        XCTAssertEqual(minutes.today?.stop.locator, "", "No CFI given: a stop this copy cannot place")
        XCTAssertEqual(minutes.today?.planID, minutes.plan?.id)
        // The same plan number is the same plan on both devices.
        XCTAssertEqual(UITestPortionFixture.record(["planID": "1"], fingerprint: fingerprint, isPDF: false)?.plan?.id, minutes.plan?.id)
        let epub = try XCTUnwrap(UITestPortionFixture.record(UITestPortionFixture.parse("stop=epubcfi(/6/8!/4/2/1:0)@0.31"),
                                                             fingerprint: fingerprint, isPDF: false))
        XCTAssertEqual(epub.today?.stop.locator, "epubcfi(/6/8!/4/2/1:0)")

        let ended = try XCTUnwrap(UITestPortionFixture.record(["ended": "1"], fingerprint: fingerprint, isPDF: false))
        XCTAssertNil(ended.plan)
        XCTAssertEqual(ended.ended.count, 1)
        let undoable = try XCTUnwrap(UITestPortionFixture.record(["restorable": "1"], fingerprint: fingerprint, isPDF: false))
        XCTAssertNotNil(undoable.restorable)
        XCTAssertNil(UITestPortionFixture.record(["plan": "weekly:3"], fingerprint: fingerprint, isPDF: false))
        XCTAssertEqual(UITestPortionFixture.record(["plan": "none"], fingerprint: fingerprint, isPDF: false)?.isEmpty, true)
    }

    // MARK: Privacy

    func testNothingAboutAPortionReachesTheLibraryExportsOrAskLeaf() async throws {
        let (library, portions, book) = try await library()
        let secretStop = PortionPlace(locator: "epubcfi(/6/4!/4/10/1:777)", progress: 0.777)
        let portion = try portions.mark(book.fingerprint, preview: preview(.finishBy(PortionDay(year: 2026, month: 12, day: 18)), stop: secretStop),
                                        basis: .plan, day: day15)
        portions.noteReached(book.fingerprint, place: PortionPlace(locator: "epubcfi(/6/4!/4/12/1:888)", progress: 0.888))
        try library.saveAnnotation(BookAnnotation(text: "A line", locator: "epubcfi(/6/4!/4/4/1:0)", chapter: "One", fraction: 0.1), bookID: book.id)
        library.flush()
        let plan = try XCTUnwrap(portions.plan(book.fingerprint))
        let traces = [plan.id.uuidString, portion.id.uuidString, "1:777", "1:888", "0.777", "finishBy", "portion", "Portion"]
        func assertClean(_ text: String, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
            for trace in traces { XCTAssertFalse(text.contains(trace), "\(what) mentions \(trace)", file: file, line: line) }
        }

        let current = try XCTUnwrap(library.book(book.id))
        assertClean(String(decoding: try JSONEncoder().encode(current), as: UTF8.self), "Book")
        assertClean(String(decoding: try JSONEncoder().encode(SyncedBook(current)), as: UTF8.self), "SyncedBook")
        let disk = try XCTUnwrap(library.disk)
        for name in try FileManager.default.contentsOfDirectory(atPath: disk.root.path) where name.hasSuffix(".json") {
            assertClean(try String(contentsOf: disk.root.appendingPathComponent(name), encoding: .utf8), name)
        }
        assertClean(AnnotationExportReview(book: current).document(includesNotes: true).markdown, "Exported notes")

        let defaults = try XCTUnwrap(UserDefaults(suiteName: "LeafPortionPrivacy.\(UUID())"))
        let credentials = KeychainChatCredentials(service: "com.leafreader.tests.\(UUID())")
        let data = ChatAppData(catalog: ZLibraryStore(defaults: defaults, credentials: credentials, client: UITestZLibraryClient(), discoversFromLibrary: false),
                               bestsellers: BestsellerStore(defaults: defaults, credentials: credentials, service: UITestBestsellerClient(), allowsAutomaticShelf: false),
                               webNovels: WebNovelStore(defaults: defaults, service: UITestWebNovelClient()), library: library, openBook: book.id)
        let tools = AppChatTools(data)
        for (name, arguments) in [("list_library", [String: Any]()), ("search_saved", ["query": "line"])] {
            let output = try await tools.run(name, arguments, sharePassages: true, activity: nil)?.output
            assertClean(try XCTUnwrap(output), name)
        }
    }
}
