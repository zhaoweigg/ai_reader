import Foundation

/// The three words a finish date uses to say how it is going, shared with reading goals.
enum PaceWord { case ahead, onTrack, behind }

/// A finish date shares what is left of the book over the days left, today and the date
/// included. It needs no reading speed. Days are calendar days (`PortionDay`), with no clock time.
enum PortionShare {
    /// The last page of today's share, from 1. `firstUnread` is from 1. ceil(pages left / days left).
    static func pdfThroughPage(firstUnread: Int, pageCount: Int, daysLeft: Int) -> Int {
        guard pageCount > 0 else { return 0 }
        let first = min(max(1, firstUnread), pageCount)
        let left = pageCount - first + 1
        let days = max(1, daysLeft)
        let share = (left + days - 1) / days
        return min(pageCount, first - 1 + share)
    }

    /// The book fraction today's share runs to. With one day left it is 1.
    static func targetProgress(reached: Double, daysLeft: Int) -> Double {
        let reached = min(1, max(0, reached.isFinite ? reached : 0))
        guard daysLeft > 1 else { return 1 }
        return min(1, reached + (1 - reached) / Double(daysLeft))
    }

    /// `leftAtStart` and `readSinceStart` are pages for a PDF and book fraction for flowing text.
    /// `planDays` counts the start day and the date; `daysElapsed` counts whole days through yesterday.
    ///
    /// Against an even pace from where the book stood when the plan was set: within one full
    /// day's share of it is On track.
    static func pace(leftAtStart: Double, readSinceStart: Double, planDays: Int, daysElapsed: Int) -> PaceWord {
        guard planDays > 0, leftAtStart > 0 else { return .onTrack }
        let share = leftAtStart / Double(planDays)
        let delta = readSinceStart - share * Double(max(0, daysElapsed))
        // Fractions of a book are not exact: a share read exactly is a share.
        let tolerance = share * 1e-9
        if delta >= share - tolerance { return .ahead }
        if delta <= -share + tolerance { return .behind }
        return .onTrack
    }

    // MARK: Days

    /// Days left for a date plan, today and the date included. Zero once the date has passed.
    static func daysLeft(today: PortionDay, finishBy: PortionDay) -> Int {
        max(0, today.days(to: finishBy) + 1)
    }

    /// The days a plan spans, its start day and the date included.
    static func planDays(startDay: PortionDay, finishBy: PortionDay) -> Int {
        max(1, startDay.days(to: finishBy) + 1)
    }

    /// Whole days from the start day through yesterday: the days the pace is judged on.
    static func daysElapsed(startDay: PortionDay, today: PortionDay) -> Int {
        max(0, startDay.days(to: today))
    }
}
