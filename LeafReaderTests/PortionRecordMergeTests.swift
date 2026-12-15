import XCTest
@testable import LeafReader

/// How two devices' copies of one book's Today's portion record agree.
final class PortionRecordMergeTests: XCTestCase {
    private let fingerprint = String(repeating: "ab", count: 32)
    private let day15 = PortionDay(year: 2026, month: 12, day: 15)
    private func at(_ seconds: Double) -> Date { Date(timeIntervalSince1970: 1_800_000_000 + seconds) }
    private func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", n))! }

    private func plan(_ n: Int = 1, revision: Int = 1, edited: Double = 0, finishBy: PortionDay? = nil) -> PortionPlan {
        PortionPlan(id: id(n), revision: revision, editedAt: at(edited),
                    amount: finishBy.map { .finishBy($0) } ?? .minutes(10), startDay: day15,
                    start: PortionPlace(locator: "epubcfi(/6/4!/4/2/1:0)", progress: 0.2))
    }

    private func portion(_ n: Int, for plan: PortionPlan, basis: TodaysPortion.Basis = .plan, day: PortionDay? = nil,
                         made: Double = 10, passed: Double? = nil) -> TodaysPortion {
        TodaysPortion(id: id(100 + n), planID: plan.id, planRevision: plan.revision, basis: basis, day: day ?? day15,
                      timeZone: "America/Los_Angeles", madeAt: at(made), amount: plan.amount,
                      from: plan.start, stop: PortionPlace(locator: "epubcfi(/6/4!/4/8/1:40)", progress: 0.25),
                      toEnd: false, aboutMinutes: 10, spoken: false, passedAt: passed.map(at))
    }

    private func record(plan: PortionPlan? = nil, today: TodaysPortion? = nil, ended: [UUID: Date] = [:],
                        reached: Double? = nil, reachedAt: Double? = nil, restorable: PortionPlan? = nil) -> PortionRecord {
        PortionRecord(fingerprint: fingerprint, plan: plan, ended: ended, today: today,
                      reached: reached.map { PortionPlace(locator: "epubcfi(/6/6!/4/2/1:0)", progress: $0) },
                      reachedAt: reachedAt.map(at), restorable: restorable)
    }

    /// Checks the merge both ways round and returns the result.
    private func merge(_ a: PortionRecord, _ b: PortionRecord, file: StaticString = #filePath, line: UInt = #line) -> PortionRecord {
        let ab = a.merged(with: b), ba = b.merged(with: a)
        XCTAssertEqual(ab, ba, "Merging is symmetric", file: file, line: line)
        XCTAssertEqual(ab.merged(with: a), ab, "Merging again changes nothing", file: file, line: line)
        XCTAssertEqual(ab.merged(with: b), ab, file: file, line: line)
        return ab
    }

    func testAnOlderDeviceCanReportPassingAStopWithoutErasingItsScript() {
        let active = plan()
        var marked = portion(1, for: active)
        marked.script = .cjk
        let oldCopy = portion(1, for: active, passed: 45)
        let merged = merge(record(plan: active, today: marked), record(plan: active, today: oldCopy))
        XCTAssertEqual(merged.today?.script, .cjk)
        XCTAssertEqual(merged.today?.passedAt, at(45))
    }

    func testAnEditByHandBeatsAnotherDevicesOfflineRefresh() {
        let original = plan(1, revision: 1, edited: 0, finishBy: PortionDay(year: 2026, month: 12, day: 18))
        // A changes the date: one more revision.
        var changed = original
        changed.revision = 2; changed.editedAt = at(100); changed.amount = .finishBy(PortionDay(year: 2026, month: 12, day: 20))
        let a = record(plan: changed, today: portion(1, for: changed, made: 110))
        // B, offline, refreshed today's stop for the old revision later still.
        let b = record(plan: original, today: portion(2, for: original, made: 500))
        let merged = merge(a, b)
        XCTAssertEqual(merged.plan, changed)
        XCTAssertEqual(merged.today?.id, id(101), "B's refresh was for a revision that no longer exists")

        // Without A's own portion, B's stale one is dropped and nothing stands in for it.
        let bare = merge(record(plan: changed), b)
        XCTAssertNil(bare.today)
    }

    func testADailyRefreshNeverBeatsAnEdit() {
        // Two different plans: the later edit wins, however recent the other's refresh.
        let older = plan(1, edited: 0), newer = plan(2, edited: 50)
        let merged = merge(record(plan: older, today: portion(1, for: older, made: 900)), record(plan: newer))
        XCTAssertEqual(merged.plan?.id, newer.id)
        XCTAssertNil(merged.today)
        // Same edit time: the larger ID, so every device picks the same one.
        let twin = plan(3, edited: 0)
        XCTAssertEqual(merge(record(plan: older), record(plan: twin)).plan?.id, twin.id)
        // The same plan edited at once on two devices: the later edit, then a fixed order.
        var left = plan(1, revision: 2, edited: 10), right = plan(1, revision: 2, edited: 20)
        XCTAssertEqual(merge(record(plan: left), record(plan: right)).plan, right)
        left.editedAt = right.editedAt; left.amount = .minutes(15)
        let tied = merge(record(plan: left), record(plan: right)).plan
        XCTAssertTrue(tied == left || tied == right)
    }

    func testAnEndedPlanStaysEndedAgainstAnOldCopy() {
        let current = plan(1, edited: 0)
        let ended = record(ended: [current.id: at(200)])
        let old = record(plan: current, today: portion(1, for: current, made: 300, passed: 310))
        let merged = merge(ended, old)
        XCTAssertNil(merged.plan)
        XCTAssertNil(merged.today, "A late refresh cannot bring it back")
        XCTAssertEqual(merged.ended, [current.id: at(200)])
    }

    func testANewerPlanSurvivesAnOldTombstoneAndUndoOfAFinishKeepsItsID() {
        let first = plan(1, edited: 0), second = plan(2, edited: 300)
        let merged = merge(record(ended: [first.id: at(200)]), record(plan: second))
        XCTAssertEqual(merged.plan, second, "Ending one plan leaves a newer plan for the same book alone")

        // A finish ended the plan at 200; Undo brought the same plan back at 250.
        var restored = first
        restored.revision = 2; restored.editedAt = at(250)
        let undone = record(plan: restored, ended: [first.id: at(200)])
        let finishedCopy = record(ended: [first.id: at(200)], restorable: first)
        let afterUndo = merge(undone, finishedCopy)
        XCTAssertEqual(afterUndo.plan, restored, "The plan Undo brought back was edited after its tombstone")
        XCTAssertNil(afterUndo.restorable, "Undo used it")
        // The copy from before the finish stays ended.
        XCTAssertEqual(merge(afterUndo, record(plan: first)).plan, restored)
    }

    func testTwoRefreshesForTheSameDayKeepTheEarliestAndHandBeatsRefresh() {
        let date = plan(1, edited: 0, finishBy: PortionDay(year: 2026, month: 12, day: 18))
        let early = portion(1, for: date, made: 100), late = portion(2, for: date, made: 200)
        XCTAssertEqual(merge(record(plan: date, today: late), record(plan: date, today: early)).today?.id, early.id)
        let sameTimeHigh = portion(9, for: date, made: 100)
        XCTAssertEqual(merge(record(plan: date, today: sameTimeHigh), record(plan: date, today: early)).today?.id, early.id,
                       "Same time: the smaller ID")

        let justForToday = portion(3, for: date, basis: .justForToday, made: 50)
        XCTAssertEqual(merge(record(plan: date, today: justForToday), record(plan: date, today: late)).today?.id, justForToday.id,
                       "A portion made by hand beats a refresh on the same day")
        let another = portion(4, for: date, basis: .another, made: 400)
        XCTAssertEqual(merge(record(plan: date, today: justForToday), record(plan: date, today: another)).today?.id, another.id,
                       "Two by hand: the later")

        let tomorrow = portion(5, for: date, day: PortionDay(year: 2026, month: 12, day: 16), made: 10)
        XCTAssertEqual(merge(record(plan: date, today: tomorrow), record(plan: date, today: another)).today?.id, tomorrow.id,
                       "A later day beats an earlier one")
    }

    func testPassingIsKeptAndNeverCleared() {
        let current = plan(1)
        let unpassed = portion(1, for: current), passed = portion(1, for: current, passed: 300), earlier = portion(1, for: current, passed: 200)
        XCTAssertEqual(merge(record(plan: current, today: unpassed), record(plan: current, today: passed)).today?.passedAt, at(300))
        XCTAssertEqual(merge(record(plan: current, today: earlier), record(plan: current, today: passed)).today?.passedAt, at(200),
                       "The earliest pass")
    }

    func testTheLaterReachedPlaceWins() {
        let current = plan(1, finishBy: PortionDay(year: 2026, month: 12, day: 18))
        let merged = merge(record(plan: current, reached: 0.4, reachedAt: 100), record(plan: current, reached: 0.3, reachedAt: 200))
        XCTAssertEqual(merged.reached?.progress, 0.3, "By time, not by how far: a later reading place may be earlier in the book")
        XCTAssertEqual(merged.reachedAt, at(200))
        XCTAssertEqual(merge(record(plan: current), record(plan: current, reached: 0.3, reachedAt: 200)).reached?.progress, 0.3)
    }

    func testRestorableFollowsTheNewerFinishAndClearingItHolds() {
        let first = plan(1, edited: 0), second = plan(2, edited: 100)
        let older = record(ended: [first.id: at(50)], restorable: first)
        let newer = record(ended: [first.id: at(50), second.id: at(150)], restorable: second)
        XCTAssertEqual(merge(older, newer).restorable, second)

        // Read again on one device re-stamps the tombstone: the other's copy cannot return.
        let readAgain = record(ended: [first.id: at(400)])
        let merged = merge(readAgain, older)
        XCTAssertNil(merged.restorable)
        XCTAssertNil(merged.plan)
    }

    func testMergingIsSymmetricAndIdempotentAcrossManyRecords() {
        let date = PortionDay(year: 2026, month: 12, day: 18)
        let plans: [PortionPlan?] = [nil, plan(1, revision: 1, edited: 0, finishBy: date), plan(1, revision: 2, edited: 100, finishBy: date),
                                     plan(2, revision: 1, edited: 50), plan(2, revision: 1, edited: 300)]
        var pool: [PortionRecord] = []
        for (index, current) in plans.enumerated() {
            let portions: [TodaysPortion?] = current.map { [nil, portion(index, for: $0, made: Double(index * 10)),
                                                            portion(index + 20, for: $0, basis: .justForToday, made: 60, passed: 70)] } ?? [nil]
            for today in portions {
                pool.append(record(plan: current, today: today))
                pool.append(record(plan: current, today: today, ended: [id(1): at(80)], reached: 0.3, reachedAt: Double(index)))
                pool.append(record(plan: current, today: today, ended: [id(2): at(120)], restorable: plan(2, edited: 50)))
            }
        }
        for a in pool {
            let normal = a.merged(with: a)
            XCTAssertEqual(normal.merged(with: normal), normal)
            for b in pool {
                let ab = a.merged(with: b)
                XCTAssertEqual(ab, b.merged(with: a))
                XCTAssertEqual(ab.merged(with: a), ab)
                XCTAssertEqual(ab.merged(with: b), ab)
                XCTAssertEqual(ab.merged(with: ab), ab)
            }
        }
    }

    func testARecordRoundTripsAndReadsWithoutItsCollections() throws {
        let current = plan(1, finishBy: PortionDay(year: 2026, month: 12, day: 18))
        var full = record(plan: current, today: portion(1, for: current, basis: .justForToday, passed: 20),
                          ended: [id(7): at(5)], reached: 0.4, reachedAt: 30, restorable: plan(7))
        full.today?.amount = .minutes(15)
        let data = try JSONEncoder().encode(full)
        XCTAssertEqual(try JSONDecoder().decode(PortionRecord.self, from: data), full)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains(#""finishBy":{"#) && text.contains(#""minutes":15"#), text)

        let bare = try JSONDecoder().decode(PortionRecord.self, from: Data(#"{"fingerprint":"\#(fingerprint)"}"#.utf8))
        XCTAssertEqual(bare, PortionRecord(fingerprint: fingerprint))
        XCTAssertTrue(bare.isEmpty)
    }

    func testTheLineReadsAsTheTableSays() {
        let finishBy = PortionDay(year: 2026, month: 12, day: 18)
        XCTAssertEqual(PortionLine.none.text, "Today's portion")
        XCTAssertNil(PortionLine.none.trailing)
        XCTAssertEqual(PortionLine.before(.minutes(6), finishBy: nil).text, "Today · about 6 min to your stop")
        XCTAssertNil(PortionLine.before(.minutes(6), finishBy: nil).trailing)
        XCTAssertEqual(PortionLine.before(.progress(0.549), finishBy: finishBy).text, "Today · to 54%")
        XCTAssertEqual(PortionLine.before(.page(60), finishBy: finishBy).text, "Today · through p. 60")
        XCTAssertEqual(PortionLine.before(.page(60), finishBy: finishBy).trailing?.hasPrefix("Finish by "), true)
        XCTAssertEqual(PortionLine.passed(another: .minutes(10)).text, "Past today's stop")
        XCTAssertEqual(PortionLine.passed(another: .minutes(10)).trailing, "Another 10 min")
        XCTAssertEqual(PortionLine.passed(another: .pages(5)).trailing, "Another 5 pages")
        XCTAssertEqual(PortionLine.beyond(stopProgress: 0.42).text, "Today · stop at 42%")
        XCTAssertEqual(PortionLine.markedFor(PortionDay(year: 2026, month: 12, day: 16)).trailing, "Refresh")
        XCTAssertEqual(PortionLine.unmatched.text, "Today's stop couldn't be placed")
        XCTAssertEqual(PortionLine.unmatched.trailing, "Retry")
    }

    func testAPreviewCanOfferALongerOne() {
        let place = PortionPlace(locator: "epubcfi(/6/4!/4/2/1:0)", progress: 0.2)
        let longer = PortionPreview(amount: .minutes(10), startKind: .spoken, from: place, stop: place, toEnd: false, aboutMinutes: 13, endsAt: "a sentence")
        var preview = PortionPreview(amount: .minutes(10), startKind: .spoken, from: place, stop: place, toEnd: false, aboutMinutes: nil, endsAt: "", longer: longer)
        XCTAssertEqual(preview.longer, longer)
        preview.longer = nil
        XCTAssertNil(preview.longer)
    }
}
