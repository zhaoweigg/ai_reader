import Combine
import Foundation
import UIKit

// Today's portion: the reader's model as the sheet's source
// (contract 2.5), and the keeper of one open book's portion: the stop painted, the line
// above the slider, passing the stop, and a new day. Nothing here moves the page, touches
// Listen or keeps book text.

/// The formats Proof 1 showed to keep a stop: the same characters after reflow, a change of
/// flow and reopening. Others show no line and no mark.
enum PortionSupport {
    static let formats: Set<BookFormat> = [.epub, .mobi, .azw, .azw3, .prc, .fb2, .fbz, .txt, .md, .html, .rtf, .pdf]
}

/// Why a portion could not be previewed or marked, in words for the reader.
enum PortionError: LocalizedError, Equatable {
    case unavailable, invalidMinutes, unmatched, atEnd
    var errorDescription: String? {
        switch self {
        case .unavailable: return "Today's portion isn't available in this book yet."
        case .invalidMinutes: return "Choose 1 to 180 minutes."
        case .unmatched: return "Leaf couldn't find a place to stop in this copy of the book. Try again."
        case .atEnd: return "You're at the end of the book."
        }
    }
}

/// CFI text for Today's portion places, which are collapsed CFIs.
enum PortionCFI {
    /// The start of a range CFI, `epubcfi(P,S,E)` → `epubcfi(PS)`; a collapsed CFI as it is. Nil when not a CFI.
    static func start(of cfi: String) -> String? {
        guard cfi.hasPrefix("epubcfi("), cfi.hasSuffix(")") else { return nil }
        let body = cfi.dropFirst("epubcfi(".count).dropLast()
        var parts: [String] = [], current = "", depth = 0, escaped = false
        for character in body {
            if escaped { current.append(character); escaped = false; continue }
            switch character {
            case "^": escaped = true; current.append(character)
            case "[": depth += 1; current.append(character)
            case "]": depth = max(0, depth - 1); current.append(character)
            case "," where depth == 0: parts.append(current); current = ""
            default: current.append(character)
            }
        }
        parts.append(current)
        switch parts.count {
        case 1: return parts[0].isEmpty ? nil : cfi
        case 3: return parts[0].isEmpty || parts[1].isEmpty ? nil : "epubcfi(\(parts[0])\(parts[1]))"
        default: return nil
        }
    }
}

extension Placement.Kind {
    /// What the stop comes to, after "Stops at".
    var endsAt: String {
        switch self {
        case .chapter: return "the end of a chapter"
        case .paragraph: return "the end of a paragraph"
        case .sentence: return "the end of a sentence"
        case .word: return "a word break"
        }
    }
}

// MARK: The sheet's source

extension ReaderModel: PortionSource {
    var portionUnit: PortionUnit { book?.format == .pdf ? .pages : .minutes }
    var portionStarts: [PortionStartKind] {
        guard portionIsAvailable else { return [] }
        // While Listen plays, the portion starts at the sentence being spoken.
        if portionCanStartSpoken { return [.spoken] }
        return returnPoint == nil ? [.screen] : [.readingPlace, .screen]
    }

    /// Whether Today's portion works in this open book: a proven format, reflowable, not a preview.
    var portionIsAvailable: Bool {
        guard !isPreview, isReady, !isLocked, error == nil, !isFixedLayout, let book else { return false }
        if book.format == .pdf { return pdfPortionPageCount != nil }
        return PortionSupport.formats.contains(book.format) && pdfView == nil
    }

    func previewPortion(_ amount: PortionAmount, from start: PortionStartKind) async throws -> PortionPreview {
        guard portionIsAvailable else { throw PortionError.unavailable }
        if portionUnit == .pages {
            try Task.checkCancellation()
            if case .pages = amount, portionContinues {
                return try previewPDFPortion(amount, from: start, after: portionStop)
            }
            return try previewPDFPortion(amount, from: start)
        }
        if case .finishBy(let day) = amount {
            return try await previewFinishBy(day, from: try await portionFrom(start), startKind: start)
        }
        guard case .minutes(let minutes) = amount else { throw PortionError.unavailable }
        guard (1...180).contains(minutes) else { throw PortionError.invalidMinutes }
        let from = try await portionFrom(start)
        if start == .spoken, let session = listenSession {
            return try await previewSpoken(minutes, from: from, pace: session.pace, speed: session.speed)
        }
        return try await previewMinutes(minutes, from: from, startKind: start)
    }

    func markPortion(_ preview: PortionPreview, basis: TodaysPortion.Basis, listenPauses: Bool?) throws {
        guard portionIsAvailable, let book, let store = library.portions else { throw PortionError.unavailable }
        guard preview.longer == nil else { throw PortionError.unmatched } // Nothing fits: only the longer end can be marked.
        let portion: TodaysPortion
        if book.format == .pdf {
            portion = try markPDFPortion(preview, basis: basis)
        } else {
            portion = try store.mark(book.fingerprint, preview: preview, basis: basis, spoken: preview.startKind == .spoken)
            onPortionMarked?(portion)
        }
        // The choice to pause Listen there is kept for that portion on this device only.
        if listenPauses == true { PortionListenChoice.choose(portion.id) }
    }

    /// Today's stop was passed by reading: a new portion today is "another", and starts at
    /// that stop, or at the screen if the reader is further on.
    var portionContinues: Bool {
        guard let book, let today = library.portions?.today(book.fingerprint) else { return false }
        return today.passedAt != nil
    }

    /// Where a new portion starts.
    func portionFrom(_ start: PortionStartKind) async throws -> PortionPlace {
        let place: PortionPlace
        switch start {
        case .screen:
            guard let screen = try await portionStart() else { throw PortionError.unmatched }
            place = screen
        case .readingPlace:
            // The reading place's own progress: the way back's fraction is its page's end in Pages.
            guard let point = returnPoint, let cfi = PortionCFI.start(of: point.locator),
                  let found = try await portionPlace(at: cfi) else { throw PortionError.unmatched }
            place = found
        case .spoken:
            return try await portionSpokenFrom()
        }
        // After the stop is passed, "another" starts there unless the screen is beyond it.
        if portionContinues, start == .screen, portionStopState != .past,
           let book, let stop = library.portions?.today(book.fingerprint)?.stop, stop.locator.hasPrefix("epubcfi(") {
            return stop
        }
        return place
    }

    /// Minutes of reading from `from`, placed by `PortionPlacer` at the paces in settings.
    func previewMinutes(_ minutes: Int, from: PortionPlace, startKind: PortionStartKind,
                        defaults: UserDefaults = ReaderModel.portionDefaults) async throws -> PortionPreview {
        let latin = PortionSettings.latinPace(defaults), cjk = PortionSettings.cjkPace(defaults)
        // Generous for Latin words (with their spaces) and for CJK characters; doubled while
        // the whole window would still fit the minutes and the book goes on.
        var limit = minutes * Int(max(latin * 9, cjk * 2)) + 2_000
        var found: (text: PortionText, placement: Placement)?
        for _ in 0..<5 {
            let text = try await portionText(from: from, limit: limit)
            try Task.checkCancellation()
            let placement = PortionPlacer.place(text: text.text, paragraphEnds: text.paragraphEnds, chapterEnds: text.chapterEnds,
                                                reachesEnd: text.reachesEnd, minutes: minutes, latinPerMinute: latin, cjkPerMinute: cjk)
            found = (text, placement)
            guard !text.reachesEnd, text.text.utf16.count >= limit / 2 else { break }
            let whole = PortionPlacer.place(text: text.text, paragraphEnds: text.paragraphEnds, chapterEnds: text.chapterEnds,
                                            reachesEnd: true, minutes: minutes, latinPerMinute: latin, cjkPerMinute: cjk)
            guard whole.toEnd else { break }
            limit *= 2
        }
        guard let (text, placement) = found else { throw PortionError.unmatched }
        if placement.offset == 0 {
            throw text.reachesEnd && text.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? PortionError.atEnd : PortionError.unmatched
        }
        guard let stop = try await portionPlace(from: from, offset: placement.offset) else { throw PortionError.unmatched }
        try Task.checkCancellation()
        lastPortionPlacement = placement
        let script = PortionFeedback.script(for: placement, latinPerMinute: latin, cjkPerMinute: cjk)
        return PortionPreview(amount: .minutes(minutes), startKind: startKind, from: from, stop: stop, toEnd: placement.toEnd,
                              aboutMinutes: placement.aboutMinutes,
                              endsAt: placement.toEnd ? "the end of the book" : placement.kind.endsAt, script: script)
    }

    /// "Based on 200 words a minute", for the text the last preview counted.
    func portionPaceNote(defaults: UserDefaults = ReaderModel.portionDefaults) -> String {
        let latin = Int(PortionSettings.latinPace(defaults).rounded()), cjk = Int(PortionSettings.cjkPace(defaults).rounded())
        let placement = lastPortionPlacement
        let words = placement.map { $0.latinWords > 0 } ?? true, characters = placement.map { $0.cjkCharacters > 0 } ?? false
        switch (words, characters) {
        case (true, true): return "Based on \(latin) words and \(cjk) characters a minute"
        case (false, true): return "Based on \(cjk) characters a minute"
        default: return "Based on \(latin) words a minute"
        }
    }

    /// The reading settings Today's portion reads its paces from.
    nonisolated static var portionDefaults: UserDefaults {
        #if DEBUG
        return UITesting.defaults
        #else
        return .standard
        #endif
    }
}

// MARK: One open book's portion

/// Keeps today's stop for the book open in the reader: paints it, works out the line above
/// the slider, notes passing it, and clears a minutes portion from an earlier day when the
/// book opens. Changes from sync arrive through the store and only repaint the stroke.
@MainActor final class ReaderPortion: ObservableObject {
    /// Today's stop could not be placed in this copy: nothing is painted and the line offers Retry.
    @Published private(set) var unmatched = false
    /// A stop another device marked for a later day, which this device chose to show as today's.
    @Published private(set) var refreshedDay: PortionDay?
    /// How often "Today's stop" was announced to VoiceOver (tests read it).
    private(set) var announcements = 0

    let store: ReadingPortionStore?
    let fingerprint: String
    private weak var model: ReaderModel?
    /// The day the book was opened on. A sitting that runs past midnight keeps its mark.
    private(set) var sittingDay: PortionDay?
    /// The last reading report against today's stop, since the stop was painted or the last jump.
    private var lastReading: PortionStopState?
    private var announced: Set<UUID> = []
    private var paintTask: Task<Void, Never>?
    private var subscriptions: Set<AnyCancellable> = []
    private var stateSubscription: AnyCancellable?
    /// A date plan's daily share, worked out when the book opens on a new day (TP-5).
    private(set) var datePlan: PortionDayPlanner?
    var announce: (String) -> Void = { UIAccessibility.post(notification: .announcement, argument: $0) }
    var today: () -> PortionDay = { PortionClock.today }

    init(store: ReadingPortionStore?, fingerprint: String) {
        self.store = store; self.fingerprint = fingerprint
        store?.changes.filter { [fingerprint] in $0 == fingerprint }
            .sink { [weak self] _ in
                // The line reads the record: a change here or from sync redraws it, and repaints the stroke.
                self?.objectWillChange.send()
                Task { @MainActor [weak self] in self?.reconcile() }
            }
            .store(in: &subscriptions)
    }

    var record: PortionRecord? { store?.record(fingerprint) }

    /// Today's portion as this sitting shows it: the stored one, unless it belongs to
    /// another plan or to an earlier day than the sitting's.
    var portion: TodaysPortion? {
        guard let record, let plan = record.plan, let portion = record.today, portion.planID == plan.id,
              let day = sittingDay ?? Optional(today()), portion.day >= day else { return nil }
        return portion
    }

    /// Marked on another device for a later day than this one's, and not taken as today's here.
    var markedFor: PortionDay? {
        guard let portion, let day = sittingDay, portion.day > day, refreshedDay != portion.day else { return nil }
        return portion.day
    }

    /// The stop painted in the book: today's, once it is for today here.
    var shownStop: PortionPlace? {
        guard let portion, markedFor == nil,
              model?.portionUnit == .pages || portion.stop.locator.hasPrefix("epubcfi(") || portion.stop.locator.isEmpty else { return nil }
        return portion.stop
    }

    // MARK: The book opens

    /// Called once the book is ready. A minutes portion from an earlier day ends with its day.
    func open(_ model: ReaderModel) {
        self.model = model
        model.onPortionReading = { [weak self] state in self?.noteReading(state) }
        model.onPortionJump = { [weak self] in self?.noteJump() }
        model.onPortionMarked = { [weak self] in self?.noteMarked($0) }
        stateSubscription = model.$portionStopState.removeDuplicates().dropFirst()
            .sink { [weak self] state in self?.noteState(state) }
        guard model.portionIsAvailable else { return }
        if sittingDay == nil, let store {
            let day = today()
            sittingDay = day
            // A date plan works out the new day's share from where reading reached.
            let planner = PortionDayPlanner(store: store, fingerprint: fingerprint, engine: model,
                                            pdfPageCount: model.pdfPortionPageCount) { [weak self] in
                (PortionClock.now, self?.sittingDay ?? day, PortionClock.timeZone)
            }
            planner.$phase.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &subscriptions)
            datePlan = planner
            let opening = store.beginDay(fingerprint, today: day)
            Task { await planner.opened(opening) }
        }
        reconcile(force: true)
    }

    /// Paints the stored stop when it differs from the one shown. Never moves the page.
    func reconcile(force: Bool = false) {
        guard let model, model.portionIsAvailable else { return }
        let wanted = shownStop
        guard force || wanted != model.portionStop else { return }
        paintTask?.cancel()
        paintTask = Task { [weak self, weak model] in
            guard let model else { return }
            let matched = await model.showPortionStop(wanted)
            guard let self, !Task.isCancelled, model.portionStop == wanted else { return }
            self.unmatched = wanted != nil && !matched
            // Reading through counts from what the screen shows now.
            self.lastReading = matched ? model.portionStopState : nil
            self.noteState(model.portionStopState)
        }
    }

    /// Retry for a stop that could not be placed.
    func retry() {
        if let datePlan, datePlan.needsPlacing { Task { await datePlan.place() }; return }
        unmatched = false
        reconcile(force: true)
    }

    /// Refresh, for a stop another device marked for a later day: shown as today's here, and nothing is written.
    func refresh() {
        // After a cancelled walk the line names yesterday's stop: Refresh works today's share out.
        if markedFor == nil, let datePlan, datePlan.needsPlacing { Task { await datePlan.place() }; return }
        guard let day = markedFor else { return }
        refreshedDay = day
        reconcile(force: true)
    }

    /// End plan for a minutes portion: the plan and its mark go, and nothing else.
    func endPlan() throws {
        try store?.endPlan(fingerprint)
    }

    // MARK: Reading

    /// A settled page turn or scroll, with where the screen is against the stop.
    ///
    /// Passed when reading reports `past` after reporting `ahead` or `showing`, with no way
    /// back open and no jump between. Opening the book, the slider, a jump, a reflow and a
    /// synced place never count; once passed it stays.
    func noteReading(_ state: PortionStopState) {
        defer { lastReading = state }
        guard state == .past, let last = lastReading, last != .past, model?.returnPoint == nil,
              let portion, markedFor == nil, portion.passedAt == nil, !unmatched, let store else { return }
        do { try store.markPassed(fingerprint, portion: portion.id) } catch { return }
        if let reached = store.today(fingerprint), reached.id == portion.id {
            PortionFeedback(defaults: ReaderModel.portionDefaults).recordPass(reached, byReading: true)
        }
    }

    /// Marked here, in this sitting. A sitting that runs past midnight keeps an earlier mark, but
    /// one marked after midnight is for the new day: the sitting moves to it, so the new mark is
    /// today's here and never shown as marked on another device for a later day.
    func noteMarked(_ portion: TodaysPortion) {
        guard let day = sittingDay, portion.day > day else { return }
        sittingDay = portion.day
        datePlan?.moveSitting(to: portion.day)
        objectWillChange.send()
        reconcile()
    }

    /// A jump (the slider, Contents, a link, a way back): what is read next does not follow from before.
    func noteJump() { lastReading = nil }

    /// The screen's place against the stop changed. "Today's stop" is announced once per portion, focus untouched.
    func noteState(_ state: PortionStopState?) {
        guard state == .showing, let portion, markedFor == nil, !unmatched, !announced.contains(portion.id) else { return }
        announced.insert(portion.id)
        announcements += 1
        announce("Today's stop")
    }

    // MARK: The line

    /// The line above the slider, or nil where Today's portion is not offered.
    func line(state: PortionStopState?, progress: Double) -> PortionLine? {
        guard let model, model.portionIsAvailable else { return nil }
        guard let record, let plan = record.plan else { return PortionLine.none }
        // A date plan: its date beside the way to today's stop, Retry or yesterday's day while
        // the share is not placed, and "Another" once the share is read.
        var finishBy: PortionDay?
        if case .finishBy(let day) = plan.amount { finishBy = day }
        if let line = datePlan?.phaseLine { return line }
        guard let portion else { return PortionLine.none }
        if let day = markedFor { return .markedFor(day) }
        if unmatched { return .unmatched }
        if portion.passedAt != nil {
            let next: PortionAmount = model.portionUnit == .pages ? .pages(5) : .minutes(10)
            return .passed(another: portion.amount.isDatePlan ? next : portion.amount)
        }
        if state == .past { return .beyond(stopProgress: portion.stop.progress) }
        if model.portionUnit == .pages {
            guard let page = PDFPortionPages.pageNumber(portion.stop) else { return .unmatched }
            return .before(.page(page), finishBy: finishBy)
        }
        if case .minutes = portion.amount, let about = portion.aboutMinutes {
            return .before(.minutes(Self.minutesLeft(portion, about: about, at: progress)), finishBy: finishBy)
        }
        return .before(.progress(portion.stop.progress), finishBy: finishBy)
    }

    /// "About N min to your stop": the portion's estimate scaled by progress between its start and its stop.
    /// `progress` is where the screen starts. Rounded up, so the start of the portion reads its whole estimate.
    static func minutesLeft(_ portion: TodaysPortion, about: Int, at progress: Double) -> Int {
        let span = portion.stop.progress - portion.from.progress
        guard span > 0 else { return max(1, about) }
        let share = min(1, max(0, (portion.stop.progress - progress) / span))
        return min(about, max(1, Int((Double(about) * share - 0.05).rounded(.up))))
    }
}
