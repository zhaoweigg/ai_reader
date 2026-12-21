import SwiftUI

/// The two whole-book actions live immediately below the book heading.
struct BookJourneyActions: View {
    @Environment(\.leafTheme) private var theme
    let hasFilter: Bool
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
        // Play journey goes here, before Share.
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
}
