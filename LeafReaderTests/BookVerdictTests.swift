import XCTest
@testable import LeafReader

/// About this book: the private verdict kept with a book, and the details read from its own file.
@MainActor
final class BookVerdictTests: XCTestCase {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
    private func library(_ root: URL) throws -> (LibraryStore, Book) {
        let source = root.appendingPathComponent("Finished.txt")
        try Data("The last page of a good book.".utf8).write(to: source)
        let disk = try LibraryDisk(root: root.appendingPathComponent("library"))
        var book = try disk.prepareImport(source, existing: [])
        book.progress = 1
        book.finishedAt = Date(); book.finishedUpdatedAt = Date()
        book.annotations = [BookAnnotation(text: "The line I keep", locator: "epubcfi(/6/2!/4/2)", chapter: "One", fraction: 0.9)]
        try disk.save([book])
        return (LibraryStore(root: root.appendingPathComponent("library"), seedSamples: false), book)
    }

    func testTheVerdictAndFavoritePassageSurviveRelaunchAndAreTrimmedToTheLimit() throws {
        let root = try directory()
        let (store, book) = try library(root)
        XCTAssertTrue(book.isFinished)
        let passage = try XCTUnwrap(book.annotations.first)
        store.setVerdict(book.id, text: "Worth the slow start.", passageID: passage.id)
        let restored = LibraryStore(root: root.appendingPathComponent("library"), seedSamples: false)
        XCTAssertEqual(restored.books.first?.verdict?.text, "Worth the slow start.")
        XCTAssertEqual(restored.books.first?.verdict?.passageID, passage.id)

        restored.setVerdict(book.id, text: String(repeating: "a", count: BookVerdict.textLimit + 50), passageID: passage.id)
        XCTAssertEqual(restored.books.first?.verdict?.text.count, BookVerdict.textLimit)
    }

    func testAnUnwrittenVerdictStaysAbsentAndAClearingIsKeptWithItsTime() throws {
        let (store, book) = try library(try directory())
        store.setVerdict(book.id, text: "  ", passageID: nil)
        XCTAssertNil(store.books.first?.verdict, "Opening About and leaving it empty writes nothing")
        store.setVerdict(book.id, text: "First thoughts", passageID: nil)
        let written = try XCTUnwrap(store.books.first?.verdict?.updatedAt)
        store.setVerdict(book.id, text: "First thoughts", passageID: nil)
        XCTAssertEqual(store.books.first?.verdict?.updatedAt, written, "An unchanged save keeps its time, so it cannot win a sync")
        store.setVerdict(book.id, text: "", passageID: nil)
        let cleared = try XCTUnwrap(store.books.first?.verdict)
        XCTAssertTrue(cleared.isEmpty)
        XCTAssertGreaterThanOrEqual(cleared.updatedAt, written)
    }

    func testLibrariesSavedBeforeVerdictsStillLoadAndSyncRecordsWithoutOneDecode() throws {
        let root = try directory()
        let (store, book) = try library(root)
        store.setVerdict(book.id, text: "Kept", passageID: nil)
        // An older manifest and an older sync record have no verdict key at all.
        let manifest = try JSONEncoder().encode(store.books)
        var rows = try XCTUnwrap(JSONSerialization.jsonObject(with: manifest) as? [[String: Any]])
        rows[0].removeValue(forKey: "verdict")
        let old = try JSONDecoder().decode([Book].self, from: JSONSerialization.data(withJSONObject: rows))
        XCTAssertNil(old.first?.verdict)
        XCTAssertEqual(old.first?.annotations, store.books.first?.annotations)

        var record = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(SyncedBook(store.books[0]))) as? [String: Any])
        record.removeValue(forKey: "verdict")
        let synced = try JSONDecoder().decode(SyncedBook.self, from: JSONSerialization.data(withJSONObject: record))
        XCTAssertNil(synced.verdict)
        // A device without verdicts does not erase one when the records merge.
        XCTAssertEqual(SyncedBook(store.books[0]).merged(with: synced).verdict?.text, "Kept")
        XCTAssertEqual(synced.merged(with: SyncedBook(store.books[0])).verdict?.text, "Kept")
    }

    func testTheBookFileGivesItsDescriptionAsParagraphsAndOnlyItsRealISBN() async throws {
        let url = try XCTUnwrap(Bundle(for: type(of: self)).url(forResource: "AboutBook.epub", withExtension: nil, subdirectory: "Fixtures"))
        let book = Book(id: UUID(), title: "The Keeper's Log", author: "Leaf Fixtures", fileName: "AboutBook.epub", format: .epub, fingerprint: "fixture")
        let metadata = try await BookMetadataLoader.load(book, from: url, cover: false)
        XCTAssertNil(metadata.cover, "A description lookup does not read the cover")
        XCTAssertEqual(metadata.isbns, ["9780306406157"], "The urn:isbn identifier counts; the uuid does not")
        let description = try XCTUnwrap(metadata.description)
        XCTAssertTrue(description.hasPrefix("A lighthouse keeper’s daughter inherits the log"), description)
        XCTAssertFalse(description.contains("<"), "Markup is removed")
        XCTAssertEqual(description.components(separatedBy: "\n\n").count, 5, "One paragraph per <p>")
        XCTAssertTrue(description.contains("waited on the quay.\nEach entry"), "A line break stays a line break")
        XCTAssertTrue(description.hasSuffix("not a real book."))
    }

    func testABookWithoutADescriptionOrISBNSaysSo() async throws {
        let url = try XCTUnwrap(Bundle(for: type(of: self)).url(forResource: "Footnotes.epub", withExtension: nil, subdirectory: "Fixtures"))
        let book = Book(id: UUID(), title: "Footnotes", author: "Leaf Fixtures", fileName: "Footnotes.epub", format: .epub, fingerprint: "fixture")
        let metadata = try await BookMetadataLoader.load(book, from: url, cover: false)
        XCTAssertNil(metadata.description)
        XCTAssertEqual(metadata.isbns, [], "A uuid identifier is not an ISBN")
    }
}
