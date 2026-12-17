import Foundation

enum GoalWording {
    static func tile(_ goal: BooksGoalSummary, pace: PaceWord?, bundle: Bundle = .main) -> String {
        if goal.count > goal.target {
            return String(format: localized("Books · %d this year", bundle), goal.count)
        }
        let count = String(format: localized("Books · %d of %d", bundle), goal.count, goal.target)
        return withPace(count, goal.count < goal.target ? pace : nil, bundle: bundle)
    }

    static func offer(year: Int, bundle: Bundle = .main) -> String {
        String(format: localized("Set a goal for %d", bundle), year)
    }

    static func line(_ goal: BooksGoalSummary, pace: PaceWord?, bundle: Bundle = .main) -> String {
        switch goal.phase {
        case .upcoming:
            String(format: localized(goal.target == 1 ? "%d book in %d · Starts 1 Jan" : "%d books in %d · Starts 1 Jan", bundle),
                   goal.target, goal.year)
        case .closed:
            String(format: localized(goal.count == 1 ? "%d book in %d" : "%d books in %d", bundle),
                   goal.count, goal.year)
        case .open where goal.count > goal.target:
            String(format: localized("%d books in %d · goal was %d", bundle), goal.count, goal.year, goal.target)
        case .open where goal.count == goal.target:
            String(format: localized(goal.target == 1 ? "%d of %d book in %d · Goal met" : "%d of %d books in %d · Goal met", bundle),
                   goal.count, goal.target, goal.year)
        case .open:
            withPace(String(format: localized(goal.target == 1 ? "%d of %d book in %d" : "%d of %d books in %d", bundle),
                                  goal.count, goal.target, goal.year),
                     pace, bundle: bundle)
        }
    }

    static func closedTarget(_ goal: BooksGoalSummary, bundle: Bundle = .main) -> String {
        String(format: localized("Your goal was %d", bundle), goal.target)
    }

    static func paceDetail(_ pace: BooksPace) -> String? {
        switch pace.word {
        case .ahead: "\(pace.wholeBooksApart) ahead of an even pace"
        case .behind: "\(pace.wholeBooksApart) behind an even pace"
        case .onTrack: "On track"
        case nil: nil
        }
    }

    static func wayForward(_ pace: BooksPace) -> String? {
        guard pace.toGo > 0, pace.daysLeft > 0 else { return nil }
        guard let weeks = pace.halfWeeksEach else {
            return "\(pace.toGo) to go · \(pace.daysLeft) \(pace.daysLeft == 1 ? "day" : "days") left"
        }
        let whole = Int(weeks)
        let half = weeks == Double(whole) ? "" : "½"
        return "\(pace.toGo) to go · about one every \(whole)\(half) \(weeks == 1 ? "week" : "weeks")"
    }

    static func date(_ day: LocalDay, calendar: Calendar, long: Bool = false) -> String {
        guard let instant = day.date(in: calendar) else { return "" }
        return instant.formatted(Date.FormatStyle(locale: .autoupdatingCurrent, calendar: calendar, timeZone: calendar.timeZone)
            .day().month(long ? .wide : .abbreviated))
    }

    static func tileAccessibility(_ goal: BooksGoalSummary, pace: PaceWord?, bundle: Bundle = .main) -> String {
        let count = goal.count > goal.target
            ? String(format: localized("Books this year, %d", bundle), goal.count)
            : String(format: localized("Books this year, %d of %d", bundle), goal.count, goal.target)
        let status: String
        switch goal.count < goal.target ? pace : nil {
        case .ahead: status = localized("ahead of pace", bundle)
        case .onTrack: status = localized("on track", bundle)
        case .behind: status = localized("behind pace", bundle)
        case nil: status = ""
        }
        return if status.isEmpty {
            String(format: localized("%@. Show counted books.", bundle), count)
        } else {
            String(format: localized("%@, %@. Show counted books.", bundle), count, status)
        }
    }

    static func word(_ pace: PaceWord, bundle: Bundle = .main) -> String {
        switch pace {
        case .ahead: localized("Ahead", bundle)
        case .onTrack: localized("On track", bundle)
        case .behind: localized("Behind", bundle)
        }
    }

    static func withPace(_ count: String, _ pace: PaceWord?, bundle: Bundle = .main) -> String {
        guard let pace else { return count }
        return "\(count) · \(word(pace, bundle: bundle))"
    }

    static func localized(_ key: String, _ bundle: Bundle) -> String {
        bundle.localizedString(forKey: key, value: nil, table: nil)
    }
}
