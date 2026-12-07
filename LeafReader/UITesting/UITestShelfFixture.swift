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
}
#endif
