import XCTest
@testable import LeafReader

/// Set reading goal: the merge rule of the counted-books list (plan section 3.2), its
/// properties (P1) and the year boundary across time zones (P3).
final class BooksGoalMergeTests: XCTestCase {
    private let phone = UUID(uuidString: "00000000-0000-4000-8000-00000000000A")!
    private let tablet = UUID(uuidString: "00000000-0000-4000-8000-00000000000B")!
    private let utc = ReadingGoalStore.gregorian(TimeZone(identifier: "UTC")!)

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0, zone: TimeZone = TimeZone(identifier: "UTC")!) -> Date {
        ReadingGoalStore.gregorian(zone).date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }
    private func finish(_ book: String, _ at: Date, device: UUID? = nil, id: UUID = UUID(), kind: CountedFinish.Kind = .byReading,
                        zone: TimeZone = TimeZone(identifier: "UTC")!) -> CountedFinish {
        CountedFinish(id: id, book: book, title: "Title \(book)", author: "Author", at: at,
                      day: LocalDay(at, calendar: ReadingGoalStore.gregorian(zone)), kind: kind, uncertain: false, device: device ?? phone)
    }
    private func goal(_ year: Int = 2027, generation: Int = 0, target: Int = 12, revision: Int = 1, at: Date? = nil,
                      device: UUID? = nil, createdAt: Date? = nil, finishes: [CountedFinish] = [],
                      corrections: [FinishCorrection] = [], off: [String: GoalStamped<Bool>] = [:]) -> BooksGoal {
        let created = createdAt ?? date(year - 1, 12, 20)
        return BooksGoal(year: year, generation: generation, paceStart: LocalDay(year: year, month: 1, day: 1), createdAt: created,
                         createdBy: device ?? phone, target: GoalStamped(value: target, revision: revision, at: at ?? created, device: device ?? phone),
                         finishes: finishes, corrections: corrections, off: off)
    }
    private func file(_ goals: [BooksGoal], erased: [String: Date] = [:]) -> BooksGoalFile {
        BooksGoalFile(schema: 1, goals: goals, erased: erased)
    }

    // MARK: P1: one answer whatever the order

    /// Many copies of one year's goal, each with its own edits, merged in every order and
    /// repeatedly, give one file.
    func testP1MergingIsSymmetricAssociativeAndIdempotentForShuffledFiles() {
        var generator = GoalSeededGenerator(seed: 2027)
        let books = (0..<6).map { "book\($0)" }
        let devices = (0..<4).map { UUID(uuidString: String(format: "00000000-0000-4000-8000-0000000000%02d", $0 + 1))! }
        let sharedFinish = finish("book0", date(2027, 1, 5))
        var files: [BooksGoalFile] = []
        for index in 0..<12 {
            let device = devices[index % devices.count]
            let base = date(2027, 1, 1)
            var finishes = [sharedFinish]
            var corrections: [FinishCorrection] = []
            var off: [String: GoalStamped<Bool>] = [:]
            for _ in 0..<3 {
                let book = books.randomElement(using: &generator)!
                let at = base.addingTimeInterval(Double(Int.random(in: 0..<300, using: &generator)) * 86_400 / 2)
                finishes.append(finish(book, at, device: device))
                if Bool.random(using: &generator) { corrections.append(FinishCorrection(book: book, finishAt: at, at: at.addingTimeInterval(60))) }
                if Bool.random(using: &generator) {
                    off[book] = GoalStamped(value: Bool.random(using: &generator), revision: Int.random(in: 1...3, using: &generator),
                                            at: at, device: device)
                }
            }
            let generation = 0
            let created = date(2026, 12, 1 + index % 5)
            var goals = [goal(generation: generation, target: 5 + index, revision: Int.random(in: 1...4, using: &generator),
                              at: created.addingTimeInterval(Double(index)), device: device, createdAt: created,
                              finishes: finishes.shuffled(using: &generator), corrections: corrections, off: off)]
            if index % 3 == 0 { goals.append(goal(2028, device: device, createdAt: created, finishes: [finish("book1", date(2028, 2, 2), device: device)])) }
            files.append(file(goals.shuffled(using: &generator), erased: index == 7 ? ["2026#0": date(2026, 11, 1)] : [:]))
        }
        let reference = files.reduce(BooksGoalFile()) { $0.merged(with: $1) }
        for _ in 0..<40 {
            let order = files.shuffled(using: &generator)
            // Left fold, right fold and a random tree.
            XCTAssertEqual(order.reduce(BooksGoalFile()) { $0.merged(with: $1) }, reference)
            XCTAssertEqual(order.reversed().reduce(BooksGoalFile()) { $1.merged(with: $0) }, reference)
            var pool = order
            while pool.count > 1 {
                let a = pool.remove(at: Int.random(in: 0..<pool.count, using: &generator))
                let b = pool.remove(at: Int.random(in: 0..<pool.count, using: &generator))
                pool.append(Bool.random(using: &generator) ? a.merged(with: b) : b.merged(with: a))
            }
            XCTAssertEqual(pool.first, reference)
        }
        // Repeated merges change nothing; a copy merged again is the same file.
        XCTAssertEqual(reference.merged(with: reference), reference)
        for copy in files { XCTAssertEqual(reference.merged(with: copy), reference) }
        // Symmetric and associative, pair by pair.
        for a in files.prefix(5) {
            for b in files.suffix(5) {
                XCTAssertEqual(a.merged(with: b), b.merged(with: a))
                for c in files[4...6] { XCTAssertEqual(a.merged(with: b).merged(with: c), a.merged(with: b.merged(with: c))) }
            }
        }
        XCTAssertEqual(reference.goal(2027)?.finishes.count, 1 + 12 * 3, "Every copy's finishes, the shared one once")
        XCTAssertEqual(reference.goals.map(\.year), [2027, 2028])
    }

    /// Survives the JSON round trip unchanged, so a file read back merges as the one written.
    func testTheFileRoundTripsThroughJSONExactly() throws {
        let at = Date(timeIntervalSinceReferenceDate: 820_000_123.456_789)
        let original = file([goal(finishes: [finish("a", at)], corrections: [FinishCorrection(book: "a", finishAt: at, at: at)],
                                  off: ["b": GoalStamped(value: true, revision: 2, at: at, device: tablet)])],
                            erased: ["2026#0": at]).merged(with: BooksGoalFile())
        let data = try ReadingGoalStore.encode(original)
        XCTAssertEqual(ReadingGoalStore.decode(data), .file(original))
    }

    // MARK: Each line of 3.2

    func testErasedIsTheUnionWithTheEarlierDateAndAnErasedGoalIsDroppedWhole() {
        let early = date(2027, 3, 1), late = date(2027, 3, 5)
        let a = file([], erased: ["2027#0": late, "2026#0": early])
        let b = file([goal(finishes: [finish("x", date(2027, 1, 9))])], erased: ["2027#0": early])
        let merged = a.merged(with: b)
        XCTAssertEqual(merged.erased, ["2027#0": early, "2026#0": early])
        XCTAssertNil(merged.goal(2027), "A later write to the erased goal is ignored, titles and all")
        XCTAssertFalse(String(decoding: try! ReadingGoalStore.encode(merged), as: UTF8.self).contains("Title x"))
    }

    func testOfTwoGoalsForOneYearTheHigherGenerationStays() {
        let old = goal(generation: 0, finishes: [finish("old", date(2027, 1, 2))])
        let new = goal(generation: 1, target: 20, finishes: [finish("new", date(2027, 2, 2))])
        XCTAssertEqual(file([old]).merged(with: file([new])).goal(2027)?.generation, 1)
        XCTAssertEqual(file([new]).merged(with: file([old])).goal(2027)?.finishes.map(\.book), ["new"])
    }

    func testTwoCopiesTakeTheIdentityOfTheFirstCreatedThenTheSmallerDevice() {
        let first = goal(device: tablet, createdAt: date(2026, 12, 10))
        var second = goal(device: phone, createdAt: date(2026, 12, 11)); second.paceStart = LocalDay(year: 2027, month: 1, day: 2)
        let merged = file([second]).merged(with: file([first])).goal(2027)!
        XCTAssertEqual(merged.createdBy, tablet); XCTAssertEqual(merged.createdAt, date(2026, 12, 10))
        XCTAssertEqual(merged.paceStart, LocalDay(year: 2027, month: 1, day: 1))
        // Same instant: the smaller device ID.
        let tie = file([goal(device: tablet, createdAt: date(2026, 12, 10))]).merged(with: file([goal(device: phone, createdAt: date(2026, 12, 10))]))
        XCTAssertEqual(tie.goal(2027)?.createdBy, phone)
    }

    func testTheNumberFollowsTheStampRuleApartFromTheList() {
        // Higher revision beats a later clock; then the later time; then the larger device ID.
        let skewed = goal(target: 20, revision: 2, at: date(2026, 1, 1), device: phone)
        let later = goal(target: 15, revision: 1, at: date(2027, 6, 1), device: tablet, finishes: [finish("x", date(2027, 3, 3), device: tablet)])
        let merged = file([skewed]).merged(with: file([later])).goal(2027)!
        XCTAssertEqual(merged.target.value, 20)
        XCTAssertEqual(merged.finishes.map(\.book), ["x"], "The book added on the other device survives the number change")
        XCTAssertEqual(file([goal(target: 9, at: date(2027, 2, 1))]).merged(with: file([goal(target: 8, at: date(2027, 2, 2))])).goal(2027)?.target.value, 8)
        let byDevice = file([goal(target: 9, at: date(2027, 2, 1), device: phone)]).merged(with: file([goal(target: 8, at: date(2027, 2, 1), device: tablet)]))
        XCTAssertEqual(byDevice.goal(2027)?.target.value, tablet.uuidString > phone.uuidString ? 8 : 9)
    }

    func testFinishesAndCorrectionsAreUnionsAndOffFollowsTheStampRuleForEachBook() {
        let shared = finish("a", date(2027, 1, 4))
        let correction = FinishCorrection(book: "a", finishAt: shared.at, at: date(2027, 1, 5))
        let a = goal(finishes: [shared, finish("b", date(2027, 2, 1))], corrections: [correction],
                     off: ["b": GoalStamped(value: true, revision: 1, at: date(2027, 3, 1), device: phone)])
        let b = goal(finishes: [shared, finish("c", date(2027, 2, 9), device: tablet)], corrections: [correction],
                     off: ["b": GoalStamped(value: false, revision: 2, at: date(2027, 2, 1), device: tablet),
                           "c": GoalStamped(value: true, revision: 1, at: date(2027, 2, 9), device: tablet)])
        let merged = file([a]).merged(with: file([b])).goal(2027)!
        XCTAssertEqual(merged.finishes.count, 3, "The union by ID")
        XCTAssertEqual(merged.corrections, [correction])
        XCTAssertEqual(merged.off["b"]?.value, false, "Undo after Take off wins with its revision, whatever the clock")
        XCTAssertEqual(merged.off["c"]?.value, true)
        XCTAssertEqual(merged.countedFinishes.map(\.book), ["b"], "a is corrected, c is off")
    }

    func testANewGoalTakesOneMoreThanTheHighestErasedGeneration() {
        XCTAssertEqual(BooksGoalFile().nextGeneration(2027), 0)
        XCTAssertEqual(file([], erased: ["2027#0": date(2027, 1, 1), "2027#2": date(2027, 2, 1), "2028#5": date(2027, 2, 1)]).nextGeneration(2027), 3)
        // Two devices that each set a first goal for 2027 offline make the same goal: no doubles.
        let shared = finish("a", date(2027, 1, 4))
        let merged = file([goal(device: phone, finishes: [shared])]).merged(with: file([goal(device: tablet, finishes: [shared, finish("b", date(2027, 1, 6), device: tablet)])]))
        XCTAssertEqual(merged.goals.count, 1)
        XCTAssertEqual(merged.goal(2027)?.countedFinishes.map(\.book), ["a", "b"])
    }

    // MARK: Worked out when shown

    func testAFinishStandsUnlessACorrectionNamesItWithinASecond() {
        let at = date(2027, 5, 5)
        let goalWith = { (shift: Double) in self.goal(finishes: [self.finish("a", at)], corrections: [FinishCorrection(book: "a", finishAt: at.addingTimeInterval(shift), at: at)]) }
        XCTAssertTrue(goalWith(0.999).countedFinishes.isEmpty)
        XCTAssertTrue(goalWith(-1).countedFinishes.isEmpty)
        XCTAssertEqual(goalWith(1.5).countedFinishes.count, 1, "A correction that matches no finish changes nothing")
        XCTAssertEqual(goal(finishes: [finish("a", at)], corrections: [FinishCorrection(book: "b", finishAt: at, at: at)]).countedFinishes.count, 1)
        // A correction filed before its finish arrives still applies once it does.
        let early = file([goal(corrections: [FinishCorrection(book: "a", finishAt: at, at: at)])])
        XCTAssertTrue(early.merged(with: file([goal(finishes: [finish("a", at)])])).goal(2027)!.countedFinishes.isEmpty)
    }

    func testABookCountsOnceWithItsEarliestStandingFinishInTheGoalsYear() {
        let jan = finish("a", date(2027, 1, 10)), mar = finish("a", date(2027, 3, 10)), lastYear = finish("a", date(2026, 12, 1))
        let counted = goal(finishes: [mar, jan, lastYear]).countedFinishes
        XCTAssertEqual(counted.map(\.day), [LocalDay(year: 2027, month: 1, day: 10)])
        // Correcting the January finish leaves March standing.
        let corrected = goal(finishes: [mar, jan], corrections: [FinishCorrection(book: "a", finishAt: jan.at, at: jan.at)]).countedFinishes
        XCTAssertEqual(corrected.map(\.day), [LocalDay(year: 2027, month: 3, day: 10)])
    }

    // MARK: P3: the year boundary across time zones

    func testP3AFinishAt2358On31DecemberInUTCPlus8StaysInTheOldYearSeenFromUTCMinus8() throws {
        let beijing = TimeZone(secondsFromGMT: 8 * 3600)!, pacific = TimeZone(secondsFromGMT: -8 * 3600)!
        let at = date(2026, 12, 31, 23, 58, zone: beijing)
        let recorded = finish("a", at, zone: beijing)
        XCTAssertEqual(recorded.day, LocalDay(year: 2026, month: 12, day: 31))
        // Read on a device eight hours behind UTC, after the JSON round trip: the stored day stands.
        let data = try ReadingGoalStore.encode(file([goal(2026, finishes: [recorded])]))
        guard case .file(let read) = ReadingGoalStore.decode(data) else { return XCTFail("unreadable") }
        XCTAssertEqual(LocalDay(at, calendar: ReadingGoalStore.gregorian(pacific)), LocalDay(year: 2026, month: 12, day: 31))
        XCTAssertEqual(read.goal(2026)?.countedFinishes.map(\.day), [LocalDay(year: 2026, month: 12, day: 31)])
        // The other way: 00:30 on 1 January in UTC−8 is already 2 January afternoon in UTC+14, and still 2027 there.
        let newYear = finish("b", date(2027, 1, 1, 0, 30, zone: pacific), zone: pacific)
        XCTAssertEqual(newYear.day.year, 2027)
        XCTAssertTrue(goal(2026, finishes: [newYear]).countedFinishes.isEmpty, "A finish in another year never counts")
    }
}

/// A small deterministic generator, so a failing shuffle can be replayed.
private struct GoalSeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
