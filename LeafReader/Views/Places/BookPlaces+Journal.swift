import Foundation
import PDFKit

extension BookPlaces {
    /// This device's places for one edition, from the reading-place journal: its visible
    /// areas and visits (hidden areas and their visits are already left out by the journal),
    /// with the timeline in top-level chapters, or pages for a PDF. Nil when the journal has
    /// no visit for it, so the book's page and shelf offer no entry.
    @MainActor static func load(edition fingerprint: String, journal: ReadingPlaceJournal, library: LibraryStore) -> BookPlaces? {
        let visits = journal.visits(for: fingerprint)
        guard !visits.isEmpty else { return nil }
        let book = library.books.first { $0.fingerprint == fingerprint }
        let edition = journal.edition(fingerprint)
        let format = edition?.format ?? book?.format ?? .epub
        let title = edition?.title ?? book?.title ?? ""
        let author = edition?.author ?? book?.author ?? ""

        // Pins: each visible area once, in order of the first visit there; areas in one named
        // city share a pin, so a return visit across town still lights up the same place.
        var places: [Place] = []
        var pinOfArea: [String: String] = [:]
        let areas: [ReadingArea] = visits.compactMap { $0.areaID.flatMap(journal.area) }
            .reduce(into: []) { list, area in if !list.contains(where: { $0.id == area.id }) { list.append(area) } }
        for area in areas where pinOfArea[area.id] == nil {
            let group = area.cityKey.map { key in areas.filter { $0.cityKey == key } } ?? [area]
            let id = group.count > 1 ? "city:" + (area.cityKey ?? area.id) : area.id
            for member in group { pinOfArea[member.id] = id }
            let latitude = group.map(\.latitude).reduce(0, +) / Double(group.count)
            let longitude = group.map(\.longitude).reduce(0, +) / Double(group.count)
            let spread = group.map { max(abs($0.latitude - latitude), abs($0.longitude - longitude)) * 111_000 + $0.radius }.max() ?? area.radius
            let label = area.label?.name
            let title = group.count > 1 ? (area.label?.city ?? label ?? "") : (area.title ?? label ?? String(localized: "Unnamed place"))
            places.append(Place(id: id, title: title, areaLabel: title == label ? nil : label, wider: area.label?.wider(),
                                latitude: latitude, longitude: longitude, radius: spread, areaIDs: group.map(\.id),
                                isPersonalName: group.count == 1 && area.hasPersonalName))
        }
        func area(_ visit: PlaceVisit) -> ReadingArea? { visit.areaID.flatMap(journal.area) }

        if format == .pdf {
            let count = edition?.pageCount
                ?? book.flatMap { library.fileURL($0) }.flatMap { PDFDocument(url: $0)?.pageCount }
                ?? (visits.compactMap { $0.range.pages?.upperBound }.max() ?? 1)
            let mapped = visits.map { visit -> Visit in
                let pages = visit.range.pages ?? {
                    let first = (PDFLocator.pageIndex(visit.range.start) ?? 0) + 1
                    return first...max(first, (PDFLocator.pageIndex(visit.range.end) ?? 0) + 1)
                }()
                return Visit(id: visit.id.uuidString, day: date(visit.day), order: visit.order, mode: mode(visit.mode),
                             placeID: area(visit).flatMap { pinOfArea[$0.id] }, areaTitle: area(visit)?.title,
                             areaPrecision: area(visit).map { precisionWord($0.precision) }, unit: pages.lowerBound - 1, lastUnit: pages.upperBound - 1,
                             chapterLabel: visit.range.display, range: visit.range.display, shortRange: visit.range.display,
                             label: visit.label, locator: visit.range.start, highlightIDs: book?.highlightsHere([visit]) ?? visit.highlightIDs, finishedHere: visit.finishedHere)
            }
            let current = book.flatMap { PDFLocator.pageIndex($0.locator) }
            return BookPlaces(title: title, author: author, places: places, visits: mapped, units: .pages(count), current: current)
        }

        // Reflowable: the top-level chapters of the outline the journal recorded.
        let outline = (edition?.chapters ?? []).sorted { $0.start < $1.start }
        let top = outline.filter { $0.depth == 0 }
        /// The top-level chapter holding an outline entry, or the place at `fraction`.
        func unit(_ chapterID: String, _ fraction: Double) -> Int {
            guard !top.isEmpty else { return 0 }
            let start = outline.first { $0.id == chapterID }?.start ?? fraction
            return top.lastIndex { $0.start <= start + 0.000_001 } ?? 0
        }
        let mapped = visits.map { visit -> Visit in
            let range = visit.range
            let first = unit(range.chapterID, min(range.startFraction, range.endFraction))
            let last = max(first, unit(range.endChapterID, max(range.startFraction, range.endFraction)))
            let percent = range.isApproximate ? String(localized: "about \(range.percent)") : range.percent
            // The chapter as the reader named it on the page, in the book's own words ("Prologue",
            // "Chapter 1"), never its position among the contents, where front matter counts.
            func name(_ id: String, _ fallback: String) -> String {
                let named = (outline.first { $0.id == id }?.label ?? fallback).trimmingCharacters(in: .whitespacesAndNewlines)
                return named.isEmpty ? fallback.trimmingCharacters(in: .whitespacesAndNewlines) : named
            }
            let from = top.isEmpty ? range.chapter.trimmingCharacters(in: .whitespacesAndNewlines)
                : name(range.chapterID, range.chapter.isEmpty ? top[first].label : range.chapter)
            let to = top.isEmpty ? from : name(range.endChapterID, first == last ? from : top[last].label)
            let names = [from, to].reduce(into: [String]()) { if !$1.isEmpty, !$0.contains($1) { $0.append($1) } }
            let chapters = names.isEmpty ? nil : names.joined(separator: " – ")
            let label = from.isEmpty ? (top.isEmpty ? "" : top[first].label) : from
            return Visit(id: visit.id.uuidString, day: date(visit.day), order: visit.order, mode: mode(visit.mode),
                         placeID: area(visit).flatMap { pinOfArea[$0.id] }, areaTitle: area(visit)?.title,
                         areaPrecision: area(visit).map { precisionWord($0.precision) }, unit: first, lastUnit: last,
                         chapterLabel: label, range: chapters.map { "\($0), \(percent)" } ?? percent, shortRange: percent, chapterNames: chapters,
                         label: visit.label, locator: range.start, highlightIDs: book?.highlightsHere([visit]) ?? visit.highlightIDs, finishedHere: visit.finishedHere)
        }
        let labels = top.isEmpty ? [String(localized: "Whole book")] : top.map(\.label)
        let current = book.map { book in top.lastIndex { $0.start <= book.progress + 0.000_001 } ?? 0 }
        return BookPlaces(title: title, author: author, places: places, visits: mapped, units: .chapters(labels), current: current)
    }

    private static func date(_ day: LocalDay) -> Date { day.date() ?? Date(timeIntervalSince1970: 0) }
    private static func mode(_ mode: PlaceVisit.Mode) -> Mode { mode == .read ? .read : .listened }
    static func precisionWord(_ precision: ReadingArea.Precision) -> String {
        switch precision {
        case .spot: return String(localized: "Nearby spot")
        case .neighbourhood: return String(localized: "Neighbourhood")
        case .city: return String(localized: "City")
        case .region: return String(localized: "Region")
        }
    }
}

extension Book {
    /// The highlights made during these visits that the book still has, each once. A removal
    /// that arrives by sync leaves the journal's own list alone.
    func highlightsHere(_ visits: [PlaceVisit]) -> [UUID] {
        let kept = Set(annotations.map(\.id))
        var seen = Set<UUID>()
        return visits.flatMap(\.highlightIDs).filter { kept.contains($0) && seen.insert($0).inserted }
    }
}

extension ReadingPlaceJournal {
    /// Whether Where I read has anything to show for a book on this device.
    func hasPlaces(_ book: Book) -> Bool { !visits(for: book.fingerprint).isEmpty }
}
