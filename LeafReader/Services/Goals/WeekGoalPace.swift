import Foundation

struct WeekGoalPace: Equatable {
    let met: Bool
    let word: PaceWord?
    let yesterdaySeconds: Double?
    let behindMinutes: Int
    let daysLeft: Int

    /// The marks are calculated without rounding. Callers use the same whole-minute totals
    /// as This week and convert them to seconds before comparing them to the marks.
    static func evaluate(goal: WeekGoal, days: [LocalDay], recordingDays: [LocalDay],
                         today: LocalDay, recordedSeconds: [LocalDay: Double],
                         showPace: Bool = true) -> Self? {
        guard days.contains(today) else { return nil }
        let target = Double(goal.minutes) * 60
        let total = days.reduce(0.0) { $0 + recordedSeconds[$1, default: 0] }
        let daysLeft = days.count { $0 >= today }
        let met = total >= target
        let eligible = days.filter { $0 >= goal.started && recordingDays.contains($0) }
        guard showPace, !met, let first = eligible.first, first <= today else {
            return Self(met: met, word: nil, yesterdaySeconds: nil, behindMinutes: 0, daysLeft: daysLeft)
        }

        let baseline = days.reduce(0.0) { sum, day in
            day < first ? sum + recordedSeconds[day, default: 0] : sum
        }
        let completed = eligible.count { $0 < today }
        let throughToday = eligible.count { $0 <= today }
        let yesterday = baseline + (target - baseline) * Double(completed) / Double(eligible.count)
        let todayMark = baseline + (target - baseline) * Double(throughToday) / Double(eligible.count)
        let word: PaceWord = total >= todayMark ? .ahead : total >= yesterday ? .onTrack : .behind
        let behind = Int(ceil(max(0, yesterday - total) / 60))
        return Self(met: false, word: word, yesterdaySeconds: yesterday, behindMinutes: behind, daysLeft: daysLeft)
    }
}
