import SwiftUI

struct WeekGoalCard: View {
    @Environment(\.leafTheme) private var theme
    let goal: WeekGoal
    let week: WeekSummary
    let history: any ReadingHistoryQuerying
    let showPace: Bool
    let edit: () -> Void

    var body: some View {
        let days = week.days.map(\.day)
        let recordingDays = history.recordingDays(among: days)
        let pace = WeekGoalPace.evaluate(goal: goal, days: days, recordingDays: recordingDays,
                                         today: history.today, recordedSeconds: recordedSeconds, showPace: showPace)
        HistoryCard {
            HistoryPair {
                if !history.settings.paused, let word = pace?.word {
                    Text("Weekly goal · \(paceLabel(word))").font(.headline)
                        .accessibilityIdentifier("weekGoalPace")
                } else {
                    Text("Weekly goal").font(.headline)
                }
            } trailing: {
                Button(action: edit) {
                    Text("Edit").frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                    .buttonStyle(.plain)
                    .foregroundStyle(theme.accent)
                    .accessibilityIdentifier("weekGoalEdit")
            }
            if history.settings.paused {
                Text("History paused").font(.subheadline).historySecondaryForeground()
            } else if let pace {
                progress(mark: pace.yesterdaySeconds)
                if pace.met {
                    HistoryPair {
                        Text("Goal met")
                    } trailing: {
                        Text("\(duration(goal.minutes)) a week").historySecondaryForeground()
                    }
                    .font(.subheadline)
                } else {
                    Text("\(duration(week.total)) of \(duration(goal.minutes))")
                        .font(.subheadline).accessibilityIdentifier("weekGoalTotal")
                    Text(detail(pace)).font(.footnote).historySecondaryForeground().padding(.top, 4)
                }
                if !recordingDays.isEmpty, recordingDays != days {
                    Text("Recording days this week: \(recordingDayNames(recordingDays))")
                        .font(.footnote).historySecondaryForeground().padding(.top, 6)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("weekGoalCard")
    }

    private var recordedSeconds: [LocalDay: Double] {
        Dictionary(uniqueKeysWithValues: week.days.map { ($0.day, Double($0.total) * 60) })
    }

    private func progress(mark: Double?) -> some View {
        let fraction = min(1, Double(week.total) / Double(goal.minutes))
        let markFraction = mark.map { $0 / (Double(goal.minutes) * 60) }
        let percent = FloatingPointFormatStyle<Double>.Percent().precision(.fractionLength(0))
        let progressText = fraction.formatted(percent)
        return GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(theme.foreground.opacity(0.12)).frame(height: 9)
                Capsule().fill(theme.accent).frame(width: proxy.size.width * fraction, height: 9)
                if let markFraction {
                    Capsule().fill(theme.foreground).frame(width: 2, height: 17)
                        .offset(x: max(0, min(proxy.size.width - 2, proxy.size.width * markFraction - 1)))
                }
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: 20)
        .padding(.bottom, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Weekly goal progress")
        .accessibilityValue(markFraction.map { mark in
            String(localized: "\(progressText) · Even pace through yesterday: \(mark.formatted(percent))")
        } ?? progressText)
        .accessibilityIdentifier("weekGoalProgress")
    }

    private func detail(_ pace: WeekGoalPace) -> String {
        let remaining = duration(goal.minutes - week.total)
        let days = pace.daysLeft == 1 ? String(localized: "today left") : String(localized: "\(pace.daysLeft) days left")
        let toGo = String(localized: "\(remaining) to go · \(days)")
        guard pace.behindMinutes > 0 else { return toGo }
        return String(localized: "\(duration(pace.behindMinutes)) behind an even week · \(toGo)")
    }

    private func recordingDayNames(_ days: [LocalDay]) -> String {
        let names = days.map { ReadingHistoryWording.date($0, calendar: history.calendar, template: "EEE") }
        return names.formatted(.list(type: .and))
    }

    private func duration(_ minutes: Int) -> String { ReadingHistoryWording.duration(minutes: minutes) }

    private func paceLabel(_ word: PaceWord) -> String {
        switch word {
        case .ahead: String(localized: "Ahead")
        case .onTrack: String(localized: "On track")
        case .behind: String(localized: "Behind")
        }
    }
}
