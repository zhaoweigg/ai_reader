import Foundation

/// Only series state is captured: reading, notes and downloads cannot invalidate or be
/// overwritten by a grouping operation.
struct SeriesMergePreview: Equatable {
    struct Member: Equatable {
        let id: UUID
        let fingerprint: String
        let title: String
        let membership: BookSeries
        let updatedAt: Date?
    }
    let sourceID: UUID
    let destinationID: UUID
    let name: String
    let source: [Member]
    let destination: [Member]

    var members: [UUID] { Self.appendingUnique(destination.map(\.id), source.map(\.id)) }

    static func appendingUnique(_ destination: [UUID], _ source: [UUID]) -> [UUID] {
        var seen = Set<UUID>()
        return (destination + source).filter { seen.insert($0).inserted }
    }
}

enum SeriesMergeResult: Equatable {
    case merged
    /// Nil means one of the two groups disappeared. No writes have occurred.
    case refreshed(SeriesMergePreview?)
}

struct SeriesEditReview: Equatable {
    struct Move: Equatable {
        let bookID: UUID
        let title: String
        let oldGroupID: UUID
        let oldGroupName: String
        let oldGroupFirstTitle: String?
        let endsOldGroup: Bool
    }
    let moves: [Move]
    let endsSeries: Bool
    var requiresConfirmation: Bool { endsSeries || !moves.isEmpty }
}

struct SeriesSuggestion: Identifiable {
    let id: String
    let name: String
    let members: [UUID]
}

extension LibraryStore {
    /// Sync can temporarily leave several names on the same UUID. Both browsing and
    /// editing resolve it identically, without writing until the next explicit save.
    func seriesName(for id: UUID) -> String {
        books.filter { $0.series?.id == id }.sorted { lhs, rhs in
            let left = lhs.seriesUpdatedAt ?? .distantPast, right = rhs.seriesUpdatedAt ?? .distantPast
            if left != right { return left > right }
            let lp = lhs.series?.position ?? .max, rp = rhs.series?.position ?? .max
            if lp != rp { return lp < rp }
            if lhs.fingerprint != rhs.fingerprint { return lhs.fingerprint < rhs.fingerprint }
            return lhs.id.uuidString < rhs.id.uuidString
        }.first?.series?.name ?? "Series"
    }

    var seriesGroupIDs: [UUID] {
        Set(books.compactMap { $0.series?.id }).sorted { lhs, rhs in
            let order = seriesName(for: lhs).localizedStandardCompare(seriesName(for: rhs))
            if order != .orderedSame { return order == .orderedAscending }
            let left = volumes(inSeries: lhs).first?.title ?? "", right = volumes(inSeries: rhs).first?.title ?? ""
            let titles = left.localizedStandardCompare(right)
            return titles == .orderedSame ? lhs.uuidString < rhs.uuidString : titles == .orderedAscending
        }
    }

    func matchingSeries(to id: UUID) -> [UUID] {
        seriesGroupIDs.filter { $0 != id && seriesName(for: $0).localizedCaseInsensitiveCompare(seriesName(for: id)) == .orderedSame }
    }

    func seriesChoiceLabel(_ id: UUID) -> String {
        let name = seriesName(for: id)
        guard !matchingSeries(to: id).isEmpty, let first = volumes(inSeries: id).first else { return name }
        return "\(name) · \(first.title)"
    }

    func mergePreview(source: UUID, into destination: UUID) -> SeriesMergePreview? {
        guard source != destination else { return nil }
        func snapshot(_ id: UUID) -> [SeriesMergePreview.Member] {
            volumes(inSeries: id).compactMap { book in
                book.series.map { .init(id: book.id, fingerprint: book.fingerprint, title: book.title,
                                        membership: $0, updatedAt: book.seriesUpdatedAt) }
            }
        }
        let from = snapshot(source), into = snapshot(destination)
        guard !from.isEmpty, !into.isEmpty else { return nil }
        return .init(sourceID: source, destinationID: destination, name: seriesName(for: destination), source: from, destination: into)
    }

    /// A stale preview is replaced, never silently accepted; the reader confirms again.
    func mergeSeries(_ preview: SeriesMergePreview) -> SeriesMergeResult {
        let fresh = mergePreview(source: preview.sourceID, into: preview.destinationID)
        guard fresh == preview else { return .refreshed(fresh) }
        setSeries(preview.destinationID, name: preview.name, members: preview.members)
        return .merged
    }

    func seriesEditReview(_ id: UUID, members: [UUID]) -> SeriesEditReview {
        let selected = Set(members)
        let moves = members.compactMap { bookID -> SeriesEditReview.Move? in
            guard let book = book(bookID), let old = book.series, old.id != id else { return nil }
            let volumes = volumes(inSeries: old.id)
            return .init(bookID: bookID, title: book.title, oldGroupID: old.id, oldGroupName: seriesName(for: old.id),
                         oldGroupFirstTitle: matchingSeries(to: old.id).isEmpty ? nil : volumes.first?.title,
                         endsOldGroup: volumes.allSatisfy { selected.contains($0.id) })
        }
        return .init(moves: moves, endsSeries: members.isEmpty && !volumes(inSeries: id).isEmpty)
    }

    /// Suggestions never include grouped titles, unnumbered titles or ambiguous duplicate
    /// numbers. The editor still requires an explicit save.
    var ungroupedSeriesSuggestions: [SeriesSuggestion] {
        let candidates = books.filter { $0.series == nil && (SeriesTitle.volume($0.title) ?? 0) > 0 }
        return Dictionary(grouping: candidates, by: { SeriesTitle.stem($0.title) }).compactMap { stem, books in
            let numbers = books.compactMap { SeriesTitle.volume($0.title) }
            guard !stem.isEmpty, books.count > 1, Set(numbers).count == books.count else { return nil }
            let ordered = books.sorted { SeriesTitle.order($0.title, $1.title) }
            return SeriesSuggestion(id: stem, name: SeriesTitle.displayStem(ordered[0].title), members: ordered.map(\.id))
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
