#if DEBUG
import Foundation

@MainActor enum UITestComparisonFixture {
    static func seed(_ library: LibraryStore) {
        guard let root = library.disk?.root else { return }
        let examples = [
            ("The Art of Noticing", "A Habit of Attention", "We can practice attention by returning to a familiar place."),
            ("A Short History of Stars", "To Look Again", "Patient attention brings the motion of a star into view.")
        ]
        for (title, chapter, text) in examples {
            guard let book = library.books.first(where: { $0.title == title }) else { continue }
            let locator = "leaf-ui-comparison"
            let directory = root.appendingPathComponent("ChatIndex/\(book.fingerprint)/v1", isDirectory: true)
            let index = BookTextIndex(savedIn: directory)
            index.savePosition(locator: locator, progress: 1, boundary: BookTextBoundary(section: 0, offset: text.utf16.count))
            if let data = try? JSONEncoder().encode(BookTextSection(label: chapter, text: text + " UNREAD fixture sentence.")) {
                try? data.write(to: directory.appendingPathComponent("0.json"), options: .atomic)
            }
            library.update(book.id, { $0.locator = locator; $0.progress = 1 }, immediately: true)
        }
    }
}
#endif
