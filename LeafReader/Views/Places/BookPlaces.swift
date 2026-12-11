import Foundation

/// Everything Where I read shows for one book on this device: its visible places, its
/// visits and the units of its timeline (chapters, or pages for a PDF). Built from the
/// reading-place journal by `BookPlaces.load`; the view and its tests use only this.
struct BookPlaces: Equatable {
    /// A pin: one area, or the areas of one city together ("Kyoto": the café and the hotel).
    struct Place: Identifiable, Equatable {
        let id: String
        /// The reader's own name for a single area, else the city or area label: "Home", "Kyoto".
        let title: String
        /// The label under a personal name: "Portland" under "Home". Nil when the title is the label.
        let areaLabel: String?
        let latitude: Double
        let longitude: Double
        let radius: Double
        /// The journal areas this pin stands for.
        var areaIDs: [String] = []
    }
    enum Mode: String, Equatable { case read, listened }
    struct Visit: Identifiable, Equatable {
        let id: String
        /// The local calendar day; visits carry no time of day.
        let day: Date
        let order: Int
        let mode: Mode
        /// The pin it belongs to; nil: read or listened with no place recorded.
        let placeID: String?
        /// Its own area's name ("Café by the river") and precision ("Nearby spot").
        var areaTitle: String? = nil
        var areaPrecision: String? = nil
        /// The timeline unit: a top-level chapter index, or for a PDF the first page index.
        let unit: Int
        /// The last unit the visit reached, when it ran on into the next chapter or page.
        var lastUnit: Int? = nil
        /// The chapter as the book names it ("Chapter 4"), or the pages, for the detail header.
        let chapterLabel: String
        /// "Ch. 4, 31–35%" or "pp. 48–51".
        let range: String
        /// The range alone, for the detail: "31–35%" or "pp. 48–51".
        var shortRange = ""
        /// The reader's own name for the visit: "Train to Osaka".
        var label: String? = nil
        /// Where the visit began, for Preview and Read from here.
        let locator: String
        var highlightIDs: [UUID] = []
        var finishedHere = false
    }
    enum Units: Equatable {
        /// Top-level chapters in reading order.
        case chapters([String])
        case pages(Int)
    }

    /// The book as the journal recorded it, readable even when the file is not here.
    var title = ""
    var author = ""
    var places: [Place]
    var visits: [Visit]
    var units: Units
    /// The unit holding the book's saved place, if known.
    var current: Int?

    var isEmpty: Bool { visits.isEmpty }
    func place(_ id: String?) -> Place? { id.flatMap { id in places.first { $0.id == id } } }
}

/// One cell of the timeline: a chapter, a page or a band of PDF pages.
struct TimelineCell: Identifiable, Equatable {
    enum State: Equatable { case mapped, noPlace, noRecord }
    let id: Int
    /// "4", or a band's first page.
    let number: String
    /// "Chapter 4", "Page 12", "Pages 41 to 60".
    let title: String
    /// Unit indexes this cell covers.
    let units: ClosedRange<Int>
    let state: State
    let visits: Int
    let placeIDs: [String]
    let isCurrent: Bool
}

extension BookPlaces {
    /// One cell per page up to this many; beyond, pages share bands.
    static let pagesPerCellLimit = 40
    static let bandCount = 20

    /// The timeline: every unit, recorded or not. A PDF over 40 pages is shown in about 20 bands.
    var timeline: [TimelineCell] {
        let ranges: [(ClosedRange<Int>, String, String)]
        switch units {
        case .chapters(let labels):
            let count = max(labels.count, (visits.map(\.unit).max() ?? -1) + 1)
            ranges = (0..<count).map { ($0...$0, "\($0 + 1)", String(localized: "Chapter \($0 + 1)")) }
        case .pages(let count):
            if count <= Self.pagesPerCellLimit {
                ranges = (0..<max(count, 1)).map { ($0...$0, "\($0 + 1)", String(localized: "Page \($0 + 1)")) }
            } else {
                let size = Int((Double(count) / Double(Self.bandCount)).rounded(.up))
                ranges = stride(from: 0, to: count, by: size).map { start in
                    let end = min(count - 1, start + size - 1)
                    return (start...end, "\(start + 1)", String(localized: "Pages \(start + 1) to \(end + 1)"))
                }
            }
        }
        return ranges.enumerated().map { index, item in
            let (span, number, title) = item
            let inside = visits.filter { visit in span.overlaps(visit.unit...(visit.lastUnit ?? visit.unit)) }
            var placeIDs: [String] = []
            for visit in inside { if let id = visit.placeID, place(id) != nil, !placeIDs.contains(id) { placeIDs.append(id) } }
            let state: TimelineCell.State = !placeIDs.isEmpty ? .mapped : inside.isEmpty ? .noRecord : .noPlace
            return TimelineCell(id: index, number: number, title: title, units: span, state: state, visits: inside.count,
                                placeIDs: placeIDs, isCurrent: current.map(span.contains) ?? false)
        }
    }

    /// Visits in reading order of when they happened.
    var orderedVisits: [Visit] { visits.sorted { ($0.day, $0.order) < ($1.day, $1.order) } }

    func visits(in cell: TimelineCell) -> [Visit] {
        orderedVisits.filter { cell.units.overlaps($0.unit...($0.lastUnit ?? $0.unit)) }
    }
    func visits(at placeID: String) -> [Visit] { orderedVisits.filter { $0.placeID == placeID } }

    /// "3 places · 7 visits".
    var countsLabel: String {
        let places = Set(visits.compactMap(\.placeID)).filter { place($0) != nil }.count
        return "\(Self.count(places, "place")) · \(Self.count(visits.count, "visit"))"
    }
    /// "1 place", "3 places".
    static func count(_ n: Int, _ noun: String) -> String { n == 1 ? "1 \(noun)" : "\(n) \(noun)s" }
}

/// What is selected on Where I read: nothing, a timeline cell, or a place.
enum PlacesSelection: Equatable, Hashable {
    case none
    case cell(Int)
    case place(String)
}

extension BookPlaces {
    /// The visit list for a selection.
    func visits(for selection: PlacesSelection, cells: [TimelineCell]) -> [Visit] {
        switch selection {
        case .none: return orderedVisits
        case .cell(let index): return cells.first { $0.id == index }.map(visits(in:)) ?? []
        case .place(let id): return visits(at: id)
        }
    }
    /// Places that light up: those read in the selected cell, or the selected place.
    func emphasizedPlaces(for selection: PlacesSelection, cells: [TimelineCell]) -> Set<String> {
        switch selection {
        case .none: return []
        case .cell(let index): return Set(cells.first { $0.id == index }?.placeIDs ?? [])
        case .place(let id): return [id]
        }
    }
    /// Cells that light up for a selected place: every part read there, return visits included.
    func ringedCells(for selection: PlacesSelection, cells: [TimelineCell]) -> Set<Int> {
        guard case .place(let id) = selection else { return [] }
        return Set(cells.filter { $0.placeIDs.contains(id) }.map(\.id))
    }
    /// What VoiceOver announces when the selection changes.
    func announcement(for selection: PlacesSelection, cells: [TimelineCell]) -> String {
        switch selection {
        case .none: return String(localized: "Showing all places and chapters")
        case .cell(let index):
            guard let cell = cells.first(where: { $0.id == index }) else { return "" }
            return "\(cell.title): \(Self.count(cell.placeIDs.count, "place")), \(Self.count(cell.visits, "visit"))"
        case .place(let id):
            let titles = cells.filter { $0.placeIDs.contains(id) }.map(\.number)
            return "\(place(id)?.title ?? ""): " + ListFormatter.localizedString(byJoining: titles.map {
                if case .pages = units { return String(localized: "page \($0)") }
                return String(localized: "chapter \($0)")
            })
        }
    }
}
