#if DEBUG
import CoreLocation
import SwiftUI

/// Synthetic places, with no journal or location permission, for preview and simulator screenshots.
struct UITestReadingMapFixture: View {
    enum Zoom: CaseIterable { case world, country, city }

    @State private var theme = ReadingTheme.day
    @State private var zoom = Zoom.world
    @State private var showingList = false
    @State private var selectedID: String?

    private static let kyoto = "fixture-Kyoto"
    private static let tokyo = "fixture-Tokyo"
    private static let sanFrancisco = "fixture-San Francisco"

    private var language: OfflineMapLanguage {
        guard let identifier = UITesting.value(.readingMapLanguage) else { return .preferred }
        return OfflineMapLanguage(locale: Locale(identifier: identifier))
    }

    private func title(for zoom: Zoom) -> String {
        switch zoom {
        case .world: return language.text("World", "世界", "世界")
        case .country: return language.text("Country", "国家", "國家")
        case .city: return language.text("City", "城市", "城市")
        }
    }

    private func title(for theme: ReadingTheme) -> String {
        switch theme {
        case .day: return language.text("Day", "日间", "日間")
        case .paper: return language.text("Paper", "纸色", "紙色")
        case .night: return language.text("Night", "夜间", "夜間")
        default: return theme.title
        }
    }
    private var places: [ReadingMapPin] {
        [
            ReadingMapPin(id: Self.kyoto, coordinate: CLLocationCoordinate2D(latitude: 35.021, longitude: 135.755),
                          radius: 1_100, title: language.text("Kyoto", "京都", "京都市"), subtitle: language.text("2 books", "2 本书", "2 本書")),
            ReadingMapPin(id: Self.tokyo, coordinate: CLLocationCoordinate2D(latitude: 35.685, longitude: 139.751),
                          radius: 1_700, title: language.text("Tokyo", "东京", "東京"), subtitle: language.text("1 book", "1 本书", "1 本書")),
            ReadingMapPin(id: Self.sanFrancisco, coordinate: CLLocationCoordinate2D(latitude: 37.769, longitude: -122.444),
                          radius: 1_900, title: language.text("San Francisco", "旧金山", "舊金山"), subtitle: language.text("6 books", "6 本书", "6 本書")),
        ]
    }
    private var pins: [ReadingMapPin] {
        switch zoom {
        case .world: return places
        case .country: return places.filter { $0.id != Self.sanFrancisco }
        case .city: return places.filter { $0.id == Self.sanFrancisco }
        }
    }
    private var viewport: ReadingMapViewport {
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
                        ForEach(Zoom.allCases, id: \.self) { Text(verbatim: title(for: $0)).tag($0) }
                    }.pickerStyle(.segmented).accessibilityIdentifier("readingMapFixtureZoom")
                    Picker("Appearance", selection: $theme) {
                        ForEach([ReadingTheme.day, .paper, .night, .black]) { Text(verbatim: title(for: $0)).tag($0) }
                    }.pickerStyle(.segmented).accessibilityIdentifier("readingMapFixtureTheme")
                    Picker("View", selection: $showingList) {
                        Text(verbatim: language.text("Map", "地图", "地圖")).tag(false)
                        Text(verbatim: language.text("Places list", "地点列表", "地點列表")).tag(true)
                    }.pickerStyle(.segmented).accessibilityIdentifier("readingMapFixtureMode")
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
                            .accessibilityIdentifier("readingMapFixtureList-\(pin.title)")
                        }
                    } else {
                        ReadingMapView(pins: pins, selectedID: selectedID, initialViewport: viewport, language: language) { selectedID = $0 }
                            .frame(height: 410)
                    }
                    if let selected = pins.first(where: { $0.id == selectedID }) {
                        Text(verbatim: selected.title)
                            .font(.title2.weight(.semibold)).accessibilityIdentifier("readingMapFixtureSelection")
                    }
                    if UITesting.flag(.readingMapScrollFixture) {
                        // Leave enough page content below the map to exercise the surrounding scroll view.
                        Color.clear.frame(height: 340).accessibilityHidden(true)
                    }
                }.padding(16)
            }
            .background(theme.canvas)
            .foregroundStyle(theme.foreground)
            .navigationTitle(language.text("Reading places", "阅读地点", "閱讀地點"))
        }
        .onChange(of: zoom) { _, _ in selectedID = nil }
        .environment(\.leafTheme, theme)
        .tint(theme.accent)
        .preferredColorScheme(theme.colorScheme)
    }
}

#Preview("Offline reading places") { UITestReadingMapFixture() }
#endif
