import Combine
import Foundation

// MARK: What is stored

enum HistoryMode: String, Codable { case read, listened }

/// A place actually reached. Never text.
struct HistoryPlace: Codable, Equatable {
    var progress: Double          // 0...1 through the book
    var locator: String?          // a CFI or PDF locator, at most 300 characters; nil when not reliable
    var page: Int?                // PDF: the physical page, from 1
}

/// A page left open longer than two minutes before it was confirmed.
struct QuietInterval: Codable, Equatable {
    var offset: Double            // seconds from the span's start
    var length: Double            // seconds, always over 120
}

/// The page that was open when a reading span closed without a confirmation.
struct LastPage: Codable, Equatable {
    var visibleSeconds: Double    // on screen, in front and uncovered
    var sittingTurns: Int         // confirmations in the sitting so far
    var medianPageSeconds: Double?// the middle page time of the sitting so far
}

enum SpanEnd: String, Codable {
    case closed                   // the reader was closed, or another book opened
    case background               // Leaf left the front: locked, or another app
    case idle                     // the next activity came more than five minutes later
    case jump                     // a seek, Contents, search, a link, a way back
    case listenStarted            // read: narration began
    case listenStopped            // listened: paused, stopped, failed or reached the end
    case midnight                 // split at local midnight; the sitting goes on
    case stopped                  // history was paused or turned off, or the book was left out
    case unknown                  // recovered after a crash
}

struct ReadingSpan: Codable, Identifiable, Equatable {
    var id: UUID
    var sitting: UUID
    var book: String              // the file's fingerprint
    var mode: HistoryMode
    var install: UUID
    var start: Date
    var day: LocalDay             // the local day at the start, fixed for good
    var utcOffset: Int            // seconds east of UTC at the start
    var seconds: Double           // read: every confirmed page time, in full. listened: time speaking
    var askLeafSeconds: Double    // read: the part of `seconds` with Ask Leaf open
    var turns: Int                // read: confirmations in this span
    var quiet: [QuietInterval]
    var lastPage: LastPage?
    var from: HistoryPlace?
    var to: HistoryPlace?
    var end: SpanEnd
}

struct HistoryBookCard: Codable, Equatable, Identifiable {
    var id: String { fingerprint }
    var fingerprint: String
    var title: String
    var author: String
    var format: BookFormat
    var language: String?         // empty in this release
    var firstRecorded: LocalDay
    var startedHere: Bool         // the book had never been read when recording began
}

struct FinishEvent: Codable, Identifiable, Equatable {
    enum Kind: String, Codable { case byReading, byHand, undone, readAgain, unknown }
    var id: UUID
    var book: String
    var install: UUID
    var at: Date
    var day: LocalDay
    var utcOffset: Int
    var kind: Kind
}

struct QuestionRecord: Codable, Identifiable, Equatable {
    enum Entry: String, Codable { case reader, library, discover, bookmarks, other }
    enum Asked: String, Codable, CaseIterable { case explain, translate, summarize, shortcut, ownWords, other }
    enum Outcome: String, Codable { case answered, cutShort, failed, stopped, unknown }
    struct Attempt: Codable, Equatable {
        var provider: String      // the kind of provider, never an account
        var model: String         // the model label
        var seconds: Double?      // until the reply ended
        var requests: Int         // model requests made
        var reported: Int         // of those, how many reported tokens
        var input: Int?           // nil means not reported, never zero
        var output: Int?
    }
    var id: UUID                  // the saved question message's own ID
    var install: UUID
    var day: LocalDay             // the local day it was sent; no clock time
    var book: String?             // nil is Outside a book
    var entry: Entry
    var progress: Int?            // 0...100 in steps of 5, only with a live reading position
    var asked: Asked
    var dictated: Bool
    var outcome: Outcome?         // nil until it resolves
    var tools: [String: Int]      // built-in tool name → successful calls the model chose, final attempt
    var attempts: [Attempt]
}

struct RecapCount: Codable, Equatable { var day: LocalDay; var book: String?; var count: Int }

struct HistoryGap: Codable, Equatable {
    var from: LocalDay
    var to: LocalDay?

    func excludes(_ day: LocalDay) -> Bool {
        guard from < day else { return false }
        return to.map { day < $0 } ?? true
    }
}

struct HistorySettings: Codable, Equatable {
    var enabled = false
    var offerAnswered = false     // Keep or Not now was chosen, or it was turned on in Settings
    var paused = false
    var leftOut: [String] = []    // fingerprints
    var since: LocalDay?          // the day recording began, or the history was last cleared
    var epoch = 0                 // goes up by one at every clear, of one book or of everything
    var gaps: [HistoryGap]?       // nil in files from before gaps were tracked
}

// MARK: What the screens read

struct HistoryRule: Equatable {
    var pageCapSeconds = 180.0    // not below 120: shorter page times are not stored one by one
    var lastPageMinimumTurns = 3
}

struct DayMinutes: Equatable, Identifiable {
    var id: LocalDay { day }
    var day: LocalDay
    var read: Int
    var listened: Int
    var questions: Int
    var total: Int { read + listened }
}

struct BookWeek: Equatable, Identifiable {
    var id: String { card.fingerprint }
    var card: HistoryBookCard
    var days: [DayMinutes]        // only days with minutes or questions, in order
    var read: Int { days.reduce(0) { $0 + $1.read } }
    var listened: Int { days.reduce(0) { $0 + $1.listened } }
    var questions: Int { days.reduce(0) { $0 + $1.questions } }
}

struct WeekSummary: Equatable {
    var days: [DayMinutes]        // exactly seven, in calendar order
    var books: [BookWeek]         // most minutes first
    var outsideQuestions: Int     // questions asked outside a book
    var since: LocalDay?
    var recaps = 0                // counted apart from questions
    var read: Int { days.reduce(0) { $0 + $1.read } }
    var listened: Int { days.reduce(0) { $0 + $1.listened } }
    var total: Int { read + listened }
    var activeDays: Int { days.filter { $0.total > 0 }.count }
    var questions: Int { days.reduce(0) { $0 + $1.questions } }
}

struct AskLeafBook: Equatable { var card: HistoryBookCard?; var days: [DayMinutes] } // card nil: Outside a book
struct ModelTokens: Equatable { var model: String; var input: Int?; var output: Int?; var requests: Int; var reported: Int }

struct AskLeafWeek: Equatable {
    var days: [DayMinutes]        // seven; only `questions` is used
    var answered: Int, cutShort: Int, failed: Int, stopped: Int, unresolved: Int
    var books: [AskLeafBook]      // most questions first
    var asked: [QuestionRecord.Asked: Int]
    var dictated: Int
    var searchedOrRead: Int       // answered, and the final attempt searched the book or read a passage
    var recaps: Int
    var models: [ModelTokens]
    var total: Int { days.reduce(0) { $0 + $1.questions } }
}

struct HistoryReceipt: Equatable { var since: LocalDay?; var minutes: Int; var questions: Int }

@MainActor protocol ReadingHistoryQuerying: AnyObject {
    var settings: HistorySettings { get }
    var isAvailable: Bool { get }             // false while the files cannot be read, or a newer Leaf wrote them
    var changes: AnyPublisher<Void, Never> { get }
    var today: LocalDay { get }
    var calendar: Calendar { get }            // decides the week's first day
    func week(containing day: LocalDay, rule: HistoryRule) -> WeekSummary
    func recordingDays(among days: [LocalDay]) -> [LocalDay]
    func askLeaf(weekContaining day: LocalDay) -> AskLeafWeek
    func receipt(rule: HistoryRule) -> HistoryReceipt
    func hasHistory(book: String) -> Bool
    func setEnabled(_ enabled: Bool)
    func answerOffer(keep: Bool)
    func setPaused(_ paused: Bool)
    func setLeftOut(_ book: String, _ leftOut: Bool)
    func clear(book: String) throws
    func clearAll() throws
}

// MARK: What the clock and the chat write

@MainActor protocol ReadingHistoryWriting: AnyObject {
    var install: UUID { get }
    var epoch: Int { get }
    var changes: AnyPublisher<Void, Never> { get }
    /// On, not paused, and this book not left out. A nil book is Outside a book.
    func records(_ book: String?) -> Bool
    func noteBook(_ card: HistoryBookCard)                 // makes the card once; later calls refresh title and author
    func checkpoint(_ open: ReadingSpan, epoch: Int)       // replaces the one open span on disk
    func close(_ span: ReadingSpan, epoch: Int)            // files it under its month and clears the open span
    func logFinish(book: String, kind: FinishEvent.Kind, at: Date, zone: TimeZone)
    /// False, and nothing is written, when `records(record.book)` is false.
    func beginQuestion(_ record: QuestionRecord) -> Bool
    /// Changes a record only if it still exists, `epoch` is current and `records` is still true.
    func updateQuestion(_ id: UUID, epoch: Int, _ change: (inout QuestionRecord) -> Void)
    func noteRecap(book: String?, day: LocalDay, epoch: Int)
}
