#if DEBUG
import Foundation
import UIKit

/// Today's portion records for UI tests, described in one launch value.
///
/// - `LEAF_UI_PORTION_FIXTURE` seeds this device's record for a sample book, once: a relaunch
///   with the same test ID keeps whatever the test changed since.
/// - `LEAF_UI_PORTION_OTHER_DEVICE` writes the record another device left in the sync
///   fixture's folder (needs `LEAF_UI_SYNC_FIXTURE`). With `when=background` it is written
///   each time the app leaves the foreground instead, so the sync on return brings it into a
///   book that is already open.
/// - `LEAF_UI_PORTION_CLOCK` (see `PortionClock`) moves "today"; day offsets below count from it.
///
/// The value is `key=value` pairs joined by `|`, every key optional:
///
/// | Key | Value | Default |
/// |---|---|---|
/// | `book` | a sample's title | The Art of Noticing here, A Field Guide to Slow Days on the other device |
/// | `plan` | `minutes:10`, `pages:5`, `finishBy:+3` (days from today), `finishBy:2026-12-18`, `none` | `minutes:10` |
/// | `planID`, `revision` | small numbers; the same `planID` on both devices is one plan | `1`, `1` |
/// | `edited` | seconds from now the plan was last edited by hand | `-3600` |
/// | `startDay`, `start` | the plan's first day (days from today) and place | `0`, `@0` |
/// | `today` | `plan`, `justForToday`, `another`, `none` | `plan` |
/// | `portionID`, `day`, `zone`, `made` | today's portion: ID number, day (days from today), time zone, seconds from now | `1`, `0`, the clock's, `-60` |
/// | `amount` | as `plan`, what today's stop was worked out from | the plan's |
/// | `from`, `stop` | places | the plan's start; `pdf:4@0.04` in a PDF, else an empty locator at 0.05 |
/// | `toEnd`, `spoken` | `1` | off |
/// | `minutes` | the portion's "About N min" | the minutes asked for |
/// | `passed` | seconds from now it was passed | not passed |
/// | `reached`, `reachedAt` | the latest place reached, and seconds from now | none, `-60` |
/// | `ended` | `1`: the plan was ended (End plan) | |
/// | `restorable` | `1`: a finish ended the plan and keeps it for Undo | |
///
/// A place is `locator@progress`, such as `epubcfi(/6/8!/4/2/1:0)@0.31`, `pdf:59@0.4958` or `@0.2`.
/// Tests that need the stop painted pass a real CFI; an empty locator is a stop this copy cannot place.
enum UITestPortionFixture {
    /// Seeds this device's record for the fixture's book, unless the book already has one.
    @MainActor static func seed(_ store: ReadingPortionStore, library: LibraryStore) {
        guard let spec = UITesting.value(.portionFixture) else { return }
        let values = parse(spec)
        let title = values["book"] ?? "The Art of Noticing"
        guard let book = library.books.first(where: { $0.title == title }), store.record(book.fingerprint) == nil,
              let record = record(values, fingerprint: book.fingerprint, isPDF: book.format == .pdf) else { return }
        store.adopt([book.fingerprint: record])
    }

    /// Writes the other device's record into the sync fixture's folder.
    static func seedOtherDevice(in folder: SyncFolder) {
        guard let spec = UITesting.value(.portionOtherDevice) else { return }
        let values = parse(spec)
        let title = values["book"] ?? "A Field Guide to Slow Days"
        guard let source = sample(title), let fingerprint = try? LibraryDisk.fingerprint(source) else { return }
        let write = {
            guard let record = record(values, fingerprint: fingerprint, isPDF: source.pathExtension == "pdf") else { return }
            try? FileManager.default.createDirectory(at: folder.portions, withIntermediateDirectories: true)
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            try? encoder.encode(record).write(to: folder.portions.appendingPathComponent(fingerprint + ".json"), options: .atomic)
        }
        if values["when"] == "background" {
            otherDevice = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                                                 object: nil, queue: .main) { _ in write() }
        } else { write() }
    }
    private static var otherDevice: NSObjectProtocol?

    // MARK: Building a record

    static func parse(_ spec: String) -> [String: String] {
        var values: [String: String] = [:]
        for pair in spec.split(separator: "|") {
            guard let equals = pair.firstIndex(of: "=") else { values[String(pair)] = "1"; continue }
            values[String(pair[..<equals])] = String(pair[pair.index(after: equals)...])
        }
        return values
    }

    static func record(_ values: [String: String], fingerprint: String, isPDF: Bool) -> PortionRecord? {
        let now = PortionClock.now, today = PortionClock.today
        func number(_ key: String, _ fallback: Double) -> Double { values[key].flatMap(Double.init) ?? fallback }
        func date(_ key: String, _ fallback: Double) -> Date { now.addingTimeInterval(number(key, fallback)) }
        func day(_ key: String) -> PortionDay { today.adding(days: Int(number(key, 0))) }
        func amount(_ text: String) -> PortionAmount? {
            let parts = text.split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { return nil }
            switch parts[0] {
            case "minutes": return Int(parts[1]).map { .minutes($0) }
            case "pages": return Int(parts[1]).map { .pages($0) }
            case "finishBy":
                if parts[1].hasPrefix("+") || parts[1].hasPrefix("-") { return Int(parts[1]).map { .finishBy(today.adding(days: $0)) } }
                let ymd = parts[1].split(separator: "-").compactMap { Int($0) }
                return ymd.count == 3 ? .finishBy(PortionDay(year: ymd[0], month: ymd[1], day: ymd[2])) : nil
            default: return nil
            }
        }
        func place(_ text: String?) -> PortionPlace? {
            guard let text, let at = text.lastIndex(of: "@") else { return nil }
            return PortionPlace(locator: String(text[..<at]), progress: Double(text[text.index(after: at)...]) ?? 0)
        }
        func id(_ key: String, _ prefix: String) -> UUID {
            UUID(uuidString: prefix + String(format: "%012d", Int(number(key, 1))))!
        }

        var record = PortionRecord(fingerprint: fingerprint)
        if let text = values["reached"], let reached = place(text) {
            record.reached = reached; record.reachedAt = date("reachedAt", -60)
        }
        let planText = values["plan"] ?? "minutes:10"
        guard planText != "none" else { return record }
        guard let planAmount = amount(planText) else { return nil }
        let start = place(values["start"]) ?? PortionPlace(locator: "", progress: 0)
        let plan = PortionPlan(id: id("planID", "00000000-0000-4000-8000-"), revision: Int(number("revision", 1)),
                               editedAt: date("edited", -3600), amount: planAmount, startDay: day("startDay"), start: start)
        if values["ended"] == "1" { record.ended[plan.id] = now; return record }
        if values["restorable"] == "1" { record.ended[plan.id] = now; record.restorable = plan; return record }
        record.plan = plan

        let basis = values["today"] ?? "plan"
        guard basis != "none", let kind = TodaysPortion.Basis(rawValue: basis) else { return record }
        let portionAmount = values["amount"].flatMap(amount) ?? planAmount
        let from = place(values["from"]) ?? start
        let stop = place(values["stop"]) ?? (isPDF ? PortionPlace(locator: PDFLocator.page(4), progress: 0.04)
                                                   : PortionPlace(locator: "", progress: 0.05))
        var about: Int?
        if case .minutes(let minutes) = portionAmount { about = Int(number("minutes", Double(minutes))) }
        record.today = TodaysPortion(id: id("portionID", "00000000-0000-4000-9000-"), planID: plan.id, planRevision: plan.revision,
                                     basis: kind, day: day("day"), timeZone: values["zone"] ?? PortionClock.timeZone.identifier,
                                     madeAt: date("made", -60), amount: portionAmount, from: from, stop: stop,
                                     toEnd: values["toEnd"] == "1", aboutMinutes: about, spoken: values["spoken"] == "1",
                                     passedAt: values["passed"].flatMap(Double.init).map { now.addingTimeInterval($0) })
        return record
    }

    /// A bundled sample by its title, which is its file name.
    private static func sample(_ title: String) -> URL? {
        guard let folder = Bundle.main.resourceURL?.appendingPathComponent("Samples", isDirectory: true) else { return nil }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.first { ($0 as NSString).deletingPathExtension == title }.map { folder.appendingPathComponent($0) }
    }
}
#endif
