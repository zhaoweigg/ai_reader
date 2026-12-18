import Combine
import Foundation

// MARK: What is stored and synced

/// A value with the edit that set it. The higher revision wins, then the later time,
/// then the larger device ID. A new edit takes the highest revision this device has seen, plus one.
struct GoalStamped<Value: Codable & Equatable>: Codable, Equatable {
    var value: Value
    var revision: Int
    var at: Date
    var device: UUID
}

/// One finish that counts. Written when the book is finished, never read back from the Library later.
struct CountedFinish: Codable, Identifiable, Equatable {
    enum Kind: String, Codable { case byReading, byHand, confirmed, unknown }
    var id: UUID
    var book: String          // the file's fingerprint
    var title: String
    var author: String
    var at: Date              // the instant saved as the book's Finished date
    var day: LocalDay         // the local day on the device where it happened; never worked out again
    var kind: Kind            // confirmed: ticked when the goal was set, or Count it
    var uncertain: Bool       // the date is a best guess
    var device: UUID
}

/// Undo or Mark as unfinished. It names one finish by its book and instant.
struct FinishCorrection: Codable, Hashable {
    var book: String
    var finishAt: Date
    var at: Date
}

struct BooksGoal: Codable, Equatable {
    var year: Int
    var generation: Int                    // 0 for a year's first goal; an erase retires the number
    var paceStart: LocalDay                // the day set, or 1 January for a goal set before its year
    var createdAt: Date
    var createdBy: UUID
    var target: GoalStamped<Int>           // 1...99
    var finishes: [CountedFinish]
    var corrections: [FinishCorrection]
    var off: [String: GoalStamped<Bool>]   // fingerprint → taken off (true) or put back (false)
}

struct BooksGoalFile: Codable, Equatable {
    static let currentSchema = 1
    var schema = 1
    var goals: [BooksGoal] = []            // at most one a year
    var erased: [String: Date] = [:]       // "2027#0" → when. Nothing else of an erased goal is kept.
}

enum ReadingGoalRules {
    static let targets = 1...99
    static let datedFinishesBegin = LocalDay(year: 2026, month: 12, day: 7)   // earlier dates are best guesses
    static let sameFinishSeconds = 1.0     // a correction names a finish within this of its instant
}

// MARK: What the screens read

enum GoalPhase: Equatable { case upcoming, open, closed }   // today is before, in or after the goal's year
enum GoalSyncState: Equatable { case off, synced, waiting }

struct CountedBook: Identifiable, Equatable {               // one row of The books that count
    var id: String { book }
    var book: String
    var title: String
    var author: String
    var day: LocalDay             // the earliest finish that still stands
    var kind: CountedFinish.Kind
    var uncertain: Bool
}

struct FinishCandidate: Identifiable, Equatable {           // a finish that could count: not decided yet, or left out
    var id: String { book }
    var book: String
    var title: String
    var author: String
    var at: Date
    var day: LocalDay             // on this device's calendar
    var uncertain: Bool           // before 7 December 2026, or within a day of the year's turn
}

struct BooksGoalSummary: Equatable {
    var year: Int
    var generation: Int
    var target: Int
    var paceStart: LocalDay
    var phase: GoalPhase
    var counted: [CountedBook]            // earliest day first
    var waiting: [FinishCandidate]        // "not counted yet"
    var countedBeforeStart: Int           // B: counted books with a day before paceStart
    var leftOut: [FinishCandidate] = []   // finished in the year but left out or taken off; earliest day first
    var count: Int { counted.count }
}

struct GoalUndo: Equatable { var year: Int; var generation: Int; var book: String }

@MainActor protocol ReadingGoalQuerying: AnyObject {
    var isAvailable: Bool { get }                    // false when a newer Leaf wrote the file, or it cannot be read
    var changes: AnyPublisher<Void, Never> { get }   // this device's edits and merged sync results
    var today: LocalDay { get }
    var calendar: Calendar { get }
    var syncState: GoalSyncState { get }
    var years: [Int] { get }                         // years with a goal, ascending
    func summary(year: Int, library: [Book]) -> BooksGoalSummary?            // nil: no goal that year
    func candidates(year: Int, library: [Book]) -> [FinishCandidate]         // for the tick sheet, before a goal exists
    func setGoal(year: Int, target: Int, count: [FinishCandidate], leaveOut: [FinishCandidate]) throws
    func setTarget(year: Int, _ target: Int) throws                          // the same number changes nothing
    func takeOff(year: Int, book: String) throws -> GoalUndo
    func undo(_ change: GoalUndo) throws
    func count(_ candidate: FinishCandidate, year: Int) throws               // Count it, also for a book left out
    func leaveOut(_ candidate: FinishCandidate, year: Int) throws            // Leave out
    func erase(year: Int) throws                                             // End goal and erase this list
}

// MARK: What the Library writes

@MainActor protocol ReadingGoalWriting: AnyObject {
    /// A finish made on this device. Nothing is written unless a goal exists for the year of its local day.
    func bookFinished(_ book: Book, at: Date, zone: TimeZone, kind: CountedFinish.Kind)
    /// Undo or Mark as unfinished on this device. `finishedAt` is the Finished date just cleared.
    func finishTakenBack(book: String, finishedAt: Date, at: Date)
}
