import Foundation

struct BooksPace: Equatable {
    var met: Bool
    var word: PaceWord?
    var even: Double
    var wholeBooksApart: Int
    var toGo: Int
    var daysLeft: Int
    var halfWeeksEach: Double?
}

enum GoalPace {
    static func books(_ summary: BooksGoalSummary, today: LocalDay, calendar: Calendar) -> BooksPace {
        let target = summary.target
        let count = summary.count
        let toGo = max(0, target - count)
        var pace = BooksPace(met: toGo == 0, word: nil, even: 0, wholeBooksApart: 0,
                            toGo: toGo, daysLeft: 0, halfWeeksEach: nil)
        let first = LocalDay(year: summary.year, month: 1, day: 1)
        let end = LocalDay(year: summary.year + 1, month: 1, day: 1)
        guard summary.phase == .open,
              let startDate = max(first, summary.paceStart).date(in: calendar),
              let endDate = end.date(in: calendar),
              let todayDate = today.date(in: calendar) else { return pace }

        let duration = max(1, calendar.dateComponents([.day], from: startDate, to: endDate).day ?? 0)
        let elapsed = max(0, min(duration, calendar.dateComponents([.day], from: startDate, to: todayDate).day ?? 0))
        pace.daysLeft = max(0, calendar.dateComponents([.day], from: todayDate, to: endDate).day ?? 0)
        let baseline = summary.countedBeforeStart
        // Compare in whole book-days to keep the one-book boundary exact.
        let expected = baseline * duration + (target - baseline) * elapsed
        let difference = count * duration - expected
        pace.even = Double(expected) / Double(duration)
        guard !pace.met else { return pace }
        pace.word = difference >= duration ? .ahead : difference <= -duration ? .behind : .onTrack
        pace.wholeBooksApart = abs(difference) / duration
        let daysPerBook = Double(pace.daysLeft) / Double(toGo)
        if daysPerBook >= 7 {
            pace.halfWeeksEach = (daysPerBook / 3.5).rounded() / 2
        }
        return pace
    }
}
