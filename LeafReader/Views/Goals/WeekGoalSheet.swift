import SwiftUI

struct WeekGoalSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.leafTheme) private var theme
    @Environment(\.dynamicTypeSize) private var textSize
    @AppStorage(WeekGoal.defaultsKey) private var goalData: Data?
    @StateObject private var model: ReadingStatisticsModel
    @State private var preset: Int?
    @State private var customMinutes: String
    @State private var confirmEnd = false

    private let presets = [30, 60, 120]
    private var goal: WeekGoal? { WeekGoal.load(goalData) }
    private var history: any ReadingHistoryQuerying { model.history }
    private var minutes: Int? {
        guard let value = preset ?? Int(customMinutes), WeekGoal.minutesRange.contains(value) else { return nil }
        return value
    }

    init(history: any ReadingHistoryQuerying, goal: WeekGoal?) {
        _model = StateObject(wrappedValue: ReadingStatisticsModel(history: history))
        let minutes = goal?.minutes ?? 60
        _preset = State(initialValue: [30, 60, 120].contains(minutes) ? minutes : nil)
        _customMinutes = State(initialValue: String(minutes))
    }

    var body: some View {
        NavigationStack {
            HistoryPage(title: "Time each week") {
                if !history.isAvailable {
                    HistoryUnavailable()
                } else if !history.settings.enabled {
                    HistoryCard {
                        Text("Minutes need reading history.").font(.headline)
                        Text("Leaf uses the time you read and listen on \(ReadingHistoryWording.device).")
                            .font(.subheadline).historySecondaryForeground().padding(.top, 5)
                        Button {
                            history.setEnabled(true)
                        } label: {
                            Text("Keep reading history").foregroundStyle(theme.onAccent)
                        }
                        .buttonStyle(.borderedProminent).controlSize(.large).tint(theme.accent).padding(.top, 12)
                        .accessibilityIdentifier("weekGoalEnableHistory")
                        Text("This turns reading history on now, whatever you do with the goal.")
                            .font(.footnote).historySecondaryForeground().padding(.top, 8)
                    }
                }
                targetPicker
                if history.isAvailable, history.settings.enabled {
                    historyFacts
                }
                Text("Each week starts fresh. On \(ReadingHistoryWording.device) and in its backup.")
                    .font(.footnote).historySecondaryForeground()
                if goal != nil {
                    Button(role: .destructive) { confirmEnd = true } label: {
                        Text("End goal").frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                        .buttonStyle(.plain).foregroundStyle(.red)
                        .confirmationDialog("End weekly goal?", isPresented: $confirmEnd, titleVisibility: .visible) {
                            Button("End goal", role: .destructive) {
                                goalData = nil
                                dismiss()
                            }
                            .accessibilityIdentifier("weekGoalConfirmEnd")
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("Your reading history stays.")
                        }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.foregroundStyle(theme.accent)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save).fontWeight(.semibold).tint(theme.accent)
                        .disabled(minutes == nil)
                        .accessibilityIdentifier("weekGoalSave")
                }
            }
        }
        .presentationDetents([.fraction(0.72), .large])
        .presentationDragIndicator(.visible)
    }

    private var targetPicker: some View {
        HistoryCard {
            Text("How much time would you like to read or listen each week?")
                .font(.subheadline).padding(.bottom, 12)
            let columns = textSize.isAccessibilitySize
                ? [GridItem(.flexible()), GridItem(.flexible())]
                : Array(repeating: GridItem(.flexible(), spacing: 6), count: 4)
            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(presets, id: \.self) { value in
                    choice(ReadingHistoryWording.duration(minutes: value), value: value)
                }
                choice(String(localized: "Custom"), value: nil)
            }
            if preset == nil {
                customPicker.padding(.top, 12)
            }
        }
    }

    private func choice(_ title: String, value: Int?) -> some View {
        let selected = preset == value
        return Button {
            preset = value
            if let value { customMinutes = String(value) }
        } label: {
            Text(title).font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(theme.accent.opacity(selected ? 0.24 : 0.08), in: .rect(cornerRadius: 10))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var customPicker: some View {
        HistoryPair {
            VStack(alignment: .leading, spacing: 4) {
                if let minutes {
                    Text(ReadingHistoryWording.duration(minutes: minutes))
                        .font(.system(.title, design: .serif))
                }
                HStack(spacing: 6) {
                    TextField("Minutes", text: $customMinutes)
                        .keyboardType(.numberPad)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 120)
                        .accessibilityIdentifier("weekGoalMinutes")
                    Text("min").historySecondaryForeground()
                }
                .font(.subheadline)
            }
        } trailing: {
            let adjustment = Binding(get: { minutes ?? 1 }, set: { customMinutes = String($0) })
            Stepper("Adjust target", value: adjustment, in: WeekGoal.minutesRange).labelsHidden()
        }
    }

    private var historyFacts: some View {
        let time = ReadingHistoryWording.duration(minutes: model.week.total)
        let weeks = fullRecordedWeeks()
        return HistoryCard {
            Text("You have already recorded \(time) this week. That counts too.")
            if weeks.count == 2 {
                let durations = weeks.map { ReadingHistoryWording.duration(minutes: $0.total) }
                Text("Your last two weeks: \(durations.joined(separator: " · "))").padding(.top, 8)
            }
        }
        .font(.subheadline).historySecondaryForeground()
    }

    private func fullRecordedWeeks() -> [WeekSummary] {
        let calendar = history.calendar
        guard let today = history.today.date(in: calendar) else { return [] }
        return [-2, -1].compactMap { offset in
            guard let date = calendar.date(byAdding: .weekOfYear, value: offset, to: today) else { return nil }
            let week = history.week(containing: LocalDay(date, calendar: calendar), rule: HistoryRule())
            let days = week.days.map(\.day)
            return history.recordingDays(among: days) == days ? week : nil
        }
    }

    private func save() {
        guard let minutes, let data = WeekGoal.save(minutes: minutes, editing: goal, today: history.today) else { return }
        goalData = data
        dismiss()
    }
}

struct WeekGoalRow: View {
    @Environment(\.leafTheme) private var theme
    @AppStorage(WeekGoal.defaultsKey) private var goalData: Data?
    @StateObject private var model: ReadingStatisticsModel
    @State private var showSheet = false
    private var goal: WeekGoal? { WeekGoal.load(goalData) }

    init(history: any ReadingHistoryQuerying) {
        _model = StateObject(wrappedValue: ReadingStatisticsModel(history: history))
    }

    var body: some View {
        Button { showSheet = true } label: {
            HistoryPair {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Time each week")
                    if !model.history.settings.enabled {
                        Text("Minutes need reading history.").font(.footnote).historySecondaryForeground()
                    }
                }
            } trailing: {
                if model.history.settings.enabled, let goal {
                    Text(ReadingHistoryWording.duration(minutes: goal.minutes)).historySecondaryForeground()
                }
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(theme.accent)
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("goalWeekRow")
        .sheet(isPresented: $showSheet) { WeekGoalSheet(history: model.history, goal: goal) }
    }
}
