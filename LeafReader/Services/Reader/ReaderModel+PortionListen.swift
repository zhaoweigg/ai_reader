import Combine
import Foundation

// Today's portion with Listen (TP-9): a portion set while listening starts at the sentence
// being spoken and is timed by Leaf's speaking pace; Listen pauses once at a stop the reader
// chose to pause at on this device, and hearing the stop passes it.

/// The choice to pause Listen at a portion's stop. Kept on this device only, per portion
/// (`portion.listenPause.<portion id>`), so a stop that arrives from another device never
/// pauses unless it is chosen here.
enum PortionListenChoice {
    static let prefix = "portion.listenPause."
    /// Choices older than this are forgotten when a new one is made; a portion lasts a day.
    static let keptFor: TimeInterval = 3 * 86_400

    static func pauses(_ portion: UUID, defaults: UserDefaults = ReaderModel.portionDefaults) -> Bool {
        defaults.object(forKey: prefix + portion.uuidString) != nil
    }

    static func choose(_ portion: UUID, defaults: UserDefaults = ReaderModel.portionDefaults, now: Date = Date()) {
        for (key, value) in defaults.dictionaryRepresentation() where key.hasPrefix(prefix) {
            if let made = value as? Double, now.timeIntervalSince1970 - made > keptFor { defaults.removeObject(forKey: key) }
        }
        defaults.set(now.timeIntervalSince1970, forKey: prefix + portion.uuidString)
    }
}

// MARK: The sheet's source while Listen plays

extension ReaderModel {
    /// Listen is open with a sentence being spoken (or just heard, while paused), so a portion can start there.
    var portionCanStartSpoken: Bool {
        guard let session = listenSession, session.isPresented else { return false }
        return session.pausedAtStop || session.markPosition != nil
    }

    /// A text PDF while Listen plays: the page being read. Paused at today's stop that is the
    /// stop page, and a new portion continues after it as it does after reading past it.
    var pdfSpokenPageIndex: Int? {
        guard let session = listenSession, session.isPresented else { return nil }
        return (session.markPosition?.passage.locator ?? session.passage?.locator).flatMap(PDFLocator.pageIndex)
    }

    /// Where a portion set while listening starts: before the first character of the sentence
    /// being spoken. Paused at today's stop, the next portion starts at that stop.
    func portionSpokenFrom() async throws -> PortionPlace {
        guard let session = listenSession else { throw PortionError.unavailable }
        if session.pausedAtStop, let book, let stop = library.portions?.today(book.fingerprint)?.stop, stop.locator.hasPrefix("epubcfi(") {
            return stop
        }
        guard let position = session.markPosition else { throw PortionError.unmatched }
        let start: String
        do { start = try await spokenSentenceStart(position) } catch is CancellationError { throw CancellationError() }
        catch { throw PortionError.unmatched }
        guard let place = try await portionPlace(at: start) else { throw PortionError.unmatched }
        return place
    }

    /// Minutes of listening from `from`, at Leaf's speaking pace and the playback speed. The stop is
    /// always after a whole sentence; when none fits, the preview names the first longer end in `longer`
    /// and can't be marked itself.
    func previewSpoken(_ minutes: Int, from: PortionPlace, pace: ReadAloudPace, speed: Double) async throws -> PortionPreview {
        let latin = pace.unitsPerSecond("latin") * speed, cjk = pace.unitsPerSecond("cjk") * speed
        var limit = Int(Double(minutes * 60) * max(latin, cjk) * 1.25) + 2_000
        var found: (text: PortionText, fits: Placement?, longer: Placement?)?
        for _ in 0..<6 {
            let text = try await portionText(from: from, limit: limit)
            try Task.checkCancellation()
            let placed = PortionPlacer.placeSpoken(text: text.text, paragraphEnds: text.paragraphEnds, chapterEnds: text.chapterEnds,
                                                   reachesEnd: text.reachesEnd, minutes: minutes,
                                                   latinUnitsPerSecond: latin, cjkUnitsPerSecond: cjk)
            found = (text, placed.fits, placed.longer)
            guard !text.reachesEnd, text.text.utf16.count >= limit / 2 else { break }
            if placed.fits == nil, placed.longer != nil { break }
            if let fits = placed.fits {
                // The whole window may still fit the minutes: look further before settling.
                let whole = PortionPlacer.placeSpoken(text: text.text, paragraphEnds: text.paragraphEnds, chapterEnds: text.chapterEnds,
                                                      reachesEnd: true, minutes: minutes, latinUnitsPerSecond: latin, cjkUnitsPerSecond: cjk)
                guard whole.fits?.toEnd == true || fits.offset == 0 else { break }
            }
            limit *= 2
        }
        guard let found else { throw PortionError.unmatched }
        func preview(_ placement: Placement) async throws -> PortionPreview {
            guard placement.offset > 0, let stop = try await portionPlace(from: from, offset: placement.offset) else { throw PortionError.unmatched }
            try Task.checkCancellation()
            return PortionPreview(amount: .minutes(minutes), startKind: .spoken, from: from, stop: stop, toEnd: placement.toEnd,
                                  aboutMinutes: placement.aboutMinutes,
                                  endsAt: placement.toEnd ? "the end of the book" : placement.kind.endsAt)
        }
        if let fits = found.fits, fits.offset > 0 {
            lastPortionPlacement = fits
            return try await preview(fits)
        }
        if let longer = found.longer, longer.offset > 0 {
            let offered = try await preview(longer)
            lastPortionPlacement = longer
            return PortionPreview(amount: .minutes(minutes), startKind: .spoken, from: from, stop: from, toEnd: false,
                                  aboutMinutes: nil, endsAt: "", longer: offered)
        }
        if found.text.reachesEnd && found.text.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw PortionError.atEnd }
        throw PortionError.unmatched
    }
}

// MARK: Listen and today's stop

/// Connects Listen to the open book's portion: arms the pause when it was chosen on this
/// device, otherwise only watches for the stop being heard; passes the stop when it is heard;
/// keeps a date plan's reached place from speech; and tells the player what to show.
@MainActor final class ReaderPortionListen: ObservableObject {
    /// What the player shows about today's stop.
    enum Status: Equatable {
        /// Listen paused once at the stop; Keep listening carries on.
        case pausedAtStop
        /// The pause was chosen here and the stop is still to come.
        case willPause
        /// A stop set while reading or on another device: shown, with "Pause there".
        case pauseThere
        /// Heard or read through today.
        case past
    }

    private weak var audio: ReadAloudSession?
    private weak var keeper: ReaderPortion?
    private weak var model: ReaderModel?
    private var subscriptions: Set<AnyCancellable> = []
    /// What was last given to the session: the armed stop, and the stop only watched.
    private var applied: (armed: String?, observed: String?) = (nil, nil)
    private var lastReachedAt = Date.distantPast
    let defaults: UserDefaults
    /// How often a reached place is taken from speech, at most.
    var reachedInterval: TimeInterval = 10

    init(defaults: UserDefaults = ReaderModel.portionDefaults) { self.defaults = defaults }

    func attach(audio: ReadAloudSession, keeper: ReaderPortion, model: ReaderModel) {
        self.audio = audio; self.keeper = keeper; self.model = model
        model.listenSession = audio
        audio.onStopHeard = { [weak self] _, _ in self?.heard() }
        subscriptions = []
        let changes: [AnyPublisher<Void, Never>] = [
            keeper.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            audio.$state.map { _ in () }.eraseToAnyPublisher(),
            audio.$pausedAtStop.map { _ in () }.eraseToAnyPublisher(),
            audio.$isPresented.map { _ in () }.eraseToAnyPublisher(),
            model.$portionStopState.map { _ in () }.eraseToAnyPublisher()
        ]
        // Published values change after their will-change signal: look once they have.
        Publishers.MergeMany(changes).receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.refresh() }
            .store(in: &subscriptions)
        refresh()
    }

    /// Today's stop while it is still to come: shown here, placed, not yet passed.
    private var upcoming: (portion: TodaysPortion, stop: PortionPlace)? {
        guard let keeper, let portion = keeper.portion, let stop = keeper.shownStop, !stop.locator.isEmpty,
              !keeper.unmatched, portion.passedAt == nil else { return nil }
        return (portion, stop)
    }

    /// Gives the session today's stop: armed when the pause was chosen here, watched otherwise.
    /// A merge from sync changes the stop the session watches, never its playing state.
    func refresh() {
        var wanted: (armed: String?, observed: String?) = (nil, nil)
        if let (portion, stop) = upcoming {
            wanted = PortionListenChoice.pauses(portion.id, defaults: defaults) ? (stop.locator, nil) : (nil, stop.locator)
        }
        if wanted != applied, let audio {
            applied = wanted
            // Arm before letting go of the watched stop, so the session never sees no stop between.
            if wanted.armed != nil { audio.stopLocator = wanted.armed; audio.observedStopLocator = wanted.observed }
            else { audio.observedStopLocator = wanted.observed; audio.stopLocator = nil }
        }
        let next = status
        if next != shownStatus { shownStatus = next }
    }

    /// The status the player last drew.
    @Published private(set) var shownStatus: Status?

    var status: Status? {
        guard let audio, audio.isPresented, [.loading, .playing, .paused].contains(audio.state),
              let keeper, let portion = keeper.portion, keeper.shownStop != nil, !keeper.unmatched else { return nil }
        if audio.pausedAtStop { return .pausedAtStop }
        if portion.passedAt != nil { return .past }
        if PortionListenChoice.pauses(portion.id, defaults: defaults) { return .willPause }
        // A stop the screen has already left is not offered.
        return model?.portionStopState == .past ? nil : .pauseThere
    }

    /// "Pause there": the reader chose, on this device, to pause at a stop set while reading or elsewhere.
    func pauseThere() {
        guard let (portion, _) = upcoming else { return }
        PortionListenChoice.choose(portion.id, defaults: defaults)
        refresh()
    }

    /// Keep listening, from the player: carries on with the next unheard words.
    func keepListening() { audio?.resume() }

    /// Speech crossed today's stop: it was passed by hearing. Next and Previous never get here.
    private func heard() {
        guard let keeper, let portion = keeper.portion, keeper.markedFor == nil, portion.passedAt == nil else { return }
        try? keeper.store?.markPassed(keeper.fingerprint, portion: portion.id)
    }

    /// Each spoken stretch: a date plan's reached place follows speech, at most every `reachedInterval`.
    func noteSpoken(_ position: ReadAloudSpokenPosition) {
        guard let keeper, let model, keeper.record?.plan?.amount.isDatePlan == true,
              Date().timeIntervalSince(lastReachedAt) >= reachedInterval else { return }
        // A text PDF: the page being spoken, as turning to it would note it.
        if let page = PDFLocator.pageIndex(position.passage.locator) {
            guard let pageCount = model.pdfPortionPageCount, page < pageCount else { return }
            lastReachedAt = Date()
            keeper.store?.noteReached(keeper.fingerprint, place: PDFPortionPages.place(index: page, pageCount: pageCount))
            return
        }
        guard let segment = position.passage.segments?.last(where: { $0.offset <= position.offset }),
              let locator = PortionCFI.start(of: segment.locator) else { return }
        lastReachedAt = Date()
        Task { [weak keeper, weak model] in
            guard let model, let keeper, let place = try? await model.portionPlace(at: locator) else { return }
            keeper.store?.noteReached(keeper.fingerprint, place: place)
        }
    }
}
