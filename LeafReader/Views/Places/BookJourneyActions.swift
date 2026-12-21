import SwiftUI

/// The two whole-book actions live immediately below the book heading: Play journey (part 2)
/// and Share card (part 3). Both cover the whole visible book, even when a pin or a chapter is
/// selected, and nothing plays or shares by itself. The page leaves the row out for a book with
/// no visible visits (`BookJourney.load` is nil).
struct BookJourneyActions: View {
    @Environment(\.leafTheme) private var theme
    /// A pin or a chapter is selected: the labels name the whole book (Play whole journey,
    /// Share book card).
    let hasFilter: Bool
    /// The journey has played on this page: Play journey becomes Replay journey and steps back.
    var hasPlayed = false
    let play: () -> Void
    let share: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { buttons.fixedSize(horizontal: true, vertical: false) }
            VStack(alignment: .leading, spacing: 8) { buttons }
        }
        .buttonStyle(.bordered)
        .tint(theme.accent)
    }

    @ViewBuilder private var buttons: some View {
        playButton
        Button(action: share) {
            Label {
                Text(verbatim: BookJourneyCardWording().text(hasFilter ? "shareBook" : "share"))
            } icon: {
                Image(systemName: "square.and.arrow.up")
            }
            .frame(minHeight: 34)
            .padding(.horizontal, 3)
        }
        .accessibilityIdentifier("bookJourneyShare")
    }

    // MARK: Play (part 2)

    private var playLabel: LocalizedStringKey {
        hasPlayed ? "journey.action.replay" : hasFilter ? "journey.action.playWhole" : "journey.action.play"
    }

    @ViewBuilder private var playButton: some View {
        let button = Button(action: play) {
            Label { Text(playLabel) } icon: { Image(systemName: hasPlayed ? "arrow.counterclockwise" : "play.fill") }
                .frame(minHeight: 34)
                .padding(.horizontal, 3)
        }
        .accessibilityIdentifier("playJourney")
        // Play leads until the journey has played; then it steps back beside Share.
        if hasPlayed { button } else { button.buttonStyle(.borderedProminent).foregroundStyle(theme.onAccent) }
    }
}
