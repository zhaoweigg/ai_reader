import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct BookJourneySharePreview: View {
    @Environment(\.readingPlacesPrivacy) private var privacy
    let edition: String

    var body: some View {
        if let privacy {
            PrivateBookJourneySharePreview(privacy: privacy, edition: edition)
        }
    }
}

private struct PrivateBookJourneySharePreview: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.leafTheme) private var theme
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @EnvironmentObject private var journal: ReadingPlaceJournal
    @EnvironmentObject private var library: LibraryStore
    @ObservedObject var privacy: ReadingPlacesPrivacySession
    let edition: String

    @State private var preview: Preview?
    @State private var activity: BookJourneyShareActivity?
    @State private var cityOptions = BookJourneyCityPicker.Options()
    @State private var cardChanged = false
    private let wording = BookJourneyCardWording()

    private struct Preview {
        let fingerprint: String
        let summary: BookJourney.CardSummary
        let candidates: [BookJourney.CityCandidate]
        var card: BookJourneyCardRenderer.Card?
    }

    var body: some View {
        NavigationStack {
            content
                .readingPlacesPrivacyShield(allowsReveal: false)
                .background(theme.canvas.ignoresSafeArea())
                .foregroundStyle(theme.foreground)
                .navigationTitle(Text(verbatim: wording.text("preview")))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { dismiss() } label: { Image(systemName: "xmark") }
                            .accessibilityLabel(Text(verbatim: wording.text("close")))
                            .accessibilityIdentifier("bookJourneyCardClose")
                    }
                }
        }
        .tint(theme.accent)
        .onChange(of: privacy.state, initial: true) { _, _ in refresh() }
        .onReceive(journal.$contents.dropFirst().receive(on: RunLoop.main)) { _ in refresh() }
        .onReceive(journal.$isAvailable.dropFirst().receive(on: RunLoop.main)) { _ in refresh() }
        .onReceive(library.$books.dropFirst().receive(on: RunLoop.main)) { _ in refresh() }
        .sheet(item: $activity) { activity in
            BookJourneyShareSheet(activity: activity)
        }
        .onDisappear { reset() }
    }

    @ViewBuilder private var content: some View {
        if let preview, let card = preview.card {
            if verticalSizeClass == .compact {
                // Keep the entire image visible while the larger text can scroll beside it.
                GeometryReader { geometry in
                    HStack(spacing: 24) {
                        cardImage(card)
                            .frame(maxWidth: min(246, geometry.size.width * 0.42),
                                   maxHeight: max(1, geometry.size.height - 32))
                        VStack(spacing: 0) {
                            ScrollView { previewDetails(preview).padding(.vertical, 6) }
                                .scrollBounceBehavior(.basedOnSize)
                                .accessibilityIdentifier("bookJourneyLandscapeDetails")
                            shareControls
                        }
                        .frame(maxWidth: 400)
                    }
                    .padding(.horizontal, 20)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                ScrollView {
                    VStack(spacing: 24) {
                        cardImage(card).frame(maxWidth: 330)
                        previewDetails(preview)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(20)
                }
                .safeAreaInset(edge: .bottom, spacing: 0) { shareControls.padding(.horizontal, 20) }
            }
        } else if preview != nil {
            ContentUnavailableView {
                Text(verbatim: wording.text("drawFailed"))
            } actions: {
                Button { refresh(retry: true) } label: { Text(verbatim: wording.text("retry")) }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("bookJourneyCardRetry")
            }
        }
    }

    private func cardImage(_ card: BookJourneyCardRenderer.Card) -> some View {
        Image(uiImage: card.image)
            .resizable()
            .scaledToFit()
            .shadow(color: .black.opacity(0.18), radius: 5, y: 2)
            .accessibilityLabel(Text(verbatim: card.accessibilityLabel))
            .accessibilityIdentifier("bookJourneyCardImage")
    }

    private func previewDetails(_ preview: Preview) -> some View {
        VStack(spacing: 16) {
            privacyNote
            BookJourneyCityPicker(candidates: preview.candidates, wording: wording,
                                  options: Binding(get: { cityOptions }, set: applyCities))
        }
        .frame(maxWidth: .infinity)
    }

    private var privacyNote: some View {
        VStack(spacing: 8) {
            if verticalSizeClass != .compact {
                Image(systemName: "lock").foregroundStyle(theme.accent).accessibilityHidden(true)
            }
            Text(verbatim: wording.text("onlyCard")).font(.headline)
            if !cityOptions.enabled {
                Text(verbatim: wording.text("excluded")).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .multilineTextAlignment(.center)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("bookJourneyCardPrivacyNote")
    }

    private var shareControls: some View {
        VStack(spacing: 8) {
            if cardChanged {
                Text(verbatim: wording.text("changed")).font(.footnote)
                    .multilineTextAlignment(.center)
            }
            shareButton
        }
        .padding(.vertical, 12)
        .background(theme.canvas)
    }

    private var shareButton: some View {
        Button(action: share) {
            Label {
                Text(verbatim: wording.text("shareImage"))
            } icon: {
                Image(systemName: "square.and.arrow.up")
            }
            .multilineTextAlignment(.center)
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: 44)
            .padding(.vertical, 4)
            .foregroundStyle(theme.onAccent)
        }
        .buttonStyle(.plain)
        .background(theme.accent, in: .capsule)
        .accessibilityIdentifier("bookJourneyShareImage")
    }

    private func load() -> BookJourney? { BookJourney.load(edition: edition, journal: journal, library: library) }

    private func refresh(retry: Bool = false) {
        guard privacy.state.isPrivate else {
            reset()
            return
        }
        guard let current = load() else {
            reset()
            dismiss()
            return
        }
        guard retry || preview?.fingerprint != current.fingerprint else { return }
        let changed = preview.map { $0.fingerprint != current.fingerprint } ?? false
        reset()
        cardChanged = changed
        let candidates = cityOptions.enabled ? current.cityCandidates : []
        preview = Preview(fingerprint: current.fingerprint, summary: current.card, candidates: candidates,
                          card: BookJourneyCardRenderer.render(current.card, wording: wording))
    }

    private func reset() {
        activity?.revoke()
        activity = nil
        preview = nil
        cardChanged = false
        cityOptions = BookJourneyCityPicker.Options()
    }

    private func applyCities(_ options: BookJourneyCityPicker.Options) {
        guard privacy.state.isPrivate, var next = preview, load()?.fingerprint == next.fingerprint else {
            refresh()
            return
        }
        cityOptions = options
        next.card = BookJourneyCardRenderer.render(next.summary, wording: wording, cities: options.names(among: next.candidates))
        preview = next
    }

    private func share() {
        guard privacy.state.isPrivate, let preview, let card = preview.card,
              load()?.fingerprint == preview.fingerprint else {
            refresh()
            return
        }
        // iOS can ask for the item after the sheet opens. Check again at that point.
        let fingerprint = preview.fingerprint
        let edition = edition
        activity = BookJourneyShareActivity(png: card.png) { [weak journal, weak library, weak privacy] in
            guard let journal, let library, let privacy, privacy.state.isPrivate else { return false }
            return BookJourney.load(edition: edition, journal: journal, library: library)?.fingerprint == fingerprint
        }
    }
}

@MainActor
final class BookJourneyShareActivity: Identifiable {
    static let filename = "Book journey.png"

    private var png: Data?
    private let isCurrent: @MainActor () -> Bool

    init(png: Data, isCurrent: @escaping @MainActor () -> Bool) {
        self.png = png
        self.isCurrent = isCurrent
    }

    func revoke() { png = nil }

    func configuration() -> UIActivityItemsConfiguration {
        let provider = NSItemProvider()
        provider.suggestedName = Self.filename
        provider.registerDataRepresentation(for: .png, visibility: .all) { completion in
            Task { @MainActor in
                if let png = self.png, self.isCurrent() {
                    completion(png, nil)
                } else {
                    completion(nil, NSError(domain: NSItemProvider.errorDomain,
                                            code: NSItemProvider.ErrorCode.itemUnavailableError.rawValue))
                }
            }
            return nil
        }
        return UIActivityItemsConfiguration(itemProviders: [provider])
    }
}

private struct BookJourneyShareSheet: UIViewControllerRepresentable {
    let activity: BookJourneyShareActivity

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItemsConfiguration: activity.configuration())
        controller.completionWithItemsHandler = { _, _, _, _ in activity.revoke() }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
