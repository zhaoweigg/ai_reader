import Foundation

/// Diagnostics for Where I read: in each book, same-day visits at one place (as the book's
/// pin shows it) that the journal keeps as separate rows, and why. It names places only as
/// the book's page does and never shows coordinates, so a screenshot can be shared.
struct ReadingPlacesKeptApart: Identifiable, Equatable {
    enum Reason: Equatable {
        /// The reader named one of the two visits.
        case named
        /// A visit at another place came between them.
        case anotherPlace
        /// A visit the reader named came between them.
        case namedBetween
        /// They were read in different parts of the book.
        case elsewhereInBook
        /// The reader gave the two areas different names.
        case areasNamedDifferently
        /// The two areas are this far apart, without a town name in common.
        case apart(metres: Int)
        /// Nothing keeps them apart: they merge the next time the journal opens.
        case none
    }
    struct Pair: Equatable {
        /// The visits' places in the book's list, counting from 1.
        let first: Int
        let second: Int
        let reason: Reason
    }
    var id: String { "\(edition)|\(day.year)-\(day.month)-\(day.day)|\(mode.rawValue)|\(place)" }
    let edition: String
    let title: String
    let day: LocalDay
    let mode: PlaceVisit.Mode
    /// The place as the book's pin names it.
    let place: String
    let visits: Int
    let pairs: [Pair]
}

extension ReadingPlaceJournal.Contents {
    /// Every book's same-day visits at one place that stayed separate rows. Hidden areas and
    /// their visits are left out, as everywhere else.
    func keptApart() -> [ReadingPlacesKeptApart] {
        let visible = visits.filter { $0.areaID.map { areas[$0]?.isHidden != true } ?? true }
        var result: [ReadingPlacesKeptApart] = []
        for (edition, all) in Dictionary(grouping: visible, by: \.edition) {
            let book = all.sorted { ($0.day, $0.order) < ($1.day, $1.order) }
            let position = Dictionary(uniqueKeysWithValues: book.enumerated().map { ($1.id, $0 + 1) })
            // The pin a visit is under: its town when it has one, else its own name.
            func pin(_ visit: PlaceVisit) -> String? {
                guard let area = visit.areaID.flatMap({ areas[$0] }) else { return nil }
                return area.cityKey ?? area.title ?? area.id
            }
            let mapped = Dictionary(grouping: book.filter { pin($0) != nil }) { PinDay(day: $0.day, mode: $0.mode, pin: pin($0)!) }
            for (key, group) in mapped where group.count > 1 {
                let pairs = zip(group, group.dropFirst()).map { earlier, later in
                    ReadingPlacesKeptApart.Pair(first: position[earlier.id]!, second: position[later.id]!,
                                                reason: reason(earlier, later, between: book.filter { $0.order > earlier.order && $0.order < later.order && $0.day == key.day }))
                }
                let area = group[0].areaID.flatMap { areas[$0] }
                result.append(.init(edition: edition, title: editions[edition]?.title ?? "", day: key.day, mode: key.mode,
                                    place: area?.label?.city ?? area?.title ?? "", visits: group.count, pairs: pairs))
            }
        }
        return result.sorted { ($0.title, $0.day, $0.place) < ($1.title, $1.day, $1.place) }
    }

    private struct PinDay: Hashable { let day: LocalDay; let mode: PlaceVisit.Mode; let pin: String }

    private func reason(_ earlier: PlaceVisit, _ later: PlaceVisit, between: [PlaceVisit]) -> ReadingPlacesKeptApart.Reason {
        if earlier.label != nil || later.label != nil { return .named }
        if between.contains(where: { $0.areaID != nil && !samePlace($0.areaID, later.areaID) }) { return .anotherPlace }
        if between.contains(where: { $0.label != nil }) { return .namedBetween }
        guard let a = earlier.areaID.flatMap({ areas[$0] }), let b = later.areaID.flatMap({ areas[$0] }) else { return .none }
        switch Self.separation(a, b) {
        case .named: return .areasNamedDifferently
        case .apart(let metres): return .apart(metres: metres)
        case .hidden: return .none
        case nil: return earlier.isNear(later) ? .none : .elsewhereInBook
        }
    }
}
