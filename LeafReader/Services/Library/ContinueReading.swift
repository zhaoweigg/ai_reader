import Foundation

/// The numbers behind Continue reading and the Finished status, kept in one place.
enum ContinueReadingRules {
    /// The most books the shelf shows; more brings See all.
    static let shelfLimit = 6
    /// From here an unfinished book reads "Almost done" and offers Mark as finished on its card.
    static let almostDone = 0.95
    /// Reading to here counts as reaching the end (the last page in Pages reports 1).
    static let end = 0.995
    /// How long Undo stays after a change by hand.
    static let undoSeconds = 6.0
    /// The last-read time is saved at most this often while reading on.
    static let readStampInterval: TimeInterval = 20
}

/// What a book's place reads as: Finished is a status, the percentage never shows 100 without it.
struct ReadingStatus: Equatable {
    enum Kind: Equatable { case finished, almostDone, justStarted, reading(Int) }
    let kind: Kind

    init(_ book: Book) {
        if book.isFinished { kind = .finished; return }
        let percent = min(99, Self.wholePercent(book.progress))
        if book.progress >= ContinueReadingRules.almostDone { kind = .almostDone }
        else if percent <= 0 { kind = .justStarted }
        else { kind = .reading(percent) }
    }
    /// The words for Library cards, About and the series editor.
    var label: String {
        switch kind {
        case .finished: return "Finished"
        case .almostDone: return "Almost done"
        case .justStarted: return "Just started"
        case .reading(let percent): return "\(percent)% read"
        }
    }
    var localizedLabel: String {
        switch kind {
        case .finished: return String(localized: "Finished")
        case .almostDone: return String(localized: "Almost done")
        case .justStarted: return String(localized: "Just started")
        case .reading(let percent): return String(localized: "\(percent)% read")
        }
    }
    var isAlmostDone: Bool { kind == .almostDone }

    /// The reader's own percentage: at most 99% until the book is finished.
    static func percent(_ fraction: Double, finished: Bool) -> Int {
        let whole = wholePercent(fraction)
        return finished ? whole : min(99, whole)
    }
    /// Whole percent, rounded down, as every screen counts it (the reader, Library, Where I read):
    /// a place is not called 6% before it is. The nudge keeps 0.29 from reading as 28%.
    static func wholePercent(_ fraction: Double) -> Int {
        Int(min(1, max(0, fraction.isFinite ? fraction : 0)) * 100 + 1e-9)
    }
}

/// What a change by hand replaced, so Undo can put it back.
struct ContinueReadingUndo: Identifiable, Equatable {
    enum Action: Equatable { case finished, removed }
    let id = UUID()
    let bookID: UUID
    let action: Action
    let title: String
    fileprivate let finishedAt: Date?
    fileprivate let shelfRemovedAt: Date?
    /// The Today's portion plan the finish ended, which Undo brings back.
    fileprivate var portionPlanID: UUID?
    var message: String { action == .finished ? "Marked “\(title)” as finished" : "Removed “\(title)” from Continue reading" }
}

extension Book {
    /// On Continue reading: opened, not finished, and not taken off since it was last read.
    var isOnContinueReading: Bool {
        guard lastOpenedAt != nil, !isFinished else { return false }
        guard let removed = shelfRemovedAt else { return true }
        return (lastReadAt ?? .distantPast) > removed
    }
    /// The shelf order: the last reading; a book opened but never read, its last open.
    var continueReadingOrder: Date { lastReadAt ?? lastOpenedAt ?? .distantPast }
}

extension LibraryStore {
    /// The books on Continue reading, most recently read first.
    var continueReading: [Book] {
        books.filter(\.isOnContinueReading).sorted { $0.continueReadingOrder > $1.continueReadingOrder }
    }

    /// The place moved by reading (a page turn, a scroll or listening). Reaching the end this way finishes the book.
    func noteReading(_ id: UUID, at fraction: Double, atEnd: Bool) {
        guard let book = book(id) else { return }
        let now = Date()
        onReading?(now)
        let finishes = atEnd && !book.isFinished
        let stale = book.lastReadAt.map { now.timeIntervalSince($0) >= ContinueReadingRules.readStampInterval } ?? true
        let returns = book.shelfRemovedAt.map { (book.lastReadAt ?? .distantPast) <= $0 } ?? false
        guard finishes || stale || returns else { return }
        update(id, { book in
            book.lastReadAt = now
            if finishes { book.finishedAt = now; book.finishedUpdatedAt = now }
        }, immediately: finishes)
        // Finishing ends a Today's portion plan, kept for Undo.
        if finishes {
            portions?.bookFinished(book.fingerprint); clock?.logFinish(book: book.fingerprint, kind: .byReading)
            goals?.bookFinished(book, at: now, zone: .current, kind: .byReading)
        }
    }

    /// Marks a book finished by hand, at any place. Returns what Undo needs.
    @discardableResult func markFinished(_ id: UUID) -> ContinueReadingUndo? {
        guard let book = book(id), !book.isFinished else { return nil }
        var undo = ContinueReadingUndo(bookID: id, action: .finished, title: book.title, finishedAt: book.finishedAt, shelfRemovedAt: book.shelfRemovedAt)
        let now = Date()
        update(id, { $0.finishedAt = now; $0.finishedUpdatedAt = now }, immediately: true)
        undo.portionPlanID = portions?.bookFinished(book.fingerprint)
        clock?.logFinish(book: book.fingerprint, kind: .byHand)
        goals?.bookFinished(book, at: now, zone: .current, kind: .byHand)
        return undo
    }
    func markUnfinished(_ id: UUID) {
        guard let book = book(id), let finishedAt = book.finishedAt else { return }
        let now = Date()
        update(id, { $0.finishedAt = nil; $0.finishedUpdatedAt = now }, immediately: true)
        clock?.logFinish(book: book.fingerprint, kind: .undone)
        // Set reading goal: the correction names this one finish; an earlier real one stays.
        goals?.finishTakenBack(book: book.fingerprint, finishedAt: finishedAt, at: now)
        // Taking back a mistaken finish also brings back the plan it ended.
        portions?.undoFinish(book.fingerprint, planID: portions?.record(book.fingerprint)?.restorable?.id)
    }
    /// Takes a book off Continue reading only: the book, its place and its notes stay.
    @discardableResult func removeFromContinueReading(_ id: UUID) -> ContinueReadingUndo? {
        guard let book = book(id), book.isOnContinueReading else { return nil }
        let undo = ContinueReadingUndo(bookID: id, action: .removed, title: book.title, finishedAt: book.finishedAt, shelfRemovedAt: book.shelfRemovedAt)
        let now = Date()
        update(id, { $0.shelfRemovedAt = now; $0.shelfUpdatedAt = now }, immediately: true)
        return undo
    }
    /// Puts back what a change by hand replaced; the undo is itself the newest change.
    func undo(_ change: ContinueReadingUndo) {
        let now = Date()
        let wasFinished = book(change.bookID)?.isFinished == true
        let finishedAt = book(change.bookID)?.finishedAt
        update(change.bookID, { book in
            switch change.action {
            case .finished: book.finishedAt = change.finishedAt; book.finishedUpdatedAt = now
            case .removed: book.shelfRemovedAt = change.shelfRemovedAt; book.shelfUpdatedAt = now
            }
        }, immediately: true)
        if change.action == .finished, let book = book(change.bookID) {
            portions?.undoFinish(book.fingerprint, planID: change.portionPlanID)
            // Reading statistics: an undo cancels the finish it takes back.
            if wasFinished, !book.isFinished {
                clock?.logFinish(book: book.fingerprint, kind: .undone)
                if let finishedAt { goals?.finishTakenBack(book: book.fingerprint, finishedAt: finishedAt, at: now) }
            }
        }
    }
    /// Starts a finished book over: back on the shelf first, at the beginning, notes kept.
    func readAgain(_ id: UUID) {
        let now = Date()
        let wasFinished = book(id)?.isFinished == true
        update(id, { book in
            book.finishedAt = nil; book.finishedUpdatedAt = now
            book.locator = ""; book.progress = 0; book.positionUpdatedAt = now
            book.lastReadAt = now
            if book.shelfRemovedAt != nil { book.shelfRemovedAt = nil; book.shelfUpdatedAt = now }
            book.readingMarker = nil
        }, immediately: true)
        // Read again starts with no Today's portion plan.
        if let book = book(id) {
            portions?.readAgain(book.fingerprint)
            if wasFinished { clock?.logFinish(book: book.fingerprint, kind: .readAgain) }
        }
    }

    /// Once per library, from versions before Finished was a status: a book read to its
    /// end becomes Finished, and partly read books get a last-read time from the best
    /// evidence stored, Recap's reading stop, else the last place change, else the last open.
    static func migratedForContinueReading(_ books: [Book]) -> [Book] {
        books.map { book in
            var book = book
            if book.finishedUpdatedAt == nil, book.finishedAt == nil, book.progress >= ContinueReadingRules.end {
                let when = book.positionUpdatedAt ?? book.lastOpenedAt ?? book.importedAt
                book.finishedAt = when; book.finishedUpdatedAt = when
            }
            if book.lastReadAt == nil, book.lastOpenedAt != nil, book.progress > 0 || book.readingMarker != nil {
                book.lastReadAt = book.readingMarker?.readAt ?? book.positionUpdatedAt ?? book.lastOpenedAt
            }
            return book
        }
    }
}

