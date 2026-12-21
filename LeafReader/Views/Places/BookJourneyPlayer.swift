import Foundation

/// Plays one book's journey (part 2 of Book journey): which frame or visit shows, the timer,
/// manual mode, the still map and what happens when the journal changes underneath.
///
/// It holds the journey in memory and nothing else: it writes nothing, asks for no location
/// and never touches the book, its position, Listen, Finished, goals or portions.
@MainActor
final class BookJourneyPlayer: ObservableObject {
    /// What shows: a frame on the timer, or one visit when stepping (manual mode, or paused).
    enum Position: Equatable {
        case frame(Int)
        case step(Int)
    }

    /// The map's state for the whole run.
    enum MapState: Equatable {
        /// The book has no place, so no map is ever made.
        case none
        /// Waiting for MapKit, at most `mapPatience`.
        case loading
        case ready
        /// Offline, failed or too slow: the fixed panel shows for the rest of the run.
        case unavailable
    }

    @Published private(set) var journey: BookJourney
    @Published private(set) var position: Position
    @Published private(set) var isPlaying = false
    /// Reduce Motion, VoiceOver or an accessibility text size: one visit per tap, no timer.
    @Published private(set) var isManual: Bool
    /// The timer ran out on the last frame.
    @Published private(set) var reachedEnd = false
    @Published private(set) var mapState: MapState
    /// The area the map opens on, fitted once to every visible pin when Play starts. It changes
    /// only when the pins themselves change (a hide, delete or restore).
    @Published var camera: ReadingMapCamera?
    /// Maps made during the run, for the test probe: a book with no place makes none.
    @Published private(set) var mapsMade = 0
    /// Set when no visible visit is left: the screen closes.
    @Published private(set) var isGone = false

    private var timer: Task<Void, Never>?
    private var mapWait: Task<Void, Never>?
    private let sleep: @Sendable (TimeInterval) async throws -> Void

    /// `manual`: start in manual mode. `sleep` waits on the timer; tests pass their own.
    init(journey: BookJourney, manual: Bool,
         sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        self.journey = journey
        self.isManual = manual
        self.sleep = sleep
        self.position = manual ? .step(0) : .frame(0)
        self.mapState = journey.hasPlaces ? .loading : .none
        self.camera = journey.hasPlaces ? Self.fit(journey) : nil
    }

    deinit {
        timer?.cancel()
        mapWait?.cancel()
    }

    // MARK: What shows

    var frame: BookJourney.Frame? {
        guard case .frame(let index) = position, journey.frames.indices.contains(index) else { return nil }
        return journey.frames[index]
    }
    /// The visit on screen: the step, or a single-visit frame's visit. Nil on a group frame.
    var step: BookJourney.Step? {
        switch position {
        case .step(let index): return journey.steps.indices.contains(index) ? journey.steps[index] : nil
        case .frame: return frame.flatMap { $0.isGroup ? nil : journey.steps[$0.firstStep] }
        }
    }
    /// The tiles now: the frame's or the step's.
    var tiles: [BookJourney.Tile] { frame?.tiles ?? step?.tiles ?? journey.finalTiles }
    /// The pins lit now.
    var litPins: Set<String> {
        if let frame { return Set(frame.pinIDs) }
        return Set(step?.pinID.map { [$0] } ?? [])
    }
    /// Whether this is a single-visit book: one still frame with Done.
    var isStill: Bool { journey.pacing == .still }
    /// Stepping one visit at a time: manual mode, a pause, or a still.
    var isStepping: Bool { if case .step = position { return true } else { return false } }
    /// "2 of 5": where the run is, counted in frames on the timer and in visits when stepping.
    var counter: (index: Int, count: Int) {
        switch position {
        case .frame(let index): return (index + 1, journey.frames.count)
        case .step(let index): return (index + 1, journey.steps.count)
        }
    }
    var isAtStart: Bool { counter.index == 1 }
    var isAtEnd: Bool { counter.index == counter.count }

    // MARK: Playing

    /// Starts the run: manual mode and a still wait on the reader, anything else plays.
    func start() {
        reachedEnd = false
        if isManual || isStill {
            position = isManual ? .step(0) : .frame(0)
            isPlaying = false
        } else {
            position = .frame(0)
            play()
        }
        waitForMap()
    }

    func togglePlay() { isPlaying ? pause() : play() }

    /// Plays on from what shows, or from the start once the run is over. Not in manual mode.
    func play() {
        guard !isManual, !isStill, !journey.frames.isEmpty else { return }
        if reachedEnd || (isStepping && isAtEnd) {
            reachedEnd = false
            position = .frame(0)
        } else if case .step(let index) = position {
            position = .frame(journey.frameIndex(ofStep: index) ?? 0)
        }
        isPlaying = true
        schedule()
    }

    /// Stops the timer. Pausing on a group opens its first visit.
    func pause() {
        timer?.cancel()
        timer = nil
        isPlaying = false
        if let frame { position = .step(frame.firstStep) }
    }

    func next() {
        switch position {
        case .frame(let index):
            guard index + 1 < journey.frames.count else { return }
            position = .frame(index + 1)
            if isPlaying { schedule() }
        case .step(let index):
            guard index + 1 < journey.steps.count else { return }
            position = .step(index + 1)
        }
    }

    func previous() {
        reachedEnd = false
        switch position {
        case .frame(let index):
            guard index > 0 else { return }
            position = .frame(index - 1)
            if isPlaying { schedule() }
        case .step(let index):
            guard index > 0 else { return }
            position = .step(index - 1)
        }
    }

    /// Reduce Motion, VoiceOver or an accessibility text size came on: the timer stops for good
    /// and the run goes on one visit per tap. Turning them off again leaves it paused.
    func setManual(_ manual: Bool) {
        guard manual, !isManual else { return }
        isManual = true
        pause()
    }

    /// The privacy cover came up (lock, another app, recording or mirroring): pause.
    func cover() { if isPlaying { pause() } }

    /// Stops everything when the screen closes.
    func stop() {
        timer?.cancel(); timer = nil
        mapWait?.cancel(); mapWait = nil
        isPlaying = false
    }

    private func schedule() {
        timer?.cancel()
        guard let frame else { return }
        let duration = frame.duration
        timer = Task { [weak self, sleep] in
            do { try await sleep(duration) } catch { return }
            self?.timerFired(frame: frame.id)
        }
    }

    /// The frame's time is up: on to the next, or the end of the run, which waits for Done.
    func timerFired(frame id: Int) {
        guard isPlaying, case .frame(let index) = position, index == id else { return }
        if index + 1 < journey.frames.count {
            position = .frame(index + 1)
            schedule()
        } else {
            timer = nil
            isPlaying = false
            reachedEnd = true
        }
    }

    // MARK: The map

    /// MapKit's news about the map.
    func mapEvent(_ event: ReadingMapCanvas.Event) {
        switch event {
        case .created: mapsMade += 1
        case .loaded: if mapState == .loading { mapState = .ready; mapWait?.cancel() }
        case .failed: if mapState != .none { mapState = .unavailable; mapWait?.cancel() }
        }
    }

    /// The map is treated as unavailable from now on (a test stands in for being offline).
    func mapUnavailable() { if mapState != .none { mapState = .unavailable } }

    private func waitForMap() {
        mapWait?.cancel()
        guard mapState == .loading else { return }
        mapWait = Task { [weak self, sleep] in
            do { try await sleep(BookJourneyMotion.mapPatience) } catch { return }
            guard let self, self.mapState == .loading else { return }
            self.mapState = .unavailable
        }
    }

    private static func fit(_ journey: BookJourney) -> ReadingMapCamera {
        .fit(journey.pins.map { BookJourneyMapPins.pin($0) })
    }

    // MARK: Changes

    /// The journal changed (a hide, delete, restore or rename): drop what is stale at once. The
    /// run goes on from the same visit when it is still there, else the one after it; the map
    /// is fitted again only when the pins changed. Nil closes the screen.
    func update(_ new: BookJourney?) {
        guard let new else {
            stop()
            isGone = true
            return
        }
        guard new.fingerprint != journey.fingerprint else { return }
        let oldStep: Int = {
            switch position {
            case .step(let index): return index
            case .frame(let index): return journey.frames.indices.contains(index) ? journey.frames[index].firstStep : 0
            }
        }()
        let oldID = journey.steps.indices.contains(oldStep) ? journey.steps[oldStep].id : nil
        let laterIDs = journey.steps.dropFirst(oldStep).map(\.id)
        let pinsChanged = new.pins != journey.pins
        journey = new
        // The same visit, or the first later one that is still there, or the last.
        let index = new.steps.firstIndex { $0.id == oldID }
            ?? laterIDs.lazy.compactMap { id in new.steps.firstIndex { $0.id == id } }.first
            ?? max(0, new.steps.count - 1)
        if isStepping || isStill || reachedEnd {
            position = new.pacing == .still && !isManual ? .frame(0) : .step(index)
        } else {
            position = .frame(new.frameIndex(ofStep: index) ?? 0)
        }
        if new.pacing == .still, isPlaying { pause(); position = isManual ? .step(0) : .frame(0) }
        if isPlaying { schedule() }
        if pinsChanged {
            camera = new.hasPlaces ? Self.fit(new) : nil
            if !new.hasPlaces { mapState = .none; mapWait?.cancel() }
        }
    }
}

/// The page's pins as the map draws them.
enum BookJourneyMapPins {
    static func pin(_ place: BookPlaces.Place, lit: Bool = false) -> ReadingMapPin {
        ReadingMapPin(id: place.id, coordinate: .init(latitude: place.latitude, longitude: place.longitude), radius: place.radius,
                      title: place.title, emphasis: lit, titleIsMapName: !place.isPersonalName)
    }
}
