import SwiftUI

/// Settings › Diagnostics: same-day visits at one place that Where I read keeps as separate
/// rows, book by book, and why. No coordinates, so a screenshot can be shared.
struct ReadingPlacesKeptApartView: View {
    @EnvironmentObject private var journal: ReadingPlaceJournal

    var body: some View {
        let groups = journal.contents.keptApart()
        Form {
            Section {
                LabeledContent("Visits in the journal", value: "\(journal.contents.visits.count)")
                LabeledContent("Folded together on opening", value: "\(journal.foldedOnOpening)")
                    .accessibilityIdentifier("keptApartFolded")
            } footer: {
                Text("Where I read keeps one visit per book, per place, per day and per part of the book, for reading and for listening, unless a visit at another place or a visit you named comes between them. The journal applies this each time it opens.")
            }
            if groups.isEmpty {
                Section { Text("No book has separate visits at one place on the same day.").accessibilityIdentifier("keptApartNone") }
            }
            ForEach(groups) { group in
                Section {
                    ForEach(Array(group.pairs.enumerated()), id: \.offset) { _, pair in
                        LabeledContent("Rows \(pair.first) and \(pair.second)") { Text(Self.text(pair.reason)) }
                    }
                } header: {
                    Text("\(group.title) · \(Self.day(group.day)) · \(group.place) · \(group.mode == .read ? String(localized: "Read") : String(localized: "Listened")) · \(group.visits) visits")
                }
                .accessibilityIdentifier("keptApart-\(group.title)")
            }
        }
        .navigationTitle("Visits kept apart")
        .navigationBarTitleDisplayMode(.inline)
    }

    private static func day(_ day: LocalDay) -> String {
        day.date()?.formatted(date: .abbreviated, time: .omitted) ?? ""
    }
    static func text(_ reason: ReadingPlacesKeptApart.Reason) -> String {
        switch reason {
        case .named: String(localized: "You named one of them")
        case .anotherPlace: String(localized: "A visit at another place came between")
        case .namedBetween: String(localized: "A visit you named came between")
        case .elsewhereInBook: String(localized: "Read in different parts of the book")
        case .areasNamedDifferently: String(localized: "You gave the two areas different names")
        case .apart(let metres): String(localized: "The areas are \(Measurement(value: Double(metres), unit: UnitLength.meters).formatted(.measurement(width: .abbreviated, usage: .road))) apart, in no named town together")
        case .none: String(localized: "Nothing: they join the next time Leaf opens")
        }
    }
}
