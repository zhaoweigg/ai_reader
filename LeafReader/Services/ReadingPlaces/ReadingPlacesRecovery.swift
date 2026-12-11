import Combine
import Foundation

@MainActor
final class ReadingPlacesRecovery: ObservableObject {
    struct Source: Identifiable {
        let id: UUID
        let savedAt: Date
    }

    private struct Settings: Codable {
        var device = UUID()
        var bookmark: Data?
        var folderName: String?
        var enabled = false
        var removeCopy = false
        var lastSaved: Date?
        var savedRevision = -1
        /// The reader's own choice. Absent in files from 1.61.0, which only existed once a
        /// copy had been turned on, and absent when no choice was ever made.
        var turnedOff: Bool?
    }

    typealias Verifier = @Sendable (URL) throws -> URL

    private let journal: ReadingPlaceJournal
    private let settingsFile: URL
    @Published private var settings = Settings()
    @Published private(set) var settingsReadable = true
    @Published private(set) var issue: Issue?
    /// What the system reported when `issue` was set: flags and error codes, no names.
    @Published private(set) var issueDetail: String?
    @Published private(set) var busy = false
    /// The iCloud Drive folder Leaf already syncs with, when there is one.
    var candidate: () -> URL? = { nil }
    private let verify: Verifier
    private var pending: Task<Void, Never>?
    private var observer: AnyCancellable?
    private var foreground = false

    enum Issue: Equatable {
        case verifyFolder, notICloud, sharedFolder, downloadPending, uploadPending, stale, unavailable
    }

    init(journal: ReadingPlaceJournal, directory: URL,
         verify: @escaping Verifier = { try ReadingPlacesRecoveryFolder.verify($0) }) {
        self.journal = journal
        self.verify = verify
        settingsFile = directory.appendingPathComponent("recovery-settings.json")
        loadSettings()
        observer = journal.$contents.dropFirst().sink { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.schedule()
                // The first reading place is when the copy starts to matter.
                if self?.foreground == true { await self?.adoptCandidate() }
            }
        }
    }

    /// A verified folder is chosen and the copy is kept there.
    var isEnabled: Bool { settings.enabled }
    /// The copy is on unless the reader turned it off: an install that never chose wants one.
    var isWanted: Bool { settingsReadable && (settings.enabled || settings.turnedOff != true) }
    /// On, but there is no verified iCloud Drive folder to keep the copy in yet.
    var isWaitingForFolder: Bool { isWanted && !settings.enabled && !settings.removeCopy }
    var folderName: String? { settings.folderName }
    var lastSaved: Date? { settings.lastSaved }
    var pendingDeletion: Bool {
        settings.removeCopy || (settings.enabled && journal.recoveryHistory.lastDeletionRevision > max(0, settings.savedRevision))
    }

    func setForeground(_ value: Bool) {
        foreground = value
        if value {
            if !settingsReadable { loadSettings() }
            schedule()
            // Nothing is written to iCloud Drive for a reader who has no reading places.
            if journal.recoveryHistory.revision > 0 { Task { await adoptCandidate() } }
        } else {
            pending?.cancel()
            pending = nil
        }
    }

    /// Keeps the copy in the folder Leaf syncs with, when the copy is on and has no folder yet.
    func adoptCandidate() async {
        guard isWaitingForFolder, let folder = candidate() else { return }
        await enable(in: folder)
    }

    /// Turning the copy on is the reader's choice too; the folder follows from `adoptCandidate`
    /// or the folder picker.
    func turnOn() {
        guard settingsReadable, !busy, !settings.removeCopy, settings.turnedOff == true else { return }
        var next = settings
        next.turnedOff = false
        do { try persist(next) } catch { fail(error) }
    }

    func enable(in url: URL) async {
        guard settingsReadable, !busy, !settings.removeCopy, !settings.enabled else { return }
        busy = true
        clearIssue()
        defer { busy = false }
        let verify = verify
        do {
            let (bookmark, name) = try await Task.detached(priority: .utility) {
                let opened = url.startAccessingSecurityScopedResource()
                defer { if opened { url.stopAccessingSecurityScopedResource() } }
                let folder = try verify(url)
                // The bookmark keeps the access the picker gave, which belongs to the picked URL.
                return (try url.bookmarkData(), FileManager.default.displayName(atPath: folder.path))
            }.value
            var next = settings
            next.bookmark = bookmark
            next.folderName = name
            next.enabled = true
            next.turnedOff = false
            next.savedRevision = -1
            next.lastSaved = nil
            try persist(next)
            schedule()
        } catch { fail(error, folder: url) }
    }

    func turnOff() {
        guard settingsReadable, !busy, isWanted else { return }
        var next = settings
        next.turnedOff = true
        // A copy that was never kept has nothing to remove.
        if settings.enabled {
            next.enabled = false
            next.removeCopy = true
        }
        do {
            try persist(next)
            clearIssue()
            schedule()
        } catch { fail(error) }
    }

    func savePending() async {
        guard settingsReadable, foreground, !busy, settings.enabled || settings.removeCopy else { return }
        let revision = journal.recoveryHistory.revision
        // An empty journal that never changed is not worth a file in the reader's folder.
        guard settings.removeCopy || (revision > settings.savedRevision && revision > 0) else { return }
        busy = true
        clearIssue()
        defer { busy = false }
        var destination: URL?
        do {
            let folder = try configuredFolder()
            destination = folder
            let files = ReadingPlacesRecoveryFiles(folder: folder)
            let device = settings.device
            var next = settings
            if settings.removeCopy {
                try await Task.detached(priority: .utility) { try files.remove(device: device) }.value
                next.removeCopy = false
                next.bookmark = nil
                next.folderName = nil
                next.lastSaved = nil
                next.savedRevision = -1
            } else {
                let copy = try journal.recoveryCopy(device: device, now: Date())
                next.lastSaved = try await Task.detached(priority: .utility) { try files.write(copy) }.value
                next.savedRevision = copy.revision
            }
            try persist(next)
            if settings.enabled && journal.recoveryHistory.revision > settings.savedRevision { schedule() }
        } catch {
            fail(error, folder: destination)
            // iCloud Drive confirms an upload a little after the write; look again without
            // waiting for the next reading place.
            if issue == .uploadPending || issue == .downloadPending { schedule(after: 15) }
        }
    }

    func recoverySources(in folder: URL) async -> [Source] {
        guard !busy else { return [] }
        busy = true
        clearIssue()
        defer { busy = false }
        do {
            let files = ReadingPlacesRecoveryFiles(folder: folder)
            return try await Task.detached(priority: .utility) {
                try files.sourceDevices().map { device in
                    let copy = try files.read(device: device)
                    return Source(id: device, savedAt: copy.savedAt)
                }.sorted { $0.savedAt > $1.savedAt }
            }.value
        } catch {
            fail(error, folder: folder)
            return []
        }
    }

    func restore(device: UUID, in folder: URL, beforeReplace: () -> Void) async -> Bool {
        guard settingsReadable, !busy else { return false }
        busy = true
        clearIssue()
        defer { busy = false }
        do {
            let files = ReadingPlacesRecoveryFiles(folder: folder)
            let copy = try await Task.detached(priority: .utility) { try files.read(device: device) }.value
            beforeReplace()
            try journal.restore(copy, localDevice: settings.device)
            return true
        } catch {
            fail(error, folder: folder)
            return false
        }
    }

    private func schedule(after seconds: Double = 3) {
        guard foreground, settings.enabled || settings.removeCopy, pending == nil else { return }
        pending = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) }
            catch { return }
            guard let self else { return }
            self.pending = nil
            await self.savePending()
        }
    }

    private func configuredFolder() throws -> URL {
        guard let bookmark = settings.bookmark else { throw ReadingPlacesRecoveryCopy.Failure.unavailable }
        var stale = false
        let url = try URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale)
        if stale {
            let opened = url.startAccessingSecurityScopedResource()
            defer { if opened { url.stopAccessingSecurityScopedResource() } }
            _ = try verify(url)
            var next = settings
            next.bookmark = try url.bookmarkData()
            try persist(next)
        }
        return url
    }

    /// Recovery consent, device identity and the folder bookmark are device-local too.
    private func loadSettings() {
        guard FileManager.default.fileExists(atPath: settingsFile.path) else {
            settingsReadable = true
            clearIssue()
            return
        }
        do {
            try ReadingPlacesBackupExclusion.excludeDirectory(settingsFile.deletingLastPathComponent())
            var saved = try JSONDecoder().decode(Settings.self, from: Data(contentsOf: settingsFile))
            // 1.61.0 wrote this file only when a copy was turned on, so a file that says
            // "not enabled" and carries no choice means the reader turned the copy off.
            if saved.turnedOff == nil { saved.turnedOff = !saved.enabled }
            settings = saved
            settingsReadable = true
            clearIssue()
        } catch {
            settingsReadable = false
            fail(error)
        }
    }

    private func persist(_ next: Settings) throws {
        let directory = settingsFile.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUnlessOpen])
        try ReadingPlacesBackupExclusion.excludeDirectory(directory)
        try JSONEncoder().encode(next).write(to: settingsFile, options: [.atomic, .completeFileProtectionUnlessOpen])
        settings = next
    }

    private func clearIssue() {
        issue = nil
        issueDetail = nil
    }

    private func fail(_ error: Error, folder: URL? = nil) {
        issue = Self.issue(for: error)
        let error = error as NSError
        var detail = "\(error.domain) \(error.code)"
        if let folder {
            let opened = folder.startAccessingSecurityScopedResource()
            defer { if opened { folder.stopAccessingSecurityScopedResource() } }
            detail += "; " + ReadingPlacesRecoveryFolder.report(folder)
        }
        issueDetail = detail
    }

    private static func issue(for error: Error) -> Issue {
        switch error {
        case ReadingPlacesRecoveryFolder.Failure.notICloudDrive: return .notICloud
        case ReadingPlacesRecoveryFolder.Failure.shared: return .sharedFolder
        case is ReadingPlacesRecoveryFolder.Failure: return .verifyFolder
        case ReadingPlacesRecoveryCopy.Failure.downloadPending: return .downloadPending
        case ReadingPlacesRecoveryCopy.Failure.uploadPending: return .uploadPending
        case ReadingPlacesRecoveryCopy.Failure.stale: return .stale
        default: return .unavailable
        }
    }
}
