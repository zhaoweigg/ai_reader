#if DEBUG
import CoreLocation
import SwiftUI

struct UITestReadingPlacesPrivacy: View {
    @StateObject private var privacy = ReadingPlacesPrivacySession(observesSystemScene: false)
    @State private var selectedID: String?
    @State private var captured = false
    @State private var active = true

    private var language: OfflineMapLanguage {
        OfflineMapLanguage(locale: Locale(identifier: UITesting.value(.readingMapLanguage) ?? "en"))
    }

    private var pin: ReadingMapPin {
        ReadingMapPin(id: "fixture", coordinate: CLLocationCoordinate2D(latitude: 35.021, longitude: 135.755),
                      radius: 1_100, title: language.text("Riverside café", "河边咖啡馆", "河畔咖啡館"))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                HStack {
                    Button(captured ? "Stop sharing" : "Start sharing") {
                        captured.toggle()
                        observe()
                    }.accessibilityIdentifier("fixtureCapture")
                    Spacer()
                    Button(active ? "Deactivate scene" : "Activate scene") {
                        active.toggle()
                        observe()
                    }.accessibilityIdentifier("fixtureActivation")
                }
                .buttonStyle(.bordered)
                VStack {
                    ReadingMapView(pins: [pin], selectedID: selectedID, language: language) { selectedID = $0 }
                        .frame(height: 410)
                    if selectedID != nil {
                        Text(verbatim: pin.title).accessibilityIdentifier("fixturePrivateSelection")
                    }
                }
                .readingPlacesPrivacyShield(language: language)
                Spacer()
            }
            .padding()
            .navigationTitle("Privacy fixture")
        }
        .environment(\.readingPlacesPrivacy, privacy)
        .onAppear(perform: observe)
    }

    private func observe() { privacy.observe(sceneActive: active, captured: captured) }
}
#endif
