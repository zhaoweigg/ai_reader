import Combine
import Foundation
import UIKit

/// Presentation reads the history query interface. Library facts come from the
/// Library separately and are never written to the history.
@MainActor
final class ReadingStatisticsModel: ObservableObject {
    let objectWillChange = ObservableObjectPublisher()
    let history: any ReadingHistoryQuerying
    private var subscription: AnyCancellable?
    private let rule = HistoryRule()

    init(history: any ReadingHistoryQuerying) {
        self.history = history
        subscription = history.changes.sink { [weak self] in self?.objectWillChange.send() }
    }

    var week: WeekSummary { history.week(containing: history.today, rule: rule) }
    var askLeaf: AskLeafWeek { history.askLeaf(weekContaining: history.today) }
    var receipt: HistoryReceipt { history.receipt(rule: rule) }

    func libraryFacts(_ books: [Book], during days: [DayMinutes]) -> HistoryLibraryFacts {
        let calendar = history.calendar
        guard let first = days.first?.day.date(in: calendar),
              let last = days.last?.day.date(in: calendar),
              let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: last)) else {
            return HistoryLibraryFacts()
        }
        let start = calendar.startOfDay(for: first)
        var facts = HistoryLibraryFacts()
        for book in books {
            if let finished = book.finishedAt, start <= finished, finished < end { facts.finished += 1 }
            for highlight in book.annotations where start <= highlight.createdAt && highlight.createdAt < end {
                facts.highlights += 1
                if highlight.hasNote { facts.notes += 1 }
            }
        }
        return facts
    }
}

struct HistoryLibraryFacts {
    var highlights = 0
    var notes = 0
    var finished = 0
}

enum ReadingHistoryWording {
    static func duration(minutes: Int) -> String {
        let hours = minutes / 60
        let remainder = minutes % 60
        if hours == 0 { return String(localized: "\(remainder) min") }
        if remainder == 0 { return String(localized: "\(hours) h") }
        return String(localized: "\(hours) h \(remainder) min")
    }

    static func activeDays(_ count: Int, outOf total: Int? = nil) -> String {
        if let total { return String(localized: "on \(count) of \(total) days") }
        return count == 1 ? String(localized: "on 1 day") : String(localized: "on \(count) days")
    }

    static func questions(_ count: Int) -> String {
        count == 1 ? String(localized: "1 question") : String(localized: "\(count) questions")
    }

    static func recaps(_ count: Int) -> String {
        count == 1 ? String(localized: "1 recap") : String(localized: "\(count) recaps")
    }

    static func books(_ count: Int) -> String {
        count == 1 ? String(localized: "1 book") : String(localized: "\(count) books")
    }

    static func highlights(_ count: Int) -> String {
        count == 1 ? String(localized: "1 highlight") : String(localized: "\(count) highlights")
    }

    static func asked(_ count: Int) -> String {
        count == 1 ? String(localized: "Asked Leaf once") : String(localized: "Asked Leaf \(count) times")
    }

    static func modes(read: Int, listened: Int) -> String {
        [
            read > 0 ? mode(.read, minutes: read) : nil,
            listened > 0 ? mode(.listened, minutes: listened) : nil
        ].compactMap { $0 }.joined(separator: " · ")
    }

    static func mode(_ mode: HistoryMode, minutes: Int) -> String {
        let time = duration(minutes: minutes)
        return mode == .read ? String(localized: "Read \(time)") : String(localized: "Listened \(time)")
    }

    static var device: String { device(UIDevice.current.userInterfaceIdiom) }

    static func device(_ idiom: UIUserInterfaceIdiom) -> String {
        switch idiom {
        case .phone: String(localized: "this iPhone")
        case .pad: String(localized: "this iPad")
        default: String(localized: "this device")
        }
    }

    static func receipt(_ receipt: HistoryReceipt, calendar: Calendar = .current) -> String {
        var parts: [String] = []
        if let since = receipt.since {
            let recorded = date(since, calendar: calendar, template: "d MMM")
            parts.append(String(localized: "Since \(recorded)"))
        }
        parts.append(duration(minutes: receipt.minutes))
        if receipt.questions > 0 { parts.append(questions(receipt.questions)) }
        return parts.joined(separator: " · ")
    }

    static func tokens(_ count: Int?) -> String {
        guard let count else { return String(localized: "Not reported") }
        return count.formatted(.number.notation(.compactName))
    }

    static func date(_ day: LocalDay, calendar: Calendar, template: String) -> String {
        guard let date = day.date(in: calendar) else { return "" }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        if formatter.locale.language.languageCode?.identifier == "en" {
            formatter.dateFormat = template
        } else {
            formatter.setLocalizedDateFormatFromTemplate(template)
        }
        return formatter.string(from: date)
    }

    static func week(_ days: [DayMinutes], calendar: Calendar) -> String {
        guard let first = days.first?.day, let last = days.last?.day else { return "" }
        if Locale.current.language.languageCode?.identifier == "en" {
            if first.year == last.year, first.month == last.month {
                return "\(first.day)–" + date(last, calendar: calendar, template: "d MMM yyyy")
            }
            let start = date(first, calendar: calendar, template: first.year == last.year ? "d MMM" : "d MMM yyyy")
            return start + " – " + date(last, calendar: calendar, template: "d MMM yyyy")
        }
        guard let start = first.date(in: calendar), let end = last.date(in: calendar) else { return "" }
        let formatter = DateIntervalFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateTemplate = "dMMMy"
        return formatter.string(from: start, to: end)
    }

    static func questionDays(_ days: [DayMinutes], calendar: Calendar) -> String {
        days.filter { $0.questions > 0 }.map {
            "\(date($0.day, calendar: calendar, template: "EEE")) \($0.questions)"
        }.joined(separator: " · ")
    }

    static func dayID(_ day: LocalDay) -> String { "\(day.year)-\(day.month)-\(day.day)" }
}
