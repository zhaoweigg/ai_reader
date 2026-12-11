import XCTest
@testable import LeafReader

/// Continue to the next volume: series grouped by hand, their order, and how they sync.
@MainActor
final class BookSeriesTests: XCTestCase {
    private func library(_ titles: [String]) throws -> (LibraryStore, [Book]) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let disk = try LibraryDisk(root: root.appendingPathComponent("library"))
        var books: [Book] = []
        for (index, title) in titles.enumerated() {
            let source = root.appendingPathComponent("book\(index).txt")
            try Data("\(title), a book of its own \(index).".utf8).write(to: source)
            var book = try disk.prepareImport(source, existing: Set(books.map(\.fingerprint)))
            book.title = title
            books.append(book)
        }
        try disk.save(books)
        return (LibraryStore(root: root.appendingPathComponent("library"), seedSamples: false), books)
    }

    func testTitlesGiveTheirVolumeNumberAndSeriesStem() {
        let cases: [(String, String, Int?)] = [
            ("Foundation 2", "foundation", 2), ("Dune, Book 3", "dune", 3), ("The Expanse Vol. 4", "the expanse", 4),
            ("Wolf Hall (Part II)", "wolf hall", 2), ("Mistborn #1", "mistborn", 1), ("Les Misérables, Tome 5", "les miserables", 5),
            ("三体（第2部）", "三体", 2), ("盗墓笔记 第三卷", "盗墓笔记", 3), ("鬼吹灯 第十二册", "鬼吹灯", 12),
            ("The King and I", "the king and i", nil), ("Nineteen Eighty-Four", "nineteen eighty-four", nil), ("1984", "1984", nil)
        ]
        for (title, stem, volume) in cases {
            XCTAssertEqual(SeriesTitle.stem(title), stem, title)
            XCTAssertEqual(SeriesTitle.volume(title), volume, title)
        }
        XCTAssertEqual(SeriesTitle.displayStem("Dune, Book 3"), "Dune")
        XCTAssertEqual(["Foundation 10", "Foundation", "Foundation 2"].sorted(by: SeriesTitle.order), ["Foundation 2", "Foundation 10", "Foundation"])
    }

    func testTheNextVolumeFollowsTheOrderAndStaysRightAfterAReorderOrARemoval() throws {
        let (store, books) = try library(["Harbour One", "Harbour Two", "Harbour Three", "Elsewhere"])
        let series = UUID()
        store.setSeries(series, name: "  Harbour  ", members: books.prefix(3).map(\.id))
        XCTAssertEqual(store.volumes(inSeries: series).map(\.title), ["Harbour One", "Harbour Two", "Harbour Three"])
        XCTAssertEqual(store.book(books[0].id)?.series?.name, "Harbour")
        XCTAssertEqual(store.nextVolume(after: books[0].id)?.id, books[1].id)
        XCTAssertNil(store.nextVolume(after: books[2].id), "The last volume has no next")
        XCTAssertNil(store.nextVolume(after: books[3].id), "A book outside any series has no next")

        store.setSeries(series, name: "Harbour", members: [books[0].id, books[2].id, books[1].id])
        XCTAssertEqual(store.nextVolume(after: books[0].id)?.id, books[2].id, "Reordering changes what comes next")
        XCTAssertNil(store.nextVolume(after: books[1].id))

        store.remove(books[2].id)
        XCTAssertEqual(store.nextVolume(after: books[0].id)?.id, books[1].id, "A removed volume is skipped")
        XCTAssertEqual(store.volumeNumber(books[1].id), 2, "Places are counted among the volumes still owned")

        let restored = LibraryStore(root: try XCTUnwrap(store.disk?.root), seedSamples: false)
        XCTAssertEqual(restored.nextVolume(after: books[0].id)?.id, books[1].id, "The series is saved with the books")
    }

    func testLeavingMovingAndEndingASeries() throws {
        let (store, books) = try library(["A One", "A Two", "B One"])
        let first = UUID(), second = UUID()
        store.setSeries(first, name: "A", members: [books[0].id, books[1].id])
        store.setSeries(second, name: "B", members: [books[2].id, books[1].id])
        XCTAssertEqual(store.volumes(inSeries: first).map(\.id), [books[0].id], "A book belongs to one series and moves")
        XCTAssertEqual(store.nextVolume(after: books[2].id)?.id, books[1].id)
        let stamped = try XCTUnwrap(store.book(books[1].id)?.seriesUpdatedAt)
        store.setSeries(second, name: "B", members: [books[2].id, books[1].id])
        XCTAssertEqual(store.book(books[1].id)?.seriesUpdatedAt, stamped, "Saving an unchanged series changes nothing")
        store.setSeries(second, name: "B", members: [])
        XCTAssertNil(store.book(books[1].id)?.series)
        XCTAssertNotNil(store.book(books[1].id)?.seriesUpdatedAt, "Leaving is stamped, so sync carries it")
    }

    func testSuggestionsAreOtherVolumesOfTheSameTitleInVolumeOrder() throws {
        let (store, books) = try library(["The Expanse 3", "The Expanse 1", "the expanse, Book 2", "The Expanse Companion", "Other"])
        let suggestions = store.seriesSuggestions(for: books[1], excluding: [])
        XCTAssertEqual(suggestions.map(\.title), ["the expanse, Book 2", "The Expanse 3"])
        XCTAssertEqual(store.seriesSuggestions(for: books[1], excluding: [books[0].id]).map(\.title), ["the expanse, Book 2"])
    }

    func testTheNewerSeriesChangeWinsWhenRecordsMergeAndOlderRecordsStillDecode() throws {
        let (store, books) = try library(["Harbour One"])
        let series = UUID()
        store.setSeries(series, name: "Harbour", members: [books[0].id])
        let joined = SyncedBook(try XCTUnwrap(store.book(books[0].id)))
        var left = joined; left.series = nil; left.seriesUpdatedAt = Date().addingTimeInterval(5)
        XCTAssertNil(joined.merged(with: left).series, "A later removal on another device wins")
        XCTAssertNil(left.merged(with: joined).series)
        var renamed = joined; renamed.series?.name = "Harbour Tales"; renamed.seriesUpdatedAt = Date().addingTimeInterval(10)
        XCTAssertEqual(left.merged(with: renamed).series?.name, "Harbour Tales")

        var record = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(joined)) as? [String: Any])
        record.removeValue(forKey: "series"); record.removeValue(forKey: "seriesUpdatedAt")
        let old = try JSONDecoder().decode(SyncedBook.self, from: JSONSerialization.data(withJSONObject: record))
        XCTAssertNil(old.series)
        XCTAssertEqual(joined.merged(with: old).series?.id, series, "A device without series does not erase one")
        XCTAssertEqual(old.merged(with: joined).series?.id, series)

        var row = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode([store.books[0]])) as? [[String: Any]])
        row[0].removeValue(forKey: "series"); row[0].removeValue(forKey: "seriesUpdatedAt")
        XCTAssertNil(try JSONDecoder().decode([Book].self, from: JSONSerialization.data(withJSONObject: row)).first?.series)
    }
    func testBrowseGroupsByUUIDCountsCloudBooksAndUsesOneCanonicalName() throws {
        let (store, books) = try library(["Zed", "A One", "A Two", "B One"])
        let first = UUID(), second = UUID(), last = UUID()
        store.setSeries(first, name: "Same name", members: [books[1].id, books[2].id])
        store.setSeries(second, name: "Same name", members: [books[3].id])
        store.setSeries(last, name: "Zed", members: [books[0].id])
        let original = try XCTUnwrap(store.book(books[1].id))
        try FileManager.default.removeItem(at: XCTUnwrap(store.fileURL(original)))
        XCTAssertFalse(store.isDownloaded(original))
        XCTAssertEqual(store.seriesGroups.map(\.id), [first, second, last], "Same-name groups remain separate and use the first title")
        XCTAssertEqual(store.seriesGroup(first)?.volumes.count, 2, "iCloud-only members count")
        store.update(books[2].id, { $0.series?.name = "A renamed group"; $0.seriesUpdatedAt = Date().addingTimeInterval(5) }, immediately: true)
        XCTAssertEqual(store.seriesGroups.first?.name, "A renamed group")
        XCTAssertEqual(store.seriesGroup(first)?.name, "A renamed group")
        store.setSeries(first, name: "A renamed group", members: [])
        XCTAssertNil(store.seriesGroup(first), "The open group disappears after its last member leaves")
        XCTAssertEqual(store.seriesGroups.count, 2)
    }

}
