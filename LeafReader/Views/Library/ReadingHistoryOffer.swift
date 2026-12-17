import SwiftUI

/// Reading statistics: the one-time offer in the Library, between the tiles and Continue reading.
/// History is off until the reader keeps it; Not now hides the offer for good, and Settings keeps
/// the switch.
struct ReadingHistoryOffer: View {
    @Environment(\.leafTheme) private var theme
    let history: any ReadingHistoryQuerying

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Keep a reading history?").font(.system(.title2, design: .serif))
                .accessibilityAddTraits(.isHeader)
            Text("Leaf can note how long you read and listen, and in which books, so you can look back on your weeks.")
            Text("It stays on \(ReadingHistoryWording.device) and in its backup. It uses no location and is separate from Where I read.")
            Text("Includes counts of Ask Leaf questions. No question text is copied.")
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) { keep; notNow }
                VStack(alignment: .leading, spacing: 8) { keep; notNow }
            }
            .padding(.top, 4)
            Text("You can change this in Settings at any time.").font(.footnote).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.surface, in: .rect(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(theme.accent.opacity(0.45), lineWidth: 1) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("historyOffer")
    }
    private var keep: some View {
        Button { history.answerOffer(keep: true) } label: {
            Text("Keep reading history").font(.body.weight(.semibold)).padding(.horizontal, 6)
        }
        .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large).tint(theme.accent)
        .accessibilityIdentifier("historyOfferKeep")
    }
    private var notNow: some View {
        Button("Not now") { history.answerOffer(keep: false) }
            .font(.body.weight(.semibold)).foregroundStyle(theme.accent).frame(minHeight: 44)
            .accessibilityIdentifier("historyOfferNotNow")
    }
}

/// Words the history's screens share.
enum ReadingHistoryWording {
    /// "this iPhone" or "this iPad", by the kind of device, never its name.
    static var device: String { UIDevice.current.userInterfaceIdiom == .pad ? "this iPad" : "this iPhone" }

    /// "2 h 15 min", "45 min", "1 h".
    static func duration(minutes: Int) -> String {
        let hours = minutes / 60, rest = minutes % 60
        if hours == 0 { return "\(rest) min" }
        return rest == 0 ? "\(hours) h" : "\(hours) h \(rest) min"
    }

    /// "Since 7 Dec · 2 h 15 min · 9 questions". Questions are left out until there is one.
    static func receipt(_ receipt: HistoryReceipt, calendar: Calendar = .current) -> String {
        var parts: [String] = []
        if let since = receipt.since, let date = since.date(in: calendar) {
            let format = Date.FormatStyle(locale: calendar.locale ?? .autoupdatingCurrent, calendar: calendar, timeZone: calendar.timeZone).day().month(.abbreviated)
            parts.append("Since \(date.formatted(format))")
        }
        parts.append(duration(minutes: receipt.minutes))
        if receipt.questions > 0 { parts.append(receipt.questions == 1 ? "1 question" : "\(receipt.questions) questions") }
        return parts.joined(separator: " · ")
    }
}
