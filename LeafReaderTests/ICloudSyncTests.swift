import XCTest
import SwiftUI
@testable import LeafReader

private struct NoCredentials: ChatCredentialStore {
    func read(account: String) throws -> String? { nil }
    func write(_ key: String?, account: String) throws {}
}

/// Two simulated devices share one folder standing in for iCloud Drive.
@MainActor
final class ICloudSyncTests: XCTestCase {
    @MainActor private struct Device {
        let library: LibraryStore
        let sync: ICloudSync
        let defaults: UserDefaults
        let root: URL
        let portions: ReadingPortionStore
        let goals: ReadingGoalStore?
        func chats(_ conversation: String) throws -> ChatHistoryStore {
            try ChatHistoryStore(directory: root.appendingPathComponent("ChatHistory", isDirectory: true), conversation: conversation)
        }
    }
    private var cleanup: [URL] = []
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("LeafSyncTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        cleanup.append(folder)
    }
    override func tearDown() async throws {
        for url in cleanup { try? FileManager.default.removeItem(at: url) }
    }

    /// A new device, or with `restarting` the next start of Leaf on that one.
    private func device(keepBooks: Bool = true, automaticSync: Bool = false, connected: Bool = true, withGoals: Bool = true,
                        goalZone: TimeZone = .current, goalNow: @escaping () -> Date = Date.init, restarting: Device? = nil) throws -> Device {
        let root = restarting?.root ?? FileManager.default.temporaryDirectory.appendingPathComponent("LeafSyncDevice-\(UUID().uuidString)", isDirectory: true)
        cleanup.append(root)
        let library = LibraryStore(root: root, seedSamples: false, metadataLoader: { _, _ in BookMetadata(title: nil, author: nil, cover: nil) })
        let defaults = try restarting?.defaults ?? XCTUnwrap(UserDefaults(suiteName: "LeafSyncTests.\(UUID().uuidString)"))
        defaults.set(keepBooks, forKey: ICloudSync.Keys.keepBooks)
        let portions = ReadingPortionStore(directory: ReadingPortionStore.directory(in: root))
        library.portions = portions
        // Set reading goal; a device without it stands for an older Leaf.
        let goals = withGoals ? ReadingGoalStore(directory: ReadingGoalStore.directory(in: root), defaults: defaults,
                                                 calendar: ReadingGoalStore.gregorian(goalZone), now: goalNow) : nil
        library.goals = goals
        let sync = ICloudSync(library: library, defaults: defaults, stateDirectory: root.appendingPathComponent("SyncState"),
                              folderOverride: connected ? folder : nil, portions: portions, goals: goals)
        if !automaticSync { library.onSave = nil; portions.onChange = nil; goals?.onChange = nil } // Most cases sync explicitly.
        return Device(library: library, sync: sync, defaults: defaults, root: root, portions: portions, goals: goals)
    }

    private func importBook(_ device: Device) async throws -> Book {
        let url = try XCTUnwrap(Bundle(for: type(of: self)).url(forResource: "Density.html", withExtension: nil, subdirectory: "Fixtures"))
        await device.library.importBooks([url])
        return try XCTUnwrap(device.library.books.last)
    }

    private func annotation(_ text: String, at fraction: Double) -> BookAnnotation {
        BookAnnotation(text: text, locator: "epubcfi(/6/2!/4/\(Int(fraction * 100)))", chapter: "One", fraction: fraction)
    }

    private func voiceNote(_ device: Device, book: Book, at fraction: Double = 0.3) async throws -> (BookAnnotation, URL) {
        let draft = device.root.appendingPathComponent("recording.m4a")
        try VoiceNoteFixture.write(to: draft, duration: 1.4)
        var note = annotation("A spoken thought 中文", at: fraction)
        note.note = "Keep the written note too"
        note.voiceNote = try VoiceNoteFiles.inspect(draft, id: UUID()); note.voiceNoteUpdatedAt = Date()
        try await device.library.saveAnnotation(note, bookID: book.id, voiceDraft: draft)
        return (note, draft)
    }

    func testSeriesMergeSyncsTheDestinationOrderAndKeepsNotesAndReadingPosition() async throws {
        let phone = try device(), tablet = try device(keepBooks: false)
        let sourceBook = try await importBook(phone)
        let nextFile = phone.root.appendingPathComponent("Harbour Volume 3.txt")
        try Data("The third volume begins beside the harbour.".utf8).write(to: nextFile)
        await phone.library.importBooks([nextFile])
        let destinationBook = try XCTUnwrap(phone.library.books.first { $0.id != sourceBook.id })
        let source = UUID(), destination = UUID()
        phone.library.setSeries(source, name: "Harbour", members: [sourceBook.id])
        phone.library.setSeries(destination, name: "Harbour", members: [destinationBook.id])
        var note = annotation("Series margin note", at: 0.4)
        note.note = "Keep this note through the merge."
        try phone.library.saveAnnotation(note, bookID: sourceBook.id)
        phone.library.setPosition(sourceBook.id, locator: note.locator, fraction: 0.4)
        await phone.sync.syncNow()
        await tablet.sync.syncNow()
        XCTAssertEqual(tablet.library.seriesGroups.count, 2)

        let preview = try XCTUnwrap(phone.library.mergePreview(source: source, into: destination))
        XCTAssertEqual(phone.library.mergeSeries(preview), .merged)
        await phone.sync.syncNow()
        await tablet.sync.syncNow()
        XCTAssertEqual(phone.sync.status, .upToDate)
        XCTAssertEqual(tablet.sync.status, .upToDate)
        XCTAssertEqual(tablet.library.seriesGroups.map(\.id), [destination])
        let volumes = tablet.library.volumes(inSeries: destination)
        XCTAssertEqual(volumes.map(\.fingerprint), [destinationBook.fingerprint, sourceBook.fingerprint])
        XCTAssertTrue(volumes.allSatisfy { $0.series?.name == "Harbour" })
        let restored = try XCTUnwrap(volumes.last)
        XCTAssertEqual(restored.annotations, [note])
        XCTAssertEqual(restored.locator, note.locator)
        XCTAssertEqual(restored.progress, 0.4, accuracy: 0.0001)
        XCTAssertFalse(tablet.library.isDownloaded(restored))
    }

    func testVoiceNotesRestoreOnANewDeviceWithoutDownloadingTheBook() async throws {
        let phone = try device(), tablet = try device(keepBooks: false)
        let book = try await importBook(phone), (note, _) = try await voiceNote(phone, book: book)
        await phone.sync.syncNow(); XCTAssertEqual(phone.sync.status, .upToDate)
        await tablet.sync.syncNow(); XCTAssertEqual(tablet.sync.status, .upToDate)
        let restored = try XCTUnwrap(tablet.library.books.first)
        XCTAssertEqual(restored.annotations, [note]); XCTAssertFalse(tablet.library.isDownloaded(restored))
        let clip = try XCTUnwrap(restored.annotations.first?.voiceNote)
        try VoiceNoteFiles.verify(try XCTUnwrap(tablet.library.voiceNoteURL(clip)), note: clip)
        XCTAssertEqual(clip.id, note.voiceNote?.id)
        XCTAssertNotEqual(restored.id, book.id, "Media IDs survive local book-ID changes")
    }

    func testConcurrentTextAndAudioEditsBothArriveAndAudioRemovalDoesNotResurrect() async throws {
        let phone = try device(), tablet = try device()
        let book = try await importBook(phone)
        var base = annotation("Concurrent note", at: 0.3); base.note = "Original"
        base.updatedAt = Date().addingTimeInterval(-30)
        try phone.library.saveAnnotation(base, bookID: book.id)
        await phone.sync.syncNow(); await tablet.sync.syncNow()
        let tabletBook = try XCTUnwrap(tablet.library.books.first)
        var text = base; text.note = "Text edited on tablet"
        text.contentUpdatedAt = base.updatedAt.addingTimeInterval(1); text.updatedAt = text.contentUpdatedAt!
        try tablet.library.saveAnnotation(text, bookID: tabletBook.id)
        let draft = phone.root.appendingPathComponent("concurrent.m4a"); try VoiceNoteFixture.write(to: draft)
        var audio = base; audio.voiceNote = try VoiceNoteFiles.inspect(draft, id: UUID())
        audio.voiceNoteUpdatedAt = base.updatedAt.addingTimeInterval(2); audio.updatedAt = audio.voiceNoteUpdatedAt!
        audio.contentUpdatedAt = base.updatedAt
        try await phone.library.saveAnnotation(audio, bookID: book.id, voiceDraft: draft)
        await phone.sync.syncNow(); await tablet.sync.syncNow(); await phone.sync.syncNow()
        for current in [phone.library.books.first, tablet.library.books.first] {
            XCTAssertEqual(current?.annotations.first?.note, text.note)
            XCTAssertEqual(current?.annotations.first?.voiceNote, audio.voiceNote)
        }
        var removed = try XCTUnwrap(tablet.library.books.first?.annotations.first)
        removed.voiceNote = nil; removed.voiceNoteUpdatedAt = Date(); removed.updatedAt = Date()
        try tablet.library.saveAnnotation(removed, bookID: tabletBook.id)
        await tablet.sync.syncNow()
        let clip = try XCTUnwrap(audio.voiceNote)
        let cloud = folder.appendingPathComponent("VoiceNotes/" + clip.fileName)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cloud.path))
        // A previously failed cleanup/stale upload is retried from the durable
        // media tombstone even after the record has already dropped its clip.
        try FileManager.default.copyItem(at: draft, to: cloud)
        let inFlight = folder.appendingPathComponent("VoiceNotes/" + UUID().uuidString.lowercased() + ".m4a")
        try FileManager.default.copyItem(at: draft, to: inFlight)
        await tablet.sync.syncNow()
        XCTAssertFalse(FileManager.default.fileExists(atPath: cloud.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: inFlight.path), "Never collect a different device's in-flight upload")
        await phone.sync.syncNow(); await tablet.sync.syncNow()
        XCTAssertNil(phone.library.books.first?.annotations.first?.voiceNote)
        XCTAssertEqual(phone.library.books.first?.annotations.first?.note, text.note)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(phone.library.voiceNoteURL(clip)).path))
        // A download begun before removal may finish after the local annotation
        // already lost its clip. The durable tombstone must clean it on retry.
        let staleLocal = try XCTUnwrap(phone.library.voiceNoteURL(clip))
        try FileManager.default.copyItem(at: draft, to: staleLocal)
        let unknownLocal = staleLocal.deletingLastPathComponent().appendingPathComponent(UUID().uuidString.lowercased() + ".m4a")
        try FileManager.default.copyItem(at: draft, to: unknownLocal)
        await phone.sync.syncNow()
        XCTAssertFalse(FileManager.default.fileExists(atPath: staleLocal.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unknownLocal.path), "Never collect a different editor's in-flight local recording")
    }

    func testBadCloudAudioCannotReplaceLocalNotesAndCanBeRetriedAfterRepair() async throws {
        let phone = try device(), tablet = try device(keepBooks: false)
        let book = try await importBook(phone), (note, source) = try await voiceNote(phone, book: book)
        await phone.sync.syncNow()
        let clip = try XCTUnwrap(note.voiceNote), cloud = folder.appendingPathComponent("VoiceNotes/" + clip.fileName)
        try Data("Invalid recording".utf8).write(to: cloud, options: .atomic)
        await tablet.sync.syncNow()
        if case .failed = tablet.sync.status { } else { XCTFail("Corrupt media must fail the sync") }
        XCTAssertTrue(tablet.library.books.isEmpty, "Do not adopt a record pointing at unverified audio")
        try VoiceNoteFiles.verify(try XCTUnwrap(phone.library.voiceNoteURL(clip)), note: clip)
        try FileManager.default.removeItem(at: cloud); try FileManager.default.copyItem(at: source, to: cloud)
        await tablet.sync.syncNow(); XCTAssertEqual(tablet.sync.status, .upToDate)
        XCTAssertEqual(tablet.library.books.first?.annotations, [note])
    }

    func testDeletingABookRemovesItsAudioAndReimportDoesNotRestoreMissingMedia() async throws {
        let phone = try device(), tablet = try device()
        let book = try await importBook(phone), (note, _) = try await voiceNote(phone, book: book)
        await phone.sync.syncNow(); await tablet.sync.syncNow()
        let clip = try XCTUnwrap(note.voiceNote), cloud = folder.appendingPathComponent("VoiceNotes/" + clip.fileName)
        phone.library.toggleBookmark(book.id, locator: "epubcfi(/6/4!/4/8)", fraction: 0.45, label: "Mark")
        await phone.sync.syncNow(); await tablet.sync.syncNow()
        phone.library.remove(book.id)
        await phone.sync.syncNow(); await tablet.sync.syncNow()
        XCTAssertEqual(phone.sync.status, .upToDate); XCTAssertEqual(tablet.sync.status, .upToDate)
        XCTAssertTrue(tablet.library.books.isEmpty); XCTAssertFalse(FileManager.default.fileExists(atPath: cloud.path))
        _ = try await importBook(phone)
        await phone.sync.syncNow(); await tablet.sync.syncNow()
        XCTAssertEqual(phone.sync.status, .upToDate); XCTAssertEqual(tablet.sync.status, .upToDate)
        for device in [phone, tablet] {
            let again = try self.book(device, book.fingerprint)
            XCTAssertEqual(again.annotations.map(\.note), ["Keep the written note too"], "The words come back, once")
            XCTAssertEqual(again.annotations.map(\.voiceNote), [nil], "The recording does not")
            XCTAssertEqual(again.bookmarks.map(\.label), ["Mark"])
        }
    }

    func testVoiceDownloadsAreBoundedAndNeverReplaceAnExistingFileOnFailure() throws {
        let target = try device(), path = folder.appendingPathComponent("too-large.m4a")
        try Data(repeating: 7, count: 100_000).write(to: path)
        let destination = target.root.appendingPathComponent("kept.m4a"), kept = Data("Keep this".utf8)
        try kept.write(to: destination)
        XCTAssertThrowsError(try SyncFolder(root: folder).download(path, to: destination, maximumBytes: 100))
        XCTAssertEqual(try Data(contentsOf: destination), kept)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: target.root.path).filter { $0.hasSuffix(".download") }
        XCTAssertTrue(leftovers.isEmpty)
    }

    func testAutomaticSyncSettlesAndStillSendsLocalChanges() async throws {
        let phone = try device(automaticSync: true)
        defer { phone.sync.disconnect() }
        // Seed before observing the behavior under test. A cold metadata load
        // can yield long enough for import callbacks to sync the fixture first.
        let onSave = try XCTUnwrap(phone.library.onSave)
        phone.library.onSave = nil
        let book = try await importBook(phone)
        phone.library.onSave = onSave
        var starts = 0
        let observation = phone.sync.$status.sink { if $0 == .syncing { starts += 1 } }
        defer { observation.cancel() }
        await phone.sync.syncNow()
        XCTAssertEqual(phone.sync.status, .upToDate)
        let initialStarts = starts
        XCTAssertGreaterThanOrEqual(initialStarts, 1)
        // Observe beyond the real two-second save debounce. The production
        // callback stays connected, unlike the explicit two-device fixtures.
        try await Task.sleep(for: .milliseconds(2400))
        XCTAssertEqual(starts, initialStarts, "A completed sync must not schedule itself again")

        let nextStarts = starts + 1
        phone.library.setPosition(book.id, locator: "epubcfi(/6/4!/4/8)", fraction: 0.61)
        let deadline = Date().addingTimeInterval(6)
        while (starts < nextStarts || phone.sync.status != .upToDate) && Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(starts, nextStarts, "A real local edit must still sync automatically")
        let remote = folder.appendingPathComponent("Library/\(book.fingerprint).json")
        let record = try JSONDecoder().decode(SyncedBook.self, from: Data(contentsOf: remote))
        XCTAssertEqual(record.locator, "epubcfi(/6/4!/4/8)")
        XCTAssertEqual(record.progress, 0.61, accuracy: 0.0001)
        try await Task.sleep(for: .milliseconds(2400))
        XCTAssertEqual(starts, nextStarts, "The automatic pass must settle too")
    }

    func testANewDeviceListsTheLibraryAndDownloadsABookWhenOpened() async throws {
        let phone = try device(), tablet = try device(keepBooks: false)
        let book = try await importBook(phone)
        phone.library.setPosition(book.id, locator: "epubcfi(/6/4!/4/2)", fraction: 0.42)
        phone.library.toggleFavorite(book.id)
        try phone.library.saveAnnotation(annotation("A quiet line", at: 0.3), bookID: book.id)
        phone.library.toggleBookmark(book.id, locator: "epubcfi(/6/4!/4/8)", fraction: 0.45, label: "Here")
        await phone.sync.syncNow()
        XCTAssertEqual(phone.sync.status, .upToDate)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("Books/\(book.fingerprint).html").path), "The book file is uploaded once")

        await tablet.sync.syncNow()
        let synced = try XCTUnwrap(tablet.library.books.first { $0.fingerprint == book.fingerprint })
        XCTAssertFalse(tablet.library.isDownloaded(synced), "With books kept in iCloud, the file waits until the book is opened")
        XCTAssertEqual(synced.locator, "epubcfi(/6/4!/4/2)")
        XCTAssertEqual(synced.progress, 0.42, accuracy: 0.0001)
        XCTAssertTrue(synced.isFavorite)
        XCTAssertEqual(synced.annotations.map(\.text), ["A quiet line"])
        XCTAssertEqual(synced.bookmarks.map(\.label), ["Here"])
        try await tablet.sync.download(synced)
        XCTAssertTrue(tablet.library.isDownloaded(synced))
        let original = try XCTUnwrap(phone.library.fileURL(book)), copy = try XCTUnwrap(tablet.library.fileURL(synced))
        XCTAssertEqual(try Data(contentsOf: copy), try Data(contentsOf: original))
    }

    func testTheNewestPositionWinsAndHighlightsFromBothDevicesMerge() async throws {
        let phone = try device(), tablet = try device()
        let book = try await importBook(phone)
        await phone.sync.syncNow(); await tablet.sync.syncNow()
        let tabletBook = try XCTUnwrap(tablet.library.books.first)
        XCTAssertTrue(tablet.library.isDownloaded(tabletBook), "Books kept on the device download during sync")

        phone.library.setPosition(book.id, locator: "epubcfi(/6/4!/4/2)", fraction: 0.2)
        try phone.library.saveAnnotation(annotation("From the phone", at: 0.2), bookID: book.id)
        try await Task.sleep(for: .milliseconds(20))
        tablet.library.setPosition(tabletBook.id, locator: "epubcfi(/6/8!/4/2)", fraction: 0.6)
        try tablet.library.saveAnnotation(annotation("From the tablet", at: 0.6), bookID: tabletBook.id)

        await phone.sync.syncNow(); await tablet.sync.syncNow(); await phone.sync.syncNow()
        for library in [phone.library, tablet.library] {
            let current = try XCTUnwrap(library.books.first)
            XCTAssertEqual(current.progress, 0.6, accuracy: 0.0001, "The later reading position wins")
            XCTAssertEqual(Set(current.annotations.map(\.text)), ["From the phone", "From the tablet"])
        }

        var edited = try XCTUnwrap(tablet.library.books.first?.annotations.first { $0.text == "From the phone" })
        edited.note = "Edited on the tablet"; edited.updatedAt = Date()
        try tablet.library.saveAnnotation(edited, bookID: tabletBook.id)
        await tablet.sync.syncNow(); await phone.sync.syncNow()
        XCTAssertEqual(phone.library.books.first?.annotations.first { $0.id == edited.id }?.note, "Edited on the tablet")
    }

    func testDeletionsReachTheOtherDeviceAndRemovedBooksLeaveICloud() async throws {
        let phone = try device(), tablet = try device()
        let book = try await importBook(phone)
        let note = annotation("Soon gone", at: 0.5)
        try phone.library.saveAnnotation(note, bookID: book.id)
        phone.library.toggleBookmark(book.id, locator: "epubcfi(/6/4!/4/8)", fraction: 0.45, label: "Mark")
        await phone.sync.syncNow(); await tablet.sync.syncNow()
        XCTAssertEqual(tablet.library.books.first?.annotations.count, 1)

        try phone.library.removeAnnotation(note.id, bookID: book.id)
        let mark = try XCTUnwrap(phone.library.books.first?.bookmarks.first)
        phone.library.removeBookmark(book.id, bookmarkID: mark.id)
        await phone.sync.syncNow(); await tablet.sync.syncNow(); await phone.sync.syncNow()
        XCTAssertEqual(tablet.library.books.first?.annotations.count, 0, "A highlight deleted on one device is deleted everywhere")
        XCTAssertEqual(tablet.library.books.first?.bookmarks.count, 0)
        XCTAssertEqual(phone.library.books.first?.annotations.count, 0, "The deletion is not undone by the other device's copy")

        phone.library.remove(book.id)
        await phone.sync.syncNow(); await tablet.sync.syncNow()
        XCTAssertTrue(tablet.library.books.isEmpty, "A removed book is removed on every device")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("Books/\(book.fingerprint).html").path))
    }

    func testConversationsAndTheirDeletionsSync() async throws {
        let phone = try device(), tablet = try device()
        let book = try await importBook(phone)
        let question = ReaderChatMessage(isUser: true, text: "What is this chapter about?")
        let answer = ReaderChatMessage(isUser: false, text: "Attention and arrival.")
        try phone.chats(book.fingerprint).save([question, answer], draft: "unsent")
        await phone.sync.syncNow(); await tablet.sync.syncNow()
        let tabletChat = try tablet.chats(book.fingerprint)
        XCTAssertEqual(try tabletChat.page(before: nil, after: nil, limit: 24).messages.map(\.text), [question.text, answer.text])
        XCTAssertEqual(try tabletChat.loadDraft(), "", "Unsent drafts stay on their device")

        try tabletChat.remove(answer.id)
        await tablet.sync.syncNow(); await phone.sync.syncNow()
        XCTAssertEqual(try phone.chats(book.fingerprint).page(before: nil, after: nil, limit: 24).messages.map(\.id), [question.id])
    }

    func testTheNewerSettingWinsAndLayoutStaysLocal() async throws {
        let phone = try device(), tablet = try device()
        phone.defaults.set("night", forKey: "reader.theme")
        phone.defaults.set(true, forKey: "reader.boldText")
        phone.defaults.set(120.0, forKey: "reader.chatButtonX")
        await phone.sync.syncNow(); await tablet.sync.syncNow()
        XCTAssertEqual(tablet.defaults.string(forKey: "reader.theme"), "night")
        XCTAssertTrue(tablet.defaults.bool(forKey: "reader.boldText"))
        XCTAssertNil(tablet.defaults.object(forKey: "reader.chatButtonX"), "The floating button's position stays on each device")

        try await Task.sleep(for: .milliseconds(20))
        tablet.defaults.set(24.0, forKey: "reader.fontSize")
        tablet.defaults.set(false, forKey: "reader.boldText")
        await tablet.sync.syncNow(); await phone.sync.syncNow()
        XCTAssertEqual(phone.defaults.double(forKey: "reader.fontSize"), 24)
        XCTAssertFalse(phone.defaults.bool(forKey: "reader.boldText"))
        XCTAssertEqual(phone.defaults.string(forKey: "reader.theme"), "night", "An unchanged setting is not overwritten")
    }

    /// Quote of the day starts on Both without saving it, so a new device takes over an Off chosen elsewhere.
    func testAQuoteChoiceReachesADeviceWhereNobodyChose() async throws {
        let key = DailyQuoteChoice.defaultsKey
        let phone = try device(), tablet = try device()
        phone.defaults.set(DailyQuoteChoice.off.rawValue, forKey: key)
        await tablet.sync.syncNow(); await phone.sync.syncNow(); await tablet.sync.syncNow()
        XCTAssertEqual(tablet.defaults.string(forKey: key), "off")
        XCTAssertEqual(phone.defaults.string(forKey: key), "off")
        try await Task.sleep(for: .milliseconds(20))
        tablet.defaults.set(DailyQuoteChoice.both.rawValue, forKey: key)
        await tablet.sync.syncNow(); await phone.sync.syncNow()
        XCTAssertEqual(phone.defaults.string(forKey: key), "both", "A choice made by hand, the starting one too, is the newer one")
    }

    /// Opening a book prepares Listen, which reads the speed. A device where nobody chose one must
    /// not offer 1× as its own, newer choice.
    func testADeviceWhereNobodyChoseAListenSpeedLeavesTheOthersAlone() async throws {
        let phone = try device(), tablet = try device()
        listen(phone).speed = 2.5
        await phone.sync.syncNow()
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(listen(tablet).speed, 1)
        XCTAssertNil(tablet.defaults.object(forKey: ListenSpeed.key), "Nobody chose this speed, so it is not saved")
        await syncBoth(tablet, phone)
        XCTAssertEqual(listen(phone).speed, 2.5)
        XCTAssertEqual(listen(tablet).speed, 2.5, "The new device takes the chosen speed")
    }
    func testWithNoListenSpeedChosenAnywhereNothingIsSavedOrSynced() async throws {
        let phone = try device(), tablet = try device()
        for _ in 0..<3 {
            XCTAssertEqual(listen(phone).speed, 1); XCTAssertEqual(listen(tablet).speed, 1)
            await syncBoth(phone, tablet)
        }
        for device in [phone, tablet] {
            for key in ListenSpeed.oldKeys + [ListenSpeed.key] { XCTAssertNil(device.defaults.object(forKey: key)) }
        }
    }
    /// Both devices work the true speed out from the old number, however often they open and sync.
    func testAnOldListenSpeedIsConvertedOnBothDevicesAndNeverTwice() async throws {
        for key in ListenSpeed.oldKeys {
            let phone = try device(), tablet = try device()
            phone.defaults.set(1.5, forKey: key)
            for _ in 0..<4 {
                await syncBoth(phone, tablet); await syncBoth(tablet, phone)
                for device in [phone, tablet] {
                    XCTAssertEqual(listen(device).speed, 2.5)
                    XCTAssertEqual(device.defaults.double(forKey: key), 1.5)
                    XCTAssertNil(device.defaults.object(forKey: ListenSpeed.key))
                }
            }
            try FileManager.default.removeItem(at: folder); try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }
    /// The phone is on the new Leaf and picks a speed; the other device updates afterwards and opens its book.
    func testANewListenSpeedSurvivesTheOtherDevicesUpdate() async throws {
        let phone = try device(), tablet = try device()
        tablet.defaults.set(2.0, forKey: "audio.speed.system")
        await syncBoth(tablet, phone)
        XCTAssertEqual(listen(phone).speed, 4)
        listen(phone).speed = 1.25
        await syncBoth(phone, tablet)
        for _ in 0..<3 {
            // The updated device opens Listen, and syncs first: its old number must not look newer.
            XCTAssertEqual(listen(tablet).speed, 1.25)
            await syncBoth(tablet, phone)
            XCTAssertEqual(listen(phone).speed, 1.25)
        }
        XCTAssertEqual(tablet.defaults.double(forKey: "audio.speed.system"), 2, "An older Leaf keeps its own number")
        listen(tablet).speed = 3
        await syncBoth(tablet, phone)
        XCTAssertEqual(listen(phone).speed, 3)
    }
    /// The tablet stays on an older Leaf, which knows only the old setting and writes it.
    func testAnOlderLeafChangingItsListenSpeedCountsOnlyUntilOneIsChosenHere() async throws {
        let phone = try device(), older = try device()
        older.defaults.set(1.25, forKey: "audio.speed.system")
        await syncBoth(older, phone)
        XCTAssertEqual(listen(phone).speed, 1.75)
        try await Task.sleep(for: .milliseconds(20))
        older.defaults.set(1.75, forKey: "audio.speed.system")
        await syncBoth(older, phone)
        XCTAssertEqual(listen(phone).speed, 3, "Nobody has chosen a speed here, so this device goes along")

        listen(phone).speed = 1.5
        await syncBoth(phone, older)
        XCTAssertEqual(older.defaults.double(forKey: "audio.speed.system"), 1.75, "A choice here does not change the older Leaf")
        try await Task.sleep(for: .milliseconds(20))
        older.defaults.set(0.5, forKey: "audio.speed.system")
        for _ in 0..<3 {
            await syncBoth(older, phone)
            XCTAssertEqual(listen(phone).speed, 1.5, "Nor does a later change there change this one")
        }
    }
    private func listen(_ device: Device) -> ReadAloudSession {
        ReadAloudSession(defaults: device.defaults, speaker: RecordingSpeaker(), nowPlaying: RecordingNowPlaying())
    }

    func testAISettingsChangedOnOneDeviceApplyOnTheOtherWithoutARelaunch() async throws {
        let phone = try device(), tablet = try device()
        let onPhone = AISettingsStore(defaults: phone.defaults, credentials: NoCredentials())
        let onTablet = AISettingsStore(defaults: tablet.defaults, credentials: NoCredentials())
        var changed = onPhone.configuration; changed.provider = .anthropic
        changed.profile.model = "claude-opus-5-5"; changed.sharePage = false
        changed.profile.reasoningEffort = "low"; changed.profile.prefersFastResponses = true
        try onPhone.save(changed, replacementKey: nil)
        XCTAssertNotEqual(onTablet.configuration, changed)
        await phone.sync.syncNow(); await tablet.sync.syncNow()
        XCTAssertEqual(onTablet.configuration, changed, "The open app uses the synced model and sharing choice at once")

        try await Task.sleep(for: .milliseconds(20))
        var newer = changed
        newer.profile.maxOutputTokens = 4096; newer.sharePage = true
        newer.profile.reasoningEffort = "high"; newer.profile.prefersFastResponses = nil
        try onTablet.save(newer, replacementKey: nil)
        await tablet.sync.syncNow(); await phone.sync.syncNow()
        XCTAssertEqual(onPhone.configuration, newer, "The newer change wins on the device that made the older one")

        tablet.defaults.set(Data("not settings".utf8), forKey: "ai.configuration")
        XCTAssertEqual(onTablet.configuration, newer, "A value this version cannot read leaves the settings in use alone")
    }

    func testSyncedEffortSettingsDecodeWithMissingOrNewerEffortValues() async throws {
        let first = try device(), second = try device()
        let source = AISettingsStore(defaults: first.defaults, credentials: NoCredentials())
        let receiving = AISettingsStore(defaults: second.defaults, credentials: NoCredentials())
        var configuration = source.configuration; configuration.provider = .anthropic
        configuration.profile.model = "claude-opus-5-5"
        configuration.profile.prefersFastResponses = true

        // An older payload did not contain a reasoningEffort field.
        try source.save(configuration, replacementKey: nil)
        await first.sync.syncNow(); await second.sync.syncNow()
        XCTAssertEqual(receiving.configuration, configuration)
        XCTAssertNil(ChatModelControls(provider: configuration.provider, profile: receiving.configuration.profile).effort)

        for chosen in ["xhigh", "future-effort"] {
            try await Task.sleep(for: .milliseconds(20))
            configuration.profile.reasoningEffort = chosen
            try source.save(configuration, replacementKey: nil)
            await first.sync.syncNow(); await second.sync.syncNow()
            XCTAssertEqual(receiving.configuration, configuration)
            let received = ChatModelControls(provider: configuration.provider, profile: receiving.configuration.profile)
            XCTAssertEqual(received.effort?.rawValue, chosen == "xhigh" ? chosen : nil)
            XCTAssertEqual(received.fast?.value, "fast")
        }
    }

    /// Settings as an older Leaf saves them with the provider Leaf no longer offers.
    private let retiredAISettings = Data(#"{"provider":"chatCompletions","profiles":{"chatCompletions":{"endpoint":"https://old.example/v1/chat/completions","model":"m","maxOutputTokens":2048,"legacyTokenLimit":true}},"sharePage":false}"#.utf8)
    private func openAISettings(_ device: Device) -> AISettingsStore { AISettingsStore(defaults: device.defaults, credentials: NoCredentials()) }
    private func syncedSettings() throws -> Data { try Data(contentsOf: folder.appendingPathComponent("Settings.json")) }

    func testDevicesThatMoveToChatGPTAgreeAndStayQuiet() async throws {
        let phone = try device(), tablet = try device()
        phone.defaults.set(retiredAISettings, forKey: "ai.configuration")
        await syncBoth(phone, tablet)
        XCTAssertEqual(tablet.defaults.data(forKey: "ai.configuration"), retiredAISettings)
        // Both start on this version before they sync again.
        var stores = [openAISettings(phone), openAISettings(tablet)]
        await syncBoth(phone, tablet)
        let moved = try XCTUnwrap(phone.defaults.data(forKey: "ai.configuration")), file = try syncedSettings()
        XCTAssertNotEqual(moved, retiredAISettings)
        for _ in 0..<3 {
            stores = [openAISettings(phone), openAISettings(tablet)]
            await syncBoth(tablet, phone)
            XCTAssertEqual(phone.defaults.data(forKey: "ai.configuration"), moved); XCTAssertEqual(tablet.defaults.data(forKey: "ai.configuration"), moved)
            XCTAssertEqual(try syncedSettings(), file, "Nobody touched the settings, so nothing changes")
        }
        XCTAssertTrue(stores.allSatisfy { $0.configuration.provider == .chatGPT && !$0.configuration.sharePage })
    }

    func testMovingToChatGPTNeverReplacesANewerChoiceFromAnotherDevice() async throws {
        let phone = try device(), tablet = try device()
        phone.defaults.set(retiredAISettings, forKey: "ai.configuration")
        await syncBoth(phone, tablet)
        try await Task.sleep(for: .milliseconds(20))
        // The tablet is set up with Anthropic while the phone is away.
        let onTablet = openAISettings(tablet)
        var anthropic = onTablet.configuration; anthropic.provider = .anthropic; anthropic.profile.model = "claude-opus-5-5"
        try onTablet.save(anthropic, replacementKey: nil)
        await tablet.sync.syncNow()
        try await Task.sleep(for: .milliseconds(20))
        // The phone starts later, makes its move and only then syncs.
        let onPhone = openAISettings(phone)
        XCTAssertEqual(onPhone.configuration.provider, .chatGPT)
        await syncBoth(phone, tablet)
        XCTAssertEqual(onPhone.configuration, anthropic); XCTAssertEqual(onTablet.configuration, anthropic)
    }

    func testAnOlderLeafSendingTheRetiredProviderIsNotAnsweredUntilTheNextStart() async throws {
        let phone = try device(), older = try device()
        let onPhone = openAISettings(phone)
        var anthropic = onPhone.configuration; anthropic.provider = .anthropic
        try onPhone.save(anthropic, replacementKey: nil)
        await syncBoth(phone, older)
        try await Task.sleep(for: .milliseconds(20))
        older.defaults.set(retiredAISettings, forKey: "ai.configuration")
        await syncBoth(older, phone)
        XCTAssertEqual(onPhone.configuration.provider, .chatGPT, "Read as ChatGPT at once")
        let file = try syncedSettings()
        for _ in 0..<2 {
            await syncBoth(phone, older)
            XCTAssertEqual(phone.defaults.data(forKey: "ai.configuration"), retiredAISettings)
            XCTAssertEqual(try syncedSettings(), file)
        }
        let next = openAISettings(phone)
        await syncBoth(phone, older)
        XCTAssertEqual(older.defaults.data(forKey: "ai.configuration"), phone.defaults.data(forKey: "ai.configuration"), "The next start sends the move once")
        XCTAssertEqual(next.configuration.provider, .chatGPT)
        let settled = try syncedSettings()
        await syncBoth(older, phone)
        XCTAssertEqual(try syncedSettings(), settled)
    }

    func testQuickPromptsEditedOnOneDeviceAppearOnTheOtherAndAResetFollows() async throws {
        let phone = try device(), tablet = try device()
        let onPhone = AISettingsStore(defaults: phone.defaults, credentials: NoCredentials())
        let onTablet = AISettingsStore(defaults: tablet.defaults, credentials: NoCredentials())
        let words = ChatQuickPrompt(title: "Words", prompt: "List the hard words.")
        onPhone.saveQuickPrompts(ChatQuickPrompt.defaults + [words])
        await phone.sync.syncNow(); await tablet.sync.syncNow()
        XCTAssertEqual(onTablet.quickPrompts.map(\.label), ["Explain", "Summarize", "Words"], "The open app shows them without a relaunch")
        XCTAssertEqual(onTablet.quickPrompts, onPhone.quickPrompts)
        XCTAssertEqual(AISettingsStore(defaults: tablet.defaults, credentials: NoCredentials()).quickPrompts, onPhone.quickPrompts)

        try await Task.sleep(for: .milliseconds(20))
        onTablet.saveQuickPrompts([words])
        await tablet.sync.syncNow(); await phone.sync.syncNow()
        XCTAssertEqual(onPhone.quickPrompts, [words], "The newer edit wins, deletions included")

        try await Task.sleep(for: .milliseconds(20))
        onPhone.saveQuickPrompts(ChatQuickPrompt.defaults)
        await phone.sync.syncNow(); await tablet.sync.syncNow()
        XCTAssertEqual(onTablet.quickPrompts, ChatQuickPrompt.defaults, "A reset reaches the other device")
        await tablet.sync.syncNow(); await phone.sync.syncNow()
        XCTAssertEqual(onPhone.quickPrompts, ChatQuickPrompt.defaults, "The other device's older list does not come back")
    }

    func testAVerdictAndItsPassageReachTheOtherDeviceAndTheNewerEditWinsIncludingAClearing() async throws {
        let phone = try device(), tablet = try device()
        let book = try await importBook(phone)
        let passage = annotation("The line I keep", at: 0.8)
        try phone.library.saveAnnotation(passage, bookID: book.id)
        phone.library.setVerdict(book.id, text: "Slow, then unforgettable.", passageID: passage.id)
        await phone.sync.syncNow(); await tablet.sync.syncNow()
        let tabletBook = try XCTUnwrap(tablet.library.books.first)
        XCTAssertEqual(tabletBook.verdict?.text, "Slow, then unforgettable.")
        XCTAssertEqual(tabletBook.verdict?.passageID, passage.id)

        try await Task.sleep(for: .milliseconds(20))
        phone.library.setVerdict(book.id, text: "Older edit from the phone", passageID: passage.id)
        try await Task.sleep(for: .milliseconds(20))
        tablet.library.setVerdict(tabletBook.id, text: "", passageID: nil)
        await tablet.sync.syncNow(); await phone.sync.syncNow(); await tablet.sync.syncNow()
        for library in [phone.library, tablet.library] {
            let verdict = try XCTUnwrap(library.books.first?.verdict, "A cleared verdict is kept as a clearing, so it syncs")
            XCTAssertTrue(verdict.isEmpty, "The tablet's later clearing wins over the phone's earlier edit")
        }
    }
}

@MainActor
final class ICloudSyncStatusLayoutTests: XCTestCase {
    func testRecentSyncAndSpinnerKeepTheHeaderHeight() throws {
        for width in [280.0, 330, 600] {
            var heights: [CGFloat] = []
            for syncing in [false, true] {
                let content = ICloudSyncStatusHeader(title: syncing ? "Syncing…" : "Up to date",
                    subtitle: "Synced \(syncing ? "2 seconds ago" : "now") · 2 books · 0 highlights", syncing: syncing)
                    .environment(\.dynamicTypeSize, .large)
                let host = UIHostingController(rootView: content)
                let size = host.sizeThatFits(in: CGSize(width: width, height: 1000))
                heights.append(size.height)
                XCTAssertGreaterThan(size.height, 0)
                if width >= 330 {
                    let image = ImageRenderer(content: content.frame(width: width).padding(16).background(ReadingTheme.paper.surface))
                    let attachment = XCTAttachment(image: try XCTUnwrap(image.uiImage))
                    attachment.name = "iCloud header \(syncing ? "syncing" : "settled") \(Int(width)) wide"
                    attachment.lifetime = .keepAlways; add(attachment)
                }
            }
            XCTAssertEqual(heights[0], heights[1], accuracy: 0.5, "The status transition must not move the settings below at \(width)pt")
        }
        let error = UIHostingController(rootView: ICloudSyncStatusHeader(title: "Couldn’t sync",
            subtitle: String(repeating: "The selected folder is unavailable. ", count: 8), syncing: false))
        let normal = UIHostingController(rootView: ICloudSyncStatusHeader(title: "Up to date", subtitle: "Synced now", syncing: false))
        XCTAssertGreaterThan(error.sizeThatFits(in: CGSize(width: 330, height: 1000)).height,
                             normal.sizeThatFits(in: CGSize(width: 330, height: 1000)).height,
                             "Reserving recent-status space must not truncate longer errors")
    }
}

// MARK: Today's portion

extension ICloudSyncTests {

    private func portionPreview(_ amount: PortionAmount, stop: Double = 0.25) -> PortionPreview {
        PortionPreview(amount: amount, startKind: .screen, from: PortionPlace(locator: "epubcfi(/6/2!/4/2/1:0)", progress: 0.2),
                       stop: PortionPlace(locator: "epubcfi(/6/2!/4/8/1:\(Int(stop * 1000)))", progress: stop), toEnd: false,
                       aboutMinutes: nil, endsAt: "a paragraph")
    }

    private func portionFile(_ fingerprint: String) -> URL { folder.appendingPathComponent("Portions/\(fingerprint).json") }

    func testAPortionReachesTheOtherDeviceAndAnEditWinsOverAnOfflineRefresh() async throws {
        let phone = try device(), tablet = try device()
        let book = try await importBook(phone)
        let day = PortionDay(year: 2026, month: 12, day: 15), finishBy = PortionDay(year: 2026, month: 12, day: 18)
        try phone.portions.mark(book.fingerprint, preview: portionPreview(.finishBy(finishBy)), basis: .plan, day: day)
        await phone.sync.syncNow(); await tablet.sync.syncNow()
        XCTAssertTrue(FileManager.default.fileExists(atPath: portionFile(book.fingerprint).path), "Portions/<fingerprint>.json in the sync folder")
        XCTAssertEqual(tablet.portions.record(book.fingerprint), phone.portions.record(book.fingerprint))

        // The phone changes the date; the tablet, offline, works out the next day's stop for the old date.
        try phone.portions.changeFinishDate(book.fingerprint, to: PortionDay(year: 2026, month: 12, day: 20))
        try await Task.sleep(for: .milliseconds(20))
        try tablet.portions.mark(book.fingerprint, preview: portionPreview(.finishBy(finishBy), stop: 0.4), basis: .plan, day: day.adding(days: 1))
        let place = try XCTUnwrap(tablet.library.books.first).locator
        await phone.sync.syncNow(); await tablet.sync.syncNow(); await phone.sync.syncNow()
        for device in [phone, tablet] {
            let record = try XCTUnwrap(device.portions.record(book.fingerprint))
            XCTAssertEqual(record.plan?.amount, .finishBy(PortionDay(year: 2026, month: 12, day: 20)), "The change made by hand wins")
            XCTAssertNil(record.today, "The refresh was for a plan revision that no longer exists")
        }
        XCTAssertEqual(phone.portions.record(book.fingerprint), tablet.portions.record(book.fingerprint))
        XCTAssertEqual(tablet.library.books.first?.locator, place, "A merge never moves the reading place")
    }

    func testAnEndedPlanStaysEndedWhenAnOldCopySyncs() async throws {
        let phone = try device(), tablet = try device()
        let book = try await importBook(phone)
        try phone.portions.mark(book.fingerprint, preview: portionPreview(.minutes(10)), basis: .plan, day: PortionDay(year: 2026, month: 12, day: 15))
        await phone.sync.syncNow(); await tablet.sync.syncNow()
        XCTAssertNotNil(tablet.portions.plan(book.fingerprint))
        let tabletPortion = try XCTUnwrap(tablet.portions.today(book.fingerprint))

        try phone.portions.endPlan(book.fingerprint)
        // The tablet still has its copy and passes the stop while offline.
        try tablet.portions.markPassed(book.fingerprint, portion: tabletPortion.id)
        await phone.sync.syncNow(); await tablet.sync.syncNow(); await phone.sync.syncNow()
        for device in [phone, tablet] {
            XCTAssertNil(device.portions.plan(book.fingerprint))
            XCTAssertNil(device.portions.today(book.fingerprint), "A late copy cannot bring an ended plan back")
        }
    }

    func testRemovingABookRemovesItsPortionEverywhere() async throws {
        let phone = try device(), tablet = try device()
        let book = try await importBook(phone)
        try phone.portions.mark(book.fingerprint, preview: portionPreview(.minutes(10)), basis: .plan, day: PortionDay(year: 2026, month: 12, day: 15))
        await phone.sync.syncNow(); await tablet.sync.syncNow()
        XCTAssertNotNil(tablet.portions.record(book.fingerprint))

        phone.library.remove(book.id)
        XCTAssertNil(phone.portions.record(book.fingerprint), "Removed with the book on this device")
        await phone.sync.syncNow()
        XCTAssertFalse(FileManager.default.fileExists(atPath: portionFile(book.fingerprint).path), "and in iCloud Drive")
        await tablet.sync.syncNow()
        XCTAssertNil(tablet.portions.record(book.fingerprint), "and on the other device")
        XCTAssertFalse(FileManager.default.fileExists(atPath: ReadingPortionStore.directory(in: tablet.root)
            .appendingPathComponent(book.fingerprint + ".json").path))
    }

    func testARecordFromALaterVersionIsNeverOverwrittenAndNeverBlocksTheSync() async throws {
        let phone = try device()
        let book = try await importBook(phone)
        try phone.portions.mark(book.fingerprint, preview: portionPreview(.minutes(10)), basis: .plan, day: PortionDay(year: 2026, month: 12, day: 15))
        await phone.sync.syncNow()
        let later = Data(#"{"schema":2,"fingerprint":"\#(book.fingerprint)","somethingNew":true}"#.utf8)
        try later.write(to: portionFile(book.fingerprint))
        phone.library.setPosition(book.id, locator: "epubcfi(/6/4!/4/2)", fraction: 0.3)
        await phone.sync.syncNow()
        XCTAssertEqual(phone.sync.status, .upToDate)
        XCTAssertEqual(try Data(contentsOf: portionFile(book.fingerprint)), later)
        XCTAssertNotNil(phone.portions.plan(book.fingerprint), "This device keeps its own record")
        XCTAssertTrue(try String(contentsOf: folder.appendingPathComponent("Library/\(book.fingerprint).json"), encoding: .utf8).contains("0.3"),
                      "The book itself still synced")

        // A damaged copy is replaced by this device's record.
        try Data("not json".utf8).write(to: portionFile(book.fingerprint))
        await phone.sync.syncNow()
        let repaired = try JSONDecoder().decode(PortionRecord.self, from: Data(contentsOf: portionFile(book.fingerprint)))
        XCTAssertEqual(repaired, phone.portions.record(book.fingerprint))
    }

    func testAPortionChangeSchedulesASync() async throws {
        let phone = try device(automaticSync: true)
        let book = try await importBook(phone)
        await phone.sync.syncNow()
        try phone.portions.mark(book.fingerprint, preview: portionPreview(.minutes(10)), basis: .plan, day: PortionDay(year: 2026, month: 12, day: 15))
        let deadline = Date().addingTimeInterval(8)
        while !FileManager.default.fileExists(atPath: portionFile(book.fingerprint).path), Date() < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: portionFile(book.fingerprint).path), "Two seconds after the change, it is in iCloud Drive")
    }

    func testReadingEstimatesSyncButTheQuestionCountsStayOnTheDevice() async throws {
        let phone = try device(), tablet = try device()
        let feedback = PortionFeedback(defaults: phone.defaults)
        let book = try await importBook(phone)
        var preview = portionPreview(.minutes(10))
        preview.script = .latin
        let marked = try phone.portions.mark(book.fingerprint, preview: preview, basis: .plan)
        try phone.portions.markPassed(book.fingerprint, portion: marked.id)
        feedback.recordPass(try XCTUnwrap(phone.portions.today(book.fingerprint)), byReading: true)
        feedback.answer(.moreText, to: try XCTUnwrap(feedback.takeQuestionForNextPortion()))
        preview.script = .cjk
        let next = try phone.portions.mark(book.fingerprint, preview: preview, basis: .another)
        try phone.portions.markPassed(book.fingerprint, portion: next.id)
        feedback.recordPass(try XCTUnwrap(phone.portions.today(book.fingerprint)), byReading: true)
        phone.defaults.set(false, forKey: PortionSettings.showPaceKey)
        await phone.sync.syncNow(); await tablet.sync.syncNow()
        XCTAssertEqual(PortionSettings.latinPace(tablet.defaults), 230, accuracy: 0.0001)
        XCTAssertFalse(PortionSettings.showsPace(tablet.defaults))
        XCTAssertEqual(phone.defaults.integer(forKey: PortionSettings.askedLatinKey), 1)
        XCTAssertNotNil(phone.defaults.data(forKey: PortionSettings.pendingQuestionKey))
        XCTAssertEqual(tablet.portions.today(book.fingerprint)?.script, .cjk)
        XCTAssertNil(tablet.defaults.object(forKey: PortionSettings.askedLatinKey))
        XCTAssertNil(tablet.defaults.object(forKey: PortionSettings.pendingQuestionKey))
    }
}

// MARK: Set reading goal across devices

/// The counted-books list between two devices sharing one folder: the eleven "Across devices"
/// checks of the write-up, P2, and how the list keeps out of the way of the rest of the sync.
extension ICloudSyncTests {
    private var year: Int { Calendar(identifier: .gregorian).component(.year, from: Date()) }

    private func importText(_ device: Device, _ title: String) async throws -> Book {
        let url = device.root.appendingPathComponent("\(title).txt")
        try Data("\(title)\n\nA book for the reading goal sync test: \(title).".utf8).write(to: url)
        await device.library.importBooks([url])
        return try XCTUnwrap(device.library.books.first { $0.fingerprint == (try LibraryDisk.fingerprint(url)) })
    }
    private func book(_ device: Device, _ fingerprint: String) throws -> Book {
        try XCTUnwrap(device.library.books.first { $0.fingerprint == fingerprint })
    }
    private func counted(_ device: Device, year: Int? = nil) -> [String] {
        device.goals?.summary(year: year ?? self.year, library: device.library.books)?.counted.map(\.book) ?? []
    }
    private func syncBoth(_ first: Device, _ second: Device) async {
        await first.sync.syncNow(); await second.sync.syncNow(); await first.sync.syncNow()
    }

    func testUnavailableVoiceFallsBackWithoutChangingTheOtherDevicesChoice() async throws {
        let first = try device(), second = try device()
        let chosen = AppleReadingVoice(id: "com.apple.voice.premium.en-US.Preferred", name: "Preferred", language: "en-US", quality: .premium)
        let fallback = AppleReadingVoice(id: "com.apple.voice.enhanced.en-US.Local", name: "Local", language: "en-US", quality: .enhanced)
        let firstSession = ReadAloudSession(defaults: first.defaults, speaker: RecordingSpeaker(), nowPlaying: RecordingNowPlaying())
        firstSession.voice = chosen.id
        await syncBoth(first, second)

        let secondSession = ReadAloudSession(defaults: second.defaults, speaker: RecordingSpeaker(), nowPlaying: RecordingNowPlaying())
        XCTAssertEqual(secondSession.voice, chosen.id)
        XCTAssertEqual(AppleVoiceCatalog.preferredIdentifier(selected: secondSession.voice, language: "en-US", voices: [fallback]), fallback.id)
        XCTAssertEqual(AppleVoiceCatalog.preferredIdentifier(selected: secondSession.voice, language: "en-US", voices: []), nil)
        await syncBoth(second, first)
        let firstReopened = ReadAloudSession(defaults: first.defaults, speaker: RecordingSpeaker(), nowPlaying: RecordingNowPlaying())
        XCTAssertEqual(firstReopened.voice, chosen.id)
        XCTAssertEqual(AppleVoiceCatalog.preferredIdentifier(selected: firstReopened.voice, language: "en-US", voices: [chosen, fallback]), chosen.id)
        XCTAssertEqual(second.defaults.string(forKey: "audio.voice"), chosen.id)

        secondSession.voice = ""
        await syncBoth(second, first)
        XCTAssertEqual(first.defaults.string(forKey: "audio.voice"), "", "Choosing Automatic deliberately still syncs")
    }

    func testGoalTwoOfflineDevicesFinishingDifferentBooksBothCountInEitherOrder() async throws {
        for phoneFirst in [true, false] {
            setUpFolderAgain()
            let phone = try device(), tablet = try device()
            let a = try await importText(phone, "Orchard"), b = try await importText(tablet, "Harbour")
            try phone.goals?.setGoal(year: year, target: 12, count: [], leaveOut: [])
            await phone.sync.syncNow(); await tablet.sync.syncNow()
            // Offline: each finishes its own book.
            phone.library.markFinished(a.id)
            tablet.library.markFinished(try book(tablet, b.fingerprint).id)
            if phoneFirst { await syncBoth(phone, tablet) } else { await syncBoth(tablet, phone) }
            XCTAssertEqual(Set(counted(phone)), [a.fingerprint, b.fingerprint])
            XCTAssertEqual(Set(counted(tablet)), [a.fingerprint, b.fingerprint])
            XCTAssertEqual(phone.goals?.file, tablet.goals?.file)
            XCTAssertEqual(phone.goals?.syncState, .synced); XCTAssertEqual(tablet.goals?.syncState, .synced)
        }
    }

    func testGoalTheSameBookFinishedOnTwoOfflineDevicesCountsOnceWithTheEarlierFinish() async throws {
        let phone = try device(), tablet = try device()
        let a = try await importText(phone, "Orchard")
        try phone.goals?.setGoal(year: year, target: 12, count: [], leaveOut: [])
        await syncBoth(phone, tablet)
        tablet.library.markFinished(try book(tablet, a.fingerprint).id)
        try await Task.sleep(for: .milliseconds(20))
        phone.library.markFinished(a.id)
        let earlier = try XCTUnwrap(tablet.library.books.first?.finishedAt)
        await syncBoth(phone, tablet)
        for device in [phone, tablet] {
            let summary = try XCTUnwrap(device.goals?.summary(year: year, library: device.library.books))
            XCTAssertEqual(summary.count, 1)
            XCTAssertEqual(device.goals?.file.goal(year)?.countedFinishes.first?.at, earlier)
            XCTAssertEqual(summary.waiting, [])
        }
    }

    func testGoalFinishOnThePhoneThenReadAgainOnTheTabletWhileOfflineStaysCounted() async throws {
        let phone = try device(), tablet = try device()
        let a = try await importText(phone, "Orchard")
        try phone.goals?.setGoal(year: year, target: 12, count: [], leaveOut: [])
        phone.library.markFinished(a.id)
        await syncBoth(phone, tablet)
        tablet.library.readAgain(try book(tablet, a.fingerprint).id)
        await syncBoth(tablet, phone)
        XCTAssertNil(try book(phone, a.fingerprint).finishedAt, "Read again reached the phone's Library")
        XCTAssertEqual(counted(phone), [a.fingerprint]); XCTAssertEqual(counted(tablet), [a.fingerprint])
    }

    /// P2: a correction made on another device finds the finish it names. The tablet knows only
    /// the book's Finished date, which must be the phone's instant exactly after the JSON trips.
    func testGoalP2MarkAsUnfinishedOnTheTabletTakesTheFinishOffThePhone() async throws {
        let phone = try device(), tablet = try device()
        let a = try await importText(phone, "Orchard")
        try phone.goals?.setGoal(year: year, target: 12, count: [], leaveOut: [])
        await syncBoth(phone, tablet)
        phone.library.markFinished(a.id)
        await syncBoth(phone, tablet)
        let instant = try XCTUnwrap(phone.goals?.file.goal(year)?.finishes.first?.at)
        XCTAssertEqual(try book(tablet, a.fingerprint).finishedAt, instant, "Equal to the instant, not within a second")
        tablet.library.markUnfinished(try book(tablet, a.fingerprint).id)
        XCTAssertEqual(counted(tablet), [])
        await syncBoth(tablet, phone)
        XCTAssertEqual(counted(phone), [], "The finish goes on the phone too")
        XCTAssertEqual(phone.goals?.file.goal(year)?.corrections.count, 1)
    }

    func testGoalTakeOffWhileTheOtherIsOfflineStaysOffAfterRepeatedUpdatesAndUndoPutsItBack() async throws {
        let phone = try device(), tablet = try device()
        let a = try await importText(phone, "Orchard"), b = try await importText(phone, "Harbour")
        try phone.goals?.setGoal(year: year, target: 12, count: [], leaveOut: [])
        phone.library.markFinished(a.id); phone.library.markFinished(b.id)
        await syncBoth(phone, tablet)
        let before = try Data(contentsOf: SyncFolder(root: folder).goalBooks)
        let undo = try XCTUnwrap(try phone.goals?.takeOff(year: year, book: a.fingerprint))
        await syncBoth(phone, tablet)
        XCTAssertEqual(counted(tablet), [b.fingerprint])
        // The same old update turns up again, as from an old copy of the folder.
        for _ in 0..<2 {
            try before.write(to: SyncFolder(root: folder).goalBooks)
            await syncBoth(tablet, phone)
            XCTAssertEqual(counted(tablet), [b.fingerprint]); XCTAssertEqual(counted(phone), [b.fingerprint])
        }
        // A relaunch and a reimport leave it off.
        let reopened = ReadingGoalStore(directory: ReadingGoalStore.directory(in: tablet.root), defaults: tablet.defaults)
        XCTAssertEqual(reopened.summary(year: year, library: tablet.library.books)?.count, 1)
        tablet.library.remove(try book(tablet, a.fingerprint).id)
        _ = try await importText(tablet, "Orchard")
        XCTAssertEqual(counted(tablet), [b.fingerprint])
        // Undo straight after Take off puts it back on both.
        try phone.goals?.undo(undo)
        await syncBoth(phone, tablet)
        XCTAssertEqual(Set(counted(tablet)), [a.fingerprint, b.fingerprint])
        XCTAssertEqual(Set(counted(phone)), [a.fingerprint, b.fingerprint])
    }

    func testGoalTheNumberChangedOnOneDeviceWhileABookIsAddedOnTheOtherBothSurvive() async throws {
        let phone = try device(), tablet = try device()
        let a = try await importText(phone, "Orchard")
        try phone.goals?.setGoal(year: year, target: 12, count: [], leaveOut: [])
        await syncBoth(phone, tablet)
        try phone.goals?.setTarget(year: year, 20)
        tablet.library.markFinished(try book(tablet, a.fingerprint).id)
        await syncBoth(tablet, phone)
        for device in [phone, tablet] {
            XCTAssertEqual(device.goals?.summary(year: year, library: device.library.books)?.target, 20)
            XCTAssertEqual(counted(device), [a.fingerprint])
        }
    }

    func testGoalEraseWhileTheOtherIsOfflineThenANewGoalForTheSameYearNeverBringsTheOldTitlesBack() async throws {
        let phone = try device(), tablet = try device()
        let a = try await importText(phone, "Orchard"), b = try await importText(phone, "Harbour")
        try phone.goals?.setGoal(year: year, target: 12, count: [], leaveOut: [])
        phone.library.markFinished(a.id)
        await syncBoth(phone, tablet)
        // The tablet, offline, keeps writing to the old goal.
        tablet.library.markFinished(try book(tablet, b.fingerprint).id)
        try phone.goals?.erase(year: year)
        await phone.sync.syncNow()
        try phone.goals?.setGoal(year: year, target: 5, count: [], leaveOut: [])
        await syncBoth(phone, tablet); await tablet.sync.syncNow()
        for device in [phone, tablet] {
            let goal = try XCTUnwrap(device.goals?.file.goal(year))
            XCTAssertEqual(goal.generation, 1); XCTAssertEqual(goal.target.value, 5)
            XCTAssertEqual(goal.finishes, [], "The old titles never return")
        }
        let text = try String(contentsOf: SyncFolder(root: folder).goalBooks, encoding: .utf8)
        XCTAssertFalse(text.contains("Orchard")); XCTAssertFalse(text.contains("Harbour"))
        XCTAssertFalse(text.contains(a.fingerprint)); XCTAssertFalse(text.contains(b.fingerprint))
        // Harbour, finished on the tablet in the old goal, is a Library finish the new goal can offer.
        XCTAssertEqual(phone.goals?.summary(year: year, library: phone.library.books)?.waiting.map(\.book).contains(b.fingerprint), true)
    }

    func testGoalSyncSwitchedOnWithAListOnEachDeviceGivesOneMergedListAndLeftOutBooksStayOut() async throws {
        let phone = try device(connected: false), tablet = try device(connected: false)
        let a = try await importText(phone, "Orchard"), b = try await importText(phone, "Harbour")
        let c = try await importText(tablet, "Cedar"), d = try await importText(tablet, "Harbour")
        XCTAssertEqual(b.fingerprint, d.fingerprint)
        phone.library.markFinished(a.id); phone.library.markFinished(b.id)
        tablet.library.markFinished(c.id); tablet.library.markFinished(d.id)
        let phoneCandidates = try XCTUnwrap(phone.goals?.candidates(year: year, library: phone.library.books))
        try phone.goals?.setGoal(year: year, target: 12, count: phoneCandidates, leaveOut: [])
        let tabletCandidates = try XCTUnwrap(tablet.goals?.candidates(year: year, library: tablet.library.books))
        try tablet.goals?.setGoal(year: year, target: 10, count: tabletCandidates.filter { $0.book == c.fingerprint },
                                  leaveOut: tabletCandidates.filter { $0.book == d.fingerprint })
        XCTAssertEqual(phone.goals?.syncState, .off)
        // Choosing a folder starts a sync of its own: one device at a time, so neither reads the
        // folder while the other is still writing to it.
        phone.sync.choose(folder); await phone.sync.syncNow()
        tablet.sync.choose(folder); await syncBoth(tablet, phone)
        for device in [phone, tablet] {
            let goal = try XCTUnwrap(device.goals?.file.goal(year))
            XCTAssertEqual(device.goals?.file.goals.count, 1, "One goal: both set generation 0")
            XCTAssertEqual(Set(counted(device)), [a.fingerprint, c.fingerprint], "Harbour, left out on the tablet, stays out")
            XCTAssertEqual(goal.countedFinishes.count, 2, "No doubles")
        }
        XCTAssertEqual(phone.goals?.file, tablet.goals?.file)
    }

    func testGoalAFinishWithNoRecordForTheGoalIsOfferedOnceAndNotCountedUntilConfirmed() async throws {
        // The tablet runs an older Leaf, with no goals at all.
        let phone = try device(), tablet = try device(withGoals: false)
        let a = try await importText(phone, "Orchard"), b = try await importText(phone, "Harbour")
        try phone.goals?.setGoal(year: year, target: 12, count: [], leaveOut: [])
        await syncBoth(phone, tablet)
        tablet.library.markFinished(try book(tablet, a.fingerprint).id)
        tablet.library.markFinished(try book(tablet, b.fingerprint).id)
        await syncBoth(tablet, phone)
        var summary = try XCTUnwrap(phone.goals?.summary(year: year, library: phone.library.books))
        XCTAssertEqual(summary.count, 0)
        XCTAssertEqual(Set(summary.waiting.map(\.book)), [a.fingerprint, b.fingerprint])
        try phone.goals?.count(try XCTUnwrap(summary.waiting.first { $0.book == a.fingerprint }), year: year)
        try phone.goals?.leaveOut(try XCTUnwrap(summary.waiting.first { $0.book == b.fingerprint }), year: year)
        // A second device with goals sees the decisions, not the offers.
        let laptop = try device()
        await syncBoth(phone, laptop)
        for device in [phone, laptop] {
            summary = try XCTUnwrap(device.goals?.summary(year: year, library: device.library.books))
            XCTAssertEqual(summary.counted.map(\.book), [a.fingerprint]); XCTAssertEqual(summary.waiting, [], "Offered once")
        }
    }

    func testGoalACorrectionThatCannotBeTiedToOneFinishChangesNothing() async throws {
        let phone = try device(), tablet = try device()
        let a = try await importText(phone, "Orchard")
        try phone.goals?.setGoal(year: year, target: 12, count: [], leaveOut: [])
        phone.library.markFinished(a.id)
        await syncBoth(phone, tablet)
        let finish = try XCTUnwrap(phone.goals?.file.goal(year)?.finishes.first)
        tablet.goals?.finishTakenBack(book: a.fingerprint, finishedAt: finish.at.addingTimeInterval(-90), at: Date())
        tablet.goals?.finishTakenBack(book: "another-book", finishedAt: finish.at, at: Date())
        await syncBoth(tablet, phone)
        XCTAssertEqual(phone.goals?.file.goal(year)?.corrections.count, 2, "Filed, and harmless")
        XCTAssertEqual(counted(phone), [a.fingerprint]); XCTAssertEqual(counted(tablet), [a.fingerprint])
    }

    func testGoalAFinishJustBeforeMidnightOn31DecemberSeenFromAnotherTimeZoneStaysInTheOldYear() async throws {
        let beijing = TimeZone(secondsFromGMT: 8 * 3600)!, pacific = TimeZone(secondsFromGMT: -8 * 3600)!
        let lateNight = ReadingGoalStore.gregorian(beijing).date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 23, minute: 58))!
        let phone = try device(goalZone: beijing, goalNow: { lateNight.addingTimeInterval(-3600) })
        let tablet = try device(goalZone: pacific, goalNow: { lateNight.addingTimeInterval(3600) })
        let a = try await importText(phone, "Orchard")
        try phone.goals?.setGoal(year: 2026, target: 12, count: [], leaveOut: [])
        try phone.goals?.setGoal(year: 2027, target: 12, count: [], leaveOut: [])
        phone.goals?.bookFinished(a, at: lateNight, zone: beijing, kind: .byReading)
        await syncBoth(phone, tablet)
        XCTAssertEqual(LocalDay(lateNight, calendar: ReadingGoalStore.gregorian(pacific)), LocalDay(year: 2026, month: 12, day: 31))
        let old = try XCTUnwrap(tablet.goals?.summary(year: 2026, library: tablet.library.books))
        XCTAssertEqual(old.counted.map(\.day), [LocalDay(year: 2026, month: 12, day: 31)])
        XCTAssertEqual(tablet.goals?.summary(year: 2027, library: tablet.library.books)?.count, 0)
        // A finish eight hours later in Beijing is 2027 there and stays 2027, though it is still 31 December in the Pacific.
        let newYear = lateNight.addingTimeInterval(8 * 3600)
        phone.goals?.bookFinished(try await importText(phone, "Harbour"), at: newYear, zone: beijing, kind: .byReading)
        await syncBoth(phone, tablet)
        XCTAssertEqual(LocalDay(newYear, calendar: ReadingGoalStore.gregorian(pacific)).year, 2026)
        XCTAssertEqual(tablet.goals?.summary(year: 2027, library: tablet.library.books)?.count, 1)
    }

    // MARK: Keeping out of the way

    func testGoalAFileFromALaterVersionIsNeverOverwrittenAndNeverBlocksTheSync() async throws {
        let phone = try device(), tablet = try device()
        let a = try await importText(phone, "Orchard")
        try phone.goals?.setGoal(year: year, target: 12, count: [], leaveOut: [])
        phone.library.markFinished(a.id)
        let goalsFolder = SyncFolder(root: folder)
        try goalsFolder.prepare()
        let newer = Data(#"{"schema":2,"goals":[],"erased":{},"weeks":[]}"#.utf8)
        try newer.write(to: goalsFolder.goalBooks)
        await phone.sync.syncNow(); await tablet.sync.syncNow()
        XCTAssertEqual(phone.sync.status, .upToDate); XCTAssertEqual(tablet.sync.status, .upToDate)
        XCTAssertEqual(try Data(contentsOf: goalsFolder.goalBooks), newer, "Never overwritten")
        XCTAssertNotNil(tablet.library.books.first { $0.fingerprint == a.fingerprint }, "The books still sync")
        XCTAssertEqual(counted(phone), [a.fingerprint], "This device's list stays as it was")
        XCTAssertEqual(phone.goals?.syncState, .waiting)
        XCTAssertNil(tablet.goals?.summary(year: year, library: tablet.library.books))
    }

    func testGoalAChangeSchedulesASync() async throws {
        let phone = try device(automaticSync: true)
        try phone.goals?.setGoal(year: year, target: 12, count: [], leaveOut: [])
        let url = SyncFolder(root: folder).goalBooks
        try await eventually(timeout: 8) { FileManager.default.fileExists(atPath: url.path) }
        try await eventually(timeout: 3) { phone.goals?.syncState == .synced }
    }

    func testGoalRemovingABookKeepsItsCountedFinishOnEveryDevice() async throws {
        let phone = try device(), tablet = try device()
        let a = try await importText(phone, "Orchard")
        try phone.goals?.setGoal(year: year, target: 12, count: [], leaveOut: [])
        phone.library.markFinished(a.id)
        await syncBoth(phone, tablet)
        phone.library.remove(a.id)
        await syncBoth(phone, tablet)
        XCTAssertNil(tablet.library.books.first { $0.fingerprint == a.fingerprint }, "Removed everywhere")
        XCTAssertEqual(counted(tablet), [a.fingerprint]); XCTAssertEqual(counted(phone), [a.fingerprint])
        XCTAssertEqual(tablet.goals?.summary(year: year, library: tablet.library.books)?.counted.first?.title, "Orchard")
    }

    /// A book left out on one device and counted again on the other counts on both.
    func testGoalCountingALeftOutBookReachesTheOtherDevice() async throws {
        let phone = try device(), tablet = try device()
        let a = try await importText(phone, "Orchard")
        phone.library.markFinished(a.id)
        try phone.goals?.setGoal(year: year, target: 12, count: [], leaveOut: phone.goals?.candidates(year: year, library: phone.library.books) ?? [])
        await syncBoth(phone, tablet)
        let leftOut = try XCTUnwrap(tablet.goals?.summary(year: year, library: tablet.library.books)?.leftOut.first)
        XCTAssertEqual(leftOut.book, a.fingerprint)
        try tablet.goals?.count(leftOut, year: year)
        await syncBoth(tablet, phone)
        for device in [phone, tablet] {
            XCTAssertEqual(counted(device), [a.fingerprint])
            XCTAssertEqual(device.goals?.summary(year: year, library: device.library.books)?.leftOut, [])
        }
        XCTAssertEqual(phone.goals?.file, tablet.goals?.file)
    }

    /// Reading goals' own pace switch, off on one device before the update: both devices settle on
    /// off, and a later choice on either wins on both, also after that device starts again.
    func testAGoalPaceSwitchedOffBeforeTheUpdateSettlesOnBothDevices() async throws {
        let phone = try device(), tablet = try device()
        phone.defaults.set(false, forKey: PortionSettings.retiredGoalPaceKey)
        tablet.defaults.set(true, forKey: PortionSettings.showPaceKey)
        await syncBoth(tablet, phone)
        XCTAssertTrue(PortionSettings.showsPace(phone.defaults))
        for device in [phone, tablet] { PortionSettings.adoptGoalPaceSwitch(device.defaults) }
        await syncBoth(phone, tablet)
        for device in [phone, tablet] { XCTAssertFalse(PortionSettings.showsPace(device.defaults)) }
        tablet.defaults.set(true, forKey: PortionSettings.showPaceKey)
        await syncBoth(tablet, phone)
        PortionSettings.adoptGoalPaceSwitch(phone.defaults)
        await syncBoth(phone, tablet)
        for device in [phone, tablet] { XCTAssertTrue(PortionSettings.showsPace(device.defaults)) }
    }

    func testGoalNothingIsWrittenToTheFolderBeforeAGoalIsSet() async throws {
        let phone = try device()
        let a = try await importText(phone, "Orchard")
        phone.library.markFinished(a.id)
        await phone.sync.syncNow()
        XCTAssertFalse(FileManager.default.fileExists(atPath: SyncFolder(root: folder).goalBooks.path))
        XCTAssertEqual(phone.goals?.syncState, .synced)
    }

    /// A fresh shared folder, for a case that runs twice.
    // MARK: A recording that is nowhere

    private func cloudClip(_ note: BookAnnotation) throws -> URL {
        folder.appendingPathComponent("VoiceNotes/" + (try XCTUnwrap(note.voiceNote)).fileName)
    }
    private func localClip(_ device: Device, _ note: BookAnnotation) throws -> URL {
        try XCTUnwrap(device.library.voiceNoteURL(try XCTUnwrap(note.voiceNote)))
    }
    private func record(_ fingerprint: String) throws -> SyncedBook {
        try JSONDecoder().decode(SyncedBook.self, from: Data(contentsOf: folder.appendingPathComponent("Library/\(fingerprint).json")))
    }
    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    func testOneMissingRecordingHoldsNothingElseBackAndALaterCopyRepairsIt() async throws {
        let phone = try device(), tablet = try device(keepBooks: false), spare = try device(keepBooks: false)
        let book = try await importBook(phone)
        let (lost, _) = try await voiceNote(phone, book: book), (good, _) = try await voiceNote(phone, book: book, at: 0.7)
        await phone.sync.syncNow(); await spare.sync.syncNow()
        XCTAssertTrue(exists(try localClip(spare, lost)))
        // The recording goes from this device and from iCloud Drive; only the spare device still has it.
        try FileManager.default.removeItem(at: cloudClip(lost)); try FileManager.default.removeItem(at: localClip(phone, lost))

        // Books on both sides of it in the sync's order, and one of everything else.
        var others: [Book] = []
        while !(others.contains { $0.fingerprint < book.fingerprint } && others.contains { $0.fingerprint > book.fingerprint }) {
            others.append(try await importText(phone, "Other \(others.count)"))
        }
        phone.library.setPosition(others[0].id, locator: "epubcfi(/6/4!/4/2)", fraction: 0.4)
        try phone.library.saveAnnotation(annotation("Written since", at: 0.6), bookID: book.id)
        phone.defaults.set("night", forKey: "reader.theme")
        let question = ReaderChatMessage(isUser: true, text: "Does the rest still sync?")
        try phone.chats(book.fingerprint).save([question], draft: "")
        try phone.goals?.setGoal(year: year, target: 12, count: [], leaveOut: [])
        phone.library.markFinished(others[1].id)

        await phone.sync.syncNow(); await tablet.sync.syncNow()
        let clip = try XCTUnwrap(lost.voiceNote)
        for device in [phone, tablet] {
            XCTAssertEqual(device.sync.status, .upToDate)
            XCTAssertEqual(device.sync.missingRecordings, [clip.id], "The screen can say which one")
            XCTAssertEqual(device.library.books.count, others.count + 1)
            let notes = try self.book(device, book.fingerprint).annotations
            XCTAssertEqual(Set(notes.map(\.text)), ["A spoken thought 中文", "Written since"])
            XCTAssertEqual(notes.first { $0.id == lost.id }, lost, "The note keeps naming its recording")
            try VoiceNoteFiles.verify(localClip(device, good), note: XCTUnwrap(good.voiceNote))
        }
        XCTAssertEqual(try self.book(tablet, others[0].fingerprint).progress, 0.4, accuracy: 0.0001)
        XCTAssertEqual(tablet.defaults.string(forKey: "reader.theme"), "night")
        XCTAssertEqual(try tablet.chats(book.fingerprint).page(before: nil, after: nil, limit: 24).messages.map(\.id), [question.id])
        XCTAssertEqual(counted(tablet), [others[1].fingerprint])

        // Repeated syncs settle: nothing is rewritten, marked as deleted or taken away.
        let before = try Data(contentsOf: folder.appendingPathComponent("Library/\(book.fingerprint).json"))
        for _ in 0..<2 { await phone.sync.syncNow(); await tablet.sync.syncNow() }
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("Library/\(book.fingerprint).json")), before)
        XCTAssertEqual(try record(book.fingerprint).deletedAnnotations, [:])
        XCTAssertNil(try record(book.fingerprint).deletedVoiceNotes)
        XCTAssertEqual(phone.sync.missingRecordings, [clip.id])
        XCTAssertTrue(exists(try cloudClip(good)))

        // Its words can still be edited, and the edit keeps the recording's name.
        var edited = lost; edited.note = "Edited without the audio"; edited.updatedAt = Date(); edited.contentUpdatedAt = edited.updatedAt
        try tablet.library.saveAnnotation(edited, bookID: self.book(tablet, book.fingerprint).id)
        await tablet.sync.syncNow(); await phone.sync.syncNow()
        let received = try self.book(phone, book.fingerprint).annotations.first { $0.id == lost.id }
        XCTAssertEqual(received?.note, "Edited without the audio"); XCTAssertEqual(received?.voiceNote, clip)
        // A clip that was never checked still cannot be named without its audio.
        var invented = annotation("No such audio", at: 0.8)
        invented.voiceNote = VoiceNote(id: UUID(), duration: 1, byteCount: 10, sha256: String(repeating: "b", count: 64)); invented.voiceNoteUpdatedAt = Date()
        XCTAssertThrowsError(try phone.library.saveAnnotation(invented, bookID: book.id))

        // Leaf starts again before anything is repaired: still said, not "Up to date".
        let restarted = ICloudSync(library: phone.library, defaults: phone.defaults, stateDirectory: phone.root.appendingPathComponent("SyncState"), folderOverride: folder)
        phone.library.onSave = nil
        XCTAssertEqual(restarted.missingRecordings, [clip.id])
        restarted.disconnect(); XCTAssertEqual(restarted.missingRecordings, [])

        await spare.sync.syncNow()
        XCTAssertEqual(spare.sync.status, .upToDate); XCTAssertEqual(spare.sync.missingRecordings, [])
        await phone.sync.syncNow(); await tablet.sync.syncNow()
        for device in [phone, tablet, spare] {
            XCTAssertEqual(device.sync.status, .upToDate); XCTAssertEqual(device.sync.missingRecordings, [])
            for note in [lost, good] { try VoiceNoteFiles.verify(localClip(device, note), note: XCTUnwrap(note.voiceNote)) }
            XCTAssertEqual(device.library.books.count, others.count + 1)
        }
    }

    func testDeletionsStillTravelWhileARecordingIsMissing() async throws {
        let phone = try device(), tablet = try device()
        let book = try await importBook(phone)
        let (lost, _) = try await voiceNote(phone, book: book), (good, _) = try await voiceNote(phone, book: book, at: 0.7)
        let plain = annotation("Soon gone", at: 0.5)
        try phone.library.saveAnnotation(plain, bookID: book.id)
        await phone.sync.syncNow(); await tablet.sync.syncNow()
        for url in try [cloudClip(lost), localClip(phone, lost), localClip(tablet, lost)] { try FileManager.default.removeItem(at: url) }

        try phone.library.removeAnnotation(plain.id, bookID: book.id)
        for _ in 0..<2 { await phone.sync.syncNow(); await tablet.sync.syncNow() }
        XCTAssertEqual(Set(try self.book(tablet, book.fingerprint).annotations.map(\.id)), [lost.id, good.id], "One deletion, and only that one")

        // Deleting the note itself ends the report on both devices and never brings it back.
        try phone.library.removeAnnotation(lost.id, bookID: book.id)
        for _ in 0..<2 { await phone.sync.syncNow(); await tablet.sync.syncNow() }
        for device in [phone, tablet] {
            XCTAssertEqual(device.sync.status, .upToDate); XCTAssertEqual(device.sync.missingRecordings, [])
            XCTAssertEqual(try self.book(device, book.fingerprint).annotations, [good])
            try VoiceNoteFiles.verify(localClip(device, good), note: XCTUnwrap(good.voiceNote))
        }
        XCTAssertTrue(exists(try cloudClip(good)))
    }

    /// Only a file that is certainly nowhere counts as missing. One iCloud still has to download, or a
    /// folder that cannot be read, stays an error, and nothing is taken in.
    func testARecordingThatCannotBeReadIsNotReportedAsMissing() async throws {
        let phone = try device(), tablet = try device(keepBooks: false)
        let book = try await importBook(phone), (note, source) = try await voiceNote(phone, book: book)
        await phone.sync.syncNow()
        let cloud = try cloudClip(note), placeholder = cloud.deletingLastPathComponent().appendingPathComponent(".\(cloud.lastPathComponent).icloud")
        try FileManager.default.moveItem(at: cloud, to: placeholder)
        await tablet.sync.syncNow()
        if case .failed = tablet.sync.status {} else { XCTFail("A file still in iCloud is not a missing one") }
        XCTAssertEqual(tablet.sync.missingRecordings, []); XCTAssertTrue(tablet.library.books.isEmpty)
        try FileManager.default.removeItem(at: placeholder); try FileManager.default.copyItem(at: source, to: cloud)

        let directory = cloud.deletingLastPathComponent().path
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: directory)
        await tablet.sync.syncNow()
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory)
        if case .failed = tablet.sync.status {} else { XCTFail("A folder that cannot be read says nothing about its files") }
        XCTAssertEqual(tablet.sync.missingRecordings, []); XCTAssertTrue(tablet.library.books.isEmpty)

        await tablet.sync.syncNow()
        XCTAssertEqual(tablet.sync.status, .upToDate)
        XCTAssertEqual(tablet.library.books.first?.annotations, [note])
    }

    // MARK: Removing a book, and a book that is not here

    /// What the remove-book message promises: what goes, what stays, and what adding the file again brings back.
    func testRemovingABookTakesWhatLeafMadeForItAndLeavesEverythingElse() async throws {
        let phone = try device(), tablet = try device()
        let original = try XCTUnwrap(Bundle(for: type(of: self)).url(forResource: "Density.html", withExtension: nil, subdirectory: "Fixtures"))
        let book = try await importBook(phone), other = try await importText(phone, "Orchard")
        var note = annotation("Kept in the record", at: 0.3); note.note = "And its words"
        try phone.library.saveAnnotation(note, bookID: book.id)
        phone.library.toggleBookmark(book.id, locator: "epubcfi(/6/4!/4/8)", fraction: 0.45, label: "Here")
        let (kept, _) = try await voiceNote(phone, book: other)
        let question = ReaderChatMessage(isUser: true, text: "Still here?")
        try phone.chats(book.fingerprint).save([question], draft: "")
        await phone.sync.syncNow(); await tablet.sync.syncNow()
        // Where Listen stopped, and the text prepared for Ask Leaf.
        func made(_ device: Device, _ book: Book) throws -> [URL] {
            let disk = try XCTUnwrap(device.library.disk)
            return [disk.listeningPosition(book.id), disk.preparedText(book.fingerprint).appendingPathComponent("v1/0.txt")]
        }
        func write(_ device: Device, _ book: Book) throws {
            for url in try made(device, book) {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("{}".utf8).write(to: url)
            }
        }
        for device in [phone, tablet] { for item in device.library.books { try write(device, item) } }
        let tabletBook = try self.book(tablet, book.fingerprint), tabletOther = try self.book(tablet, other.fingerprint)

        phone.library.remove(book.id)
        for _ in 0..<2 { await phone.sync.syncNow(); await tablet.sync.syncNow() }
        for url in try made(phone, book) + made(tablet, tabletBook) { XCTAssertFalse(exists(url), url.path) }
        for url in try made(phone, other) + made(tablet, tabletOther) { XCTAssertTrue(exists(url), url.path) }
        XCTAssertFalse(exists(try XCTUnwrap(phone.library.disk).preparedText(book.fingerprint)), "The folder goes too")
        XCTAssertTrue(exists(original), "The reader's own file is never touched")
        for device in [phone, tablet] {
            XCTAssertEqual(device.library.books.map(\.fingerprint), [other.fingerprint])
            XCTAssertEqual(device.library.books.first?.annotations, [kept])
            try VoiceNoteFiles.verify(localClip(device, kept), note: XCTUnwrap(kept.voiceNote))
            XCTAssertEqual(try device.chats(book.fingerprint).page(before: nil, after: nil, limit: 24).messages.map(\.id), [question.id])
        }
        // Closing a reader that still had the book open saves them again; they are dropped with the book.
        try write(tablet, tabletBook)
        tablet.library.forgetReadingFiles(ofRemoved: tabletBook); tablet.library.forgetReadingFiles(ofRemoved: tabletOther)
        for url in try made(tablet, tabletBook) { XCTAssertFalse(exists(url)) }
        for url in try made(tablet, tabletOther) { XCTAssertTrue(exists(url)) }
        // Another book that is the same file keeps the prepared text; a record without a proper
        // fingerprint never reaches the folder that holds every book's text.
        let disk = try XCTUnwrap(tablet.library.disk)
        disk.removeReadingFiles(tabletOther, lastCopy: false)
        XCTAssertTrue(exists(try made(tablet, tabletOther)[1]))
        disk.removeReadingFiles(Book(id: UUID(), title: "", author: "", fileName: "", format: .txt, fingerprint: ""), lastCopy: true)
        XCTAssertTrue(exists(try made(tablet, tabletOther)[1]))

        _ = try await importBook(phone)
        await phone.sync.syncNow(); await tablet.sync.syncNow()
        for device in [phone, tablet] {
            let again = try self.book(device, book.fingerprint)
            XCTAssertEqual(again.annotations.map(\.note), ["And its words"]); XCTAssertEqual(again.bookmarks.map(\.label), ["Here"])
        }
    }

    func testABookNeverDownloadedSaysSoAfterStopSyncing() async throws {
        let phone = try device(), tablet = try device(keepBooks: false)
        let first = try await importBook(phone), second = try await importText(phone, "Orchard")
        await phone.sync.syncNow(); await tablet.sync.syncNow()
        let waiting = try book(tablet, first.fingerprint), here = try book(tablet, second.fingerprint)
        try await tablet.sync.download(here)
        XCTAssertEqual(tablet.sync.file(of: waiting), .inICloud); XCTAssertNil(tablet.sync.unavailableNotice(for: waiting), "Connected: opening downloads it")

        tablet.sync.disconnect()
        XCTAssertEqual(tablet.library.books.count, 2, "Both stay listed")
        XCTAssertEqual(tablet.sync.file(of: waiting), .notDownloaded); XCTAssertEqual(tablet.sync.file(of: here), .here)
        XCTAssertTrue(try XCTUnwrap(tablet.sync.unavailableNotice(for: waiting)).message.contains("Reconnect in Settings › iCloud"))
        XCTAssertNil(tablet.sync.unavailableNotice(for: here))
        // Another start of Leaf still knows.
        let restarted = ICloudSync(library: tablet.library, defaults: tablet.defaults, stateDirectory: tablet.root.appendingPathComponent("SyncState"))
        XCTAssertEqual(restarted.file(of: waiting), .notDownloaded)

        // A file lost for another reason, in a library that never synced or after the last sync, is not called undownloaded.
        let alone = try device(connected: false), own = try await importText(alone, "Harbour")
        try FileManager.default.removeItem(at: XCTUnwrap(alone.library.fileURL(own)))
        XCTAssertEqual(alone.sync.file(of: own), .missing); XCTAssertNotNil(alone.sync.unavailableNotice(for: own))
        let later = try await importText(tablet, "Meadow")
        try FileManager.default.removeItem(at: XCTUnwrap(tablet.library.fileURL(later)))
        XCTAssertEqual(tablet.sync.file(of: later), .missing)

        // Reconnecting brings the book back as the dialog says.
        tablet.sync.choose(folder); await tablet.sync.syncNow()
        try await tablet.sync.download(waiting)
        XCTAssertEqual(tablet.sync.file(of: waiting), .here)
    }

    // MARK: A library that could not be saved, could not be read, or is gone

    /// Every file in the sync folder with its contents, to show that nothing in it was touched.
    private func folderContents() throws -> [String: Data] {
        var result: [String: Data] = [:]
        let files = try XCTUnwrap(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil))
        for case let url as URL in files { result[url.path] = (try? Data(contentsOf: url)) ?? Data("folder".utf8) }
        return result
    }
    private func assertFailed(_ device: Device, _ words: String, line: UInt = #line) {
        guard case .failed(let message) = device.sync.status else { return XCTFail("\(device.sync.status)", line: line) }
        XCTAssertTrue(message.contains(words), message, line: line)
    }
    /// A book with a voice note and a portion on the phone, in iCloud Drive.
    private func sharedBook(_ phone: Device) async throws -> (Book, BookAnnotation) {
        let book = try await importBook(phone), (note, _) = try await voiceNote(phone, book: book)
        try phone.portions.mark(book.fingerprint, preview: portionPreview(.minutes(10)), basis: .plan, day: PortionDay(year: 2026, month: 12, day: 15))
        await phone.sync.syncNow()
        XCTAssertEqual(phone.sync.status, .upToDate)
        return (book, note)
    }
    /// The phone still has everything after its next sync, and so does iCloud Drive.
    private func assertNothingLost(_ phone: Device, _ book: Book, _ note: BookAnnotation, line: UInt = #line) async throws {
        await phone.sync.syncNow()
        XCTAssertEqual(phone.sync.status, .upToDate, line: line)
        XCTAssertEqual(phone.library.books.map(\.fingerprint), [book.fingerprint], "The other device keeps its book", line: line)
        XCTAssertNotNil(phone.portions.record(book.fingerprint), line: line)
        XCTAssertTrue(exists(try localClip(phone, note)), line: line)
        XCTAssertTrue(exists(folder.appendingPathComponent("Books/\(book.fingerprint).html")), "and iCloud Drive the file", line: line)
        XCTAssertTrue(exists(try cloudClip(note)), line: line)
        XCTAssertTrue(exists(portionFile(book.fingerprint)), line: line)
    }

    func testALibraryThatCannotBeSavedRemovesNothingAndTheBooksArriveLater() async throws {
        let phone = try device(), (book, note) = try await sharedBook(phone)
        let tablet = try device(), manifest = try XCTUnwrap(tablet.library.disk).manifest
        // Stands for a full device: the library file cannot be replaced.
        func block() throws {
            try? FileManager.default.removeItem(at: manifest)
            try FileManager.default.createDirectory(at: manifest.appendingPathComponent("blocked"), withIntermediateDirectories: true)
        }
        try block()
        for _ in 0..<2 {
            await tablet.sync.syncNow()
            assertFailed(tablet, "could not save your library")
            XCTAssertTrue(tablet.library.books.isEmpty)
            XCTAssertNil(tablet.portions.record(book.fingerprint), "Nothing of a pass that could not be saved is kept")
        }
        try await assertNothingLost(phone, book, note)
        try FileManager.default.removeItem(at: manifest)
        await tablet.sync.syncNow()
        XCTAssertEqual(tablet.sync.status, .upToDate)
        XCTAssertEqual(try self.book(tablet, book.fingerprint).annotations, [note])

        // The same when the pass brings a removal: what is here stays here until the library can be saved.
        phone.library.remove(book.id)
        await phone.sync.syncNow()
        try block()
        for _ in 0..<2 { await tablet.sync.syncNow() }
        assertFailed(tablet, "could not save your library")
        XCTAssertTrue(tablet.library.isDownloaded(try self.book(tablet, book.fingerprint)))
        XCTAssertNotNil(tablet.portions.record(book.fingerprint)); XCTAssertTrue(exists(try localClip(tablet, note)))
        try FileManager.default.removeItem(at: manifest)
        await tablet.sync.syncNow()
        XCTAssertTrue(tablet.library.books.isEmpty); XCTAssertNil(tablet.portions.record(book.fingerprint))
        XCTAssertFalse(exists(try localClip(tablet, note)))
    }

    func testALibraryThatCannotBeReadLeavesICloudDriveAlone() async throws {
        let phone = try device(), (book, note) = try await sharedBook(phone)
        let tablet = try device(), manifest = try XCTUnwrap(tablet.library.disk).manifest
        await tablet.sync.syncNow()
        let saved = try Data(contentsOf: manifest), before = try folderContents()
        try Data("not a library".utf8).write(to: manifest)

        let restarted = try device(restarting: tablet)
        XCTAssertTrue(restarted.library.books.isEmpty)
        for _ in 0..<2 {
            await restarted.sync.syncNow()
            assertFailed(restarted, "could not open your library")
        }
        XCTAssertEqual(try folderContents(), before)
        try await assertNothingLost(phone, book, note)
        // Not even an empty folder is prepared.
        let shared = try XCTUnwrap(folder); setUpFolderAgain()
        restarted.sync.choose(folder); await restarted.sync.syncNow()
        XCTAssertEqual(try folderContents(), [:])
        folder = shared

        try saved.write(to: manifest)
        let repaired = try device(restarting: tablet)
        await repaired.sync.syncNow()
        XCTAssertEqual(repaired.sync.status, .upToDate)
        XCTAssertEqual(try self.book(repaired, book.fingerprint).annotations, [note])
    }

    func testDeletingTheLeafFolderOnOneDeviceBringsItsBooksBackFromICloudDrive() async throws {
        let phone = try device(), (book, note) = try await sharedBook(phone)
        let tablet = try device(), disk = try XCTUnwrap(tablet.library.disk)
        await tablet.sync.syncNow()
        XCTAssertTrue(tablet.library.isDownloaded(try self.book(tablet, book.fingerprint)))
        // Files shows only Documents/Leaf; what sync last agreed on is kept elsewhere and survives.
        for url in [disk.manifest, disk.booksDirectory, disk.coversDirectory, disk.voiceNotesDirectory, disk.customCoversDirectory] {
            try FileManager.default.removeItem(at: url)
        }
        // Started once without reaching the folder, then again: the library file now exists.
        _ = try device(connected: false, restarting: tablet)
        let restarted = try device(restarting: tablet)
        await restarted.sync.syncNow()
        XCTAssertEqual(restarted.sync.status, .upToDate)
        let back = try self.book(restarted, book.fingerprint)
        XCTAssertEqual(back.annotations, [note]); XCTAssertTrue(restarted.library.isDownloaded(back))
        XCTAssertTrue(exists(try localClip(restarted, note)))
        try await assertNothingLost(phone, book, note)

        // A removal after that is a real one and reaches the other device.
        restarted.library.remove(back.id)
        await restarted.sync.syncNow(); await phone.sync.syncNow()
        XCTAssertTrue(phone.library.books.isEmpty)
    }

    private func setUpFolderAgain() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("LeafSyncTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        cleanup.append(folder)
    }
}
