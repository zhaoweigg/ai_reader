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
    @Binding var draft: GoalReminderSetting
    /// The goal's year; nothing arrives before its 1 January.
    let year: Int
    @State private var asking = false

    var body: some View {
        Form {
            Section {
                Toggle("Remind me to read", isOn: Binding(get: { draft.on }, set: switchChanged))
                    .disabled(asking || ended).accessibilityIdentifier("goalReminderToggle")
                DatePicker("Time", selection: time, displayedComponents: .hourAndMinute).accessibilityIdentifier("goalReminderTime")
                VStack(alignment: .leading, spacing: 12) {
                    Text("Days")
                    HStack(spacing: 8) { ForEach(weekdays, id: \.self, content: dayButton) }
                }.padding(.vertical, 4)
            } footer: {
                if ended {
                    Text("Reminders have ended for this goal.")
                } else if year > reminder.today.year {
                    Text("Reminders begin on 1 January \(String(year)).")
                }
            }
            if reminder.permission == .denied {
                Section {
                    Text("Notifications are off for Leaf, so the reminder stays off. Your goal works without it.")
                    Button("Open iPhone Settings") {
                        if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }
                    }.accessibilityIdentifier("goalReminderSettings")
                }
            }
            Section {
                preview.listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            } header: {
                Text("What arrives")
            } footer: {
                VStack(alignment: .leading, spacing: 10) {
                    Text("One notification on the days you choose. None on a day you have already read or listened, and none once your goal is met. After seven scheduled days without reading or listening on this iPhone, reminders pause until you open Leaf.")
                    Text("It names no book and no number. On this iPhone only.")
                }.padding(.top, 6)
            }
        }
        .navigationTitle("Reminder")
        .navigationBarTitleDisplayMode(.inline)
        .task { await reminder.readPermission() }
    }

    private var ended: Bool { !reminder.canRemind(draft.goal) }

    private func switchChanged(_ on: Bool) {
        guard on else { draft.on = false; return }
        asking = true
        Task {
            let allowed = await reminder.askToTurnOn()
            asking = false
            if allowed { draft.on = true }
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

    /// Weekday numbers in the order of this iPhone's week.
    private var weekdays: [Int] { (0..<7).map { (reminder.calendar.firstWeekday - 1 + $0) % 7 + 1 } }

    private func dayButton(_ weekday: Int) -> some View {
        let chosen = draft.weekdays.contains(weekday)
        return Button {
            if chosen { draft.weekdays.removeAll { $0 == weekday } } else { draft.weekdays = (draft.weekdays + [weekday]).sorted() }
        } label: {
            Text(reminder.calendar.veryShortStandaloneWeekdaySymbols[weekday - 1]).font(.subheadline.weight(.semibold))
                .frame(width: 36, height: 36)
                .foregroundStyle(chosen ? theme.onAccent : Color.secondary)
                .background(chosen ? AnyShapeStyle(theme.accent) : AnyShapeStyle(.quaternary), in: .circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(reminder.calendar.standaloneWeekdaySymbols[weekday - 1])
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

/// The Reminder row of Reading goals: "Reminder · On this iPhone only", Off or the time, opening the Reminder screen.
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
                    Text("On this iPhone only").font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
                Group {
                    if draft.on, let time = reminder.calendar.date(bySettingHour: draft.hour, minute: draft.minute, second: 0, of: Date()) {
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
