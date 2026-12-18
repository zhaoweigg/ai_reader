import Combine
import XCTest
@testable import LeafReader

/// Reading statistics, RS-1: the store's files, its gates, the counting rule and the queries.
@MainActor
final class ReadingHistoryTests: XCTestCase {
    private let ferry = "a1".padding(toLength: 64, withPad: "a1", startingAt: 0)
    private let chengnan = "b2".padding(toLength: 64, withPad: "b2", startingAt: 0)
    private let other = "c3".padding(toLength: 64, withPad: "c3", startingAt: 0)
    private let pacific = TimeZone(identifier: "America/Los_Angeles")!

    private var mondayFirst: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = pacific
        calendar.firstWeekday = 2
        return calendar
    }
    private func date(_ day: Int, _ hour: Int = 12, _ minute: Int = 0, month: Int = 12) -> Date {
        mondayFirst.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }
    private func day(_ day: Int, month: Int = 12) -> LocalDay { LocalDay(year: 2026, month: month, day: day) }

    private func store(_ directory: URL?, now: Date? = nil) -> ReadingHistoryStore {
        let fixed = now ?? date(13, 20)
        return ReadingHistoryStore(directory: directory, calendar: mondayFirst, now: { fixed })
    }
    private func historyDirectory() throws -> URL {
        ReadingHistoryStore.directory(in: try temporaryFolder("LeafHistoryTests"))
    }
    private func fixture(_ store: ReadingHistoryStore, tokens: Bool = true) {
        let records = UITestHistoryFixture.week(nightFerry: ferry, chengnan: chengnan, install: store.install,
                                                calendar: mondayFirst, tokens: tokens)
        store.seed(settings: records.settings, cards: records.cards, spans: records.spans,
                   questions: records.questions, recaps: records.recaps)
    }
    private func span(_ book: String, _ mode: HistoryMode = .read, day date: Int = 13, month: Int = 12, seconds: Double = 600,
                      askLeaf: Double = 0, quiet: [QuietInterval] = [], lastPage: LastPage? = nil, end: SpanEnd = .closed,
                      install: UUID = UUID()) -> ReadingSpan {
        let start = self.date(date, 9, month: month)
        return ReadingSpan(id: UUID(), sitting: UUID(), book: book, mode: mode, install: install, start: start,
                           day: day(date, month: month), utcOffset: pacific.secondsFromGMT(for: start), seconds: seconds,
                           askLeafSeconds: askLeaf, turns: 5, quiet: quiet, lastPage: lastPage,
                           from: HistoryPlace(progress: 0.1, locator: "epubcfi(/6/4!/4/2/1:0)", page: nil),
                           to: HistoryPlace(progress: 0.2, locator: nil, page: nil), end: end)
    }
    private func question(_ book: String?, day date: Int = 13, asked: QuestionRecord.Asked = .ownWords) -> QuestionRecord {
        QuestionRecord(id: UUID(), install: UUID(), day: day(date), book: book, entry: book == nil ? .library : .reader,
                       progress: book == nil ? nil : 40, asked: asked, dictated: false, outcome: nil, tools: [:], attempts: [])
    }
    private func card(_ book: String, title: String = "A Book") -> HistoryBookCard {
        HistoryBookCard(fingerprint: book, title: title, author: "An Author", format: .epub, language: nil,
                        firstRecorded: day(13), startedHere: true)
    }
    private func files(_ directory: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).sorted()
    }
    private func isExcludedFromBackup(_ url: URL) throws -> Bool {
        var url = url
        url.removeAllCachedResourceValues()
        return try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true
    }
    /// Every kind of record for `book`, written through the store.
    private func recordEverything(_ store: ReadingHistoryStore, book: String) {
        store.noteBook(card(book))
        store.close(span(book), epoch: store.epoch)
        _ = store.beginQuestion(question(book))
        store.noteRecap(book: book, day: day(13), epoch: store.epoch)
        store.logFinish(book: book, kind: .byHand, at: date(13, 21), zone: pacific)
    }

    // MARK: Store

    func testFilesLiveInApplicationSupportAndInTheBackupExceptTheInstallID() throws {
        let production = ReadingHistoryStore.directory()
        XCTAssertEqual(production.lastPathComponent, "ReadingHistory")
        XCTAssertEqual(production.deletingLastPathComponent(),
                       FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0])
        XCTAssertFalse(production.path.contains("/Documents/"))
        XCTAssertEqual(ReadingHistoryStore.protection, .completeUnlessOpen)
        XCTAssertTrue(ReadingHistoryStore.writeOptions.contains(.atomic))
        XCTAssertTrue(ReadingHistoryStore.writeOptions.contains(.completeFileProtectionUnlessOpen))

        let directory = try historyDirectory()
        let history = store(directory)
        history.setEnabled(true)
        recordEverything(history, book: ferry)
        XCTAssertEqual(files(directory), ["Device", "books.json", "finishes.json", "questions-2026-12.json", "spans-2026-12.json", "state.json"])
        XCTAssertFalse(try isExcludedFromBackup(directory), "The history is in the device backup")
        for name in files(directory) where name.hasSuffix(".json") {
            XCTAssertFalse(try isExcludedFromBackup(directory.appendingPathComponent(name)), name)
            let text = try String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8)
            XCTAssertTrue(text.hasPrefix(#"{"schema":1,"#), "\(name) starts with its schema: \(text.prefix(30))")
        }
        let device = directory.appendingPathComponent("Device", isDirectory: true)
        XCTAssertTrue(try isExcludedFromBackup(device), "The install ID stays out of the backup")
        XCTAssertTrue(FileManager.default.fileExists(atPath: device.appendingPathComponent("install.json").path))
    }

    func testRecordsRoundTripThroughTheFiles() throws {
        let directory = try historyDirectory()
        let history = store(directory)
        history.setEnabled(true)
        history.setLeftOut(other, true)
        recordEverything(history, book: ferry)
        let asked = question(nil)
        XCTAssertTrue(history.beginQuestion(asked))
        history.updateQuestion(asked.id, epoch: history.epoch) { record in
            record.outcome = .answered
            record.tools = ["search_book": 2]
            record.attempts = [.init(provider: "claude", model: "m", seconds: 3, requests: 2, reported: 1, input: 900, output: nil)]
        }

        let reopened = store(directory)
        XCTAssertTrue(reopened.isAvailable)
        XCTAssertEqual(reopened.settings, history.settings)
        XCTAssertEqual(reopened.install, history.install)
        XCTAssertEqual(reopened.cards, history.cards)
        XCTAssertEqual(reopened.spans, history.spans)
        XCTAssertEqual(Set(reopened.questions.map(\.id)), Set(history.questions.map(\.id)))
        XCTAssertEqual(reopened.questions.first { $0.id == asked.id }, history.questions.first { $0.id == asked.id })
        XCTAssertEqual(reopened.recaps, history.recaps)
        XCTAssertEqual(reopened.finishes, history.finishes)
        XCTAssertEqual(reopened.settings.leftOut, [other])
        XCTAssertEqual(reopened.settings.since, day(13))
    }

    func testRecordingDaysKeepPartialDaysAndZeroDaysAcrossPauseAndRelaunch() throws {
        let directory = try historyDirectory()
        var now = date(7)
        let history = ReadingHistoryStore(directory: directory, calendar: mondayFirst, now: { now })
        history.setEnabled(true)
        now = date(8)
        history.setPaused(true)
        now = date(10)
        let reopened = ReadingHistoryStore(directory: directory, calendar: mondayFirst, now: { now })
        XCTAssertEqual(reopened.settings.gaps, [HistoryGap(from: day(8), to: nil)])
        let days = (6...13).map { day($0) }
        XCTAssertEqual(reopened.recordingDays(among: days), [day(7), day(8)])
        reopened.setPaused(false)
        XCTAssertEqual(reopened.settings.gaps, [HistoryGap(from: day(8), to: day(10))])
        XCTAssertEqual(reopened.recordingDays(among: days), [7, 8, 10, 11, 12, 13].map { day($0) })
        XCTAssertEqual(reopened.week(containing: day(10), rule: HistoryRule()).total, 0)
    }

    func testRecordingDaysTrackDisablingAcrossPause() {
        var now = date(7)
        let history = ReadingHistoryStore(calendar: mondayFirst, now: { now })
        history.setEnabled(true)
        now = date(8)
        history.setEnabled(false)
        now = date(9)
        history.setPaused(true)
        now = date(10)
        history.answerOffer(keep: true)
        now = date(11)
        history.setPaused(false)
        XCTAssertEqual(history.settings.gaps, [HistoryGap(from: day(8), to: day(11))])
        XCTAssertEqual(history.recordingDays(among: (7...13).map { day($0) }), [7, 8, 11, 12, 13].map { day($0) })
    }

    func testGapRetentionKeepsBothPreviousCalendarWeeksLateInTheCurrentWeek() {
        var now = date(1)
        let history = ReadingHistoryStore(calendar: mondayFirst, now: { now })
        history.setEnabled(true)
        now = date(3)
        history.setPaused(true)
        now = date(5)
        history.setPaused(false)
        now = date(6)
        history.setPaused(true)
        now = date(7)
        history.setPaused(false)
        now = date(8)
        history.setPaused(true)
        now = date(11)
        history.setPaused(false)

        // On Sunday the older full week starts on the 7th. The gap closed on the
        // 11th still makes two of its days unknown, even though it closed 16 days ago.
        now = date(27)
        history.setLeftOut(ferry, true)
        XCTAssertEqual(history.settings.gaps, [HistoryGap(from: day(6), to: day(7)), HistoryGap(from: day(8), to: day(11))])
        XCTAssertEqual(history.recordingDays(among: (7...13).map { day($0) }), [7, 8, 11, 12, 13].map { day($0) })

        now = date(28)
        history.setLeftOut(ferry, false)
        XCTAssertEqual(history.settings.gaps, [])
    }

    func testClearAllResetsRecordingDaysWhileHistoryIsPaused() throws {
        var now = date(7)
        let history = ReadingHistoryStore(calendar: mondayFirst, now: { now })
        history.setEnabled(true)
        now = date(8)
        history.setPaused(true)
        now = date(9)
        try history.clearAll()
        XCTAssertEqual(history.settings.gaps, [])
        let days = (7...13).map { day($0) }
        XCTAssertEqual(history.recordingDays(among: days), [day(9)])
        now = date(12)
        history.setPaused(false)
        XCTAssertEqual(history.recordingDays(among: days), [9, 12, 13].map { day($0) })
    }

    func testEnablingForTheFirstTimeWhilePausedHasNoRecordedFirstDay() {
        var now = date(7)
        let history = ReadingHistoryStore(calendar: mondayFirst, now: { now })
        history.setPaused(true)
        history.setEnabled(true)
        let days = (7...13).map { day($0) }
        XCTAssertEqual(history.recordingDays(among: days), [])
        now = date(10)
        history.setPaused(false)
        XCTAssertEqual(history.recordingDays(among: days), [10, 11, 12, 13].map { day($0) })
    }

    func testStateWrittenBy174StillReadsWithoutGaps() throws {
        let directory = try historyDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("state.json")
        // state.json generated by ReadingHistoryStore at 98ead93 (Leaf 1.74.0).
        let state = Data(#"{"schema":1,"settings":{"enabled":true,"epoch":0,"leftOut":["left-out-book"],"offerAnswered":true,"paused":false,"since":{"day":7,"year":2026,"month":12}}}"#.utf8)
        try state.write(to: file)
        let reopened = store(directory)
        XCTAssertTrue(reopened.isAvailable)
        XCTAssertEqual(reopened.settings, HistorySettings(enabled: true, offerAnswered: true, leftOut: ["left-out-book"], since: day(7)))
        XCTAssertEqual(reopened.recordingDays(among: [day(6), day(7), day(8)]), [day(7), day(8)])
        XCTAssertEqual(try Data(contentsOf: file), state)
    }

    func testSpansAndQuestionsAreFiledByTheMonthOfTheirDay() throws {
        let directory = try historyDirectory()
        let history = store(directory)
        history.setEnabled(true)
        // A span that started at 23:58 on 30 November keeps that day for good.
        history.close(span(ferry, day: 30, month: 11), epoch: history.epoch)
        history.close(span(ferry, day: 1), epoch: history.epoch)
        XCTAssertTrue(history.beginQuestion(QuestionRecord(id: UUID(), install: UUID(), day: day(30, month: 11), book: ferry, entry: .reader,
                                                           progress: 10, asked: .explain, dictated: false, outcome: nil, tools: [:], attempts: [])))
        history.noteRecap(book: nil, day: day(2), epoch: history.epoch)
        XCTAssertEqual(files(directory).filter { $0.hasPrefix("spans-") || $0.hasPrefix("questions-") },
                       ["questions-2026-11.json", "questions-2026-12.json", "spans-2026-11.json", "spans-2026-12.json"])
        let reopened = store(directory)
        XCTAssertEqual(reopened.spans.map(\.day).sorted(), [day(30, month: 11), day(1)])
    }

    func testAnOpenSpanLeftByACrashIsFiledAsClosedAtLaunch() throws {
        let directory = try historyDirectory()
        let history = store(directory)
        history.setEnabled(true)
        var open = span(ferry, seconds: 240, end: .closed)
        history.checkpoint(open, epoch: history.epoch)
        XCTAssertTrue(files(directory).contains("open.json"))
        XCTAssertTrue(history.spans.isEmpty, "A checkpoint is not a closed span")
        open.seconds = 300
        history.checkpoint(open, epoch: history.epoch)

        let relaunched = store(directory)
        XCTAssertEqual(relaunched.spans.count, 1)
        XCTAssertEqual(relaunched.spans.first?.id, open.id)
        XCTAssertEqual(relaunched.spans.first?.seconds, 300, "The latest checkpoint replaced the first")
        XCTAssertEqual(relaunched.spans.first?.end, .unknown)
        XCTAssertFalse(files(directory).contains("open.json"))
        XCTAssertEqual(store(directory).spans.count, 1, "Filed once")

        // Closing removes the open span; one left from before a clear is dropped, not filed.
        relaunched.checkpoint(span(other), epoch: relaunched.epoch)
        relaunched.close(span(other), epoch: relaunched.epoch)
        XCTAssertFalse(files(directory).contains("open.json"))
        relaunched.checkpoint(span(other), epoch: relaunched.epoch)
        try relaunched.clear(book: ferry)
        XCTAssertTrue(files(directory).contains("open.json"), "Another book's open span stays on disk")
        let afterClear = store(directory)
        XCTAssertEqual(afterClear.spans.count, 1, "The open span from before the clear is not filed")
        XCTAssertFalse(files(directory).contains("open.json"))
    }

    func testAFileFromANewerLeafMakesTheStoreUnavailableAndIsLeftAlone() throws {
        let directory = try historyDirectory()
        let history = store(directory)
        history.setEnabled(true)
        history.close(span(ferry), epoch: history.epoch)
        let newer = Data(#"{"schema":2,"spans":[]}"#.utf8)
        let file = directory.appendingPathComponent("spans-2026-12.json")
        try newer.write(to: file)
        let before = try files(directory).map { try Data(contentsOf: directory.appendingPathComponent($0)) }

        let opened = store(directory)
        XCTAssertFalse(opened.isAvailable)
        XCTAssertTrue(opened.isNewer)
        XCTAssertFalse(opened.records(ferry))
        XCTAssertFalse(opened.settings.enabled, "Reads nothing")
        opened.setEnabled(true)
        opened.close(span(ferry), epoch: opened.epoch)
        XCTAssertFalse(opened.beginQuestion(question(ferry)))
        XCTAssertThrowsError(try opened.clearAll())
        XCTAssertEqual(try files(directory).map { try Data(contentsOf: directory.appendingPathComponent($0)) }, before)
        opened.reload()
        XCTAssertFalse(opened.isAvailable, "Still newer after a reload")
    }

    func testAFileThatCannotBeReadIsNeverOverwritten() async throws {
        let directory = try historyDirectory()
        let history = store(directory)
        history.setEnabled(true)
        history.close(span(ferry), epoch: history.epoch)
        let file = directory.appendingPathComponent("spans-2026-12.json")
        let saved = try Data(contentsOf: file)
        // As when the phone is locked: the file is there but cannot be opened.
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path) }

        let locked = store(directory)
        XCTAssertFalse(locked.isAvailable)
        XCTAssertFalse(locked.isNewer)
        XCTAssertFalse(locked.records(ferry))
        locked.close(span(ferry), epoch: locked.epoch)
        locked.setPaused(true)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        XCTAssertEqual(try Data(contentsOf: file), saved)
        // When protected data opens it reads everything again.
        NotificationCenter.default.post(name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)
        try await eventually { locked.isAvailable }
        XCTAssertEqual(locked.spans, history.spans)
        XCTAssertTrue(locked.settings.enabled)
    }

    func testADamagedFileIsSetAsideNotReplaced() throws {
        let directory = try historyDirectory()
        let history = store(directory)
        history.setEnabled(true)
        history.close(span(ferry), epoch: history.epoch)
        let damaged = Data("not json".utf8)
        try damaged.write(to: directory.appendingPathComponent("spans-2026-11.json"))
        let opened = store(directory)
        XCTAssertTrue(opened.isAvailable)
        XCTAssertEqual(opened.spans.count, 1)
        let aside = directory.appendingPathComponent("Unreadable", isDirectory: true)
        let kept = files(aside)
        XCTAssertEqual(kept.count, 1)
        XCTAssertEqual(try Data(contentsOf: aside.appendingPathComponent(kept[0])), damaged)
    }

    func testUnknownValuesAndKeysFromANewerLeafStillRead() throws {
        let directory = try historyDirectory()
        let history = store(directory)
        history.setEnabled(true)
        history.close(span(ferry), epoch: history.epoch)
        XCTAssertTrue(history.beginQuestion(question(ferry)))
        history.logFinish(book: ferry, kind: .byReading, at: date(13), zone: pacific)
        func rewrite(_ name: String, _ change: (String) -> String) throws {
            let url = directory.appendingPathComponent(name)
            try Data(change(try String(contentsOf: url, encoding: .utf8)).utf8).write(to: url)
        }
        try rewrite("spans-2026-12.json") { $0.replacingOccurrences(of: #""end":"closed""#, with: #""end":"teleported","later":7"#) }
        try rewrite("questions-2026-12.json") {
            $0.replacingOccurrences(of: #""asked":"ownWords""#, with: #""asked":"hummed""#)
              .replacingOccurrences(of: #""entry":"reader""#, with: #""entry":"watch""#)
        }
        try rewrite("finishes.json") { $0.replacingOccurrences(of: #""kind":"byReading""#, with: #""kind":"byOsmosis""#) }
        // A span in a mode this Leaf does not know is skipped, not the whole month.
        try rewrite("spans-2026-12.json") { text in
            let extra = #"{"id":"00000000-0000-0000-0000-000000000001","mode":"dreamed"}"#
            return text.replacingOccurrences(of: #""spans":["#, with: #""spans":[\#(extra),"#)
        }
        let reopened = store(directory)
        XCTAssertTrue(reopened.isAvailable)
        XCTAssertEqual(reopened.spans.map(\.end), [.unknown])
        XCTAssertEqual(reopened.questions.map(\.asked), [.other])
        XCTAssertEqual(reopened.questions.map(\.entry), [.other])
        XCTAssertEqual(reopened.finishes.map(\.kind), [.unknown])
    }

    func testFinishesKeepTheDayWhereTheyHappened() throws {
        let history = store(nil)
        history.setEnabled(true)
        let at = ISO8601DateFormatter().date(from: "2026-12-14T07:30:00Z")!
        history.logFinish(book: ferry, kind: .byHand, at: at, zone: TimeZone(identifier: "Asia/Tokyo")!)
        history.logFinish(book: ferry, kind: .undone, at: at, zone: pacific)
        XCTAssertEqual(history.finishes.map(\.day), [day(14), day(13)])
        XCTAssertEqual(history.finishes.map(\.utcOffset), [9 * 3600, -8 * 3600])
        XCTAssertEqual(history.finishes.map(\.kind), [.byHand, .undone])
        XCTAssertEqual(Set(history.finishes.map(\.install)), [history.install])
    }

    // MARK: Gates

    func testOffPausedAndLeftOutWriteNothing() throws {
        let directory = try historyDirectory()
        let history = store(directory)
        XCTAssertFalse(history.records(ferry))
        XCTAssertFalse(history.records(nil))
        recordEverything(history, book: ferry)
        history.checkpoint(span(ferry), epoch: history.epoch)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path), "Off: not even the folder is made")
        XCTAssertFalse(history.hasHistory(book: ferry))

        history.answerOffer(keep: false)
        XCTAssertTrue(history.settings.offerAnswered)
        XCTAssertFalse(history.records(ferry), "Not now keeps it off")
        history.answerOffer(keep: true)
        XCTAssertTrue(history.records(ferry))
        XCTAssertEqual(history.settings.since, day(13))

        history.setPaused(true)
        XCTAssertFalse(history.records(ferry))
        recordEverything(history, book: ferry)
        XCTAssertFalse(history.hasHistory(book: ferry), "Paused writes nothing")
        XCTAssertEqual(files(directory), ["state.json"])

        history.setPaused(false)
        history.setLeftOut(ferry, true)
        XCTAssertFalse(history.records(ferry))
        XCTAssertTrue(history.records(chengnan))
        XCTAssertTrue(history.records(nil), "Outside a book is not a book left out")
        recordEverything(history, book: ferry)
        XCTAssertFalse(history.hasHistory(book: ferry), "Left out writes nothing")
        recordEverything(history, book: chengnan)
        XCTAssertTrue(history.hasHistory(book: chengnan))
        history.setLeftOut(ferry, false)
        XCTAssertTrue(history.records(ferry))
    }

    func testASpanStoppedByTheSwitchIsKeptAndLeavingOutKeepsOldRecords() {
        let history = store(nil)
        history.setEnabled(true)
        history.close(span(ferry, seconds: 120), epoch: history.epoch)
        history.setPaused(true)
        history.close(span(ferry, seconds: 60, end: .stopped), epoch: history.epoch)
        history.close(span(ferry, seconds: 60, end: .closed), epoch: history.epoch)
        XCTAssertEqual(history.spans.map(\.end), [.closed, .stopped], "Only the span closed by the pause itself")
        history.setPaused(false)
        history.setLeftOut(ferry, true)
        XCTAssertEqual(history.spans.count, 2, "Leaving a book out keeps its records")
        XCTAssertTrue(history.hasHistory(book: ferry))
        history.setEnabled(false)
        history.close(span(ferry, end: .stopped), epoch: history.epoch)
        XCTAssertEqual(history.spans.count, 2, "Nothing at all while off")
    }

    func testAnUpdateAfterAClearWritesNothing() throws {
        let history = store(nil)
        history.setEnabled(true)
        let asked = question(ferry)
        XCTAssertTrue(history.beginQuestion(asked))
        let epoch = history.epoch
        var changes = 0
        let watching = history.changes.sink { changes += 1 }
        defer { watching.cancel() }
        try history.clearAll()
        XCTAssertEqual(history.epoch, epoch + 1)
        XCTAssertGreaterThan(changes, 0)
        history.updateQuestion(asked.id, epoch: epoch) { $0.outcome = .answered }
        history.noteRecap(book: ferry, day: day(13), epoch: epoch)
        history.close(span(ferry), epoch: epoch)
        history.checkpoint(span(ferry), epoch: epoch)
        XCTAssertTrue(history.questions.isEmpty)
        XCTAssertTrue(history.recaps.isEmpty)
        XCTAssertTrue(history.spans.isEmpty)
        XCTAssertNil(history.open)

        // A question begun after the clear but answered while the book is left out stays as it was.
        let later = question(ferry)
        XCTAssertTrue(history.beginQuestion(later))
        history.setLeftOut(ferry, true)
        history.updateQuestion(later.id, epoch: history.epoch) { $0.outcome = .answered }
        XCTAssertNil(history.questions.first?.outcome)
        // A clear of one book moves the epoch too.
        history.setLeftOut(ferry, false)
        let before = history.epoch
        try history.clear(book: other)
        history.updateQuestion(later.id, epoch: before) { $0.outcome = .answered }
        XCTAssertNil(history.questions.first?.outcome)
        history.updateQuestion(later.id, epoch: history.epoch) { $0.outcome = .answered; $0.id = UUID() }
        XCTAssertEqual(history.questions.first?.outcome, .answered)
        XCTAssertEqual(history.questions.first?.id, later.id, "A record keeps its ID")
    }

    func testClearingOneBookRemovesAllFiveKindsForItAndNoOtherBook() throws {
        let directory = try historyDirectory()
        let history = store(directory)
        history.setEnabled(true)
        recordEverything(history, book: ferry)
        recordEverything(history, book: chengnan)
        let install = history.install
        let since = history.settings.since
        try history.clear(book: ferry)
        for reopened in [history, store(directory)] {
            XCTAssertNil(reopened.cards[ferry])
            XCTAssertFalse(reopened.spans.contains { $0.book == ferry })
            XCTAssertFalse(reopened.questions.contains { $0.book == ferry })
            XCTAssertFalse(reopened.recaps.contains { $0.book == ferry })
            XCTAssertFalse(reopened.finishes.contains { $0.book == ferry })
            XCTAssertFalse(reopened.hasHistory(book: ferry))
            XCTAssertNotNil(reopened.cards[chengnan])
            XCTAssertEqual(reopened.spans.filter { $0.book == chengnan }.count, 1)
            XCTAssertEqual(reopened.questions.filter { $0.book == chengnan }.count, 1)
            XCTAssertEqual(reopened.recaps.filter { $0.book == chengnan }.count, 1)
            XCTAssertEqual(reopened.finishes.filter { $0.book == chengnan }.count, 1)
            XCTAssertEqual(reopened.install, install)
            XCTAssertEqual(reopened.settings.since, since, "Clearing one book keeps the history's start")
        }

        try history.clearAll()
        XCTAssertFalse(history.hasHistory(book: chengnan))
        XCTAssertEqual(history.settings.since, day(13))
        XCTAssertTrue(history.settings.enabled, "Clearing keeps the settings")
        XCTAssertEqual(files(directory), ["Device", "state.json"])
        XCTAssertEqual(store(directory).install, install, "The install ID survives")
    }

    func testABookCardIsMadeOnceAndRefreshesItsTitle() {
        let history = store(nil)
        history.setEnabled(true)
        var first = card(ferry, title: "Night Ferry")
        first.startedHere = false
        history.noteBook(first)
        var renamed = card(ferry, title: "Night Ferry (Revised)")
        renamed.firstRecorded = day(20)
        renamed.startedHere = true
        history.noteBook(renamed)
        XCTAssertEqual(history.cards[ferry]?.title, "Night Ferry (Revised)")
        XCTAssertEqual(history.cards[ferry]?.firstRecorded, day(13))
        XCTAssertEqual(history.cards[ferry]?.startedHere, false)
        XCTAssertTrue(history.hasHistory(book: ferry))
    }

    // MARK: Counting

    func testTheFixtureWeekAddsUpByDayBookAndMode() throws {
        let history = store(try historyDirectory())
        fixture(history)
        XCTAssertEqual(history.today, day(13))
        let week = history.week(containing: history.today, rule: HistoryRule())
        XCTAssertEqual(week.days.map(\.day), (7...13).map { day($0) }, "Monday to Sunday")
        XCTAssertEqual(week.days.map(\.total), [30, 0, 15, 20, 0, 40, 30])
        XCTAssertEqual(week.days.map(\.read), [20, 0, 15, 0, 0, 40, 15])
        XCTAssertEqual(week.days.map(\.listened), [10, 0, 0, 20, 0, 0, 15])
        XCTAssertEqual(week.days.map(\.questions), [2, 0, 0, 1, 0, 4, 2])
        XCTAssertEqual(week.total, 135)
        XCTAssertEqual(week.read, 90)
        XCTAssertEqual(week.listened, 45)
        XCTAssertEqual(week.activeDays, 5)
        XCTAssertEqual(week.questions, 9)
        XCTAssertEqual(week.outsideQuestions, 0)
        XCTAssertEqual(week.since, day(7))

        XCTAssertEqual(week.books.map(\.card.fingerprint), [ferry, chengnan], "Most minutes first")
        let (night, city) = (week.books[0], week.books[1])
        XCTAssertEqual(night.card.title, "Night Ferry")
        XCTAssertEqual([night.read, night.listened, night.questions], [55, 15, 5])
        XCTAssertEqual([city.read, city.listened, city.questions], [35, 30, 4])
        XCTAssertEqual(night.days.map(\.day), [day(7), day(9), day(12), day(13)])
        XCTAssertEqual(city.days.map(\.day), [day(7), day(10), day(12), day(13)])
        XCTAssertEqual(city.days.first { $0.day == day(10) }, DayMinutes(day: day(10), read: 0, listened: 20, questions: 1))
        XCTAssertEqual(week.books.reduce(0) { $0 + $1.read + $1.listened }, week.total, "Books add up to the week")
        for weekday in week.days {
            let byBook = week.books.compactMap { $0.days.first { $0.day == weekday.day } }
            XCTAssertEqual(byBook.reduce(0) { $0 + $1.total }, weekday.total, "\(weekday.day)")
        }
        XCTAssertEqual(history.receipt(rule: HistoryRule()), HistoryReceipt(since: day(7), minutes: 135, questions: 9))
        XCTAssertEqual(history.cards[ferry]?.firstRecorded, day(7))
        XCTAssertEqual(history.cards[chengnan]?.startedHere, false)

        // Another week has nothing, and the fixture's whole week is in it from any of its days.
        XCTAssertEqual(history.week(containing: day(14), rule: HistoryRule()).total, 0)
        XCTAssertEqual(history.week(containing: day(7), rule: HistoryRule()), week)
    }

    func testQuestionsChangeNoMinuteAndAQuestionOnlyDayIsNotActive() {
        let history = store(nil)
        fixture(history)
        let before = history.week(containing: day(13), rule: HistoryRule())
        XCTAssertTrue(history.beginQuestion(question(ferry, day: 8)))
        XCTAssertTrue(history.beginQuestion(question(nil, day: 11)))
        let after = history.week(containing: day(13), rule: HistoryRule())
        XCTAssertEqual(after.days.map(\.total), before.days.map(\.total))
        XCTAssertEqual(after.days[1].questions, 1)
        XCTAssertEqual(after.activeDays, 5, "Tuesday has only a question")
        XCTAssertEqual(after.questions, 11)
        XCTAssertEqual(after.outsideQuestions, 1)
        XCTAssertEqual(after.books.first { $0.card.fingerprint == ferry }?.days.map(\.day), [day(7), day(8), day(9), day(12), day(13)])
    }

    func testTheCapChangesTotalsAndNoRecord() {
        let history = store(nil)
        fixture(history)
        let spans = history.spans
        var longer = HistoryRule()
        longer.pageCapSeconds = 300
        XCTAssertEqual(history.week(containing: day(13), rule: longer).total, 137, "The five-minute page counts in full")
        var shorter = HistoryRule()
        shorter.pageCapSeconds = 60
        XCTAssertEqual(history.week(containing: day(13), rule: shorter).total, 134, "Never below two minutes")
        XCTAssertEqual(history.spans, spans)
        XCTAssertEqual(history.week(containing: day(13), rule: HistoryRule()).total, 135)
    }

    func testEachLastPageRule() {
        let rule = HistoryRule()
        let page = LastPage(visibleSeconds: 90, sittingTurns: 3, medianPageSeconds: 50)
        func shown(_ lastPage: LastPage?, _ end: SpanEnd = .closed, _ mode: HistoryMode = .read) -> Double {
            HistoryCounting.shownSeconds(span(ferry, mode, seconds: 600, lastPage: lastPage, end: end), rule: rule)
        }
        XCTAssertEqual(shown(page), 650, "The middle page time is the smallest")
        XCTAssertEqual(shown(LastPage(visibleSeconds: 10, sittingTurns: 3, medianPageSeconds: 60)), 610, "Visible for 10 s")
        XCTAssertEqual(shown(LastPage(visibleSeconds: 900, sittingTurns: 9, medianPageSeconds: 400)), 780, "The cap")
        XCTAssertEqual(shown(page, .background), 650, "Leaving Leaf counts like closing")
        for end in [SpanEnd.idle, .jump, .listenStarted, .midnight, .stopped, .unknown] {
            XCTAssertEqual(shown(page, end), 600, "\(end)")
        }
        XCTAssertEqual(shown(LastPage(visibleSeconds: 90, sittingTurns: 2, medianPageSeconds: 50)), 600, "Fewer than three turns")
        XCTAssertEqual(shown(LastPage(visibleSeconds: 90, sittingTurns: 3, medianPageSeconds: nil)), 600, "No middle page time")
        XCTAssertEqual(shown(nil), 600)
        XCTAssertEqual(shown(page, .closed, .listened), 600, "Listening shows its seconds")

        XCTAssertEqual(HistoryCounting.shownSeconds(span(ferry, seconds: 600, askLeaf: 240,
            quiet: [QuietInterval(offset: 0, length: 200), QuietInterval(offset: 300, length: 130)]), rule: rule), 340)
        XCTAssertEqual(HistoryCounting.shownSeconds(span(ferry, seconds: 100, askLeaf: 400), rule: rule), 0, "Never below zero")
        var stricter = HistoryRule()
        stricter.lastPageMinimumTurns = 5
        XCTAssertEqual(HistoryCounting.lastPageSeconds(span(ferry, lastPage: page), rule: stricter), 0)
    }

    func testACellRoundsToTheNearestMinute() {
        let spans = [span(ferry, seconds: 89), span(ferry, seconds: 60), span(ferry, .listened, seconds: 29), span(chengnan, seconds: 30)]
        let cells = HistoryCounting.cells(spans, rule: HistoryRule())
        XCTAssertEqual(cells[.init(book: ferry, mode: .read, day: day(13))], 2, "149 s")
        XCTAssertEqual(cells[.init(book: ferry, mode: .listened, day: day(13))], 0)
        XCTAssertEqual(cells[.init(book: chengnan, mode: .read, day: day(13))], 1, "Half a minute rounds up")
    }

    func testTheWeekStartsOnTheCalendarsFirstWeekday() {
        var sundayFirst = mondayFirst
        sundayFirst.firstWeekday = 1
        XCTAssertEqual(HistoryCounting.week(containing: day(13), calendar: sundayFirst), (13...19).map { day($0) })
        XCTAssertEqual(HistoryCounting.week(containing: day(12), calendar: sundayFirst), (6...12).map { day($0) })
        XCTAssertEqual(HistoryCounting.week(containing: day(9), calendar: mondayFirst), (7...13).map { day($0) })
        // Across a month, a year and a daylight-saving change.
        XCTAssertEqual(HistoryCounting.week(containing: LocalDay(year: 2027, month: 1, day: 1), calendar: mondayFirst).first,
                       LocalDay(year: 2026, month: 12, day: 28))
        XCTAssertEqual(HistoryCounting.week(containing: LocalDay(year: 2026, month: 11, day: 1), calendar: sundayFirst),
                       (1...7).map { day($0, month: 11) })
    }

    // MARK: Ask Leaf

    func testAskLeafWeekAddsUpToNine() {
        let history = store(nil)
        fixture(history)
        let week = history.askLeaf(weekContaining: day(13))
        XCTAssertEqual(week.total, 9)
        XCTAssertEqual(week.days.map(\.questions), [2, 0, 0, 1, 0, 4, 2])
        XCTAssertEqual(week.days.map(\.total), Array(repeating: 0, count: 7))
        XCTAssertEqual([week.answered, week.cutShort, week.failed, week.stopped, week.unresolved], [8, 0, 0, 1, 0])
        XCTAssertEqual(week.books.map { $0.card?.fingerprint }, [ferry, chengnan])
        XCTAssertEqual(week.books.map { $0.days.reduce(0) { $0 + $1.questions } }, [5, 4])
        XCTAssertEqual(week.asked, [.explain: 3, .translate: 2, .summarize: 1, .ownWords: 2, .shortcut: 1, .other: 0])
        XCTAssertEqual(week.asked.values.reduce(0, +), 9)
        XCTAssertEqual(week.dictated, 2)
        XCTAssertEqual(week.searchedOrRead, 5)
        XCTAssertEqual(week.recaps, 1)
        XCTAssertEqual(week.models, [ModelTokens(model: "claude-haiku-5-5", input: 96_000, output: 7_000, requests: 21, reported: 19)])
    }

    func testAskLeafWithNoTokensSaysNotReportedWithTheCoverage() {
        let history = store(nil)
        fixture(history, tokens: false)
        let week = history.askLeaf(weekContaining: day(13))
        XCTAssertEqual(week.total, 9)
        XCTAssertEqual(week.models, [ModelTokens(model: "claude-haiku-5-5", input: nil, output: nil, requests: 21, reported: 0)])
        XCTAssertEqual(history.week(containing: day(13), rule: HistoryRule()).total, 135)
    }

    func testAskLeafOutsideABookAndUnresolvedQuestions() {
        let history = store(nil)
        history.setEnabled(true)
        let general = question(nil, day: 9)
        XCTAssertTrue(history.beginQuestion(general))
        XCTAssertTrue(history.beginQuestion(question(nil, day: 9)))
        XCTAssertTrue(history.beginQuestion(question(ferry, day: 10)))
        history.updateQuestion(general.id, epoch: history.epoch) { $0.outcome = .cutShort }
        history.noteRecap(book: nil, day: day(9), epoch: history.epoch)
        history.noteRecap(book: nil, day: day(9), epoch: history.epoch)
        let week = history.askLeaf(weekContaining: day(13))
        XCTAssertEqual(week.total, 3)
        XCTAssertEqual(week.cutShort, 1)
        XCTAssertEqual(week.unresolved, 2)
        XCTAssertEqual(week.recaps, 2)
        XCTAssertEqual(history.recaps, [RecapCount(day: day(9), book: nil, count: 2)])
        XCTAssertNil(week.books.first?.card, "Outside a book has the most questions")
        XCTAssertEqual(week.books.last?.card?.fingerprint, ferry)
        XCTAssertEqual(week.books.last?.card?.title, "", "A book with no card gets a blank one")
        XCTAssertEqual(history.week(containing: day(13), rule: HistoryRule()).outsideQuestions, 2)
        XCTAssertTrue(week.models.isEmpty)
    }

    /// A week with recaps and no question still has something of Ask Leaf to show.
    func testTheWeekCountsItsRecapsApartFromItsQuestions() {
        let history = store(nil)
        fixture(history)
        XCTAssertEqual(history.week(containing: day(13), rule: HistoryRule()).recaps, 1)
        let recaps = store(nil)
        recaps.setEnabled(true)
        recaps.noteRecap(book: ferry, day: day(9), epoch: recaps.epoch)
        recaps.noteRecap(book: ferry, day: day(12), epoch: recaps.epoch)
        recaps.noteRecap(book: ferry, day: day(20), epoch: recaps.epoch)
        let week = recaps.week(containing: day(13), rule: HistoryRule())
        XCTAssertEqual([week.recaps, week.questions], [2, 0], "Not next week's")
        XCTAssertEqual(week.recaps, recaps.askLeaf(weekContaining: day(13)).recaps)
        XCTAssertEqual([1, 2].map(ReadingHistoryWording.recaps), ["1 recap", "2 recaps"])
    }

    func testABeginAgainKeepsTheAttempts() {
        let history = store(nil)
        history.setEnabled(true)
        let asked = question(ferry)
        XCTAssertTrue(history.beginQuestion(asked))
        history.updateQuestion(asked.id, epoch: history.epoch) { $0.attempts.append(.init(provider: "p", model: "m", seconds: nil, requests: 1, reported: 0, input: nil, output: nil)) }
        XCTAssertTrue(history.beginQuestion(asked))
        XCTAssertEqual(history.questions.count, 1)
        XCTAssertEqual(history.questions.first?.attempts.count, 1)
    }
}
