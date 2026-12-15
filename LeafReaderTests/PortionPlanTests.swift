import XCTest
@testable import LeafReader

/// Finish by a date: the daily share worked out on opening, the reading place, on track,
/// the date passing, Just for today, a change of date and another device a day ahead.
/// The engine is a fake that answers contract 2.2's `portionPlace(atProgress:notBefore:)`.
@MainActor
final class PortionPlanTests: XCTestCase {
    /// Paragraph ends at every 0.02 of the book, so a share lands on the first end at or after it.
    final class FakeEngine: PortionPlanEngine {
        var ends: [Double] = (1...50).map { Double($0) / 50 }
        var calls: [(progress: Double, notBefore: PortionPlace)] = []
        var holds = false
        var unmatched = false
        var cancelled = false

        func portionTarget(atProgress progress: Double, notBefore: PortionPlace) async throws -> (place: PortionPlace, toEnd: Bool)? {
            calls.append((progress, notBefore))
            do {
                while holds { try await Task.sleep(nanoseconds: 2_000_000) }
            } catch { cancelled = true; throw error }
            guard !unmatched else { return nil }
            let floor = max(progress, notBefore.progress)
            let end = ends.first { $0 >= floor - 1e-9 } ?? 1
            return (PortionPlace(locator: Self.locator(end), progress: end), end >= 1)
        }
        static func locator(_ progress: Double) -> String { "epubcfi(/6/8!/4/\(Int((progress * 100).rounded()) * 2)/1:0)" }
    }

    private let fingerprint = String(repeating: "e5", count: 32)
    private func day(_ day: Int, month: Int = 12) -> PortionDay { PortionDay(year: 2026, month: month, day: day) }
    private func at(_ seconds: Double) -> Date { Date(timeIntervalSince1970: 1_800_000_000 + seconds) }
    private func place(_ progress: Double) -> PortionPlace { PortionPlace(locator: FakeEngine.locator(progress), progress: progress) }
    private let tokyo = TimeZone(identifier: "Asia/Tokyo")!

    /// The clock the planner reads: a day and a moment the test moves.
    private var now = Date(timeIntervalSince1970: 1_800_000_000)
    private var today = PortionDay(year: 2026, month: 12, day: 15)

    private func makePlanner(_ store: ReadingPortionStore, _ engine: FakeEngine?) -> PortionDayPlanner {
        PortionDayPlanner(store: store, fingerprint: fingerprint, engine: engine) { [unowned self] in (self.now, self.today, self.tokyo) }
    }

    private func preview(_ amount: PortionAmount, from: PortionPlace, stop: PortionPlace) -> PortionPreview {
        PortionPreview(amount: amount, startKind: .screen, from: from, stop: stop, toEnd: false,
                       aboutMinutes: { if case .minutes(let m) = amount { return m } else { return nil } }(), endsAt: "a paragraph")
    }

    /// 15 December at 20%, Finish by 18 December: four days, today through 40%.
    @discardableResult
    private func setDatePlan(_ store: ReadingPortionStore, by finishBy: PortionDay? = nil) throws -> PortionPlan {
        try store.mark(fingerprint, preview: preview(.finishBy(finishBy ?? day(18)), from: place(0.2), stop: place(0.4)),
                       basis: .plan, day: today, timeZone: tokyo, at: now)
        return try XCTUnwrap(store.plan(fingerprint))
    }

    private func nextDay(_ count: Int = 1) {
        today = today.adding(days: count)
        now = now.addingTimeInterval(86_400 * Double(count))
    }

    // MARK: Daily replanning

    func testANewDayWorksOutTodaysShareFromWhereReadingReached() async throws {
        let store = ReadingPortionStore(), engine = FakeEngine()
        let plan = try setDatePlan(store)
        XCTAssertEqual(store.record(fingerprint)?.reached, place(0.2), "A new date plan counts from its start")
        // Stopped early: reading reached 30%.
        store.noteReached(fingerprint, place: place(0.3), at: now.addingTimeInterval(600))

        nextDay()
        let planner = makePlanner(store, engine)
        let opening = await planner.open()
        XCTAssertEqual(opening, .newDay)
        XCTAssertEqual(planner.phase, .idle)
        // 70% left over 3 days: to 53.3%, moved forward to the paragraph end at 54%.
        XCTAssertEqual(engine.calls.count, 1)
        XCTAssertEqual(engine.calls[0].progress, 0.3 + 0.7 / 3, accuracy: 1e-12)
        XCTAssertEqual(engine.calls[0].notBefore, place(0.3), "Never before the reading place")
        let portion = try XCTUnwrap(store.today(fingerprint))
        XCTAssertEqual(portion.day, day(16))
        XCTAssertEqual(portion.basis, .plan)
        XCTAssertEqual(portion.from, place(0.3))
        XCTAssertEqual(portion.stop, place(0.54))
        XCTAssertFalse(portion.toEnd)
        XCTAssertEqual(portion.timeZone, "Asia/Tokyo")
        XCTAssertEqual(portion.amount, .finishBy(day(18)))
        let kept = try XCTUnwrap(store.plan(fingerprint))
        XCTAssertEqual(kept, plan, "A daily refresh never edits the plan, so it never beats an edit")

        // Opening again the same day keeps today's stop: it does not move during the day.
        store.noteReached(fingerprint, place: place(0.5), at: now.addingTimeInterval(60))
        let again = makePlanner(store, engine)
        let opened = await again.open()
        XCTAssertEqual(opened, .current)
        XCTAssertEqual(engine.calls.count, 1)
        XCTAssertEqual(store.today(fingerprint)?.stop, place(0.54))

        // Read on past it: the next morning starts there and the share is smaller.
        store.noteReached(fingerprint, place: place(0.7), at: now.addingTimeInterval(120))
        nextDay()
        await makePlanner(store, engine).open()
        XCTAssertEqual(engine.calls.last?.progress ?? 0, 0.7 + 0.3 / 2, accuracy: 1e-12)
        XCTAssertEqual(store.today(fingerprint)?.from, place(0.7))
        XCTAssertEqual(store.today(fingerprint)?.stop, place(0.86))
    }

    func testTheLastDayAndADateOfTodayRunToTheEnd() async throws {
        let store = ReadingPortionStore(), engine = FakeEngine()
        try setDatePlan(store)
        store.noteReached(fingerprint, place: place(0.62), at: now)
        nextDay(3)
        await makePlanner(store, engine).open()
        XCTAssertEqual(engine.calls.last?.progress, 1, "The last day asks for the end of the book")
        let last = try XCTUnwrap(store.today(fingerprint))
        XCTAssertTrue(last.toEnd)
        XCTAssertEqual(last.stop.progress, 1)

        // A plan whose date is today: one day left, so the whole rest.
        let other = ReadingPortionStore()
        try other.setPlan(fingerprint, amount: .finishBy(today), start: place(0.1), startDay: today, at: now)
        let planner = makePlanner(other, engine)
        let opened = await planner.open()
        XCTAssertEqual(opened, .newDay, "A plan with no stop for today gets one")
        XCTAssertEqual(other.today(fingerprint)?.toEnd, true)
        XCTAssertEqual(other.today(fingerprint)?.from, place(0.1))
        XCTAssertEqual(planner.status(showsPace: true)?.daysLeft, 1)
        XCTAssertEqual(planner.status(showsPace: true)?.pace, .onTrack, "On its first day nothing is behind yet")
    }

    func testCancelDuringTheWalkLeavesTheOldStopAndRetryPlacesIt() async throws {
        let store = ReadingPortionStore(), engine = FakeEngine()
        try setDatePlan(store)
        let yesterday = try XCTUnwrap(store.today(fingerprint))
        nextDay()
        engine.holds = true
        let planner = makePlanner(store, engine)
        let opening = Task { await planner.open() }
        while planner.phase != .placing { await Task.yield() }
        planner.cancel()
        _ = await opening.value
        XCTAssertEqual(planner.phase, .cancelled)
        XCTAssertTrue(engine.cancelled, "Cancel stops the engine's walk")
        XCTAssertEqual(store.today(fingerprint), yesterday, "The stop that was there stays")
        XCTAssertEqual(planner.phaseLine, .markedFor(day(15)), "The line names the old stop's day and offers Refresh")
        XCTAssertTrue(planner.needsPlacing)

        engine.holds = false
        await planner.place()
        XCTAssertEqual(planner.phase, .idle)
        XCTAssertNil(planner.phaseLine)
        XCTAssertFalse(planner.needsPlacing)
        XCTAssertEqual(store.today(fingerprint)?.day, day(16))
    }

    func testAStopThisCopyCannotPlaceOffersRetryAndKeepsThePlan() async throws {
        let store = ReadingPortionStore(), engine = FakeEngine()
        let plan = try setDatePlan(store)
        nextDay()
        engine.unmatched = true
        let planner = makePlanner(store, engine)
        await planner.open()
        XCTAssertEqual(planner.phase, .unmatched)
        XCTAssertEqual(planner.phaseLine, .unmatched)
        XCTAssertEqual(store.plan(fingerprint), plan)
        XCTAssertEqual(store.today(fingerprint)?.day, day(15))

        // Without an engine (a reader not ready yet) nothing is written either.
        let unready = makePlanner(store, nil)
        await unready.open()
        XCTAssertEqual(unready.phase, .unmatched)
    }

    func testAChangeDuringTheWalkWinsOverTheRefresh() async throws {
        let store = ReadingPortionStore(), engine = FakeEngine()
        try setDatePlan(store)
        nextDay()
        engine.holds = true
        let planner = makePlanner(store, engine)
        let opening = Task { await planner.open() }
        while planner.phase != .placing { await Task.yield() }
        // Another device changed the date meanwhile, and sync brought it in.
        var incoming = try XCTUnwrap(store.record(fingerprint))
        incoming.plan?.revision += 1
        incoming.plan?.editedAt = now
        incoming.plan?.amount = .finishBy(day(25))
        incoming.today = nil
        store.adopt([fingerprint: incoming])
        engine.holds = false
        _ = await opening.value
        XCTAssertNil(store.today(fingerprint), "A share worked out for the old revision is not saved")
        XCTAssertEqual(store.plan(fingerprint)?.amount, .finishBy(day(25)))
    }

    func testASittingAcrossMidnightKeepsItsMark() async throws {
        let store = ReadingPortionStore(), engine = FakeEngine()
        try setDatePlan(store)
        let planner = makePlanner(store, engine)
        let opened = await planner.open()
        XCTAssertEqual(opened, .current)
        let line = PortionLine.before(.progress(0.4), finishBy: day(18))
        XCTAssertEqual(line.text, "Today · to 40%")
        XCTAssertEqual(line.trailing, "Finish by \(day(18).shortLabel)")
        nextDay()
        XCTAssertNil(planner.phaseLine)
        XCTAssertEqual(planner.status(showsPace: true)?.daysLeft, 4, "Still yesterday's sitting")
        XCTAssertTrue(planner.replacingNeedsConfirmation, "The sitting's mark still counts as today's")
        XCTAssertTrue(engine.calls.isEmpty)
        // Closed and opened again: the new day is worked out.
        await makePlanner(store, engine).open()
        XCTAssertEqual(store.today(fingerprint)?.day, day(16))
    }

    // MARK: The reading place

    func testOnlyReadingThatIsNotAJumpMovesTheReadingPlaceAndOnlyUnderADatePlan() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("LeafPortionPlan-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = LibraryStore(root: root, seedSamples: false, metadataLoader: { _, _ in BookMetadata(title: nil, author: nil, cover: nil) })
        let portions = ReadingPortionStore(directory: ReadingPortionStore.directory(in: root))
        library.portions = portions
        let url = try XCTUnwrap(Bundle(for: type(of: self)).url(forResource: "Density.html", withExtension: nil, subdirectory: "Fixtures"))
        await library.importBooks([url])
        let book = try XCTUnwrap(library.books.last)
        let model = ReaderModel(bookID: book.id, library: library, initialLocator: nil)
        let page = "epubcfi(/6/2!/4/10,/1:0,/3:12)"
        func read(_ locator: String, at fraction: Double) {
            model.receive(["type": "relocate", "locator": locator, "fraction": fraction, "label": "One"])
            model.receive(["type": "readingActivity", "locator": locator])
        }

        // Minutes: nothing is kept.
        try portions.mark(book.fingerprint, preview: preview(.minutes(10), from: place(0.1), stop: place(0.2)), basis: .plan, day: today)
        read(page, at: 0.12)
        XCTAssertNil(portions.record(book.fingerprint)?.reached)

        // A date plan: a page read is kept, as the point before its first character.
        try portions.mark(book.fingerprint, preview: preview(.finishBy(day(18)), from: place(0.1), stop: place(0.3)), basis: .plan, day: today)
        read(page, at: 0.12)
        XCTAssertEqual(portions.record(book.fingerprint)?.reached, PortionPlace(locator: "epubcfi(/6/2!/4/10/1:0)", progress: 0.12))

        // A jump (Contents, search, a link) is not reading.
        model.receive(["type": "relocate", "locator": "epubcfi(/6/2!/4/40,/1:0,/1:9)", "fraction": 0.6, "label": "Four"])
        model.receive(["type": "readingJump"])
        XCTAssertEqual(portions.record(book.fingerprint)?.reached?.progress, 0.12)
        // A report for a place the reader has already left is not kept.
        model.receive(["type": "readingActivity", "locator": page])
        XCTAssertEqual(portions.record(book.fingerprint)?.reached?.progress, 0.12)
        // Listen moves the page by itself; its spoken places are kept by Listen.
        model.spokenHighlightLocator = "epubcfi(/6/2!/4/44/1:0)"
        read("epubcfi(/6/2!/4/44,/1:0,/1:5)", at: 0.65)
        XCTAssertEqual(portions.record(book.fingerprint)?.reached?.progress, 0.12)
        model.spokenHighlightLocator = nil
        // A fixed-layout report is not kept.
        model.receive(["type": "relocate", "locator": "epubcfi(/6/2!/4/46,/1:0,/1:5)", "fraction": 0.66, "label": "Four"])
        model.receive(["type": "readingActivity", "locator": "epubcfi(/6/2!/4/46,/1:0,/1:5)", "fixed": true])
        XCTAssertEqual(portions.record(book.fingerprint)?.reached?.progress, 0.12)
        // Reading on is.
        read("epubcfi(/6/2!/4/48,/1:0,/1:5)", at: 0.7)
        XCTAssertEqual(portions.record(book.fingerprint)?.reached, PortionPlace(locator: "epubcfi(/6/2!/4/48/1:0)", progress: 0.7))

        // A preview from Where I read changes nothing.
        let preview = ReaderModel(bookID: book.id, library: library, initialLocator: page, isPreview: true)
        preview.receive(["type": "relocate", "locator": "epubcfi(/6/2!/4/50,/1:0,/1:5)", "fraction": 0.8, "label": "Five"])
        preview.receive(["type": "readingActivity", "locator": "epubcfi(/6/2!/4/50,/1:0,/1:5)"])
        XCTAssertEqual(portions.record(book.fingerprint)?.reached?.progress, 0.7)
    }

    func testARangeCFIStartsWhereItsFirstCharacterIs() {
        XCTAssertEqual(PortionCFI.start(of: "epubcfi(/6/4!/4/2,/1:0,/3:5)"), "epubcfi(/6/4!/4/2/1:0)")
        XCTAssertEqual(PortionCFI.start(of: "epubcfi(/6/4!/4/2/1:7)"), "epubcfi(/6/4!/4/2/1:7)")
        XCTAssertEqual(PortionCFI.start(of: "epubcfi(/6/4[ch^,1]!/4/2,/1:0[a^,b],/3:5)"), "epubcfi(/6/4[ch^,1]!/4/2/1:0[a^,b])")
        XCTAssertEqual(PortionCFI.start(of: "epubcfi(/6/4!/4/2[x,y],/1:0,/3:5)"), "epubcfi(/6/4!/4/2[x,y]/1:0)")
        XCTAssertNil(PortionCFI.start(of: "pdf:4"))
        XCTAssertNil(PortionCFI.start(of: "epubcfi(/6/4!/4/2,/1:0)"))
        XCTAssertNil(PortionCFI.start(of: "epubcfi()"))
    }

    // MARK: On track, and the numbers beside it

    func testOnTrackComparesThroughYesterdayAndShowPaceHidesIt() async throws {
        let store = ReadingPortionStore(), engine = FakeEngine()
        // From 20%, four days: a share of 20% a day.
        try setDatePlan(store)
        let first = makePlanner(store, engine)
        await first.open()
        XCTAssertEqual(first.status(showsPace: true)?.pace, .onTrack, "The first day: today is the reader's")
        store.noteReached(fingerprint, place: place(0.6), at: now)
        XCTAssertEqual(first.status(showsPace: true)?.pace, .onTrack, "Reading today does not count until tomorrow")

        func pace(reached: Double) async throws -> PaceWord? {
            let store = ReadingPortionStore()
            try setDatePlan(store)
            store.noteReached(fingerprint, place: place(reached), at: now)
            nextDay()
            defer { today = day(15); now = at(0) }
            let planner = makePlanner(store, engine)
            await planner.open()
            return planner.status(showsPace: true)?.pace
        }
        // The second morning, against 20%: 10% read is On track, none is Behind, 40% is Ahead.
        let onTrack = try await pace(reached: 0.3)
        let none = try await pace(reached: 0.2)
        let ahead = try await pace(reached: 0.6)
        XCTAssertEqual(onTrack, .onTrack)
        XCTAssertEqual(none, .behind)
        XCTAssertEqual(ahead, .ahead)

        let hidden = makePlanner(store, engine)
        await hidden.open()
        XCTAssertNil(hidden.status(showsPace: false)?.pace, "Show pace off hides it")
        XCTAssertNotNil(hidden.status(showsPace: false)?.daysLeft)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "LeafPortionPlan.\(UUID())"))
        XCTAssertTrue(PortionSettings.showsPace(defaults))
        defaults.set(false, forKey: PortionSettings.showPaceKey)
        XCTAssertFalse(PortionSettings.showsPace(defaults))

        // A minutes portion has no plan status at all.
        let minutes = ReadingPortionStore()
        try minutes.mark(fingerprint, preview: preview(.minutes(10), from: place(0.2), stop: place(0.22)), basis: .plan, day: today)
        XCTAssertNil(makePlanner(minutes, engine).status(showsPace: true))
        XCTAssertNil(makePlanner(minutes, engine).phaseLine, "Minutes lines are the reader's own")
    }

    func testThePlainNumbersInPercent() async throws {
        let store = ReadingPortionStore(), engine = FakeEngine()
        try setDatePlan(store)
        let first = makePlanner(store, engine)
        await first.open()
        XCTAssertEqual(first.status(showsPace: true)?.numbers, "80% · 4 days. 20% today, the same as at the start.")
        store.noteReached(fingerprint, place: place(0.3), at: now)
        nextDay()
        let second = makePlanner(store, engine)
        await second.open()
        // 70% left over three days: today to 54% is 24%, up from 20%.
        XCTAssertEqual(second.status(showsPace: true)?.numbers, "70% · 3 days. 24% today, up from 20% at the start.")

        today = day(15); now = at(0)
        let ahead = ReadingPortionStore()
        try setDatePlan(ahead)
        ahead.noteReached(fingerprint, place: place(0.65), at: now)
        nextDay()
        let third = makePlanner(ahead, engine)
        await third.open()
        // 35% left over three days: to 76.7%, moved to 78%, is 13%.
        XCTAssertEqual(third.status(showsPace: true)?.numbers, "35% · 3 days. 13% today, down from 20% at the start.")
        XCTAssertEqual(PortionPlanStatus.sharePercent(0.001), 1, "A share is never shown as nothing")
    }

    // MARK: When things change

    func testTheDatePassesWithTheBookUnfinished() async throws {
        let store = ReadingPortionStore(), engine = FakeEngine()
        try setDatePlan(store)
        store.noteReached(fingerprint, place: place(0.56), at: now)
        nextDay(4)
        let planner = makePlanner(store, engine)
        await planner.open()
        XCTAssertEqual(planner.phase, .datePassed)
        XCTAssertTrue(engine.calls.isEmpty, "No new stop and no rolling deadline")
        let status = try XCTUnwrap(planner.status(showsPace: true))
        XCTAssertTrue(status.hasPassed)
        XCTAssertNil(status.pace, "No pace word once the date has passed")
        XCTAssertEqual(status.numbers, "44% left")

        // Choose a new date: the plan keeps its start and works today's share out.
        try await planner.changeDate(to: day(21))
        XCTAssertEqual(planner.phase, .idle)
        XCTAssertEqual(store.today(fingerprint)?.day, day(19))
        XCTAssertEqual(engine.calls.last?.progress ?? 0, 0.56 + 0.44 / 3, accuracy: 1e-12)
        XCTAssertNotNil(planner.status(showsPace: true)?.pace)

        // End plan removes it.
        try store.endPlan(fingerprint, at: now)
        await planner.open()
        XCTAssertNil(planner.status(showsPace: true))
        XCTAssertNil(planner.phaseLine)
    }

    func testJustForTodayLeavesTheDayCountAndThePaceAlone() async throws {
        let store = ReadingPortionStore(), engine = FakeEngine()
        let plan = try setDatePlan(store)
        store.noteReached(fingerprint, place: place(0.3), at: now)
        nextDay()
        let planner = makePlanner(store, engine)
        await planner.open()
        let before = try XCTUnwrap(planner.status(showsPace: true))
        let share = try XCTUnwrap(store.today(fingerprint))

        XCTAssertTrue(planner.replacingNeedsConfirmation, "Today's stop is replaced only after a confirmation")
        let minutes = try planner.markJustForToday(preview(.minutes(10), from: place(0.3), stop: place(0.33)))
        XCTAssertEqual(minutes.basis, .justForToday)
        XCTAssertEqual(minutes.planID, plan.id)
        XCTAssertEqual(store.plan(fingerprint), plan, "The plan, its start and its date stay as they were")
        let after = try XCTUnwrap(planner.status(showsPace: true))
        XCTAssertEqual(after.daysLeft, before.daysLeft)
        XCTAssertEqual(after.pace, before.pace)
        XCTAssertEqual(PortionDatePlan.justForTodayNote(day(18)), "Finish by \(day(18).shortLabel) stays set. Tomorrow adjusts.")
        XCTAssertNotEqual(store.today(fingerprint)?.id, share.id)
        // The line counts minutes, with the plan's date beside them.
        XCTAssertEqual(ReaderPortion.minutesLeft(minutes, about: 10, at: 0.315), 5)
        XCTAssertEqual(PortionLine.before(.minutes(5), finishBy: day(18)).text, "Today · about 5 min to your stop")

        // Tomorrow the share is worked out again from where reading reached.
        store.noteReached(fingerprint, place: place(0.34), at: now.addingTimeInterval(900))
        nextDay()
        await makePlanner(store, engine).open()
        let tomorrow = try XCTUnwrap(store.today(fingerprint))
        XCTAssertEqual(tomorrow.basis, .plan)
        XCTAssertEqual(tomorrow.from, place(0.34))
        XCTAssertEqual(engine.calls.last?.progress ?? 0, 0.34 + 0.66 / 2, accuracy: 1e-12)

        // Without a date plan there is nothing to keep beside it.
        XCTAssertThrowsError(try makePlanner(ReadingPortionStore(), engine).markJustForToday(preview(.minutes(10), from: place(0), stop: place(0.01))))
    }

    func testAConfirmedChangeOfDateKeepsTheStart() async throws {
        let store = ReadingPortionStore(), engine = FakeEngine()
        let plan = try setDatePlan(store)
        store.noteReached(fingerprint, place: place(0.3), at: now)
        nextDay()
        let planner = makePlanner(store, engine)
        await planner.open()
        XCTAssertTrue(planner.replacingNeedsConfirmation)
        now = now.addingTimeInterval(60)
        try await planner.changeDate(to: day(24))
        let changed = try XCTUnwrap(store.plan(fingerprint))
        XCTAssertEqual(changed.id, plan.id)
        XCTAssertEqual(changed.revision, plan.revision + 1)
        XCTAssertEqual(changed.start, plan.start, "The starting place stays")
        XCTAssertEqual(changed.startDay, plan.startDay, "The starting day stays")
        XCTAssertEqual(changed.amount, .finishBy(day(24)))
        let portion = try XCTUnwrap(store.today(fingerprint))
        XCTAssertEqual(portion.planRevision, changed.revision)
        XCTAssertEqual(portion.day, day(16))
        // Nine days left from 30%.
        XCTAssertEqual(engine.calls.last?.progress ?? 0, 0.3 + 0.7 / 9, accuracy: 1e-12)
        // The pace is still judged from the starting place and day, over the new ten days:
        // 10% read against 8% a day is On track; 18% or more would be Ahead.
        let status = try XCTUnwrap(planner.status(showsPace: true))
        XCTAssertEqual(status.startShare, 0.8 / 10, accuracy: 1e-12)
        XCTAssertEqual(status.pace, .onTrack)
    }

    func testAnotherDeviceADayAheadIsNotWorkedOutAgain() async throws {
        let store = ReadingPortionStore(), engine = FakeEngine()
        try setDatePlan(store)
        // The phone, in a later time zone, already worked out 16 December's stop.
        var incoming = try XCTUnwrap(store.record(fingerprint))
        incoming.today?.id = UUID()
        incoming.today?.day = day(16)
        incoming.today?.madeAt = now.addingTimeInterval(30)
        incoming.today?.from = place(0.25)
        incoming.today?.stop = place(0.46)
        store.adopt([fingerprint: incoming])
        let adopted = try XCTUnwrap(store.record(fingerprint))
        XCTAssertEqual(adopted.today?.day, day(16), "A later day wins the merge")

        let planner = makePlanner(store, engine)
        let opened = await planner.open()
        XCTAssertEqual(opened, .markedFor(day(16)))
        XCTAssertTrue(engine.calls.isEmpty, "The stop is not worked out again by itself")
        XCTAssertEqual(store.record(fingerprint), adopted, "Opening writes nothing")
        let marked = PortionLine.markedFor(day(16))
        XCTAssertEqual(marked.text, "Marked for \(day(16).shortLabel)")
        XCTAssertEqual(marked.trailing, "Refresh")
        XCTAssertNil(planner.phaseLine, "The reader's own markedFor state shows it")
        XCTAssertFalse(planner.needsPlacing, "Refresh does not work the stop out again")

        // The next day here, the phone's stop is today's anyway.
        nextDay()
        let later = makePlanner(store, engine)
        let reopened = await later.open()
        XCTAssertEqual(reopened, .current)
        XCTAssertTrue(engine.calls.isEmpty)
    }

    // MARK: Privacy

    func testNoPortionReachesTheDiagnosticsRecorder() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("LeafPortionPrivacy-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "LeafPortionPrivacy.\(UUID())"))
        let diagnostics = ReaderScrollDiagnostics.shared
        diagnostics.configure(defaults: defaults, environment: ["LEAF_SCROLL_DIAGNOSTICS": "1"], directory: root.appendingPathComponent("Diagnostics"))
        defer { diagnostics.setEnabled(false); diagnostics.clear() }
        XCTAssertTrue(diagnostics.isEnabled)

        let library = LibraryStore(root: root, seedSamples: false, metadataLoader: { _, _ in BookMetadata(title: nil, author: nil, cover: nil) })
        let portions = ReadingPortionStore(directory: ReadingPortionStore.directory(in: root))
        library.portions = portions
        let url = try XCTUnwrap(Bundle(for: type(of: self)).url(forResource: "Density.html", withExtension: nil, subdirectory: "Fixtures"))
        await library.importBooks([url])
        let book = try XCTUnwrap(library.books.last)
        let secret = PortionPlace(locator: "epubcfi(/6/2!/4/10/1:777)", progress: 0.777)
        let portion = try portions.mark(book.fingerprint, preview: preview(.finishBy(day(18)), from: place(0.2), stop: secret),
                                        basis: .plan, day: today)
        let plan = try XCTUnwrap(portions.plan(book.fingerprint))

        // Everything a sitting does with a date plan: open, read, jump, replan, pass.
        let model = ReaderModel(bookID: book.id, library: library, initialLocator: nil)
        let reading = "epubcfi(/6/2!/4/12,/1:888,/1:900)"
        model.receive(["type": "relocate", "locator": reading, "fraction": 0.888, "label": "One"])
        model.receive(["type": "readingActivity", "locator": reading])
        model.receive(["type": "readingJump"])
        nextDay()
        let planner = PortionDayPlanner(store: portions, fingerprint: book.fingerprint, engine: FakeEngine()) { [unowned self] in (self.now, self.today, self.tokyo) }
        await planner.open()
        let replanned = try XCTUnwrap(portions.today(book.fingerprint))
        try portions.markPassed(book.fingerprint, portion: replanned.id)
        XCTAssertEqual(portions.record(book.fingerprint)?.reached?.locator, "epubcfi(/6/2!/4/12/1:888)", "The sitting did reach the store")
        diagnostics.note("bridge", ["type": "check"])
        diagnostics.flush(force: true)

        let file = try XCTUnwrap(diagnostics.file)
        let recorded = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(recorded.contains("readingActivity"), "The recorder was on and saw the sitting")
        for trace in [plan.id.uuidString, portion.id.uuidString, replanned.id.uuidString, "1:777", "1:888", "0.777", "0.888",
                      "finishBy", "portion", "Portion", "reached"] {
            XCTAssertFalse(recorded.contains(trace), "The diagnostics recorder mentions \(trace)")
        }
    }

    func testNoPortionReachesAnnotationExportOrTheAppChatTools() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("LeafPortionPrivacy-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = LibraryStore(root: root, seedSamples: false, metadataLoader: { _, _ in BookMetadata(title: nil, author: nil, cover: nil) })
        let portions = ReadingPortionStore(directory: ReadingPortionStore.directory(in: root))
        library.portions = portions
        let url = try XCTUnwrap(Bundle(for: type(of: self)).url(forResource: "Density.html", withExtension: nil, subdirectory: "Fixtures"))
        await library.importBooks([url])
        let book = try XCTUnwrap(library.books.last)
        library.update(book.id) {
            $0.annotations = [BookAnnotation(text: "A kept passage", locator: "epubcfi(/6/2!/4/2/1:3)", chapter: "One", fraction: 0.1,
                                             note: "A note", createdAt: self.now)]
        }
        let secret = PortionPlace(locator: "epubcfi(/6/2!/4/10/1:777)", progress: 0.777)
        let portion = try portions.mark(book.fingerprint, preview: preview(.finishBy(day(18)), from: place(0.2), stop: secret),
                                        basis: .plan, day: today)
        portions.noteReached(book.fingerprint, place: PortionPlace(locator: "epubcfi(/6/2!/4/12/1:888)", progress: 0.888))
        let plan = try XCTUnwrap(portions.plan(book.fingerprint))
        let traces = [plan.id.uuidString, portion.id.uuidString, "1:777", "1:888", "0.777", "0.888", "finishBy", "portion", "Portion", "reached"]

        let exported = AnnotationExportReview(book: try XCTUnwrap(library.book(book.id))).document(includesNotes: true).blocks.joined(separator: "\n")
        XCTAssertTrue(exported.contains("A kept passage"), "The export has the book's passage")

        let name = "LeafPortionPrivacy.\(UUID())", defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let credentials = KeychainChatCredentials(service: "com.leafreader.tests.\(UUID())")
        let tools = AppChatTools(ChatAppData(
            catalog: ZLibraryStore(defaults: defaults, credentials: credentials, client: UITestZLibraryClient(), discoversFromLibrary: false),
            bestsellers: BestsellerStore(defaults: defaults, credentials: credentials, service: UITestBestsellerClient(), allowsAutomaticShelf: false),
            webNovels: WebNovelStore(defaults: defaults, service: UITestWebNovelClient()), library: library))
        var outputs: [String] = []
        for (tool, arguments) in [("list_library", [String: Any]()), ("list_library", ["status": "reading"]), ("search_saved", [:])] {
            let result = try await tools.run(tool, arguments, sharePassages: true, activity: nil)
            outputs.append(try XCTUnwrap(result?.output, tool))
        }
        XCTAssertTrue(outputs[0].contains(book.title), "list_library lists the book")

        for (name, text) in [("Annotation export", exported)] + outputs.map({ ("App chat tools", $0) }) {
            for trace in traces { XCTAssertFalse(text.contains(trace), "\(name) mentions \(trace)") }
        }
    }
}
