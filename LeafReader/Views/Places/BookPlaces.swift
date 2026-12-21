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
        /// Where it is: "Oregon, United States", 美国俄勒冈州. Nil when unknown.
        var wider: String? = nil
        let latitude: Double
        let longitude: Double
        let radius: Double
        /// The journal areas this pin stands for.
        var areaIDs: [String] = []
        /// The title is the reader's own name for the place, not a town or neighbourhood name.
        var isPersonalName = false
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
        /// The chapters in the book's own words and in full: "Chapter 2 – Chapter 3",
        /// "老槐树 – 去看海". Nil for a PDF, and for a book whose outline names nothing.
        var chapterNames: String? = nil
        /// The reader's own name for the visit: "Train to Osaka".
        var label: String? = nil
        /// Where the visit began, for Preview and Read from here.
        let locator: String
        /// With the book in the library, the highlights it still has: one removed on another
        /// device is not counted. Otherwise all the journal recorded, which cannot be shown.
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
    /// The cell's place in the row from 1 ("7"), or a band's first page: its identifier, never
    /// shown for a chapter, which the book names itself.
    let number: String
    /// The book's own name for the chapter ("Prologue", "Chapter 1"), "Page 12", "Pages 41 to 60".
    let title: String
    /// Unit indexes this cell covers.
    let units: ClosedRange<Int>
    let state: State
    let visits: Int
    let placeIDs: [String]
    let isCurrent: Bool
    /// The visits in it at each place, by pin.
    var visitsAtPlace: [String: Int] = [:]
    enum Edge: Equatable { case leading, centre, trailing }
    /// "▲ you are here" is wider than a tile. Centred under the first tile it ran off the
    /// row's leading edge ("ou are here"); at either end of the row it reaches inwards.
    static func hereEdge(of id: Int, in cells: [TimelineCell]) -> Edge {
        id == cells.first?.id ? .leading : id == cells.last?.id ? .trailing : .centre
    }
    /// Pages or chapters: how the caption names the cell.
    var isPage = false
    /// Under a chapter's tile: its name, short ("Ch. 1", "Prologue", "Cover").
    var chapterCaption: String? = nil

    /// Under the tile: the chapter as the book names it ("Ch. 1", "Prologue"), or "p. 12" (a band
    /// by its first page). Never the cell's position: front matter counts as contents entries.
    var caption: String { isPage ? String(localized: "p. \(number)") : chapterCaption ?? String(localized: "Ch. \(number)") }
    /// The visits counted on the tile: with a place selected, those made there, which are the
    /// rows the list shows; otherwise all of them, those with no place included.
    func visitCount(for selection: PlacesSelection) -> Int {
        if case .place(let id) = selection { return visitsAtPlace[id] ?? 0 }
        return visits
    }
    /// On the tile: "3×" when the part was read more than once; one visit needs no count.
    var visitBadge: String? { visitBadge(for: .none) }
    func visitBadge(for selection: PlacesSelection) -> String? {
        let count = visitCount(for: selection)
        return count > 1 ? "\(count)×" : nil
    }
    /// What VoiceOver says: "Chapter 4, 3 visits, mapped, you are here".
    var accessibilityLabel: String { accessibilityLabel(for: .none) }
    func accessibilityLabel(for selection: PlacesSelection) -> String {
        var parts = [title]
        let visits = visitCount(for: selection)
        if visits > 0 { parts.append(BookPlaces.count(visits, "visit")) }
        switch state {
        case .mapped: parts.append(String(localized: "mapped"))
        case .noPlace: parts.append(String(localized: "read or listened, no place recorded"))
        case .noRecord: parts.append(String(localized: "no reading record"))
        }
        if isCurrent { parts.append(String(localized: "you are here")) }
        return parts.joined(separator: ", ")
    }
}

extension BookPlaces {
    /// One cell per page up to this many; beyond, pages share bands.
    static let pagesPerCellLimit = 40
    static let bandCount = 20

    /// The timeline: every unit, recorded or not. A PDF over 40 pages is shown in about 20 bands.
    var timeline: [TimelineCell] {
        let ranges: [(ClosedRange<Int>, String, String)]
        var captions: [String] = []
        switch units {
        case .chapters(let labels):
            let count = max(labels.count, (visits.map(\.unit).max() ?? -1) + 1)
            let names = (0..<count).map { index in
                let label = labels.indices.contains(index) ? labels[index].trimmingCharacters(in: .whitespacesAndNewlines) : ""
                return label.isEmpty ? String(localized: "Chapter \(index + 1)") : label
            }
            captions = names.map(Self.shortChapterName)
            ranges = (0..<count).map { ($0...$0, "\($0 + 1)", names[$0]) }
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
            var isPage = false
            if case .pages = units { isPage = true }
            var atPlace: [String: Int] = [:]
            for visit in inside { if let id = visit.placeID { atPlace[id, default: 0] += 1 } }
            return TimelineCell(id: index, number: number, title: title, units: span, state: state, visits: inside.count,
                                placeIDs: placeIDs, isCurrent: current.map(span.contains) ?? false, visitsAtPlace: atPlace, isPage: isPage,
                                chapterCaption: captions.indices.contains(index) ? captions[index] : nil)
        }
    }

    /// Visits in reading order of when they happened.
    var orderedVisits: [Visit] { visits.sorted { ($0.day, $0.order) < ($1.day, $1.order) } }

    func visits(in cell: TimelineCell) -> [Visit] {
        orderedVisits.filter { cell.units.overlaps($0.unit...($0.lastUnit ?? $0.unit)) }
    }
    func visits(at placeID: String) -> [Visit] { orderedVisits.filter { $0.placeID == placeID } }

    /// A chapter's name as short as a tile caption allows, still in the book's words: a numbered
    /// chapter by its own number ("Chapter 7", "CHAPTER SEVEN: The Kid", "7. The Kid" → "Ch. 7",
    /// "Ch. Seven"), anything else as written ("Prologue", "Part One", 第七章).
    static func shortChapterName(_ label: String) -> String {
        let name = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let separators = CharacterSet.whitespaces.union(CharacterSet(charactersIn: ":.,;–—"))
        func firstWord(_ text: Substring) -> String? {
            let word = text.drop { separators.contains($0.unicodeScalars.first!) }.prefix { !separators.contains($0.unicodeScalars.first!) }
            return word.isEmpty ? nil : String(word)
        }
        func styled(_ word: String) -> String {
            // "SEVEN" reads as "Seven"; Roman numerals stay as they are ("IV").
            let roman = word.allSatisfy { "IVXLCDMivxlcdm".contains($0) }
            return !roman && word.count > 1 && word == word.uppercased() ? word.capitalized : word
        }
        if let prefix = name.range(of: #"^(chapter\s+|chapter(?=\d)|chap\.\s*|ch\.\s*)"#, options: [.regularExpression, .caseInsensitive]),
           let word = firstWord(name[prefix.upperBound...]) {
            return String(localized: "Ch. \(styled(word))")
        }
        if let digits = name.range(of: #"^\d+(?=$|[\s:.,;–—-])"#, options: .regularExpression) { return String(localized: "Ch. \(String(name[digits]))") }
        return name
    }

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
            let read = cells.filter { $0.placeIDs.contains(id) }
            return "\(place(id)?.title ?? ""): " + ListFormatter.localizedString(byJoining: read.map {
                $0.isPage ? String(localized: "page \($0.number)") : $0.title
            })
        }
    }
}
