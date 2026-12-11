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

    func testMergeKeepsDestinationUUIDAndOrderThenAppendsSourceWithoutChangingReadingOrNotes() throws {
        let (store, books) = try library(["Source Two", "Source One", "Destination Two", "Destination One"])
        let source = UUID(), destination = UUID()
        store.setSeries(source, name: "Source", members: [books[1].id, books[0].id])
        store.setSeries(destination, name: "Destination", members: [books[3].id, books[2].id])
        store.update(books[1].id) { book in
            book.locator = "epubcfi(/6/4!/4/2:12)"; book.progress = 0.42
            book.bookmarks = [.init(label: "Keep", locator: "section:2", fraction: 0.2)]
            book.annotations = [.init(text: "Keep this note", locator: "section:2", chapter: "Two", fraction: 0.2)]
            book.finishedAt = Date(timeIntervalSince1970: 100)
        }
        let before = try XCTUnwrap(store.book(books[1].id))
        let preview = try XCTUnwrap(store.mergePreview(source: source, into: destination))
        XCTAssertEqual(preview.members, [books[3].id, books[2].id, books[1].id, books[0].id])
        XCTAssertEqual(store.mergeSeries(preview), .merged)
        XCTAssertTrue(store.volumes(inSeries: source).isEmpty)
        XCTAssertEqual(store.volumes(inSeries: destination).map(\.id), preview.members)
        XCTAssertTrue(store.volumes(inSeries: destination).allSatisfy { $0.series?.name == "Destination" && $0.series?.id == destination })
        let after = try XCTUnwrap(store.book(books[1].id))
        XCTAssertEqual(after.locator, before.locator); XCTAssertEqual(after.progress, before.progress)
        XCTAssertEqual(after.bookmarks, before.bookmarks); XCTAssertEqual(after.annotations, before.annotations)
        XCTAssertEqual(after.finishedAt, before.finishedAt)
        let restored = LibraryStore(root: try XCTUnwrap(store.disk?.root), seedSamples: false)
        XCTAssertEqual(restored.volumes(inSeries: destination).map(\.id), preview.members)
        let synced = SyncedBook(before).merged(with: SyncedBook(after))
        XCTAssertEqual(synced.series?.id, destination)
        XCTAssertEqual(synced.series?.name, "Destination")
    }

    func testMergeDeduplicatesBookIDsWithoutSortingOrDuplicatingPositions() throws {
        let a = UUID(), b = UUID(), c = UUID()
        XCTAssertEqual(SeriesMergePreview.appendingUnique([b, a, b], [a, c, c]), [b, a, c])
        let (store, books) = try library(["One", "Two"])
        let group = UUID()
        store.setSeries(group, name: "Group", members: [books[0].id, books[0].id, UUID(), books[1].id])
        XCTAssertEqual(store.volumes(inSeries: group).map { $0.series?.position }, [1, 2])
    }

    func testCancellingAPreviewWritesNothingEvenForSameNameGroups() throws {
        let (store, books) = try library(["One", "Two"])
        let source = UUID(), destination = UUID()
        store.setSeries(source, name: "Harbour", members: [books[0].id])
        store.setSeries(destination, name: "Harbour", members: [books[1].id])
        let before = store.books
        var saves = 0; store.onSave = { saves += 1 }
        let preview = try XCTUnwrap(store.mergePreview(source: source, into: destination))
        XCTAssertEqual(preview.name, "Harbour")
        XCTAssertEqual(store.books, before)
        XCTAssertEqual(saves, 0)
        let restored = LibraryStore(root: try XCTUnwrap(store.disk?.root), seedSamples: false)
        XCTAssertEqual(restored.books, before)
        XCTAssertEqual(store.matchingSeries(to: source), [destination])
    }

    func testStaleMergePreviewRefreshesBeforeSavingAndRequiresAnotherConfirmation() throws {
        let (store, books) = try library(["A", "B", "C"])
        let source = UUID(), destination = UUID()
        store.setSeries(source, name: "Source", members: [books[0].id])
        store.setSeries(destination, name: "Destination", members: [books[1].id, books[2].id])
        let preview = try XCTUnwrap(store.mergePreview(source: source, into: destination))
        store.setSeries(destination, name: "Renamed by sync", members: [books[2].id, books[1].id])
        let before = store.books
        let fresh = try XCTUnwrap(store.mergePreview(source: source, into: destination))
        XCTAssertEqual(store.mergeSeries(preview), .refreshed(fresh))
        XCTAssertEqual(store.books, before, "A stale confirmation does not write")
        XCTAssertEqual(fresh.members, [books[2].id, books[1].id, books[0].id])
        XCTAssertEqual(store.mergeSeries(fresh), .merged)
        XCTAssertTrue(store.volumes(inSeries: destination).allSatisfy { $0.series?.name == "Renamed by sync" })
    }

    func testDisappearingGroupInvalidatesMergeAndAmbiguousSameNamesDoNotPreselectAPartner() throws {
        let (store, books) = try library(["A", "B", "C"])
        let ids = [UUID(), UUID(), UUID()]
        for (index, id) in ids.enumerated() { store.setSeries(id, name: "Harbour", members: [books[index].id]) }
        XCTAssertEqual(store.matchingSeries(to: ids[0]).count, 2)
        let preview = try XCTUnwrap(store.mergePreview(source: ids[0], into: ids[1]))
        store.setSeries(ids[1], name: "Harbour", members: [])
        let before = store.books
        XCTAssertEqual(store.mergeSeries(preview), .refreshed(nil))
        XCTAssertEqual(store.books, before)
    }

    func testNameConflictsUseNewestMemberThenSavedOrderThenFingerprintAndExplicitSaveNormalizes() throws {
        let (store, books) = try library(["A", "B", "C"])
        let group = UUID(), time = Date(timeIntervalSince1970: 100)
        store.setSeries(group, name: "Original", members: books.map(\.id))
        store.update(books[0].id) { $0.series?.name = "Old"; $0.seriesUpdatedAt = time }
        store.update(books[1].id) { $0.series?.name = "Latest"; $0.seriesUpdatedAt = time.addingTimeInterval(1) }
        store.update(books[2].id) { $0.series?.name = "Third"; $0.seriesUpdatedAt = time }
        XCTAssertEqual(store.seriesName(for: group), "Latest")
        store.update(books[0].id) { $0.seriesUpdatedAt = time.addingTimeInterval(1) }
        XCTAssertEqual(store.seriesName(for: group), "Old", "Saved order wins a timestamp tie")
        store.update(books[1].id) { $0.series?.position = 1 }
        let first = [books[0], books[1]].min { $0.fingerprint < $1.fingerprint }!
        XCTAssertEqual(store.seriesName(for: group), first.id == books[0].id ? "Old" : "Latest")
        let name = store.seriesName(for: group)
        store.setSeries(group, name: name, members: store.volumes(inSeries: group).map(\.id))
        XCTAssertTrue(store.volumes(inSeries: group).allSatisfy { $0.series?.name == name })
    }

    func testPickerMoveIdentifiesOldGroupAndWarnsWhenItEndsBeforeApplying() throws {
        let (store, books) = try library(["Move me", "Keep me", "Destination"])
        let old = UUID(), destination = UUID()
        store.setSeries(old, name: "Old group", members: [books[0].id, books[1].id])
        store.setSeries(destination, name: "New group", members: [books[2].id])
        let before = store.books
        let review = store.seriesEditReview(destination, members: [books[2].id, books[0].id])
        XCTAssertTrue(review.requiresConfirmation)
        XCTAssertEqual(review.moves.first?.oldGroupID, old)
        XCTAssertEqual(review.moves.first?.oldGroupName, "Old group")
        XCTAssertEqual(review.moves.first?.endsOldGroup, false)
        XCTAssertEqual(store.books, before, "Review and cancel leave both groups alone")
        store.setSeries(destination, name: "Old group", members: [books[2].id])
        XCTAssertEqual(store.seriesEditReview(destination, members: [books[2].id, books[0].id]).moves.first?.oldGroupFirstTitle, "Move me")
        let all = [books[2].id, books[0].id, books[1].id]
        XCTAssertTrue(store.seriesEditReview(destination, members: all).moves.allSatisfy(\.endsOldGroup))
        store.setSeries(destination, name: store.seriesName(for: destination), members: all)
        XCTAssertTrue(store.volumes(inSeries: old).isEmpty)
        XCTAssertEqual(store.volumes(inSeries: destination).map(\.id), all)
    }

    func testLastMemberRemovalAndEndSeriesRequireConfirmationAndCancelDoesNotWrite() throws {
        let (store, books) = try library(["Only volume"])
        let id = UUID()
        store.setSeries(id, name: "One", members: [books[0].id])
        let before = store.books
        XCTAssertTrue(store.seriesEditReview(id, members: []).endsSeries)
        XCTAssertTrue(store.seriesEditReview(id, members: []).requiresConfirmation)
        XCTAssertFalse(store.seriesEditReview(id, members: [books[0].id]).requiresConfirmation)
        XCTAssertFalse(store.seriesEditReview(UUID(), members: []).requiresConfirmation)
        XCTAssertEqual(store.books, before)
        store.setSeries(id, name: "One", members: [])
        XCTAssertEqual(store.books.count, 1)
        XCTAssertNil(store.book(books[0].id)?.series)
    }

    func testOptionalGroupingSuggestionsRequireDistinctRecognizedNumbersAndUngroupedBooks() throws {
        let (store, books) = try library(["Harbour Vol. 3", "Harbour Vol. 1", "Harbour Companion", "Ambiguous 1", "Ambiguous Book 1", "Other 1", "Other 2"])
        store.setSeries(UUID(), name: "Already grouped", members: [books[6].id])
        let suggestions = store.ungroupedSeriesSuggestions
        XCTAssertEqual(suggestions.count, 1)
        XCTAssertEqual(suggestions.first?.name, "Harbour")
        XCTAssertEqual(suggestions.first?.members, [books[1].id, books[0].id])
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
