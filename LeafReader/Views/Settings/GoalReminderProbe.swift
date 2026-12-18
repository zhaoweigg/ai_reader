#if DEBUG
import Combine
import SwiftUI

/// A notification centre that only records, for unit tests and `LEAF_UI_GOAL_REMINDER=fake`.
/// `deliver(until:)` plays the system's part: what is due leaves pending and is delivered.
@MainActor final class RecordingNotificationCenter: NotificationScheduling {
    var onTap: (() -> Void)?
    /// What the permission request answers.
    var answer: ReminderPermission
    var status = ReminderPermission.notAsked
    var failingDay: LocalDay?
    private(set) var asks = 0
    private(set) var requests: [String: ReminderRequest] = [:]
    private(set) var delivered: [ReminderRequest] = []
    private(set) var adds = 0
    private(set) var removals = 0

    init(answer: ReminderPermission = .allowed, status: ReminderPermission = .notAsked) {
        self.answer = answer
        self.status = status
    }

    func permission() async -> ReminderPermission { status }
    func askPermission() async -> ReminderPermission {
        asks += 1
        if status == .notAsked { status = answer }
        return status
    }
    func pending() async -> [ReminderRequest] { requests.values.sorted { $0.day < $1.day } }
    func add(_ request: ReminderRequest) async throws {
        adds += 1
        if request.day == failingDay { throw CocoaError(.fileWriteUnknown) }
        requests[request.id] = request
    }
    func removePending(_ ids: [String]) {
        for id in ids where requests.removeValue(forKey: id) != nil { removals += 1 }
    }
    func removeDelivered() async { delivered.removeAll() }

    /// Delivers every pending request due by `date`, as the system would while Leaf is closed.
    func deliver(until date: Date, calendar: Calendar) {
        for request in requests.values.sorted(by: { $0.day < $1.day }) {
            let due = calendar.date(from: request.dateComponents)
            if let due, due <= date { requests[request.id] = nil; delivered.append(request) }
        }
    }

    func probeDelivered() async -> Int { delivered.count }
    func probeLines() async -> [String] {
        await pending().map { [$0.id, String(format: "%04d-%02d-%02d %02d:%02d", $0.day.year, $0.day.month, $0.day.day, $0.hour, $0.minute),
                               "once", $0.title, $0.body, "sound none", "badge none"].joined(separator: "|") }
    }
}

/// For UI tests (`LEAF_UI_GOAL_REMINDER`): the reminder's state and the centre's pending requests as
/// the value of an invisible element, a way into the Reminder screen and, with the system centre,
/// a reminder delivered in a few seconds.
struct GoalReminderProbe: View {
    @ObservedObject var reminder: GoalReminder
    @Environment(\.readingHistory) private var history
    var goals: (any ReadingGoalQuerying)?
    @State private var lines: [String] = []
    @State private var editing = false
    @State private var draft = GoalReminderSetting(goal: "")
    @State private var deliveries = 0
    @State private var delivered = 0

    /// The goal the probe's Reminder screen belongs to: the latest goal in the store.
    private var goal: String {
        if let setting = reminder.setting { return setting.goal }
        guard let goals, let year = goals.years.last, let summary = goals.summary(year: year, library: []) else { return "2027#0" }
        return GoalReminderSetting.key(year: year, generation: summary.generation)
    }

    var body: some View {
        HStack(spacing: 6) {
            Button("Reminder") { draft = reminder.setting(for: goal); editing = true }.accessibilityIdentifier("goalReminderProbeOpen")
            if reminder.center is SystemNotificationCenter {
                Button("Deliver") {
                    deliveries += 1
                    Task { try? await (reminder.center as? SystemNotificationCenter)?.deliverSoon(after: 4) }
                }.accessibilityIdentifier("goalReminderProbeDeliver")
                Button("Later") {
                    deliveries += 1
                    Task { try? await (reminder.center as? SystemNotificationCenter)?.deliverSoon(after: 12) }
                }.accessibilityIdentifier("goalReminderProbeDeliverLater")
            }
        }
        .font(.caption2).buttonStyle(.bordered)
        .background {
            Color.clear.accessibilityElement().accessibilityLabel("Reminder probe").accessibilityValue(value)
                .accessibilityIdentifier("goalReminderProbe")
        }
        .task {
            while !Task.isCancelled {
                lines = await reminder.center.probeLines()
                delivered = await reminder.center.probeDelivered()
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
        .sheet(isPresented: $editing) {
            NavigationStack {
                GoalReminderView(draft: $draft, year: GoalReminderSetting.parse(draft.goal)?.year ?? 0)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { editing = false }.accessibilityIdentifier("goalReminderProbeCancel") }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Save") { reminder.save(draft); editing = false }.accessibilityIdentifier("goalReminderProbeSave")
                        }
                    }
            }
            .environmentObject(reminder)
        }
    }

    private var value: String {
        let setting = reminder.setting.map { "setting \($0.goal) \($0.on ? "on" : "off") \(String(format: "%02d:%02d", $0.hour, $0.minute)) \($0.weekdays.map(String.init).joined(separator: ","))" } ?? "setting none"
        let permission = reminder.permission.map { "\($0)" } ?? "unread"
        let recordingHistory = history.map { $0.settings.enabled ? "on" : "off" } ?? "unavailable"
        let launchTaps = UserDefaults.standard.integer(forKey: "goals.reminder.debugTaps")
        return (["permission \(permission)", "history \(recordingHistory)", "taps \(reminder.taps)", "all taps \(launchTaps)", setting, "deliveries \(deliveries)",
                 "delivered \(delivered)", "pending \(lines.count)"] + lines)
            .joined(separator: "\n")
    }
}
#endif

#if DEBUG
extension GoalReminderProbe {
    /// `LEAF_UI_GOAL_REMINDER`: "fake" records, "system" uses the real centre; either shows the probe.
    static var isShown: Bool { UITesting.value(.goalReminder) != nil }

    /// The recording centre for `fake` UI tests and for the unit-test host, which never touches the real one.
    @MainActor static func testCenter() -> (any NotificationScheduling)? {
        if UITesting.value(.goalReminder) == "fake" { return RecordingNotificationCenter() }
        if UITesting.value(.goalReminder) == "fake-denied" { return RecordingNotificationCenter(answer: .denied) }
        if UITesting.value(.goalReminder) == "fake-failure" {
            let center = RecordingNotificationCenter()
            center.failingDay = LocalDay(year: 2027, month: 2, day: 11)
            return center
        }
        if UITesting.testID == nil, NSClassFromString("XCTestCase") != nil { return RecordingNotificationCenter() }
        return nil
    }
}
#endif
