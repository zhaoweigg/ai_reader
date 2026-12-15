import Combine
import Foundation

// Today's portion, Finish by: a date plan shares what is left of the book over the days
// left, today and the date included, and works today's share out each day the book is
// opened, from the place reading reached. Nothing here reads book text or a reading speed:
// flowing books share the remaining book fraction and find the next paragraph or
// chapter end. PDF shares count whole file pages.

/// The engine call a date plan places its stop with (contract 2.2, `ReaderModel+Portion`).
@MainActor protocol PortionPlanEngine: AnyObject {
    /// The first paragraph or chapter end at or after `atProgress`, never before `notBefore`,
    /// and whether it is the end of the book. Nil: not matched in this copy. Cancelling the
    /// calling task stops the walk.
    func portionTarget(atProgress progress: Double, notBefore: PortionPlace) async throws -> (place: PortionPlace, toEnd: Bool)?
}

extension ReaderModel: PortionPlanEngine {}

/// What a date plan says today, worked out from the stored record and the calendar day alone.
struct PortionPlanStatus: Equatable {
    var finishBy: PortionDay
    /// Today and the date included. Zero once the date has passed.
    var daysLeft: Int
    /// The book fraction or number of PDF pages left from the reading place.
    var left: Double
    /// Ahead, On track or Behind, through yesterday. Nil while hidden by Show pace, and once the date has passed.
    var pace: PaceWord?
    /// The fraction or number of pages in today's share from the plan.
    var todayShare: Double?
    /// The even share when the plan was set.
    var startShare: Double

    var countsPages = false

    var hasPassed: Bool { daysLeft == 0 }

    var leftLabel: String {
        if countsPages {
            let pages = Int(left)
            return pages == 1 ? "1 page" : "\(pages) pages"
        }
        return "\(100 - ReadingStatus.wholePercent(1 - left))%"
    }

    var numbers: String {
        guard !hasPassed else { return "\(leftLabel) left" }
        var text = "\(leftLabel) · \(daysLeft) day\(daysLeft == 1 ? "" : "s")."
        if let todayShare {
            let today = countsPages ? Int(todayShare) : Self.sharePercent(todayShare)
            let start = countsPages ? Int(startShare) : Self.sharePercent(startShare)
            let suffix = countsPages ? "" : "%"
            let todayLabel = countsPages ? (today == 1 ? "1 page" : "\(today) pages") : "\(today)%"
            let change = today > start ? "up from \(start)\(suffix)" : today < start ? "down from \(start)\(suffix)" : "the same as"
            text += " \(todayLabel) today, \(change) at the start."
        }
        return text
    }

    /// A share in whole percent, never shown as nothing.
    static func sharePercent(_ share: Double) -> Int { max(1, Int((max(0, share) * 100).rounded())) }
}

/// A date plan's arithmetic over the stored record: no engine, no store, no clock.
enum PortionDatePlan {
    /// Where the next share starts: the latest place reached by reading, else where the plan started.
    static func readingPlace(_ record: PortionRecord) -> PortionPlace? {
        guard let plan = record.plan, plan.amount.isDatePlan else { return nil }
        return record.reached ?? plan.start
    }

    /// The plan's status today. Nil without a date plan.
    static func status(_ record: PortionRecord, today: PortionDay, showsPace: Bool, pdfPageCount: Int? = nil) -> PortionPlanStatus? {
        guard let plan = record.plan, case .finishBy(let finishBy) = plan.amount, let place = readingPlace(record) else { return nil }
        let daysLeft = PortionShare.daysLeft(today: today, finishBy: finishBy)
        let planDays = PortionShare.planDays(startDay: plan.startDay, finishBy: finishBy)
        func position(_ place: PortionPlace) -> Double? {
            if let pdfPageCount { return PDFPortionPages.index(of: place, pageCount: pdfPageCount).map(Double.init) }
            return place.progress
        }
        guard let first = position(plan.start), let reached = position(place) else { return nil }
        let end = pdfPageCount.map(Double.init) ?? 1
        let leftAtStart = max(0, end - first)
        let startShare = pdfPageCount.map { count in
            Double(PortionShare.pdfThroughPage(firstUnread: Int(first) + 1, pageCount: count, daysLeft: planDays)) - first
        } ?? leftAtStart / Double(planDays)
        var status = PortionPlanStatus(finishBy: finishBy, daysLeft: daysLeft, left: max(0, end - reached), pace: nil,
                                       todayShare: nil, startShare: startShare, countsPages: pdfPageCount != nil)
        if let portion = record.today, portion.day == today, portion.basis == .plan, portion.planID == plan.id,
           let start = position(portion.from), let stop = position(portion.stop) {
            // Both the first unread page and the stop page belong to this share.
            status.todayShare = max(0, stop - start + (pdfPageCount == nil ? 0 : 1))
        }
        if showsPace, daysLeft > 0 {
            // Today's reading does not affect pace until tomorrow.
            let base = baseline(record, today: today).flatMap(position) ?? reached
            status.pace = PortionShare.pace(leftAtStart: leftAtStart, readSinceStart: base - first,
                                            planDays: planDays, daysElapsed: PortionShare.daysElapsed(startDay: plan.startDay, today: today))
        }
        return status
    }

    /// Where reading stood at the start of today, when today's stop tells: a daily share and
    /// Just for today both start there. "Another" starts at the last stop, after today's reading.
    private static func baseline(_ record: PortionRecord, today: PortionDay) -> PortionPlace? {
        guard let portion = record.today, portion.day == today, portion.planID == record.plan?.id,
              portion.basis != .another else { return nil }
        return portion.from
    }

    /// The share to place today: from the reading place to the fraction `PortionShare` gives.
    /// Nil once the date has passed, or without a date plan.
    static func share(_ record: PortionRecord, today: PortionDay) -> (from: PortionPlace, target: Double, lastDay: Bool)? {
        guard let plan = record.plan, case .finishBy(let finishBy) = plan.amount, let from = readingPlace(record) else { return nil }
        let daysLeft = PortionShare.daysLeft(today: today, finishBy: finishBy)
        guard daysLeft > 0 else { return nil }
        return (from, PortionShare.targetProgress(reached: from.progress, daysLeft: daysLeft), daysLeft == 1)
    }

    /// "Finish by 18 Dec stays set. Tomorrow adjusts." Said over Just for today.
    static func justForTodayNote(_ finishBy: PortionDay) -> String {
        "Finish by \(finishBy.shortLabel) stays set. Tomorrow adjusts."
    }

}

/// Works out a date plan's stop for today, when the book opens on a new day, after a
/// confirmed change of date, and on Refresh. One per open book.
@MainActor final class PortionDayPlanner: ObservableObject {
    enum Phase: Equatable {
        /// Nothing running: today's stop is stored, or there is none to work out.
        case idle
        /// Walking to today's stop: the sheet shows a progress row with Cancel.
        case placing
        /// The walk was cancelled: yesterday's stop is left as it was.
        case cancelled
        /// The share could not be placed in this copy: the line offers Retry.
        case unmatched
        /// The date has passed with the book unfinished: Choose a new date, or End plan.
        case datePassed
    }

    @Published private(set) var phase: Phase = .idle
    /// The day the book was opened on. A sitting that runs past midnight stays on it until the book closes.
    private(set) var sittingDay: PortionDay?

    let store: ReadingPortionStore
    let fingerprint: String
    weak var engine: PortionPlanEngine?
    private let pdfPageCount: Int?
    private let clock: () -> (now: Date, today: PortionDay, zone: TimeZone)
    private var walk: Task<PortionPreview?, Error>?
    private var generation = 0

    init(store: ReadingPortionStore, fingerprint: String, engine: PortionPlanEngine?, pdfPageCount: Int? = nil,
         clock: @escaping () -> (now: Date, today: PortionDay, zone: TimeZone) = { (PortionClock.now, PortionClock.today, PortionClock.timeZone) }) {
        self.store = store; self.fingerprint = fingerprint; self.engine = engine; self.clock = clock
        self.pdfPageCount = pdfPageCount
    }

    var record: PortionRecord? { store.record(fingerprint) }
    var isDatePlan: Bool { record?.plan?.amount.isDatePlan == true }

    /// Today, as this sitting counts it.
    private var today: PortionDay { sittingDay ?? clock().today }

    /// The plan's status for the sheet.
    func status(showsPace: Bool = PortionSettings.showsPace(.standard)) -> PortionPlanStatus? {
        record.flatMap { PortionDatePlan.status($0, today: today, showsPace: showsPace, pdfPageCount: pdfPageCount) }
    }

    /// What the line says while the share is not placed: Retry when it could not be, and
    /// the old stop's day, offering Refresh, after a cancelled walk.
    var phaseLine: PortionLine? {
        guard isDatePlan else { return nil }
        switch phase {
        case .unmatched: return .unmatched
        case .cancelled:
            guard let old = record?.today, old.day < today else { return nil }
            return .markedFor(old.day)
        case .idle, .placing, .datePassed: return nil
        }
    }

    /// Retry or Refresh on the line works the share out again after a failed or cancelled walk.
    var needsPlacing: Bool { isDatePlan && (phase == .unmatched || phase == .cancelled) }

    // MARK: Opening the book

    /// Called once when the book opens, never during a sitting: one that runs past midnight
    /// keeps its mark. A date plan with no stop for today gets one worked out.
    @discardableResult
    func open() async -> ReadingPortionStore.Opening {
        let (now, today, _) = clock()
        let opening = store.beginDay(fingerprint, today: today, at: now)
        await opened(opening)
        return opening
    }

    /// The book opened and the store began the day (`ReadingPortionStore.beginDay`).
    func opened(_ opening: ReadingPortionStore.Opening) async {
        sittingDay = clock().today
        if opening == .newDay { await place() } else { phase = datePassed ? .datePassed : .idle }
    }

    /// Marked after midnight in this sitting: the sitting moves to the mark's day (`ReaderPortion.noteMarked`).
    func moveSitting(to day: PortionDay) {
        guard let sittingDay, day > sittingDay else { return }
        self.sittingDay = day
    }

    private var datePassed: Bool {
        guard let plan = record?.plan, case .finishBy(let day) = plan.amount else { return false }
        return PortionShare.daysLeft(today: today, finishBy: day) == 0
    }

    /// Works today's share out from the reading place and saves it as today's stop. The last
    /// day runs to the end of the book. Cancelling leaves the stop that was there.
    func place() async {
        walk?.cancel()
        generation += 1
        let mine = generation
        guard let record, let plan = record.plan, plan.amount.isDatePlan else { phase = .idle; return }
        let today = self.today
        guard let share = PortionDatePlan.share(record, today: today) else { phase = .datePassed; return }
        let engine = self.engine, pageCount = self.pdfPageCount
        guard engine != nil || pageCount != nil else { phase = .unmatched; return }
        phase = .placing
        let task = Task<PortionPreview?, Error> { @MainActor in
            if let pageCount {
                guard let first = PDFPortionPages.index(of: share.from, pageCount: pageCount) else { return nil }
                return try PDFPortionPages.preview(plan.amount, start: .readingPlace, first: first, pageCount: pageCount, today: today)
            }
            guard let found = try await engine?.portionTarget(atProgress: share.target, notBefore: share.from) else { return nil }
            let toEnd = share.lastDay || found.toEnd
            return PortionPreview(amount: plan.amount, startKind: .readingPlace, from: share.from, stop: found.place, toEnd: toEnd,
                                  aboutMinutes: nil, endsAt: toEnd ? "the end of the book" : "the end of a paragraph")
        }
        walk = task
        let found: PortionPreview?
        do { found = try await task.value } catch {
            guard mine == generation else { return }
            phase = error is CancellationError || task.isCancelled ? .cancelled : .unmatched
            return
        }
        guard mine == generation else { return }
        walk = nil
        guard !task.isCancelled else { phase = .cancelled; return }
        guard let preview = found else { phase = .unmatched; return }
        // The walk took time: a plan edited, ended or synced meanwhile, or a stop made by hand
        // for today, wins over this refresh.
        guard let current = self.record, let currentPlan = current.plan, currentPlan.id == plan.id,
              currentPlan.revision == plan.revision,
              !(current.today.map { $0.day >= today && $0.planRevision == plan.revision && $0.planID == plan.id } ?? false) else {
            phase = .idle
            return
        }
        let (now, _, zone) = clock()
        do {
            try store.mark(fingerprint, preview: preview, basis: .plan, day: today, timeZone: zone, at: now)
            phase = .idle
        } catch { phase = .unmatched }
    }

    /// Cancel on the progress row: the walk stops and the stop that was there stays.
    func cancel() {
        guard phase == .placing else { return }
        walk?.cancel()
        generation += 1
        walk = nil
        phase = .cancelled
    }

    /// Retry after an unmatched or cancelled walk.
    func retry() async { await place() }

    // MARK: Changes made by hand

    /// Changing the date, or asking for a fresh portion, replaces a stop already marked for
    /// today only after the reader confirms.
    var replacingNeedsConfirmation: Bool {
        guard let portion = record?.today else { return false }
        return portion.day >= today
    }

    /// A new finish date, after any confirmation: the plan keeps its start day and place, and
    /// today's stop is worked out again from the reading place.
    func changeDate(to day: PortionDay) async throws {
        try store.changeFinishDate(fingerprint, to: day, at: clock().now)
        await place()
    }

    /// Just for today over a date plan: a chosen amount in place of today's share. The plan, its day
    /// count and the on-track comparison stay; tomorrow works out the share again.
    @discardableResult
    func markJustForToday(_ preview: PortionPreview) throws -> TodaysPortion {
        guard isDatePlan else { throw PortionStoreError.noPlan }
        let (now, _, zone) = clock()
        walk?.cancel(); generation += 1; walk = nil
        let portion = try store.mark(fingerprint, preview: preview, basis: .justForToday, day: today, timeZone: zone, at: now)
        phase = .idle
        return portion
    }
}

// MARK: The reader

extension ReaderModel {
    /// The Finish by preview: what is left from `from`, shared over the days left, today and
    /// the date included, moved forward to the next paragraph or chapter end. A date of today
    /// runs to the end. Cancelling the task stops the walk.
    func previewFinishBy(_ day: PortionDay, from: PortionPlace, startKind: PortionStartKind,
                         today: PortionDay = PortionClock.today) async throws -> PortionPreview {
        let daysLeft = PortionShare.daysLeft(today: today, finishBy: day)
        guard daysLeft > 0 else { throw PortionError.unavailable }
        let target = PortionShare.targetProgress(reached: from.progress, daysLeft: daysLeft)
        guard let found = try await portionTarget(atProgress: target, notBefore: from) else { throw PortionError.unmatched }
        try Task.checkCancellation()
        let toEnd = daysLeft == 1 || found.toEnd
        return PortionPreview(amount: .finishBy(day), startKind: startKind, from: from, stop: found.place, toEnd: toEnd,
                              aboutMinutes: nil, endsAt: toEnd ? "the end of the book" : "the end of a paragraph")
    }

    /// The reader reported reading (a page turned or scrolled, settled on `locator`), not a jump.
    /// Kept as the date plan's reading place. During a jump, while the way back shows, and while
    /// Listen moves the page by itself, nothing is kept: spoken positions are noted by Listen.
    func notePortionReading(at stop: String) {
        guard !isPreview, returnPoint == nil, spokenHighlightLocator == nil, stop == locator, let book,
              book.format != .pdf, let portions = library.portions, portions.plan(book.fingerprint)?.amount.isDatePlan == true,
              let start = PortionCFI.start(of: stop) else { return }
        // The locator's start, with the screen's start: `fraction` is the page's end in Pages.
        portions.noteReached(book.fingerprint, place: PortionPlace(locator: start, progress: pageStartFraction))
    }
}

