import Combine
import CoreLocation
import UIKit

/// A place in a book the reader actually reached: a page turned to, a screen scrolled
/// to, a PDF page, or a sentence that was spoken.
struct CapturePosition: Equatable {
    var locator: String
    var fraction: Double
    /// The contents entry (`Chapter.id`) it is in; a PDF page's locator.
    var chapterID: String
    var chapter: String
    /// PDF: the physical page, from 1.
    var page: Int?
    /// The edition only reports approximate progress.
    var isApproximate = false
}

/// One location observation. It lives in memory just long enough to choose a coarse area.
struct PlaceFix: Equatable {
    var latitude: Double
    var longitude: Double
    /// Metres; negative when the fix is invalid.
    var accuracy: Double
    var timestamp: Date
}

enum PlaceAuthorization: Equatable { case notDetermined, denied, allowed }

/// Where fixes come from: Core Location in the app, a script in tests.
@MainActor
protocol PlaceLocating: AnyObject {
    var authorization: PlaceAuthorization { get }
    var onAuthorizationChange: (() -> Void)? { get set }
    /// Asks for While Using access. Only ever called while the reader has the feature on.
    func requestPermission()
    /// One fix, or nil when none could be had. `fine` asks for enough accuracy to tell a spot.
    func requestFix(fine: Bool, _ completion: @escaping (PlaceFix?) -> Void)
    /// Forgets a request in flight; its completion is not called.
    func cancel()
}

/// The rounded cells that fixes are sorted into. An area's id is its cell, so a return
/// visit lands on the same area, and the centre saved is the cell's, never the fix.
enum PlaceAreaGrid {
    /// The radius an area of this precision claims, in metres. The setup screen describes the
    /// cell (`edge`), which is about 1 km across for a neighbourhood and 200 m for a spot.
    static func radius(_ precision: ReadingArea.Precision) -> Double {
        switch precision {
        case .spot: return 150
        case .neighbourhood: return 750
        case .city: return 5_000
        case .region: return 50_000
        }
    }
    /// The side of a cell: its half-diagonal fits inside the radius.
    static func edge(_ precision: ReadingArea.Precision) -> Double { radius(precision) * 4 / 3 }
    /// The finest precision, no finer than the reader chose, whose area is at least as
    /// broad as the fix is uncertain. Nil when the fix is too uncertain to place at all.
    static func precision(accuracy: Double, wanted: ReadingArea.Precision) -> ReadingArea.Precision? {
        guard accuracy.isFinite, accuracy >= 0 else { return nil }
        let order: [ReadingArea.Precision] = [.spot, .neighbourhood, .city, .region]
        return order.drop { $0 != wanted }.first { radius($0) >= accuracy }
    }
    static func cell(latitude: Double, longitude: Double, precision: ReadingArea.Precision) -> (id: String, latitude: Double, longitude: Double) {
        let metresPerDegree = 111_320.0
        let latitudeStep = edge(precision) / metresPerDegree
        let row = (latitude / latitudeStep).rounded(.down)
        let centreLatitude = (row + 0.5) * latitudeStep
        let longitudeStep = edge(precision) / (metresPerDegree * max(0.01, cos(centreLatitude * .pi / 180)))
        let column = (longitude / longitudeStep).rounded(.down)
        return ("\(precision.rawValue.prefix(1))\(Int(row))_\(Int(column))", centreLatitude, (column + 0.5) * longitudeStep)
    }
}

/// Where I read, capture: turns reading activity and a few foreground location fixes into
/// the journal's visits.
///
/// A **session** is activity in one book and one mode (reading or listening) until a pause,
/// leaving the reader, a lock or five idle minutes. Inside it a **range** is uninterrupted
/// progress; a jump starts a new range. A **checkpoint** pairs the position reached with a
/// fresh fix. What is read before a range's first checkpoint has no place. After one, reading
/// belongs to that area, however long it goes on, until a checkpoint somewhere else or the end
/// of the sitting. What is heard while Leaf is not in front is kept as "No place recorded".
///
/// Requests are budgeted: one at a session's first activity, one after about two minutes if
/// the reader has advanced, then at most one every ten minutes, and never more than five in
/// any half hour on this device. Nothing is requested unless the app is in front, and nothing
/// is recorded unless the reader turned this on, has not paused it, and location is allowed.
@MainActor
final class ReadingPlaceCapture: ObservableObject {
    struct Schedule: Equatable {
        /// After the first request, when the second may follow.
        var second: TimeInterval = 120
        /// Between later requests.
        var spacing: TimeInterval = 600
        /// Without progress for this long, the session is over.
        var idle: TimeInterval = 300
        /// How old a fix may be.
        var freshness: TimeInterval = 60
        /// Requests allowed on this device in any `window`.
        var ceiling = 5
        var window: TimeInterval = 1_800
        /// Progress is written to the journal at most this often between checkpoints.
        var saveInterval: TimeInterval = 30
    }
    enum Keys {
        static let enabled = "places.enabled", paused = "places.paused", precision = "places.precision", requests = "places.requests"
    }

    /// "Remember where I read" on this device.
    @Published private(set) var isEnabled: Bool
    /// "Pause on this device".
    @Published private(set) var isPaused: Bool
    /// "How precise": `.neighbourhood` or `.spot`. Applies to fixes from now on.
    @Published private(set) var precision: ReadingArea.Precision
    @Published private(set) var authorization: PlaceAuthorization
    /// When each location request was made, for the last half hour: the budget's own record.
    private(set) var requestLog: [Date]
    /// True when activity is being written to the journal.
    var isRecording: Bool { isEnabled && !isPaused && authorization == .allowed }

    private let journal: ReadingPlaceJournal
    private let locator: any PlaceLocating
    private let defaults: UserDefaults
    private let schedule: Schedule
    private let clock: () -> Date
    private let namer: (CLLocationCoordinate2D, Double) -> AreaLabel?
    private var isActive = true
    private var session: Session?
    private var generation = 0
    private var requestPending = false
    /// The system's question was put since access last changed.
    private var hasAskedForAccess = false
    /// The last area observed and when: a range that starts within a minute of it needs no new request.
    private var lastObservation: (area: String, at: Date)?
    private var editions: [String: PlaceEdition] = [:]
    private var observers: Set<AnyCancellable> = []

    private struct Session {
        var edition: String
        var mode: PlaceVisit.Mode
        var day: LocalDay
        /// Leaf was not in front; `setActive` ends the session either way, so this never changes.
        var inBackground = false
        var requests = 0
        var firstRequestAt: Date?
        var lastRequestAt: Date?
        /// The reader has read on since the first request went out.
        var hasAdvanced = false
        var lastProgressAt: Date
        var finishRequested = false
        var range: Range?
        var lastSavedAt = Date.distantPast
        var isDirty = false
        /// The saved place the book opened at, when this sitting began by reading on from it.
        var resumedAt: Double?
    }
    private struct Range {
        var start: CapturePosition
        var reached: CapturePosition
        /// The visit with a place, from its first checkpoint to its latest.
        var mapped: PlaceVisit?
        /// Where that visit began.
        var mappedStart: CapturePosition?
        var checkpointAt: Date?
        /// What was read since the latest checkpoint, or since the start: no place yet.
        var tail: PlaceVisit?
        var tailStart: CapturePosition
        /// Highlights made in this range, with where they are.
        var highlights: [(id: UUID, fraction: Double)] = []
        /// The highlights of an earlier visit this range goes on with.
        var carriedHighlights: [UUID] = []
        /// The reader reached the end of the book by reading, at this place in it.
        var finishedAt: Double?
        /// The reader paged back to before the last stretch and has not turned forward
        /// since. Nothing is asked or written until they do.
        var isLookingBack = false
    }

    init(journal: ReadingPlaceJournal, locator: any PlaceLocating, defaults: UserDefaults = .standard, schedule: Schedule = Schedule(),
         clock: @escaping () -> Date = Date.init,
         namer: @escaping (CLLocationCoordinate2D, Double) -> AreaLabel? = { OfflinePlaceNamer.label(for: $0, uncertainty: $1) },
         observesApp: Bool = true) {
        self.journal = journal; self.locator = locator; self.defaults = defaults; self.schedule = schedule; self.clock = clock; self.namer = namer
        isEnabled = defaults.bool(forKey: Keys.enabled)
        isPaused = defaults.bool(forKey: Keys.paused)
        precision = defaults.string(forKey: Keys.precision).flatMap(ReadingArea.Precision.init(rawValue:)) == .spot ? .spot : .neighbourhood
        authorization = locator.authorization
        requestLog = (defaults.array(forKey: Keys.requests) as? [Double] ?? []).map(Date.init(timeIntervalSince1970:))
        locator.onAuthorizationChange = { [weak self] in self?.authorizationChanged() }
        guard observesApp else { return }
        // Locking the phone or leaving the app closes the mapped range at once.
        NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.setActive(false) } }.store(in: &observers)
        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.setActive(true) } }.store(in: &observers)
    }

    // MARK: The reader's choices

    /// Turning it on asks for location access.
    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        if !enabled { endSession(); cancelRequest() }
        isEnabled = enabled
        defaults.set(enabled, forKey: Keys.enabled)
        authorization = locator.authorization
        if enabled, authorization == .notDetermined { askForAccess() }
    }
    /// Reading or listening starts. The switch can be on with the question never answered: the
    /// switch came back with a phone backup, iOS was told to forget its privacy answers, or the
    /// answer was "Allow Once". Leaf asks then, once, and only in front and not paused.
    func readingStarts() {
        guard isEnabled, !isPaused, isActive, authorization == .notDetermined, !hasAskedForAccess else { return }
        askForAccess()
    }
    private func askForAccess() {
        hasAskedForAccess = true
        locator.requestPermission()
    }
    /// Pausing stops requests and new entries at once, a fix in flight included. What was
    /// already read stays as it was recorded.
    func setPaused(_ paused: Bool) {
        guard paused != isPaused else { return }
        if paused { endSession(); cancelRequest() }
        isPaused = paused
        defaults.set(paused, forKey: Keys.paused)
    }
    func setPrecision(_ precision: ReadingArea.Precision) {
        let precision: ReadingArea.Precision = precision == .spot ? .spot : .neighbourhood
        guard precision != self.precision else { return }
        self.precision = precision
        defaults.set(precision.rawValue, forKey: Keys.precision)
    }

    // MARK: What the reader does

    /// What the journal should keep about a book: its title and outline. Kept in memory
    /// here and written with the book's first visit.
    func noteEdition(_ edition: PlaceEdition) { editions[edition.fingerprint] = edition }

    /// An ordinary page turn or scroll settled here, a PDF page changed by reading, or a
    /// sentence was spoken. `finishing` is true when this reading reached the book's end
    /// for the first time.
    /// `resumedAt`: the saved place the book opened at, with the first reading after opening.
    func activity(edition: String, mode: PlaceVisit.Mode, at position: CapturePosition, finishing: Bool = false, resumedAt: Double? = nil) {
        guard isRecording, position.fraction.isFinite else { endSession(); return }
        let now = clock()
        if let current = session, current.edition != edition || current.mode != mode || now.timeIntervalSince(current.lastProgressAt) > schedule.idle {
            endSession()
        }
        // A new session's first write waits for its first checkpoint, or half a minute.
        var session = self.session ?? Session(edition: edition, mode: mode, day: LocalDay(now), inBackground: !isActive, lastProgressAt: now, lastSavedAt: now, resumedAt: resumedAt)
        session.lastProgressAt = now
        if var range = session.range {
            if position.fraction >= range.reached.fraction {
                if range.isLookingBack {
                    // Turning forward again: like any stretch, this one starts on the first page reached.
                    if position.fraction > range.reached.fraction { range = Range(start: position, reached: position, tailStart: position); session.isDirty = true }
                } else if position.fraction > range.reached.fraction || position.locator != range.reached.locator {
                    if position.fraction > range.reached.fraction { session.hasAdvanced = true }
                    range.reached = position
                    session.isDirty = true
                }
                session.range = range
            } else if position.fraction < range.start.fraction {
                // Back before where this stretch began: that stretch is done. Paging back is
                // not reading; the next stretch starts when the reader turns forward again.
                self.session = session
                closeRange()
                session = self.session ?? session
                session.range = Range(start: position, reached: position, tailStart: position, isLookingBack: true)
            }
            // Looking back at pages inside the stretch changes nothing.
        } else {
            session.range = Range(start: position, reached: position, tailStart: position)
            session.isDirty = true
        }
        if finishing, mode == .read, let end = session.range?.reached.fraction { session.range?.finishedAt = end }
        self.session = session
        guard session.range?.isLookingBack != true else { return }
        considerFix(now, finishing: finishing && mode == .read)
        if let session = self.session, session.isDirty, now.timeIntervalSince(session.lastSavedAt) >= schedule.saveInterval { save(now) }
    }

    /// A search or contents jump, a seek, a link: the stretch being read ends here. Reading
    /// on from the destination starts another.
    func jump() {
        session?.resumedAt = nil
        guard session?.range != nil else { return }
        closeRange()
    }
    /// Playback paused, the reader was closed, or another book or mode took over.
    func stop() { endSession() }

    /// Settle the current visit before a history edit. A later fix must start a new visit.
    func finishBeforeHistoryChange() {
        endSession()
        cancelRequest()
    }

    /// The app came to the front, or the phone locked or the app left it. No fix is ever
    /// requested while it is not in front; speech that goes on is "Listened", with no place.
    func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        endSession()
        cancelRequest()
    }

    /// A highlight was made now, on this device, at `fraction` of the book being read. It
    /// joins the visit under way; an edit, an older highlight or a synced one never does.
    func highlightCreated(_ id: UUID, edition: String, fraction: Double) {
        guard isRecording, var session, session.edition == edition, session.range != nil else { return }
        session.range?.highlights.append((id, fraction))
        session.range?.isLookingBack = false
        session.isDirty = true
        self.session = session
        save(clock())
    }

    /// A highlight was removed: its link and its count go with it, whether or not recording is on.
    func highlightRemoved(_ id: UUID) {
        session?.range?.highlights.removeAll { $0.id == id }
        journal.unlinkHighlight(id)
    }

    // MARK: Requests

    private func considerFix(_ now: Date, finishing: Bool) {
        guard isActive, isRecording, !requestPending, var session, let range = session.range else { return }
        // An observation under a minute old is still fresh: a session's first checkpoint,
        // a stretch that has none yet, and the last page of a book can use it without
        // asking again.
        if let seen = lastObservation, now.timeIntervalSince(seen.at) <= schedule.freshness, let area = journal.contents.areas[seen.area],
           session.requests == 0 || range.mapped == nil || finishing {
            if session.requests == 0 {
                session.requests = 1; session.firstRequestAt = seen.at; session.lastRequestAt = seen.at; session.hasAdvanced = false
                self.session = session
            }
            checkpoint(area, observed: seen.at, now: now)
            return
        }
        var due: Bool
        if session.requests == 0 { due = true }
        else if session.requests == 1, let first = session.firstRequestAt {
            due = now.timeIntervalSince(first) >= schedule.second && session.hasAdvanced
        } else { due = now.timeIntervalSince(session.lastRequestAt ?? .distantPast) >= schedule.spacing }
        // Reaching the end by reading asks once more, whatever the spacing: "Finished here"
        // is only ever said of a fix taken on the last page. It still counts in the ceiling.
        if finishing, !session.finishRequested { due = true; session.finishRequested = true; self.session = session }
        guard due else { return }
        requestLog.removeAll { now.timeIntervalSince($0) >= schedule.window }
        guard requestLog.count < schedule.ceiling else { return }
        requestLog.append(now)
        defaults.set(requestLog.map(\.timeIntervalSince1970), forKey: Keys.requests)
        session.requests += 1
        if session.requests == 1 { session.firstRequestAt = now; session.hasAdvanced = false }
        session.lastRequestAt = now
        self.session = session
        requestPending = true
        let token = generation
        locator.requestFix(fine: precision == .spot) { [weak self] fix in self?.receive(fix, token: token) }
    }

    private func receive(_ fix: PlaceFix?, token: Int) {
        // A response that arrives after a pause, a lock, another book or a permission
        // change belongs to nothing and is dropped.
        guard token == generation else { return }
        requestPending = false
        let now = clock()
        guard let fix, isActive, isRecording, session?.range != nil, fix.accuracy >= 0,
              abs(now.timeIntervalSince(fix.timestamp)) <= schedule.freshness, let area = area(for: fix) else { return }
        let observed = min(now, fix.timestamp)
        lastObservation = (area.id, observed)
        checkpoint(area, observed: observed, now: now)
    }

    /// The coarse area a fix falls in: one the journal already has when the fix is inside
    /// it, otherwise the fix's cell. The fix itself goes no further than this.
    private func area(for fix: PlaceFix) -> ReadingArea? {
        guard let level = PlaceAreaGrid.precision(accuracy: fix.accuracy, wanted: precision),
              CLLocationCoordinate2DIsValid(CLLocationCoordinate2D(latitude: fix.latitude, longitude: fix.longitude)) else { return nil }
        let here = CLLocationCoordinate2D(latitude: fix.latitude, longitude: fix.longitude)
        let known = journal.contents.areas.values.filter { $0.precision == level }
            .map { ($0, OfflinePlaceNamer.distance(here, CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude))) }
            .filter { $0.1 <= $0.0.radius }
            .min { ($0.1, $0.0.id) < ($1.1, $1.0.id) }
        if let known { return known.0 }
        let cell = PlaceAreaGrid.cell(latitude: fix.latitude, longitude: fix.longitude, precision: level)
        if let existing = journal.contents.areas[cell.id] { return existing }
        let radius = PlaceAreaGrid.radius(level)
        return ReadingArea(id: cell.id, latitude: cell.latitude, longitude: cell.longitude, radius: radius, precision: level,
                           label: namer(CLLocationCoordinate2D(latitude: cell.latitude, longitude: cell.longitude), radius))
    }

    /// The reader is at the position reached, and is in `area`.
    private func checkpoint(_ area: ReadingArea, observed: Date, now: Date) {
        guard var session, var range = session.range else { return }
        let here = range.reached
        materialize(&range, session)
        var known = journal.contents
        if known.areas[area.id] == nil { known.areas[area.id] = area }
        if var mapped = range.mapped, known.samePlace(mapped.areaID, area.id) {
            // The same place again: everything read since the last checkpoint is part of this
            // visit (one visit per place a day). The stretch that had no place joins it.
            mapped.range = visitRange(from: range.mappedStart ?? here, to: here)
            range.mapped = mapped
            if let tail = range.tail { journal.delete(visit: tail.id) }
        } else if range.mapped == nil, let found = continued(by: opening(range, at: here, in: area, session), excluding: range.tail?.id,
                                                             in: area, resumedAt: session.resumedAt) {
            // A first checkpoint, in a place the book was read at earlier the same day with only
            // stretches with no place since: that visit goes on, with those stretches and what
            // was read in this sitting before this one.
            let (previous, between) = found
            var joined = previous
            for stretch in between { joined = joined.joined(with: stretch); journal.delete(visit: stretch.id) }
            let carried = joined.highlightIDs
            if let tail = range.tail {
                journal.delete(visit: tail.id)
                if range.tailStart.fraction != here.fraction { joined = joined.joined(with: tail) }
            }
            let earlier = previous.range
            range.mapped = joined.joined(with: PlaceVisit(edition: session.edition, day: session.day, mode: session.mode,
                                                          range: visitRange(from: here, to: here), areaID: area.id))
            range.mappedStart = CapturePosition(locator: earlier.start, fraction: earlier.startFraction, chapterID: earlier.chapterID,
                                                chapter: earlier.chapter, page: earlier.pages?.lowerBound, isApproximate: earlier.isApproximate)
            range.carriedHighlights = carried
        } else {
            // A first checkpoint, or another place. What was read since the last fix belongs to
            // the visit of that fix; before a sitting's first fix it keeps no place. A new visit
            // starts on this page.
            var finished = range.mapped
            if let tail = range.tail {
                if range.tailStart.fraction == here.fraction { journal.delete(visit: tail.id) }
                else if let mapped = finished { finished = mapped.joined(with: tail) }
                else { journal.record(tail); range.highlights.removeAll { tail.highlightIDs.contains($0.id) } }
            }
            if let mapped = finished { journal.record(mapped); range.highlights.removeAll { mapped.highlightIDs.contains($0.id) } }
            range.mapped = PlaceVisit(edition: session.edition, day: session.day, mode: session.mode, range: visitRange(from: here, to: here), areaID: area.id)
            range.mappedStart = here
            range.carriedHighlights = []
        }
        range.tail = nil
        range.tailStart = here
        range.checkpointAt = observed
        session.range = range
        self.session = session
        // A drifted fix that went on with a visit elsewhere in the same place makes no area of its own.
        if journal.contents.areas[area.id] == nil, range.mapped?.areaID == area.id { journal.save(area) }
        save(now)
    }

    /// This sitting as a visit in `area`, from its first page turned to `here`: what may go on
    /// with an earlier visit at its first checkpoint.
    private func opening(_ range: Range, at here: CapturePosition, in area: ReadingArea, _ session: Session) -> PlaceVisit {
        let start = range.tail != nil && range.tailStart.fraction != here.fraction ? range.tailStart : here
        return PlaceVisit(edition: session.edition, day: session.day, mode: session.mode, range: visitRange(from: start, to: here), areaID: area.id)
    }
    /// The visit a sitting's first checkpoint goes on with, and the stretches with no place
    /// between them that it takes in.
    private func continued(by fresh: PlaceVisit, excluding own: UUID?, in area: ReadingArea, resumedAt: Double?) -> (PlaceVisit, [PlaceVisit])? {
        var contents = journal.contents
        if contents.areas[area.id] == nil { contents.areas[area.id] = area }
        let book = contents.visits.filter { $0.edition == fresh.edition && $0.id != own }.sorted { $0.order < $1.order }
        return contents.joinTarget(for: fresh, among: book, resumedAt: resumedAt).map { ($0.target, $0.between) }
    }

    // MARK: Writing

    /// Brings the range's visits up to date in memory: the stretch past the latest
    /// checkpoint, which highlight belongs to which visit, and Finished here.
    private func materialize(_ range: inout Range, _ session: Session) {
        if range.reached.fraction > range.tailStart.fraction || range.mapped == nil {
            var tail = range.tail ?? PlaceVisit(edition: session.edition, day: session.day, mode: session.mode,
                                                range: visitRange(from: range.tailStart, to: range.reached), areaID: nil,
                                                inBackground: session.inBackground ? true : nil)
            tail.range = visitRange(from: range.tailStart, to: range.reached)
            range.tail = tail
        }
        // A highlight belongs to the mapped visit when it lies in the mapped passage.
        var mappedIDs: [UUID] = [], tailIDs: [UUID] = []
        for highlight in range.highlights {
            if let mapped = range.mapped, range.tail == nil || (mapped.range.startFraction - Self.slack...mapped.range.endFraction + Self.slack).contains(highlight.fraction) {
                mappedIDs.append(highlight.id)
            } else { tailIDs.append(highlight.id) }
        }
        range.mapped?.highlightIDs = range.carriedHighlights + mappedIDs
        range.tail?.highlightIDs = tailIDs
        // The mapped visit only ever ends at a checkpoint, so it reaches the last page
        // only when a fix was taken there.
        if let end = range.finishedAt, let mapped = range.mapped, mapped.range.endFraction >= end - Self.slack { range.mapped?.finishedHere = true }
    }
    /// Writes the visits of the range under way as they stand now.
    private func save(_ now: Date) {
        guard var session, var range = session.range else { return }
        if let edition = editions[session.edition], journal.contents.editions[session.edition] != edition { journal.save(edition) }
        materialize(&range, session)
        // What was read after the sitting's last fix is part of its visit there, unless a later
        // fix somewhere else ends that visit first (the checkpoint then writes it with no place).
        if let mapped = range.mapped { journal.record(range.tail.map { mapped.joined(with: $0) } ?? mapped) }
        else if let tail = range.tail { journal.record(tail) }
        session.range = range
        session.lastSavedAt = now
        session.isDirty = false
        self.session = session
    }
    private func closeRange() {
        guard let range = session?.range else { return }
        if !range.isLookingBack { save(clock()) }
        session?.range = nil
    }
    private func endSession() {
        guard session != nil else { return }
        closeRange()
        session = nil
        generation += 1
        requestPending = false
    }
    /// The reader paused or turned this off, the app left the front, or access changed:
    /// a fix in flight is forgotten, and so is the last observation, because the device
    /// may be somewhere else when reading goes on.
    private func cancelRequest() {
        generation += 1
        requestPending = false
        lastObservation = nil
        locator.cancel()
    }
    private func authorizationChanged() {
        let value = locator.authorization
        guard value != authorization else { return }
        // Recording stops when access is refused or taken away; a fix in flight is dropped.
        endSession(); cancelRequest()
        authorization = value
        hasAskedForAccess = false
    }

    private static let slack = 0.000_5
    private func visitRange(from start: CapturePosition, to end: CapturePosition) -> VisitRange {
        VisitRange(start: start.locator, end: end.locator, startFraction: start.fraction, endFraction: end.fraction,
                   chapterID: start.chapterID, endChapterID: end.chapterID, chapter: start.chapter,
                   pages: start.page.flatMap { first in end.page.map { min(first, $0)...max(first, $0) } },
                   isApproximate: start.isApproximate || end.isApproximate)
    }
}

/// Core Location, asked for one fix at a time and only while the app is in use. There is
/// no continuous updating, no background mode and no geocoder here.
@MainActor
final class SystemPlaceLocator: NSObject, PlaceLocating, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var completion: ((PlaceFix?) -> Void)?
    var onAuthorizationChange: (() -> Void)?

    override init() {
        super.init()
        manager.delegate = self
    }
    var authorization: PlaceAuthorization {
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways: return .allowed
        case .notDetermined: return .notDetermined
        default: return .denied
        }
    }
    #if DEBUG
    /// For UI tests: every request made to Core Location, and those made while the app was not in front.
    private(set) static var requestCount = 0, requestsWhileInactive = 0
    #endif
    func requestPermission() { manager.requestWhenInUseAuthorization() }
    func requestFix(fine: Bool, _ completion: @escaping (PlaceFix?) -> Void) {
        #if DEBUG
        Self.requestCount += 1
        if UIApplication.shared.applicationState != .active { Self.requestsWhileInactive += 1 }
        #endif
        self.completion = completion
        manager.desiredAccuracy = fine ? kCLLocationAccuracyNearestTenMeters : kCLLocationAccuracyHundredMeters
        manager.requestLocation()
    }
    func cancel() { completion = nil; manager.stopUpdatingLocation() }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let fix = locations.last.map { PlaceFix(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude, accuracy: $0.horizontalAccuracy, timestamp: $0.timestamp) }
        Task { @MainActor in self.finish(fix) }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in self.finish(nil) }
    }
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in self.onAuthorizationChange?() }
    }
    private func finish(_ fix: PlaceFix?) {
        let completion = completion
        self.completion = nil
        completion?(fix)
    }
}
