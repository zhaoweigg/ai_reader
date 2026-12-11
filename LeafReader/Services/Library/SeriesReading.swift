import Foundation

/// A projection of existing membership, including books whose files are still in iCloud.
struct LibrarySeries: Identifiable, Equatable {
    let id: UUID
    let name: String
    let volumes: [Book]
    var finishedCount: Int { volumes.filter(\.isFinished).count }
    var next: SeriesReadingAction? { SeriesReadingAction.choose(from: volumes) }
    var allFinished: Bool { !volumes.isEmpty && finishedCount == volumes.count }

    init(id: UUID, volumes: [Book]) {
        self.id = id
        self.volumes = volumes
        // Sync can briefly leave different names on the same UUID. Both browsing screens
        // choose one without writing a new membership or changing a sync timestamp.
        name = volumes.sorted {
            let left = $0.seriesUpdatedAt ?? .distantPast, right = $1.seriesUpdatedAt ?? .distantPast
            if left != right { return left > right }
            let l = $0.series?.position ?? .max, r = $1.series?.position ?? .max
            if l != r { return l < r }
            return $0.fingerprint < $1.fingerprint
        }.first?.series?.name ?? ""
    }
}

struct SeriesReadingAction: Equatable {
    enum Kind: Equatable { case `continue`, readNext }
    let kind: Kind
    let book: Book

    /// `volumes` is already in the reader's saved order. A timestamp tie keeps that order.
    static func choose(from volumes: [Book]) -> Self? {
        var active: Book?
        for book in volumes where book.isOnContinueReading {
            if let active, active.continueReadingOrder >= book.continueReadingOrder { continue }
            active = book
        }
        if let active { return Self(kind: .continue, book: active) }
        let start = volumes.lastIndex(where: \.isFinished).map { $0 + 1 } ?? 0
        let ordered = Array(volumes.dropFirst(start)) + Array(volumes.prefix(start))
        guard let next = ordered.first(where: { book in
            guard !book.isFinished else { return false }
            guard let removed = book.shelfRemovedAt else { return true }
            return (book.lastReadAt ?? .distantPast) > removed
        }) else { return nil }
        return Self(kind: .readNext, book: next)
    }
}

struct SeriesGap: Equatable {
    let beforeBookID: UUID
    let from: Int
    let to: Int

    /// Only title evidence counts. Stored positions can have gaps after ordinary removals.
    static func hints(in volumes: [Book]) -> [Self] {
        guard volumes.count > 1, let first = volumes.first else { return [] }
        let stem = SeriesTitle.stem(first.title)
        guard !stem.isEmpty, volumes.allSatisfy({ SeriesTitle.stem($0.title) == stem }) else { return [] }
        let numbers = volumes.compactMap { SeriesTitle.volume($0.title) }
        guard numbers.count == volumes.count, numbers.allSatisfy({ $0 > 0 }),
              zip(numbers, numbers.dropFirst()).allSatisfy({ $0 < $1 }) else { return [] }
        return (1..<numbers.count).compactMap { index in
            numbers[index] > numbers[index - 1] + 1
                ? Self(beforeBookID: volumes[index].id, from: numbers[index - 1], to: numbers[index]) : nil
        }
    }
}

extension LibraryStore {
    var seriesCount: Int { Set(books.compactMap { $0.series?.id }).count }

    var seriesGroups: [LibrarySeries] {
        var grouped: [UUID: [Book]] = [:]
        for book in books {
            if let id = book.series?.id { grouped[id, default: []].append(book) }
        }
        return grouped.map { id, volumes in
            LibrarySeries(id: id, volumes: volumes.sorted(by: Self.seriesOrder))
        }.sorted {
            let comparison = $0.name.localizedStandardCompare($1.name)
            if comparison != .orderedSame { return comparison == .orderedAscending }
            let title = ($0.volumes.first?.title ?? "").localizedStandardCompare($1.volumes.first?.title ?? "")
            return title != .orderedSame ? title == .orderedAscending : $0.id.uuidString < $1.id.uuidString
        }
    }

    func seriesGroup(_ id: UUID) -> LibrarySeries? {
        let members = volumes(inSeries: id)
        return members.isEmpty ? nil : LibrarySeries(id: id, volumes: members)
    }
}
