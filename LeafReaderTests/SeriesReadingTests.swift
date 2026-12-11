import XCTest
@testable import LeafReader

final class SeriesReadingTests: XCTestCase {
    private func book(_ title: String, position: Int = 1) -> Book {
        Book(id: UUID(), title: title, author: "Leaf", fileName: "book.txt", format: .txt,
             fingerprint: title, series: BookSeries(id: UUID(), name: "Harbour", position: position))
    }
    private let stamp = Date(timeIntervalSince1970: 1_700_000_000)

    func testContinueTheMostRecentlyReadVolumeBeforeAnEarlierUnreadVolume() {
        let first = book("Harbour Vol. 1")
        var third = book("Harbour Vol. 3"); third.lastOpenedAt = stamp; third.lastReadAt = stamp
        third.locator = "saved-passage"; third.progress = 0.42
        let chosen = SeriesReadingAction.choose(from: [first, third])
        XCTAssertEqual(chosen?.kind, .continue)
        XCTAssertEqual(chosen?.book.id, third.id)
        XCTAssertEqual(chosen?.book.locator, "saved-passage")
    }

    func testActivityUsesLastReadWithLastOpenedAsFallbackAndTiesKeepSeriesOrder() {
        var first = book("One"); first.lastOpenedAt = stamp.addingTimeInterval(100); first.lastReadAt = stamp
        var second = book("Two"); second.lastOpenedAt = stamp.addingTimeInterval(1)
        XCTAssertEqual(SeriesReadingAction.choose(from: [first, second])?.book.id, second.id)
        second.lastOpenedAt = stamp
        XCTAssertEqual(SeriesReadingAction.choose(from: [first, second])?.book.id, first.id)
    }

    func testAcceptanceFinishThreeOffersFourWhileOneRemainsUnread() {
        let first = book("Harbour Vol. 1"), fourth = book("Harbour Vol. 4")
        var third = book("Harbour Vol. 3"); third.finishedAt = stamp
        XCTAssertEqual(SeriesReadingAction.choose(from: [first, third, fourth]), .init(kind: .readNext, book: fourth))
    }

    func testReadNextStartsAtTheTopAndWrapsAfterTheFurthestFinished() {
        let first = book("One"), second = book("Two")
        XCTAssertEqual(SeriesReadingAction.choose(from: [first, second]), .init(kind: .readNext, book: first))
        var last = book("Three"); last.finishedAt = stamp
        XCTAssertEqual(SeriesReadingAction.choose(from: [first, second, last])?.book.id, first.id)
    }

    func testReadNextSkipsShelfRemovalsAndAllRemovedHasNoAction() {
        var removed = book("One"); removed.lastOpenedAt = stamp; removed.lastReadAt = stamp
        removed.shelfRemovedAt = stamp.addingTimeInterval(1)
        let unread = book("Two")
        XCTAssertEqual(SeriesReadingAction.choose(from: [removed, unread]), .init(kind: .readNext, book: unread))
        XCTAssertNil(SeriesReadingAction.choose(from: [removed]))
        removed.lastReadAt = stamp.addingTimeInterval(2)
        XCTAssertEqual(SeriesReadingAction.choose(from: [removed])?.kind, .continue)
        removed.shelfRemovedAt = removed.lastReadAt
        XCTAssertNil(SeriesReadingAction.choose(from: [removed]), "A read at the removal time does not supersede it")
    }

    func testAllFinishedAndEmptyHaveNoReadingAction() {
        var first = book("One"); first.finishedAt = stamp; first.lastOpenedAt = stamp
        let group = LibrarySeries(id: UUID(), volumes: [first])
        XCTAssertTrue(group.allFinished)
        XCTAssertEqual(group.finishedCount, 1)
        XCTAssertNil(group.next)
        XCTAssertNil(SeriesReadingAction.choose(from: []))
        XCTAssertFalse(LibrarySeries(id: UUID(), volumes: []).allFinished)
    }

    func testGapUsesTitleNumbersWithoutAddingOwnedBooks() {
        let first = book("Harbour, Vol. 1"), third = book("Harbour, Vol. 3")
        XCTAssertEqual(SeriesGap.hints(in: [first, third]), [.init(beforeBookID: third.id, from: 1, to: 3)])
        XCTAssertEqual(LibrarySeries(id: UUID(), volumes: [first, third]).volumes.count, 2)
    }

    func testChineseAndRomanTitleGaps() {
        let first = book("港湾 第一卷"), third = book("港湾 第三卷")
        XCTAssertEqual(SeriesGap.hints(in: [first, third]).map(\.to), [3])
        XCTAssertEqual(SeriesGap.hints(in: [book("Harbour Part I"), book("Harbour Part IV")]).map(\.to), [4])
    }

    func testGapSuppressedForAmbiguousTitlesDifferentStemsDuplicatesAndManualOrder() {
        for titles in [["Harbour Vol. 1", "Harbour Companion"], ["Harbour Vol. 1", "Elsewhere Vol. 3"],
                       ["Harbour Vol. 1", "Harbour Vol. 1", "Harbour Vol. 3"],
                       ["Harbour Vol. 3", "Harbour Vol. 1"], ["Harbour Vol. 0", "Harbour Vol. 3"]] {
            XCTAssertTrue(SeriesGap.hints(in: titles.map { book($0) }).isEmpty, titles.joined(separator: ", "))
        }
    }

    func testStoredPositionGapsAloneNeverGiveAHint() {
        XCTAssertTrue(SeriesGap.hints(in: [book("Harbour Vol. 1", position: 1), book("Harbour Vol. 2", position: 7)]).isEmpty)
        XCTAssertTrue(SeriesGap.hints(in: [book("One", position: 1), book("Two", position: 3)]).isEmpty)
    }

    func testCanonicalNameUsesNewestEditThenSavedOrderAndFingerprint() {
        var first = book("One", position: 1), second = book("Two", position: 2)
        first.series?.name = "Old"; second.series?.name = "New"
        first.seriesUpdatedAt = stamp; second.seriesUpdatedAt = stamp.addingTimeInterval(1)
        XCTAssertEqual(LibrarySeries(id: UUID(), volumes: [first, second]).name, "New")
        second.seriesUpdatedAt = stamp
        XCTAssertEqual(LibrarySeries(id: UUID(), volumes: [second, first]).name, "Old")
        first.series?.position = 2; first.fingerprint = "a"; second.fingerprint = "b"
        XCTAssertEqual(LibrarySeries(id: UUID(), volumes: [second, first]).name, "Old")
    }
}
