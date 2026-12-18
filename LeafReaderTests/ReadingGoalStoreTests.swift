import Combine
import XCTest
@testable import LeafReader

/// Set reading goal, Books this year, on one device: the counted-books list written through the
/// Library's own calls (finish by reading, by hand, Undo, Mark as unfinished, Read again,
/// Remove), the queries the screens read, and the file.
@MainActor
final class ReadingGoalStoreTests: XCTestCase {
    private var year: Int { Calendar(identifier: .gregorian).component(.year, from: Date()) }

    private struct Fixture {
        let library: LibraryStore
        let goals: ReadingGoalStore
        let root: URL
        let defaults: UserDefaults
        @MainActor func book(_ title: String) -> Book { library.books.first { $0.title == title }! }
        /// The same files opened again, as after a relaunch.
        @MainActor func relaunched(now: @escaping () -> Date = Date.init) -> ReadingGoalStore {
            ReadingGoalStore(directory: ReadingGoalStore.directory(in: root), defaults: defaults, calendar: goals.calendar, now: now)
        }
    }

    private func fixture(_ titles: [String] = ["Alpha", "Beta", "Gamma"], now: @escaping () -> Date = Date.init,
                         zone: TimeZone = .current) throws -> Fixture {
        let root = try temporaryFolder("LeafGoals")
        let disk = try LibraryDisk(root: root)
        try disk.save(titles.map { Book(id: UUID(), title: $0, author: "Author \($0)", fileName: "\($0).epub", format: .epub, fingerprint: "fp-\($0)") })
        try Data().write(to: root.appendingPathComponent(".continue-reading-v1"))
        let library = LibraryStore(root: root, seedSamples: false)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "LeafGoalTests.\(UUID().uuidString)"))
        let goals = ReadingGoalStore(directory: ReadingGoalStore.directory(in: root), defaults: defaults,
                                     calendar: ReadingGoalStore.gregorian(zone), now: now)
        library.goals = goals
        return Fixture(library: library, goals: goals, root: root, defaults: defaults)
    }

    private func count(_ goals: ReadingGoalStore, _ library: LibraryStore, year: Int? = nil) -> Int {
        goals.summary(year: year ?? self.year, library: library.books)?.count ?? -1
    }
    private var goalFile: (Fixture) -> URL { { ReadingGoalStore.directory(in: $0.root).appendingPathComponent("books.json") } }

    // MARK: Nothing before a goal

    func testNothingIsStoredBeforeAGoalIsSet() throws {
        let f = try fixture()
        f.library.markFinished(f.book("Alpha").id)
        f.library.noteReading(f.book("Beta").id, at: 1, atEnd: true)
        XCTAssertTrue(f.goals.file.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: goalFile(f).path), "No file until a goal is set")
        XCTAssertEqual(f.goals.years, [])
        XCTAssertNil(f.goals.summary(year: year, library: f.library.books))
    }

    /// With no goal, the Library's finish, Undo, Mark as unfinished and Read again reach the store
    /// and change nothing: no file is written, nothing is published, no sync is asked for.
    func testWithNoGoalTheFinishPathsWriteNoFileAndPublishNothing() throws {
        let f = try fixture()
        var changes = 0, published = 0, willChange = 0
        f.goals.onChange = { changes += 1 }
        let a = f.goals.changes.sink { published += 1 }
        let b = f.goals.objectWillChange.sink { willChange += 1 }
        defer { a.cancel(); b.cancel() }
        let undo = try XCTUnwrap(f.library.markFinished(f.book("Alpha").id))
        f.library.undo(undo)
        f.library.markFinished(f.book("Alpha").id)
        f.library.markUnfinished(f.book("Alpha").id)
        f.library.markFinished(f.book("Beta").id)
        f.library.readAgain(f.book("Beta").id)
        f.library.noteReading(f.book("Gamma").id, at: 1, atEnd: true)
        XCTAssertEqual([changes, published, willChange], [0, 0, 0])
        XCTAssertFalse(FileManager.default.fileExists(atPath: ReadingGoalStore.directory(in: f.root).path), "Not even the folder")
        XCTAssertTrue(f.goals.file.isEmpty)
    }

    // MARK: What counts

    func testReadingToTheEndAddsOneMarkingByHandAddsOneAndUndoTakesItBack() throws {
        let f = try fixture()
        try f.goals.setGoal(year: year, target: 12, count: [], leaveOut: [])
        f.library.noteReading(f.book("Alpha").id, at: 1, atEnd: true)
        XCTAssertEqual(count(f.goals, f.library), 1)
        let counted = try XCTUnwrap(f.goals.file.goal(year)?.finishes.first)
        XCTAssertEqual(counted.at, f.book("Alpha").finishedAt, "The instant saved as the book's Finished date")
        XCTAssertEqual(counted.kind, .byReading)
        XCTAssertEqual(counted.title, "Alpha"); XCTAssertEqual(counted.author, "Author Alpha")

        let undo = try XCTUnwrap(f.library.markFinished(f.book("Beta").id))
        XCTAssertEqual(count(f.goals, f.library), 2)
        XCTAssertEqual(f.goals.file.goal(year)?.finishes.last?.kind, .byHand)
        f.library.undo(undo)
        XCTAssertEqual(count(f.goals, f.library), 1, "Undo takes the hand finish back")
        XCTAssertEqual(f.goals.summary(year: year, library: f.library.books)?.counted.map(\.title), ["Alpha"])
        XCTAssertEqual(f.goals.summary(year: year, library: f.library.books)?.waiting, [], "An undone finish is not offered back")
    }

    func testReadAgainAndFinishingAgainInTheSameYearChangeNothing() throws {
        let f = try fixture()
        try f.goals.setGoal(year: year, target: 12, count: [], leaveOut: [])
        f.library.markFinished(f.book("Alpha").id)
        let first = try XCTUnwrap(f.goals.summary(year: year, library: f.library.books)?.counted.first)
        f.library.readAgain(f.book("Alpha").id)
        XCTAssertEqual(count(f.goals, f.library), 1, "Read again writes nothing")
        XCTAssertEqual(f.goals.file.goal(year)?.corrections, [])
        f.library.noteReading(f.book("Alpha").id, at: 1, atEnd: true)
        XCTAssertEqual(count(f.goals, f.library), 1, "Each book once a year")
        XCTAssertEqual(f.goals.summary(year: year, library: f.library.books)?.counted.first?.day, first.day, "The earliest finish stands")
    }

    func testRemovingACountedBookChangesNothingAndItKeepsItsTitle() throws {
        let f = try fixture()
        try f.goals.setGoal(year: year, target: 12, count: [], leaveOut: [])
        f.library.markFinished(f.book("Alpha").id)
        f.library.remove(f.book("Alpha").id)
        XCTAssertFalse(f.library.books.contains { $0.title == "Alpha" })
        let summary = try XCTUnwrap(f.goals.summary(year: year, library: f.library.books))
        XCTAssertEqual(summary.counted.map(\.title), ["Alpha"])
        XCTAssertEqual(summary.counted.map(\.book), ["fp-Alpha"])
    }

    func testTakeOffLowersTheCountAndStaysOffAfterARelaunchAndUndoPutsItBack() throws {
        let f = try fixture()
        try f.goals.setGoal(year: year, target: 12, count: [], leaveOut: [])
        f.library.markFinished(f.book("Alpha").id); f.library.markFinished(f.book("Beta").id)
        let undo = try f.goals.takeOff(year: year, book: "fp-Alpha")
        XCTAssertEqual(count(f.goals, f.library), 1)
        let relaunched = f.relaunched()
        XCTAssertEqual(count(relaunched, f.library), 1, "Still off after quitting")
        // Finishing it again later in the year still leaves it off.
        f.library.readAgain(f.book("Alpha").id); f.library.markFinished(f.book("Alpha").id)
        XCTAssertEqual(count(f.goals, f.library), 1)
        try f.goals.undo(undo)
        XCTAssertEqual(count(f.goals, f.library), 2)
        XCTAssertEqual(f.goals.file.goal(year)?.off["fp-Alpha"]?.revision, 2, "Undo is a newer revision than Take off")
    }

    func testABookFinishedLastYearAndAgainThisYearThenMarkedUnfinishedKeepsLastYear() throws {
        let lastYear = year - 1
        let f = try fixture(now: { ReadingGoalStore.gregorian().date(from: DateComponents(year: lastYear, month: 6, day: 1, hour: 12))! })
        try f.goals.setGoal(year: lastYear, target: 12, count: [], leaveOut: [])
        let then = ReadingGoalStore.gregorian().date(from: DateComponents(year: lastYear, month: 6, day: 1, hour: 10))!
        f.goals.bookFinished(f.book("Alpha"), at: then, zone: .current, kind: .byReading)
        // A year on: the same files, today's date.
        let goals = f.relaunched()
        f.library.goals = goals
        try goals.setGoal(year: year, target: 12, count: [], leaveOut: [])
        f.library.markFinished(f.book("Alpha").id)
        XCTAssertEqual(count(goals, f.library, year: lastYear), 1); XCTAssertEqual(count(goals, f.library), 1)
        f.library.markUnfinished(f.book("Alpha").id)
        XCTAssertEqual(count(goals, f.library), 0, "This year's finish goes")
        XCTAssertEqual(count(goals, f.library, year: lastYear), 1, "Last year's stays")
        XCTAssertEqual(goals.file.goal(lastYear)?.corrections, [], "The correction is filed with the finish it names")
    }

    func testAFinishAt2358On31DecemberCountsInTheOldYear() throws {
        let beijing = TimeZone(secondsFromGMT: 8 * 3600)!
        let december = ReadingGoalStore.gregorian(beijing).date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 12))!
        let f = try fixture(now: { december }, zone: beijing)
        try f.goals.setGoal(year: 2026, target: 12, count: [], leaveOut: [])
        try f.goals.setGoal(year: 2027, target: 12, count: [], leaveOut: [])
        let lateNight = ReadingGoalStore.gregorian(beijing).date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 23, minute: 58))!
        f.goals.bookFinished(f.book("Alpha"), at: lateNight, zone: beijing, kind: .byReading)
        XCTAssertEqual(f.goals.summary(year: 2026, library: [])?.count, 1)
        XCTAssertEqual(f.goals.summary(year: 2027, library: [])?.count, 0)
        XCTAssertEqual(f.goals.summary(year: 2026, library: [])?.counted.first?.day, LocalDay(year: 2026, month: 12, day: 31))
    }

    func testADecemberGoalForNextYearCountsNothingUntil1January() throws {
        var clock = ReadingGoalStore.gregorian().date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 12))!
        let f = try fixture(now: { clock })
        try f.goals.setGoal(year: 2027, target: 12, count: [], leaveOut: [])
        let summary = try XCTUnwrap(f.goals.summary(year: 2027, library: []))
        XCTAssertEqual(summary.phase, .upcoming)
        XCTAssertEqual(summary.paceStart, LocalDay(year: 2027, month: 1, day: 1), "A goal set before its year paces from 1 January")
        let before = f.goals.file
        f.goals.bookFinished(f.book("Alpha"), at: ReadingGoalStore.gregorian().date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 9))!,
                             zone: .current, kind: .byReading)
        XCTAssertEqual(f.goals.file, before, "Nothing is stored before 1 January")
        clock = ReadingGoalStore.gregorian().date(from: DateComponents(year: 2027, month: 1, day: 1, hour: 0, minute: 5))!
        f.goals.bookFinished(f.book("Beta"), at: clock, zone: .current, kind: .byReading)
        XCTAssertEqual(f.goals.summary(year: 2027, library: [])?.count, 1)
        XCTAssertEqual(f.goals.summary(year: 2027, library: [])?.phase, .open)
        // A goal set during its year paces from the day it is set.
        try f.goals.erase(year: 2027)
        clock = ReadingGoalStore.gregorian().date(from: DateComponents(year: 2027, month: 7, day: 1, hour: 9))!
        try f.goals.setGoal(year: 2027, target: 12, count: [], leaveOut: [])
        XCTAssertEqual(f.goals.file.goal(2027)?.paceStart, LocalDay(year: 2027, month: 7, day: 1))
        XCTAssertEqual(f.goals.file.goal(2027)?.generation, 1, "One more than the erased generation")
        XCTAssertThrowsError(try f.goals.setGoal(year: 2026, target: 12, count: [], leaveOut: [])) { XCTAssertEqual($0 as? ReadingGoalStore.Failure, .pastYear) }
        XCTAssertThrowsError(try f.goals.setGoal(year: 2027, target: 3, count: [], leaveOut: [])) { XCTAssertEqual($0 as? ReadingGoalStore.Failure, .goalExists) }
        XCTAssertEqual(f.goals.summary(year: 2026, library: []), nil)
    }

    // MARK: A year already begun

    func testTickedBooksCountUntickedStayOffAndALibraryFinishWithNoRecordIsOfferedOnce() throws {
        let f = try fixture(["Alpha", "Beta", "Gamma", "Delta"])
        for title in ["Alpha", "Beta"] { f.library.markFinished(f.book(title).id) }
        let candidates = f.goals.candidates(year: year, library: f.library.books)
        XCTAssertEqual(Set(candidates.map(\.title)), ["Alpha", "Beta"])
        let alpha = try XCTUnwrap(candidates.first { $0.title == "Alpha" }), beta = try XCTUnwrap(candidates.first { $0.title == "Beta" })
        XCTAssertEqual(alpha.at, f.book("Alpha").finishedAt)
        try f.goals.setGoal(year: year, target: 12, count: [alpha], leaveOut: [beta])
        var summary = try XCTUnwrap(f.goals.summary(year: year, library: f.library.books))
        XCTAssertEqual(summary.counted.map(\.title), ["Alpha"]); XCTAssertEqual(summary.counted.first?.kind, .confirmed)
        XCTAssertEqual(summary.waiting, [], "An unticked book is decided, not waiting")
        XCTAssertEqual(summary.countedBeforeStart, 0)
        // Unticked stays off, even when finished again.
        f.library.readAgain(f.book("Beta").id); f.library.markFinished(f.book("Beta").id)
        XCTAssertEqual(count(f.goals, f.library), 1)

        // A Library finish that reached this device with no record: as from another device, or an older Leaf.
        let gamma = f.book("Gamma")
        f.library.update(gamma.id, { $0.finishedAt = Date(); $0.finishedUpdatedAt = Date() }, immediately: true)
        summary = try XCTUnwrap(f.goals.summary(year: year, library: f.library.books))
        XCTAssertEqual(summary.waiting.map(\.title), ["Gamma"]); XCTAssertEqual(summary.count, 1, "Not counted until confirmed")
        try f.goals.count(summary.waiting[0], year: year)
        summary = try XCTUnwrap(f.goals.summary(year: year, library: f.library.books))
        XCTAssertEqual(summary.count, 2); XCTAssertEqual(summary.waiting, [], "Offered once")
        // Leave out: off for good, offered no more.
        let delta = f.book("Delta")
        f.library.update(delta.id, { $0.finishedAt = Date(); $0.finishedUpdatedAt = Date() }, immediately: true)
        let waiting = try XCTUnwrap(f.goals.summary(year: year, library: f.library.books)?.waiting.first)
        try f.goals.leaveOut(waiting, year: year)
        summary = try XCTUnwrap(f.goals.summary(year: year, library: f.library.books))
        XCTAssertEqual(summary.count, 2); XCTAssertEqual(summary.waiting, [])
    }

    func testDatesBefore7December2026AndAtTheYearsTurnAreUncertain() {
        XCTAssertTrue(ReadingGoalStore.isUncertain(LocalDay(year: 2026, month: 12, day: 6)))
        XCTAssertFalse(ReadingGoalStore.isUncertain(LocalDay(year: 2026, month: 12, day: 7)))
        XCTAssertTrue(ReadingGoalStore.isUncertain(LocalDay(year: 2027, month: 12, day: 31)))
        XCTAssertTrue(ReadingGoalStore.isUncertain(LocalDay(year: 2028, month: 1, day: 1)))
        XCTAssertFalse(ReadingGoalStore.isUncertain(LocalDay(year: 2028, month: 1, day: 2)))
    }

    // MARK: Left out

    private func summary(_ f: Fixture) throws -> BooksGoalSummary {
        try XCTUnwrap(f.goals.summary(year: year, library: f.library.books))
    }

    /// Unticked, left out of the list and taken off: each is listed, and Count it counts it.
    func testEveryBookLeftOutIsListedAndCanBeCounted() throws {
        let f = try fixture(["Alpha", "Beta", "Gamma", "Delta"])
        f.library.markFinished(f.book("Alpha").id)
        let alpha = try XCTUnwrap(f.goals.candidates(year: year, library: f.library.books).first)
        try f.goals.setGoal(year: year, target: 12, count: [], leaveOut: [alpha])
        XCTAssertEqual(try summary(f).leftOut, [alpha], "Unticked when the goal was set")
        f.library.update(f.book("Beta").id, { $0.finishedAt = Date(); $0.finishedUpdatedAt = Date() }, immediately: true)
        let beta = try XCTUnwrap(try summary(f).waiting.first)
        XCTAssertFalse(try summary(f).leftOut.contains(beta), "Not decided yet is not left out")
        try f.goals.leaveOut(beta, year: year)
        f.library.markFinished(f.book("Gamma").id)
        _ = try f.goals.takeOff(year: year, book: "fp-Gamma")
        XCTAssertEqual(Set(try summary(f).leftOut.map(\.title)), ["Alpha", "Beta", "Gamma"])
        XCTAssertEqual(try summary(f).count, 0)

        // With no finish in the goal, Count it adds the Library's; with one, only the decision changes.
        for (title, finishes) in [("Alpha", 2), ("Beta", 3), ("Gamma", 3)] {
            let book = try XCTUnwrap(try summary(f).leftOut.first { $0.title == title })
            try f.goals.count(book, year: year)
            XCTAssertEqual(f.goals.file.goal(year)?.finishes.count, finishes, title)
            XCTAssertEqual(f.goals.file.goal(year)?.off[book.book].map { [$0.value ? 1 : 0, $0.revision] }, [0, 2], "\(title): a newer edit")
            XCTAssertFalse(try summary(f).leftOut.contains { $0.title == title })
            XCTAssertFalse(try summary(f).waiting.contains { $0.title == title })
        }
        XCTAssertEqual(try summary(f).count, 3)
        XCTAssertEqual(f.relaunched().summary(year: year, library: f.library.books)?.count, 3, "Kept after quitting")
    }

    func testALeftOutBookWithNoFinishThatCouldCountIsNotListed() throws {
        let f = try fixture()
        try f.goals.setGoal(year: year, target: 12, count: [], leaveOut: [])
        f.library.markFinished(f.book("Alpha").id)
        _ = try f.goals.takeOff(year: year, book: "fp-Alpha")
        XCTAssertEqual(try summary(f).leftOut.map(\.title), ["Alpha"])
        f.library.markUnfinished(f.book("Alpha").id)
        XCTAssertEqual(try summary(f).leftOut, [], "Its finish was taken back")
        // Removed from the Library, the goal still holds the finish and its title.
        f.library.markFinished(f.book("Beta").id)
        _ = try f.goals.takeOff(year: year, book: "fp-Beta")
        f.library.remove(f.book("Beta").id)
        XCTAssertEqual(try summary(f).leftOut.map(\.title), ["Beta"])
        // Finished in another year: not this goal's.
        let lastYear = try XCTUnwrap(Calendar.current.date(byAdding: .year, value: -1, to: Date()))
        f.library.update(f.book("Gamma").id, { $0.finishedAt = lastYear; $0.finishedUpdatedAt = lastYear }, immediately: true)
        _ = try f.goals.takeOff(year: year, book: "fp-Gamma")
        XCTAssertEqual(try summary(f).leftOut.map(\.title), ["Beta"])
    }

    /// A book counted again and later finished where nothing records it (an older Leaf) is offered, not lost.
    func testABookPutBackWithNoFinishLeftInTheGoalIsOfferedAgain() throws {
        let f = try fixture()
        try f.goals.setGoal(year: year, target: 12, count: [], leaveOut: [])
        f.library.markFinished(f.book("Alpha").id)
        try f.goals.undo(try f.goals.takeOff(year: year, book: "fp-Alpha"))
        f.library.markUnfinished(f.book("Alpha").id)
        XCTAssertEqual(try summary(f).waiting, [])
        f.library.update(f.book("Alpha").id, { $0.finishedAt = Date().addingTimeInterval(5); $0.finishedUpdatedAt = Date() }, immediately: true)
        XCTAssertEqual(try summary(f).waiting.map(\.title), ["Alpha"])
    }

    /// The file as Leaf wrote it from 1.75.0, before a left-out book could be counted again: one book taken off, one left out with no finish held.
    private func olderFile() -> Data {
        let device = "60A1F1C5-0000-4000-8000-000000000001"
        return Data("""
        {"erased":{},"goals":[{"corrections":[],"createdAt":820000000,"createdBy":"\(device)",\
        "finishes":[{"at":823000000,"author":"Author Alpha","book":"fp-Alpha","day":{"day":30,"month":1,"year":2027},\
        "device":"\(device)","id":"60A1F1C5-0000-4000-8000-100000000001","kind":"byReading","title":"Alpha","uncertain":false}],\
        "generation":0,"off":{"fp-Alpha":{"at":823000100,"device":"\(device)","revision":1,"value":true},\
        "fp-Beta":{"at":823000200,"device":"\(device)","revision":1,"value":true}},\
        "paceStart":{"day":1,"month":1,"year":2027},"target":{"at":820000000,"device":"\(device)","revision":1,"value":12},"year":2027}],"schema":1}
        """.utf8)
    }

    func testAnOlderFileLoadsAndTwoDevicesCountingLeftOutBooksSettleOnOneList() throws {
        let day = { (month: Int, date: Int) in ReadingGoalStore.gregorian().date(from: DateComponents(year: 2027, month: month, day: date, hour: 12))! }
        let devices = try (0..<2).map { _ -> Fixture in
            let f = try fixture(now: { day(2, 20) })
            try FileManager.default.createDirectory(at: ReadingGoalStore.directory(in: f.root), withIntermediateDirectories: true)
            try olderFile().write(to: goalFile(f))
            f.library.update(f.book("Beta").id, { $0.finishedAt = day(2, 2); $0.finishedUpdatedAt = day(2, 2) }, immediately: true)
            f.goals.reload()
            return f
        }
        let books = { (f: Fixture) in f.goals.summary(year: 2027, library: f.library.books) }
        for f in devices {
            XCTAssertEqual(books(f)?.count, 0)
            XCTAssertEqual(books(f)?.leftOut.map(\.title), ["Alpha", "Beta"], "What was left out before the update is listed")
        }
        // Offline: the first counts both, the second counts Beta and then takes it off again.
        for candidate in books(devices[0])?.leftOut ?? [] { try devices[0].goals.count(candidate, year: 2027) }
        try devices[1].goals.count(try XCTUnwrap(books(devices[1])?.leftOut.last), year: 2027)
        _ = try devices[1].goals.takeOff(year: 2027, book: "fp-Beta")
        let files = devices.map(\.goals.file)
        devices[0].goals.adopt(files[0].merged(with: files[1])); devices[1].goals.adopt(files[1].merged(with: files[0]))
        XCTAssertEqual(devices[0].goals.file, devices[1].goals.file)
        for f in devices {
            XCTAssertEqual(books(f)?.counted.map(\.title), ["Alpha"], "The newer edit wins on both")
            XCTAssertEqual(books(f)?.leftOut.map(\.title), ["Beta"])
        }
        // Counted once, though each device added a finish of its own.
        try devices[0].goals.count(try XCTUnwrap(books(devices[0])?.leftOut.first), year: 2027)
        devices[1].goals.adopt(devices[0].goals.file)
        for f in devices { XCTAssertEqual(books(f)?.counted.map(\.title), ["Alpha", "Beta"]) }
        XCTAssertEqual(ReadingGoalStore.decode(try ReadingGoalStore.encode(devices[0].goals.file)), .file(devices[0].goals.file))
        XCTAssertEqual(devices[0].goals.file.schema, 1, "An older Leaf still reads it")
    }

    func testErrorsSayWhatHappened() {
        let words: [(ReadingGoalStore.Failure, String)] = [
            (.unavailable, "Reading goals can't be read right now. Try again after unlocking this iPhone."),
            (.noGoal, "This goal is no longer here. It may have been erased on another device."),
            (.goalExists, "A goal for this year already exists. Reopen Reading goals."),
            (.invalidTarget, "Choose a number from 1 to 99."),
            (.pastYear, "That year is over.")
        ]
        // The screens show the error's localizedDescription.
        for (failure, text) in words { XCTAssertEqual((failure as Error).localizedDescription, text) }
    }

    // MARK: The number

    func testTheNumberIsOneTo99AndTheSameNumberChangesNothing() throws {
        let f = try fixture()
        var changes = 0
        f.goals.onChange = { changes += 1 }
        XCTAssertThrowsError(try f.goals.setGoal(year: year, target: 0, count: [], leaveOut: []))
        XCTAssertThrowsError(try f.goals.setGoal(year: year, target: 100, count: [], leaveOut: []))
        try f.goals.setGoal(year: year, target: 12, count: [], leaveOut: [])
        XCTAssertEqual(changes, 1)
        try f.goals.setTarget(year: year, 12)
        XCTAssertEqual(changes, 1, "Saving the same number changes nothing")
        try f.goals.setTarget(year: year, 20)
        XCTAssertEqual(f.goals.summary(year: year, library: [])?.target, 20)
        XCTAssertEqual(f.goals.file.goal(year)?.target.revision, 2)
        XCTAssertThrowsError(try f.goals.setTarget(year: year + 5, 3)) { XCTAssertEqual($0 as? ReadingGoalStore.Failure, .noGoal) }
    }

    // MARK: Erasing

    func testEraseLeavesOnlyAMarkerAndLeavesTheHistoryAndClearingTheHistoryLeavesTheList() throws {
        let f = try fixture()
        let history = ReadingHistoryStore(directory: ReadingHistoryStore.directory(in: f.root))
        history.setEnabled(true)
        f.library.clock = ReadingClock(store: history)
        try f.goals.setGoal(year: year, target: 12, count: [], leaveOut: [])
        f.library.markFinished(f.book("Alpha").id)
        _ = try f.goals.takeOff(year: year, book: "fp-Beta")
        XCTAssertEqual(history.finishes.count, 1)
        try history.clearAll()
        XCTAssertEqual(count(f.goals, f.library), 1, "Clear reading history leaves the list")

        f.library.markFinished(f.book("Gamma").id)
        XCTAssertEqual(history.finishes.count, 1)
        try f.goals.erase(year: year)
        XCTAssertEqual(history.finishes.count, 1, "Erasing the list leaves the history")
        XCTAssertNil(f.goals.summary(year: year, library: f.library.books))
        XCTAssertEqual(Array(f.goals.file.erased.keys), ["\(year)#0"])
        let text = try String(contentsOf: goalFile(f), encoding: .utf8)
        for word in ["Alpha", "Beta", "Gamma", "fp-", "Author"] { XCTAssertFalse(text.contains(word), "\(word) is gone from the file") }
        XCTAssertEqual(f.goals.candidates(year: year, library: f.library.books).count, 2, "The Library's finishes can be ticked again")
    }

    func testWithReadingHistoryOffTheGoalStillCounts() throws {
        let f = try fixture()
        let history = ReadingHistoryStore(directory: ReadingHistoryStore.directory(in: f.root))
        f.library.clock = ReadingClock(store: history)
        XCTAssertFalse(history.settings.enabled)
        try f.goals.setGoal(year: year, target: 12, count: [], leaveOut: [])
        f.library.noteReading(f.book("Alpha").id, at: 1, atEnd: true)
        f.library.markFinished(f.book("Beta").id)
        XCTAssertEqual(count(f.goals, f.library), 2)
        XCTAssertEqual(history.finishes, [])
    }

    // MARK: The file

    func testTheFileIsInApplicationSupportInTheBackupAndReadsBack() throws {
        XCTAssertEqual(ReadingGoalStore.directory().lastPathComponent, "ReadingGoals")
        XCTAssertTrue(ReadingGoalStore.directory().path.contains("Application Support"))
        let f = try fixture()
        try f.goals.setGoal(year: year, target: 7, count: [], leaveOut: [])
        f.library.markFinished(f.book("Alpha").id)
        let values = try goalFile(f).resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, false)
        let directoryValues = try ReadingGoalStore.directory(in: f.root).resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(directoryValues.isExcludedFromBackup, false)
        XCTAssertEqual(f.relaunched().file, f.goals.file)
        XCTAssertEqual(f.relaunched().device, f.goals.device, "The device ID is kept in defaults")
    }

    func testAFileFromANewerLeafMakesTheStoreUnavailableAndIsNeverOverwritten() throws {
        let f = try fixture()
        try FileManager.default.createDirectory(at: ReadingGoalStore.directory(in: f.root), withIntermediateDirectories: true)
        let newer = Data(#"{"schema":2,"goals":[{"shape":"new"}],"erased":{}}"#.utf8)
        try newer.write(to: goalFile(f))
        let goals = f.relaunched()
        f.library.goals = goals
        XCTAssertFalse(goals.isAvailable)
        XCTAssertThrowsError(try goals.setGoal(year: year, target: 12, count: [], leaveOut: [])) {
            XCTAssertEqual($0 as? ReadingGoalStore.Failure, .unavailable)
            XCTAssertEqual($0.localizedDescription, "Reading goals can't be read right now. Try again after unlocking this device.")
        }
        f.library.markFinished(f.book("Alpha").id)
        goals.adopt(BooksGoalFile())
        XCTAssertNil(goals.summary(year: year, library: f.library.books))
        XCTAssertEqual(try Data(contentsOf: goalFile(f)), newer)
    }

    func testADamagedFileIsSetAsideNotReplaced() throws {
        let f = try fixture()
        try FileManager.default.createDirectory(at: ReadingGoalStore.directory(in: f.root), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: goalFile(f))
        let goals = f.relaunched()
        XCTAssertTrue(goals.isAvailable)
        let aside = ReadingGoalStore.directory(in: f.root).appendingPathComponent("Unreadable")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: aside.path).count, 1)
    }

    // MARK: Sync state and the reading hook

    func testSyncStateIsOffWithoutAFolderWaitingAfterAnEditAndSyncedAfterAdopt() throws {
        let f = try fixture()
        XCTAssertEqual(f.goals.syncState, .off)
        f.goals.setSyncConnected(true)
        XCTAssertEqual(f.goals.syncState, .synced, "Nothing to send")
        try f.goals.setGoal(year: year, target: 12, count: [], leaveOut: [])
        XCTAssertEqual(f.goals.syncState, .waiting)
        f.goals.adopt(f.goals.file)
        XCTAssertEqual(f.goals.syncState, .synced)
        XCTAssertEqual(f.relaunched().syncState, .off, "Until sync connects it again")
        let again = f.relaunched(); again.setSyncConnected(true)
        XCTAssertEqual(again.syncState, .synced, "The adopted file is remembered")
        f.goals.setSyncConnected(false)
        XCTAssertEqual(f.goals.syncState, .off)
    }

    func testAnEditMadeWhileTheExchangeRanIsKeptAndAsksForAnotherSync() throws {
        let f = try fixture()
        try f.goals.setGoal(year: year, target: 12, count: [], leaveOut: [])
        let sent = f.goals.file
        f.library.markFinished(f.book("Alpha").id)
        var asked = 0
        f.goals.onChange = { asked += 1 }
        f.goals.setSyncConnected(true)
        f.goals.adopt(sent)
        XCTAssertEqual(count(f.goals, f.library), 1)
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(f.goals.syncState, .waiting)
    }

    func testEveryPageTurnReachesTheReadingHookBeforeTheTwentySecondGuard() throws {
        let f = try fixture()
        var stamps: [Date] = []
        f.library.onReading = { stamps.append($0) }
        let id = f.book("Alpha").id
        f.library.noteReading(id, at: 0.1, atEnd: false)
        f.library.noteReading(id, at: 0.2, atEnd: false)
        f.library.noteReading(id, at: 0.3, atEnd: false)
        XCTAssertEqual(stamps.count, 3, "The last-read time is saved once, the hook hears all three")
        XCTAssertEqual(f.book("Alpha").lastReadAt, stamps.first)
    }

    // MARK: The UI test fixture (plan section 3.8)

    /// The states sam's UI tests are written against, built the way the app builds them.
    func testTheUITestFixtureHoldsTheStatesThePlanNames() throws {
        let calendar = ReadingGoalStore.gregorian(.current)
        func state(_ name: String, today: LocalDay) throws -> (BooksGoalSummary?, [Book], ReadingGoalStore) {
            let root = try temporaryFolder("LeafGoalFixture")
            let books = try UITestGoalFixture.books([], disk: try LibraryDisk(root: root), fixture: name)
            let defaults = try XCTUnwrap(UserDefaults(suiteName: "LeafGoalFixture.\(UUID().uuidString)"))
            let noon = try XCTUnwrap(today.date(in: calendar))
            let store = ReadingGoalStore(directory: nil, defaults: defaults, calendar: calendar, now: { noon })
            if let file = UITestGoalFixture.file(name, calendar: calendar) { store.seed(file) }
            return (store.summary(year: 2027, library: books), books, store)
        }
        // december: no goal; three Library finishes in 2026 for the tick sheet, two of them uncertain.
        let (none, decemberBooks, december) = try state("december", today: LocalDay(year: 2026, month: 12, day: 20))
        XCTAssertNil(none)
        let ticks = december.candidates(year: 2026, library: decemberBooks)
        XCTAssertEqual(ticks.map(\.title), ["Quiet Rivers", "觉醒年代", "Winter Light"])
        XCTAssertEqual(ticks.map(\.uncertain), [true, true, false])
        XCTAssertEqual(ticks.map(\.day), [LocalDay(year: 2026, month: 3, day: 14), LocalDay(year: 2026, month: 8, day: 2), LocalDay(year: 2026, month: 12, day: 9)])
        XCTAssertEqual(december.candidates(year: 2027, library: decemberBooks), [])

        // feb: three counted, one waiting, 城南旧事 being read again, Night Ferry not in the Library.
        let (febSummary, febBooks, _) = try state("feb", today: LocalDay(year: 2027, month: 2, day: 11))
        let feb = try XCTUnwrap(febSummary)
        XCTAssertEqual(feb.target, 12); XCTAssertEqual(feb.phase, .open); XCTAssertEqual(feb.paceStart, LocalDay(year: 2027, month: 1, day: 1))
        XCTAssertEqual(feb.counted.map(\.title), ["Night Ferry", "城南旧事", "The Glass Orchard"])
        XCTAssertEqual(feb.counted.map(\.day.day), [6, 29, 11])
        XCTAssertEqual(feb.counted.map(\.kind), [.byHand, .byReading, .byReading])
        XCTAssertEqual(feb.waiting.map(\.title), ["平凡的世界"]); XCTAssertEqual(feb.waiting.first?.day, LocalDay(year: 2027, month: 2, day: 2))
        XCTAssertEqual(feb.countedBeforeStart, 0)
        XCTAssertFalse(febBooks.contains { $0.title == "Night Ferry" })
        let chengnan = try XCTUnwrap(febBooks.first { $0.title == "城南旧事" })
        XCTAssertNil(chengnan.finishedAt); XCTAssertTrue(chengnan.isOnContinueReading, "Being read again")
        XCTAssertEqual(febBooks.first { $0.title == "The Glass Orchard" }?.fingerprint, feb.counted.last?.book)

        let june = try XCTUnwrap(try state("june", today: LocalDay(year: 2027, month: 6, day: 20)).0)
        XCTAssertEqual(june.count, 4); XCTAssertEqual(june.waiting, []); XCTAssertEqual(june.phase, .open)
        let closed = try XCTUnwrap(try state("closed", today: LocalDay(year: 2028, month: 1, day: 1)).0)
        XCTAssertEqual(closed.count, 9); XCTAssertEqual(closed.phase, .closed); XCTAssertEqual(closed.target, 12)

        // The other device's copies merge with this device's feb goal.
        let local = try XCTUnwrap(UITestGoalFixture.file("feb", calendar: calendar))
        func merged(_ change: String) throws -> BooksGoal? {
            local.merged(with: try XCTUnwrap(UITestGoalFixture.otherDeviceFile(change, calendar: calendar))).goal(2027)
        }
        XCTAssertEqual(try merged("takeOff")?.countedFinishes.map(\.title), ["Night Ferry", "城南旧事"])
        XCTAssertEqual(try merged("target")?.target.value, 15)
        XCTAssertEqual(try merged("target")?.countedFinishes.count, 3)
        XCTAssertNil(try merged("erase"))
        XCTAssertNil(UITestGoalFixture.otherDeviceFile("other", calendar: calendar))
    }
}
