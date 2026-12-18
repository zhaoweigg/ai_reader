#if DEBUG
import Foundation

/// Continue reading with `count` books in progress, read at staggered times: the samples
/// first (the second almost done, the PDF in third place), then plain-text books made up
/// for the test, so the shelf can hold more than the six it shows.
enum UITestShelfFixture {
    static func books(_ samples: [Book], count: Int, disk: LibraryDisk) throws -> [Book] {
        var books = samples
        let wanted = max(1, min(9, count))
        let extra = max(0, wanted - books.count)
        for index in 0..<extra {
            let url = disk.root.appendingPathComponent("Shelf Book \(index + 1).txt")
            try Data("Shelf Book \(index + 1)\n\nA book made up for the Continue reading test, number \(index + 1).".utf8).write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            var book = try disk.prepareImport(url, existing: Set(books.map(\.fingerprint)))
            book.title = "Shelf Book \(index + 1)"; book.author = "Leaf Fixtures"
            books.append(book)
        }
        let now = Date()
        let progress: [Double] = [0.42, 0.97, 0.18, 0.003, 0.55, 0.3, 0.7, 0.25, 0.6]
        for index in books.indices.prefix(wanted) {
            let when = now.addingTimeInterval(-Double(index) * 26 * 3600 - 600)
            books[index].lastOpenedAt = when
            books[index].progress = progress[index]
            books[index].positionUpdatedAt = when
            // The fourth was opened and never read on: "Just started".
            books[index].lastReadAt = index == 3 ? nil : when
        }
        return books
    }
    /// A Library as the owner's: `count` books (4–16), the first four in progress, the last two
    /// finished, the fifth a favourite, so each tab shows a different, mostly short grid.
    static func library(_ samples: [Book], count: Int, disk: LibraryDisk) throws -> [Book] {
        var books = samples
        let wanted = max(4, min(16, count))
        let chinese = Locale.preferredLanguages.first?.hasPrefix("zh") == true
        for index in 0..<max(0, wanted - books.count) {
            let title = chinese ? "书架书 \(index + 1)" : "Library Book \(index + 1)"
            let url = disk.root.appendingPathComponent("Library Book \(index + 1).txt")
            try Data("\(title)\n\nA book made up for the Library tabs test, number \(index + 1).".utf8).write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            var book = try disk.prepareImport(url, existing: Set(books.map(\.fingerprint)))
            book.title = title; book.author = chinese ? "叶子编辑部" : "Leaf Fixtures"
            books.append(book)
        }
        let now = Date()
        for index in books.indices.prefix(4) {
            let when = now.addingTimeInterval(-Double(index) * 26 * 3600 - 600)
            books[index].lastOpenedAt = when; books[index].lastReadAt = when; books[index].positionUpdatedAt = when
            books[index].progress = [0.42, 0.6, 0.18, 0.3][index]
        }
        if books.count > 4 { books[4].isFavorite = true }
        if UITesting.flag(.libraryGridFixture), !books.isEmpty {
            books[0].title = chinese ? "留意日常的艺术：从平凡生活里发现值得珍藏的细节"
                : "The Art of Noticing: An Illustrated Guide to the Ordinary World"
            // Keep the long fixture title when the app refreshes sample metadata.
            books[0].metadataVersion = BookMetadataLoader.version
            books[0].series = BookSeries(id: UUID(), name: chinese ? "日常之书" : "Everyday Library", position: 1)
            books[0].isFavorite = true
        }
        for index in books.indices.suffix(2) where index >= 4 {
            let when = now.addingTimeInterval(-Double(index) * 3600)
            books[index].lastOpenedAt = when; books[index].lastReadAt = when; books[index].progress = 1
            books[index].finishedAt = when
        }
        return books
    }
    @MainActor static func seedSeries(_ library: LibraryStore, state: String) throws {
        guard let disk = library.disk, !library.books.contains(where: { $0.series != nil }) else { return }
        let group = UUID(uuidString: "5E81E5F1-0000-4000-8000-000000000010")!
        let chinese = Locale.preferredLanguages.first?.hasPrefix("zh") == true
        let name = chinese ? "港湾故事" : "Harbour Tales"
        let numbers = state == "acceptance" ? [1, 3, 4] : state == "single" ? [1] : [1, 2, 3, 4, 5, 6]
        let titles = numbers.map { chinese ? "港湾 第\($0)卷" : "Harbour, Vol. \($0)" }
        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        var ids: [UUID] = []
        for (index, title) in titles.enumerated() {
            let source = disk.root.appendingPathComponent("Series Fixture \(index).html")
            let paragraphs = String(repeating: "<p>A slow afternoon by the harbour. The next volume waits on the shelf.</p>", count: 18)
            let content = """
                <h1>\(title)</h1>\(paragraphs)
                <h2 id="saved">A quiet crossing</h2>\(paragraphs)
                <h2>Near the end</h2>\(paragraphs)
                """
            try Data(content.utf8).write(to: source)
            defer { try? FileManager.default.removeItem(at: source) }
            let prepared = try disk.prepareImport(source, existing: Set(library.books.map(\.fingerprint)))
            library.adoptSynced(library.books + [prepared])
            let id = prepared.id
            ids.append(id)
            library.update(id, { book in
                book.title = title; book.author = chinese ? "叶子编辑部" : "Leaf Editions"
                if numbers[index] == 3 || numbers[index] >= 5 {
                    book.lastOpenedAt = stamp; book.lastReadAt = stamp.addingTimeInterval(numbers[index] == 3 ? 100 : 0)
                    book.progress = numbers[index] == 3 ? 0.42 : numbers[index] == 5 ? 0.97 : 0
                    book.locator = numbers[index] == 3 ? "text#saved" : "section:0"
                }
                if numbers[index] == 2 || state == "finished" { book.finishedAt = stamp }
                if state == "removed" { book.lastOpenedAt = stamp; book.shelfRemovedAt = stamp.addingTimeInterval(200) }
            }, immediately: true)
        }
        library.setSeries(group, name: name, members: ids)
        if state == "missing", let book = ids.first.flatMap(library.book), let file = library.fileURL(book) {
            try FileManager.default.removeItem(at: file)
        }
    }


}
#endif
