import SwiftUI

/// Settings › Where I read: location access, place grouping and privacy controls.
struct ReadingPlacesSettingsView: View {
    @EnvironmentObject private var places: ReadingPlaceCapture
    @Environment(\.leafTheme) private var theme
    @Environment(\.openURL) private var openURL

    var body: some View {
        Form {
            Group {
                Section { introduction }
                Section {
                    Toggle(isOn: Binding(get: { places.isEnabled }, set: { places.setEnabled($0) })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Remember where I read")
                            Text("On this \(device) · asks for location While Using").font(.caption).foregroundStyle(.secondary)
                        }
                    }.accessibilityIdentifier("placesEnabled")
                    if places.isEnabled, places.authorization == .denied {
                        Button("Open \(device) Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                        }.accessibilityIdentifier("placesOpenSettings")
                    }
                } footer: { Text(status).accessibilityIdentifier("placesStatus") }
                Section {
                    precisionRow(.neighbourhood, "Neighbourhood", "About 1 km across · recommended")
                    precisionRow(.spot, "Nearby spot", "About 200 m across · tells cafés apart")
                } header: { Text("How places are grouped") } footer: {
                    Text("Maps show the rounded area. Leaf also keeps the exact position and time when iOS provides them, or the approximate position and time when Precise Location is off. Less certain positions use larger areas. A change applies to places from now on.")
                        .accessibilityIdentifier("placesGroupingDisclosure")
                }
                Section {
                    Toggle("Pause on this device", isOn: Binding(get: { places.isPaused }, set: { places.setPaused($0) }))
                        .accessibilityIdentifier("placesPaused")
                } footer: {
                    Text("While paused, Leaf asks for no location and records nothing new. The places you already have stay.")
                }
                ReadingPlacesPrivacySettings(beforeHistoryChange: places.finishBeforeHistoryChange)
            }.listRowBackground(theme.surface)
        }
        .scrollContentBackground(.hidden).background(theme.background)
        .navigationTitle("Where I read").navigationBarTitleDisplayMode(.inline)
        .guideHelp(.places)
        #if DEBUG
        .overlay(alignment: .topLeading) { if UITesting.flag(.placesProbe) { ReadingPlacesProbe() } }
        #endif
    }

    private var device: String { UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone" }

    private var introduction: some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: "map.fill").font(.title2).foregroundStyle(.white)
                .frame(width: 46, height: 46).background(theme.accent.gradient, in: .rect(cornerRadius: 12))
                .accessibilityHidden(true)
            Text("Remember where you read.").font(.system(.title2, design: .serif)).foregroundStyle(theme.foreground)
                .accessibilityAddTraits(.isHeader)
            Text("While you read or listen with Leaf open, it saves your reading places and the positions and times iOS provides. Ask Leaf, share cards and exports leave out those positions and times. You can manage the iCloud Drive recovery copy below.")
                .font(.subheadline).foregroundStyle(.secondary)
            Text(ReadingMapPrivacy.sentence).font(.subheadline).foregroundStyle(.secondary)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine).accessibilityIdentifier("placesIntroduction")
    }

    /// What is happening now, in words.
    private var status: String {
        guard places.isEnabled else { return "Off. Leaf asks for no location and records no places." }
        switch places.authorization {
        case .notDetermined:
            return places.isPaused ? "Paused. Nothing new is recorded."
                : "Waiting for you to allow location While Using the App. Leaf asks when you next read or listen."
        case .denied: return "Location access is off for Leaf, so nothing is recorded. Allow it While Using the App in Settings."
        case .allowed: return places.isPaused ? "Paused. Nothing new is recorded." : "On. Checks while you read or listen with Leaf open, up to five times per half hour."
        }
    }

    private func precisionRow(_ value: ReadingArea.Precision, _ title: String, _ detail: String) -> some View {
        Button { places.setPrecision(value) } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(theme.foreground)
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if places.precision == value { Image(systemName: "checkmark").foregroundStyle(theme.accent).accessibilityHidden(true) }
            }.contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(detail)")
        .accessibilityAddTraits(places.precision == value ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("placesPrecision-\(value.rawValue)")
    }

}

#if DEBUG
/// For UI tests (`LEAF_UI_PLACES_PROBE`): what the journal holds, one visit to a line, and
/// how many location requests were made, as the value of an invisible element.
struct ReadingPlacesProbe: View {
    @EnvironmentObject private var places: ReadingPlaceCapture
    @EnvironmentObject private var journal: ReadingPlaceJournal

    var body: some View {
        // The request counts change without the journal changing, so look twice a second.
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            Color.clear.frame(width: 2, height: 2).allowsHitTesting(false)
                .accessibilityElement().accessibilityLabel("Places probe").accessibilityValue(value).accessibilityIdentifier("placesProbe")
        }
    }
    private var value: String {
        let visits = journal.contents.visits.sorted { ($0.day, $0.order) < ($1.day, $1.order) }.map { visit -> String in
            let area = visit.areaID.flatMap { journal.contents.areas[$0] }
            return [visit.mode.rawValue, visit.range.display, area?.id ?? "-", area?.title ?? "-",
                    "h\(visit.highlightIDs.count)", visit.finishedHere ? "finished" : "-"].joined(separator: "|")
        }
        // located: requests that reached Core Location; background: those made while the app
        // was not in front; budget: requests counted in the last half hour.
        return (["located \(SystemPlaceLocator.requestCount)", "background \(SystemPlaceLocator.requestsWhileInactive)",
                 "budget \(places.requestLog.count)", "recording \(places.isRecording)"] + visits).joined(separator: "\n")
    }
}
#endif
