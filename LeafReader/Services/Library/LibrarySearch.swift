import Foundation

enum LibraryFilter: String, CaseIterable {
    case all = "All books", reading = "Reading", favorites = "Favorites", finished = "Finished"

    func includes(_ book: Book) -> Bool {
        switch self {
        case .all: true
        case .reading: book.lastOpenedAt != nil && !book.isFinished
        case .favorites: book.isFavorite
        case .finished: book.isFinished
        }
    }
}

struct LibrarySearch: Equatable {
    let query: String
    let filter: LibraryFilter
    let format: BookFormat?
    let libraryIDs: Set<UUID>
    let hasLocalMatch: Bool

    var canPreviewCatalog: Bool { !query.isEmpty && !hasLocalMatch }

    static func matches(_ query: String, books: [Book], series: [LibrarySeries]) -> [Book] {
        guard !query.isEmpty else { return books }
        let matchingSeries = Set(series.lazy.filter { $0.name.localizedCaseInsensitiveContains(query) }.map(\.id))
        return books.filter { book in
            "\(book.title) \(book.author) \(book.format.label)".localizedCaseInsensitiveContains(query)
                || book.series.map { matchingSeries.contains($0.id) } == true
        }
    }

    @MainActor
    func preview(using catalog: ZLibraryStore, current: @MainActor () -> LibrarySearch) async -> [ZLibraryBook]? {
        guard canPreviewCatalog else { return nil }
        try? await Task.sleep(for: .milliseconds(600))
        func isCurrent() -> Bool { !Task.isCancelled && current() == self }
        guard isCurrent() else { return nil }
        let matches = await catalog.searchPreview(query, shouldSend: isCurrent)
        return isCurrent() ? matches : nil
    }
}
