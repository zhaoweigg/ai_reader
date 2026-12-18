import Combine
import Foundation

/// Today's portion for every book: one record per book fingerprint, each in its own file.
///
/// Kept in Application Support (not Documents, which Files shows), in a folder left out of
/// device backups. With sync on, each record also travels as `Portions/<fingerprint>.json`
/// in the reader's own iCloud Drive folder; `ICloudSync` merges and hands the result back
/// through `adopt`. Nothing here moves the page, touches Listen or reads book text.
@MainActor
final class ReadingPortionStore: ObservableObject {
    @Published private(set) var records: [String: PortionRecord] = [:]
    /// The fingerprint of each book whose record changed, on this device or through sync.
    let changes = PassthroughSubject<String, Never>()
    /// Called after a change made on this device is saved, so iCloud sync can follow it.
    var onChange: (() -> Void)?
    private let directory: URL?

    /// Application Support is not shown in Files; UI and unit tests keep it inside their own root.
    nonisolated static func directory(in root: URL? = nil) -> URL {
        let base = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Portions", isDirectory: true)
    }

    /// A store kept in `directory`, or only in memory without one.
    init(directory: URL? = nil) {
        self.directory = directory
        guard let directory else { return }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let decoder = JSONDecoder()
        for name in names where name.hasSuffix(".json") {
            let fingerprint = String(name.dropLast(5))
            guard Self.isFingerprint(fingerprint),
                  let data = try? Data(contentsOf: directory.appendingPathComponent(name)),
                  let record = try? decoder.decode(PortionRecord.self, from: data),
                  record.fingerprint == fingerprint, record.schema <= PortionRecord.currentSchema else { continue }
            records[fingerprint] = record
        }
    }

    /// A content fingerprint as the library makes them, checked before it becomes a file name.
    nonisolated static func isFingerprint(_ value: String) -> Bool {
        value.count == 64 && value.allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }

    func record(_ fingerprint: String) -> PortionRecord? { records[fingerprint] }
    func plan(_ fingerprint: String) -> PortionPlan? { records[fingerprint]?.plan }
    func today(_ fingerprint: String) -> TodaysPortion? { records[fingerprint]?.today }

    // MARK: Changes made by hand

    /// Sets a new plan, replacing any other. Today's portion of the old plan goes with it.
    @discardableResult
    func setPlan(_ fingerprint: String, amount: PortionAmount, start: PortionPlace, startDay: PortionDay,
                 at now: Date = PortionClock.now) throws -> PortionPlan {
        let plan = PortionPlan(id: UUID(), revision: 1, editedAt: now, amount: amount, startDay: startDay, start: start)
        try update(fingerprint) { record in
            Self.replacePlan(&record, with: plan, at: now)
            Self.startReaching(&record, plan, at: now)
            record.today = nil
        }
        return plan
    }

    /// Changes the plan by hand: one more revision. Today's portion, made for the old
    /// revision, is dropped; the reader works out a new one.
    @discardableResult
    func revisePlan(_ fingerprint: String, at now: Date = PortionClock.now, _ change: (inout PortionPlan) -> Void) throws -> PortionPlan {
        guard var plan = plan(fingerprint) else { throw PortionStoreError.noPlan }
        change(&plan)
        plan.revision += 1
        plan.editedAt = now
        try update(fingerprint) { record in
            record.plan = plan
            if record.today?.planRevision != plan.revision { record.today = nil }
        }
        return plan
    }

    /// A new finish date. The starting day and place stay, so the pace is still judged from them.
    @discardableResult
    func changeFinishDate(_ fingerprint: String, to day: PortionDay, at now: Date = PortionClock.now) throws -> PortionPlan {
        guard plan(fingerprint)?.amount.isDatePlan == true else { throw PortionStoreError.noPlan }
        return try revisePlan(fingerprint, at: now) { $0.amount = .finishBy(day) }
    }

    /// Saves a portion as today's stop.
    ///
    /// - `.plan`: minutes or pages start a plan of their own for today; a finish date
    ///   refreshes today's stop of the date plan already set for that date (its edit time and
    ///   revision stay, so a refresh never beats an edit), or starts a new date plan.
    /// - `.justForToday`, `.another`: a portion beside the plan already set, which stays as it is.
    @discardableResult
    func mark(_ fingerprint: String, preview: PortionPreview, basis: TodaysPortion.Basis, spoken: Bool = false,
              day: PortionDay = PortionClock.today, timeZone: TimeZone = PortionClock.timeZone,
              at now: Date = PortionClock.now) throws -> TodaysPortion {
        var plan = plan(fingerprint)
        switch basis {
        case .plan:
            if case .finishBy = preview.amount, let current = plan, current.amount == preview.amount {
                break
            }
            plan = PortionPlan(id: UUID(), revision: 1, editedAt: now, amount: preview.amount, startDay: day, start: preview.from)
        case .justForToday, .another:
            guard plan != nil else { throw PortionStoreError.noPlan }
        }
        let current = plan!
        let isNewPlan = current.id != records[fingerprint]?.plan?.id
        let portion = TodaysPortion(id: UUID(), planID: current.id, planRevision: current.revision, basis: basis, day: day,
                                    timeZone: timeZone.identifier, madeAt: now, amount: preview.amount, from: preview.from,
                                    stop: preview.stop, toEnd: preview.toEnd, aboutMinutes: preview.aboutMinutes,
                                    spoken: spoken, passedAt: nil, script: preview.script)
        try update(fingerprint) { record in
            Self.replacePlan(&record, with: current, at: now)
            if isNewPlan { Self.startReaching(&record, current, at: now) }
            record.today = portion
        }
        return portion
    }

    /// A new date plan counts from where it starts: a place reached under an earlier plan,
    /// perhaps far from here after a jump, must not become tomorrow's start.
    private static func startReaching(_ record: inout PortionRecord, _ plan: PortionPlan, at now: Date) {
        guard plan.amount.isDatePlan else { return }
        record.reached = plan.start
        record.reachedAt = now
    }

    /// A plan replaced by another is ended, so an older copy of it elsewhere cannot come back.
    private static func replacePlan(_ record: inout PortionRecord, with plan: PortionPlan, at now: Date) {
        if let old = record.plan, old.id != plan.id { record.ended[old.id] = max(now, record.ended[old.id] ?? .distantPast) }
        record.plan = plan
    }

    /// Reading or listening went past today's stop. Once set it stays.
    func markPassed(_ fingerprint: String, portion id: UUID, at now: Date = PortionClock.now) throws {
        guard let today = today(fingerprint), today.id == id, today.passedAt == nil else { return }
        try update(fingerprint) { $0.today?.passedAt = now }
    }

    /// The latest place reached by reading or listening, never by a jump. Kept only while a
    /// date plan is set, since only the next day's share needs it.
    func noteReached(_ fingerprint: String, place: PortionPlace, at now: Date = PortionClock.now) {
        guard let record = records[fingerprint], record.plan?.amount.isDatePlan == true, record.reached != place else { return }
        try? update(fingerprint) { record in
            record.reached = place
            record.reachedAt = now
        }
    }

    /// End plan: the plan and its mark go, and nothing else. A late copy cannot bring it back.
    func endPlan(_ fingerprint: String, at now: Date = PortionClock.now) throws {
        guard let record = records[fingerprint], record.plan != nil || record.today != nil || record.restorable != nil else { return }
        try update(fingerprint) { record in
            if let plan = record.plan { record.ended[plan.id] = now }
            Self.forgetRestorable(&record, at: now)
            record.plan = nil
            record.today = nil
        }
    }

    // MARK: A new day

    /// What opening a book finds about today's stop.
    enum Opening: Equatable {
        /// Nothing to do: no plan, or today's stop is already for today.
        case current
        /// A date plan with no stop for today yet: the reader works one out.
        case newDay
        /// Another device marked a later day than this one's: shown with its date and Refresh.
        case markedFor(PortionDay)
        /// A minutes or pages portion from an earlier day ended with its day.
        case cleared
    }

    /// Called when a book opens, never during a sitting: one that runs past midnight keeps its mark.
    @discardableResult
    func beginDay(_ fingerprint: String, today: PortionDay = PortionClock.today, at now: Date = PortionClock.now) -> Opening {
        guard let record = records[fingerprint], let plan = record.plan else { return .current }
        if let portion = record.today {
            if portion.day > today { return .markedFor(portion.day) }
            if portion.day == today { return .current }
        }
        guard !plan.amount.isDatePlan else { return .newDay }
        let day = record.today?.day ?? plan.startDay
        guard day < today else { return .current }
        // A minutes portion is for today only and leaves nothing behind but its tombstone.
        try? update(fingerprint) { record in
            record.ended[plan.id] = now
            record.plan = nil
            record.today = nil
        }
        return .cleared
    }

    // MARK: The library

    /// The book was finished, by reading to its end or by hand: the plan ends and is kept
    /// for Undo. Returns the plan's ID for the Undo to name.
    @discardableResult
    func bookFinished(_ fingerprint: String, at now: Date = PortionClock.now) -> UUID? {
        guard let plan = plan(fingerprint) else { return nil }
        do {
            try update(fingerprint) { record in
                record.ended[plan.id] = now
                record.restorable = plan
                record.plan = nil
                record.today = nil
            }
            return plan.id
        } catch { return nil }
    }

    /// Undo of a finish brings the same plan back, one revision on. Today's stop is worked
    /// out when the book is next opened.
    func undoFinish(_ fingerprint: String, planID: UUID?, at now: Date = PortionClock.now) {
        guard let planID, var plan = records[fingerprint]?.restorable, plan.id == planID else { return }
        plan.revision += 1
        plan.editedAt = now
        try? update(fingerprint) { record in
            record.plan = plan
            record.restorable = nil
            record.today = nil
        }
    }

    /// Read again starts with no plan: everything goes, and the plan a finish kept is ended again.
    func readAgain(_ fingerprint: String, at now: Date = PortionClock.now) {
        guard let record = records[fingerprint], record.plan != nil || record.today != nil
                || record.reached != nil || record.restorable != nil else { return }
        try? update(fingerprint) { record in
            if let plan = record.plan { record.ended[plan.id] = now }
            Self.forgetRestorable(&record, at: now)
            record.plan = nil; record.today = nil
            record.reached = nil; record.reachedAt = nil
        }
    }

    /// The book left the library: its plan goes with it, file and all. Sync removes the
    /// copy in iCloud Drive with the book's own record.
    func bookRemoved(_ fingerprint: String) {
        guard Self.isFingerprint(fingerprint) else { return }
        if let url = fileURL(fingerprint) { try? FileManager.default.removeItem(at: url) }
        guard records.removeValue(forKey: fingerprint) != nil else { return }
        changes.send(fingerprint)
    }

    /// Clearing the plan a finish kept also re-stamps its tombstone, so another device's
    /// older copy of it cannot come back.
    private static func forgetRestorable(_ record: inout PortionRecord, at now: Date) {
        guard let restorable = record.restorable else { return }
        record.ended[restorable.id] = max(now, record.ended[restorable.id] ?? .distantPast)
        record.restorable = nil
    }

    // MARK: Sync

    /// Takes records merged with iCloud Drive. Each is merged again with this device's
    /// record, so a change made here while the exchange ran is kept. Never schedules
    /// another sync and never touches the page or Listen.
    func adopt(_ merged: [String: PortionRecord], removed: Set<String> = []) {
        for fingerprint in removed { bookRemoved(fingerprint) }
        for (fingerprint, incoming) in merged where Self.isFingerprint(fingerprint) && incoming.fingerprint == fingerprint {
            let current = records[fingerprint]
            let result = current.map { $0.merged(with: incoming) } ?? incoming
            guard result != current, (try? write(result)) != nil else { continue }
            records[fingerprint] = result
            changes.send(fingerprint)
        }
    }

    // MARK: Files

    private func update(_ fingerprint: String, _ change: (inout PortionRecord) -> Void) throws {
        guard Self.isFingerprint(fingerprint) else { throw PortionStoreError.unavailable }
        let current = records[fingerprint]
        var record = current ?? PortionRecord(fingerprint: fingerprint)
        change(&record)
        guard record != current else { return }
        do { try write(record) } catch { throw PortionStoreError.unavailable }
        records[fingerprint] = record
        changes.send(fingerprint)
        onChange?()
    }

    private func fileURL(_ fingerprint: String) -> URL? {
        directory?.appendingPathComponent(fingerprint + ".json")
    }

    private func write(_ record: PortionRecord) throws {
        guard let directory, let url = fileURL(record.fingerprint) else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Left out of device backups: with sync off, portions stay on this device only.
        try ReadingPlacesBackupExclusion.excludeDirectory(directory)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(record).write(to: url, options: .atomic)
    }
}

enum PortionStoreError: LocalizedError {
    case noPlan, unavailable
    var errorDescription: String? {
        switch self {
        case .noPlan: return "This book has no plan any more. Set today's portion again."
        case .unavailable: return "Today's portion could not be saved. The earlier one is kept."
        }
    }
}

/// What the sheet says about sync: "Syncs with your Leaf folder in iCloud Drive",
/// "Changes waiting to sync" or "On this iPhone".
enum PortionSyncStatus: Equatable {
    case connected, waiting, local

    init(isConnected: Bool, status: ICloudSync.Status) {
        guard isConnected else { self = .local; return }
        switch status {
        case .upToDate: self = .connected
        case .off: self = .local
        case .syncing, .failed: self = .waiting
        }
    }
}

extension ICloudSync {
    var portionSyncStatus: PortionSyncStatus { PortionSyncStatus(isConnected: isConnected, status: status) }
}

/// The reading estimates and the switch Today's portion shares with reading goals.
/// The three synced ones are in `SyncedSettings.keys`; the rest stay on this device.
enum PortionSettings {
    /// Words a minute for Latin-script text.
    static let latinPaceKey = "reading.pace.latin"
    /// Characters a minute for Chinese and Japanese text.
    static let cjkPaceKey = "reading.pace.cjk"
    /// Whether Ahead, On track and Behind show, in Today's portion and in reading goals alike.
    static let showPaceKey = "reading.showPace"
    /// Until 1.78.1 reading goals kept a switch of their own, on one device only.
    static let retiredGoalPaceKey = "goals.showPace"
    static let latinPaceDefault = 200.0
    static let cjkPaceDefault = 300.0

    // On this device only.
    static let askedLatinKey = "portion.asked.latin"
    static let askedCJKKey = "portion.asked.cjk"
    static let pendingQuestionKey = "portion.pendingQuestion"
    static func listenPauseKey(_ portion: UUID) -> String { "portion.listenPause.\(portion.uuidString)" }

    static func latinPace(_ defaults: UserDefaults) -> Double { pace(.latin, in: defaults) }
    static func cjkPace(_ defaults: UserDefaults) -> Double { pace(.cjk, in: defaults) }
    static func showsPace(_ defaults: UserDefaults) -> Bool { defaults.object(forKey: showPaceKey) as? Bool ?? true }

    /// Once, at launch: pace switched off for reading goals stays off in the one switch both now
    /// share, which syncs. The old value is then removed, so it never overrules a later choice.
    static func adoptGoalPaceSwitch(_ defaults: UserDefaults) {
        guard defaults.object(forKey: retiredGoalPaceKey) != nil else { return }
        if !defaults.bool(forKey: retiredGoalPaceKey) { defaults.set(false, forKey: showPaceKey) }
        defaults.removeObject(forKey: retiredGoalPaceKey)
    }

    static func pace(_ script: PortionScript, in defaults: UserDefaults) -> Double {
        let fallback = script == .latin ? latinPaceDefault : cjkPaceDefault
        return positive(defaults.object(forKey: paceKey(script))) ?? fallback
    }

    @discardableResult
    static func setPace(_ value: Double, for script: PortionScript, in defaults: UserDefaults) -> Bool {
        guard value.isFinite else { return false }
        let clamped = clampedPace(value, for: script)
        guard clamped != pace(script, in: defaults) else { return false }
        defaults.set(clamped, forKey: paceKey(script))
        return true
    }

    private static func paceKey(_ script: PortionScript) -> String {
        script == .latin ? latinPaceKey : cjkPaceKey
    }

    private static func clampedPace(_ value: Double, for script: PortionScript) -> Double {
        min(max(value, 50), script == .latin ? 600 : 900)
    }

    /// A number, or text holding one: a `-reading.pace.latin 30` launch argument arrives as text
    /// and is found ahead of the stored value.
    private static func positive(_ value: Any?) -> Double? {
        guard let number = (value as? NSNumber)?.doubleValue ?? (value as? String).flatMap(Double.init),
              number.isFinite, number > 0 else { return nil }
        return number
    }
}

/// The time and the calendar day Today's portion works in. UI tests move "today" forward
/// (and may set the zone) with `LEAF_UI_PORTION_CLOCK`, as Recap's clock does.
enum PortionClock {
    static var now: Date {
        #if DEBUG
        if let offset = fixture?.offset { return Date().addingTimeInterval(offset) }
        #endif
        return Date()
    }
    static var timeZone: TimeZone {
        #if DEBUG
        if let zone = fixture?.zone { return zone }
        #endif
        return .current
    }
    static var today: PortionDay { PortionDay(now, in: timeZone) }

    #if DEBUG
    /// "86400" moves the clock a day ahead; "86400@Asia/Tokyo" also reads days in Tokyo.
    private static var fixture: (offset: TimeInterval?, zone: TimeZone?)? {
        guard let value = UITesting.value(.portionClock) else { return nil }
        let parts = value.split(separator: "@", maxSplits: 1).map(String.init)
        return (parts.first.flatMap(TimeInterval.init), parts.count > 1 ? TimeZone(identifier: parts[1]) : nil)
    }
    #endif
}
