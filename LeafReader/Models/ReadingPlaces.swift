import CoreLocation
import Foundation

// Where I read: what the reading-places journal keeps. It records that a stretch of a
// book was read or listened to on a local day. A mapped visit also keeps its rounded
// area and its best location fix.

/// The local calendar day used to order and group visits.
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
    /// The first-level division (state, province) in English, as the bundled data keeps it.
    var region: String?
    /// The country in the language the area was named in.
    var country: String?
    /// ISO 3166-1 alpha-2, so the country can be said in the reader's language. Nil for areas
    /// named before Leaf 1.64, until the journal names them again.
    var countryCode: String?
    /// Outside every town, a settlement of fewer than 500 people or a park the area is in:
    /// "Death Valley National Park". It is not a city, so areas there do not share a pin, visits
    /// there join only by distance, and no share card offers it.
    var spot: String?
    /// Outside those too, the nearest town within 300 km, as a phrase in the language the area
    /// was named in: "Near Alice Springs", 艾丽斯斯普林斯附近. Not a city either.
    var near: String?
    init(neighbourhood: String? = nil, city: String? = nil, region: String? = nil, country: String? = nil, countryCode: String? = nil,
         spot: String? = nil, near: String? = nil) {
        self.neighbourhood = neighbourhood; self.city = city; self.region = region; self.country = country; self.countryCode = countryCode
        self.spot = spot; self.near = near
    }
    /// The narrowest name there is: "Capitol Hill, Seattle", else the town, settlement or park,
    /// else what it is near, else the region. Never just the country, which says too little to
    /// be a place; nil then.
    var name: String? {
        guard let whole = city ?? spot else { return near ?? neighbourhood ?? region }
        guard let neighbourhood else { return whole }
        // Chinese puts the larger place first, with no separator.
        return Self.isChinese(whole) ? whole + neighbourhood : "\(neighbourhood), \(whole)"
    }
    /// The parts of its name, for search.
    var nameParts: [String] { [neighbourhood, city, spot, near].compactMap { $0 } }

    /// Where in the world the place is, after its name: "Washington, United States", or
    /// 美国华盛顿州 in Chinese. The region is left out when the place is named after it
    /// (Kyoto in Kyoto), so the line can be the country alone; nil when nothing is known.
    func wider(in locale: Locale = OfflineMapLanguage.preferred.locale, regions: PlaceRegionNames = .bundled) -> String? {
        let chinese = locale.language.languageCode?.identifier == "zh"
        let countryName = countryCode.flatMap { locale.localizedString(forRegionCode: $0) } ?? country
        var regionName = region.map { regions.name(of: $0, country: countryCode, in: locale) }
        if let named = regionName, let region,
           named == countryName || [city, name].contains(where: { Self.repeats(named, $0) || Self.repeats(region, $0) }) {
            regionName = nil
        }
        guard regionName != nil || countryName != nil else { return nil }
        if chinese {
            // Larger first, run together when both are Chinese: 美国华盛顿州.
            let parts = [countryName, regionName].compactMap { $0 }
            return parts.allSatisfy(Self.isChinese) ? parts.joined() : parts.joined(separator: " ")
        }
        return [regionName, countryName].compactMap { $0 }.joined(separator: ", ")
    }
    /// The name and where it is on one line: "Capitol Hill, Seattle · Washington, United States".
    func line(in locale: Locale = OfflineMapLanguage.preferred.locale) -> String? {
        let parts = [name, wider(in: locale)].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
    /// Every way the region and country can be written, for search in either language.
    var searchTerms: [String] {
        let locales = ["en", "zh-Hans", "zh-Hant"].map(Locale.init(identifier:))
        var terms = [region, country].compactMap { $0 }
        for locale in locales {
            if let region { terms.append(PlaceRegionNames.bundled.name(of: region, country: countryCode, in: locale)) }
            if let code = countryCode, let name = locale.localizedString(forRegionCode: code) { terms.append(name) }
        }
        var seen = Set<String>()
        return terms.filter { seen.insert($0).inserted }
    }

    /// The region carries the town's own name: Kyoto and Kyoto Prefecture, 东京 and 东京都.
    private static func repeats(_ region: String, _ name: String?) -> Bool {
        guard let name, !name.isEmpty else { return false }
        return region.localizedCaseInsensitiveCompare(name) == .orderedSame
            || (isChinese(region) && (region.hasPrefix(name) || name.hasPrefix(region)))
    }
    static func isChinese(_ text: String) -> Bool { text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) } }
}

/// The Chinese names of states and provinces, which the bundled place names keep in English:
/// Wikidata labels of the GeoNames first-level divisions, built by `scripts/make_place_names.py
/// regions` into Places/regions.json, keyed "US|Washington", each [Simplified, Traditional].
final class PlaceRegionNames: @unchecked Sendable {
    static let bundled = PlaceRegionNames(url: Bundle.main.url(forResource: "regions", withExtension: "json", subdirectory: "Places"))
    private let table: [String: [String]]

    init(url: URL?) {
        table = url.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode([String: [String]].self, from: $0) } ?? [:]
    }
    var isEmpty: Bool { table.isEmpty }

    /// The region in `locale`'s language: Chinese from the table, English otherwise or when the
    /// table has no Chinese name.
    func name(of region: String, country code: String?, in locale: Locale) -> String {
        guard locale.language.languageCode?.identifier == "zh", let code, let names = table["\(code)|\(region)"], names.count == 2 else { return region }
        return locale.language.script?.identifier == "Hant" ? names[1] : names[0]
    }
}

/// A coarse area a reader read in: a rounded cell, never the exact fix behind it.
struct ReadingArea: Identifiable, Codable, Equatable {
    /// How finely the area was rounded. A reduced-accuracy fix can only give a city or region.
    enum Precision: String, Codable, CaseIterable {
        /// A cell about 200 m across: "Nearby spot".
        case spot
        /// A cell about 1 km across: "Neighbourhood", the default.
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

    /// Whether the reader gave it a name of their own.
    var hasPersonalName: Bool { personalName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false }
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
    /// Rounded down as the reader and the book's "5% read" count it, so a visit never reads
    /// ahead of the book ("6%" beside "5% read").
    private static func rounded(_ fraction: Double) -> Int {
        ReadingStatus.wholePercent(fraction)
    }
}

/// A location observation from iOS, stored only with a mapped visit in the private journal.
struct PlaceFix: Codable, Equatable, Sendable {
    var latitude: Double
    var longitude: Double
    /// Horizontal accuracy in metres.
    var accuracy: Double
    var timestamp: Date
    /// iOS reports when Precise Location was off for this observation.
    var isReducedAccuracy = false

    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
    var isValid: Bool {
        CLLocationCoordinate2DIsValid(coordinate) && accuracy.isFinite && accuracy >= 0
            && timestamp.timeIntervalSinceReferenceDate.isFinite
    }
    var isExact: Bool { !isReducedAccuracy }

    /// Prefer lower uncertainty, then the earlier fix. Coordinates and accuracy authorization
    /// break exact ties so folding the same observations always keeps the same one.
    static func best(_ first: Self?, _ second: Self?) -> Self? {
        guard let first else { return second }
        guard let second else { return first }
        let firstRank = (first.accuracy, first.timestamp, first.latitude, first.longitude, first.isReducedAccuracy ? 1 : 0)
        let secondRank = (second.accuracy, second.timestamp, second.latitude, second.longitude, second.isReducedAccuracy ? 1 : 0)
        return firstRank <= secondRank ? first : second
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
    /// The best position iOS supplied. Optional for older journals and visits without a place.
    var position: PlaceFix?
    /// The reader's own name for this visit: two cafés in one area, or "Train to Osaka".
    var label: String?
    /// Highlights made during the visit, on this device, in the mapped stretch.
    var highlightIDs: [UUID] = []
    /// The reader reached the end of the book by reading during this visit.
    var finishedHere = false
    /// Recorded while Leaf was not in front: listening with the phone locked or another app
    /// open. No fix could be taken, so the phone may have left the place before it, and the
    /// stretch never counts as the rest of that visit. Absent otherwise, and in visits
    /// recorded before Leaf kept this.
    var inBackground: Bool?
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
