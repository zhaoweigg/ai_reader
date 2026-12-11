import Foundation

// Where I read: what the reading-places journal keeps. It records that a stretch of a
// book was read or listened to on a local day, and in which coarse area if one was
// observed. It never holds an exact fix, a clock time, a route or any of the book's text.

/// A local calendar day. A visit keeps its day and its order in the journal, not a time.
struct LocalDay: Codable, Hashable, Comparable {
    var year: Int
    var month: Int
    var day: Int
    init(year: Int, month: Int, day: Int) { self.year = year; self.month = month; self.day = day }
    init(_ date: Date, calendar: Calendar = .current) {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        self.init(year: parts.year ?? 0, month: parts.month ?? 1, day: parts.day ?? 1)
    }
    static func < (lhs: LocalDay, rhs: LocalDay) -> Bool { (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day) }
    /// Noon of the day, for a date formatter; the hour means nothing.
    func date(in calendar: Calendar = .current) -> Date? {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))
    }
}

/// What an offline lookup can call an area. A missing part was too uncertain to name.
struct AreaLabel: Codable, Hashable {
    /// A part of the town, such as "Capitol Hill", when the area is small enough to sit in one.
    var neighbourhood: String?
    var city: String?
    var region: String?
    var country: String?
    init(neighbourhood: String? = nil, city: String? = nil, region: String? = nil, country: String? = nil) {
        self.neighbourhood = neighbourhood; self.city = city; self.region = region; self.country = country
    }
    /// The narrowest name there is: "Capitol Hill, Seattle", else the town, else the region.
    /// Never just the country, which says too little to be a place; nil then.
    var name: String? {
        guard let city else { return neighbourhood ?? region }
        guard let neighbourhood else { return city }
        // Chinese puts the larger place first, with no separator.
        return city.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) } ? city + neighbourhood : "\(neighbourhood), \(city)"
    }
}

/// A coarse area a reader read in: a rounded cell, never the exact fix behind it.
struct ReadingArea: Identifiable, Codable, Equatable {
    /// How finely the area was rounded. A reduced-accuracy fix can only give a city or region.
    enum Precision: String, Codable, CaseIterable {
        /// About 150 m: "Nearby spot".
        case spot
        /// About 1 km: "Neighbourhood", the default.
        case neighbourhood
        case city
        case region
    }
    /// Stable on this device for the rounded cell, so a return visit lands on the same area.
    var id: String
    /// The centre of the cell.
    var latitude: Double
    var longitude: Double
    /// In metres; at least the uncertainty of the fixes that were assigned here.
    var radius: Double
    var precision: Precision
    var label: AreaLabel?
    /// What the reader calls it: "Home", "Café by the river".
    var personalName: String?
    /// Hidden areas, and the visits made there, are left out of every query.
    var isHidden = false

    /// The reader's own name for it, else the offline label's.
    var title: String? {
        if let name = personalName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty { return name }
        return label?.name
    }
    /// Areas with the same key are in one named city. Nil when the label names no city,
    /// which is when the fix was too uncertain to group the area under one.
    var cityKey: String? {
        guard let label, let city = label.city else { return nil }
        return [city, label.region ?? "", label.country ?? ""].joined(separator: "|")
    }
}

/// One entry of a book's outline as the journal recorded it, so a timeline can be drawn
/// without opening the file.
struct PlaceChapter: Identifiable, Codable, Equatable {
    /// The same id the reader uses for its contents (`Chapter.id`); a PDF outline entry
    /// uses the locator of its page.
    var id: String
    var label: String
    var depth = 0
    /// Where the entry starts, as a fraction of the book.
    var start: Double
    /// PDF: the physical page it starts on, from 1.
    var page: Int?
}

/// A book as the journal knows it. The title and outline stay readable when the file is
/// not on this device.
struct PlaceEdition: Identifiable, Codable, Equatable {
    var id: String { fingerprint }
    /// The book file's fingerprint: places belong to one edition.
    var fingerprint: String
    var title: String
    var author: String
    var format: BookFormat
    var chapters: [PlaceChapter] = []
    /// PDF: how many physical pages the file has.
    var pageCount: Int?
}

/// The stretch of a book one visit covered, between two places the reader actually reached.
struct VisitRange: Codable, Equatable {
    /// Locators in the edition: EPUB CFIs, or `PDFLocator` pages.
    var start: String
    var end: String
    /// The same two places as fractions of the book.
    var startFraction: Double
    var endFraction: Double
    /// The outline entries (`PlaceChapter.id`) the stretch starts and ends in.
    var chapterID: String
    var endChapterID: String
    /// The label of the chapter it starts in; empty for a book without an outline.
    var chapter: String
    /// PDF: the physical pages, from 1.
    var pages: ClosedRange<Int>?
    /// The edition only gives approximate progress, so the percentages are rough.
    var isApproximate = false

    /// Rounded percentages of the book: "31–35%", or "31%" for one page.
    var percent: String {
        let from = Self.rounded(min(startFraction, endFraction)), to = Self.rounded(max(startFraction, endFraction))
        return from == to ? "\(from)%" : "\(from)–\(to)%"
    }
    /// "Chapter 4, 31–35%" for a reflowable book, "pp. 48–51" for a PDF.
    var display: String {
        if let pages { return pages.lowerBound == pages.upperBound ? "p. \(pages.lowerBound)" : "pp. \(pages.lowerBound)–\(pages.upperBound)" }
        let percent = isApproximate ? "about \(percent)" : percent
        let name = chapter.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? percent : "\(name), \(percent)"
    }
    private static func rounded(_ fraction: Double) -> Int {
        Int(((fraction.isFinite ? min(1, max(0, fraction)) : 0) * 100).rounded())
    }
}

/// One stretch of one book, read or listened to on one local day. A jump, a pause or
/// another place ends it; reading the same pages again is another visit.
struct PlaceVisit: Identifiable, Codable, Equatable {
    enum Mode: String, Codable { case read, listened }
    var id = UUID()
    /// The fingerprint of the book file.
    var edition: String
    var day: LocalDay
    /// The visit's place in the journal's sequence, which orders visits within a day.
    /// `ReadingPlaceJournal.record` gives a new visit the next one.
    var order = 0
    var mode: Mode
    var range: VisitRange
    /// The area it happened in; nil is "No place recorded".
    var areaID: String?
    /// The reader's own name for this visit: two cafés in one area, or "Train to Osaka".
    var label: String?
    /// Highlights made during the visit, on this device, in the mapped stretch.
    var highlightIDs: [UUID] = []
    /// The reader reached the end of the book by reading during this visit.
    var finishedHere = false
}

// MARK: What the queries return

/// An area with what was read there, counted by book.
struct AreaSummary: Identifiable, Equatable {
    var id: String { area.id }
    let area: ReadingArea
    /// The fingerprints of the distinct books read here, the latest visit first. A city's
    /// count is the union of its areas' lists, not the sum of their counts.
    let editions: [String]
    let visitCount: Int
    let firstDay: LocalDay
    let lastDay: LocalDay
    /// Three visits to one book are one book.
    var bookCount: Int { editions.count }
}

/// One book at an area or a group of areas, with its visits there in order.
struct AreaBook: Identifiable, Equatable {
    var id: String { edition.fingerprint }
    let edition: PlaceEdition
    let visits: [PlaceVisit]
    var modes: Set<PlaceVisit.Mode> { Set(visits.map(\.mode)) }
    /// The local days of the visits, each once, in order.
    var days: [LocalDay] { Array(Set(visits.map(\.day))).sorted() }
    var highlightCount: Int { Set(visits.flatMap(\.highlightIDs)).count }
}

/// What the journal can say about one chapter of a book.
struct ChapterTimeline: Identifiable, Equatable {
    enum State: String {
        /// A visit there has a place.
        case mapped
        /// Read or listened to, with no place recorded.
        case witnessed
        /// No reading record: old reading, skipped or unread pages.
        case noRecord
    }
    /// A part of the chapter that the same visits cover.
    struct Stretch: Identifiable, Equatable {
        var id: String { "\(start)-\(end)" }
        /// As fractions of the book, inside the chapter.
        let start: Double
        let end: Double
        /// `.mapped` or `.witnessed`.
        let state: State
        /// The visits covering it, in order; more than one is a reread.
        let visitIDs: [UUID]
        /// The areas of those visits, each once.
        let areaIDs: [String]
    }
    var id: String { chapter.id }
    let chapter: PlaceChapter
    /// Where the chapter ends, as a fraction of the book.
    let end: Double
    /// The strongest state of any part of the chapter.
    let state: State
    /// The recorded parts, in reading order. What lies between them has no record.
    let stretches: [Stretch]
    /// The areas the chapter was read in, each once, in order of first visit.
    let areaIDs: [String]
}
