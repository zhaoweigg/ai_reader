import Foundation

// Today's portion: a stopping place for today, marked in the book. Minutes and a finish
// date are two ways to place it. One record per book, keyed by the book file's
// fingerprint, kept apart from the library, its place, Finished and the listening place.
// No book text is stored anywhere in it.

/// A calendar day, with no time of day and no time zone.
struct PortionDay: Codable, Comparable, Hashable {
    var year: Int, month: Int, day: Int

    static func < (lhs: PortionDay, rhs: PortionDay) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }
}

/// What a portion or a plan asks for. Minutes and pages are for today only.
enum PortionAmount: Equatable {
    case minutes(Int), pages(Int), finishBy(PortionDay)

    var isDatePlan: Bool { if case .finishBy = self { return true } else { return false } }
}

extension PortionAmount: Codable {
    private enum Keys: String, CodingKey { case minutes, pages, finishBy }
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        if let minutes = try container.decodeIfPresent(Int.self, forKey: .minutes) { self = .minutes(minutes) }
        else if let pages = try container.decodeIfPresent(Int.self, forKey: .pages) { self = .pages(pages) }
        else if let day = try container.decodeIfPresent(PortionDay.self, forKey: .finishBy) { self = .finishBy(day) }
        else { throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "No portion amount")) }
    }
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: Keys.self)
        switch self {
        case .minutes(let minutes): try container.encode(minutes, forKey: .minutes)
        case .pages(let pages): try container.encode(pages, forKey: .pages)
        case .finishBy(let day): try container.encode(day, forKey: .finishBy)
        }
    }
}

/// The plan for one book, set by hand.
struct PortionPlan: Codable, Equatable {
    var id: UUID
    var revision: Int            // +1 on every change made by hand
    var editedAt: Date           // when that change was made
    var amount: PortionAmount    // minutes and pages are for today only
    var startDay: PortionDay     // date plan: kept when the date changes
    var start: PortionPlace      // date plan: kept when the date changes
}

enum PortionScript: String, Codable { case latin, cjk }

/// Today's stop, and what it was worked out from.
struct TodaysPortion: Codable, Equatable {
    enum Basis: String, Codable { case plan, justForToday, another }
    var id: UUID
    var planID: UUID
    var planRevision: Int
    var basis: Basis
    var day: PortionDay
    var timeZone: String         // identifier of the zone `day` was taken in
    var madeAt: Date
    var amount: PortionAmount    // what today's stop was worked out from
    var from: PortionPlace
    var stop: PortionPlace
    var toEnd: Bool
    var aboutMinutes: Int?       // minutes portions only
    var spoken: Bool             // set while listening
    var passedAt: Date?
    var script: PortionScript? = nil // nil for mixed text, pages, or older records

    /// Made by hand, as opposed to a daily refresh of a date plan.
    var isByHand: Bool { basis != .plan }
}

/// Everything Today's portion keeps for one book, on this device and in the sync folder.
struct PortionRecord: Codable, Equatable {
    var schema = 1
    var fingerprint: String
    var plan: PortionPlan?
    var ended: [UUID: Date] = [:]            // plan IDs that were ended
    var today: TodaysPortion?
    var reached: PortionPlace?               // latest place reached by reading or listening
    var reachedAt: Date?
    var restorable: PortionPlan?             // the plan a finish ended, for Undo

    /// The record format this version writes. A newer one is never overwritten.
    static let currentSchema = 1
    /// Nothing worth keeping: no plan, no portion, no place, nothing ended.
    var isEmpty: Bool { plan == nil && today == nil && reached == nil && restorable == nil && ended.isEmpty }
}

extension PortionRecord {
    // Missing collections read as empty, so a record written by hand or by a later
    // version that leaves them out still opens.
    private enum CodingKeys: String, CodingKey { case schema, fingerprint, plan, ended, today, reached, reachedAt, restorable }
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schema = try container.decodeIfPresent(Int.self, forKey: .schema) ?? 1
        fingerprint = try container.decode(String.self, forKey: .fingerprint)
        plan = try container.decodeIfPresent(PortionPlan.self, forKey: .plan)
        ended = try container.decodeIfPresent([UUID: Date].self, forKey: .ended) ?? [:]
        today = try container.decodeIfPresent(TodaysPortion.self, forKey: .today)
        reached = try container.decodeIfPresent(PortionPlace.self, forKey: .reached)
        reachedAt = try container.decodeIfPresent(Date.self, forKey: .reachedAt)
        restorable = try container.decodeIfPresent(PortionPlan.self, forKey: .restorable)
    }

    /// Two copies of one book's record made one. Pure, symmetric and idempotent, so the
    /// order devices meet in, and how often, never changes the outcome.
    ///
    /// - `ended` is the union, the later date for each plan.
    /// - The plan: a plan ended at or after its last edit is dropped (an Undo of a finish
    ///   edits the same plan later, so it survives the tombstone). The same plan: the
    ///   higher revision. Different plans: the later edit, then the larger ID.
    /// - Today's portion: only one made for the winning plan's revision counts. A later
    ///   day wins; on one day a portion made by hand beats a daily refresh, two by hand go
    ///   to the later, two refreshes to the earlier, then the smaller ID. Passing it is kept:
    ///   the earliest `passedAt` of that portion.
    /// - Reached: the later one.
    /// - Restorable: the newer finish, unless that plan was ended again later (Read again,
    ///   End plan) or is already back as the plan.
    func merged(with other: PortionRecord) -> PortionRecord {
        var result = PortionRecord(fingerprint: fingerprint)
        result.ended = ended.merging(other.ended, uniquingKeysWith: max)

        let plans = [plan, other.plan].compactMap { $0 }.filter { candidate in
            !(result.ended[candidate.id].map { $0 >= candidate.editedAt } ?? false)
        }
        result.plan = Self.winner(plans, losesTo: Self.planLoses)

        if let plan = result.plan {
            let portions = [today, other.today].compactMap { $0 }.filter { $0.planID == plan.id && $0.planRevision == plan.revision }
            if var portion = Self.winner(portions, losesTo: Self.portionLoses) {
                let copies = portions.filter { $0.id == portion.id }
                portion.passedAt = copies.compactMap(\.passedAt).min()
                // A device that predates script metadata can still report passing this stop.
                portion.script = portion.script ?? copies.compactMap(\.script).first
                result.today = portion
            }
        }

        let places = [self, other].filter { $0.reached != nil && $0.reachedAt != nil }
        if let latest = Self.winner(places, losesTo: { a, b in
            (a.reachedAt!, a.reached!.locator, a.reached!.progress) < (b.reachedAt!, b.reached!.locator, b.reached!.progress)
        }) {
            result.reached = latest.reached; result.reachedAt = latest.reachedAt
        }

        // A side's restorable stands for the finish that side saw; a later re-stamp of the
        // same plan's tombstone means it was ended again since, and the plan coming back
        // means Undo already used it.
        let restorables: [(plan: PortionPlan, finished: Date)] = [self, other].compactMap { side in
            guard let candidate = side.restorable, let finished = side.ended[candidate.id],
                  finished == result.ended[candidate.id], result.plan?.id != candidate.id else { return nil }
            return (candidate, finished)
        }
        result.restorable = Self.winner(restorables, losesTo: { a, b in
            if a.finished != b.finished { return a.finished < b.finished }
            if a.plan.revision != b.plan.revision { return a.plan.revision < b.plan.revision }
            return Self.stableKey(a.plan) < Self.stableKey(b.plan)
        })?.plan
        return result
    }

    private static func winner<T>(_ items: [T], losesTo: (T, T) -> Bool) -> T? {
        items.reduce(nil) { best, next in best.map { losesTo($0, next) ? next : $0 } ?? next }
    }

    private static func planLoses(_ a: PortionPlan, to b: PortionPlan) -> Bool {
        if a.id == b.id {
            if a.revision != b.revision { return a.revision < b.revision }
            // Two devices editing the same revision at once: the later edit, then a fixed order.
            if a.editedAt != b.editedAt { return a.editedAt < b.editedAt }
            return stableKey(a) < stableKey(b)
        }
        if a.editedAt != b.editedAt { return a.editedAt < b.editedAt }
        return a.id.uuidString < b.id.uuidString
    }

    private static func portionLoses(_ a: TodaysPortion, to b: TodaysPortion) -> Bool {
        if a.id == b.id {
            // One portion seen twice: `passedAt` is merged apart, the rest should agree.
            var a = a, b = b
            a.passedAt = nil; b.passedAt = nil
            return stableKey(a) < stableKey(b)
        }
        if a.day != b.day { return a.day < b.day }
        if a.isByHand != b.isByHand { return !a.isByHand }
        if a.isByHand {
            if a.madeAt != b.madeAt { return a.madeAt < b.madeAt }
        } else if a.madeAt != b.madeAt { return a.madeAt > b.madeAt }
        return a.id.uuidString > b.id.uuidString
    }

    /// A fixed order between two values that differ only where no rule decides.
    private static func stableKey<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}

// MARK: The sheet and the line (TP-4 owns the views)

enum PortionUnit { case minutes, pages }
enum PortionStartKind { case screen, readingPlace, spoken }

/// What Mark my stop would save, worked out without touching the page, the playing state,
/// the saved place or the stored plan.
struct PortionPreview: Equatable {
    var amount: PortionAmount
    var startKind: PortionStartKind
    var from: PortionPlace
    var stop: PortionPlace
    var toEnd: Bool
    var aboutMinutes: Int?
    var endsAt: String            // "a paragraph", "the end of this chapter", "page 60", …
    var script: PortionScript?
    /// Listen: offered when no whole sentence fits.
    var longer: PortionPreview? {
        get { longerStorage.first }
        set { longerStorage = newValue.map { [$0] } ?? [] }
    }
    // A struct cannot hold an optional copy of itself directly.
    private var longerStorage: [PortionPreview]

    init(amount: PortionAmount, startKind: PortionStartKind, from: PortionPlace, stop: PortionPlace, toEnd: Bool,
         aboutMinutes: Int?, endsAt: String, longer: PortionPreview? = nil, script: PortionScript? = nil) {
        self.amount = amount; self.startKind = startKind; self.from = from; self.stop = stop; self.toEnd = toEnd
        self.aboutMinutes = aboutMinutes; self.endsAt = endsAt; self.script = script
        longerStorage = longer.map { [$0] } ?? []
    }
}

@MainActor protocol PortionSource: AnyObject {
    var portionUnit: PortionUnit { get }
    /// `.screen` alone normally; `.readingPlace` and `.screen` while a way back shows; `.spoken` while Listen plays.
    var portionStarts: [PortionStartKind] { get }
    /// No side effects: the page, the playing state, the saved place and the stored plan are untouched.
    func previewPortion(_ amount: PortionAmount, from: PortionStartKind) async throws -> PortionPreview
    func markPortion(_ preview: PortionPreview, basis: TodaysPortion.Basis, listenPauses: Bool?) throws
}

/// The one line above the slider, as the reader's model publishes it.
enum PortionLine: Equatable {
    /// Where today's stop is, before reaching it.
    enum Target: Equatable { case minutes(Int), progress(Double), page(Int) }

    /// "Today's portion".
    case none
    /// "Today · about 6 min to your stop", "Today · to 54%" or "Today · through p. 60",
    /// with "Finish by 18 Dec" beside it under a date plan.
    case before(Target, finishBy: PortionDay?)
    /// "Past today's stop", offering "Another 10 min" or "Another 5 pages".
    case passed(another: PortionAmount)
    /// Beyond the stop without reading through it: "Today · stop at 42%".
    case beyond(stopProgress: Double)
    /// Marked on another day, on another device: "Marked for 16 Dec", offering Refresh.
    case markedFor(PortionDay)
    /// The stop could not be placed in this copy: offering Retry.
    case unmatched

    var text: String {
        switch self {
        case .none: return "Today's portion"
        case .before(.minutes(let minutes), _): return "Today · about \(max(1, minutes)) min to your stop"
        case .before(.progress(let progress), _): return "Today · to \(ReadingStatus.wholePercent(progress))%"
        case .before(.page(let page), _): return "Today · through p. \(page)"
        case .passed: return "Past today's stop"
        case .beyond(let progress): return "Today · stop at \(ReadingStatus.wholePercent(progress))%"
        case .markedFor(let day): return "Marked for \(day.shortLabel)"
        case .unmatched: return "Today's stop couldn't be placed"
        }
    }

    /// The action or date on the right of the line, if any.
    var trailing: String? {
        switch self {
        case .none, .beyond: return nil
        case .before(_, let finishBy): return finishBy.map { "Finish by \($0.shortLabel)" }
        case .passed(.minutes(let minutes)): return "Another \(minutes) min"
        case .passed(.pages(let pages)): return "Another \(pages) page\(pages == 1 ? "" : "s")"
        case .passed(.finishBy): return nil
        case .markedFor: return "Refresh"
        case .unmatched: return "Retry"
        }
    }
}

// MARK: Calendar days

extension PortionDay {
    /// Calendar-day arithmetic is done in the Gregorian calendar at noon UTC, so no clock
    /// change, leap second or time zone can move a day.
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    /// The calendar day an instant falls on in a time zone.
    init(_ date: Date, in timeZone: TimeZone) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        self.init(year: parts.year ?? 1970, month: parts.month ?? 1, day: parts.day ?? 1)
    }

    /// Noon UTC on this day, for arithmetic and formatting only.
    var noon: Date {
        Self.calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12)) ?? Date(timeIntervalSince1970: 0)
    }

    func adding(days: Int) -> PortionDay {
        PortionDay(Self.calendar.date(byAdding: .day, value: days, to: noon) ?? noon, in: Self.calendar.timeZone)
    }

    /// Whole days from this day to another: 1 from today to tomorrow, negative backwards.
    func days(to other: PortionDay) -> Int {
        Self.calendar.dateComponents([.day], from: noon, to: other.noon).day ?? 0
    }

    /// "18 Dec", as the spec writes dates.
    var shortLabel: String {
        let formatter = DateFormatter()
        formatter.calendar = Self.calendar
        formatter.timeZone = Self.calendar.timeZone
        formatter.locale = Locale.current
        formatter.dateFormat = "d MMM"
        return formatter.string(from: noon)
    }
}
