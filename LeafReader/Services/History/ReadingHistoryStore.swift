import Combine
import Foundation
import UIKit

/// Reading statistics: the history of time spent reading and listening, finishes, and the
/// counts of Ask Leaf questions. It holds no book text, no question or answer text, and no
/// place.
///
/// Kept in `Application Support/ReadingHistory/`, never in Documents, the sync folder, an
/// export or Diagnostics. Unlike Where I read's journal and Today's portion, the folder is
/// **in** the device backup, so the history survives a new phone. Only the install ID, in
/// `Device/`, is left out of the backup: a phone restored from another phone's backup gets
/// its own ID while the restored records keep the old one.
///
/// | File | Holds |
/// |---|---|
/// | `state.json` | the settings |
/// | `books.json` | the book cards |
/// | `spans-YYYY-MM.json` | closed spans, by the month of their day |
/// | `open.json` | the one open span, replaced at each checkpoint |
/// | `questions-YYYY-MM.json` | question records and recap counts, by month |
/// | `finishes.json` | finish events |
/// | `Device/install.json` | the install ID |
///
/// Every file starts with `"schema": 1`. A file with a higher schema makes the store
/// unavailable: it reads nothing, writes nothing and leaves the files alone. So does a file
/// that exists but cannot be read, as when the phone is locked, until protected data opens.
@MainActor
final class ReadingHistoryStore: ObservableObject, ReadingHistoryQuerying, ReadingHistoryWriting {
    enum Failure: Error { case unavailable, writeFailed }

    nonisolated static let schema = 1
    /// Unless-open protection: closed files are sealed while the phone is locked, and a span
    /// that ends during locked listening can still be written to a new file.
    nonisolated static let protection = FileProtectionType.completeUnlessOpen
    nonisolated static let writeOptions: Data.WritingOptions = [.atomic, .completeFileProtectionUnlessOpen]

    /// Application Support is not shown in Files; tests keep it inside their own root.
    nonisolated static func directory(in root: URL? = nil) -> URL {
        let base = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("ReadingHistory", isDirectory: true)
    }

    @Published private(set) var settings = HistorySettings()
    /// False while a file cannot be read, or a newer Leaf wrote one.
    @Published private(set) var isAvailable = true
    /// True when a file was written by a newer Leaf; the store stays unavailable.
    private(set) var isNewer = false
    let calendar: Calendar
    var today: LocalDay { LocalDay(now(), calendar: calendar) }
    var epoch: Int { settings.epoch }
    var changes: AnyPublisher<Void, Never> { subject.eraseToAnyPublisher() }

    private(set) var cards: [String: HistoryBookCard] = [:]
    private(set) var spans: [ReadingSpan] = []
    private(set) var questions: [QuestionRecord] = []
    private(set) var recaps: [RecapCount] = []
    private(set) var finishes: [FinishEvent] = []
    /// The span the clock last checkpointed, and the epoch it was written under.
    private(set) var open: (span: ReadingSpan, epoch: Int)?

    private let directory: URL?
    private let now: () -> Date
    private let subject = PassthroughSubject<Void, Never>()
    private var installID: UUID?
    /// Files whose latest contents are not on disk yet; written at the next chance.
    private var dirty: Set<FileKey> = []
    private var unlocked: AnyCancellable?

    /// A store kept in `directory`, or only in memory without one. `calendar` decides the
    /// local day and the week's first day; `now` is replaced in tests.
    init(directory: URL? = nil, calendar: Calendar = .autoupdatingCurrent, now: @escaping () -> Date = Date.init) {
        self.directory = directory
        self.calendar = calendar
        self.now = now
        guard directory != nil else { return }
        reload()
        unlocked = NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.protectedDataBecameAvailable() } }
    }

    // MARK: Gates

    func records(_ book: String?) -> Bool {
        guard isAvailable, settings.enabled, !settings.paused else { return false }
        return book.map { !settings.leftOut.contains($0) } ?? true
    }

    /// The install ID, made the first time it is needed and kept out of the backup.
    var install: UUID {
        if let installID { return installID }
        let made = UUID()
        installID = made
        persist([.install])
        return made
    }

    // MARK: Settings

    func setEnabled(_ enabled: Bool) {
        changeSettings { settings in
            settings.enabled = enabled
            settings.offerAnswered = true
            if enabled, settings.since == nil { settings.since = today }
        }
    }

    func answerOffer(keep: Bool) {
        changeSettings { settings in
            settings.offerAnswered = true
            if keep {
                settings.enabled = true
                if settings.since == nil { settings.since = today }
            }
        }
    }

    func setPaused(_ paused: Bool) { changeSettings { $0.paused = paused } }

    func setLeftOut(_ book: String, _ leftOut: Bool) {
        changeSettings { settings in
            settings.leftOut.removeAll { $0 == book }
            if leftOut { settings.leftOut.append(book) }
        }
    }

    private func changeSettings(_ body: (inout HistorySettings) -> Void) {
        guard isAvailable else { return }
        var next = settings
        body(&next)
        guard next != settings else { return }
        let wasRecording = settings.enabled && !settings.paused
        let willRecord = next.enabled && !next.paused
        if wasRecording, !willRecord {
            next.gaps = (next.gaps ?? []) + [HistoryGap(from: today, to: nil)]
        } else if !willRecord, settings.since == nil, next.since != nil,
                  let yesterday = calendar.date(byAdding: .day, value: -1, to: now()) {
            // Enabling history with Pause already on has no partially recorded first day.
            next.gaps = [HistoryGap(from: LocalDay(yesterday, calendar: calendar), to: nil)]
        } else if !wasRecording, willRecord {
            if let open = next.gaps?.lastIndex(where: { $0.to == nil }) {
                next.gaps?[open].to = today
            } else if next.gaps?.isEmpty == true, let since = settings.since {
                // A clear while recording was off removed the open gap and reset the start day.
                next.gaps = [HistoryGap(from: since, to: today)]
            }
        }
        next.gaps = recentGaps(next.gaps)
        settings = next
        persist([.state])
        subject.send()
    }

    private func recentGaps(_ gaps: [HistoryGap]?) -> [HistoryGap]? {
        guard let earlier = calendar.date(byAdding: .weekOfYear, value: -2, to: now()),
              let first = HistoryCounting.week(containing: LocalDay(earlier, calendar: calendar), calendar: calendar).first
        else { return gaps }
        return gaps?.filter { $0.to.map { $0 >= first } ?? true }
    }

    // MARK: Clearing

    /// Deletes one book's spans, questions, recap counts, finish events and card, and raises
    /// the epoch so nothing in flight is written afterwards.
    func clear(book: String) throws {
        guard isAvailable else { throw Failure.unavailable }
        var keys: Set<FileKey> = [.state, .books, .finishes]
        keys.formUnion(spans.filter { $0.book == book }.map { .spans(Self.month($0.day)) })
        keys.formUnion(questions.filter { $0.book == book }.map { .questions(Self.month($0.day)) })
        keys.formUnion(recaps.filter { $0.book == book }.map { .questions(Self.month($0.day)) })
        spans.removeAll { $0.book == book }
        questions.removeAll { $0.book == book }
        recaps.removeAll { $0.book == book }
        finishes.removeAll { $0.book == book }
        cards[book] = nil
        if open?.span.book == book { open = nil; keys.insert(.open) }
        settings.epoch += 1
        let written = persist(keys)
        subject.send()
        if !written { throw Failure.writeFailed }
    }

    /// Deletes every record, raises the epoch and starts the history again from today. The
    /// settings and the install ID stay.
    func clearAll() throws {
        guard isAvailable else { throw Failure.unavailable }
        var keys: Set<FileKey> = [.state, .books, .finishes, .open]
        keys.formUnion(spans.map { .spans(Self.month($0.day)) })
        keys.formUnion(questions.map { .questions(Self.month($0.day)) })
        keys.formUnion(recaps.map { .questions(Self.month($0.day)) })
        cards = [:]; spans = []; questions = []; recaps = []; finishes = []; open = nil
        settings.epoch += 1
        settings.since = today
        settings.gaps = []
        let written = persist(keys)
        subject.send()
        if !written { throw Failure.writeFailed }
    }

    // MARK: Writing

    func noteBook(_ card: HistoryBookCard) {
        guard records(card.fingerprint) else { return }
        var next = cards[card.fingerprint] ?? card
        next.title = card.title
        next.author = card.author
        guard next != cards[card.fingerprint] else { return }
        cards[card.fingerprint] = next
        persist([.books])
        subject.send()
    }

    func checkpoint(_ span: ReadingSpan, epoch: Int) {
        guard epoch == settings.epoch, records(span.book) else { return }
        open = (span, epoch)
        persist([.open])
    }

    /// Files a closed span. A span closed because recording stopped is still kept: it was
    /// read before the switch.
    func close(_ span: ReadingSpan, epoch: Int) {
        guard isAvailable, epoch == settings.epoch, records(span.book) || (span.end == .stopped && settings.enabled) else { return }
        var keys: Set<FileKey> = [.spans(Self.month(span.day))]
        if let index = spans.firstIndex(where: { $0.id == span.id }) {
            keys.insert(.spans(Self.month(spans[index].day)))
            spans[index] = span
        } else {
            spans.append(span)
        }
        if open != nil { open = nil; keys.insert(.open) }
        persist(keys)
        subject.send()
    }

    func logFinish(book: String, kind: FinishEvent.Kind, at: Date, zone: TimeZone) {
        guard records(book) else { return }
        var zoned = calendar
        zoned.timeZone = zone
        finishes.append(FinishEvent(id: UUID(), book: book, install: install, at: at, day: LocalDay(at, calendar: zoned),
                                    utcOffset: zone.secondsFromGMT(for: at), kind: kind))
        persist([.finishes])
        subject.send()
    }

    func beginQuestion(_ record: QuestionRecord) -> Bool {
        guard records(record.book) else { return false }
        // A question already begun keeps its attempts.
        guard !questions.contains(where: { $0.id == record.id }) else { return true }
        questions.append(record)
        persist([.questions(Self.month(record.day))])
        subject.send()
        return true
    }

    func updateQuestion(_ id: UUID, epoch: Int, _ change: (inout QuestionRecord) -> Void) {
        guard epoch == settings.epoch, let index = questions.firstIndex(where: { $0.id == id }),
              records(questions[index].book) else { return }
        let before = questions[index]
        var next = before
        change(&next)
        next.id = before.id
        guard next != before else { return }
        questions[index] = next
        persist([.questions(Self.month(before.day)), .questions(Self.month(next.day))])
        subject.send()
    }

    func noteRecap(book: String?, day: LocalDay, epoch: Int) {
        guard epoch == settings.epoch, records(book) else { return }
        if let index = recaps.firstIndex(where: { $0.day == day && $0.book == book }) {
            recaps[index].count += 1
        } else {
            recaps.append(RecapCount(day: day, book: book, count: 1))
        }
        persist([.questions(Self.month(day))])
        subject.send()
    }

    // MARK: Queries

    func hasHistory(book: String) -> Bool {
        cards[book] != nil || spans.contains { $0.book == book } || questions.contains { $0.book == book }
            || finishes.contains { $0.book == book } || recaps.contains { $0.book == book }
    }

    /// The card of a book, or a blank one for a book with records but no card.
    func card(_ book: String) -> HistoryBookCard {
        if let card = cards[book] { return card }
        let first = (spans.filter { $0.book == book }.map(\.day) + questions.filter { $0.book == book }.map(\.day)).min()
        return HistoryBookCard(fingerprint: book, title: "", author: "", format: .epub, language: nil,
                               firstRecorded: first ?? today, startedHere: false)
    }

    func week(containing day: LocalDay, rule: HistoryRule) -> WeekSummary {
        let days = HistoryCounting.week(containing: day, calendar: calendar)
        let inWeek = Set(days)
        let cells = HistoryCounting.cells(spans.lazy.filter { inWeek.contains($0.day) }, rule: rule)
        let asked = questions.filter { inWeek.contains($0.day) }
        func row(_ day: LocalDay, book: String?) -> DayMinutes {
            func minutes(_ mode: HistoryMode) -> Int {
                cells.reduce(0) { sum, cell in
                    cell.key.day == day && cell.key.mode == mode && (book == nil || cell.key.book == book) ? sum + cell.value : sum
                }
            }
            let count = asked.filter { $0.day == day && (book == nil || $0.book == book) }.count
            return DayMinutes(day: day, read: minutes(.read), listened: minutes(.listened), questions: count)
        }
        let fingerprints = Set(cells.keys.map(\.book)).union(asked.compactMap(\.book))
        let books = fingerprints.compactMap { book -> BookWeek? in
            let rows = days.map { row($0, book: book) }.filter { $0.total > 0 || $0.questions > 0 }
            return rows.isEmpty ? nil : BookWeek(card: card(book), days: rows)
        }.sorted { lhs, rhs in
            let left = lhs.read + lhs.listened, right = rhs.read + rhs.listened
            if left != right { return left > right }
            if lhs.questions != rhs.questions { return lhs.questions > rhs.questions }
            return (lhs.card.title, lhs.card.fingerprint) < (rhs.card.title, rhs.card.fingerprint)
        }
        return WeekSummary(days: days.map { row($0, book: nil) }, books: books,
                           outsideQuestions: asked.filter { $0.book == nil }.count, since: settings.since,
                           recaps: recapCount(in: inWeek))
    }

    func recordingDays(among days: [LocalDay]) -> [LocalDay] {
        guard isAvailable, let since = settings.since else { return [] }
        let gaps = settings.gaps ?? []
        // A clear during a pause erases the open gap and moves the history start forward.
        if settings.gaps == [], !records(nil) {
            return days.filter { $0 == since }
        }
        return days.filter { day in day >= since && !gaps.contains { $0.excludes(day) } }
    }

    func askLeaf(weekContaining day: LocalDay) -> AskLeafWeek {
        let days = HistoryCounting.week(containing: day, calendar: calendar)
        let inWeek = Set(days)
        let asked = questions.filter { inWeek.contains($0.day) }
        func count(_ outcome: QuestionRecord.Outcome) -> Int { asked.filter { $0.outcome == outcome }.count }
        func rows(_ records: [QuestionRecord]) -> [DayMinutes] {
            days.map { day in DayMinutes(day: day, read: 0, listened: 0, questions: records.filter { $0.day == day }.count) }
        }
        let books = Dictionary(grouping: asked, by: \.book).map { book, records in
            (AskLeafBook(card: book.map(card), days: rows(records).filter { $0.questions > 0 }), records.count)
        }.sorted { lhs, rhs in
            if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
            // Outside a book comes after the books with as many questions.
            switch (lhs.0.card, rhs.0.card) {
            case (nil, _): return false
            case (_, nil): return true
            case let (left?, right?): return (left.title, left.fingerprint) < (right.title, right.fingerprint)
            }
        }.map(\.0)
        var ways: [QuestionRecord.Asked: Int] = [:]
        for way in QuestionRecord.Asked.allCases { ways[way] = asked.filter { $0.asked == way }.count }
        var models: [String: ModelTokens] = [:]
        var order: [String] = []
        for attempt in asked.flatMap(\.attempts) {
            if models[attempt.model] == nil { order.append(attempt.model) }
            var tokens = models[attempt.model] ?? ModelTokens(model: attempt.model, input: nil, output: nil, requests: 0, reported: 0)
            tokens.requests += attempt.requests
            tokens.reported += attempt.reported
            if let input = attempt.input { tokens.input = (tokens.input ?? 0) + input }
            if let output = attempt.output { tokens.output = (tokens.output ?? 0) + output }
            models[attempt.model] = tokens
        }
        let modelRows = order.compactMap { models[$0] }.enumerated().sorted { lhs, rhs in
            lhs.element.requests != rhs.element.requests ? lhs.element.requests > rhs.element.requests : lhs.offset < rhs.offset
        }.map(\.element)
        return AskLeafWeek(days: rows(asked),
                           answered: count(.answered), cutShort: count(.cutShort), failed: count(.failed), stopped: count(.stopped),
                           unresolved: asked.filter { $0.outcome == nil || $0.outcome == .unknown }.count,
                           books: books, asked: ways, dictated: asked.filter(\.dictated).count,
                           searchedOrRead: asked.filter { $0.outcome == .answered && HistoryCounting.searchedOrRead($0) }.count,
                           recaps: recapCount(in: inWeek),
                           models: modelRows)
    }

    private func recapCount(in days: Set<LocalDay>) -> Int {
        recaps.filter { days.contains($0.day) }.reduce(0) { $0 + $1.count }
    }

    func receipt(rule: HistoryRule) -> HistoryReceipt {
        HistoryReceipt(since: settings.since, minutes: HistoryCounting.cells(spans, rule: rule).values.reduce(0, +),
                       questions: questions.count)
    }

    // MARK: Files

    enum FileKey: Hashable {
        case state, books, open, finishes, install
        case spans(String), questions(String)

        var name: String {
            switch self {
            case .state: return "state.json"
            case .books: return "books.json"
            case .open: return "open.json"
            case .finishes: return "finishes.json"
            case .install: return "Device/install.json"
            case .spans(let month): return "spans-\(month).json"
            case .questions(let month): return "questions-\(month).json"
            }
        }
    }

    nonisolated static func month(_ day: LocalDay) -> String { String(format: "%04d-%02d", day.year, day.month) }

    private struct SchemaProbe: Decodable { var schema: Int }
    private struct StateFile: Codable { var settings: HistorySettings }
    private struct BooksFile: Codable { var books: Lossy<HistoryBookCard> }
    private struct SpansFile: Codable { var spans: Lossy<ReadingSpan> }
    private struct OpenFile: Codable { var epoch: Int; var span: ReadingSpan }
    private struct QuestionsFile: Codable {
        var questions: Lossy<QuestionRecord>
        var recaps: Lossy<RecapCount>
    }
    private struct FinishesFile: Codable { var finishes: Lossy<FinishEvent> }
    private struct InstallFile: Codable { var install: UUID }

    private enum ReadFailure: Error { case newer, damaged }

    /// Reads every file again. Nothing on disk changes, except that a span left open by a
    /// crash is filed as closed.
    func reload() {
        guard let directory else { return }
        let manager = FileManager.default
        var loaded = (settings: HistorySettings(), cards: [String: HistoryBookCard](), spans: [ReadingSpan](),
                      questions: [QuestionRecord](), recaps: [RecapCount](), finishes: [FinishEvent](),
                      open: (span: ReadingSpan, epoch: Int)?.none, install: UUID?.none)
        do {
            let names = manager.fileExists(atPath: directory.path) ? try manager.contentsOfDirectory(atPath: directory.path) : []
            for name in names.sorted() {
                let url = directory.appendingPathComponent(name)
                switch name {
                case "state.json":
                    if let file = try read(StateFile.self, url) { loaded.settings = file.settings }
                case "books.json":
                    if let file = try read(BooksFile.self, url) {
                        for card in file.books.values { loaded.cards[card.fingerprint] = card }
                    }
                case "open.json":
                    if let file = try read(OpenFile.self, url) { loaded.open = (file.span, file.epoch) }
                case "finishes.json":
                    if let file = try read(FinishesFile.self, url) { loaded.finishes = file.finishes.values }
                case _ where name.hasPrefix("spans-") && name.hasSuffix(".json"):
                    if let file = try read(SpansFile.self, url) { loaded.spans += file.spans.values }
                case _ where name.hasPrefix("questions-") && name.hasSuffix(".json"):
                    if let file = try read(QuestionsFile.self, url) {
                        loaded.questions += file.questions.values
                        loaded.recaps += file.recaps.values
                    }
                default:
                    continue
                }
            }
            let installFile = directory.appendingPathComponent(FileKey.install.name)
            if manager.fileExists(atPath: installFile.path) { loaded.install = try read(InstallFile.self, installFile)?.install }
        } catch ReadFailure.newer {
            isNewer = true
            becomeUnavailable()
            return
        } catch {
            becomeUnavailable()
            return
        }
        isNewer = false
        settings = loaded.settings
        cards = loaded.cards
        spans = loaded.spans
        questions = loaded.questions
        recaps = loaded.recaps
        finishes = loaded.finishes
        installID = loaded.install ?? installID
        open = nil
        isAvailable = true
        dirty.removeAll()
        // Crash recovery: an open span left behind was cut short; file it if nothing has
        // cleared the history since.
        if let left = loaded.open {
            var keys: Set<FileKey> = [.open]
            if left.epoch == settings.epoch, !spans.contains(where: { $0.id == left.span.id }) {
                var span = left.span
                span.end = .unknown
                spans.append(span)
                keys.insert(.spans(Self.month(span.day)))
            }
            persist(keys)
        }
        subject.send()
    }

    private func becomeUnavailable() {
        isAvailable = false
        settings = HistorySettings()
        cards = [:]; spans = []; questions = []; recaps = []; finishes = []; open = nil
        dirty.removeAll()
        subject.send()
    }

    private func protectedDataBecameAvailable() {
        if !isAvailable { reload() } else if !dirty.isEmpty { persist([]) }
    }

    /// Decodes one file. Throws when it cannot be read (locked) or a newer Leaf wrote it;
    /// moves a damaged file aside, never replacing it, and returns nil.
    private func read<File: Decodable>(_ type: File.Type, _ url: URL) throws -> File? {
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        guard let probe = try? decoder.decode(SchemaProbe.self, from: data) else {
            setAside(url)
            return nil
        }
        guard probe.schema <= Self.schema else { throw ReadFailure.newer }
        guard let file = try? decoder.decode(File.self, from: data) else {
            setAside(url)
            return nil
        }
        return file
    }

    /// Keeps a damaged file in `Unreadable/`, so a later write can never replace it.
    private func setAside(_ url: URL) {
        guard let directory else { return }
        let aside = directory.appendingPathComponent("Unreadable", isDirectory: true)
        try? FileManager.default.createDirectory(at: aside, withIntermediateDirectories: true,
                                                 attributes: [.protectionKey: Self.protection])
        let target = aside.appendingPathComponent("\(Int(now().timeIntervalSince1970))-\(url.lastPathComponent)")
        try? FileManager.default.moveItem(at: url, to: target)
    }

    /// Writes the files in `keys` and any left over from before. False when one could not be
    /// written; it stays in memory and is tried again at the next write or when protected
    /// data becomes available.
    @discardableResult
    private func persist(_ keys: Set<FileKey>) -> Bool {
        guard let directory else { return true }
        guard isAvailable, !isNewer else { return false }
        dirty.formUnion(keys)
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.protectionKey: Self.protection])
        } catch {
            return false
        }
        let encoder = JSONEncoder()
        for key in dirty {
            let url = directory.appendingPathComponent(key.name)
            do {
                if let data = try contents(key, encoder: encoder) {
                    if key == .install {
                        let device = url.deletingLastPathComponent()
                        try manager.createDirectory(at: device, withIntermediateDirectories: true, attributes: [.protectionKey: Self.protection])
                        try ReadingPlacesBackupExclusion.excludeDirectory(device)
                    }
                    try data.write(to: url, options: Self.writeOptions)
                } else if manager.fileExists(atPath: url.path) {
                    try manager.removeItem(at: url)
                }
                dirty.remove(key)
            } catch {
                continue
            }
        }
        return dirty.isEmpty
    }

    /// What a file holds now, or nil when it should not exist. Every file starts with its
    /// schema, ahead of whatever the encoder writes.
    private func contents(_ key: FileKey, encoder: JSONEncoder) throws -> Data? {
        guard let body = try body(key, encoder: encoder) else { return nil }
        var data = Data(#"{"schema":\#(Self.schema)"#.utf8)
        let fields = body.dropFirst()
        if fields.first != UInt8(ascii: "}") { data.append(UInt8(ascii: ",")) }
        data.append(contentsOf: fields)
        return data
    }

    private func body(_ key: FileKey, encoder: JSONEncoder) throws -> Data? {
        switch key {
        case .state:
            return try encoder.encode(StateFile(settings: settings))
        case .books:
            guard !cards.isEmpty else { return nil }
            let sorted = cards.values.sorted { $0.fingerprint < $1.fingerprint }
            return try encoder.encode(BooksFile(books: Lossy(sorted)))
        case .open:
            guard let open else { return nil }
            return try encoder.encode(OpenFile(epoch: open.epoch, span: open.span))
        case .finishes:
            guard !finishes.isEmpty else { return nil }
            return try encoder.encode(FinishesFile(finishes: Lossy(finishes)))
        case .install:
            guard let installID else { return nil }
            return try encoder.encode(InstallFile(install: installID))
        case .spans(let month):
            let kept = spans.filter { Self.month($0.day) == month }.sorted { ($0.start, $0.id.uuidString) < ($1.start, $1.id.uuidString) }
            return kept.isEmpty ? nil : try encoder.encode(SpansFile(spans: Lossy(kept)))
        case .questions(let month):
            let kept = questions.filter { Self.month($0.day) == month }
            let counts = recaps.filter { Self.month($0.day) == month }
            guard !kept.isEmpty || !counts.isEmpty else { return nil }
            return try encoder.encode(QuestionsFile(questions: Lossy(kept), recaps: Lossy(counts)))
        }
    }

    #if DEBUG
    /// Replaces everything with the given records, for UI test fixtures.
    func seed(settings: HistorySettings, cards: [HistoryBookCard], spans: [ReadingSpan], questions: [QuestionRecord],
              recaps: [RecapCount], finishes: [FinishEvent] = []) {
        guard isAvailable else { return }
        var keys: Set<FileKey> = [.state, .books, .finishes, .open]
        keys.formUnion((self.spans + spans).map { .spans(Self.month($0.day)) })
        keys.formUnion((self.questions + questions).map { .questions(Self.month($0.day)) })
        keys.formUnion((self.recaps + recaps).map { .questions(Self.month($0.day)) })
        self.settings = settings
        self.cards = Dictionary(cards.map { ($0.fingerprint, $0) }, uniquingKeysWith: { $1 })
        self.spans = spans; self.questions = questions; self.recaps = recaps; self.finishes = finishes; open = nil
        persist(keys)
        subject.send()
    }
    #endif
}

/// An array that skips elements a newer Leaf may have written in a form this one cannot
/// read, instead of failing the whole file.
private struct Lossy<Element: Codable>: Codable {
    var values: [Element]
    init(_ values: [Element]) { self.values = values }
    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var values: [Element] = []
        while !container.isAtEnd {
            if let value = try? container.decode(Element.self) {
                values.append(value)
            } else {
                _ = try? container.decode(Skipped.self)
            }
        }
        self.values = values
    }
    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(values)
    }
    /// Reads any value and keeps nothing, so the next element can be read.
    private struct Skipped: Decodable { init(from decoder: Decoder) throws {} }
}

// MARK: Unknown raw values

// A newer Leaf may add cases. Each enum with an `unknown` or `other` case reads a value it
// does not know as that case, so one new value does not lose the record.

private extension Decoder {
    func rawString() throws -> String { try singleValueContainer().decode(String.self) }
}

extension SpanEnd {
    init(from decoder: Decoder) throws { self = SpanEnd(rawValue: try decoder.rawString()) ?? .unknown }
}

extension FinishEvent.Kind {
    init(from decoder: Decoder) throws { self = Self(rawValue: try decoder.rawString()) ?? .unknown }
}

extension QuestionRecord.Entry {
    init(from decoder: Decoder) throws { self = Self(rawValue: try decoder.rawString()) ?? .other }
}

extension QuestionRecord.Asked {
    init(from decoder: Decoder) throws { self = Self(rawValue: try decoder.rawString()) ?? .other }
}

extension QuestionRecord.Outcome {
    init(from decoder: Decoder) throws { self = Self(rawValue: try decoder.rawString()) ?? .unknown }
}
