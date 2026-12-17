import Foundation

/// Reading statistics' counting rule, applied to stored records. It stores nothing and
/// changes no record, so a different `HistoryRule` gives different totals from the same history.
///
/// - A listened span shows its `seconds`.
/// - A read span shows its `seconds`, less the part of each quiet interval over the page cap,
///   less the seconds with Ask Leaf open, plus the last page.
/// - A cell is the shown seconds of one book, one mode and one day, rounded to the nearest
///   minute. Every other number is a sum of cells, so days, books and modes always agree.
enum HistoryCounting {
    /// One book, one mode, one day.
    struct Cell: Hashable {
        var book: String
        var mode: HistoryMode
        var day: LocalDay
    }

    /// Built-in tools that search the book or read a passage of it.
    static let bookTools: Set<String> = ["search_book", "read_passage"]
    /// The page cap actually used: never below two minutes, since shorter page times are
    /// not stored one by one.
    static func cap(_ rule: HistoryRule) -> Double { max(120, rule.pageCapSeconds) }

    /// The seconds a span shows under the rule, never below zero.
    static func shownSeconds(_ span: ReadingSpan, rule: HistoryRule) -> Double {
        switch span.mode {
        case .listened:
            return max(0, finite(span.seconds))
        case .read:
            let cap = cap(rule)
            let overCap = span.quiet.reduce(0.0) { $0 + max(0, finite($1.length) - cap) }
            let shown = finite(span.seconds) - overCap - max(0, finite(span.askLeafSeconds)) + lastPageSeconds(span, rule: rule)
            return max(0, shown)
        }
    }

    /// What the page open at the end of a read span earns: the smallest of its visible
    /// seconds, the cap and the sitting's middle page time. Only when the reader closed the
    /// book or left Leaf after at least `lastPageMinimumTurns` turns in the sitting. Without a
    /// middle page time there is nothing to bound it by, so it earns nothing.
    static func lastPageSeconds(_ span: ReadingSpan, rule: HistoryRule) -> Double {
        guard span.mode == .read, span.end == .closed || span.end == .background,
              let page = span.lastPage, page.sittingTurns >= rule.lastPageMinimumTurns,
              let median = page.medianPageSeconds else { return 0 }
        return max(0, min(finite(page.visibleSeconds), cap(rule), finite(median)))
    }

    /// Whole minutes in each cell, rounded to the nearest minute.
    static func cells(_ spans: some Sequence<ReadingSpan>, rule: HistoryRule) -> [Cell: Int] {
        var seconds: [Cell: Double] = [:]
        for span in spans {
            seconds[Cell(book: span.book, mode: span.mode, day: span.day), default: 0] += shownSeconds(span, rule: rule)
        }
        return seconds.mapValues { Int(($0 / 60).rounded()) }
    }

    /// The seven days of the week that contains `day`, in order, starting on the calendar's
    /// first weekday.
    static func week(containing day: LocalDay, calendar: Calendar) -> [LocalDay] {
        guard let noon = day.date(in: calendar) else { return [] }
        let weekday = calendar.component(.weekday, from: noon)
        let back = (weekday - calendar.firstWeekday + 7) % 7
        return (0..<7).compactMap { index in
            calendar.date(byAdding: .day, value: index - back, to: noon).map { LocalDay($0, calendar: calendar) }
        }
    }

    /// True when the final attempt searched the book or read a passage of it.
    static func searchedOrRead(_ record: QuestionRecord) -> Bool {
        record.tools.contains { bookTools.contains($0.key) && $0.value > 0 }
    }

    private static func finite(_ value: Double) -> Double { value.isFinite ? value : 0 }
}
