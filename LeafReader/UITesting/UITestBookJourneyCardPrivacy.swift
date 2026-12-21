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
                UITestJourneyFixture.seed(journal, fingerprints: [UITestJourneyFixture.nightFerry: edition])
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

    private func restore() {
        let other = ReadingPlaceJournal()
        UITestJourneyFixture.seed(other, fingerprints: [UITestJourneyFixture.nightFerry: edition])
        guard let copy = try? other.recoveryCopy(device: UUID(), now: Date()) else { return }
        try? journal.restore(copy, localDevice: UUID())
    }
}
#endif
