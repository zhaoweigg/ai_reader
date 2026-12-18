import Combine
import CryptoKit
import Foundation
import SwiftUI
import UIKit

extension EnvironmentValues {
    /// Set reading goal: what the screens read. Nil in previews and in views shown without the app.
    @Entry var readingGoals: (any ReadingGoalQuerying)? = nil
}

/// Set reading goal, Books this year: the counted-books list.
///
/// One file, `Application Support/ReadingGoals/books.json`, holds every year's goal: the number,
/// the day its pace starts, the finishes that count with each book's title and author, the
/// corrections, the books taken off and the markers of erased goals. It is **in** the device
/// backup, like Reading statistics. With sync on, the same file travels as `Goals/books.json`
/// and is merged with every other device's copy (`BooksGoalFile.merged(with:)`).
///
/// A finish is written at the moment it happens, by the Library (`ReadingGoalWriting`), and only
/// when a goal exists for the year of its local day: nothing is kept before a goal is set. The
/// goal never reads Reading statistics, and never reads a Library finish back later except to
/// offer it, once, as waiting.
///
/// A file written by a newer Leaf makes the store unavailable: it reads nothing, writes nothing
/// and leaves the file alone. So does a file that exists but cannot be read yet, until protected
/// data opens.
@MainActor
final class ReadingGoalStore: ObservableObject, ReadingGoalQuerying, ReadingGoalWriting {
    enum Failure: LocalizedError, Equatable {
        case unavailable, noGoal, goalExists, invalidTarget, pastYear
        var errorDescription: String? {
            switch self {
            case .unavailable: "Reading goals can't be read right now. Try again after unlocking this device."
            case .noGoal: "This goal is no longer here. It may have been erased on another device."
            case .goalExists: "A goal for this year already exists. Reopen Reading goals."
            case .invalidTarget: "Choose a number from \(ReadingGoalRules.targets.lowerBound) to \(ReadingGoalRules.targets.upperBound)."
            case .pastYear: "That year is over."
            }
        }
    }

    enum Keys {
        /// This device's ID for stamps. Never the Reading statistics install ID: goals work with history off.
        static let device = "goals.device"
        /// A digest of the file last adopted from the sync folder, for "Changes waiting to sync".
        static let syncedDigest = "goals.syncedDigest"
    }

    /// Application Support is not shown in Files; tests keep it inside their own root.
    nonisolated static func directory(in root: URL? = nil) -> URL {
        let base = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("ReadingGoals", isDirectory: true)
    }

    /// Goals are kept in calendar years, whatever calendar the phone shows.
    nonisolated static func gregorian(_ zone: TimeZone = .autoupdatingCurrent) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }

    @Published private(set) var file = BooksGoalFile()
    @Published private(set) var isAvailable = true
    @Published private(set) var syncState = GoalSyncState.off
    /// True when the file on disk was written by a newer Leaf.
    private(set) var isNewer = false
    /// Called after this device changes the list, so iCloud sync can follow.
    var onChange: (() -> Void)?
    let calendar: Calendar
    let device: UUID
    var today: LocalDay { LocalDay(now(), calendar: calendar) }
    var years: [Int] { file.goals.map(\.year) }
    var changes: AnyPublisher<Void, Never> { subject.eraseToAnyPublisher() }

    private let directory: URL?
    private let defaults: UserDefaults
    private let now: () -> Date
    private let subject = PassthroughSubject<Void, Never>()
    private var connected = false
    /// The latest file is not on disk yet; written at the next chance.
    private var unsaved = false
    private var unlocked: AnyCancellable?

    private var url: URL? { directory?.appendingPathComponent("books.json") }

    /// A store kept in `directory`, or only in memory without one. `now` and `calendar` are
    /// replaced in tests.
    init(directory: URL? = nil, defaults: UserDefaults = .standard, calendar: Calendar = ReadingGoalStore.gregorian(),
         now: @escaping () -> Date = Date.init) {
        self.directory = directory
        self.defaults = defaults
        self.calendar = calendar
        self.now = now
        if let stored = defaults.string(forKey: Keys.device).flatMap(UUID.init(uuidString:)) {
            device = stored
        } else {
            device = UUID()
            defaults.set(device.uuidString, forKey: Keys.device)
        }
        reload()
        unlocked = NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.protectedDataBecameAvailable() } }
    }

    // MARK: Reading

    /// Reads the file again. A damaged file is set aside, never replaced.
    func reload() {
        guard let url else { return }
        guard FileManager.default.fileExists(atPath: url.path) else {
            setAvailable(true, newer: false, file: BooksGoalFile())
            return
        }
        guard let data = try? Data(contentsOf: url) else {
            // Exists but cannot be read yet, as before the first unlock.
            setAvailable(false, newer: false, file: BooksGoalFile())
            return
        }
        switch Self.decode(data) {
        case .newer: setAvailable(false, newer: true, file: BooksGoalFile())
        case .damaged:
            setAside(url)
            setAvailable(true, newer: false, file: BooksGoalFile())
        case .file(let stored): setAvailable(true, newer: false, file: stored.merged(with: BooksGoalFile()))
        }
    }

    enum Decoded: Equatable { case file(BooksGoalFile), newer, damaged }

    /// What a copy of the file holds: the file, one written by a newer Leaf, or nothing readable.
    nonisolated static func decode(_ data: Data) -> Decoded {
        struct Schema: Decodable { var schema: Int? }
        let decoder = JSONDecoder()
        guard let probe = try? decoder.decode(Schema.self, from: data) else { return .damaged }
        if (probe.schema ?? 1) > BooksGoalFile.currentSchema { return .newer }
        guard let file = try? decoder.decode(BooksGoalFile.self, from: data) else { return .damaged }
        return .file(file)
    }

    nonisolated static func encode(_ file: BooksGoalFile) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(file)
    }

    private func setAvailable(_ available: Bool, newer: Bool, file next: BooksGoalFile) {
        isAvailable = available
        isNewer = newer
        if file != next { file = next }
        unsaved = false
        refreshSyncState()
        subject.send()
    }

    private func protectedDataBecameAvailable() {
        if !isAvailable, !isNewer { reload() } else if unsaved { persist() }
    }

    // MARK: Sync

    /// Sync is on (a folder is chosen) or off.
    func setSyncConnected(_ connected: Bool) {
        self.connected = connected
        refreshSyncState()
    }

    /// The file merged in the sync folder. Merged once more with any edit made while the
    /// exchange ran; such an edit asks for another sync.
    func adopt(_ merged: BooksGoalFile) {
        guard isAvailable else { return }
        let adopted = merged.merged(with: BooksGoalFile())
        defaults.set(Self.digest(adopted), forKey: Keys.syncedDigest)
        let next = file.merged(with: adopted)
        if next != file {
            file = next
            persist()
            subject.send()
        }
        refreshSyncState()
        if next != adopted { onChange?() }
    }

    nonisolated static func digest(_ file: BooksGoalFile) -> String {
        let data = (try? encode(file)) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func refreshSyncState() {
        let next: GoalSyncState
        if !connected { next = .off }
        else {
            let synced = defaults.string(forKey: Keys.syncedDigest)
            next = synced == nil ? (file.isEmpty ? .synced : .waiting) : synced == Self.digest(file) ? .synced : .waiting
        }
        if syncState != next { syncState = next; subject.send() }
    }

    // MARK: Queries

    func phase(of year: Int) -> GoalPhase {
        let today = today
        return today.year < year ? .upcoming : today.year == year ? .open : .closed
    }

    func summary(year: Int, library: [Book]) -> BooksGoalSummary? {
        guard isAvailable, let goal = file.goal(year) else { return nil }
        let counted = goal.countedFinishes.map {
            CountedBook(book: $0.book, title: $0.title, author: $0.author, day: $0.day, kind: $0.kind, uncertain: $0.uncertain)
        }
        return BooksGoalSummary(year: year, generation: goal.generation, target: goal.target.value, paceStart: goal.paceStart,
                                phase: phase(of: year), counted: counted, waiting: waiting(goal, library: library),
                                countedBeforeStart: counted.filter { $0.day < goal.paceStart }.count,
                                leftOut: leftOut(goal, library: library))
    }

    func candidates(year: Int, library: [Book]) -> [FinishCandidate] {
        guard isAvailable else { return [] }
        if let goal = file.goal(year) { return waiting(goal, library: library) }
        return libraryFinishes(year: year, library: library)
    }

    /// Library finishes in the year, on this device's calendar, earliest first.
    private func libraryFinishes(year: Int, library: [Book]) -> [FinishCandidate] {
        library.compactMap { book -> FinishCandidate? in
            guard let at = book.finishedAt else { return nil }
            let day = LocalDay(at, calendar: calendar)
            guard day.year == year else { return nil }
            return FinishCandidate(book: book.fingerprint, title: book.title, author: book.author, at: at, day: day,
                                   uncertain: Self.isUncertain(day))
        }
        .sorted { ($0.day, $0.at, $0.book) < ($1.day, $1.at, $1.book) }
    }

    /// A date before 7 December 2026 is a best guess; so is one within a day of the year's turn,
    /// which another time zone may place in the other year.
    nonisolated static func isUncertain(_ day: LocalDay) -> Bool {
        day < ReadingGoalRules.datedFinishesBegin || (day.month == 12 && day.day == 31) || (day.month == 1 && day.day == 1)
    }

    /// A Library finish in the goal's year with no decision in the goal: no standing finish, no
    /// correction for that instant, not left out.
    private func waiting(_ goal: BooksGoal, library: [Book]) -> [FinishCandidate] {
        libraryFinishes(year: goal.year, library: library).filter { candidate in
            !goal.hasStandingFinish(candidate.book) && !goal.hasCorrection(book: candidate.book, at: candidate.at) && !goal.isOff(candidate.book)
        }
    }

    /// The books left out or taken off that would count again: each with its earliest standing
    /// finish in the goal or, when the goal holds none, its Library finish in the goal's year.
    private func leftOut(_ goal: BooksGoal, library: [Book]) -> [FinishCandidate] {
        var putBack = goal
        putBack.off = [:]
        var found = Dictionary(uniqueKeysWithValues: putBack.countedFinishes.filter { goal.isOff($0.book) }.map {
            ($0.book, FinishCandidate(book: $0.book, title: $0.title, author: $0.author, at: $0.at, day: $0.day, uncertain: $0.uncertain))
        })
        for candidate in libraryFinishes(year: goal.year, library: library)
        where goal.isOff(candidate.book) && found[candidate.book] == nil && !goal.hasCorrection(book: candidate.book, at: candidate.at) {
            found[candidate.book] = candidate
        }
        return found.values.sorted { ($0.day, $0.at, $0.book) < ($1.day, $1.at, $1.book) }
    }

    // MARK: Changes from the screens

    func setGoal(year: Int, target: Int, count: [FinishCandidate], leaveOut: [FinishCandidate]) throws {
        try change { file, now in
            guard ReadingGoalRules.targets.contains(target) else { throw Failure.invalidTarget }
            guard file.goal(year) == nil else { throw Failure.goalExists }
            let today = LocalDay(now, calendar: calendar)
            guard today.year <= year else { throw Failure.pastYear }
            let paceStart = today.year < year ? LocalDay(year: year, month: 1, day: 1) : today
            var goal = BooksGoal(year: year, generation: file.nextGeneration(year), paceStart: paceStart, createdAt: now, createdBy: device,
                                 target: stamp(target, after: nil, at: now), finishes: [], corrections: [], off: [:])
            for candidate in count where candidate.day.year == year {
                goal.finishes.append(confirmed(candidate))
            }
            for candidate in leaveOut { goal.off[candidate.book] = stamp(true, after: goal.off[candidate.book], at: now) }
            file.goals.append(goal)
        }
    }

    func setTarget(year: Int, _ target: Int) throws {
        guard ReadingGoalRules.targets.contains(target) else { throw Failure.invalidTarget }
        try changeGoal(year) { goal, now in
            guard goal.target.value != target else { return }
            goal.target = stamp(target, after: goal.target, at: now)
        }
    }

    func takeOff(year: Int, book: String) throws -> GoalUndo {
        var undo: GoalUndo?
        try changeGoal(year) { goal, now in
            goal.off[book] = stamp(true, after: goal.off[book], at: now)
            undo = GoalUndo(year: year, generation: goal.generation, book: book)
        }
        guard let undo else { throw Failure.noGoal }
        return undo
    }

    /// Puts the book back. The undo is itself the newest edit, so it beats the Take off on every
    /// device whatever their clocks say.
    func undo(_ change: GoalUndo) throws {
        try changeGoal(change.year) { goal, now in
            guard goal.generation == change.generation else { return }
            goal.off[change.book] = stamp(false, after: goal.off[change.book], at: now)
        }
    }

    /// Also puts a book back that was left out, with a newer edit, as Undo does.
    func count(_ candidate: FinishCandidate, year: Int) throws {
        try changeGoal(year) { goal, now in
            guard candidate.day.year == year else { return }
            if goal.isOff(candidate.book) { goal.off[candidate.book] = stamp(false, after: goal.off[candidate.book], at: now) }
            if !goal.hasStandingFinish(candidate.book) { goal.finishes.append(confirmed(candidate)) }
        }
    }

    func leaveOut(_ candidate: FinishCandidate, year: Int) throws {
        try changeGoal(year) { goal, now in
            goal.off[candidate.book] = stamp(true, after: goal.off[candidate.book], at: now)
        }
    }

    /// End goal and erase this list: only a marker for the goal stays, with no titles in it.
    func erase(year: Int) throws {
        try change { file, now in
            guard let goal = file.goal(year) else { throw Failure.noGoal }
            file.erased[goal.key] = now
            file.goals.removeAll { $0.year == year }
        }
    }

    private func confirmed(_ candidate: FinishCandidate) -> CountedFinish {
        CountedFinish(id: UUID(), book: candidate.book, title: candidate.title, author: candidate.author, at: candidate.at,
                      day: candidate.day, kind: .confirmed, uncertain: candidate.uncertain, device: device)
    }

    /// A new edit takes the highest revision this device has seen for the value, plus one.
    private func stamp<Value: Codable & Equatable>(_ value: Value, after previous: GoalStamped<Value>?, at now: Date) -> GoalStamped<Value> {
        GoalStamped(value: value, revision: (previous?.revision ?? 0) + 1, at: now, device: device)
    }

    // MARK: Changes from the Library

    func bookFinished(_ book: Book, at instant: Date, zone: TimeZone, kind: CountedFinish.Kind) {
        let day = LocalDay(instant, calendar: Self.gregorian(zone))
        try? change { file, _ in
            guard let index = file.goals.firstIndex(where: { $0.year == day.year }) else { return }
            file.goals[index].finishes.append(CountedFinish(id: UUID(), book: book.fingerprint, title: book.title, author: book.author,
                                                            at: instant, day: day, kind: kind, uncertain: false, device: device))
        }
    }

    func finishTakenBack(book: String, finishedAt: Date, at instant: Date) {
        let correction = FinishCorrection(book: book, finishAt: finishedAt, at: instant)
        try? change { file, _ in
            if let index = file.goals.firstIndex(where: { goal in goal.finishes.contains { correction.names(book: $0.book, at: $0.at) } }) {
                file.goals[index].corrections.append(correction)
                return
            }
            // Not known here yet: every goal whose year the instant could fall in, anywhere on Earth.
            let years = Set([-12, 14].map { LocalDay(finishedAt, calendar: Self.gregorian(TimeZone(secondsFromGMT: $0 * 3600)!)).year })
            for index in file.goals.indices where years.contains(file.goals[index].year) {
                file.goals[index].corrections.append(correction)
            }
        }
    }

    // MARK: Writing

    private func changeGoal(_ year: Int, _ body: (inout BooksGoal, Date) throws -> Void) throws {
        try change { file, now in
            guard let index = file.goals.firstIndex(where: { $0.year == year }) else { throw Failure.noGoal }
            try body(&file.goals[index], now)
        }
    }

    /// Applies an edit and writes the file. A write that fails keeps the edit in memory and is
    /// tried again at the next change or when protected data becomes available.
    private func change(_ body: (inout BooksGoalFile, Date) throws -> Void) throws {
        guard isAvailable else { throw Failure.unavailable }
        var next = file
        try body(&next, now())
        next = next.merged(with: BooksGoalFile())
        guard next != file else { return }
        file = next
        persist()
        refreshSyncState()
        subject.send()
        onChange?()
    }

    private func persist() {
        guard let directory, let url, isAvailable, !isNewer else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Self.encode(file).write(to: url, options: .atomic)
            unsaved = false
        } catch {
            unsaved = true
        }
    }

    /// Keeps a damaged file in `Unreadable/`, so a later write can never replace it.
    private func setAside(_ url: URL) {
        guard let directory else { return }
        let aside = directory.appendingPathComponent("Unreadable", isDirectory: true)
        try? FileManager.default.createDirectory(at: aside, withIntermediateDirectories: true)
        try? FileManager.default.moveItem(at: url, to: aside.appendingPathComponent("\(Int(now().timeIntervalSince1970))-books.json"))
    }

    #if DEBUG
    /// Replaces everything with the given file, for UI test fixtures.
    func seed(_ seeded: BooksGoalFile) {
        guard isAvailable else { return }
        file = seeded.merged(with: BooksGoalFile())
        persist()
        refreshSyncState()
        subject.send()
    }
    #endif
}
