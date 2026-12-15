import SwiftUI

/// The sheet's Listen row, for a portion set while listening: "Listen will pause here",
/// said before anything is marked, with a switch. On by default; kept on this device only.
struct PortionListenSection: View {
    @Environment(\.leafTheme) private var theme
    @Binding var pauses: Bool
    /// A text PDF pauses at the end of the stop page rather than after a sentence.
    var pageStop = false
    /// The pace note for a listening estimate, in place of the reading pace.
    static let paceNote = "Based on Leaf's speaking pace at your playback speed"

    var body: some View {
        Toggle(isOn: $pauses) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Listen will pause here").font(.body)
                Text(pageStop ? "At the end of the page. One tap carries on." : "After the last full sentence. One tap carries on.")
                    .font(.footnote).foregroundStyle(theme.foreground.opacity(0.7))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .tint(theme.accent)
        .padding(14)
        .background(theme.foreground.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityIdentifier("portionListenPauses")
    }
}

/// No whole sentence fits in the minutes asked for: the sheet says so and offers the named
/// longer end. Choosing it shows that end's own estimate before anything is marked.
struct PortionLongerEnd: View {
    @Environment(\.leafTheme) private var theme
    let preview: PortionPreview
    let longer: PortionPreview
    let onChoose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(.title3, design: .serif)).accessibilityIdentifier("portionNoSentenceFits")
            Text(detail).font(.subheadline).foregroundStyle(theme.foreground.opacity(0.8))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("portionLongerEnd")
            Button("Use the longer end", action: onChoose)
                .font(.subheadline.weight(.semibold))
                .accessibilityIdentifier("portionUseLonger")
        }
    }

    private var title: String {
        if case .minutes(let minutes) = preview.amount { return "No whole sentence fits in \(minutes) min" }
        return "No whole sentence fits"
    }
    private var detail: String {
        let end = longer.toEnd ? "the end of the book" : longer.endsAt
        guard let about = longer.aboutMinutes else { return "The next place Listen can pause is \(end)." }
        return "The next place Listen can pause is \(end), about \(about) min of listening away."
    }
}
