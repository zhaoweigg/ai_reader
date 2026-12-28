import SwiftUI
import CryptoKit

/// Keeps the library, reading positions, bookmarks, highlights and notes, Ask
/// Leaf conversations and shared settings in a folder the user picked in
/// iCloud Drive. Book files are uploaded once and downloaded when a book is
/// opened (or all at once when books are kept on the device).
@MainActor
final class ICloudSync: ObservableObject {
    enum Status: Equatable { case off, syncing, upToDate, failed(String) }

    /// Why a sync stopped before it could mistake a library it cannot read or save for an empty one.
    private enum LibraryFailure: LocalizedError {
        case notLoaded, notSaved
        var errorDescription: String? {
            switch self {
            case .notLoaded: return String(localized: "Leaf could not open your library, so it did not sync. Nothing in iCloud Drive was changed. Close Leaf and open it again.")
            case .notSaved: return String(localized: "Leaf could not save your library, so what came from iCloud Drive was not added. What is on this device stays as it is. Check that the device has free space; Leaf tries again by itself.")
            }
        }
    }

    @Published private(set) var status = Status.off
    @Published private(set) var lastSynced: Date?
    @Published private(set) var folderName: String?
    @Published private(set) var cloudBytes: Int64 = 0
    @Published private(set) var downloading: Set<UUID> = []
    /// Recordings the last sync found neither here nor in iCloud Drive. Their notes and
    /// passages sync as usual; a device that still has the audio supplies it on its next sync.
    @Published private(set) var missingRecordings: Set<UUID>
    @Published var keepBooks: Bool { didSet { defaults.set(keepBooks, forKey: Keys.keepBooks); if keepBooks { schedule(after: 0) } } }

    var isConnected: Bool { folder != nil }
    /// Only offered as a destination; reading places require their own consent and verification.
    var readingPlacesRecoveryCandidate: URL? { folder?.root }
    private let library: LibraryStore
    /// Today's portion: its records travel beside the books they belong to.
    private let portions: ReadingPortionStore?
    /// Set reading goal: one counted-books list for every year, never tied to a book record.
    private let goals: ReadingGoalStore?
    private let defaults: UserDefaults
    private let stateDirectory: URL
    private var folder: SyncFolder?
    private var scopedRoot: URL?
    private var pending: Task<Void, Never>?
    private var running: Task<Void, Never>?
    private var timer: Timer?

    enum Keys {
        static let bookmark = "sync.folderBookmark", keepBooks = "sync.keepBooks"
        static let missingRecordings = "sync.missingRecordings"
        static let lastSynced = "sync.lastSynced", stamps = "sync.settingsStamps", snapshot = "sync.settingsSnapshot"
    }

    init(library: LibraryStore, defaults: UserDefaults, stateDirectory: URL, folderOverride: URL? = nil,
         portions: ReadingPortionStore? = nil, goals: ReadingGoalStore? = nil) {
        self.library = library; self.portions = portions; self.goals = goals; self.defaults = defaults; self.stateDirectory = stateDirectory
        keepBooks = defaults.object(forKey: Keys.keepBooks) as? Bool ?? true
        lastSynced = defaults.object(forKey: Keys.lastSynced) as? Date
        missingRecordings = Set((defaults.stringArray(forKey: Keys.missingRecordings) ?? []).compactMap(UUID.init))
        // The baseline belongs to the library it was written with. Kept for a new one, it would
        // make every book the new library lacks look like one the reader removed here.
        if library.isNew { try? FileManager.default.removeItem(at: baselineURL) }
        if let folderOverride { connect(folderOverride, persist: false) }
        else if let bookmark = defaults.data(forKey: Keys.bookmark) {
            var stale = false
            if let url = try? URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale) {
                connect(url, persist: stale)
            }
        }
        library.onSave = { [weak self] in self?.schedule(after: 2) }
        portions?.onChange = { [weak self] in self?.schedule(after: 2) }
        goals?.onChange = { [weak self] in self?.schedule(after: 2) }
        goals?.setSyncConnected(folder != nil)
        stampSettings()
        settingsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: defaults, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stampSettings() }
        }
    }
    private var settingsObserver: NSObjectProtocol?

    // MARK: Connecting

    /// Uses a folder from the Files picker. The folder must be in iCloud Drive
    /// for other devices to see it.
    func choose(_ url: URL) { connect(url, persist: true); schedule(after: 0) }

    func disconnect() {
        pending?.cancel(); timer?.invalidate(); timer = nil
        scopedRoot?.stopAccessingSecurityScopedResource()
        scopedRoot = nil; folder = nil; folderName = nil
        defaults.removeObject(forKey: Keys.bookmark)
        try? FileManager.default.removeItem(at: baselineURL)
        goals?.setSyncConnected(false)
        noteMissingRecordings([])
        status = .off
    }

    private func connect(_ url: URL, persist: Bool) {
        scopedRoot?.stopAccessingSecurityScopedResource()
        let scoped = url.startAccessingSecurityScopedResource()
        scopedRoot = scoped ? url : nil
        if persist, let bookmark = try? url.bookmarkData() { defaults.set(bookmark, forKey: Keys.bookmark) }
        folder = SyncFolder(root: url)
        folderName = FileManager.default.displayName(atPath: url.path)
        goals?.setSyncConnected(true)
        status = lastSynced == nil ? .syncing : .upToDate
        timer?.invalidate()
        // Other devices' changes arrive through iCloud Drive without notice; check once a minute.
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.schedule(after: 0) }
        }
    }

    var isInICloud: Bool {
        guard let root = folder?.root else { return false }
        return (try? root.resourceValues(forKeys: [.isUbiquitousItemKey]).isUbiquitousItem) ?? false
    }

    // MARK: Syncing

    func schedule(after seconds: Double) {
        guard folder != nil else { return }
        pending?.cancel()
        pending = Task { [weak self] in
            if seconds > 0 { try? await Task.sleep(for: .seconds(seconds)) }
            guard !Task.isCancelled else { return }
            await self?.syncNow()
        }
    }

    func syncNow() async {
        guard let folder else { return }
        if let running { await running.value; return }
        // This pass includes the edits that queued an automatic sync already.
        pending?.cancel()
        pending = nil
        let task = Task { await perform(folder) }
        running = task
        await task.value
        running = nil
    }

    private func perform(_ folder: SyncFolder) async {
        // Its empty list of books would read as every book removed here.
        guard library.isLoaded else { status = .failed(LibraryFailure.notLoaded.localizedDescription); return }
        status = .syncing
        // Persist the latest passage without scheduling another pass through
        // our own onSave callback. Real edits during the exchange still notify.
        library.flush(notifyObservers: false)
        let local = library.books
        let baseline = loadBaseline()
        let settings = localSettings()
        let chatDirectory = library.disk?.root.appendingPathComponent("ChatHistory", isDirectory: true)
        let archive = chatDirectory.flatMap { try? ChatHistoryStore(directory: $0, conversation: "") }
        let chats = (try? archive?.conversations().map { try archive!.export($0) }) ?? []
        // The one-time cover copy carries the book file's own art; chosen covers travel apart.
        let localCovers = Dictionary(uniqueKeysWithValues: local.compactMap { book in library.originalCoverURL(book).map { (book.fingerprint, $0) } })
        let localFiles = Dictionary(uniqueKeysWithValues: local.compactMap { book in
            library.isDownloaded(book) ? library.fileURL(book).map { (book.fingerprint, $0) } : nil })
        let coversDirectory = library.disk?.coversDirectory
        let voiceNotesDirectory = library.disk?.voiceNotesDirectory
        let customCoversDirectory = library.disk?.customCoversDirectory
        let localPortions = portions?.records
        // A goal file a newer Leaf wrote on this device is left out of the sync altogether.
        let localGoals = goals?.isAvailable == true ? goals?.file : nil
        do {
            let result = try await Task.detached(priority: .utility) {
                try Self.exchange(folder: folder, local: local, baseline: baseline, localFiles: localFiles,
                                  localCovers: localCovers, coversDirectory: coversDirectory,
                                  settings: settings, chats: archive == nil ? nil : chats, voiceNotesDirectory: voiceNotesDirectory,
                                  customCoversDirectory: customCoversDirectory, portions: localPortions, goals: localGoals)
            }.value
            try adopt(result)
            for conversation in result.chats { try archive?.adopt(conversation) }
            if keepBooks { await downloadMissing() }
            lastSynced = Date(); defaults.set(lastSynced, forKey: Keys.lastSynced)
            cloudBytes = result.cloudBytes
            noteMissingRecordings(result.missingRecordings)
            status = .upToDate
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    private func noteMissingRecordings(_ ids: Set<UUID>) {
        guard ids != missingRecordings else { return }
        missingRecordings = ids
        defaults.set(ids.map(\.uuidString).sorted(), forKey: Keys.missingRecordings)
    }

    struct Exchange {
        var records: [SyncedBook]
        var newCovers: [String: String]
        var settings: SyncedSettings
        var chats: [SyncedConversation]
        var baseline: SyncBaseline
        var cloudBytes: Int64
        /// Clips a highlight names whose audio is neither on this device nor in iCloud Drive.
        var missingRecordings: Set<UUID> = []
        /// Today's portion, merged, for books still in the library.
        var portions: [String: PortionRecord] = [:]
        /// Books removed on some device: their portion records go too.
        var removedPortions: Set<String> = []
        /// Set reading goal: the counted-books list merged with every copy in iCloud Drive.
        var goals: BooksGoalFile?
    }

    /// Reads, merges and writes every record. Runs off the main actor; file
    /// coordination may wait for iCloud downloads.
    nonisolated static func exchange(folder: SyncFolder, local: [Book], baseline: SyncBaseline, localFiles: [String: URL],
                                     localCovers: [String: URL], coversDirectory: URL?, settings: SyncedSettings,
                                     chats: [SyncedConversation]?, voiceNotesDirectory: URL? = nil, customCoversDirectory: URL? = nil,
                                     portions: [String: PortionRecord]? = nil, goals: BooksGoalFile? = nil,
                                     now: Date = Date()) throws -> Exchange {
        try folder.prepare()
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let decoder = JSONDecoder()
        let remoteNames = folder.names(in: folder.library).filter { $0.hasSuffix(".json") }.map { String($0.dropLast(5)) }
        let fingerprints = Set(local.map(\.fingerprint)).union(remoteNames).union(baseline.books.keys)
        var records: [SyncedBook] = []
        var newCovers: [String: String] = [:]
        var nextBaseline = SyncBaseline()
        var removedVoiceNotes: Set<UUID> = [], missingRecordings: Set<UUID> = []
        var mergedPortions: [String: PortionRecord] = [:], removedPortions: Set<String> = []
        let cloudCustomCovers = Dictionary(grouping: folder.names(in: folder.customCovers).filter { CustomCoverFiles.fingerprint(of: $0) != nil },
                                           by: { String($0.prefix(64)) })

        for fingerprint in fingerprints.sorted() {
            let url = folder.library.appendingPathComponent(fingerprint + ".json")
            let versions = try folder.readAllVersions(url).compactMap { try? decoder.decode(SyncedBook.self, from: $0) }
            let remote = versions.dropFirst().reduce(versions.first) { $0?.merged(with: $1) }
            let book = local.first { $0.fingerprint == fingerprint }
            var mine = book.map(SyncedBook.init)
            if let base = baseline.books[fingerprint] {
                if book == nil, var removed = remote, !removed.isRemoved {
                    // Removed on this device since the last sync.
                    removed.removedAt = now
                    mine = removed
                }
                if var current = mine, book != nil {
                    for id in base.bookmarks where !current.bookmarks.contains(where: { $0.id == id }) { current.deletedBookmarks[id] = now }
                    for id in base.annotations where !current.annotations.contains(where: { $0.id == id }) { current.deletedAnnotations[id] = now }
                    mine = current
                }
            }
            guard var merged = [mine, remote].compactMap({ $0 }).reduce(nil, { (sum: SyncedBook?, next) in sum?.merged(with: next) ?? next }) else { continue }
            if merged.isRemoved {
                // Retain the annotation/text tombstones, but deleting a book also
                // deletes its audio. Reimporting it must not restore missing media.
                for index in merged.annotations.indices where merged.annotations[index].voiceNote != nil {
                    merged.annotations[index].voiceNote = nil
                    merged.annotations[index].voiceNoteUpdatedAt = max(merged.removedAt ?? now, merged.annotations[index].voiceNoteUpdatedAt ?? .distantPast)
                    merged.annotations[index].updatedAt = max(merged.annotations[index].updatedAt, merged.annotations[index].voiceNoteUpdatedAt!)
                }
            } else {
                // Make clips durable before publishing their references. A new
                // phone downloads audio even when book files are kept in iCloud.
                for annotation in merged.annotations where annotation.voiceNote != nil {
                    let note = annotation.voiceNote!
                    guard let voiceNotesDirectory, note.valid, annotation.voiceNoteUpdatedAt != nil else { throw VoiceNoteError.invalidRecording }
                    try FileManager.default.createDirectory(at: voiceNotesDirectory, withIntermediateDirectories: true)
                    let local = VoiceNoteFiles(directory: voiceNotesDirectory)
                    let destination = local.url(for: note), cloud = folder.voiceNotes.appendingPathComponent(note.fileName)
                    if try folder.isAbsent(cloud) {
                        if try SyncFolder.isAbsent(destination) {
                            // Nothing to exchange here. The note keeps naming its clip, so a device
                            // that still has the audio uploads it, and everything else syncs.
                            missingRecordings.insert(note.id)
                            continue
                        }
                        try VoiceNoteFiles.verify(destination, note: note)
                        try folder.upload(destination, to: cloud)
                    }
                    if (try? VoiceNoteFiles.verify(destination, note: note)) == nil {
                        let staging = voiceNotesDirectory.appendingPathComponent("." + UUID().uuidString + ".m4a")
                        defer { try? FileManager.default.removeItem(at: staging) }
                        try folder.download(cloud, to: staging, maximumBytes: note.byteCount)
                        try VoiceNoteFiles.verify(staging, note: note)
                        if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
                        try FileManager.default.moveItem(at: staging, to: destination)
                    }
                }
            }
            let previousAudio = Set((remote?.annotations ?? []).compactMap { $0.voiceNote?.id })
            let currentAudio = Set(merged.annotations.compactMap { $0.voiceNote?.id })
            var deletedAudio = merged.deletedVoiceNotes ?? [:]
            for id in previousAudio.subtracting(currentAudio) {
                deletedAudio[id] = deletedAudio[id] ?? now
            }
            merged.deletedVoiceNotes = deletedAudio.isEmpty ? nil : deletedAudio
            removedVoiceNotes.formUnion((merged.deletedVoiceNotes ?? [:]).keys)
            let chosenCover = merged.isRemoved ? nil : merged.coverChoice?.image.flatMap { CustomCoverFiles.isValid($0, fingerprint: fingerprint) ? $0 : nil }
            if let chosenCover, let customCoversDirectory {
                // Upload a chosen cover before the record that names it; fetch one chosen elsewhere.
                // A failed copy is tried again on the next pass and never blocks the rest.
                let local = customCoversDirectory.appendingPathComponent(chosenCover), cloud = folder.customCovers.appendingPathComponent(chosenCover)
                let haveLocal = FileManager.default.fileExists(atPath: local.path)
                if haveLocal, !folder.exists(cloud) { try? folder.upload(local, to: cloud) }
                if !haveLocal, folder.exists(cloud) { Self.downloadCustomCover(cloud, to: local, folder: folder) }
            }
            // Replaced, reset and removed covers leave iCloud Drive. A device whose newer upload
            // is caught here uploads it again on its next pass, since its record still names it.
            // A record an older Leaf rewrote carries no choice at all, and deletes nothing.
            for name in cloudCustomCovers[fingerprint] ?? [] where name != chosenCover && (merged.isRemoved || merged.coverChoice != nil) {
                try? folder.remove(folder.customCovers.appendingPathComponent(name))
            }
            if merged != remote || versions.count > 1 {
                try folder.write(encoder.encode(merged), to: url)
                folder.resolveConflicts(url)
            }
            let bookURL = folder.books.appendingPathComponent(fingerprint + "." + merged.format.rawValue)
            let coverURL = folder.covers.appendingPathComponent(fingerprint + ".png")
            if merged.isRemoved {
                try? folder.remove(bookURL); try? folder.remove(coverURL)
            } else {
                if let file = localFiles[fingerprint], !folder.exists(bookURL) { try folder.upload(file, to: bookURL) }
                if let cover = localCovers[fingerprint], FileManager.default.fileExists(atPath: cover.path), !folder.exists(coverURL) {
                    try? folder.upload(cover, to: coverURL)
                }
                if book == nil, let coversDirectory, folder.exists(coverURL) {
                    let name = fingerprint + ".png"
                    if (try? folder.download(coverURL, to: coversDirectory.appendingPathComponent(name))) != nil { newCovers[fingerprint] = name }
                }
                nextBaseline.books[fingerprint] = .init(bookmarks: Set(merged.bookmarks.map(\.id)), annotations: Set(merged.annotations.map(\.id)))
            }
            if let portions {
                switch exchangePortion(fingerprint, local: portions[fingerprint], bookRemoved: merged.isRemoved, folder: folder) {
                case .merged(let record): mergedPortions[fingerprint] = record
                case .removed: removedPortions.insert(fingerprint)
                case .skipped: break
                }
            }
            records.append(merged)
        }
        // Delete only clips explicitly unlinked by a merged edit, never every
        // unreferenced file: another device can be uploading before its manifest.
        let referencedAudio = Set(records.flatMap { $0.annotations.compactMap { $0.voiceNote?.id } })
        for id in removedVoiceNotes.subtracting(referencedAudio) { try folder.remove(folder.voiceNotes.appendingPathComponent(id.uuidString.lowercased() + ".m4a")) }

        var mergedChats: [SyncedConversation] = []
        if let chats {
            let remoteChats = folder.names(in: folder.chats).filter { $0.hasSuffix(".json") }
            var conversations = Set(chats.map(\.conversation))
            var remoteByName: [String: SyncedConversation] = [:]
            for name in remoteChats {
                let url = folder.chats.appendingPathComponent(name)
                let versions = try folder.readAllVersions(url).compactMap { try? decoder.decode(SyncedConversation.self, from: $0) }
                guard let first = versions.first else { continue }
                remoteByName[name] = versions.dropFirst().reduce(first) { $0.merged(with: $1) }
                conversations.insert(first.conversation)
            }
            for conversation in conversations.sorted() {
                let name = chatFileName(conversation)
                let url = folder.chats.appendingPathComponent(name)
                let mine = chats.first { $0.conversation == conversation } ?? SyncedConversation(conversation: conversation, messages: [])
                let remote = remoteByName[name]
                let merged = remote.map { mine.merged(with: $0) } ?? mine
                if merged != remote { try folder.write(encoder.encode(merged), to: url); folder.resolveConflicts(url) }
                if merged != mine { mergedChats.append(merged) }
            }
        }

        let remoteSettings = try folder.readAllVersions(folder.settings).compactMap { try? decoder.decode(SyncedSettings.self, from: $0) }
        let mergedSettings = remoteSettings.reduce(settings) { $0.merged(with: $1) }
        if mergedSettings != remoteSettings.first || remoteSettings.count > 1 {
            try folder.write(encoder.encode(mergedSettings), to: folder.settings)
            folder.resolveConflicts(folder.settings)
        }
        return Exchange(records: records, newCovers: newCovers, settings: mergedSettings, chats: mergedChats, baseline: nextBaseline,
                        cloudBytes: folder.size(of: folder.books) + folder.size(of: folder.covers) + folder.size(of: folder.voiceNotes)
                            + folder.size(of: folder.customCovers),
                        missingRecordings: missingRecordings,
                        portions: mergedPortions, removedPortions: removedPortions,
                        goals: goals.flatMap { exchangeGoals(local: $0, folder: folder) })
    }

    /// The counted-books list: this device's file merged with every copy in iCloud Drive, written
    /// back when that changed anything. Never blocks the rest of the sync: when iCloud Drive
    /// cannot be read, or a later version of Leaf wrote a copy, the list is left alone until next
    /// time, and that copy is never overwritten. Nothing is written before any goal was set.
    nonisolated static func exchangeGoals(local: BooksGoalFile, folder: SyncFolder) -> BooksGoalFile? {
        let url = folder.goalBooks
        guard let stored = try? folder.readAllVersions(url) else { return nil }
        var versions: [BooksGoalFile] = []
        for data in stored {
            switch ReadingGoalStore.decode(data) {
            case .newer: return nil
            case .damaged: continue // left out of the merge and replaced
            case .file(let file): versions.append(file)
            }
        }
        let remote = versions.dropFirst().reduce(versions.first) { $0?.merged(with: $1) }
        let merged = versions.reduce(local) { $0.merged(with: $1) }.merged(with: BooksGoalFile())
        if merged.isEmpty, stored.isEmpty { return merged }
        if merged != remote || stored.count > 1 {
            try? FileManager.default.createDirectory(at: folder.goals, withIntermediateDirectories: true)
            if let data = try? ReadingGoalStore.encode(merged), (try? folder.write(data, to: url)) != nil { folder.resolveConflicts(url) }
            else { return nil }
        }
        return merged
    }

    enum PortionOutcome: Equatable { case merged(PortionRecord), removed, skipped }

    /// Today's portion for one book: this device's record merged with every copy in iCloud
    /// Drive, written back when that changed anything. A removed book takes its record with
    /// it. A portion never blocks the rest of the sync: when iCloud Drive cannot be read, or a
    /// later version of Leaf wrote the copy, this book's portion is left alone until next time.
    nonisolated static func exchangePortion(_ fingerprint: String, local: PortionRecord?, bookRemoved: Bool,
                                            folder: SyncFolder) -> PortionOutcome {
        guard ReadingPortionStore.isFingerprint(fingerprint) else { return .skipped }
        let url = folder.portions.appendingPathComponent(fingerprint + ".json")
        if bookRemoved {
            try? folder.remove(url)
            return .removed
        }
        struct Schema: Decodable { var schema: Int? }
        let decoder = JSONDecoder()
        guard let stored = try? folder.readAllVersions(url) else { return .skipped }
        var versions: [PortionRecord] = []
        for data in stored {
            if let schema = try? decoder.decode(Schema.self, from: data), (schema.schema ?? 1) > PortionRecord.currentSchema { return .skipped }
            // A damaged copy is left out of the merge and replaced.
            if let record = try? decoder.decode(PortionRecord.self, from: data), record.fingerprint == fingerprint { versions.append(record) }
        }
        let remote = versions.dropFirst().reduce(versions.first) { $0?.merged(with: $1) }
        guard let merged = [local, remote].compactMap({ $0 }).reduce(nil, { (sum: PortionRecord?, next) in sum?.merged(with: next) ?? next })
        else { return .skipped }
        if merged != remote || stored.count > 1 {
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            if let data = try? encoder.encode(merged), (try? folder.write(data, to: url)) != nil { folder.resolveConflicts(url) }
        }
        return .merged(merged)
    }

    /// Fetches a chosen cover into place only when it is an image this app could have stored.
    nonisolated private static func downloadCustomCover(_ cloud: URL, to local: URL, folder: SyncFolder) {
        let staging = local.deletingLastPathComponent().appendingPathComponent("." + UUID().uuidString + ".jpg")
        defer { try? FileManager.default.removeItem(at: staging) }
        try? FileManager.default.createDirectory(at: local.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? folder.download(cloud, to: staging)) != nil, CustomCoverFiles.isAcceptable(staging) else { return }
        try? FileManager.default.moveItem(at: staging, to: local)
    }

    nonisolated static func chatFileName(_ conversation: String) -> String {
        if conversation.count <= 80, conversation.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) {
            return conversation + ".json"
        }
        return SHA256.hash(data: Data(conversation.utf8)).map { String(format: "%02x", $0) }.joined() + ".json"
    }

    /// Applies merged records to the library. Changes made on this device while
    /// the exchange ran are merged in again, so they are not lost. Throws when the library
    /// could not be saved: nothing else of the result is kept then, the baseline least of all,
    /// so the next pass starts from what this device really has.
    private func adopt(_ result: Exchange) throws {
        var books: [Book] = []
        for record in result.records {
            if let existing = library.books.first(where: { $0.fingerprint == record.fingerprint }) {
                guard !record.isRemoved else { continue }
                var book = existing
                record.merged(with: SyncedBook(existing)).apply(to: &book)
                books.append(book)
            } else if !record.isRemoved {
                let id = UUID()
                var book = Book(id: id, title: record.title, author: record.author, fileName: id.uuidString + "." + record.format.rawValue,
                                format: record.format, fingerprint: record.fingerprint, importedAt: record.importedAt)
                book.coverFileName = result.newCovers[record.fingerprint]
                book.metadataVersion = book.coverFileName == nil ? nil : BookMetadataLoader.version
                record.apply(to: &book)
                books.append(book)
            }
        }
        // Books imported here during the exchange are kept for the next pass.
        books += library.books.filter { book in !result.records.contains { $0.fingerprint == book.fingerprint } }
        let order = Dictionary(uniqueKeysWithValues: library.books.enumerated().map { ($1.fingerprint, $0) })
        books.sort { (order[$0.fingerprint] ?? .max, $0.importedAt) < (order[$1.fingerprint] ?? .max, $1.importedAt) }
        guard library.adoptSynced(books) else { throw LibraryFailure.notSaved }
        let deletedAudio = result.records.reduce(into: Set<UUID>()) { $0.formUnion(($1.deletedVoiceNotes ?? [:]).keys) }
        library.removeUnreferencedVoiceNoteFiles(deletedAudio)
        adoptSettings(result.settings)
        // Only the stored records change: the page, Listen and its pause are the reader's.
        portions?.adopt(result.portions, removed: result.removedPortions)
        if let merged = result.goals { goals?.adopt(merged) }
        saveBaseline(result.baseline)
    }

    // MARK: Book files

    #if DEBUG
    private var seriesDownloadAttempted = false
    #endif

    /// Downloads a synced book's file before it is opened.
    func download(_ book: Book) async throws {
        guard !library.isDownloaded(book) else { return }
        #if DEBUG
        if UITesting.flag(.seriesDownloadRetry), !seriesDownloadAttempted {
            seriesDownloadAttempted = true
            throw LibraryError.unavailable
        }
        #endif
        guard let folder, let destination = library.fileURL(book) else { throw LibraryError.unavailable }
        let source = folder.books.appendingPathComponent(book.fingerprint + "." + book.format.rawValue)
        downloading.insert(book.id)
        defer { downloading.remove(book.id) }
        try await Task.detached(priority: .userInitiated) { try folder.download(source, to: destination) }.value
        await library.refreshMissingMetadata()
    }

    /// Where a listed book's file is, for its badge and for opening it.
    enum BookFile { case here, inICloud, notDownloaded, missing }
    func file(of book: Book) -> BookFile {
        if library.isDownloaded(book) { return .here }
        if isConnected { return .inICloud }
        // A book that was here for a completed sync has its file in the sync folder.
        return lastSynced.map { book.importedAt <= $0 } == true ? .notDownloaded : .missing
    }
    /// Why a book cannot open while this device is not syncing, and how to get it back.
    func unavailableNotice(for book: Book) -> LibraryNotice? {
        switch file(of: book) {
        case .here, .inICloud: return nil
        case .notDownloaded:
            return LibraryNotice(title: String(localized: "“\(book.title)” is not downloaded"),
                                 message: String(localized: "Reconnect in Settings › iCloud to download this book. Your place, highlights and notes are kept."))
        case .missing:
            return LibraryNotice(title: String(localized: "The file of “\(book.title)” is missing"),
                                 message: String(localized: "Leaf cannot find it on this device. If this book was in iCloud Drive, reconnect in Settings › iCloud to download it. Your place, highlights and notes are kept."))
        }
    }

    private func downloadMissing() async {
        for book in library.books where !library.isDownloaded(book) {
            try? await download(book)
        }
    }

    /// Frees space by deleting local copies of books already in iCloud Drive.
    func removeDownloads(keeping open: UUID? = nil) {
        guard let folder else { return }
        keepBooks = false
        for book in library.books where book.id != open && library.isDownloaded(book) {
            let cloud = folder.books.appendingPathComponent(book.fingerprint + "." + book.format.rawValue)
            guard folder.exists(cloud), let file = library.fileURL(book) else { continue }
            try? FileManager.default.removeItem(at: file)
        }
        objectWillChange.send()
    }

    var localBookBytes: Int64 {
        library.books.reduce(0) { total, book in
            guard library.isDownloaded(book), let url = library.fileURL(book) else { return total }
            return total + Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }

    // MARK: Settings

    /// Shared settings with when each last changed on this device.
    private func localSettings() -> SyncedSettings {
        stampSettings()
        let stamps = defaults.dictionary(forKey: Keys.stamps) as? [String: Date] ?? [:]
        var result = SyncedSettings()
        for key in SyncedSettings.keys {
            guard let data = encodedSetting(key) else { continue }
            result.values[key] = .init(data: data, updatedAt: stamps[key] ?? .distantPast)
        }
        return result
    }

    /// Records when shared settings change, so the newer change wins on another
    /// device. Writes only when something changed: it runs on every defaults change.
    private func stampSettings() {
        // Writing the stamps posts another defaults change synchronously.
        guard !stamping else { return }
        stamping = true
        defer { stamping = false }
        var stamps = defaults.dictionary(forKey: Keys.stamps) as? [String: Date] ?? [:]
        var snapshot = defaults.dictionary(forKey: Keys.snapshot) as? [String: Data] ?? [:]
        var changed = false
        for key in SyncedSettings.keys {
            guard let data = encodedSetting(key), snapshot[key] != data else { continue }
            snapshot[key] = data; stamps[key] = Date(); changed = true
        }
        guard changed else { return }
        defaults.set(snapshot, forKey: Keys.snapshot); defaults.set(stamps, forKey: Keys.stamps)
    }
    private var stamping = false

    private func encodedSetting(_ key: String) -> Data? {
        defaults.object(forKey: key).flatMap(Self.encodedSetting)
    }
    private static func encodedSetting(_ value: Any) -> Data? {
        try? PropertyListSerialization.data(fromPropertyList: [value], format: .binary, options: 0)
    }

    /// Stores a shared setting that Leaf itself brought up to date, not the reader. Its time
    /// moves on by a moment only: enough to replace the old form on the other devices, never a
    /// newer choice the reader made on one of them.
    static func convertSetting(_ key: String, to value: Any, in defaults: UserDefaults) {
        let changed = (defaults.dictionary(forKey: Keys.stamps) as? [String: Date])?[key]
        defaults.set(value, forKey: key)
        guard let changed, let stored = defaults.object(forKey: key).flatMap(encodedSetting), stored == encodedSetting(value) else { return }
        // Read again: an observer may have stamped the change just now.
        var stamps = defaults.dictionary(forKey: Keys.stamps) as? [String: Date] ?? [:]
        var snapshot = defaults.dictionary(forKey: Keys.snapshot) as? [String: Data] ?? [:]
        stamps[key] = changed.addingTimeInterval(0.001); snapshot[key] = stored
        defaults.set(snapshot, forKey: Keys.snapshot); defaults.set(stamps, forKey: Keys.stamps)
    }

    private func adoptSettings(_ merged: SyncedSettings) {
        var stamps = defaults.dictionary(forKey: Keys.stamps) as? [String: Date] ?? [:]
        var snapshot = defaults.dictionary(forKey: Keys.snapshot) as? [String: Data] ?? [:]
        var incoming: [String: Any] = [:]
        for (key, value) in merged.values where SyncedSettings.keys.contains(key) && snapshot[key] != value.data {
            guard let decoded = try? PropertyListSerialization.propertyList(from: value.data, format: nil) as? [Any],
                  let first = decoded.first else { continue }
            incoming[key] = first
            snapshot[key] = value.data; stamps[key] = value.updatedAt
        }
        guard !incoming.isEmpty else { return }
        // Each write below posts a defaults change at once. The incoming values keep the time
        // they came with: stamped as this device's own edits they would go out again, and could
        // win over a newer choice made on another device.
        stamping = true
        defer { stamping = false }
        defaults.set(snapshot, forKey: Keys.snapshot); defaults.set(stamps, forKey: Keys.stamps)
        for (key, value) in incoming { defaults.set(value, forKey: key) }
    }

    // MARK: Baseline

    private var baselineURL: URL { stateDirectory.appendingPathComponent("sync-baseline.json") }
    private func loadBaseline() -> SyncBaseline {
        (try? JSONDecoder().decode(SyncBaseline.self, from: Data(contentsOf: baselineURL))) ?? SyncBaseline()
    }
    private func saveBaseline(_ baseline: SyncBaseline) {
        try? FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(baseline).write(to: baselineURL, options: .atomic)
    }
}
