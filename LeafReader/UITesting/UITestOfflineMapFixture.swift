#if DEBUG
import CoreLocation
import SwiftUI

/// Synthetic places, with no journal or location permission, for preview and simulator screenshots.
struct UITestOfflineMapFixture: View {
    enum Zoom: String, CaseIterable { case world = "World", country = "Country", city = "City" }

    @Environment(\.locale) private var locale
    @State private var theme = ReadingTheme.day
    @State private var zoom = Zoom.world
    @State private var showingList = false
    @State private var selectedID: String?

    private static let kyoto = "fixture-Kyoto"
    private static let tokyo = "fixture-Tokyo"
    private static let sanFrancisco = "fixture-San Francisco"

    private var isChinese: Bool { locale.language.languageCode?.identifier == "zh" }
    private var places: [OfflineMapPin] {
        [
            OfflineMapPin(id: Self.kyoto, coordinate: CLLocationCoordinate2D(latitude: 35.021, longitude: 135.755),
                          radius: 1_100, title: isChinese ? "京都" : "Kyoto", subtitle: isChinese ? "2 本书" : "2 books"),
            OfflineMapPin(id: Self.tokyo, coordinate: CLLocationCoordinate2D(latitude: 35.685, longitude: 139.751),
                          radius: 1_700, title: isChinese ? "东京" : "Tokyo", subtitle: isChinese ? "1 本书" : "1 book"),
            OfflineMapPin(id: Self.sanFrancisco, coordinate: CLLocationCoordinate2D(latitude: 37.769, longitude: -122.444),
                          radius: 1_900, title: isChinese ? "旧金山" : "San Francisco", subtitle: isChinese ? "6 本书" : "6 books"),
        ]
    }
    private var pins: [OfflineMapPin] {
        switch zoom {
        case .world: return places
        case .country: return places.filter { $0.id != Self.sanFrancisco }
        case .city: return places.filter { $0.id == Self.sanFrancisco }
        }
    }
    private var viewport: OfflineMapViewport {
        switch zoom {
        case .world: return .world
        case .country: return .pins
        case .city: return .place(Self.sanFrancisco)
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Picker("Map size", selection: $zoom) {
                        ForEach(Zoom.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented).accessibilityIdentifier("offlineMapFixtureZoom")
                    Picker("Appearance", selection: $theme) {
                        ForEach([ReadingTheme.day, .paper, .night]) { Text($0.title).tag($0) }
                    }.pickerStyle(.segmented).accessibilityIdentifier("offlineMapFixtureTheme")
                    Picker("View", selection: $showingList) {
                        Text(isChinese ? "地图" : "Map").tag(false)
                        Text(isChinese ? "列表" : "Places list").tag(true)
                    }.pickerStyle(.segmented).accessibilityIdentifier("offlineMapFixtureMode")
                    if showingList {
                        ForEach(pins) { pin in
                            Button { selectedID = pin.id } label: {
                                VStack(alignment: .leading) {
                                    Text(verbatim: pin.title).font(.headline)
                                    if let subtitle = pin.subtitle { Text(verbatim: subtitle).font(.subheadline) }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(12).background(theme.surface, in: RoundedRectangle(cornerRadius: 12))
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("offlineMapFixtureList-\(pin.title)")
                        }
                    } else {
                        OfflineMapView(pins: pins, selectedID: selectedID, initialViewport: viewport) { selectedID = $0 }
                            .frame(height: 410)
                    }
                    if let selected = pins.first(where: { $0.id == selectedID }) {
                        Text(verbatim: selected.title)
                            .font(.title2.weight(.semibold)).accessibilityIdentifier("offlineMapFixtureSelection")
                    }
                }.padding(16)
            }
            .background(theme.canvas)
            .foregroundStyle(theme.foreground)
            .navigationTitle(isChinese ? "阅读地点" : "Reading places")
        }
        .onChange(of: zoom) { _, _ in selectedID = nil }
        .environment(\.leafTheme, theme)
        .tint(theme.accent)
        .preferredColorScheme(theme.colorScheme)
    }
}

#Preview("Offline reading places") { UITestOfflineMapFixture() }
#endif
