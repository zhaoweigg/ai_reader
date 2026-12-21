import SwiftUI

/// The preview owns these choices for one opening and resets them on any journal change.
struct BookJourneyCityPicker: View {
    private static let isEnabled = false

    struct Options {
        let enabled: Bool
        private var choice = BookJourney.CityChoice()

        init(enabled: Bool = BookJourneyCityPicker.isEnabled) { self.enabled = enabled }

        func names(among candidates: [BookJourney.CityCandidate]) -> [String]? {
            guard enabled else { return nil }
            let names = choice.names(among: candidates)
            return names.isEmpty ? nil : names
        }

        func isSelected(_ id: String) -> Bool { choice.chosen.contains(id) }
        func canChoose(_ id: String) -> Bool { enabled && choice.canChoose(id) }

        @discardableResult
        mutating func toggle(_ id: String, among candidates: [BookJourney.CityCandidate]) -> Bool {
            enabled && choice.toggle(id, among: candidates)
        }
    }

    let candidates: [BookJourney.CityCandidate]
    let wording: BookJourneyCardWording
    @Binding var options: Options

    var body: some View {
        if options.enabled, !candidates.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: wording.text("chooseCities")).font(.headline)
                ForEach(candidates) { city in
                    let selected = options.isSelected(city.id)
                    Toggle(isOn: Binding(get: { selected }, set: { _ in options.toggle(city.id, among: candidates) })) {
                        Text(verbatim: city.name)
                    }
                    .disabled(!options.canChoose(city.id))
                }
                if options.names(among: candidates) != nil {
                    Text(verbatim: wording.text("citiesVisible")).font(.subheadline)
                }
            }
        }
    }
}
