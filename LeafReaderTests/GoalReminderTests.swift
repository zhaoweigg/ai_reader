import Combine
import XCTest
@testable import LeafReader

/// Set reading goal, the reminder (G-2b), proof P5: at most seven pending, never refilled while Leaf
/// is away, gives every quiet rule with no background work. A recording centre stands in for the
/// system's, and the clock and calendar are injected.
@MainActor final class GoalReminderTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        calendar.firstWeekday = 2
        return calendar
    }()
    private var clock = Date()
    private var center: RecordingNotificationCenter!
    private var goals: FakeGoals!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        center = RecordingNotificationCenter(answer: .allowed, status: .allowed)
        goals = FakeGoals(calendar: calendar)
        let suite = "GoalReminderTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
    }

    private func at(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 10, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    /// A reminder in front, wired to the fake goal store, with a 2027 goal of 12 and the setting saved.
    private func make(on: Bool = true, weekdays: [Int] = [2, 3, 4, 5, 6], hour: Int = 20, minute: Int = 30,
                      front: Bool = true) async -> GoalReminder {
        let reminder = GoalReminder(center: center, defaults: defaults, calendar: calendar, now: { [unowned self] in clock })
        reminder.attach(goals: goals, library: { [] })
        if front { reminder.cameToFront() }
        reminder.save(GoalReminderSetting(goal: "2027#0", on: on, hour: hour, minute: minute, weekdays: weekdays))
        await reminder.settle()
        return reminder
    }

    private func pendingDays() async -> [String] { await center.pending().map(\.day.reminderKey) }

    func testOneRequestForEachOfTheNextSevenChosenDays() async {
        clock = at(2027, 2, 8)   // a Monday
        _ = await make()
        let pending = await center.pending()
        XCTAssertEqual(pending.map(\.day.reminderKey), ["2027-02-08", "2027-02-09", "2027-02-10", "2027-02-11", "2027-02-12", "2027-02-15", "2027-02-16"])
        XCTAssertTrue(pending.allSatisfy { $0.hour == 20 && $0.minute == 30 })
        XCTAssertEqual(Set(pending.map(\.id)).count, 7, "one per day")
    }

    func testTheWordsCarryNoStatusNumberOrTitle() async {
        clock = at(2027, 6, 20)
        goals.counted = 4
        _ = await make(weekdays: Array(1...7))
        let pending = await center.pending()
        XCTAssertFalse(pending.isEmpty)
        for request in pending {
            XCTAssertEqual(request.title, "Leaf")
            XCTAssertEqual(request.body, "A little room to read.")
            XCTAssertNil(request.body.rangeOfCharacter(from: .decimalDigits))
        }
        let probe = await center.probeLines()
        XCTAssertTrue(probe.allSatisfy { $0.contains("sound none") && $0.contains("badge none") })
    }

    func testNoneOnADayAlreadyRead() async {
        clock = at(2027, 2, 8, 9)
        let reminder = await make()
        reminder.noteReading(at: at(2027, 2, 8, 9, 5))
        let afterReading = await pendingDays()
        XCTAssertEqual(afterReading.first, "2027-02-09", "reading removes today's request")
        reminder.cameToFront()
        await reminder.settle()
        let afterRefresh = await pendingDays()
        XCTAssertEqual(afterRefresh.first, "2027-02-09", "and opening Leaf again does not put it back")
        XCTAssertEqual(afterRefresh.count, 7)
    }

    func testReadingAcrossMidnightSkipsTheNewDay() async {
        clock = at(2027, 2, 8, 23, 50)
        let reminder = await make()
        reminder.noteReading(at: at(2027, 2, 8, 23, 55))
        // Listening goes on past midnight: the spoken passage at 00:03 reaches the hook before any stamp guard.
        clock = at(2027, 2, 9, 0, 3)
        reminder.noteReading(at: clock)
        let days = await pendingDays()
        XCTAssertFalse(days.contains("2027-02-09"))
        XCTAssertFalse(days.contains("2027-02-08"))
        XCTAssertEqual(defaults.string(forKey: GoalReminder.Keys.lastReadDay), "2027-02-09")
    }

    func testMetByALocalFinishRemovesAllAndSwitchesOffForGood() async {
        clock = at(2027, 6, 20)
        goals.counted = 11
        let reminder = await make()
        let before = await center.pending()
        XCTAssertEqual(before.count, 7)
        goals.counted = 12
        goals.send()
        await reminder.settle()
        let afterMet = await center.pending()
        XCTAssertTrue(afterMet.isEmpty)
        XCTAssertEqual(reminder.setting?.on, false)
        XCTAssertFalse(reminder.canRemind("2027#0"))
        // A correction takes the count back under the goal: the reminder stays off.
        goals.counted = 11
        goals.send()
        reminder.cameToFront()
        await reminder.settle()
        let afterCorrection = await center.pending()
        XCTAssertTrue(afterCorrection.isEmpty)
        XCTAssertEqual(reminder.setting?.on, false)
    }

    func testMetBySyncWhileLeafRunsInTheBackground() async {
        clock = at(2027, 6, 20)
        goals.counted = 11
        let reminder = await make()
        reminder.wentToBack()
        goals.counted = 13   // a merged sync result
        goals.send()
        await reminder.settle()
        let pending = await center.pending()
        XCTAssertTrue(pending.isEmpty)
        XCTAssertEqual(reminder.setting?.on, false)
    }

    func testErasedOrYearOverEndsIt() async {
        clock = at(2027, 6, 20)
        let reminder = await make()
        goals.exists = false
        goals.send()
        await reminder.settle()
        let erased = await center.pending()
        XCTAssertTrue(erased.isEmpty)
        XCTAssertEqual(reminder.setting?.on, false)

        goals.exists = true
        reminder.save(GoalReminderSetting(goal: "2027#0", on: true))
        await reminder.settle()
        let again = await center.pending()
        XCTAssertFalse(again.isEmpty)
        clock = at(2028, 1, 1, 8)
        goals.phase = .closed
        goals.send()
        await reminder.settle()
        let closed = await center.pending()
        XCTAssertTrue(closed.isEmpty)
        XCTAssertEqual(reminder.setting?.on, false)
    }

    func testANewGenerationIsAnotherGoal() async {
        clock = at(2027, 6, 20)
        let reminder = await make()
        goals.generation = 1   // erased, and set again
        goals.send()
        await reminder.settle()
        let pending = await center.pending()
        XCTAssertTrue(pending.isEmpty)
        XCTAssertEqual(reminder.setting(for: "2027#1").on, false, "a new goal starts with the reminder off")
    }

    func testNothingBeforeTheYearBeginsOrAfterItEnds() async {
        clock = at(2026, 12, 28)
        goals.phase = .upcoming
        _ = await make(weekdays: Array(1...7))
        let december = await pendingDays()
        XCTAssertEqual(december.first, "2027-01-01")
        XCTAssertEqual(december.count, 7)

        center = RecordingNotificationCenter(answer: .allowed, status: .allowed)
        clock = at(2027, 12, 29)
        goals.phase = .open
        _ = await make(weekdays: Array(1...7))
        let yearEnd = await pendingDays()
        XCTAssertEqual(yearEnd, ["2027-12-29", "2027-12-30", "2027-12-31"])
    }

    func testSevenThenNothingUntilLeafOpensWithNoCatchUp() async {
        clock = at(2027, 2, 8)
        let reminder = await make()
        reminder.wentToBack()
        // Three weeks pass with Leaf closed.
        clock = at(2027, 3, 1, 9)
        center.deliver(until: clock, calendar: calendar)
        XCTAssertEqual(center.delivered.count, 7)
        let empty = await center.pending()
        XCTAssertTrue(empty.isEmpty, "nothing was refilled while Leaf was away")

        reminder.cameToFront()
        await reminder.settle()
        XCTAssertTrue(center.delivered.isEmpty, "opening Leaf clears what was delivered")
        let resumed = await center.pending()
        XCTAssertEqual(resumed.first?.day.reminderKey, "2027-03-01", "the next chosen time, today at 20:30")
        XCTAssertTrue(resumed.allSatisfy { $0.day >= LocalDay(year: 2027, month: 3, day: 1) }, "no catch-up")
    }

    func testNothingIsAddedWhileLeafIsAway() async {
        clock = at(2027, 2, 8)
        let reminder = await make(front: false)
        let pending = await center.pending()
        XCTAssertTrue(pending.isEmpty)
        reminder.cameToFront()
        await reminder.settle()
        let front = await center.pending()
        XCTAssertEqual(front.count, 7)
    }

    func testPastTimeTodayIsNotScheduled() async {
        clock = at(2027, 2, 8, 21)
        _ = await make()
        let days = await pendingDays()
        XCTAssertEqual(days.first, "2027-02-09")
    }

    func testAClockOrZoneChangeMakesNoDoubleAndNoMakeUp() async {
        clock = at(2027, 2, 8)
        let reminder = await make()
        let adds = center.adds
        NotificationCenter.default.post(name: .NSSystemTimeZoneDidChange, object: nil)
        NotificationCenter.default.post(name: UIApplication.significantTimeChangeNotification, object: nil)
        try? await Task.sleep(for: .milliseconds(50))
        await reminder.settle()
        XCTAssertEqual(center.adds, adds, "the same days are already pending")
        // The clock jumps two days forward: nothing for the days it skipped.
        clock = at(2027, 2, 10, 21)
        reminder.refresh()
        await reminder.settle()
        let days = await pendingDays()
        XCTAssertEqual(Set(days).count, days.count)
        XCTAssertEqual(days.first, "2027-02-11")
        XCTAssertLessThanOrEqual(days.count, 7)
    }

    func testAZoneChangeKeepsOnePerDay() async {
        clock = at(2027, 2, 8)
        _ = await make()
        var tokyo = calendar
        tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let reminder = GoalReminder(center: center, defaults: defaults, calendar: tokyo, now: { [unowned self] in clock })
        reminder.attach(goals: goals, library: { [] })
        reminder.cameToFront()
        await reminder.settle()
        let days = await pendingDays()
        XCTAssertEqual(Set(days).count, days.count)
        XCTAssertLessThanOrEqual(days.count, 7)
    }

    func testGoingBehindChangesNothing() async {
        clock = at(2027, 6, 20)
        goals.counted = 6
        let reminder = await make()
        let adds = center.adds, removals = center.removals
        goals.counted = 4   // a book taken off: now Behind
        goals.send()
        await reminder.settle()
        XCTAssertEqual(center.adds, adds)
        XCTAssertEqual(center.removals, removals)
    }

    func testEditingReplacesAndSwitchingOffRemoves() async {
        clock = at(2027, 2, 8)
        let reminder = await make()
        reminder.save(GoalReminderSetting(goal: "2027#0", on: true, hour: 7, minute: 15, weekdays: [1, 7]))
        await reminder.settle()
        let edited = await center.pending()
        XCTAssertEqual(edited.map(\.day.reminderKey), ["2027-02-13", "2027-02-14", "2027-02-20", "2027-02-21", "2027-02-27", "2027-02-28", "2027-03-06"])
        XCTAssertTrue(edited.allSatisfy { $0.hour == 7 && $0.minute == 15 })
        reminder.save(GoalReminderSetting(goal: "2027#0", on: false, hour: 7, minute: 15, weekdays: [1, 7]))
        await reminder.settle()
        let off = await center.pending()
        XCTAssertTrue(off.isEmpty)
    }

    func testAnUnsavedDraftSchedulesNothing() async {
        clock = at(2027, 2, 8)
        let reminder = GoalReminder(center: center, defaults: defaults, calendar: calendar, now: { [unowned self] in clock })
        reminder.attach(goals: goals, library: { [] })
        reminder.cameToFront()
        var draft = reminder.setting(for: "2027#0")
        XCTAssertFalse(draft.on)
        draft.on = true   // switched on in the Reminder screen, then Cancel
        await reminder.settle()
        let pending = await center.pending()
        XCTAssertTrue(pending.isEmpty)
        XCTAssertNil(defaults.data(forKey: GoalReminder.Keys.setting))
    }

    func testPermissionIsAskedOnceAndADeclineKeepsItOff() async {
        center = RecordingNotificationCenter(answer: .denied)
        let reminder = GoalReminder(center: center, defaults: defaults, calendar: calendar, now: { [unowned self] in clock })
        let first = await reminder.askToTurnOn()
        let second = await reminder.askToTurnOn()
        XCTAssertFalse(first)
        XCTAssertFalse(second)
        XCTAssertEqual(center.asks, 1)
        XCTAssertEqual(reminder.permission, .denied)

        center = RecordingNotificationCenter(answer: .allowed)
        let allowing = GoalReminder(center: center, defaults: defaults, calendar: calendar, now: { [unowned self] in clock })
        let allowed = await allowing.askToTurnOn()
        XCTAssertTrue(allowed)
    }

    func testTheSettingIsKeptOnThisDeviceAcrossLaunches() async {
        clock = at(2027, 2, 8)
        let reminder = await make(hour: 6, minute: 45)
        reminder.noteReading(at: clock)
        let relaunched = GoalReminder(center: center, defaults: defaults, calendar: calendar, now: { [unowned self] in clock })
        XCTAssertEqual(relaunched.setting, GoalReminderSetting(goal: "2027#0", on: true, hour: 6, minute: 45, weekdays: [2, 3, 4, 5, 6]))
        relaunched.attach(goals: goals, library: { [] })
        relaunched.cameToFront()
        await relaunched.settle()
        let days = await pendingDays()
        XCTAssertEqual(days.first, "2027-02-09", "the last-read day is kept too")
        XCTAssertFalse(SyncedSettings.keys.contains(GoalReminder.Keys.setting))
        XCTAssertFalse(SyncedSettings.keys.contains(GoalReminder.Keys.lastReadDay))
    }

    func testOneReminderForAllOfLeaf() async {
        clock = at(2027, 2, 8)
        let reminder = await make()
        // Saving another goal's reminder switched off leaves this one as it is.
        reminder.save(GoalReminderSetting(goal: "2028#0", on: false))
        XCTAssertEqual(reminder.setting?.goal, "2027#0")
        XCTAssertEqual(reminder.setting?.on, true)
    }

    /// Through the Library's own hook, as the app wires it: the second report comes inside the
    /// 20 s last-read guard, across midnight, and still skips the new day.
    func testTheLibraryHookReachesTheReminderBeforeTheStampGuard() async throws {
        let root = try temporaryFolder()
        var book = Book(id: UUID(), title: "Night Ferry", author: "A", fileName: "n.epub", format: .epub, fingerprint: "fp-night")
        book.lastOpenedAt = Date()
        try LibraryDisk(root: root).save([book])
        try Data().write(to: root.appendingPathComponent(".continue-reading-v1"))
        let library = LibraryStore(root: root, seedSamples: false)
        clock = at(2027, 2, 8, 23, 59)
        let reminder = await make()
        library.onReading = { [unowned self, weak reminder] _ in reminder?.noteReading(at: clock) }
        library.noteReading(book.id, at: 0.2, atEnd: false)
        clock = at(2027, 2, 9, 0, 1)
        library.noteReading(book.id, at: 0.21, atEnd: false)   // within 20 s of the stamp just saved
        let days = await pendingDays()
        XCTAssertFalse(days.contains("2027-02-09"), days.joined(separator: ","))
        XCTAssertEqual(days.first, "2027-02-10")
    }

    func testATapIsCounted() {
        let reminder = GoalReminder(center: center, defaults: defaults, calendar: calendar, now: { [unowned self] in clock })
        center.onTap?()
        XCTAssertEqual(reminder.taps, 1)
    }
}

/// A goal store that answers only what the reminder asks: one goal for 2027.
@MainActor final class FakeGoals: ReadingGoalQuerying {
    var exists = true
    var generation = 0
    var target = 12
    var counted = 3
    var phase = GoalPhase.open
    let calendar: Calendar
    private let subject = PassthroughSubject<Void, Never>()
    init(calendar: Calendar) { self.calendar = calendar }
    func send() { subject.send() }

    var isAvailable: Bool { true }
    var changes: AnyPublisher<Void, Never> { subject.eraseToAnyPublisher() }
    var today: LocalDay { LocalDay(Date(), calendar: calendar) }
    var syncState: GoalSyncState { .off }
    var years: [Int] { exists ? [2027] : [] }
    func summary(year: Int, library: [Book]) -> BooksGoalSummary? {
        guard exists, year == 2027 else { return nil }
        let books = (0..<counted).map { CountedBook(book: "b\($0)", title: "Book \($0)", author: "", day: LocalDay(year: 2027, month: 1, day: 1 + $0),
                                                     kind: .byReading, uncertain: false) }
        return BooksGoalSummary(year: 2027, generation: generation, target: target, paceStart: LocalDay(year: 2027, month: 1, day: 1),
                                phase: phase, counted: books, waiting: [], countedBeforeStart: 0)
    }
    func candidates(year: Int, library: [Book]) -> [FinishCandidate] { [] }
    func setGoal(year: Int, target: Int, count: [FinishCandidate], leaveOut: [FinishCandidate]) throws {}
    func setTarget(year: Int, _ target: Int) throws {}
    func takeOff(year: Int, book: String) throws -> GoalUndo { GoalUndo(year: year, generation: generation, book: book) }
    func undo(_ change: GoalUndo) throws {}
    func count(_ candidate: FinishCandidate, year: Int) throws {}
    func leaveOut(_ candidate: FinishCandidate, year: Int) throws {}
    func erase(year: Int) throws {}
}
