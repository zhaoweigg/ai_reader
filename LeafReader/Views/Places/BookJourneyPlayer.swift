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
    /// The area the map shows, as MapKit reports it once a move settles. It opens on `overview`.
    @Published var camera: ReadingMapCamera?
    /// Every visible pin, fitted once when Play starts. It changes only when the pins themselves
    /// change (a hide, delete or restore).
    @Published private(set) var overview: ReadingMapCamera?
    /// What the position shows once every effect has settled: arcs, camera, glow and turning tiles.
    @Published private(set) var scene = BookJourneyMotion.Scene()
    /// What plays on the way to `scene`, only while the timer runs. Nil once it has settled or
    /// anything interrupted it.
    @Published private(set) var effect: BookJourneyMotion.Effect?
    /// The last move asked of the map.
    @Published private(set) var move: ReadingMapMove?
    /// Where the map was last asked to look.
    @Published private(set) var shownView: BookJourneyMotion.View = .overview
    /// When the frame on the timer started, for the playback line.
    @Published private(set) var frameStart: Date?
    /// Glides made during the run, for the test probe.
    @Published private(set) var glides = 0
    /// Maps made during the run, for the test probe: a book with no place makes none.
    @Published private(set) var mapsMade = 0
    /// Set when no visible visit is left: the screen closes.
    @Published private(set) var isGone = false

    private var timer: Task<Void, Never>?
    private var mapWait: Task<Void, Never>?
    private var effectEnd: Task<Void, Never>?
    /// MapKit has finished loading what it shows: a glide may start. A map still loading, or slow,
    /// stays at the overview instead.
    private var mapIdle = false
    /// A test stands in for a slow network: the map never counts as idle.
    private var mapSlow = false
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
        self.overview = camera
        self.scene = BookJourneyMotion.scene(journey, at: position, calm: manual)
    }

    deinit {
        timer?.cancel()
        mapWait?.cancel()
        effectEnd?.cancel()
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
    /// How far through its time the frame on the timer is at `date`: 0…1, and 1 when not playing.
    func frameFraction(at date: Date) -> Double {
        guard isPlaying, let frameStart, let frame, frame.duration > 0 else { return 1 }
        return min(1, max(0, date.timeIntervalSince(frameStart) / frame.duration))
    }
    var isAtEnd: Bool { counter.index == counter.count }

    // MARK: Playing

    /// Starts the run: manual mode and a still wait on the reader, anything else plays.
    func start() {
        reachedEnd = false
        if isManual || isStill {
            position = isManual ? .step(0) : .frame(0)
            isPlaying = false
            show(arriving: false)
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
        // From the start, the first visit arrives; resuming does not replay what already showed.
        var arriving = position == .frame(0) && !isPlaying
        if reachedEnd || (isStepping && isAtEnd) {
            reachedEnd = false
            position = .frame(0)
            arriving = true
        } else if case .step(let index) = position {
            position = .frame(journey.frameIndex(ofStep: index) ?? 0)
            arriving = false
        }
        isPlaying = true
        schedule()
        show(arriving: arriving)
    }

    /// Stops the timer. Pausing on a group opens its first visit.
    func pause() {
        timer?.cancel()
        timer = nil
        isPlaying = false
        frameStart = nil
        if let frame { position = .step(frame.firstStep) }
        show(arriving: false)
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
        show(arriving: false)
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
        show(arriving: false)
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

    /// Stops everything when the screen closes: no effect may show after it.
    func stop() {
        timer?.cancel(); timer = nil
        mapWait?.cancel(); mapWait = nil
        dropEffect()
        isPlaying = false
        frameStart = nil
    }

    private func schedule() {
        timer?.cancel()
        guard let frame else { return }
        let duration = frame.duration
        frameStart = Date()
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
            show(arriving: true)
        } else {
            timer = nil
            isPlaying = false
            reachedEnd = true
            frameStart = nil
        }
    }

    // MARK: Motion

    /// The position changed. `arriving` (on the timer only) plays its effects on the way;
    /// anything else, a pause, a step, Calm playback, a changed journal, shows the settled visit
    /// at once and drops whatever was still playing.
    private func show(arriving: Bool) {
        dropEffect()
        let calm = isManual
        let scene = BookJourneyMotion.scene(journey, at: position, calm: calm)
        self.scene = scene
        let animate = arriving && isPlaying && !calm
        let mapShown = journey.hasPlaces && mapState != .unavailable
        let canGlide = mapShown && mapState == .ready && mapIdle && !mapSlow
        // Not ready: the map stays at the overview for this frame. It never waits or zooms late.
        var view = scene.view
        if view != shownView, case .glide = view, !canGlide { view = .overview }
        var glided = false
        if view != shownView, let overview {
            glided = animate && scene.travel && canGlide
            let start = Date()
            move = ReadingMapMove(camera: BookJourneyMotion.camera(view, journey: journey, overview: overview),
                                  deadline: glided ? start.addingTimeInterval(BookJourneyMotion.glideLength) : nil)
            shownView = view
            if glided { glides += 1 }
        }
        guard animate else { return }
        let beat = BookJourneyMotion.beat(travel: scene.travel)
        let index: Int = { if case .frame(let index) = position { return index } else { return 0 } }()
        let effect = BookJourneyMotion.Effect(start: Date(), beat: beat,
                                              arc: mapShown ? scene.newest : nil,
                                              glowPin: mapShown ? scene.glowPin : nil,
                                              turning: scene.turning,
                                              before: BookJourneyMotion.before(journey, frame: index))
        self.effect = effect
        effectEnd = Task { [weak self, sleep] in
            do { try await sleep(beat.end) } catch { return }
            guard let self, self.effect?.id == effect.id else { return }
            self.effect = nil
        }
    }

    private func dropEffect() {
        effectEnd?.cancel(); effectEnd = nil
        effect = nil
    }

    // MARK: The map

    /// MapKit's news about the map.
    func mapEvent(_ event: ReadingMapCanvas.Event) {
        switch event {
        case .created: mapsMade += 1
        case .loading: mapIdle = false
        case .loaded:
            mapIdle = true
            if mapState == .loading { mapState = .ready; mapWait?.cancel() }
        case .failed:
            mapIdle = false
            if mapState != .none { mapState = .unavailable; mapWait?.cancel() }
        }
    }

    /// The map is treated as unavailable from now on (a test stands in for being offline).
    func mapUnavailable() { if mapState != .none { mapState = .unavailable } }

    /// The map loads but never finishes (a test stands in for a slow network): no glide starts.
    func mapIsSlow() { mapSlow = true }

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
            overview = camera
            // Back to the new overview at once; `show` moves on from there.
            if let camera { move = ReadingMapMove(camera: camera, deadline: nil) }
            shownView = .overview
            if !new.hasPlaces { mapState = .none; mapWait?.cancel() }
        }
        // Stale glows, arcs and turns go at once; the visit shows settled.
        show(arriving: false)
    }
}

/// The page's pins as the map draws them.
enum BookJourneyMapPins {
    static func pin(_ place: BookPlaces.Place, lit: Bool = false) -> ReadingMapPin {
        ReadingMapPin(id: place.id, coordinate: .init(latitude: place.latitude, longitude: place.longitude), radius: place.radius,
                      title: place.title, emphasis: lit, titleIsMapName: !place.isPersonalName)
    }
}
