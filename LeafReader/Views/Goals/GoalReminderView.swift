import SwiftUI
import UIKit

extension EnvironmentValues {
    /// Changes each time a goal reminder is tapped; the Library returns to its top screen and scrolls up.
    @Entry var libraryTopRequest = 0
}

/// The Reminder screen, opened from Reading goals. It edits a draft that Reading goals saves with
/// Save and drops with Cancel. Permission is asked only when the switch is turned on, with the exact
/// words that will arrive on screen; declined, the switch stays off and the goal works as before.
struct GoalReminderView: View {
    @EnvironmentObject private var reminder: GoalReminder
    @Environment(\.leafTheme) private var theme
    @Environment(\.dynamicTypeSize) private var textSize
    @Binding var draft: GoalReminderSetting
    /// The goal's year; nothing arrives before its 1 January.
    let year: Int
    @State private var asking = false

    var body: some View {
        Form {
            Section {
                Toggle("Remind me to read", isOn: Binding(get: { draft.on }, set: switchChanged))
                    .disabled(asking || ended || draft.weekdays.isEmpty).accessibilityIdentifier("goalReminderToggle")
                DatePicker("Time", selection: time, displayedComponents: .hourAndMinute).accessibilityIdentifier("goalReminderTime")
                VStack(alignment: .leading, spacing: 12) {
                    Text("Days")
                    if textSize.isAccessibilitySize {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 52), spacing: 8)], spacing: 8) {
                            ForEach(weekdays, id: \.self, content: dayButton)
                        }
                    } else {
                        HStack(spacing: 8) { ForEach(weekdays, id: \.self, content: dayButton) }
                    }
                }.padding(.vertical, 4)
            } footer: {
                if ended {
                    Text("Reminders have ended for this goal.")
                } else if let first = firstDayNextYear {
                    VStack(alignment: .leading) {
                        Text("Reminders begin on \(first, format: .dateTime.day().month(.wide).year()).")
                        if replacesThisYear {
                            if draft.on {
                                Text("Saving this ends this year’s reminder.")
                            } else {
                                Text("Turning on this reminder and saving ends this year’s reminder.")
                            }
                        }
                    }
                }
            }
            if reminder.permission == .denied {
                Section {
                    Text("Notifications are off for Leaf. Your goal works without them.")
                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }
                    }.accessibilityIdentifier("goalReminderSettings")
                }
            } else if reminder.schedulingFailure == draft.goal {
                Section {
                    Text("Couldn’t schedule all reminders. Try again.")
                    Button("Try again") { reminder.refresh() }.accessibilityIdentifier("goalReminderRetry")
                }
            }
            Section {
                preview.listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            } header: {
                Text("What arrives")
            } footer: {
                VStack(alignment: .leading, spacing: 10) {
                    Text("One notification on the days you choose. None on a day you have already read or listened, and none once your goal is met. After seven scheduled days without reading or listening on this device, reminders pause until you open Leaf again.")
                    Text("It names no book and no number. On this device only.")
                }.padding(.top, 6)
            }
        }
        .accessibilityIdentifier("goalReminderForm")
        .navigationTitle("Reminder")
        .navigationBarTitleDisplayMode(.inline)
        .task { await reminder.readPermission() }
    }

    private var ended: Bool { !reminder.canRemind(draft.goal) }

    private var firstDayNextYear: Date? {
        guard year > reminder.today.year,
              let start = reminder.today.date(in: reminder.calendar) else { return nil }
        return GoalReminder.requests(for: draft, year: year, after: start, calendar: reminder.calendar, read: nil)
            .first?.day.date(in: reminder.calendar)
    }

    private var replacesThisYear: Bool {
        guard let saved = reminder.setting, saved.on else { return false }
        return GoalReminderSetting.parse(saved.goal)?.year == reminder.today.year
    }

    private func switchChanged(_ on: Bool) {
        guard on else { draft.on = false; return }
        guard !draft.weekdays.isEmpty else { return }
        let goal = draft.goal
        asking = true
        Task {
            let allowed = await reminder.askToTurnOn()
            asking = false
            if allowed, draft.goal == goal, !draft.weekdays.isEmpty { draft.on = true }
        }
    }

    private var time: Binding<Date> {
        Binding(get: {
            reminder.calendar.date(bySettingHour: draft.hour, minute: draft.minute, second: 0, of: Date()) ?? Date()
        }, set: { date in
            let parts = reminder.calendar.dateComponents([.hour, .minute], from: date)
            draft.hour = parts.hour ?? draft.hour
            draft.minute = parts.minute ?? draft.minute
        })
    }

    private var weekdayCalendar: Calendar {
        var calendar = reminder.calendar
        calendar.locale = .autoupdatingCurrent
        return calendar
    }

    /// Weekday numbers in the order of the local week.
    private var weekdays: [Int] {
        let first = weekdayCalendar.firstWeekday
        return (0..<7).map { (first - 1 + $0) % 7 + 1 }
    }

    private func dayButton(_ weekday: Int) -> some View {
        let chosen = draft.weekdays.contains(weekday)
        let calendar = weekdayCalendar
        return Button {
            if chosen { draft.weekdays.removeAll { $0 == weekday } } else { draft.weekdays = (draft.weekdays + [weekday]).sorted() }
        } label: {
            Text(calendar.veryShortStandaloneWeekdaySymbols[weekday - 1]).font(.subheadline.weight(.semibold))
                .frame(minWidth: textSize.isAccessibilitySize ? 52 : 36, minHeight: 44)
                .foregroundStyle(chosen ? theme.onAccent : Color.secondary)
                .background(chosen ? AnyShapeStyle(theme.accent) : AnyShapeStyle(.quaternary), in: .circle)
        }
        .buttonStyle(.plain)
        .disabled(chosen && draft.weekdays.count == 1)
        .accessibilityLabel(calendar.standaloneWeekdaySymbols[weekday - 1])
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityIdentifier("goalReminderDay-\(weekday)")
    }

    /// The notification as it arrives, with the same words the request carries.
    private var preview: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "leaf.fill").font(.title3).foregroundStyle(theme.onAccent)
                .frame(width: 38, height: 38).background(theme.accent, in: .rect(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(GoalReminder.title).font(.subheadline.weight(.semibold))
                    Spacer()
                    Text(time.wrappedValue, format: .dateTime.hour().minute()).font(.caption).foregroundStyle(.secondary)
                }
                Text(GoalReminder.body).font(.subheadline)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 18))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(GoalReminder.title). \(GoalReminder.body)")
        .accessibilityValue(GoalReminder.body)
        .accessibilityIdentifier("goalReminderPreview")
    }
}

/// The Reminder row in Reading goals opens the editing screen and shows its current status.
struct GoalReminderRow: View {
    @EnvironmentObject private var reminder: GoalReminder
    @Binding var draft: GoalReminderSetting
    let year: Int

    var body: some View {
        NavigationLink {
            GoalReminderView(draft: $draft, year: year)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Reminder").foregroundStyle(.primary)
                    Text("On this device only").font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
                Group {
                    if reminder.permission == .denied {
                        if UIDevice.current.userInterfaceIdiom == .phone {
                            Text("Off in iPhone Settings")
                        } else {
                            Text("Off in Settings")
                        }
                    } else if reminder.schedulingFailure == draft.goal {
                        Text("Couldn’t schedule all reminders. Try again.")
                    } else if draft.on, let time = reminder.calendar.date(bySettingHour: draft.hour, minute: draft.minute, second: 0, of: Date()) {
                        Text(time, format: .dateTime.hour().minute())
                    } else {
                        Text("Off")
                    }
                }.foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.vertical, 13)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("goalReminderRow")
    }
}
