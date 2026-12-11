import CoreLocation
import Foundation

/// The same filtered memories feed the Library's pins, Places list and place sheet.
struct ReadingPlacesIndex {
    struct Place: Identifiable {
        let id: String
        let title: String
        let areas: [ReadingArea]
        let books: [AreaBook]
        var children: [Place] = []

        var visits: [PlaceVisit] { books.flatMap(\.visits) }
    }

    private struct Name {
        let title: String
        let cityKey: String?
        let cityTitle: String?
        let aliases: [String]

        init(_ area: ReadingArea, locale: Locale) {
            let label = area.label
            let coordinate = CLLocationCoordinate2D(latitude: area.latitude, longitude: area.longitude)
            let locales = [Locale(identifier: "en"), Locale(identifier: "zh-Hans"), Locale(identifier: "zh-Hant")]
            let atlas = locales.map { OfflinePlaceNamer.label(for: coordinate, uncertainty: area.radius, locale: $0) }
            let recordedNames = [label?.city, label?.region, label?.country].compactMap { $0 }
            let name = area.personalName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let personal = name.flatMap { $0.isEmpty ? nil : $0 }
            let matchesAtlasCity = label?.city.map { city in
                atlas.contains { $0?.city?.caseInsensitiveCompare(city) == .orderedSame }
            } ?? false
            let local = OfflinePlaceNamer.label(for: coordinate, uncertainty: area.radius, locale: locale)

            // A broader recorded area cannot be promoted to a city by a later lookup.
            if let label, let city = label.city, let recordedKey = area.cityKey, area.precision != .region {
                if matchesAtlasCity, let canonical = atlas[0], let city = canonical.city {
                    cityKey = [city, canonical.region ?? label.region ?? "", canonical.country ?? label.country ?? ""].joined(separator: "|")
                    cityTitle = local?.city ?? label.city
                } else {
                    cityKey = recordedKey
                    cityTitle = city
                }
            } else {
                cityKey = nil
                cityTitle = nil
            }
            let geographic = cityTitle ?? (label?.city == nil && label?.region == nil && label?.country != nil ? local?.country : nil)
                ?? label?.name
            title = personal ?? geographic ?? "Unnamed area"
            var localizedNames: [String] = []
            for alias in atlas.compactMap({ $0 }) {
                if cityKey != nil, matchesAtlasCity, let city = alias.city { localizedNames.append(city) }
                if label?.country != nil, let country = alias.country { localizedNames.append(country) }
            }
            aliases = recordedNames + localizedNames + [title]
        }
    }

    let years: [Int]
    let areas: [Place]
    let groups: [Place]

    var bookCount: Int { Set(areas.flatMap { $0.books.map(\.id) }).count }

    @MainActor
    init(journal: ReadingPlaceJournal, year: Int?, query: String, locale: Locale) {
        let summaries = journal.areas()
        let books = journal.books(at: summaries.map(\.id))
        years = Set(books.flatMap(\.days).map(\.year)).sorted(by: >)
        let names = Dictionary(uniqueKeysWithValues: summaries.map { ($0.id, Name($0.area, locale: locale)) })
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        var booksByArea: [String: [AreaBook]] = [:]
        for book in books {
            let visits = book.visits.filter { visit in
                guard year == nil || visit.day.year == year, let id = visit.areaID, let name = names[id] else { return false }
                let fields = name.aliases + (visit.label.map { [$0] } ?? [])
                return words.allSatisfy { word in
                    fields.contains { $0.range(of: word, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) != nil }
                }
            }
            for (id, here) in Dictionary(grouping: visits, by: \.areaID) {
                guard let id else { continue }
                booksByArea[id, default: []].append(AreaBook(edition: book.edition, visits: here))
            }
        }
        let detailed = summaries.compactMap { summary -> Place? in
            guard let name = names[summary.id], let books = booksByArea[summary.id] else { return nil }
            return Place(id: "area:\(summary.id)", title: name.title, areas: [summary.area], books: Self.latestFirst(books))
        }
        areas = detailed

        let grouped = Dictionary(grouping: detailed) { names[$0.areas[0].id]?.cityKey }
        let cities = grouped.compactMap { key, children -> Place? in
            guard let key, let first = children.first, let title = names[first.areas[0].id]?.cityTitle else { return nil }
            let fromChildren = Dictionary(grouping: children.flatMap(\.books), by: \.id).values.compactMap { books -> AreaBook? in
                guard let first = books.first else { return nil }
                let visits = books.flatMap(\.visits).sorted { ($0.day, $0.order) < ($1.day, $1.order) }
                return AreaBook(edition: first.edition, visits: visits)
            }
            return Place(id: "city:\(key)", title: title, areas: children.flatMap(\.areas),
                         books: Self.latestFirst(fromChildren), children: children)
        }
        groups = (cities + (grouped[nil] ?? [])).sorted {
            let order = $0.title.localizedStandardCompare($1.title)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    func place(_ id: String) -> Place? {
        groups.first { $0.id == id } ?? areas.first { $0.id == id }
    }

    private static func latestFirst(_ books: [AreaBook]) -> [AreaBook] {
        books.sorted { left, right in
            guard let first = left.visits.last, let second = right.visits.last else { return left.id < right.id }
            return (first.day, first.order, left.id) > (second.day, second.order, right.id)
        }
    }
}
