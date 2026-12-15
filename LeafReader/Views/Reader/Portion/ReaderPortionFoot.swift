import SwiftUI

/// "Today's stop" in the foot margin of the page or screen where the stop shows, when that
/// margin is free of text. Words as well as colour; nothing is painted over the book.
struct ReaderPortionFoot: View {
    @Environment(\.leafTheme) private var theme

    var body: some View {
        HStack(spacing: 6) {
            Capsule().fill(theme.accent).frame(width: 3, height: 12)
            Text("Today's stop")
                .font(.caption)
                .foregroundStyle(theme.foreground.opacity(0.7))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Today's stop")
        .accessibilityIdentifier("portionFoot")
        .allowsHitTesting(false)
    }
}
