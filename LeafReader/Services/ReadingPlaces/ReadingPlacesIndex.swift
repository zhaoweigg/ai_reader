import CoreLocation
import Foundation

/// The same filtered memories feed the Library's pins, Places list and place sheet.
struct ReadingPlacesIndex {
    struct Place: Identifiable {
        let id: String
        let title: String
        /// Where it is: "Washington, United States".
        var wider: String? = nil
        let areas: [ReadingArea]
        let books: [AreaBook]
        var children: [Place] = []

        var visits: [PlaceVisit] { books.flatMap(\.visits) }
    }

    private struct Name {
        let title: String
        let cityKey: String?
        let cityTitle: String?
        let wider: String?
        let aliases: [String]

        init(_ area: ReadingArea, locale: Locale, best: PlaceFix?) {
            let point = ReadingPlaceJournal.namingPoint(for: area, best: best)
            let locales = [Locale(identifier: "en"), Locale(identifier: "zh-Hans"), Locale(identifier: "zh-Hant")]
            // Named again from the bundled data in each language, so search finds an area by its
            // English or Chinese name whichever language it was recorded in.
            let named = locales.map { OfflinePlaceNamer.label(for: point.coordinate, uncertainty: point.uncertainty, locale: $0) }
            let local = OfflinePlaceNamer.label(for: point.coordinate, uncertainty: point.uncertainty, locale: locale)
            let label = local ?? area.label
            let name = area.personalName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let personal = name.flatMap { $0.isEmpty ? nil : $0 }

            if let label, let city = label.city {
                // The key is the same in every language: areas in one town group together.
                let english = named[0] ?? label
                cityKey = [english.city ?? city, english.region ?? "", english.country ?? ""].joined(separator: "|")
                cityTitle = city
            } else {
                cityKey = nil
                cityTitle = nil
            }
            title = personal ?? label?.name ?? OfflineMapLanguage(locale: locale).text("Unnamed place", "未命名地点", "未命名地點")
            wider = label?.wider(in: locale)
            let recorded = area.label.map { [$0.neighbourhood, $0.city].compactMap { $0 } + $0.searchTerms } ?? []
            let localized = (named + [local]).compactMap { $0 }.flatMap { [$0.neighbourhood, $0.city].compactMap { $0 } + $0.searchTerms }
            aliases = recorded + localized + [title]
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
        let positions = journal.contents.namingPositions()
        let names = Dictionary(uniqueKeysWithValues: summaries.map { ($0.id, Name($0.area, locale: locale, best: positions[$0.id])) })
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
            return Place(id: "area:\(summary.id)", title: name.title, wider: name.wider, areas: [summary.area], books: Self.latestFirst(books))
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
            return Place(id: "city:\(key)", title: title, wider: names[first.areas[0].id]?.wider, areas: children.flatMap(\.areas),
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
