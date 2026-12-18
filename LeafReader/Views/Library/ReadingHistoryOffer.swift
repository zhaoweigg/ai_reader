import SwiftUI

/// Reading statistics: the one-time offer in the Library, between the tiles and Continue reading.
/// History is off until the reader keeps it; Not now hides the offer for good, and Settings keeps
/// the switch.
struct ReadingHistoryOffer: View {
    @Environment(\.leafTheme) private var theme
    let history: any ReadingHistoryQuerying
    var allowsDecline = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Keep a reading history?").font(.system(.title2, design: .serif))
                .accessibilityAddTraits(.isHeader)
            Text("Leaf can note how long you read and listen, and in which books, and show you this week.")
            Text("It stays on \(ReadingHistoryWording.device) and in its backup. It uses no location and is separate from Where I read.")
            Text("Includes Ask Leaf questions: how many, how they were asked and which model answered. No question or answer text is copied.")
            if allowsDecline {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 16) { keep; notNow }
                    VStack(alignment: .leading, spacing: 8) { keep; notNow }
                }
                .padding(.top, 4)
            } else {
                keep.padding(.top, 4)
            }
            Text("You can change this in Settings at any time.").font(.footnote).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.surface, in: .rect(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(theme.accent.opacity(0.45), lineWidth: 1) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(allowsDecline ? "historyOffer" : "statisticsHistoryOffer")
    }
    private var keep: some View {
        Button { history.answerOffer(keep: true) } label: {
            Text("Keep reading history").font(.body.weight(.semibold)).foregroundStyle(theme.onAccent).padding(.horizontal, 6)
        }
        .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large).tint(theme.accent)
        .accessibilityIdentifier(allowsDecline ? "historyOfferKeep" : "enableHistoryFromStatistics")
    }
    private var notNow: some View {
        Button("Not now") { history.answerOffer(keep: false) }
            .font(.body.weight(.semibold)).foregroundStyle(theme.accent).frame(minHeight: 44)
            .accessibilityIdentifier("historyOfferNotNow")
    }
}
