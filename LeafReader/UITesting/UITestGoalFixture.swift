#if DEBUG
import CryptoKit
import Foundation
import UIKit

/// Set reading goal for UI tests (plan section 3.8).
///
/// `LEAF_UI_GOAL_CLOCK=2027-02-11`: noon of that day is "today" for the goal store, moving on
/// from launch as time passes. Without it, each fixture brings its own day (below).
///
/// `LEAF_UI_GOAL_FIXTURE`:
///
/// | Value | Goal | Library | Clock unless set |
/// |---|---|---|---|
/// | `december` | none | Winter Light finished 9 Dec 2026, Quiet Rivers 14 Mar 2026, 觉醒年代 2 Aug 2026 | 2026-12-20 |
/// | `feb` | 2027, target 12, pace from 1 Jan. Counted: The Glass Orchard 11 Feb; 城南旧事 29 Jan, being read again; Night Ferry 6 Jan by hand, not in the Library. Waiting: 平凡的世界, finished 2 Feb with no record | The Glass Orchard, 城南旧事, 平凡的世界 | 2027-02-11 |
/// | `june` | as `feb`, with 平凡的世界 counted too: four | as `feb` | 2027-06-20 |
/// | `closed` | as `june`, with five more books finished and since removed: nine | as `feb` | 2028-01-01 |
/// | `newer` | a file a newer Leaf wrote, so goals are unavailable | the samples | the real one |
///
/// `LEAF_UI_GOAL_OTHER_DEVICE`, with the sync fixture: the `feb` goal as another device left it
/// in the sync folder, after one change: `takeOff` (The Glass Orchard taken off), `erase` (the
/// goal erased) or `target` (the number raised to 15). Add `,background` to leave the file only
/// when Leaf first goes to the background, so a test can see the change arrive. Without a goal
/// fixture, the goal arrives on this device only by sync.
///
/// Seeded once: a relaunch with the same test ID keeps whatever the test changed since.
enum UITestGoalFixture {
    /// The device that set the fixture's goal, and the other device of `LEAF_UI_GOAL_OTHER_DEVICE`.
    static let settingDevice = UUID(uuidString: "60A1F1C5-0000-4000-8000-000000000001")!
    static let otherDevice = UUID(uuidString: "60A1F1C5-0000-4000-8000-000000000002")!

    struct FixtureBook {
        var title: String
        var author: String
        var finished: (month: Int, day: Int, year: Int)
        var kind: CountedFinish.Kind
        var inLibrary = true
        /// In the Library, started again: not finished there, on its way through.
        var readingAgain = false
        var text: String { "\(title)\n\n\(title), by \(author). A book made up for the Set reading goal test.\n" }
        var fingerprint: String { SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined() }
    }

    static let winterLight = FixtureBook(title: "Winter Light", author: "Ines Calder", finished: (12, 9, 2026), kind: .byReading)
    static let quietRivers = FixtureBook(title: "Quiet Rivers", author: "Tomas Brand", finished: (3, 14, 2026), kind: .byReading)
    static let juexing = FixtureBook(title: "觉醒年代", author: "龙平平", finished: (8, 2, 2026), kind: .byReading)
    static let glassOrchard = FixtureBook(title: "The Glass Orchard", author: "Mira Holt", finished: (2, 11, 2027), kind: .byReading)
    static let chengnan = FixtureBook(title: "城南旧事", author: "林海音", finished: (1, 29, 2027), kind: .byReading, readingAgain: true)
    static let nightFerry = FixtureBook(title: "Night Ferry", author: "Leaf Editions", finished: (1, 6, 2027), kind: .byHand, inLibrary: false)
    static let pingfan = FixtureBook(title: "平凡的世界", author: "路遥", finished: (2, 2, 2027), kind: .confirmed)
    /// Finished in 2027 and since removed, for `closed`.
    static let removed: [FixtureBook] = [
        ("Harbour Lights", "Ada Quill", 3, 18), ("The Long Field", "Owen Pike", 5, 2), ("Salt and Cedar", "June Arlo", 7, 30),
        ("北方的河", "张承志", 9, 12), ("A Quiet Year", "Leaf Editions", 11, 21)
    ].map { FixtureBook(title: $0.0, author: $0.1, finished: ($0.2, $0.3, 2027), kind: .byReading, inLibrary: false) }

    static var fixture: String? { UITesting.value(.goalFixture) }
    static var otherDeviceChange: (change: String, background: Bool)? {
        guard let value = UITesting.value(.goalOtherDevice) else { return nil }
        let parts = value.split(separator: ",").map(String.init)
        return (parts.first ?? "", parts.contains("background"))
    }
    static var isActive: Bool { fixture != nil || otherDeviceChange != nil || UITesting.value(.goalClock) != nil }

    /// The day the goal store calls today at launch.
    static var clockDay: LocalDay? {
        if let value = UITesting.value(.goalClock) {
            let parts = value.split(separator: "-").compactMap { Int($0) }
            if parts.count == 3 { return LocalDay(year: parts[0], month: parts[1], day: parts[2]) }
        }
        switch fixture {
        case "december": return LocalDay(year: 2026, month: 12, day: 20)
        case "june": return LocalDay(year: 2027, month: 6, day: 20)
        case "closed": return LocalDay(year: 2028, month: 1, day: 1)
        case "feb": return LocalDay(year: 2027, month: 2, day: 11)
        default: return otherDeviceChange == nil ? nil : LocalDay(year: 2027, month: 2, day: 11)
        }
    }

    /// Noon of the fixture's day, moving on from launch as time passes.
    static func clock(calendar: Calendar) -> (() -> Date)? {
        guard let day = clockDay, let anchor = day.date(in: calendar) else { return nil }
        let launched = Date()
        return { anchor.addingTimeInterval(Date().timeIntervalSince(launched)) }
    }

    // MARK: The Library

    static func libraryBooks(_ fixture: String?) -> [FixtureBook] {
        switch fixture {
        case "december": return [winterLight, quietRivers, juexing]
        case "feb", "june", "closed": return [glassOrchard, chengnan, pingfan]
        default: return []
        }
    }

    /// Plain-text books for the fixture, made like an import, with their finishes, at 9:00 local time.
    @MainActor static func books(_ existing: [Book], disk: LibraryDisk, fixture: String? = UITestGoalFixture.fixture) throws -> [Book] {
        var books = existing
        let calendar = ReadingGoalStore.gregorian(.current)
        for fixtureBook in libraryBooks(fixture) where !books.contains(where: { $0.title == fixtureBook.title }) {
            let url = disk.root.appendingPathComponent("Goal Fixture \(books.count).txt")
            try Data(fixtureBook.text.utf8).write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            var book = try disk.prepareImport(url, existing: Set(books.map(\.fingerprint)))
            book.title = fixtureBook.title; book.author = fixtureBook.author
            book.metadataVersion = BookMetadataLoader.version
            let finished = instant(fixtureBook, calendar: calendar)
            book.lastOpenedAt = finished; book.lastReadAt = finished; book.positionUpdatedAt = finished
            if fixtureBook.readingAgain {
                book.progress = 0.12; book.finishedUpdatedAt = finished.addingTimeInterval(86_400 * 5)
                book.lastReadAt = book.finishedUpdatedAt; book.lastOpenedAt = book.finishedUpdatedAt
            } else {
                book.progress = 1; book.finishedAt = finished; book.finishedUpdatedAt = finished
            }
            books.append(book)
        }
        return books
    }

    static func instant(_ book: FixtureBook, calendar: Calendar) -> Date {
        calendar.date(from: DateComponents(year: book.finished.year, month: book.finished.month, day: book.finished.day, hour: 9)) ?? Date()
    }

    // MARK: The goal

    /// The fixture's goal file, as the device that set it wrote it.
    static func file(_ fixture: String, calendar: Calendar, fingerprint: (FixtureBook) -> String = { $0.fingerprint }) -> BooksGoalFile? {
        let counted: [FixtureBook]
        switch fixture {
        case "feb": counted = [glassOrchard, chengnan, nightFerry]
        case "june": counted = [glassOrchard, chengnan, nightFerry, pingfan]
        case "closed": counted = [glassOrchard, chengnan, nightFerry, pingfan] + removed
        default: return nil
        }
        let created = calendar.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 10)) ?? Date()
        let finishes = counted.enumerated().map { index, book in
            let at = instant(book, calendar: calendar)
            return CountedFinish(id: UUID(uuidString: String(format: "60A1F1C5-0000-4000-8000-1000000000%02d", index))!,
                                 book: fingerprint(book), title: book.title, author: book.author, at: at,
                                 day: LocalDay(at, calendar: calendar), kind: book.kind, uncertain: false,
                                 device: settingDevice)
        }
        let goal = BooksGoal(year: 2027, generation: 0, paceStart: LocalDay(year: 2027, month: 1, day: 1), createdAt: created,
                             createdBy: settingDevice, target: GoalStamped(value: 12, revision: 1, at: created, device: settingDevice),
                             finishes: finishes, corrections: [], off: [:])
        return BooksGoalFile(schema: BooksGoalFile.currentSchema, goals: [goal], erased: [:])
    }

    /// Before the store reads its folder.
    static func writeNewer(to directory: URL) {
        guard fixture == "newer" else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? Data("{\"schema\": \(BooksGoalFile.currentSchema + 1)}".utf8).write(to: directory.appendingPathComponent("books.json"))
    }

    @MainActor static func seed(_ store: ReadingGoalStore, library: LibraryStore) {
        guard let fixture, store.file.isEmpty else { return }
        // A Library book's fingerprint is the one its record carries, should another fixture have made it.
        let byTitle = Dictionary(library.books.map { ($0.title, $0.fingerprint) }, uniquingKeysWith: { first, _ in first })
        guard let file = file(fixture, calendar: store.calendar, fingerprint: { byTitle[$0.title] ?? $0.fingerprint }) else { return }
        store.seed(file)
    }

    /// Writes the other device's copy of the `feb` goal into the sync fixture's folder.
    static func seedOtherDevice(in folder: SyncFolder) {
        guard let other = otherDeviceChange else { return }
        let write = {
            guard let file = otherDeviceFile(other.change, calendar: ReadingGoalStore.gregorian(.current)) else { return }
            try? FileManager.default.createDirectory(at: folder.goals, withIntermediateDirectories: true)
            if let data = try? ReadingGoalStore.encode(file) { try? data.write(to: folder.goalBooks, options: .atomic) }
        }
        if other.background {
            observer = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                                              object: nil, queue: .main) { _ in write() }
        } else { write() }
    }
    private static var observer: NSObjectProtocol?

    /// The `feb` goal as the other device left it after one change.
    static func otherDeviceFile(_ change: String, calendar: Calendar) -> BooksGoalFile? {
        guard var file = file("feb", calendar: calendar), var goal = file.goals.first else { return nil }
        let changedAt = calendar.date(from: DateComponents(year: 2027, month: 2, day: 10, hour: 18)) ?? Date()
        switch change {
        case "takeOff":
            goal.off[glassOrchard.fingerprint] = GoalStamped(value: true, revision: 1, at: changedAt, device: otherDevice)
            file.goals = [goal]
        case "erase":
            file.goals = []
            file.erased[goal.key] = changedAt
        case "target":
            goal.target = GoalStamped(value: 15, revision: 2, at: changedAt, device: otherDevice)
            file.goals = [goal]
        default: return nil
        }
        return file
    }
}
#endif
