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
    }

    private let journal: ReadingPlaceJournal
    private let settingsFile: URL
    @Published private var settings = Settings()
    @Published private(set) var settingsReadable = true
    @Published private(set) var issue: Issue?
    @Published private(set) var busy = false
    private var pending: Task<Void, Never>?
    private var observer: AnyCancellable?
    private var foreground = false

    enum Issue: Equatable {
        case verifyFolder, sharedFolder, downloadPending, uploadPending, stale, unavailable
    }

    init(journal: ReadingPlaceJournal, directory: URL) {
        self.journal = journal
        settingsFile = directory.appendingPathComponent("recovery-settings.json")
        loadSettings()
        observer = journal.$contents.dropFirst().sink { [weak self] _ in
            Task { @MainActor [weak self] in self?.schedule() }
        }
    }

    var isEnabled: Bool { settings.enabled }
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
        } else {
            pending?.cancel()
            pending = nil
        }
    }

    func enable(in url: URL) async {
        guard settingsReadable, !busy, !settings.removeCopy, !settings.enabled else { return }
        busy = true
        issue = nil
        defer { busy = false }
        do {
            let (bookmark, name) = try await Task.detached(priority: .utility) {
                let opened = url.startAccessingSecurityScopedResource()
                defer { if opened { url.stopAccessingSecurityScopedResource() } }
                let folder = try ReadingPlacesRecoveryFolder.verify(url)
                return (try folder.bookmarkData(), FileManager.default.displayName(atPath: folder.path))
            }.value
            var next = settings
            next.bookmark = bookmark
            next.folderName = name
            next.enabled = true
            next.savedRevision = -1
            next.lastSaved = nil
            try persist(next)
            schedule()
        } catch { issue = Self.issue(for: error) }
    }

    func turnOff() {
        guard settingsReadable, !busy, settings.enabled else { return }
        var next = settings
        next.enabled = false
        next.removeCopy = true
        do {
            try persist(next)
            schedule()
        } catch { issue = Self.issue(for: error) }
    }

    func savePending() async {
        guard settingsReadable, foreground, !busy, settings.enabled || settings.removeCopy else { return }
        let revision = journal.recoveryHistory.revision
        guard settings.removeCopy || revision > settings.savedRevision else { return }
        busy = true
        issue = nil
        defer { busy = false }
        do {
            let folder = try configuredFolder()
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
        } catch { issue = Self.issue(for: error) }
    }

    func recoverySources(in folder: URL) async -> [Source] {
        guard !busy else { return [] }
        busy = true
        issue = nil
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
            issue = Self.issue(for: error)
            return []
        }
    }

    func restore(device: UUID, in folder: URL, beforeReplace: () -> Void) async -> Bool {
        guard settingsReadable, !busy else { return false }
        busy = true
        issue = nil
        defer { busy = false }
        do {
            let files = ReadingPlacesRecoveryFiles(folder: folder)
            let copy = try await Task.detached(priority: .utility) { try files.read(device: device) }.value
            beforeReplace()
            try journal.restore(copy, localDevice: settings.device)
            return true
        } catch {
            issue = Self.issue(for: error)
            return false
        }
    }

    private func schedule() {
        guard foreground, settings.enabled || settings.removeCopy, pending == nil else { return }
        pending = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(3)) }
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
            let folder = try ReadingPlacesRecoveryFolder.verify(url)
            var next = settings
            next.bookmark = try folder.bookmarkData()
            try persist(next)
        }
        return url
    }

    /// Recovery consent, device identity and the folder bookmark are device-local too.
    private func loadSettings() {
        guard FileManager.default.fileExists(atPath: settingsFile.path) else {
            settingsReadable = true
            issue = nil
            return
        }
        do {
            try ReadingPlacesBackupExclusion.excludeDirectory(settingsFile.deletingLastPathComponent())
            settings = try JSONDecoder().decode(Settings.self, from: Data(contentsOf: settingsFile))
            settingsReadable = true
            issue = nil
        } catch {
            settingsReadable = false
            issue = .unavailable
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

    private static func issue(for error: Error) -> Issue {
        switch error {
        case ReadingPlacesRecoveryFolder.Failure.shared: return .sharedFolder
        case is ReadingPlacesRecoveryFolder.Failure: return .verifyFolder
        case ReadingPlacesRecoveryCopy.Failure.downloadPending: return .downloadPending
        case ReadingPlacesRecoveryCopy.Failure.uploadPending: return .uploadPending
        case ReadingPlacesRecoveryCopy.Failure.stale: return .stale
        default: return .unavailable
        }
    }
}
