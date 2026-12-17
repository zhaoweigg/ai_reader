import Foundation
import UserNotifications

/// The reminder over the system's notification centre. It is the centre's delegate from the moment
/// the app is made, so a tap that launches Leaf still arrives. A reminder due while Leaf is in front
/// is not shown.
@MainActor final class SystemNotificationCenter: NSObject, NotificationScheduling, UNUserNotificationCenterDelegate {
    var onTap: (() -> Void)?
    private let center = UNUserNotificationCenter.current()

    override init() {
        super.init()
        center.delegate = self
    }

    func permission() async -> ReminderPermission {
        switch await center.notificationSettings().authorizationStatus {
        case .notDetermined: return .notAsked
        case .denied: return .denied
        default: return .allowed
        }
    }

    func askPermission() async -> ReminderPermission {
        _ = try? await center.requestAuthorization(options: [.alert])
        return await permission()
    }

    func pending() async -> [ReminderRequest] {
        await center.pendingNotificationRequests().compactMap(ReminderRequest.init)
    }

    func add(_ request: ReminderRequest) async throws {
        let content = UNMutableNotificationContent()
        content.title = request.title
        content.body = request.body
        // No sound and no badge, ever: both stay unset, and Leaf asks for alerts only.
        let when = DateComponents(year: request.day.year, month: request.day.month, day: request.day.day,
                                  hour: request.hour, minute: request.minute)
        try await center.add(UNNotificationRequest(identifier: request.id, content: content,
                                                   trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: false)))
    }

    func removePending(_ ids: [String]) { center.removePendingNotificationRequests(withIdentifiers: ids) }

    func removeDelivered() async {
        let ids = await center.deliveredNotifications().map(\.request.identifier).filter { $0.hasPrefix(ReminderRequest.prefix) }
        if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
    }

    // The completion-handler forms, each completed on the main thread: UIKit asserts that, and the
    // async forms complete on a background thread, which ended Leaf when a reminder was tapped.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        nonisolated(unsafe) let done = completionHandler
        DispatchQueue.main.async { done([]) }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let isReminder = response.notification.request.identifier.hasPrefix(ReminderRequest.prefix)
            && response.actionIdentifier == UNNotificationDefaultActionIdentifier
        nonisolated(unsafe) let done = completionHandler
        DispatchQueue.main.async {
            MainActor.assumeIsolated { if isReminder { self.onTap?() } }
            done()
        }
    }

    #if DEBUG
    func probeLines() async -> [String] {
        await center.pendingNotificationRequests().filter { $0.identifier.hasPrefix(ReminderRequest.prefix) }.map { request in
            let when = (request.trigger as? UNCalendarNotificationTrigger)?.dateComponents
            let time = when.map { String(format: "%04d-%02d-%02d %02d:%02d", $0.year ?? 0, $0.month ?? 0, $0.day ?? 0, $0.hour ?? 0, $0.minute ?? 0) } ?? "interval"
            let repeats = (request.trigger as? UNCalendarNotificationTrigger)?.repeats == true ? "repeats" : "once"
            return [request.identifier, time, repeats, request.content.title, request.content.body,
                    "sound \(request.content.sound == nil ? "none" : "set")", "badge \(request.content.badge.map { "\($0)" } ?? "none")"]
                .joined(separator: "|")
        }
    }

    func probeDelivered() async -> Int {
        await center.deliveredNotifications().filter { $0.request.identifier.hasPrefix(ReminderRequest.prefix) }.count
    }

    /// For the probe: the reminder's own words, delivered after a few seconds.
    func deliverSoon(after seconds: TimeInterval) async throws {
        let content = UNMutableNotificationContent()
        content.title = GoalReminder.title
        content.body = GoalReminder.body
        try await center.add(UNNotificationRequest(identifier: ReminderRequest.prefix + "probe-\(UUID().uuidString)", content: content,
                                                   trigger: UNTimeIntervalNotificationTrigger(timeInterval: seconds, repeats: false)))
    }
    #endif
}

extension ReminderRequest {
    /// A pending request back from the system centre; nil for anything that is not a Leaf reminder.
    init?(_ request: UNNotificationRequest) {
        guard request.identifier.hasPrefix(Self.prefix), let trigger = request.trigger as? UNCalendarNotificationTrigger,
              let year = trigger.dateComponents.year, let month = trigger.dateComponents.month, let day = trigger.dateComponents.day,
              let hour = trigger.dateComponents.hour, let minute = trigger.dateComponents.minute else { return nil }
        self.init(day: LocalDay(year: year, month: month, day: day), hour: hour, minute: minute,
                  title: request.content.title, body: request.content.body)
    }
}
