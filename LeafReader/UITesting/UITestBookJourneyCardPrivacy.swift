#if DEBUG
import SwiftUI

/// Drives the same privacy session and journal methods as the real preview. Capturing and
/// locking a scene are simulated here so the test can still inspect the covered app.
struct UITestBookJourneyCardPrivacy: View {
    let library: LibraryStore
    @StateObject private var privacy = ReadingPlacesPrivacySession(observesSystemScene: false)
    @StateObject private var journal = ReadingPlaceJournal()
    @State private var show = false
    @State private var active = true
    @State private var captured = false
    private let edition = "card-privacy-ferry"

    var body: some View {
        Button("Open card") { show = true }
            .accessibilityIdentifier("fixtureOpenJourneyCard")
            .onAppear {
                seed(journal)
                observe()
            }
            .fullScreenCover(isPresented: $show) {
                BookJourneySharePreview(edition: edition)
                    .environment(\.readingPlacesPrivacy, privacy)
                    .environmentObject(journal)
                    .environmentObject(library)
                    .safeAreaInset(edge: .top) {
                        VStack {
                            HStack {
                                button(captured ? "Stop mirroring" : "Mirror", "mirrorCard") { captured.toggle(); observe() }
                                button(active ? "Lock" : "Unlock", "lockCard") { active.toggle(); observe() }
                                button("Rename", "renameCardPlace") {
                                    journal.setPersonalName("Private renamed café", area: UITestJourneyFixture.kyotoCafe)
                                }
                            }
                            HStack {
                                button("Hide café", "hideCardPlace") { journal.setHidden(true, area: UITestJourneyFixture.kyotoCafe) }
                                button("Restore", "restoreCardJournal", action: restore)
                                button("Delete", "deleteCardJournal") { journal.deleteHistory(edition: edition) }
                            }
                        }
                        .buttonStyle(.bordered)
                    }
            }
    }

    private func button(_ title: String, _ id: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action).accessibilityIdentifier(id)
    }

    private func observe() { privacy.observe(sceneActive: active, captured: captured) }

    private func seed(_ journal: ReadingPlaceJournal) {
        UITestJourneyFixture.seed(journal, fingerprints: [UITestJourneyFixture.nightFerry: edition])
        let area = ReadingArea(id: "journey-nara", latitude: 34.6851, longitude: 135.8048,
                               radius: 1000, precision: .neighbourhood,
                               label: AreaLabel(city: "Nara", region: "Nara", country: "Japan", countryCode: "JP"))
        journal.save(area)
        journal.record(PlaceVisit(edition: edition, day: LocalDay(year: 2026, month: 11, day: 10), mode: .read,
                                  range: UITestPlacesFixture.range(0.05, 0.07), areaID: area.id))
    }

    private func restore() {
        let other = ReadingPlaceJournal()
        seed(other)
        guard let copy = try? other.recoveryCopy(device: UUID(), now: Date()) else { return }
        try? journal.restore(copy, localDevice: UUID())
    }
}
#endif
