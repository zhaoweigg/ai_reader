import CryptoKit
import Foundation

/// Book journey: one book's visible visits from Where I read, ready to replay and to share
/// as a card. Part 1 of 3 builds only this data; the player (part 2) and the card (part 3)
/// draw it. docs/book-journey.md says how they use it.
///
/// It works on one edition and starts from what the book's Where I read page shows
/// (`BookPlaces`), after filtering: hidden places and their visits, deleted visits and any
/// visit whose place the journal can no longer show are gone before anything is counted,
/// ordered, fitted or offered. Nothing here is stored, synced, logged or sent anywhere, and
/// nothing here changes the journal, the book or its position.
struct BookJourney: Equatable {
    // MARK: Rules

    /// Every pacing and size rule, each in one place.
    enum Rules {
        /// How long one frame plays on its timer.
        static let secondsPerFrame: TimeInterval = 3
        /// A book with at least this many pins plays by the many-places rule; with fewer
        /// (none or one) by the few-places rule.
        static let manyPlacesMinimumPins = 2
        /// Many places: up to this many visits get one frame each.
        static let manyPlacesWholeVisits = 8
        /// Many places, more visits: the first and the last play alone and the middle is split
        /// into this many even groups.
        static let manyPlacesMiddleGroups = 6
        /// None or one place: up to this many visits get one frame each.
        static let fewPlacesWholeVisits = 5
        /// None or one place, more visits: the middle is split into this many even groups.
        static let fewPlacesMiddleGroups = 3
        /// None or one place: the whole run lasts at most this long, so a frame lasts
        /// min(`secondsPerFrame`, this ÷ frames).
        static let fewPlacesLongestRun: TimeInterval = 10
        /// A group frame lists this many rows; on overflow the last row is "+ N more".
        static let groupRows = 3
        /// The card's chapter row has at most this many cells; above it, this many even groups.
        static let cardCellLimit = 24
        /// At most this many city names can be chosen for a card.
        static let cityChoiceLimit = 2
    }

    // MARK: What it holds

    /// How the run plays.
    enum Pacing: Equatable {
        /// A single visit: one still frame with Done, no timer.
        case still
        /// One frame per visit.
        case perVisit
        /// The first and last visit alone, the middle in even groups.
        case grouped
    }

    /// What a frame or a visit says at the end of the book's story.
    enum EndMark: Equatable {
        /// The visit carries Finished here: the reader reached the end of the book in it.
        case finishedHere
        /// The last frame, when its visit did not finish the book (also when Finished was set by hand).
        case lastRecorded
    }

    /// One cell of the Chapters (or Pages) row during playback.
    struct Tile: Identifiable, Equatable {
        /// The page's cell: `BookJourney.cells[id]` has its caption and full name.
        let id: Int
        /// `.noRecord` until a visit so far touches the cell. Then the page's rule (any
        /// mapped visit makes it `.mapped`), except that an active visit with no place
        /// shows its stripes (`.noPlace`).
        let state: TimelineCell.State
        /// A visit of the current frame or step touches it: drawn with an outline.
        let isActive: Bool
        /// Visits so far in the cell, as the page counts them.
        let visitsSoFar: Int
        /// The steps still to come that touch the cell, so an empty cell can show the faint
        /// outline of a later visit instead of No record.
        let laterSteps: [Int]
        /// The page's badge for the visits so far: "2×"; one visit has none.
        var badge: String? { visitsSoFar > 1 ? "\(visitsSoFar)×" : nil }
        /// Nothing yet, but a later visit will touch it.
        var isUpcoming: Bool { visitsSoFar == 0 && !laterSteps.isEmpty }
    }

    /// One visible visit, as manual mode steps through them all.
    struct Step: Identifiable, Equatable {
        /// The visit's id, as on the page (`BookPlaces.Visit.id`).
        let id: String
        /// From 0, in the page's order: local day, then journal order.
        let index: Int
        let day: LocalDay
        let mode: BookPlaces.Mode
        /// The pin to light (`BookJourney.pins`); nil is No place recorded.
        let pinID: String?
        /// The place as the visit row names it: the area's own title ("Café by the river",
        /// "Tokyo", 家). Nil with no place.
        let placeTitle: String?
        /// Where it is, after the title: "Kyoto · Japan", "Japan", "博塞尔 · 美国华盛顿州".
        let placeLocation: String?
        /// The reader's own name for the visit ("Train to Osaka"), which the page shows as the row's title.
        let visitLabel: String?
        /// The chapters in the book's own words and in full ("Chapter 2 – Chapter 3"), a PDF's
        /// pages ("pp. 48–51"), or the tile's name for a book without chapters ("Whole book").
        let rangeName: String
        /// "10–24%", "about 31–35%"; nil for a PDF, whose pages say where it is.
        let percent: String?
        /// The timeline units it covers: top-level chapters, or a PDF's page indexes from 0.
        let units: ClosedRange<Int>
        let finishedHere: Bool
        let mark: EndMark?
        /// The tiles after this step, with only this visit active.
        let tiles: [Tile]
        var isPlaced: Bool { pinID != nil }
    }

    /// What plays for a few seconds: one visit, or a group of them in a long book.
    struct Frame: Identifiable, Equatable {
        /// From 0.
        let id: Int
        /// The steps it shows; more than one is a group.
        let steps: ClosedRange<Int>
        /// How long it plays; 0 for a still.
        let duration: TimeInterval
        /// The pins it lights, each once, in step order: one or none for a single visit.
        let pinIDs: [String]
        let firstDay: LocalDay
        let lastDay: LocalDay
        /// Read, Listened or both.
        let modes: Set<BookPlaces.Mode>
        let mark: EndMark?
        /// The tiles after this frame, with its visits active.
        let tiles: [Tile]
        var isGroup: Bool { steps.count > 1 }
        /// Pausing on a group opens this visit.
        var firstStep: Int { steps.lowerBound }
    }

    /// The book's fingerprint: places belong to one edition.
    let edition: String
    /// The book in the library; nil when it was removed and its places kept, so there is no cover.
    let bookID: UUID?
    let title: String
    /// Nil when the book names no author.
    let author: String?
    /// The page's data after filtering, with no "you are here".
    let places: BookPlaces
    /// The page's Chapters (or Pages) row: captions and full names for the tiles.
    let cells: [TimelineCell]
    let steps: [Step]
    let frames: [Frame]
    let pacing: Pacing
    /// The tiles once the run is over, which are the page's.
    let finalTiles: [Tile]
    /// For the card (part 3).
    let card: CardSummary
    /// City names a card may offer, unticked (part 3); see `cityCandidates(areas:)`.
    let cityCandidates: [CityCandidate]
    /// Changes whenever anything the journey shows changes: a hide, delete, restore or rename.
    let fingerprint: String

    /// The map's fit set: every visible pin, fitted once when Play starts.
    var pins: [BookPlaces.Place] { places.places }
    /// False for a book whose visits all have no place: it needs no map at all.
    var hasPlaces: Bool { !pins.isEmpty }
    var isPDF: Bool { if case .pages = places.units { return true } else { return false } }
    var totalDuration: TimeInterval { frames.reduce(0) { $0 + $1.duration } }
    /// The frame that shows a step.
    func frameIndex(ofStep step: Int) -> Int? { frames.firstIndex { $0.steps.contains(step) } }
    /// A group frame's rows: up to `Rules.groupRows`; on overflow the last row gives way to
    /// "+ `more` more".
    func rows(of frame: Frame) -> (shown: [Step], more: Int) {
        let all = frame.steps.map { steps[$0] }
        guard all.count > Rules.groupRows else { return (all, 0) }
        let shown = Array(all.prefix(Rules.groupRows - 1))
        return (shown, all.count - shown.count)
    }

    // MARK: Building

    /// The journey for one edition on this device. Nil when the journal cannot be read now
    /// (it shows nothing and makes no guesses) or the book has no visible visit (it offers
    /// neither Play journey nor Share card). A removed book whose places were kept works from
    /// the stored title and outline, with no `bookID`.
    @MainActor static func load(edition: String, journal: ReadingPlaceJournal, library: LibraryStore) -> BookJourney? {
        guard journal.isAvailable, var places = BookPlaces.load(edition: edition, journal: journal, library: library) else { return nil }
        // Filter first. The page shows a visit whose area the journal cannot find as one with no
        // place; here it is left out, so a place that may be hidden is never relabelled unplaced.
        let visible = journal.visits(for: edition).filter { visit in visit.areaID.map { journal.area($0) != nil } ?? true }
        let kept = Set(visible.map(\.id.uuidString))
        places.visits = places.visits.filter { kept.contains($0.id) }
        var areas: [ReadingArea] = []
        for visit in visible {
            if let area = visit.areaID.flatMap(journal.area), !areas.contains(where: { $0.id == area.id }) { areas.append(area) }
        }
        let book = library.books.first { $0.fingerprint == edition }
        return BookJourney(edition: edition, bookID: book?.id, title: book?.title ?? places.title, author: book?.author ?? places.author,
                           places: places, areas: areas)
    }

    /// Whether the journal still shows exactly this journey. Parts 2 and 3 check it whenever
    /// the journal changes and just before sharing, and drop stale frames or images when not.
    @MainActor func isCurrent(journal: ReadingPlaceJournal, library: LibraryStore) -> Bool {
        Self.load(edition: edition, journal: journal, library: library)?.fingerprint == fingerprint
    }

    /// The journey from a book's filtered page data. `areas` are the journal's visible areas of
    /// its visits; only those behind a visible pin are used. Nil when no visit is left.
    init?(edition: String, bookID: UUID?, title: String, author: String, places source: BookPlaces, areas: [ReadingArea]) {
        guard !source.visits.isEmpty else { return nil }
        var places = source
        places.current = nil
        let cells = places.timeline
        let ordered = places.orderedVisits
        let spans = ordered.map { $0.unit...max($0.unit, $0.lastUnit ?? $0.unit) }
        let placed = ordered.map { places.place($0.placeID) != nil }
        let cellSteps = cells.map { cell in spans.indices.filter { cell.units.overlaps(spans[$0]) } }

        /// The row once steps up to `last` have played, with the steps in `active` showing.
        func tiles(through last: Int, active: Range<Int>) -> [Tile] {
            cells.indices.map { index in
                let touched = cellSteps[index].filter { $0 <= last }
                let state: TimelineCell.State
                if touched.isEmpty { state = .noRecord }
                else if touched.contains(where: { active.contains($0) && !placed[$0] }) { state = .noPlace }
                else if touched.contains(where: { placed[$0] }) { state = .mapped }
                else { state = .noPlace }
                return Tile(id: cells[index].id, state: state, isActive: touched.contains(where: active.contains),
                            visitsSoFar: touched.count, laterSteps: cellSteps[index].filter { $0 > last })
            }
        }

        let last = ordered.count - 1
        func mark(_ range: ClosedRange<Int>) -> EndMark? {
            if range.contains(where: { ordered[$0].finishedHere }) { return .finishedHere }
            return range.contains(last) ? .lastRecorded : nil
        }
        let steps = ordered.enumerated().map { index, visit -> Step in
            let place = places.place(visit.placeID)
            let name = place.map { visit.areaTitle ?? $0.title }
            let location = place.flatMap { place in
                let parts = [VisitText.broader(visit, place, name: name ?? place.title), place.wider].compactMap { $0 }
                return parts.isEmpty ? nil : parts.joined(separator: " · ")
            }
            let isPDF: Bool = { if case .pages = places.units { return true } else { return false } }()
            let firstCell = cells.first { $0.units.contains(spans[index].lowerBound) }
            return Step(id: visit.id, index: index, day: LocalDay(visit.day), mode: visit.mode, pinID: place?.id,
                        placeTitle: name, placeLocation: location, visitLabel: visit.label,
                        rangeName: isPDF ? visit.shortRange : visit.chapterNames ?? firstCell?.title ?? visit.chapterLabel,
                        percent: isPDF ? nil : visit.shortRange, units: spans[index], finishedHere: visit.finishedHere,
                        mark: mark(index...index), tiles: tiles(through: index, active: index..<index + 1))
        }

        let (pacing, groups, seconds) = Self.pace(visits: ordered.count, pins: places.places.count)
        let frames = groups.enumerated().map { index, group -> Frame in
            var pins: [String] = []
            for step in group { if let pin = steps[step].pinID, !pins.contains(pin) { pins.append(pin) } }
            return Frame(id: index, steps: group, duration: seconds, pinIDs: pins,
                         firstDay: steps[group.lowerBound].day, lastDay: steps[group.upperBound].day,
                         modes: Set(group.map { steps[$0].mode }), mark: mark(group),
                         tiles: tiles(through: group.upperBound, active: group.lowerBound..<group.upperBound + 1))
        }

        self.edition = edition
        self.bookID = bookID
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let author = author.trimmingCharacters(in: .whitespacesAndNewlines)
        self.author = author.isEmpty ? nil : author
        self.places = places
        self.cells = cells
        self.steps = steps
        self.frames = frames
        self.pacing = pacing
        self.finalTiles = tiles(through: last, active: 0..<0)
        let card = CardSummary(title: self.title, author: self.author, places: places, steps: steps, cells: cells)
        self.card = card
        let pinned = Set(places.places.flatMap(\.areaIDs))
        let cities = Self.cityCandidates(areas: areas.filter { pinned.contains($0.id) })
        self.cityCandidates = cities
        self.fingerprint = Self.fingerprint(edition: edition, bookID: bookID, card: card, steps: steps, pins: places.places,
                                            cells: cells, cities: cities)
    }

    /// The frames for `visits` visits in a book with `pins` visible pins, and how long each plays.
    static func pace(visits: Int, pins: Int) -> (Pacing, [ClosedRange<Int>], TimeInterval) {
        guard visits > 1 else { return (.still, visits == 1 ? [0...0] : [], 0) }
        let many = pins >= Rules.manyPlacesMinimumPins
        let whole = many ? Rules.manyPlacesWholeVisits : Rules.fewPlacesWholeVisits
        let frames: [ClosedRange<Int>]
        let pacing: Pacing
        if visits <= whole {
            frames = (0..<visits).map { $0...$0 }
            pacing = .perVisit
        } else {
            var start = 1
            let middle = evenSplit(visits - 2, into: many ? Rules.manyPlacesMiddleGroups : Rules.fewPlacesMiddleGroups).map { size in
                defer { start += size }
                return start...(start + size - 1)
            }
            frames = [0...0] + middle + [(visits - 1)...(visits - 1)]
            pacing = .grouped
        }
        let seconds = many ? Rules.secondsPerFrame : min(Rules.secondsPerFrame, Rules.fewPlacesLongestRun / Double(frames.count))
        return (pacing, frames, seconds)
    }

    /// `count` items in `groups` runs as even as can be, the longer ones first: 98 in 6 is
    /// 17, 17, 16, 16, 16, 16. Never an empty run: fewer items than groups give fewer runs.
    static func evenSplit(_ count: Int, into groups: Int) -> [Int] {
        guard count > 0, groups > 0 else { return [] }
        let runs = min(count, groups), base = count / runs, extra = count % runs
        return (0..<runs).map { base + ($0 < extra ? 1 : 0) }
    }

    /// A digest of everything the journey shows; it stays in memory.
    private static func fingerprint(edition: String, bookID: UUID?, card: CardSummary, steps: [Step], pins: [BookPlaces.Place],
                                    cells: [TimelineCell], cities: [CityCandidate]) -> String {
        var lines = [edition, bookID?.uuidString ?? "-", String(describing: card)]
        lines += steps.map { step in
            [step.id, "\(step.day)", step.mode.rawValue, step.pinID ?? "-", step.placeTitle ?? "-", step.placeLocation ?? "-",
             step.visitLabel ?? "-", step.rangeName, step.percent ?? "-", "\(step.units)", "\(step.finishedHere)"].joined(separator: "\u{1F}")
        }
        lines += pins.map { pin in
            [pin.id, pin.title, pin.areaLabel ?? "-", pin.wider ?? "-", "\(pin.latitude)", "\(pin.longitude)", "\(pin.radius)",
             pin.areaIDs.joined(separator: ","), "\(pin.isPersonalName)"].joined(separator: "\u{1F}")
        }
        lines += cells.map { "\($0.id)\u{1F}\($0.title)\u{1F}\($0.caption)\u{1F}\($0.units)" }
        lines += cities.map { "\($0.id)\u{1F}\($0.name)" }
        let digest = SHA256.hash(data: Data(lines.joined(separator: "\n").utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
