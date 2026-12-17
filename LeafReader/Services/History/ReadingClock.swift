import Combine
import Foundation

// Reading statistics: the clock. It turns what the open book reports (a page became visible, a
// settled turn, a jump, narration speaking) into spans of confirmed reading and actual listening.
// It keeps no UIKit state and reads time only through `now`, so every rule runs as a unit test.
//
// Reading is confirmed time: a page earns its time when a settled turn or scroll leaves it. The
// last page of a sitting is stored as observed (`LastPage`) and bounded when it is shown.
// Listening is time spent speaking; loading, pauses and seeking earn nothing.

/// A moment, on two clocks. `steady` (`ProcessInfo.systemUptime`) measures every duration; `wall`
/// and `zone` only place a span on a local day and find midnight.
struct ClockTime { var steady: TimeInterval; var wall: Date; var zone: TimeZone }
enum ListenState { case speaking, loading, paused, ended }

@MainActor final class ReadingClock {
    /// A page open longer than this before it is confirmed is also stored as a quiet interval.
    static let quietSeconds = 120.0
    /// With neither a confirmation nor speech for this long, the sitting is over.
    static let idleSeconds = 300.0
    /// A listened span stays open across a passage loading for this long.
    static let loadingGrace = 5.0
    /// The open span is written at most this often while reading or listening goes on.
    static let checkpointSeconds = 60.0

    let store: any ReadingHistoryWriting
    private let now: () -> ClockTime
    private var subscription: AnyCancellable?

    /// The open book, whether it is recorded now, and the last place it reported.
    private var card: HistoryBookCard?
    private var recording = false
    private var place: HistoryPlace?
    private var epoch: Int

    /// The sitting: its ID, when reading or speech last happened, and its confirmed page times.
    private var sitting = UUID()
    private var lastActivity: TimeInterval?
    private var pageTimes: [Double] = []

    /// The page on screen, not yet confirmed. Its clock runs while the reader is in front and uncovered.
    private struct Page {
        var started: ClockTime
        var place: HistoryPlace?
        var visible = 0.0
        var askLeaf = 0.0
        var runningSince: TimeInterval?
    }
    private var page: Page?
    private var covered = false, active = true, askLeafOpen = false

    /// The one open span, with what is needed to split it at midnight in the zone it started in.
    private struct Open {
        var span: ReadingSpan
        var startSteady: TimeInterval
        var zone: TimeZone
        var midnight: Date
        var epoch: Int
    }
    private var open: Open?
    private var listenState: ListenState = .ended
    private var speakingSince: TimeInterval?
    private var loadingSince: TimeInterval?
    private var lastCheckpoint = -Double.infinity

    #if DEBUG
    /// For the DEBUG probe: what the clock was told and what it filed.
    private(set) var confirmations = 0
    private(set) var ignoredTurns = 0
    private(set) var jumps = 0
    private(set) var filed: [ReadingSpan] = []
    var openSpan: ReadingSpan? { open?.span }
    /// Per filed listened span: "elapsed/loads/loading/first spoken", all in seconds from the steady clock.
    private(set) var listenNotes: [UUID: String] = [:]
    private var listenStarted = 0.0, loads = 0, loadingTotal = 0.0, firstSpoken: Double?
    #endif

    init(store: any ReadingHistoryWriting, now: @escaping () -> ClockTime = ReadingClock.systemNow) {
        self.store = store
        self.now = now
        epoch = store.epoch
        subscription = store.changes.sink { [weak self] in self?.storeChanged() }
    }

    nonisolated static func systemNow() -> ClockTime {
        ClockTime(steady: ProcessInfo.processInfo.systemUptime, wall: Date(), zone: .current)
    }

    /// A finish, an undo or Read again, made on this device. A finish that arrives by sync is not logged.
    func logFinish(book: String, kind: FinishEvent.Kind) {
        guard store.records(book) else { return }
        let t = now()
        store.logFinish(book: book, kind: kind, at: t.wall, zone: t.zone)
    }

    /// A book's card. A book with any reading before recording began was not started here, and its
    /// earlier time is "not recorded".
    static func card(for book: Book, on day: LocalDay) -> HistoryBookCard {
        let neverRead = book.progress == 0 && book.lastReadAt == nil && !book.isFinished
        return HistoryBookCard(fingerprint: book.fingerprint, title: book.title, author: book.author, format: book.format,
                               language: nil, firstRecorded: day, startedHere: neverRead)
    }

    private var isListening: Bool { open?.span.mode == .listened || listenState == .speaking }

    // MARK: Reading

    /// The first page is visible; also after a reload.
    func opened(_ card: HistoryBookCard, at place: HistoryPlace?) {
        let t = now()
        if let current = self.card, current.fingerprint != card.fingerprint { endSitting(at: t, end: .closed) }
        self.card = card
        self.place = place
        recording = store.records(card.fingerprint)
        guard recording else { page = nil; return }
        store.noteBook(card)
        if lastActivity.map({ t.steady - $0 > Self.idleSeconds }) ?? true { newSitting(at: t) }
        // A reload re-renders the page: what was open earns nothing. Narration that goes on keeps its span.
        if !isListening { startPage(at: t, place: place) }
    }

    /// A settled turn or scroll, or a PDF page reached by reading: the page just left is confirmed.
    func turned(to place: HistoryPlace?) {
        guard recording, card != nil else { return }
        if isListening {
            #if DEBUG
            ignoredTurns += 1
            #endif
            return
        }
        let t = now()
        guard var current = page else { self.place = place; startPage(at: t, place: place); return }
        settle(&current, at: t)
        if lastActivity.map({ t.steady - $0 > Self.idleSeconds }) ?? false {
            // The reader was away: the old span ends at its last confirmation, and this long
            // page is the first confirmed page of a new sitting.
            close(end: .idle, lastPage: nil)
            newSitting(at: t)
        }
        confirm(current, at: t, to: place)
        #if DEBUG
        confirmations += 1
        #endif
        self.place = place
        startPage(at: t, place: place)
        checkpointIfDue(at: t)
    }

    /// A seek, Contents, search, a link or a way back: the open page earns nothing.
    func jumped() {
        guard recording, card != nil, !isListening else { return }
        #if DEBUG
        jumps += 1
        #endif
        let t = now()
        close(end: .jump, lastPage: nil)
        // Where the jump lands is not known until the next confirmation.
        startPage(at: t, place: nil)
    }

    /// A sheet is over the page.
    func setCovered(_ covered: Bool) {
        guard covered != self.covered else { return }
        let t = now()
        if var current = page { settle(&current, at: t); page = current }
        self.covered = covered
        resumePage(at: t)
    }

    /// Ask Leaf is open: the page's time goes on, and is also kept apart as Ask Leaf time.
    func setAskLeafOpen(_ open: Bool) {
        guard open != askLeafOpen else { return }
        let t = now()
        if var current = page { settle(&current, at: t); page = current }
        askLeafOpen = open
    }

    /// The scene is active, or not (Control Center, an alert, on the way to the background).
    func setActive(_ active: Bool) {
        guard active != self.active else { return }
        let t = now()
        if var current = page { settle(&current, at: t); page = current }
        self.active = active
        // Back from the background: the page on screen starts again.
        if active, page == nil, recording, card != nil, !isListening { startPage(at: t, place: place) }
        resumePage(at: t)
    }

    /// Locked, or another app: reading ends here, with the open page as its last page. Narration goes on.
    func enteredBackground() {
        guard recording, card != nil else { return }
        let t = now()
        if isListening {
            accrueSpeech(at: t)
            checkpoint(at: t)
            return
        }
        guard var current = page else { return }
        settle(&current, at: t)
        page = nil
        close(end: .background, lastPage: lastPage(current), fallback: current)
    }

    /// The reader went away. The sitting ends.
    func closed() {
        endSitting(at: now(), end: .closed)
        card = nil; place = nil; recording = false
        covered = false; askLeafOpen = false
    }

    // MARK: Listening

    func listen(_ state: ListenState, at place: HistoryPlace?) {
        let previous = listenState
        listenState = state
        guard recording, card != nil else { return }
        let t = now()
        switch state {
        case .speaking:
            if open?.span.mode == .listened {
                accrueSpeech(at: t)
                // A passage change that took too long: what follows is a new span.
                #if DEBUG
                if let since = loadingSince { loadingTotal += t.steady - since }
                #endif
                if let since = loadingSince, t.steady - since > Self.loadingGrace {
                    close(end: .listenStopped, lastPage: nil)
                    openListened(at: t, place: place ?? self.place)
                }
            } else {
                // Narration began: the page being read earns nothing and the read span ends.
                page = nil
                close(end: .listenStarted, lastPage: nil)
                if lastActivity.map({ t.steady - $0 > Self.idleSeconds }) ?? true { newSitting(at: t) }
                openListened(at: t, place: place ?? self.place)
            }
            loadingSince = nil
            speakingSince = t.steady
            lastActivity = t.steady
        case .loading:
            accrueSpeech(at: t)
            speakingSince = nil
            if open?.span.mode == .listened, previous != .loading {
                loadingSince = t.steady
                #if DEBUG
                loads += 1
                #endif
            }
        case .paused, .ended:
            let wasListening = open?.span.mode == .listened
            accrueSpeech(at: t)
            speakingSince = nil; loadingSince = nil
            if wasListening {
                close(end: .listenStopped, lastPage: nil)
                lastActivity = t.steady
            }
            // Reading picks up on the page that is on screen.
            if page == nil { startPage(at: t, place: self.place) }
        }
    }

    /// Each spoken stretch: where narration is, and a checkpoint at most once a minute.
    func spoke(at place: HistoryPlace?) {
        guard recording, card != nil, open?.span.mode == .listened else { return }
        let t = now()
        accrueSpeech(at: t)
        #if DEBUG
        if firstSpoken == nil { firstSpoken = t.steady - listenStarted }
        #endif
        if let place {
            if open?.span.from == nil { open?.span.from = place }
            open?.span.to = place
            self.place = place
        }
        lastActivity = t.steady
        checkpointIfDue(at: t)
    }

    /// Narration was sent elsewhere: what was listened to so far is one span.
    func listenJumped() {
        guard recording, card != nil, open?.span.mode == .listened else { return }
        let t = now()
        accrueSpeech(at: t)
        close(end: .listenStopped, lastPage: nil)
        if listenState == .speaking {
            openListened(at: t, place: nil)
            speakingSince = t.steady
        }
    }

    // MARK: Gates

    private func storeChanged() {
        if store.epoch != epoch {
            // History was cleared: what is open now is discarded, never written.
            epoch = store.epoch
            open = nil
            pageTimes = []
            sitting = UUID()
            let t = now()
            if page != nil { startPage(at: t, place: place) }
            if speakingSince != nil { speakingSince = t.steady; if recording, card != nil { openListened(at: t, place: place) } }
        }
        guard let card else { return }
        let records = store.records(card.fingerprint)
        let t = now()
        if recording, !records {
            accrueSpeech(at: t)
            close(end: .stopped, lastPage: nil)
            speakingSince = nil; loadingSince = nil
            recording = false
            page = nil
        } else if !recording, records {
            recording = true
            store.noteBook(card)
            newSitting(at: t)
            if listenState == .speaking { openListened(at: t, place: place); speakingSince = t.steady }
            else { startPage(at: t, place: place) }
        }
    }

    // MARK: Pages

    private func startPage(at t: ClockTime, place: HistoryPlace?) {
        guard recording else { page = nil; return }
        page = Page(started: t, place: place)
        resumePage(at: t)
    }

    private func resumePage(at t: ClockTime) {
        guard var current = page else { return }
        current.runningSince = covered || !active ? nil : t.steady
        page = current
    }

    /// Adds the running stretch to the page's visible (and Ask Leaf) seconds.
    private func settle(_ current: inout Page, at t: ClockTime) {
        guard let since = current.runningSince else { return }
        let seconds = max(0, t.steady - since)
        current.visible += seconds
        if askLeafOpen { current.askLeaf += seconds }
        current.runningSince = t.steady
    }

    private func confirm(_ current: Page, at t: ClockTime, to place: HistoryPlace?) {
        if open == nil { openRead(startingWith: current) }
        add(current.visible, askLeaf: current.askLeaf, endingAt: t, pageStart: current.started.steady, confirmation: true)
        open?.span.to = place
        pageTimes.append(current.visible)
        lastActivity = t.steady
    }

    private func lastPage(_ current: Page) -> LastPage? {
        // Ask Leaf time earns nothing in this release, and a page left longer than a sitting's
        // idle limit was not being read.
        let seconds = max(0, current.visible - current.askLeaf)
        guard seconds > 0, current.visible <= Self.idleSeconds, !pageTimes.isEmpty else { return nil }
        return LastPage(visibleSeconds: seconds, sittingTurns: pageTimes.count, medianPageSeconds: Self.median(pageTimes))
    }

    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted(), middle = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }

    // MARK: Speech

    private func accrueSpeech(at t: ClockTime) {
        guard let since = speakingSince, open?.span.mode == .listened else { return }
        add(max(0, t.steady - since), askLeaf: 0, endingAt: t, pageStart: since, confirmation: false)
        speakingSince = t.steady
    }

    // MARK: Spans

    private func newSitting(at t: ClockTime) {
        sitting = UUID()
        pageTimes = []
        lastActivity = t.steady
    }

    private func openRead(startingWith current: Page) {
        open = makeOpen(mode: .read, at: current.started, from: current.place)
    }

    private func openListened(at t: ClockTime, place: HistoryPlace?) {
        open = makeOpen(mode: .listened, at: t, from: place)
        lastCheckpoint = t.steady
        #if DEBUG
        listenStarted = t.steady; loads = 0; loadingTotal = 0; firstSpoken = nil
        #endif
    }

    private func makeOpen(mode: HistoryMode, at t: ClockTime, from: HistoryPlace?) -> Open? {
        guard let card else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = t.zone
        let span = ReadingSpan(id: UUID(), sitting: sitting, book: card.fingerprint, mode: mode, install: store.install,
                               start: t.wall, day: LocalDay(t.wall, calendar: calendar), utcOffset: t.zone.secondsFromGMT(for: t.wall),
                               seconds: 0, askLeafSeconds: 0, turns: 0, quiet: [], lastPage: nil, from: from, to: from, end: .unknown)
        return Open(span: span, startSteady: t.steady, zone: t.zone, midnight: Self.midnight(after: t.wall, in: calendar), epoch: epoch)
    }

    static func midnight(after date: Date, in calendar: Calendar) -> Date {
        calendar.nextDate(after: date, matching: DateComponents(hour: 0, minute: 0, second: 0), matchingPolicy: .nextTime)
            ?? date.addingTimeInterval(86_400)
    }

    /// Adds seconds that ended at `t` to the open span, splitting the span at each local midnight they
    /// cross. The wall clock places the split; the steady seconds bound it.
    private func add(_ seconds: Double, askLeaf: Double, endingAt t: ClockTime, pageStart: TimeInterval, confirmation: Bool) {
        guard open != nil else { return }
        var remaining = seconds, remainingAskLeaf = askLeaf
        while let current = open, t.wall >= current.midnight {
            let afterMidnight = t.wall.timeIntervalSince(current.midnight)
            let before = min(remaining, max(0, remaining - afterMidnight))
            let askLeafBefore = remaining > 0 ? remainingAskLeaf * before / remaining : 0
            append(before, askLeaf: askLeafBefore, partStart: pageStart, turn: false)
            close(end: .midnight, lastPage: nil)
            remaining -= before; remainingAskLeaf -= askLeafBefore
            // The sitting goes on from 00:00, still in the zone the span started in.
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = current.zone
            let midnight = current.midnight
            var span = current.span
            span.id = UUID(); span.start = midnight; span.day = LocalDay(midnight, calendar: calendar)
            span.utcOffset = current.zone.secondsFromGMT(for: midnight)
            span.seconds = 0; span.askLeafSeconds = 0; span.turns = 0; span.quiet = []; span.lastPage = nil
            span.from = current.span.to; span.end = .unknown
            open = Open(span: span, startSteady: t.steady - afterMidnight, zone: current.zone,
                        midnight: Self.midnight(after: midnight, in: calendar), epoch: current.epoch)
        }
        append(remaining, askLeaf: remainingAskLeaf, partStart: pageStart, turn: confirmation)
    }

    private func append(_ seconds: Double, askLeaf: Double, partStart: TimeInterval, turn: Bool) {
        guard var current = open else { return }
        current.span.seconds += seconds
        current.span.askLeafSeconds += askLeaf
        if turn { current.span.turns += 1 }
        if current.span.mode == .read, seconds > Self.quietSeconds {
            current.span.quiet.append(QuietInterval(offset: max(0, partStart - current.startSteady), length: seconds))
        }
        open = current
    }

    /// Files the open span. A reading span with no confirmed time is kept only for a last page
    /// that may count; one with nothing at all is dropped.
    private func close(end: SpanEnd, lastPage: LastPage?, fallback: Page? = nil) {
        if open == nil, lastPage != nil, let fallback { openRead(startingWith: fallback); open?.span.to = place }
        guard var current = open else { return }
        open = nil
        current.span.end = end
        current.span.lastPage = lastPage
        #if DEBUG
        if current.span.mode == .listened {
            let elapsed = now().steady - listenStarted
            listenNotes[current.span.id] = String(format: "%.1f/%d/%.1f/%@", elapsed, loads, loadingTotal, firstSpoken.map { String(format: "%.2f", $0) } ?? "-")
        }
        #endif
        guard current.span.seconds > 0 || current.span.turns > 0 || lastPage != nil else { return }
        store.close(current.span, epoch: current.epoch)
        lastCheckpoint = -.infinity
        #if DEBUG
        filed.append(current.span)
        #endif
    }

    private func endSitting(at t: ClockTime, end: SpanEnd) {
        guard recording, card != nil else { page = nil; return }
        if open?.span.mode == .listened || speakingSince != nil {
            accrueSpeech(at: t)
            close(end: end, lastPage: nil)
        } else if var current = page {
            settle(&current, at: t)
            close(end: end, lastPage: lastPage(current), fallback: current)
        } else {
            close(end: end, lastPage: nil)
        }
        page = nil
        speakingSince = nil; loadingSince = nil
        lastActivity = nil
        pageTimes = []
    }

    private func checkpointIfDue(at t: ClockTime) {
        guard t.steady - lastCheckpoint >= Self.checkpointSeconds else { return }
        checkpoint(at: t)
    }

    private func checkpoint(at t: ClockTime) {
        guard let current = open, current.span.seconds > 0 else { return }
        store.checkpoint(current.span, epoch: current.epoch)
        lastCheckpoint = t.steady
    }
}
