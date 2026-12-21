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

    @State private var preview: BookJourneyCardPreview?
    @State private var activity: BookJourneyShareActivity?
    @State private var cardChanged = false
    private let wording = BookJourneyCardWording()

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
                .accessibilityIdentifier("bookJourneyPortraitDetails")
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

    private func previewDetails(_ preview: BookJourneyCardPreview) -> some View {
        VStack(spacing: 16) {
            if preview.candidates.isEmpty {
                privacyNote
            } else {
                BookJourneyCityPicker(candidates: preview.candidates, wording: wording,
                                      choice: Binding(get: { preview.choice }, set: applyCities))
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var privacyNote: some View {
        VStack(spacing: 8) {
            if verticalSizeClass != .compact {
                Image(systemName: "lock").foregroundStyle(theme.accent).accessibilityHidden(true)
            }
            Text(verbatim: wording.text("onlyCard")).font(.headline)
            Text(verbatim: wording.text("excluded")).font(.subheadline).foregroundStyle(.secondary)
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
        let restores = journal.recoveryHistory.restored
        let matches = preview?.source.matches(current, restores: restores)
        guard retry || matches != true else { return }
        let changed = matches == false
        reset()
        cardChanged = changed
        preview = BookJourneyCardPreview(current, restores: restores, wording: wording)
    }

    private func reset() {
        activity?.revoke()
        activity = nil
        preview = nil
        cardChanged = false
    }

    private func applyCities(_ choice: BookJourney.CityChoice) {
        guard privacy.state.isPrivate, var next = preview,
              next.source.matches(load(), restores: journal.recoveryHistory.restored) else {
            refresh()
            return
        }
        next.apply(choice, wording: wording)
        preview = next
    }

    private func share() {
        guard let next = preview?.activity(edition: edition, journal: journal, library: library, privacy: privacy) else {
            refresh()
            return
        }
        activity = next
    }
}

/// The card and its ephemeral choices belong to one snapshot of the visible book journey.
@MainActor
struct BookJourneyCardPreview {
    struct Source {
        let fingerprint: String
        let restores: [UUID: Int]

        func matches(_ journey: BookJourney?, restores: [UUID: Int]) -> Bool {
            // A restore can replace the journal with a copy that draws the same card.
            self.restores == restores && fingerprint == journey?.fingerprint
        }
    }

    let source: Source
    private let summary: BookJourney.CardSummary
    let candidates: [BookJourney.CityCandidate]
    private(set) var choice = BookJourney.CityChoice()
    private(set) var card: BookJourneyCardRenderer.Card?

    init(_ journey: BookJourney, restores: [UUID: Int], wording: BookJourneyCardWording) {
        source = Source(fingerprint: journey.fingerprint, restores: restores)
        summary = journey.card
        candidates = journey.cityCandidates
        card = BookJourneyCardRenderer.render(summary, wording: wording)
    }

    mutating func apply(_ choice: BookJourney.CityChoice, wording: BookJourneyCardWording) {
        self.choice = choice
        card = BookJourneyCardRenderer.render(summary, wording: wording, cities: choice.names(among: candidates))
    }

    func activity(edition: String, journal: ReadingPlaceJournal, library: LibraryStore,
                  privacy: ReadingPlacesPrivacySession) -> BookJourneyShareActivity? {
        let source = source
        guard privacy.state.isPrivate, let card,
              source.matches(BookJourney.load(edition: edition, journal: journal, library: library),
                             restores: journal.recoveryHistory.restored) else {
            return nil
        }
        // iOS can ask for the item after the sheet opens. Check again at that point.
        return BookJourneyShareActivity(png: card.png) { [weak journal, weak library, weak privacy] in
            guard let journal, let library, let privacy, privacy.state.isPrivate else { return false }
            let current = BookJourney.load(edition: edition, journal: journal, library: library)
            return source.matches(current, restores: journal.recoveryHistory.restored)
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
