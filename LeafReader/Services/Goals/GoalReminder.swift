import Combine
import Foundation
import UIKit

// Set reading goal: the reminder. One optional, silent notification on the chosen days that never says
// how the goal is going. It is on this iPhone only and belongs to one goal (`year#generation`).
//
// A cycle covers seven chosen days after reading, enabling, or returning to Leaf after a pause.
// Refreshes only reconcile that window. Requests are added in front with no catch-up or background work.
// Every rule reads time only through `now` and `calendar`, so each runs as a unit test.

/// The reminder's setting, in the app's defaults under `goals.reminder`. Never synced.
struct GoalReminderSetting: Codable, Equatable {
    /// The goal it belongs to, "2027#0". A new year's goal starts with the reminder off.
    var goal: String
    var on = false
    var hour = 20
    var minute = 30
    /// Calendar weekday numbers, 1 Sunday … 7 Saturday, ascending.
    var weekdays = [2, 3, 4, 5, 6]
    /// Local scheduling state. Absent in settings saved before cycles were introduced.
    var cycleStartedAt: Date?

    mutating func validateDays() {
        weekdays = Array(Set(weekdays.filter { (1...7).contains($0) })).sorted()
        if weekdays.isEmpty { on = false }
        if !on { cycleStartedAt = nil }
    }

    static func key(year: Int, generation: Int) -> String { "\(year)#\(generation)" }
    /// The year and generation of a goal key, or nil when it is not one.
    static func parse(_ key: String) -> (year: Int, generation: Int)? {
        let parts = key.split(separator: "#")
        guard parts.count == 2, let year = Int(parts[0]), let generation = Int(parts[1]) else { return nil }
        return (year, generation)
    }
}

/// What the reminder needs to know about its goal.
enum ReminderGoal: Equatable {
    /// The goal store cannot say (for example, the file cannot be read): leave the queue alone.
    case unknown
    /// No goal with this key: never saved, or erased.
    case missing
    /// Met, or its year is over. The reminder turns off and stays off.
    case ended
    case active(year: Int)

    @MainActor static func of(_ key: String, in goals: (any ReadingGoalQuerying)?, library: [Book]) -> ReminderGoal {
        guard let goals, goals.isAvailable else { return .unknown }
        guard let parsed = GoalReminderSetting.parse(key),
              let summary = goals.summary(year: parsed.year, library: library), summary.generation == parsed.generation else { return .missing }
        if summary.phase == .closed || summary.count >= summary.target { return .ended }
        return .active(year: parsed.year)
    }
}

/// One pending reminder, named by its local day. Its words are fixed: no book, number or status.
struct ReminderRequest: Equatable {
    static let prefix = "leaf.goal-reminder."
    var day: LocalDay
    var hour: Int
    var minute: Int
    var title = GoalReminder.title
    var body = GoalReminder.body
    var id: String { Self.id(for: day) }
    static func id(for day: LocalDay) -> String { prefix + day.reminderKey }
    var dateComponents: DateComponents {
        DateComponents(year: day.year, month: day.month, day: day.day, hour: hour, minute: minute)
    }
}

enum ReminderPermission: Equatable { case notAsked, denied, allowed }

/// The parts of the notification centre the reminder uses; `SystemNotificationCenter` in the app.
@MainActor protocol NotificationScheduling: AnyObject {
    /// Called when a Leaf reminder is tapped, also when the tap launched Leaf.
    var onTap: (() -> Void)? { get set }
    func permission() async -> ReminderPermission
    /// Asks for alerts only: no sound, no badge.
    func askPermission() async -> ReminderPermission
    /// Leaf's pending reminders only.
    func pending() async -> [ReminderRequest]
    func add(_ request: ReminderRequest) async throws
    func removePending(_ ids: [String])
    /// Removes Leaf's delivered reminders from Notification Centre.
    func removeDelivered() async
    #if DEBUG
    /// For the probe: one line per pending reminder, as the centre holds it.
    func probeLines() async -> [String]
    /// For the probe: how many Leaf reminders are in Notification Centre.
    func probeDelivered() async -> Int
    #endif
}

@MainActor final class GoalReminder: ObservableObject {
    nonisolated static let title = "Leaf"
    nonisolated static let body = "A little room to read."
    nonisolated static let maxPending = 7
    enum Keys {
        static let setting = "goals.reminder"
        static let lastReadDay = "goals.reminder.lastReadDay"
    }

    /// The saved setting, for one goal; nil until a reminder was first saved on this iPhone.
    @Published private(set) var setting: GoalReminderSetting?
    /// The answer to Leaf's notification request, as last read.
    @Published private(set) var permission: ReminderPermission?
    /// The goal with an incomplete queue, if any. Retrying only fills missing requests in the cycle.
    @Published private(set) var schedulingFailure: String?
    /// Counts taps on a reminder. The app opens the Library at the top each time it changes.
    @Published private(set) var taps = 0

    let center: any NotificationScheduling
    let calendar: Calendar
    private let defaults: UserDefaults
    private let now: () -> Date
    private var lastRead: LocalDay?
    private var isFront = false
    private var resumesOnForeground = true
    private var foregroundReturn: Date?
    private var running: Task<Void, Never>?
    private var again = false
    private var subscriptions: Set<AnyCancellable> = []
    private var goalChanges: AnyCancellable?
    /// What the reminder's goal is now. The app sets it from the goal store (`attach`).
    var goalState: (String) -> ReminderGoal = { _ in .unknown }

    init(center: any NotificationScheduling, defaults: UserDefaults = .standard,
         calendar: Calendar = .autoupdatingCurrent, now: @escaping () -> Date = Date.init) {
        self.center = center
        self.defaults = defaults
        self.calendar = calendar
        self.now = now
        setting = defaults.data(forKey: Keys.setting).flatMap { try? JSONDecoder().decode(GoalReminderSetting.self, from: $0) }
        lastRead = defaults.string(forKey: Keys.lastReadDay).flatMap(LocalDay.init(reminderKey:))
        if var saved = setting {
            saved.validateDays()
            if saved != setting { store(saved) }
        }
        center.onTap = { [weak self] in
            self?.taps += 1
            #if DEBUG
            // A tap that launched Leaf without the UI-test arguments is still visible to the next test launch.
            UserDefaults.standard.set((UserDefaults.standard.integer(forKey: "goals.reminder.debugTaps")) + 1, forKey: "goals.reminder.debugTaps")
            #endif
        }
        // A clock or time-zone change moves the days; requests are named by day, so nothing doubles.
        for name in [UIApplication.significantTimeChangeNotification, .NSSystemTimeZoneDidChange] {
            NotificationCenter.default.publisher(for: name).receive(on: RunLoop.main)
                .sink { [weak self] _ in self?.refresh() }.store(in: &subscriptions)
        }
        NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
            .sink { [weak self] _ in self?.enteredBackground() }.store(in: &subscriptions)
    }

    /// Reads the goal from the store, and follows its edits and merged sync results.
    func attach(goals: any ReadingGoalQuerying, library: @escaping () -> [Book]) {
        goalState = { [weak goals] key in ReminderGoal.of(key, in: goals, library: library()) }
        goalChanges = goals.changes.sink { [weak self] in self?.refresh() }
        refresh()
    }

    /// Today on the reminder's clock.
    var today: LocalDay { LocalDay(now(), calendar: calendar) }

    /// The setting for a goal: the saved one, or a new one switched off.
    func setting(for goal: String) -> GoalReminderSetting {
        if let setting, setting.goal == goal { return setting }
        return GoalReminderSetting(goal: goal)
    }

    /// Whether the reminder can still be switched on for this goal.
    func canRemind(_ goal: String) -> Bool { goalState(goal) != .ended }

    /// Saves the setting and schedules from it. Called by Save in Reading goals, never by Cancel.
    func save(_ new: GoalReminderSetting) {
        var new = new
        new.validateDays()
        if new.on {
            new.cycleStartedAt = setting?.on == true && setting?.goal == new.goal ? setting?.cycleStartedAt ?? now() : now()
        }
        guard new != setting else { return }
        // One reminder for all of Leaf: switching one goal's on replaces another's.
        if !new.on, let setting, setting.goal != new.goal { return }
        store(new)
        refresh()
    }

    /// Asks for permission if Leaf never has. True when the reminder may be switched on.
    func askToTurnOn() async -> Bool {
        var answer = await center.permission()
        if answer == .notAsked { answer = await center.askPermission() }
        permission = answer
        return answer == .allowed
    }

    func readPermission() async {
        refresh()
        await settle()
    }

    /// Reading or listening on this iPhone, at every page turn, scroll or spoken passage: today needs no reminder.
    func noteReading(at date: Date) {
        let day = LocalDay(date, calendar: calendar)
        guard day != lastRead else { return }
        lastRead = day
        defaults.set(day.reminderKey, forKey: Keys.lastReadDay)
        center.removePending([ReminderRequest.id(for: day)])
        refresh()
    }

    /// Only a return to the front may resume an exhausted cycle.
    func cameToFront() {
        guard !isFront else { refresh(); return }
        isFront = true
        if resumesOnForeground {
            resumesOnForeground = false
            foregroundReturn = now()
            Task { await center.removeDelivered() }
        }
        refresh()
    }

    /// Leaf left the front. From now on requests are only removed, never added.
    func wentToBack() { isFront = false }

    /// An inactive scene also pauses additions. Only actually leaving Leaf arms a new cycle.
    func enteredBackground() {
        wentToBack()
        resumesOnForeground = true
        foregroundReturn = nil
    }

    /// Brings the pending requests in line with the setting, the goal and today. Calls run one at a time.
    func refresh() {
        guard running == nil else { again = true; return }
        running = Task { [weak self] in
            while let self {
                self.again = false
                await self.reconcile()
                if !self.again { self.running = nil; return }
            }
        }
    }

    /// Waits for refreshes in flight; for tests.
    func settle() async {
        while let task = running { await task.value }
    }

    private func reconcile() async {
        let answer = await center.permission()
        guard !again else { return }
        permission = answer
        let state = setting.map { goalState($0.goal) }
        guard state != .unknown else { return }

        let instant = now()
        let returned = foregroundReturn
        foregroundReturn = nil
        var desired: [ReminderRequest] = []
        if var current = setting, current.on {
            if case .active(let year) = state {
                if answer == .allowed {
                    guard current.cycleStartedAt != nil || isFront else { return }
                    let start = current.cycleStartedAt ?? instant
                    var window = Self.requests(for: current, year: year, after: start, calendar: calendar, read: lastRead)
                    if isFront, let returned, window.count == Self.maxPending,
                       let last = window.last, let fire = calendar.date(from: last.dateComponents), fire <= returned {
                        current.cycleStartedAt = returned
                        window = Self.requests(for: current, year: year, after: returned, calendar: calendar, read: lastRead)
                    } else if current.cycleStartedAt == nil {
                        // One bounded window for a legacy setting, without writing a last-read day.
                        current.cycleStartedAt = start
                    }
                    if current != setting { store(current) }
                    desired = window.filter { request in
                        calendar.date(from: request.dateComponents).map { $0 > instant } ?? false
                    }
                }
            } else {
                // A later correction does not switch the reminder back on.
                current.on = false
                current.cycleStartedAt = nil
                store(current)
            }
        }
        let pending = await center.pending()
        guard !again else { return }
        // A changed request for the same day is replaced by adding it again, while Leaf is in front.
        let replaced = isFront ? Set(desired.map(\.id)) : []
        let stale = pending.filter { !desired.contains($0) && !replaced.contains($0.id) }.map(\.id)
        if !stale.isEmpty { center.removePending(stale) }
        if desired.isEmpty { schedulingFailure = nil }
        guard isFront else { return }
        let requestsToAdd = desired.filter { !pending.contains($0) }
        var addFailed = false
        for request in requestsToAdd {
            guard isFront, !again else { return }
            do {
                try await center.add(request)
                // Reading can occur while the system is accepting a request for today.
                if request.day == lastRead { center.removePending([request.id]) }
            } catch {
                addFailed = true
                if !again, pending.contains(where: { $0.id == request.id }) { center.removePending([request.id]) }
            }
        }
        let actual = requestsToAdd.isEmpty ? pending : await center.pending()
        guard isFront, !again else { return }
        schedulingFailure = addFailed || !desired.allSatisfy(actual.contains) ? setting?.goal : nil
    }

    private func store(_ new: GoalReminderSetting) {
        setting = new
        if let data = try? JSONEncoder().encode(new) { defaults.set(data, forKey: Keys.setting) }
    }

    /// All dates in the cycle, including dates that have already passed. Entries start after the
    /// last reading day or the cycle start, whichever is later, and stay within the goal's year.
    nonisolated static func requests(for setting: GoalReminderSetting, year: Int, after start: Date, calendar: Calendar,
                                     read: LocalDay?) -> [ReminderRequest] {
        guard !setting.weekdays.isEmpty else { return [] }
        var date = calendar.startOfDay(for: start)
        if let read, let readDate = read.date(in: calendar), let next = calendar.date(byAdding: .day, value: 1, to: readDate) {
            date = max(date, calendar.startOfDay(for: next))
        }
        if LocalDay(date, calendar: calendar).year < year, let first = calendar.date(from: DateComponents(year: year, month: 1, day: 1)) {
            date = first
        }
        var result: [ReminderRequest] = []
        for _ in 0..<400 where result.count < maxPending {
            let day = LocalDay(date, calendar: calendar)
            if day.year > year { break }
            if setting.weekdays.contains(calendar.component(.weekday, from: date)),
               let fire = calendar.date(from: DateComponents(year: day.year, month: day.month, day: day.day,
                                                            hour: setting.hour, minute: setting.minute)), fire > start,
               LocalDay(fire, calendar: calendar) == day {
                // A missing wall-clock time on a spring-forward day moves forward by the gap.
                let time = calendar.dateComponents([.hour, .minute], from: fire)
                result.append(ReminderRequest(day: day, hour: time.hour ?? setting.hour, minute: time.minute ?? setting.minute))
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: date) else { break }
            date = next
        }
        return result
    }
}

extension LocalDay {
    /// "2027-02-11", for the reminder's request names and its last-read day.
    var reminderKey: String { String(format: "%04d-%02d-%02d", year, month, day) }
    init?(reminderKey: String) {
        let parts = reminderKey.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        self.init(year: parts[0], month: parts[1], day: parts[2])
    }
}
