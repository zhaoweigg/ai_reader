import Combine
import Foundation
import UIKit

// Set reading goal: the reminder. One optional, silent notification on the chosen days that never says
// how the goal is going. It is on this iPhone only and belongs to one goal (`year#generation`).
//
// At most seven are pending, one per chosen day, and they are only ever added while Leaf is in front.
// So after seven scheduled days without opening Leaf nothing more arrives, with no background work,
// and opening Leaf resumes at the next chosen time with no catch-up. Reading removes the day's
// request; meeting the goal, erasing it or the year ending removes them all and turns the reminder off.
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
    /// The goal store cannot say (none yet, or a newer Leaf wrote its file): change nothing, add nothing.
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
    /// Counts taps on a reminder. The app opens the Library at the top each time it changes.
    @Published private(set) var taps = 0

    let center: any NotificationScheduling
    let calendar: Calendar
    private let defaults: UserDefaults
    private let now: () -> Date
    private var lastRead: LocalDay?
    private var isFront = false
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
        new.weekdays = Array(Set(new.weekdays.filter { (1...7).contains($0) })).sorted()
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

    func readPermission() async { permission = await center.permission() }

    /// Reading or listening on this iPhone, at every page turn, scroll or spoken passage: today needs no reminder.
    func noteReading(at date: Date) {
        let day = LocalDay(date, calendar: calendar)
        guard day != lastRead else { return }
        lastRead = day
        defaults.set(day.reminderKey, forKey: Keys.lastReadDay)
        center.removePending([ReminderRequest.id(for: day)])
    }

    /// Leaf came to the front: clear what was delivered, then fill the next seven chosen days.
    func cameToFront() {
        isFront = true
        Task {
            await center.removeDelivered()
            await readPermission()
        }
        refresh()
    }

    /// Leaf left the front. From now on requests are only removed, never added.
    func wentToBack() { isFront = false }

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
        var desired: [ReminderRequest] = []
        if var current = setting, current.on {
            switch goalState(current.goal) {
            case .missing, .ended:
                // It ends with what it serves, and a later correction does not switch it back on.
                current.on = false
                store(current)
            case .unknown:
                break
            case .active(let year):
                desired = Self.requests(for: current, year: year, from: now(), calendar: calendar, read: lastRead)
            }
        }
        let pending = await center.pending()
        // A changed request for the same day is replaced by adding it again, while Leaf is in front.
        let replaced = isFront ? Set(desired.map(\.id)) : []
        let stale = pending.filter { !desired.contains($0) && !replaced.contains($0.id) }.map(\.id)
        if !stale.isEmpty { center.removePending(stale) }
        guard isFront else { return }
        for request in desired where !pending.contains(request) { try? await center.add(request) }
    }

    private func store(_ new: GoalReminderSetting) {
        setting = new
        if let data = try? JSONEncoder().encode(new) { defaults.set(data, forKey: Keys.setting) }
    }

    /// The next chosen days inside the goal's year, at most seven, from now on. Nothing before
    /// 1 January of the goal's year, nothing after 31 December, none today once read or once past the time.
    nonisolated static func requests(for setting: GoalReminderSetting, year: Int, from now: Date, calendar: Calendar,
                                     read: LocalDay?) -> [ReminderRequest] {
        guard !setting.weekdays.isEmpty else { return [] }
        var date = calendar.startOfDay(for: now)
        if LocalDay(date, calendar: calendar).year < year, let first = calendar.date(from: DateComponents(year: year, month: 1, day: 1)) {
            date = first
        }
        var result: [ReminderRequest] = []
        for _ in 0..<400 where result.count < maxPending {
            let day = LocalDay(date, calendar: calendar)
            if day.year > year { break }
            if setting.weekdays.contains(calendar.component(.weekday, from: date)), day != read,
               let fire = calendar.date(from: DateComponents(year: day.year, month: day.month, day: day.day,
                                                            hour: setting.hour, minute: setting.minute)), fire > now {
                result.append(ReminderRequest(day: day, hour: setting.hour, minute: setting.minute))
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
