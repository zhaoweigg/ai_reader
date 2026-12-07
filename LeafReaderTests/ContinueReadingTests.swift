import XCTest
@testable import LeafReader

/// Continue reading and the Finished status: labels, shelf order, changes by hand, the
/// one-time migration of older libraries, and how the fields merge across devices.
@MainActor
final class ContinueReadingTests: XCTestCase {
    private func library(_ books: [Book], migrated: Bool = true) throws -> (LibraryStore, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let disk = try LibraryDisk(root: root)
        try disk.save(books)
        if migrated { try Data().write(to: root.appendingPathComponent(".continue-reading-v1")) }
        return (LibraryStore(root: root, seedSamples: false), root)
    }
    private func book(_ title: String, progress: Double = 0, opened: Double? = nil, read: Double? = nil) -> Book {
        var book = Book(id: UUID(), title: title, author: "Author", fileName: "\(title).epub", format: .epub, fingerprint: "fp-\(title)")
        book.progress = progress
        book.lastOpenedAt = opened.map(Date.init(timeIntervalSince1970:))
        book.lastReadAt = read.map(Date.init(timeIntervalSince1970:))
        return book
    }

    func testLabelsSayJustStartedNeverShow100WithoutFinishedAndAlmostDoneFrom95() {
        XCTAssertEqual(ReadingStatus(book("A", progress: 0, opened: 1)).label, "Just started")
        XCTAssertEqual(ReadingStatus(book("A", progress: 0.004, opened: 1, read: 2)).label, "Just started")
        XCTAssertEqual(ReadingStatus(book("A", progress: 0.42, opened: 1)).label, "42% read")
        XCTAssertEqual(ReadingStatus(book("A", progress: 0.949, opened: 1)).label, "94% read")
        XCTAssertEqual(ReadingStatus(book("A", progress: 0.95, opened: 1)).label, "Almost done")
        XCTAssertEqual(ReadingStatus(book("A", progress: 1, opened: 1)).label, "Almost done", "An unfinished book at its last page is not Finished")
        var done = book("A", progress: 0.3, opened: 1); done.finishedAt = Date()
        XCTAssertEqual(ReadingStatus(done).label, "Finished", "Finished at any place, by hand")
        XCTAssertEqual(ReadingStatus.percent(1, finished: false), 99)
        XCTAssertEqual(ReadingStatus.percent(1, finished: true), 100)
        XCTAssertEqual(ReadingStatus.percent(0.555, finished: false), 55)
    }

    func testTheShelfHoldsOpenedUnfinishedBooksMostRecentlyReadFirst() throws {
        var finished = book("Finished", progress: 0.4, opened: 50, read: 50); finished.finishedAt = Date()
        let (store, _) = try library([
            book("Read long ago", progress: 0.3, opened: 900, read: 10),
            book("Read lately", progress: 0.6, opened: 20, read: 300),
            book("Opened only", opened: 200),
            book("Never opened"),
            finished
        ])
        XCTAssertEqual(store.continueReading.map(\.title), ["Read lately", "Opened only", "Read long ago"],
                       "The last reading orders the shelf, not the last open; a never-read book uses its open")
    }

    func testRemovingTakesABookOffUntilItIsReadAgainAndUndoPutsItBack() throws {
        let (store, _) = try library([book("First", progress: 0.3, opened: 1, read: 100), book("Second", progress: 0.5, opened: 1, read: 200)])
        let first = try XCTUnwrap(store.books.first { $0.title == "First" })
        let undo = try XCTUnwrap(store.removeFromContinueReading(first.id))
        XCTAssertEqual(store.continueReading.map(\.title), ["Second"])
        XCTAssertEqual(store.book(first.id)?.progress, 0.3, "The place stays")
        store.undo(undo)
        XCTAssertEqual(store.continueReading.map(\.title), ["Second", "First"])

        store.removeFromContinueReading(first.id)
        store.open(first.id)
        XCTAssertFalse(store.continueReading.contains { $0.id == first.id }, "Opening to look is not reading")
        store.noteReading(first.id, at: 0.31, atEnd: false)
        XCTAssertEqual(store.continueReading.first?.id, first.id, "Reading brings it back, at the front")
    }

    func testReadingToTheEndFinishesMarkingByHandHasUndoAndReadAgainStartsOverKeepingNotes() throws {
        var source = book("Book", progress: 0.5, opened: 1, read: 1)
        source.annotations = [BookAnnotation(text: "A line", locator: "epubcfi(/6/2!/4/2)", chapter: "One", fraction: 0.2)]
        let (store, root) = try library([source])
        let id = source.id
        store.noteReading(id, at: 0.6, atEnd: false)
        XCTAssertFalse(store.book(id)?.isFinished == true)
        store.noteReading(id, at: 1, atEnd: true)
        XCTAssertTrue(store.book(id)?.isFinished == true)
        XCTAssertTrue(store.continueReading.isEmpty, "A finished book leaves the shelf")

        store.markUnfinished(id)
        let undo = try XCTUnwrap(store.markFinished(id))
        XCTAssertTrue(store.book(id)?.isFinished == true)
        store.undo(undo)
        XCTAssertFalse(store.book(id)?.isFinished == true)

        store.markFinished(id)
        store.readAgain(id)
        let again = try XCTUnwrap(store.book(id))
        XCTAssertFalse(again.isFinished)
        XCTAssertEqual(again.progress, 0); XCTAssertEqual(again.locator, "")
        XCTAssertEqual(again.annotations.count, 1, "Highlights and notes stay")
        XCTAssertEqual(store.continueReading.first?.id, id)
        store.flush()
        XCTAssertEqual(LibraryStore(root: root, seedSamples: false).book(id)?.lastReadAt, again.lastReadAt, "Saved with the book")
    }

    func testOlderLibrariesAreMigratedOnceFromTheBestEvidenceStored() throws {
        var recap = book("Recap stop", progress: 0.4, opened: 900)
        recap.positionUpdatedAt = Date(timeIntervalSince1970: 800)
        recap.readingMarker = ReadingMarker(edition: "fp-Recap stop", locator: "epubcfi(/6/2!/4/2)", progress: 0.4, chapter: "One", readAt: Date(timeIntervalSince1970: 100))
        var moved = book("Moved", progress: 0.2, opened: 50); moved.positionUpdatedAt = Date(timeIntervalSince1970: 400)
        var ended = book("Ended", progress: 0.997, opened: 70); ended.positionUpdatedAt = Date(timeIntervalSince1970: 600)
        let stuck = book("Scroll at 79%", progress: 0.79, opened: 30)
        let (store, root) = try library([recap, moved, ended, stuck], migrated: false)
        XCTAssertEqual(store.book(recap.id)?.lastReadAt, Date(timeIntervalSince1970: 100), "Recap's stop is reading only")
        XCTAssertEqual(store.book(moved.id)?.lastReadAt, Date(timeIntervalSince1970: 400))
        XCTAssertEqual(store.book(stuck.id)?.lastReadAt, Date(timeIntervalSince1970: 30))
        XCTAssertEqual(store.book(ended.id)?.finishedAt, Date(timeIntervalSince1970: 600), "Read to the end before: Finished")
        XCTAssertFalse(store.book(stuck.id)?.isFinished == true)
        XCTAssertEqual(store.continueReading.map(\.title), ["Moved", "Recap stop", "Scroll at 79%"])

        store.markUnfinished(ended.id); store.flush()
        XCTAssertFalse(LibraryStore(root: root, seedSamples: false).book(ended.id)?.isFinished == true, "The migration runs once")
    }

    func testTheNewerChangeWinsAcrossDevicesAndProgressNeverUnfinishes() throws {
        var local = book("Book", progress: 1, opened: 10, read: 100)
        local.finishedAt = Date(timeIntervalSince1970: 100); local.finishedUpdatedAt = Date(timeIntervalSince1970: 100)
        local.positionUpdatedAt = Date(timeIntervalSince1970: 100)
        let mine = SyncedBook(local)

        // An older device moves the place later, far from the end: still finished.
        var elsewhere = mine; elsewhere.progress = 0.3; elsewhere.positionUpdatedAt = Date(timeIntervalSince1970: 200)
        elsewhere.finishedAt = nil; elsewhere.finishedUpdatedAt = nil; elsewhere.lastReadAt = Date(timeIntervalSince1970: 200)
        let merged = mine.merged(with: elsewhere)
        XCTAssertNotNil(merged.finishedAt); XCTAssertEqual(merged.progress, 0.3)
        XCTAssertEqual(merged.lastReadAt, Date(timeIntervalSince1970: 200), "The latest reading on any device")

        // Unfinished later on the other device: that change wins both ways.
        var unmarked = mine; unmarked.finishedAt = nil; unmarked.finishedUpdatedAt = Date(timeIntervalSince1970: 300)
        XCTAssertNil(mine.merged(with: unmarked).finishedAt)
        XCTAssertNil(unmarked.merged(with: mine).finishedAt)

        // Removed from the shelf on one device, undone later on another.
        var removed = mine; removed.shelfRemovedAt = Date(timeIntervalSince1970: 400); removed.shelfUpdatedAt = Date(timeIntervalSince1970: 400)
        var restored = mine; restored.shelfRemovedAt = nil; restored.shelfUpdatedAt = Date(timeIntervalSince1970: 500)
        XCTAssertNil(removed.merged(with: restored).shelfRemovedAt)
        XCTAssertEqual(mine.merged(with: removed).shelfRemovedAt, Date(timeIntervalSince1970: 400))

        // A record written by a version without these fields keeps them.
        var record = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(removed)) as? [String: Any])
        for key in ["finishedAt", "finishedUpdatedAt", "shelfRemovedAt", "shelfUpdatedAt", "lastReadAt"] { record.removeValue(forKey: key) }
        let old = try JSONDecoder().decode(SyncedBook.self, from: JSONSerialization.data(withJSONObject: record))
        XCTAssertNotNil(removed.merged(with: old).finishedAt)
        XCTAssertNotNil(old.merged(with: removed).shelfRemovedAt)
        var applied = local; removed.merged(with: old).apply(to: &applied)
        XCTAssertTrue(applied.isFinished); XCTAssertNotNil(applied.shelfRemovedAt)
    }
}
