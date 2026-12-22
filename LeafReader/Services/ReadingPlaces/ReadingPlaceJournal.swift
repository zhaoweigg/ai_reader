import Combine
import CoreLocation
import Foundation
import UIKit

/// Where I read: reading visits, their rounded areas and the best fix for each mapped visit.
///
/// It lives on this device only, outside Documents (which the Files app can browse) and
/// outside device backups, in a protected file. It is not part of the library, of sync,
/// of exports or of anything Ask Leaf can read.
///
/// The queries are read-only and leave out hidden areas and the visits made there.
/// Nothing here touches a book's position, Recap, the listening position or Finished.
@MainActor
final class ReadingPlaceJournal: ObservableObject {
    struct Contents: Codable, Equatable, Sendable {
        var version = 1
        /// The next visit's place in the sequence.
        var nextOrder = 1
        var editions: [String: PlaceEdition] = [:]
        var areas: [String: ReadingArea] = [:]
        var visits: [PlaceVisit] = []
        var recovery: ReadingPlacesRecoveryHistory?
        /// Which place-name data named the areas: nil for the atlas of Leaf 1.61, which
        /// named most places by their country alone; 1 for Leaf 1.63, whose labels had no
        /// country code; 2 up to Leaf 1.85, which knew no settlement or park and left a place
        /// far from every town unnamed.
        var placeNames: Int? = ReadingPlaceJournal.placeNamesRevision
    }

    /// The place-name data now bundled. Areas named by older data are named again when
    /// the journal opens.
    nonisolated static let placeNamesRevision = 3

    @Published private(set) var contents = Contents()
    var recoveryHistory: ReadingPlacesRecoveryHistory { contents.recovery ?? ReadingPlacesRecoveryHistory() }
    /// False while a journal file exists that could not be read, which happens when the
    /// phone is locked. Nothing is written then, so the file is never replaced by an
    /// empty journal; `reload()` runs again when protected files open.
    @Published private(set) var isAvailable = true
    /// How many visits the latest opening folded into others, for Diagnostics.
    private(set) var foldedOnOpening = 0
    private let file: URL?
    private var unlocked: AnyCancellable?

    /// Application Support is not shown in Files and holds no user documents.
    static func directory(in root: URL? = nil) -> URL {
        let base = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("ReadingPlaces", isDirectory: true)
    }

    /// A journal kept in `directory`, or only in memory without one.
    init(directory: URL? = nil) {
        file = directory?.appendingPathComponent("journal.json")
        guard directory != nil else { return }
        reload()
        unlocked = NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { if self?.isAvailable == false { self?.reload() } }
            }
    }

    /// Reads the journal again from its file.
    func reload() {
        guard let file else { return }
        guard FileManager.default.fileExists(atPath: file.path) else { contents = Contents(); isAvailable = true; return }
        do {
            try ReadingPlacesBackupExclusion.excludeDirectory(file.deletingLastPathComponent())
            let data = try Data(contentsOf: file)
            if let stored = try? JSONDecoder().decode(Contents.self, from: data) {
                contents = stored
                isAvailable = true
                if stored.placeNames != Self.placeNamesRevision { _ = change { $0.renamePlaces(namer: Self.namer) } }
                // Every time it opens, whatever wrote it: one visit per book, place, day and mode.
                var merged = contents
                let before = merged.visits.count
                foldedOnOpening = merged.mergeResumedVisits() && change({ $0 = merged }) ? before - merged.visits.count : 0
            } else {
                // Damaged: keep it beside the journal and start again, instead of losing it.
                let aside = file.deletingLastPathComponent().appendingPathComponent("journal.unreadable.json")
                try? FileManager.default.removeItem(at: aside)
                try? FileManager.default.moveItem(at: file, to: aside)
                contents = Contents()
            }
            isAvailable = true
        } catch {
            isAvailable = false
        }
    }

    // MARK: Queries

    /// Every book the journal knows, by title.
    var editions: [PlaceEdition] {
        contents.editions.values.sorted { ($0.title.localizedLowercase, $0.fingerprint) < ($1.title.localizedLowercase, $1.fingerprint) }
    }
    func edition(_ fingerprint: String) -> PlaceEdition? { contents.editions[fingerprint] }
    func hasHistory(edition: String) -> Bool { contents.visits.contains { $0.edition == edition } }
    /// A visible area.
    func area(_ id: String) -> ReadingArea? { contents.areas[id].flatMap { $0.isHidden ? nil : $0 } }
    /// For the privacy control that reveals them; no other view shows these.
    var hiddenAreas: [ReadingArea] {
        contents.areas.values.filter(\.isHidden).sorted { (($0.title ?? "").localizedLowercase, $0.id) < (($1.title ?? "").localizedLowercase, $1.id) }
    }
    /// The years with a visible visit, newest first.
    var years: [Int] { Array(Set(visibleVisits.map(\.day.year))).sorted(by: >) }

    /// A book's visits in the order they happened, with and without a place.
    func visits(for edition: String) -> [PlaceVisit] { visibleVisits.filter { $0.edition == edition } }

    /// Every visible area that has a visit, in `year` when one is given; the latest visit first.
    func areas(year: Int? = nil) -> [AreaSummary] {
        var grouped: [String: [PlaceVisit]] = [:]
        for visit in visibleVisits where year == nil || visit.day.year == year {
            if let id = visit.areaID { grouped[id, default: []].append(visit) }
        }
        return grouped.compactMap { id, visits -> (AreaSummary, Int)? in
            guard let area = contents.areas[id], let first = visits.first, let last = visits.last else { return nil }
            var editions: [String] = []
            for visit in visits.reversed() where !editions.contains(visit.edition) { editions.append(visit.edition) }
            return (AreaSummary(area: area, editions: editions, visitCount: visits.count, firstDay: visits.map(\.day).min() ?? first.day,
                                lastDay: visits.map(\.day).max() ?? last.day), last.order)
        }
        .sorted { ($0.0.lastDay, $0.1) > ($1.0.lastDay, $1.1) }
        .map(\.0)
    }

    /// The books read at an area, or at several areas taken together (a city); each book
    /// once, the latest visit first.
    func books(at areaIDs: [String], year: Int? = nil) -> [AreaBook] {
        let wanted = Set(areaIDs)
        var grouped: [String: [PlaceVisit]] = [:]
        var latest: [String] = []
        for visit in visibleVisits where year == nil || visit.day.year == year {
            guard let id = visit.areaID, wanted.contains(id) else { continue }
            grouped[visit.edition, default: []].append(visit)
            latest.removeAll { $0 == visit.edition }
            latest.insert(visit.edition, at: 0)
        }
        return latest.compactMap { fingerprint in
            guard let visits = grouped[fingerprint] else { return nil }
            return AreaBook(edition: edition(fingerprint) ?? PlaceEdition(fingerprint: fingerprint, title: "", author: "", format: .epub), visits: visits)
        }
    }

    /// The areas whose name, neighbourhood, town, settlement, park, region or country, a visit's own name, or a book read
    /// there matches. An empty search is every area.
    func search(_ text: String, year: Int? = nil) -> [AreaSummary] {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return areas(year: year) }
        var visitNames: [String: [String]] = [:]
        for visit in visibleVisits where year == nil || visit.day.year == year {
            if let id = visit.areaID, let label = visit.label { visitNames[id, default: []].append(label) }
        }
        return areas(year: year).filter { summary in
            let label = summary.area.label
            var fields = [summary.area.personalName].compactMap { $0 } + (label?.nameParts ?? []) + (label?.searchTerms ?? [])
                + (visitNames[summary.id] ?? [])
            for fingerprint in summary.editions {
                if let edition = edition(fingerprint) { fields += [edition.title, edition.author] }
            }
            return words.allSatisfy { word in
                fields.contains { $0.range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
            }
        }
    }

    /// What the journal knows about each chapter of a book: read somewhere, read or
    /// listened to with no place, or no record. `chapters` replaces the stored outline;
    /// without any outline the whole book is one entry.
    func timeline(for edition: String, chapters: [PlaceChapter]? = nil) -> [ChapterTimeline] {
        var outline = (chapters ?? self.edition(edition)?.chapters ?? []).sorted { $0.start < $1.start }
        if outline.isEmpty { outline = [PlaceChapter(id: "", label: "", start: 0)] }
        let visits = visits(for: edition)
        let index = Dictionary(outline.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        return outline.enumerated().map { position, chapter in
            let start = position == 0 ? 0 : Self.unit(chapter.start)
            let end = position + 1 < outline.count ? max(start, Self.unit(outline[position + 1].start)) : 1
            var covering: [(visit: PlaceVisit, from: Double, to: Double)] = []
            for visit in visits {
                let low = Self.unit(min(visit.range.startFraction, visit.range.endFraction))
                let high = Self.unit(max(visit.range.startFraction, visit.range.endFraction))
                // The chapters the reader saw named decide where a visit belongs; the
                // fractions only say how much of the chapter it covers.
                if let first = index[visit.range.chapterID], let last = index[visit.range.endChapterID] {
                    guard (min(first, last)...max(first, last)).contains(position) else { continue }
                } else {
                    guard low < end || (end == 1 && low == 1), high > start || low == start else { continue }
                }
                var from = min(max(low, start), end), to = max(min(high, end), start)
                if to < from { to = from }
                // A single page still shows.
                if to - from < Self.minimumWidth {
                    to = min(end, from + Self.minimumWidth)
                    from = max(start, to - Self.minimumWidth)
                }
                covering.append((visit, from, to))
            }
            let edges = Array(Set(covering.flatMap { [$0.from, $0.to] })).sorted()
            var stretches: [ChapterTimeline.Stretch] = []
            for (from, to) in zip(edges, edges.dropFirst()) {
                let here = covering.filter { $0.from <= from && $0.to >= to }.map(\.visit)
                guard !here.isEmpty else { continue }
                stretches.append(.init(start: from, end: to, state: here.contains { $0.areaID != nil } ? .mapped : .witnessed,
                                       visitIDs: here.map(\.id), areaIDs: Self.unique(here.compactMap(\.areaID))))
            }
            if stretches.isEmpty, !covering.isEmpty {
                // Several contents entries can start at the same place in the book. The
                // one the reader was in still shows, as a point.
                let here = covering.map(\.visit)
                stretches = [.init(start: start, end: end, state: here.contains { $0.areaID != nil } ? .mapped : .witnessed,
                                   visitIDs: here.map(\.id), areaIDs: Self.unique(here.compactMap(\.areaID)))]
            }
            let state: ChapterTimeline.State = stretches.contains { $0.state == .mapped } ? .mapped : stretches.isEmpty ? .noRecord : .witnessed
            return ChapterTimeline(chapter: chapter, end: end, state: state, stretches: stretches, areaIDs: Self.unique(covering.compactMap(\.visit.areaID)))
        }
    }

    // MARK: Changes (capture and the privacy controls)

    /// Adds a visit, or replaces the one with the same id as a sitting goes on. A new
    /// visit gets the next place in the sequence. Returns the visit as kept, or nil when
    /// the journal cannot be written now.
    @discardableResult
    func record(_ visit: PlaceVisit, in area: ReadingArea? = nil,
                namer: ((CLLocationCoordinate2D, Double) -> AreaLabel?)? = nil) -> PlaceVisit? {
        if !isAvailable { reload() }
        guard !recoveryHistory.erasedVisits.contains(visit.id) else { return nil }
        var kept = visit
        if kept.areaID == nil || kept.position?.isValid == false { kept.position = nil }
        let done = change(namer: namer) { contents in
            if let area, area.id == kept.areaID, contents.areas[area.id] == nil { contents.areas[area.id] = area }
            if kept.areaID.flatMap({ contents.areas[$0] }) == nil { kept.position = nil }
            if let index = contents.visits.firstIndex(where: { $0.id == visit.id }) {
                let previous = contents.visits[index]
                kept.order = previous.order
                if kept.areaID != nil, kept.areaID == previous.areaID {
                    kept.position = PlaceFix.best(previous.position, kept.position)
                }
                contents.visits[index] = kept
            } else {
                kept.order = contents.nextOrder
                contents.nextOrder += 1
                contents.visits.append(kept)
            }
        }
        return done ? kept : nil
    }
    /// Adds or replaces an area. A hidden area stays hidden, and keeps the reader's name
    /// for it, unless the new value says otherwise.
    @discardableResult
    func save(_ area: ReadingArea) -> Bool {
        change { contents in
            var area = area
            if let old = contents.areas[area.id] {
                area.isHidden = area.isHidden || old.isHidden
                area.personalName = area.personalName ?? old.personalName
            }
            contents.areas[area.id] = area
        }
    }
    /// Adds or replaces what the journal knows about a book: its title and outline.
    @discardableResult
    func save(_ edition: PlaceEdition) -> Bool { change { $0.editions[edition.fingerprint] = edition } }
    @discardableResult
    func setHidden(_ hidden: Bool, area id: String) -> Bool { change { $0.areas[id]?.isHidden = hidden } }
    @discardableResult
    func setPersonalName(_ name: String?, area id: String) -> Bool { change { $0.areas[id]?.personalName = Self.cleaned(name) } }
    @discardableResult
    func setLabel(_ label: String?, visit id: UUID) -> Bool {
        change { contents in
            if let index = contents.visits.firstIndex(where: { $0.id == id }) { contents.visits[index].label = Self.cleaned(label) }
        }
    }
    /// A removed highlight takes its link and its count with it.
    @discardableResult
    func unlinkHighlight(_ id: UUID) -> Bool {
        guard contents.visits.contains(where: { $0.highlightIDs.contains(id) }) else { return true }
        return change { contents in
            for index in contents.visits.indices { contents.visits[index].highlightIDs.removeAll { $0 == id } }
        }
    }
    @discardableResult
    func delete(visit id: UUID) -> Bool { change { $0.visits.removeAll { $0.id == id } } }
    /// Erases a place and the visits made there. A later visit can make a fresh place.
    @discardableResult
    func delete(area id: String) -> Bool {
        change { contents in
            contents.areas[id] = nil
            contents.visits.removeAll { $0.areaID == id }
        }
    }
    /// Erases a book's map history: its visits and what the journal kept about it.
    @discardableResult
    func deleteHistory(edition fingerprint: String) -> Bool {
        change { contents in
            contents.editions[fingerprint] = nil
            contents.visits.removeAll { $0.edition == fingerprint }
        }
    }
    /// Erases the whole journal.
    @discardableResult
    func reset() -> Bool { change(reset: true) { $0 = Contents() } }

    func recoveryCopy(device: UUID, now: Date) throws -> ReadingPlacesRecoveryCopy {
        guard isAvailable else { throw ReadingPlacesRecoveryCopy.Failure.unavailable }
        var snapshot = contents
        snapshot.recovery = nil
        return ReadingPlacesRecoveryCopy(device: device, savedAt: now, revision: recoveryHistory.revision,
                                         resetVersion: recoveryHistory.resetVersion,
                                         erasedVisits: recoveryHistory.erasedVisits, snapshot: snapshot)
    }

    /// An explicit restore replaces the local memory. The local deletion history and
    /// source floors survive the replacement so an old copy cannot revive a visit.
    func restore(_ copy: ReadingPlacesRecoveryCopy, localDevice: UUID) throws {
        let copy = try copy.validated(for: copy.device)
        if !isAvailable { reload() }
        guard isAvailable else { throw ReadingPlacesRecoveryCopy.Failure.unavailable }
        let history = recoveryHistory
        guard (copy.device != localDevice || copy.revision >= history.revision),
              (history.restored[copy.device] ?? -1) < copy.revision else {
            throw ReadingPlacesRecoveryCopy.Failure.stale
        }
        guard change({ next in
            var ledger = history
            ledger.erasedVisits.formUnion(copy.erasedVisits)
            ledger.restored[copy.device] = copy.revision
            next = copy.snapshot
            next.visits.removeAll { ledger.erasedVisits.contains($0.id) }
            let keptAreas = Set(next.visits.compactMap(\.areaID))
            let keptEditions = Set(next.visits.map(\.edition))
            next.areas = next.areas.filter { keptAreas.contains($0.key) }
            next.editions = next.editions.filter { keptEditions.contains($0.key) }
            next.recovery = ledger
            if next.placeNames != Self.placeNamesRevision { next.renamePlaces(namer: Self.namer) }
            _ = next.mergeResumedVisits()
        }) else { throw ReadingPlacesRecoveryCopy.Failure.unavailable }
    }

    // MARK: Storage

    /// Names an area from its best usable fix, or from its centre and radius; replaced in tests.
    static var namer: (CLLocationCoordinate2D, Double) -> AreaLabel? = { OfflinePlaceNamer.label(for: $0, uncertainty: $1) }

    nonisolated static func namingPoint(for area: ReadingArea, best: PlaceFix?) -> (coordinate: CLLocationCoordinate2D, uncertainty: Double) {
        if let best, best.isExact, best.isValid, !area.isHidden, !area.hasPersonalName {
            return (best.coordinate, best.accuracy)
        }
        return (CLLocationCoordinate2D(latitude: area.latitude, longitude: area.longitude), area.radius)
    }

    /// An area's name, from its best usable fix. At a town's edge a precise fix can fall just
    /// outside a town its area is in; a small area keeps the town then, whichever fix came first.
    /// In a city- or region-sized area the town can be far away, and the fix's own name wins.
    nonisolated static func label(for area: ReadingArea, best: PlaceFix?,
                                  namer: (CLLocationCoordinate2D, Double) -> AreaLabel?) -> AreaLabel? {
        let point = namingPoint(for: area, best: best)
        let label = namer(point.coordinate, point.uncertainty)
        guard best != nil, label?.city == nil, area.precision == .neighbourhood || area.precision == .spot,
              let whole = namer(CLLocationCoordinate2D(latitude: area.latitude, longitude: area.longitude), area.radius),
              whole.city != nil else { return label }
        return whole
    }

    /// Visits outside hidden areas, with the private fixes removed before a query returns them.
    private var visibleVisits: [PlaceVisit] {
        contents.visits
            .filter { visit in visit.areaID.map { contents.areas[$0]?.isHidden != true } ?? true }
            .sorted { ($0.day, $0.order) < ($1.day, $1.order) }
            .map { visit in
                var visible = visit
                visible.position = nil
                return visible
            }
    }

    private func change(reset: Bool = false, namer: ((CLLocationCoordinate2D, Double) -> AreaLabel?)? = nil,
                        _ body: (inout Contents) -> Void) -> Bool {
        if !isAvailable { reload() }
        guard isAvailable else { return false }
        var next = contents
        body(&next)
        guard reset || next != contents else { return true }
        let priorPositions = contents.namingPositions()
        let nextPositions = next.namingPositions()
        let name = namer ?? Self.namer
        for id in Set(priorPositions.keys).union(nextPositions.keys) where priorPositions[id] != nextPositions[id] {
            guard let area = next.areas[id], !area.isHidden, !area.hasPersonalName else { continue }
            if let label = Self.label(for: area, best: nextPositions[id], namer: name) { next.areas[id]?.label = label }
        }
        var ledger = next.recovery ?? recoveryHistory
        let removedVisits = Set(contents.visits.map(\.id)).subtracting(next.visits.map(\.id))
        ledger.revision += 1
        if reset { ledger.resetVersion += 1 }
        let removedArea = contents.areas.keys.contains { next.areas[$0] == nil }
        let removedEdition = contents.editions.keys.contains { next.editions[$0] == nil }
        if reset || !removedVisits.isEmpty || removedArea || removedEdition {
            ledger.erasedVisits.formUnion(removedVisits)
            ledger.lastDeletionRevision = ledger.revision
        }
        next.recovery = ledger
        guard write(next) else { return false }
        contents = next
        return true
    }

    private func write(_ contents: Contents) -> Bool {
        guard let file else { return true }
        do {
            let directory = file.deletingLastPathComponent()
            // Unless-open protection: closed files are sealed while the phone is locked,
            // and a visit that ends during locked listening can still be written.
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.completeUnlessOpen])
            try ReadingPlacesBackupExclusion.excludeDirectory(directory)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(contents).write(to: file, options: [.atomic, .completeFileProtectionUnlessOpen])
            return true
        } catch {
            return false
        }
    }

    private static let minimumWidth = 0.002
    private static func unit(_ value: Double) -> Double { value.isFinite ? min(1, max(0, value)) : 0 }
    private static func unique(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }
    }
    private static func cleaned(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }
}

extension Collection where Element == AreaSummary {
    /// The distinct books read across these areas: a city's count is this, not the sum
    /// of its areas' counts.
    var distinctEditions: [String] {
        var seen = Set<String>()
        return flatMap(\.editions).filter { seen.insert($0).inserted }
    }
}

extension ReadingPlaceJournal.Contents {
    /// One exact fix per visible area, from the visit history across books, days and modes.
    func namingPositions() -> [String: PlaceFix] {
        var positions: [String: PlaceFix] = [:]
        for visit in visits {
            guard let id = visit.areaID, let area = areas[id], !area.isHidden, !area.hasPersonalName,
                  let fix = visit.position, fix.isExact, fix.isValid else { continue }
            positions[id] = PlaceFix.best(positions[id], fix)
        }
        return positions
    }

    /// Names every area again with the bundled place names. Personal names, hiding and visits are untouched; an
    /// area the data cannot name keeps the label it had.
    mutating func renamePlaces(namer: (CLLocationCoordinate2D, Double) -> AreaLabel?) {
        let positions = namingPositions()
        for (id, area) in areas {
            guard let label = ReadingPlaceJournal.label(for: area, best: positions[id], namer: namer) else { continue }
            areas[id]?.label = label
        }
        placeNames = ReadingPlaceJournal.placeNamesRevision
    }
}

extension PlaceVisit {
    /// Whether `later`, read with no place like this visit, reads on from where it ended: the same
    /// book, day and mode, neither named, and within a page or two of its end, or the next page
    /// or two of a PDF.
    func readsOn(into later: PlaceVisit) -> Bool {
        guard edition == later.edition, day == later.day, mode == later.mode, label == nil, later.label == nil else { return false }
        let end = max(range.startFraction, range.endFraction), gap = later.range.startFraction - end
        if let pages = range.pages, let next = later.range.pages {
            return (pages.upperBound...pages.upperBound + 2).contains(next.lowerBound)
        }
        return gap >= -Self.slack && gap <= Self.pageGap
    }
    /// Whether the two stretches are one part of the book: they overlap, or come within a page or
    /// two of each other (two PDF pages, else 1 % of the book), or start or end in the same chapter.
    func isNear(_ other: PlaceVisit) -> Bool {
        if let pages = range.pages, let others = other.range.pages {
            return others.lowerBound <= pages.upperBound + 2 && pages.lowerBound <= others.upperBound + 2
        }
        let low = min(range.startFraction, range.endFraction), high = max(range.startFraction, range.endFraction)
        let otherLow = min(other.range.startFraction, other.range.endFraction), otherHigh = max(other.range.startFraction, other.range.endFraction)
        if max(otherLow - high, low - otherHigh) <= Self.pageGap { return true }
        // An unknown chapter ("") says nothing about where the stretch is.
        let chapters = Set([range.chapterID, range.endChapterID]).subtracting([""])
        return !chapters.isDisjoint(with: [other.range.chapterID, other.range.endChapterID])
    }
    /// Whether this visit ends at `fraction`, the saved place a book opened at.
    func endsWhere(_ fraction: Double?) -> Bool {
        guard let fraction else { return false }
        return abs(max(range.startFraction, range.endFraction) - fraction) <= Self.slack
    }
    /// Whether this stretch, read with no place, is the rest of the sitting of `mapped`, read after
    /// its last fix: it starts where that visit ends, in the same book, day and mode, neither named.
    /// A stretch heard while Leaf was not in front is not: the phone may have been anywhere.
    func isRemainder(of mapped: PlaceVisit) -> Bool {
        guard areaID == nil, inBackground != true, mapped.areaID != nil, edition == mapped.edition, day == mapped.day, mode == mapped.mode,
              label == nil, mapped.label == nil else { return false }
        return abs(min(range.startFraction, range.endFraction) - max(mapped.range.startFraction, mapped.range.endFraction)) <= Self.slack
    }
    private static let slack = 0.000_5
    /// A page or two of an ordinary book: how far apart two stretches may be and still be one
    /// part of it.
    static let pageGap = 0.01
    /// This visit gone on with `later`: one stretch from the earlier start to the later end,
    /// both visits' highlights, Finished here from either.
    func joined(with later: PlaceVisit) -> PlaceVisit {
        var joined = self
        if min(later.range.startFraction, later.range.endFraction) < min(range.startFraction, range.endFraction) {
            // Read again from further back: the visit starts there.
            joined.range.start = later.range.start
            joined.range.startFraction = later.range.startFraction
            joined.range.chapterID = later.range.chapterID
            joined.range.chapter = later.range.chapter
        }
        if max(later.range.startFraction, later.range.endFraction) > max(range.startFraction, range.endFraction) {
            joined.range.end = later.range.end
            joined.range.endFraction = later.range.endFraction
            joined.range.endChapterID = later.range.endChapterID
            joined.range.isApproximate = range.isApproximate || later.range.isApproximate
        }
        if let first = range.pages, let second = later.range.pages {
            joined.range.pages = min(first.lowerBound, second.lowerBound)...max(first.upperBound, second.upperBound)
        }
        joined.highlightIDs = highlightIDs + later.highlightIDs.filter { !highlightIDs.contains($0) }
        joined.finishedHere = finishedHere || later.finishedHere
        if let areaID, areaID == later.areaID { joined.position = PlaceFix.best(position, later.position) }
        // Two stretches with no place: one heard in the background keeps the whole from being
        // taken for the rest of the visit before it.
        if areaID == nil, later.areaID == nil, later.inBackground == true { joined.inBackground = true }
        return joined
    }
}

extension ReadingPlaceJournal.Contents {
    /// The earlier visit that `later` is part of, among the visits of its book so far (in order),
    /// and the stretches with no place between them that it takes in. One visit per book, per
    /// place as its pin shows it, per day and mode, for one part of the book: a visit with a place
    /// joins the latest visit of the same mode at the same place on the same day whose stretch it
    /// overlaps or comes within a page or two of (`isNear`), so a visit never claims chapters that
    /// were not read. Another place's visit or a named visit between them keeps them apart;
    /// listening between reading (or the other way round) is passed over, and so is a visit at
    /// the same place elsewhere in the book. Stretches read with no place between them join when
    /// they are near too. A stretch with no place joins the visit whose sitting it ends (it starts
    /// where that visit ends, and Leaf was in front), or the stretch with no place it reads on from.
    /// `resumedAt`: the saved place the book opened at, when the sitting read on from it. A visit
    /// ending there is near however long the book's pages are (a page of a short book is a
    /// tenth of it).
    func joinTarget(for later: PlaceVisit, among book: [PlaceVisit], resumedAt: Double? = nil) -> (target: PlaceVisit, between: [PlaceVisit])? {
        guard later.areaID != nil else {
            guard let latest = book.last, latest.areaID == nil ? latest.readsOn(into: later) : later.isRemainder(of: latest) else { return nil }
            return (latest, [])
        }
        guard later.label == nil else { return nil }
        var placeless: [PlaceVisit] = []
        for visit in book.reversed() {
            guard visit.edition == later.edition, visit.day == later.day, visit.label == nil else { return nil }
            if visit.areaID != nil, !samePlace(visit.areaID, later.areaID) { return nil }
            if visit.mode != later.mode { continue }
            guard visit.areaID != nil else { placeless.insert(visit, at: 0); continue }
            guard visit.isNear(later) || visit.endsWhere(resumedAt) else { continue }
            let joined = visit.joined(with: later)
            return (visit, placeless.filter { $0.isNear(joined) })
        }
        return nil
    }
    /// Whether two areas are one place, as a book's pin shows them: the same area, two that
    /// touch (GPS drift at one spot lands in the next cell, or an uncertain fix in a coarser
    /// area), or two in the same named town, which share a pin. Both shown or both hidden, and
    /// not named differently by the reader. Nil is no place.
    func samePlace(_ first: String?, _ second: String?) -> Bool {
        if first == second { return true }
        guard let first, let second, let a = areas[first], let b = areas[second] else { return false }
        return Self.separation(a, b) == nil
    }
    /// Why two areas are not one place, or nil when they are.
    enum Separation: Equatable {
        case hidden, named, apart(metres: Int)
    }
    static func separation(_ a: ReadingArea, _ b: ReadingArea) -> Separation? {
        if a.id == b.id { return nil }
        if a.isHidden != b.isHidden { return .hidden }
        if a.personalName != b.personalName { return .named }
        if let town = a.cityKey, town == b.cityKey { return nil }
        let distance = OfflinePlaceNamer.distance(CLLocationCoordinate2D(latitude: a.latitude, longitude: a.longitude),
                                                  CLLocationCoordinate2D(latitude: b.latitude, longitude: b.longitude))
        return distance <= a.radius + b.radius ? nil : .apart(metres: Int(distance.rounded()))
    }

    /// Folds each visit into the earlier one of its book it is part of (`joinTarget`), with the
    /// stretches with no place between them. Returns whether anything changed.
    mutating func mergeResumedVisits() -> Bool {
        var kept: [PlaceVisit] = []
        var changed = false
        for visit in visits.sorted(by: { $0.order < $1.order }) {
            let book = kept.filter { $0.edition == visit.edition }
            guard let (target, between) = joinTarget(for: visit, among: book) else { kept.append(visit); continue }
            let index = kept.firstIndex { $0.id == target.id }!
            kept[index] = (between + [visit]).reduce(target) { $0.joined(with: $1) }
            let absorbed = Set(between.map(\.id))
            kept.removeAll { absorbed.contains($0.id) }
            changed = true
        }
        if changed { visits = kept }
        return changed
    }
}
