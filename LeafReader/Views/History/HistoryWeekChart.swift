import SwiftUI

struct HistoryWeekChart: View {
    @Environment(\.leafTheme) private var theme
    @Environment(\.dynamicTypeSize) private var textSize
    let days: [DayMinutes]
    let calendar: Calendar
    var questions = false
    var selected: LocalDay?
    var onSelect: ((LocalDay) -> Void)?
    private var maximum: Double { Double(max(1, days.map(amount).max() ?? 0)) }

    var body: some View {
        HistoryCard {
            if textSize.isAccessibilitySize {
                dayList
            } else {
                ViewThatFits(in: .horizontal) {
                    columns
                    dayList
                }
            }
        }
    }

    private var columns: some View {
        let plotHeight: CGFloat = questions ? 96 : 132
        return HStack(spacing: 0) {
            ForEach(days) { day in
                dayElement(day) {
                    VStack(spacing: 0) {
                        VStack(spacing: 4) {
                            Spacer(minLength: 0)
                            Text(amount(day) == 0 ? "–" : amount(day).formatted())
                                .historySecondaryForeground()
                            if amount(day) > 0 {
                                bar(day, horizontal: false, length: plotHeight * Double(amount(day)) / maximum)
                            } else {
                                Color.clear.frame(height: 3)
                            }
                        }
                        .padding(.horizontal, 4)
                        .frame(height: plotHeight + 28)
                        Rectangle().fill(theme.foreground.opacity(0.18)).frame(height: 1)
                        Text(ReadingHistoryWording.date(day.day, calendar: calendar, template: "EEE"))
                            .fontWeight(selected == day.day ? .bold : .regular)
                            .foregroundStyle(theme.foreground.opacity(selected == day.day ? 1 : 0.76))
                            .lineLimit(1)
                            .padding(.top, 8)
                    }
                    .font(.caption.monospacedDigit())
                    .frame(minWidth: onSelect == nil ? 36 : 44, maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
            }
        }
    }

    private var dayList: some View {
        ForEach(days) { day in
            dayElement(day) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(ReadingHistoryWording.date(day.day, calendar: calendar, template: "EEEE"))
                        .fontWeight(selected == day.day ? .bold : .regular)
                    Text(daySummary(day)).font(.subheadline).historySecondaryForeground()
                    if amount(day) > 0 {
                        GeometryReader { geometry in
                            bar(day, horizontal: true, length: geometry.size.width * Double(amount(day)) / maximum)
                        }.frame(height: 14)
                    }
                }
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            if day.day != days.last?.day { Divider() }
        }
    }

    private func amount(_ day: DayMinutes) -> Int { questions ? day.questions : day.total }

    private func daySummary(_ day: DayMinutes) -> String {
        if questions { return ReadingHistoryWording.questions(day.questions) }
        let total = ReadingHistoryWording.duration(minutes: day.total)
        let split = ReadingHistoryWording.modes(read: day.read, listened: day.listened)
        return split.isEmpty ? total : total + " · " + split
    }

    @ViewBuilder private func dayElement<Content: View>(_ day: DayMinutes, @ViewBuilder content: () -> Content) -> some View {
        let label = ReadingHistoryWording.date(day.day, calendar: calendar, template: "EEEE d MMMM")
        let id = (questions ? "historyQuestionDay-" : "historyDay-") + ReadingHistoryWording.dayID(day.day)
        if let onSelect {
            Button { onSelect(day.day) } label: { content() }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(label))
                .accessibilityValue(daySummary(day))
                .accessibilityAddTraits(selected == day.day ? [.isSelected] : [])
                .accessibilityIdentifier(id)
        } else {
            content()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(label))
                .accessibilityValue(daySummary(day))
                .accessibilityIdentifier(id)
        }
    }

    private func bar(_ day: DayMinutes, horizontal: Bool, length: CGFloat) -> some View {
        let layout = horizontal ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        return layout {
            if questions {
                HistoryBarFill(kind: .questions)
            } else {
                if !horizontal { segment(.listened, amount: day.listened, total: day.total, horizontal: false, length: length) }
                segment(.read, amount: day.read, total: day.total, horizontal: horizontal, length: length)
                if horizontal { segment(.listened, amount: day.listened, total: day.total, horizontal: true, length: length) }
            }
        }
        .frame(width: horizontal ? length : nil, height: horizontal ? nil : length)
        .clipShape(.rect(cornerRadius: 5))
        .overlay {
            if selected == day.day {
                RoundedRectangle(cornerRadius: 6).strokeBorder(.primary, lineWidth: 2).padding(-2)
            }
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder private func segment(_ kind: HistoryBarFill.Kind, amount: Int, total: Int, horizontal: Bool, length: CGFloat) -> some View {
        if amount > 0 {
            let size = length * Double(amount) / Double(total)
            HistoryBarFill(kind: kind).frame(width: horizontal ? size : nil, height: horizontal ? nil : size)
        }
    }
}
