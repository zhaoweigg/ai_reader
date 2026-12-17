import Foundation

struct WeekGoal: Codable, Equatable {
    static let defaultsKey = "goals.weekly"
    static let minutesRange = 1...(Int.max / 60)

    var minutes: Int
    var started: LocalDay

    static func load(_ data: Data?) -> WeekGoal? {
        guard let data, let goal = try? JSONDecoder().decode(Self.self, from: data),
              minutesRange.contains(goal.minutes) else { return nil }
        return goal
    }

    static func save(minutes: Int, editing current: WeekGoal?, today: LocalDay) -> Data? {
        guard minutesRange.contains(minutes) else { return nil }
        return try? JSONEncoder().encode(Self(minutes: minutes, started: current?.started ?? today))
    }
}
