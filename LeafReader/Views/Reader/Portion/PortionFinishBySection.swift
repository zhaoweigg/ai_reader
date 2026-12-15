import SwiftUI

/// The Finish by tab: a calendar day, today or later, with the days it gives and today's
/// share of what is left. A portion for every day until then, today and that day included.
struct PortionFinishBySection: View {
    @Environment(\.leafTheme) private var theme
    @Binding var day: PortionDay
    let today: PortionDay

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Finish by").foregroundStyle(theme.foreground.opacity(0.75))
                Spacer(minLength: 12)
                PortionDayPicker(day: $day, from: today, label: "Finish by")
            }
            .frame(minHeight: 44)
            Divider().overlay(theme.foreground.opacity(0.12))
            row("Days", PortionFinishByWords.days(PortionShare.daysLeft(today: today, finishBy: day)), id: "portionFinishByDays")
            Divider().overlay(theme.foreground.opacity(0.12))
            row("Today's share", PortionFinishByWords.share(PortionShare.daysLeft(today: today, finishBy: day)), id: "portionFinishByShare")
        }
        .font(.body)
        .padding(.horizontal, 16).padding(.vertical, 6)
        .background(theme.foreground.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func row(_ title: String, _ value: String, id: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).foregroundStyle(theme.foreground.opacity(0.75))
            Spacer(minLength: 12)
            Text(value).multilineTextAlignment(.trailing)
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(id)
    }
}

/// "Today · to about 54%", from where it starts, and how tomorrow is worked out.
struct PortionFinishByPreview: View {
    @Environment(\.leafTheme) private var theme
    let phase: TodaysPortionSheet.PreviewPhase
    let onRetry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch phase {
            case .loading:
                // A long book is walked in slices; Cancel at the top stops it.
                HStack(spacing: 10) { ProgressView(); Text("Working out today's share…").font(.subheadline) }
                    .frame(maxWidth: .infinity, minHeight: 96, alignment: .leading)
                    .accessibilityIdentifier("portionPreviewLoading")
            case .failed(let message):
                Text(message).font(.subheadline).accessibilityIdentifier("portionPreviewError")
                Button("Try again", action: onRetry).font(.subheadline.weight(.semibold)).accessibilityIdentifier("portionPreviewRetry")
            case .ready(let preview):
                Text(share(preview))
                    .font(.system(.title, design: .serif))
                    .accessibilityIdentifier("portionPreviewShare")
                row("From", from(preview), id: "portionPreviewFrom")
                Divider().overlay(theme.foreground.opacity(0.12))
                row("Tomorrow", preview.toEnd ? "nothing left" : "worked out from where you stop", id: "portionPreviewTomorrow")
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.foreground.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func share(_ preview: PortionPreview) -> String {
        if preview.toEnd { return "Today · to the end" }
        if let page = PDFPortionPages.pageNumber(preview.stop) { return "Today · through p. \(page)" }
        return "Today · to about \(ReadingStatus.wholePercent(preview.stop.progress))%"
    }

    private func from(_ preview: PortionPreview) -> String {
        let place = PDFPortionPages.pageNumber(preview.from).map { "page \($0)" }
            ?? "\(ReadingStatus.wholePercent(preview.from.progress))%"
        switch preview.startKind {
        case .screen: return "where you are · \(place)"
        case .readingPlace: return "your reading place · \(place)"
        case .spoken: return "what's being read · \(place)"
        }
    }

    private func row(_ title: String, _ value: String, id: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).foregroundStyle(theme.foreground.opacity(0.75))
            Spacer(minLength: 12)
            Text(value).multilineTextAlignment(.trailing)
        }
        .font(.body)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(id)
    }
}

/// A compact date picker over calendar days, from a first day on.
struct PortionDayPicker: View {
    @Binding var day: PortionDay
    let from: PortionDay
    let label: String

    var body: some View {
        DatePicker(label, selection: Binding(get: { day.localNoon }, set: { day = PortionDay($0, in: PortionClock.timeZone) }),
                   in: from.localNoon..., displayedComponents: .date)
            .labelsHidden()
            .environment(\.timeZone, PortionClock.timeZone)
            .accessibilityLabel(label)
            .accessibilityIdentifier("portionFinishByDate")
    }
}

/// The words the Finish by tab and the plan section use.
enum PortionFinishByWords {
    /// "4, today included".
    static func days(_ count: Int) -> String {
        count <= 1 ? "1, today" : "\(count), today included"
    }

    /// "about a quarter of what's left".
    static func share(_ daysLeft: Int) -> String {
        switch daysLeft {
        case ...1: return "all of what's left"
        case 2: return "about half of what's left"
        case 3: return "about a third of what's left"
        case 4: return "about a quarter of what's left"
        default: return "about 1/\(daysLeft) of what's left"
        }
    }

    static func pace(_ word: PaceWord) -> String {
        switch word {
        case .ahead: return "Ahead"
        case .onTrack: return "On track"
        case .behind: return "Behind"
        }
    }
}

extension PortionDay {
    /// Noon on this day in the zone Today's portion counts days in, for a date picker.
    var localNoon: Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = PortionClock.timeZone
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12)) ?? noon
    }

    /// "Fri 18 Dec".
    var weekdayLabel: String {
        let formatter = DateFormatter()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale.current
        formatter.dateFormat = "EEE d MMM"
        return formatter.string(from: noon)
    }
}
