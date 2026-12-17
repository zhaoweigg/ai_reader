import Foundation

// The merge rule of the counted-books list (plan section 3.2), and the facts worked out from a
// goal when it is shown. Everything here is pure: no clock, no device, no file.

extension BooksGoalFile {
    /// One file from two. Symmetric, associative and idempotent: any number of copies, merged in
    /// any order and any number of times, give the same file, in the same order.
    ///
    /// 1. Erased: the union of both sides, the earlier date for a key.
    /// 2. Goals, year by year: a goal whose `year#generation` is erased is dropped whole; of two
    ///    goals left for one year, the higher generation stays.
    /// 3. Two copies of one goal are merged field by field (`BooksGoal.merged(with:)`).
    func merged(with other: BooksGoalFile) -> BooksGoalFile {
        var result = BooksGoalFile()
        result.schema = max(schema, other.schema)
        result.erased = erased.merging(other.erased) { min($0, $1) }
        var byYear: [Int: BooksGoal] = [:]
        for goal in goals + other.goals where result.erased[goal.key] == nil {
            guard let held = byYear[goal.year] else { byYear[goal.year] = goal.normalized; continue }
            if goal.generation > held.generation { byYear[goal.year] = goal.normalized }
            else if goal.generation == held.generation { byYear[goal.year] = held.merged(with: goal) }
        }
        result.goals = byYear.values.sorted { $0.year < $1.year }
        return result
    }

    /// The goal for a year, if one is set.
    func goal(_ year: Int) -> BooksGoal? { goals.first { $0.year == year } }

    /// The generations erased for a year.
    func erasedGenerations(_ year: Int) -> [Int] {
        erased.keys.compactMap { BooksGoal.parse($0) }.filter { $0.year == year }.map(\.generation)
    }

    /// Rule 4: a new goal for a year takes 0, or one more than the highest generation erased.
    func nextGeneration(_ year: Int) -> Int { (erasedGenerations(year).max() ?? -1) + 1 }

    /// True when the file holds nothing at all, as before any goal was set.
    var isEmpty: Bool { goals.isEmpty && erased.isEmpty }
}

extension BooksGoal {
    /// The key erase markers use: "2027#0".
    var key: String { Self.key(year: year, generation: generation) }
    static func key(year: Int, generation: Int) -> String { "\(year)#\(generation)" }
    static func parse(_ key: String) -> (year: Int, generation: Int)? {
        let parts = key.split(separator: "#")
        guard parts.count == 2, let year = Int(parts[0]), let generation = Int(parts[1]) else { return nil }
        return (year, generation)
    }

    /// Two copies of one goal (same year and generation).
    func merged(with other: BooksGoal) -> BooksGoal {
        // The identity comes from the copy created first, then the smaller device ID.
        let first = (createdAt, createdBy.uuidString) <= (other.createdAt, other.createdBy.uuidString) ? self : other
        var result = first
        result.target = target.winner(other.target)
        var finishesByID: [UUID: CountedFinish] = [:]
        for finish in finishes + other.finishes {
            finishesByID[finish.id] = finishesByID[finish.id].map { $0.preferred(finish) } ?? finish
        }
        result.finishes = Array(finishesByID.values)
        result.corrections = Array(Set(corrections).union(other.corrections))
        result.off = off.merging(other.off) { $0.winner($1) }
        return result.normalized
    }

    /// The same goal with its lists in one fixed order, so equal contents compare equal.
    var normalized: BooksGoal {
        var result = self
        var unique: [UUID: CountedFinish] = [:]
        for finish in finishes { unique[finish.id] = unique[finish.id].map { $0.preferred(finish) } ?? finish }
        result.finishes = unique.values.sorted { ($0.at, $0.id.uuidString) < ($1.at, $1.id.uuidString) }
        result.corrections = Array(Set(corrections)).sorted {
            ($0.book, $0.finishAt, $0.at) < ($1.book, $1.finishAt, $1.at)
        }
        return result
    }

    // MARK: Worked out when shown, never stored

    /// A finish stands unless a correction names it: the same book, within a second of its instant.
    func stands(_ finish: CountedFinish) -> Bool {
        !corrections.contains { $0.names(book: finish.book, at: finish.at) }
    }
    /// A correction for this book within a second of `instant`.
    func hasCorrection(book: String, at instant: Date) -> Bool {
        corrections.contains { $0.names(book: book, at: instant) }
    }
    /// Taken off, on every device: Leave out, an unticked book, or Take off.
    func isOff(_ book: String) -> Bool { off[book]?.value == true }

    /// The finishes that count, one for each book: its earliest standing finish in the goal's
    /// year, for books not taken off. Earliest day first.
    var countedFinishes: [CountedFinish] {
        var earliest: [String: CountedFinish] = [:]
        for finish in finishes where finish.day.year == year && stands(finish) && !isOff(finish.book) {
            if let held = earliest[finish.book], (held.day, held.at, held.id.uuidString) <= (finish.day, finish.at, finish.id.uuidString) { continue }
            earliest[finish.book] = finish
        }
        return earliest.values.sorted { ($0.day, $0.at, $0.book) < ($1.day, $1.at, $1.book) }
    }
    /// True when the book has a standing finish in this goal.
    func hasStandingFinish(_ book: String) -> Bool {
        finishes.contains { $0.book == book && stands($0) }
    }
}

extension FinishCorrection {
    func names(book: String, at instant: Date) -> Bool {
        self.book == book && abs(finishAt.timeIntervalSince(instant)) <= ReadingGoalRules.sameFinishSeconds
    }
}

extension GoalStamped {
    /// The higher revision wins, then the later time, then the larger device ID. The value
    /// itself breaks a tie only between two edits that share all three, which no device makes.
    func winner(_ other: GoalStamped) -> GoalStamped {
        if revision != other.revision { return revision > other.revision ? self : other }
        if at != other.at { return at > other.at ? self : other }
        if device != other.device { return device.uuidString > other.device.uuidString ? self : other }
        if value == other.value { return self }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let mine = (try? encoder.encode(value)) ?? Data(), theirs = (try? encoder.encode(other.value)) ?? Data()
        return mine.lexicographicallyPrecedes(theirs) ? other : self
    }
}

extension CountedFinish {
    /// Two records with one ID are the same finish; should they ever differ, every device keeps
    /// the same one.
    func preferred(_ other: CountedFinish) -> CountedFinish {
        if self == other { return self }
        let mine = sortKey, theirs = other.sortKey
        return mine.lexicographicallyPrecedes(theirs) ? other : self
    }
    private var sortKey: [String] {
        [String(at.timeIntervalSinceReferenceDate), "\(day.year)-\(day.month)-\(day.day)", kind.rawValue,
         uncertain ? "1" : "0", device.uuidString, book, title, author]
    }
}

extension CountedFinish.Kind {
    /// A kind a newer Leaf adds is read as `unknown`, so the finish is not lost.
    init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}
