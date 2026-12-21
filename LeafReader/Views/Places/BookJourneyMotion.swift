import MapKit
import SwiftUI

/// Every timing, transition and animation of the Book journey player, in one place, so a
/// redesign of how playback moves changes this file. How long each frame plays and how
/// visits are grouped are part 1's rules (`BookJourney.Rules`); the player only waits them out.
///
/// Playback (part 4) moves inside each 3-second frame: the map glides from city to city, a thin
/// arc shows the reading order, the pin warms once, and a page turns inside this visit's tiles.
/// It is silent. Calm playback (Reduce Motion, VoiceOver, the accessibility text sizes) never
/// animates: it stays at the overview with the arcs so far drawn and the tiles complete.
///
/// What a visit looks like once everything has settled is `scene(_:at:calm:)`, a pure function
/// of the journey and the position, so a pause, a step, the privacy cover or a changed journal
/// can show it at once. What plays on the way there is an `Effect`, which lives only while the
/// timer runs and is dropped, never replayed, the moment anything interrupts it.
enum BookJourneyMotion {
    /// How long the map may take to load before the run shows "Map unavailable" to the end.
    static let mapPatience: TimeInterval = 2

    /// Moving from one frame or visit to the next. The caption, the stage and the tiles change at
    /// once; the motion is the glide, arc, glow and page turn below.
    static func frameChange(manual: Bool) -> Animation? { nil }

    /// The chapter row bringing the active tiles into view.
    static func tileScroll(manual: Bool) -> Animation? { manual ? nil : .easeInOut(duration: 0.35) }

    // MARK: Timing inside a 3-second frame

    /// The camera's move between two cities, and the arc drawn during it.
    static let glideLength: TimeInterval = 0.8
    /// A glide comes at most this much closer than the fitted overview.
    static let closestGlide = 2.0
    /// How far a glide's view leans toward the arriving city, as a share of the way from the
    /// middle of the two cities to it.
    static let glideLean = 0.12
    /// A move that would have less than this left to run is shown where it ends instead.
    static let tooLateToMove: TimeInterval = 0.15

    /// A stretch of the frame, in seconds from its start.
    struct Window: Equatable {
        let start: TimeInterval
        let end: TimeInterval
        /// 0 before, 1 after, eased in between.
        func progress(_ elapsed: TimeInterval) -> Double {
            guard end > start else { return elapsed >= end ? 1 : 0 }
            let linear = min(1, max(0, (elapsed - start) / (end - start)))
            return linear * linear * (3 - 2 * linear)
        }
    }

    /// When each effect runs inside the frame.
    struct Beat: Equatable {
        /// The camera's glide and the arc's drawing: only when the visit travels from another city.
        let travel: Window?
        /// The amber glow: up from `glow.start`, brightest at `glowPeak`, gone at `glow.end`.
        let glow: Window
        let glowPeak: TimeInterval
        /// The paper edge crossing this visit's tiles.
        let turn: Window
        /// Everything has settled.
        var end: TimeInterval { max(glow.end, turn.end, travel?.end ?? 0) }

        /// 0…1 of the glow's light at `elapsed`.
        func glowLevel(_ elapsed: TimeInterval) -> Double {
            guard elapsed > glow.start, elapsed < glow.end else { return 0 }
            return elapsed <= glowPeak ? Window(start: glow.start, end: glowPeak).progress(elapsed)
                : 1 - Window(start: glowPeak, end: glow.end).progress(elapsed)
        }
    }

    /// With a glide, the glow and the page turn wait for the arrival: the glow starts at 0.6 s and
    /// peaks as the camera arrives at 0.8 s, and the tile settles by 1.2 s, leaving 1.8 s still.
    /// Without one, the glow peaks at 0.2 s and is gone by 0.5 s, and the page turns 0.06–0.6 s.
    static func beat(travel: Bool) -> Beat {
        travel
            ? Beat(travel: Window(start: 0, end: glideLength), glow: Window(start: 0.6, end: 1.2), glowPeak: 0.8,
                   turn: Window(start: 0.6, end: 1.2))
            : Beat(travel: nil, glow: Window(start: 0, end: 0.5), glowPeak: 0.2, turn: Window(start: 0.06, end: 0.6))
    }

    // MARK: What a visit shows once settled

    /// A thin curve from one pin to the next in reading order. Never a road: Leaf records no route.
    struct Arc: Hashable {
        let from: String
        let to: String
        /// The visit that arrived over it.
        let step: Int
        var id: String { from + ">" + to }
    }

    /// Where the map looks.
    enum View: Equatable {
        /// Every visible pin, as fitted when Play started.
        case overview
        /// Close enough to see both cities of the last move, leaning toward the arriving one.
        case glide(from: String, to: String)
    }

    struct Scene: Equatable {
        /// Every arc drawn so far, the newest last.
        var arcs: [Arc] = []
        /// The arc this visit drew, shown strong; earlier ones stay faint.
        var newest: Arc?
        var view: View = .overview
        /// The visit arrives from a different city than the single visit before it.
        var travel = false
        /// The pin that warms as the visit arrives.
        var glowPin: String?
        /// The tiles the page turns across: this visit's.
        var turning: Set<Int> = []
        /// The last visit: the totals line and every arc show.
        var isLast = false
    }

    /// The one visit on screen, or nil on a group frame.
    static func visit(_ journey: BookJourney, at position: BookJourneyPlayer.Position) -> Int? {
        switch position {
        case .step(let index): return journey.steps.indices.contains(index) ? index : nil
        case .frame(let index):
            guard journey.frames.indices.contains(index), !journey.frames[index].isGroup else { return nil }
            return journey.frames[index].firstStep
        }
    }

    /// What showed just before: the frame before on the timer, the visit before when stepping.
    static func previous(_ position: BookJourneyPlayer.Position) -> BookJourneyPlayer.Position? {
        switch position {
        case .step(let index): return index > 0 ? .step(index - 1) : nil
        case .frame(let index): return index > 0 ? .frame(index - 1) : nil
        }
    }

    static func isLast(_ journey: BookJourney, _ position: BookJourneyPlayer.Position) -> Bool {
        switch position {
        case .step(let index): return index == journey.steps.count - 1
        case .frame(let index): return index == journey.frames.count - 1
        }
    }

    /// Every arc, each direction once, in reading order. An arc joins two adjacent visible visits
    /// at different known pins, so it never crosses a visit with no place. On the timer
    /// (`timer`), both visits must play alone: a group never draws a sequence.
    static func arcs(_ journey: BookJourney, timer: Bool) -> [Arc] {
        var arcs: [Arc] = []
        var seen = Set<String>()
        for index in journey.steps.indices.dropFirst() {
            guard let from = journey.steps[index - 1].pinID, let to = journey.steps[index].pinID, from != to else { continue }
            if timer {
                let alone = { (step: Int) in journey.frameIndex(ofStep: step).map { !journey.frames[$0].isGroup } ?? false }
                guard alone(index - 1), alone(index) else { continue }
            }
            let arc = Arc(from: from, to: to, step: index)
            if seen.insert(arc.id).inserted { arcs.append(arc) }
        }
        return arcs
    }

    /// What `position` shows once every effect has settled. Calm playback stays at the overview
    /// with no glow or page turn, but draws the arcs so far.
    static func scene(_ journey: BookJourney, at position: BookJourneyPlayer.Position, calm: Bool) -> Scene {
        var scene = Scene()
        let timer: Bool = { if case .frame = position { return true } else { return false } }()
        let visit = Self.visit(journey, at: position)
        // Arcs so far: up to this visit, or up to the group's last visit.
        let reached: Int = {
            switch position {
            case .step(let index): return index
            case .frame(let index): return journey.frames.indices.contains(index) ? journey.frames[index].steps.upperBound : -1
            }
        }()
        scene.arcs = arcs(journey, timer: timer).filter { $0.step <= reached }
        scene.isLast = isLast(journey, position)
        guard let visit else { return scene }
        scene.newest = scene.arcs.last { $0.step == visit }
        guard !calm else { return scene }
        let pin = journey.steps[visit].pinID
        let before = previous(position).flatMap { Self.visit(journey, at: $0) }.map { journey.steps[$0].pinID }
        let from = before ?? nil
        if let pin, let from, from != pin { scene.travel = true }
        // Warms when the active pin changes, or when the map comes back after a visit with no place.
        if let pin, from != pin { scene.glowPin = pin }
        scene.turning = Set(journey.steps[visit].tiles.filter(\.isActive).map(\.id))
        scene.view = view(journey, at: position)
        return scene
    }

    /// The camera for a visit: the glide after a move between cities, kept while the visit stays
    /// at the same pin, and the overview otherwise. The last visit pulls back to every pin; a
    /// visit with no place resets the camera behind its panel.
    static func view(_ journey: BookJourney, at position: BookJourneyPlayer.Position) -> View {
        guard let visit = visit(journey, at: position), let pin = journey.steps[visit].pinID,
              !isLast(journey, position) else { return .overview }
        var current = position
        var arriving = pin
        // Walk back over visits at the same pin to the move that brought the camera here.
        while let earlier = previous(current), let step = Self.visit(journey, at: earlier), let from = journey.steps[step].pinID {
            if from != arriving { return .glide(from: from, to: arriving) }
            current = earlier
            arriving = from
        }
        return .overview
    }

    /// The map area for `view`: both cities and the arriving label in sight, never closer than
    /// half the overview and never narrower than the 27 km a fit keeps.
    static func camera(_ view: View, journey: BookJourney, overview: ReadingMapCamera) -> ReadingMapCamera {
        guard case .glide(let from, let to) = view,
              let start = journey.pins.first(where: { $0.id == from }), let end = journey.pins.first(where: { $0.id == to })
        else { return overview }
        let fit = ReadingMapCamera.fit([BookJourneyMapPins.pin(start), BookJourneyMapPins.pin(end)])
        var center = fit.center
        let middle = MKMapPoint(fit.center), arriving = MKMapPoint(CLLocationCoordinate2D(latitude: end.latitude, longitude: end.longitude))
        if abs(arriving.x - middle.x) < MKMapSize.world.width / 2 {
            center = MKMapPoint(x: middle.x + (arriving.x - middle.x) * glideLean, y: middle.y + (arriving.y - middle.y) * glideLean).coordinate
        }
        return ReadingMapCamera(center: center,
                                latitudeDelta: max(fit.latitudeDelta, overview.latitudeDelta / closestGlide),
                                longitudeDelta: max(fit.longitudeDelta, overview.longitudeDelta / closestGlide))
    }

    // MARK: What plays on the way

    /// The effects of one visit arriving on the timer. Dropped, never resumed, on a pause, a
    /// step, Calm playback, the privacy cover, a changed journal or Close.
    struct Effect: Equatable {
        let id = UUID()
        let start: Date
        let beat: Beat
        /// The arc drawn during the glide.
        let arc: Arc?
        let glowPin: String?
        let turning: Set<Int>
        /// How each turning tile looked before this visit; the page turns from it to the new look.
        let before: [Int: BookJourney.Tile]
        var end: Date { start.addingTimeInterval(beat.end) }

        static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }

        func turn(at date: Date) -> Double { beat.turn.progress(date.timeIntervalSince(start)) }
        func glow(at date: Date) -> Double { beat.glowLevel(date.timeIntervalSince(start)) }
        func date(_ elapsed: TimeInterval) -> Date { start.addingTimeInterval(elapsed) }
    }

    /// The look of each tile of frame `index` before its visit: the previous frame's, or the faint
    /// outline of a tile nothing has touched. A visit with no place shows its stripes at once and
    /// the edge only passes over them.
    static func before(_ journey: BookJourney, frame index: Int) -> [Int: BookJourney.Tile] {
        guard journey.frames.indices.contains(index) else { return [:] }
        let frame = journey.frames[index]
        let placed = journey.steps[frame.firstStep].isPlaced
        var looks: [Int: BookJourney.Tile] = [:]
        for tile in frame.tiles where tile.isActive {
            if !placed { looks[tile.id] = tile; continue }
            let earlier = index > 0 ? journey.frames[index - 1].tiles.first { $0.id == tile.id } : nil
            looks[tile.id] = earlier ?? BookJourney.Tile(id: tile.id, state: .noRecord, isActive: false, visitsSoFar: 0,
                                                         laterSteps: [frame.firstStep])
        }
        return looks
    }
}

/// A map move the player asks for: at once, or gliding until `deadline`.
struct ReadingMapMove: Equatable {
    let id = UUID()
    let camera: ReadingMapCamera
    /// When a glide must have arrived; nil moves at once.
    let deadline: Date?
}

/// Draws the page turning inside one tile: the new look sweeps in behind a curved paper edge.
struct BookJourneyPageTurn: View {
    @Environment(\.leafTheme) private var theme
    /// 0…1 across the tile.
    let progress: Double
    let before: BookJourney.Tile
    let after: BookJourney.Tile

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6)
        GeometryReader { geometry in
            let size = geometry.size
            // The edge starts left of the tile and ends right of it, so both ends are clean.
            let x = -0.35 * size.width + progress * 1.7 * size.width
            ZStack {
                BookJourneyTileFace(tile: before)
                BookJourneyTileFace(tile: after).mask { Self.page(x: x, size: size).fill(.black) }
                Self.edge(x: x, size: size)
                    .stroke(LinearGradient(colors: [Color(red: 1, green: 0.97, blue: 0.88), Color(red: 0.98, green: 0.76, blue: 0.36).opacity(0.9),
                                                    .clear], startPoint: .leading, endPoint: .trailing),
                            style: StrokeStyle(lineWidth: 9, lineCap: .round))
                    .offset(x: 4)
                    .shadow(color: .black.opacity(theme.isDark ? 0.35 : 0.18), radius: 2, x: 1)
            }
            .clipShape(shape)
        }
    }

    /// The edge leans like a page held at its top corner.
    private static func edge(x: CGFloat, size: CGSize) -> Path {
        Path { path in
            path.move(to: CGPoint(x: x + 0.18 * size.width, y: 0))
            path.addQuadCurve(to: CGPoint(x: x - 0.12 * size.width, y: size.height),
                              control: CGPoint(x: x + 0.28 * size.width, y: 0.62 * size.height))
        }
    }
    /// Everything left of the edge: the part already turned.
    private static func page(x: CGFloat, size: CGSize) -> Path {
        Path { path in
            path.move(to: .zero)
            path.addLine(to: CGPoint(x: x + 0.18 * size.width, y: 0))
            path.addQuadCurve(to: CGPoint(x: x - 0.12 * size.width, y: size.height),
                              control: CGPoint(x: x + 0.28 * size.width, y: 0.62 * size.height))
            path.addLine(to: CGPoint(x: 0, y: size.height))
            path.closeSubpath()
        }
    }
}
