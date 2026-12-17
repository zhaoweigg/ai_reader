import XCTest
@testable import LeafReader

final class GoalWordingTests: XCTestCase {
    func testOpenMetPastUpcomingAndClosedWording() throws {
        let english = try language("en")
        let open = goal(count: 3)
        XCTAssertEqual(GoalWording.tile(open, pace: .ahead, bundle: english), "Books · 3 of 12 · Ahead")
        XCTAssertEqual(GoalWording.line(open, pace: .ahead, bundle: english), "3 of 12 books in 2027 · Ahead")
        XCTAssertEqual(GoalWording.line(open, pace: nil, bundle: english), "3 of 12 books in 2027")
        XCTAssertEqual(GoalWording.tileAccessibility(open, pace: .ahead, bundle: english),
                       "Books this year, 3 of 12, ahead of pace. Show counted books.")
        let met = goal(count: 12)
        XCTAssertEqual(GoalWording.tile(met, pace: nil, bundle: english), "Books · 12 of 12")
        XCTAssertEqual(GoalWording.line(met, pace: nil, bundle: english), "12 of 12 books in 2027 · Goal met")
        let past = goal(count: 13)
        XCTAssertEqual(GoalWording.tile(past, pace: nil, bundle: english), "Books · 13 this year")
        XCTAssertEqual(GoalWording.line(past, pace: nil, bundle: english), "13 books in 2027 · goal was 12")
        XCTAssertEqual(GoalWording.line(goal(count: 0, phase: .upcoming), pace: nil, bundle: english),
                       "12 books in 2027 · Starts 1 Jan")
        let closed = goal(count: 9, phase: .closed)
        XCTAssertEqual(GoalWording.line(closed, pace: nil, bundle: english), "9 books in 2027")
        XCTAssertEqual(GoalWording.closedTarget(closed, bundle: english), "Your goal was 12")
        XCTAssertEqual(GoalWording.offer(year: 2028, bundle: english), "Set a goal for 2028")
    }

    func testOneBookTargetUsesSingular() throws {
        let english = try language("en")
        var single = goal(count: 0, phase: .upcoming)
        single.target = 1
        XCTAssertEqual(GoalWording.line(single, pace: nil, bundle: english), "1 book in 2027 · Starts 1 Jan")
        single.phase = .open
        XCTAssertEqual(GoalWording.line(single, pace: .onTrack, bundle: english), "0 of 1 book in 2027 · On track")
    }

    func testChineseWordingAndVoiceOver() throws {
        let chinese = try language("zh-Hans")
        let open = goal(count: 3)
        XCTAssertEqual(GoalWording.tile(open, pace: .ahead, bundle: chinese), "读完 · 3 / 12 本 · 超前")
        XCTAssertEqual(GoalWording.line(open, pace: .behind, bundle: chinese), "2027 年读完 3 / 12 本 · 落后")
        XCTAssertEqual(GoalWording.line(open, pace: .onTrack, bundle: chinese), "2027 年读完 3 / 12 本 · 按计划")
        XCTAssertEqual(GoalWording.tileAccessibility(open, pace: .ahead, bundle: chinese),
                       "今年的目标是 12 本，已读完 3 本，进度超前。查看计入的书籍。")
    }

    func testPaceWordingUsesWholeBooksAndHalfWeeks() {
        var pace = BooksPace(met: false, word: .behind, even: 5.59, wholeBooksApart: 1,
                             toGo: 8, daysLeft: 195, halfWeeksEach: 3.5)
        XCTAssertEqual(GoalWording.paceDetail(pace), "1 behind an even pace")
        XCTAssertEqual(GoalWording.wayForward(pace), "8 to go · about one every 3½ weeks")
        pace.daysLeft = 5
        pace.toGo = 3
        pace.halfWeeksEach = nil
        XCTAssertEqual(GoalWording.wayForward(pace), "3 to go · 5 days left")
    }

    @MainActor func testAskLeafLibraryViewHasOnlyLibraryFacts() throws {
        let book = Book(id: UUID(), title: "Example", author: "Author", fileName: "Example.txt", format: .txt, fingerprint: "test")
        let listing = ChatScreen.libraryView([book], list: "Finished", limit: 10)
        let item = try XCTUnwrap((listing["items"] as? [[String: Any]])?.first)
        XCTAssertEqual(Set(item.keys), ["rank", "title", "author", "format", "progress_percent", "status"])
        let text = String(describing: listing)
        for key in ["goal", "pace", "target", "counted", "waiting"] { XCTAssertFalse(text.contains(key)) }
    }

    private func language(_ identifier: String) throws -> Bundle {
        let path = try XCTUnwrap(Bundle.main.path(forResource: identifier, ofType: "lproj"))
        return try XCTUnwrap(Bundle(path: path))
    }

    private func goal(count: Int, phase: GoalPhase = .open) -> BooksGoalSummary {
        let first = LocalDay(year: 2027, month: 1, day: 1)
        return BooksGoalSummary(year: 2027, generation: 0, target: 12, paceStart: first, phase: phase,
                                counted: (0..<count).map {
                                    CountedBook(book: String($0), title: "", author: "", day: first, kind: .byHand, uncertain: false)
                                }, waiting: [], countedBeforeStart: 0)
    }
}
