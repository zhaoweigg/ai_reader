import XCTest
@testable import LeafReader

final class ReadingPlacesPrivacyTests: XCTestCase {
    private typealias Folder = ReadingPlacesRecoveryFolder
    private let root = URL(fileURLWithPath: "/Provider", isDirectory: true)
    private var cloud: URL { root.appendingPathComponent("iCloud Drive", isDirectory: true) }
    private var folder: URL { cloud.appendingPathComponent("Leaf", isDirectory: true) }
    private var recovery: URL { folder.appendingPathComponent("device.json") }
    private let local = Folder.Metadata(isDirectory: true, isSymbolicLink: false, isUbiquitous: false)
    private let privateFolder = Folder.Metadata(isDirectory: true, isSymbolicLink: false, isUbiquitous: true, isShared: false)
    private let privateFile = Folder.Metadata(isRegularFile: true, isSymbolicLink: false, isUbiquitous: true, isShared: false)

    func testRevealExpiresWhenCaptureOrSceneChanges() {
        var state = ReadingPlacesPrivacyState()
        XCTAssertEqual(state.visibility, .covered)
        state.reveal()
        state.observe(sceneActive: true, captured: false)
        XCTAssertEqual(state.visibility, .visible)
        state.observe(sceneActive: true, captured: true)
        XCTAssertEqual(state.visibility, .sharing)
        state.reveal()
        XCTAssertEqual(state.visibility, .visible)
        state.observe(sceneActive: true, captured: true)
        XCTAssertEqual(state.visibility, .visible)
        state.observe(sceneActive: false, captured: true)
        XCTAssertEqual(state.visibility, .covered)
        state.observe(sceneActive: true, captured: true)
        XCTAssertEqual(state.visibility, .sharing)
        state.reveal()
        state.observe(sceneActive: true, captured: false)
        state.observe(sceneActive: true, captured: true)
        XCTAssertEqual(state.visibility, .sharing)
        state.observe(sceneActive: true, captured: nil)
        XCTAssertEqual(state.visibility, .covered)
    }

    func testRecoveryRequiresExplicitlyPrivateFolderAndFile() throws {
        let metadata = [root: local, cloud: privateFolder, folder: privateFolder, recovery: privateFile]
        XCTAssertEqual(try Folder.verify(folder) { try XCTUnwrap(metadata[$0]) }.path, folder.path)
        XCTAssertEqual(try Folder.verifyExistingFile(recovery, in: folder) { try XCTUnwrap(metadata[$0]) }.path, recovery.path)
        var shared = metadata
        shared[cloud]?.isShared = true
        assertFailure(.shared) { try Folder.verify(folder) { try XCTUnwrap(shared[$0]) } }
        shared = metadata
        shared[recovery]?.hasSharingRole = true
        assertFailure(.shared) { try Folder.verifyExistingFile(recovery, in: folder) { try XCTUnwrap(shared[$0]) } }
    }

    func testRecoveryRefusesLocalMissingAmbiguousAndLinkedTargets() throws {
        let metadata = [root: local, cloud: privateFolder, folder: privateFolder, recovery: privateFile]
        assertFailure(.notICloudDrive) { try Folder.verify(root) { _ in self.local } }
        assertFailure(.unavailable) { try Folder.verify(folder) { _ in throw CocoaError(.fileReadNoPermission) } }
        var unknownFolder = metadata
        unknownFolder[folder]?.isShared = nil
        assertFailure(.unverified) { try Folder.verify(folder) { try XCTUnwrap(unknownFolder[$0]) } }
        unknownFolder[folder] = Folder.Metadata(isDirectory: true, isSymbolicLink: false)
        assertFailure(.unverified) { try Folder.verify(folder) { try XCTUnwrap(unknownFolder[$0]) } }
        var unknown = metadata
        unknown[cloud]?.isShared = nil
        assertFailure(.unverified) { try Folder.verify(folder) { try XCTUnwrap(unknown[$0]) } }
        var linked = metadata
        linked[folder]?.isSymbolicLink = true
        assertFailure(.unverified) { try Folder.verify(folder) { try XCTUnwrap(linked[$0]) } }
        let outside = cloud.appendingPathComponent("copied.json")
        assertFailure(.unverified) { try Folder.verifyExistingFile(outside, in: folder) { try XCTUnwrap(metadata[$0]) } }
    }

    /// On a real iPhone an app can read the folder the reader chose and nothing above it.
    /// 1.61.0 (200) refused every folder for that reason, so the copy could not be turned on.
    func testRecoveryAcceptsAPrivateFolderWhenTheSystemHidesTheFoldersAboveIt() throws {
        let onlyTheChosenFolder: (URL) throws -> Folder.Metadata = { url in
            if url.path == self.folder.path { return self.privateFolder }
            throw CocoaError(.fileReadNoPermission)
        }
        XCTAssertEqual(try Folder.verify(folder, metadata: onlyTheChosenFolder).path, folder.path)
        // The folder above can be seen but the system says nothing about iCloud for it.
        let silentAbove: (URL) throws -> Folder.Metadata = { url in
            url.path == self.folder.path ? self.privateFolder : Folder.Metadata(isDirectory: true, isSymbolicLink: false)
        }
        XCTAssertEqual(try Folder.verify(folder, metadata: silentAbove).path, folder.path)
        // Sharing is still refused wherever it can be seen.
        var sharedFolder = privateFolder
        sharedFolder.isShared = true
        assertFailure(.shared) { try Folder.verify(folder) { url in
            if url.path == self.folder.path { return sharedFolder }
            throw CocoaError(.fileReadNoPermission)
        } }
        var participant = privateFolder
        participant.hasSharingRole = true
        assertFailure(.shared) { try Folder.verify(folder) { url in
            url.path == self.folder.path ? participant : Folder.Metadata(isDirectory: true, isSymbolicLink: false)
        } }
        var sharedAbove = Folder.Metadata(isDirectory: true, isSymbolicLink: false)
        sharedAbove.hasSharingRole = true
        assertFailure(.shared) { try Folder.verify(folder) { url in
            url.path == self.folder.path ? self.privateFolder : sharedAbove
        } }

        let report = Folder.report(folder, metadata: onlyTheChosenFolder)
        XCTAssertEqual(report, "chosen: folder yes, link no, iCloud yes, shared no, role no; above: unreadable (NSCocoaErrorDomain 257)")
        XCTAssertFalse(report.contains("Leaf"), "The report names no folder")
    }

    func testBackupExclusionSurvivesAtomicReplacement() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try ReadingPlacesBackupExclusion.excludeDirectory(directory)
        let journal = directory.appendingPathComponent("journal.json")
        try Data("first".utf8).write(to: journal, options: .atomic)
        try Data("second".utf8).write(to: journal, options: .atomic)
        try ReadingPlacesBackupExclusion.excludeDirectory(directory)
        XCTAssertEqual(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        XCTAssertThrowsError(try ReadingPlacesBackupExclusion.excludeDirectory(journal))
    }

    @MainActor
    func testRecoverySettingsStayLocalAndANewInstallWantsACopyWithoutWritingAnything() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = ReadingPlaceJournal(directory: directory)
        let firstLaunch = ReadingPlacesRecovery(journal: journal, directory: directory)
        firstLaunch.setForeground(true)
        XCTAssertTrue(firstLaunch.isWanted, "The copy is on unless the reader turned it off")
        XCTAssertTrue(firstLaunch.isWaitingForFolder)
        XCTAssertFalse(firstLaunch.isEnabled, "Nothing is kept until a private iCloud Drive folder is known")
        XCTAssertTrue(firstLaunch.settingsReadable)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path), "A launch without a choice writes no recovery settings")

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("recovery-settings.json")
        let unreadable = Data("{ not recovery settings".utf8)
        try unreadable.write(to: file)
        let reopened = ReadingPlacesRecovery(journal: journal, directory: directory)
        reopened.setForeground(true)
        XCTAssertFalse(reopened.settingsReadable)
        XCTAssertFalse(reopened.isEnabled)
        XCTAssertFalse(reopened.isWanted, "Unreadable settings are not shown as on")
        XCTAssertEqual(reopened.issue, .unavailable)
        XCTAssertEqual(try Data(contentsOf: file), unreadable)
        XCTAssertEqual(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
    }

    @MainActor
    func testCopyIsOnByDefaultAndUsesTheSyncFolderOnceThereAreReadingPlaces() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let syncFolder = FileManager.default.temporaryDirectory.appendingPathComponent("Leaf sync \(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: syncFolder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory); try? FileManager.default.removeItem(at: syncFolder) }
        let journal = ReadingPlaceJournal(directory: directory)
        let recovery = ReadingPlacesRecovery(journal: journal, directory: directory, verify: { $0.standardizedFileURL })
        recovery.candidate = { syncFolder }
        recovery.setForeground(true)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(recovery.isEnabled, "A reader with no reading places gets no folder bookmark and no file")
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("recovery-settings.json").path))

        // The first reading place is what starts the copy.
        XCTAssertTrue(journal.save(sampleEdition()))
        XCTAssertNotNil(journal.record(sampleVisit()))
        for _ in 0..<50 where !recovery.isEnabled { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertTrue(recovery.isEnabled)
        XCTAssertTrue(recovery.isWanted)
        XCTAssertFalse(recovery.isWaitingForFolder)
        XCTAssertEqual(recovery.folderName, FileManager.default.displayName(atPath: syncFolder.path))
        XCTAssertNil(recovery.issue)

        // The folder and the choice survive a relaunch, with no sync folder needed.
        recovery.setForeground(false)
        let reopened = ReadingPlacesRecovery(journal: journal, directory: directory, verify: { $0.standardizedFileURL })
        XCTAssertTrue(reopened.isEnabled)
        XCTAssertEqual(reopened.folderName, recovery.folderName)
    }

    @MainActor
    func testTurningTheCopyOffIsRememberedAndTurningItOnWaitsForAFolder() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let syncFolder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: syncFolder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory); try? FileManager.default.removeItem(at: syncFolder) }
        let journal = ReadingPlaceJournal(directory: directory)
        let recovery = ReadingPlacesRecovery(journal: journal, directory: directory, verify: { $0.standardizedFileURL })
        recovery.turnOff()
        XCTAssertFalse(recovery.isWanted)
        XCTAssertFalse(recovery.pendingDeletion, "A copy that was never kept has nothing to remove")

        // Off stays off: across a relaunch, with a sync folder, and with reading places.
        let reopened = ReadingPlacesRecovery(journal: journal, directory: directory, verify: { $0.standardizedFileURL })
        reopened.candidate = { syncFolder }
        reopened.setForeground(true)
        XCTAssertTrue(journal.save(sampleEdition()))
        XCTAssertNotNil(journal.record(sampleVisit()))
        await reopened.adoptCandidate()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(reopened.isWanted)
        XCTAssertFalse(reopened.isEnabled)

        reopened.turnOn()
        XCTAssertTrue(reopened.isWanted)
        XCTAssertTrue(reopened.isWaitingForFolder)
        await reopened.adoptCandidate()
        XCTAssertTrue(reopened.isEnabled)

        // Turning off a copy that is kept removes it and stays off.
        reopened.turnOff()
        XCTAssertFalse(reopened.isWanted)
        XCTAssertTrue(reopened.pendingDeletion)
        reopened.setForeground(false)
        let last = ReadingPlacesRecovery(journal: journal, directory: directory, verify: { $0.standardizedFileURL })
        XCTAssertFalse(last.isWanted)
        XCTAssertTrue(last.pendingDeletion)
    }

    /// 1.61.0 wrote its settings only once a copy had been turned on.
    @MainActor
    func testSettingsFrom1610KeepTheirChoice() throws {
        struct Legacy: Encodable {
            var device = UUID()
            var bookmark: Data?
            var folderName: String?
            var enabled: Bool
            var removeCopy = false
            var lastSaved: Date?
            var savedRevision = -1
        }
        func recovery(with legacy: Legacy) throws -> ReadingPlacesRecovery {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(legacy).write(to: directory.appendingPathComponent("recovery-settings.json"))
            return ReadingPlacesRecovery(journal: ReadingPlaceJournal(directory: directory), directory: directory)
        }
        let turnedOff = try recovery(with: Legacy(enabled: false))
        XCTAssertTrue(turnedOff.settingsReadable)
        XCTAssertFalse(turnedOff.isWanted, "A reader who turned the copy off in 1.61.0 stays off")
        XCTAssertFalse(turnedOff.isWaitingForFolder)

        let removing = try recovery(with: Legacy(bookmark: Data([1]), folderName: "Leaf", enabled: false, removeCopy: true))
        XCTAssertFalse(removing.isWanted)
        XCTAssertTrue(removing.pendingDeletion)

        let on = try recovery(with: Legacy(bookmark: Data([1]), folderName: "Leaf", enabled: true))
        XCTAssertTrue(on.isWanted)
        XCTAssertTrue(on.isEnabled)
        XCTAssertEqual(on.folderName, "Leaf")
    }

    @MainActor
    func testACopyThatCannotBeKeptSaysWhyAndStaysOn() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let local = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory); try? FileManager.default.removeItem(at: local) }
        // The real check: for a folder on this device the system says "not in iCloud", or,
        // as the simulator does, nothing at all about iCloud. Neither can keep the copy.
        let recovery = ReadingPlacesRecovery(journal: ReadingPlaceJournal(directory: directory), directory: directory)
        recovery.candidate = { local }
        await recovery.adoptCandidate()
        XCTAssertTrue(recovery.issue == .notICloud || recovery.issue == .verifyFolder, "\(String(describing: recovery.issue))")
        XCTAssertTrue(recovery.isWanted)
        XCTAssertTrue(recovery.isWaitingForFolder)
        XCTAssertFalse(recovery.isEnabled)
        let detail = try XCTUnwrap(recovery.issueDetail)
        XCTAssertTrue(detail.contains("chosen: folder yes, link no, iCloud no") || detail.contains("chosen: folder yes, link no, iCloud unknown"), detail)
        XCTAssertTrue(detail.contains("; above: "), detail)
        XCTAssertFalse(detail.contains(local.lastPathComponent), "The detail names no folder")
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("recovery-settings.json").path))

        let shared = ReadingPlacesRecovery(journal: ReadingPlaceJournal(directory: directory), directory: directory,
                                           verify: { _ in throw ReadingPlacesRecoveryFolder.Failure.shared })
        await shared.enable(in: local)
        XCTAssertEqual(shared.issue, .sharedFolder)
        XCTAssertFalse(shared.isEnabled)

        let onDevice = ReadingPlacesRecovery(journal: ReadingPlaceJournal(directory: directory), directory: directory,
                                             verify: { _ in throw ReadingPlacesRecoveryFolder.Failure.notICloudDrive })
        await onDevice.enable(in: local)
        XCTAssertEqual(onDevice.issue, .notICloud)
        XCTAssertTrue(onDevice.isWaitingForFolder)
    }

    func testRecoveryWordingSaysWhetherTheCopyIsOnAndWhereItGoes() {
        let english = ReadingPlacesRecoveryWording(language: OfflineMapLanguage(locale: Locale(identifier: "en")))
        let simplified = ReadingPlacesRecoveryWording(language: OfflineMapLanguage(locale: Locale(identifier: "zh-Hans")))
        let traditional = ReadingPlacesRecoveryWording(language: OfflineMapLanguage(locale: Locale(identifier: "zh-Hant")))

        let kept = english.status(wanted: true, folder: "Leaf", removing: false, syncFolder: "Leaf", issue: nil)
        XCTAssertTrue(kept.hasPrefix("On. Leaf keeps a private copy of this device’s reading places in iCloud Drive › Leaf."), kept)
        XCTAssertTrue(kept.contains("cannot see the folders above"), kept)
        XCTAssertTrue(simplified.status(wanted: true, folder: "Leaf", removing: false, syncFolder: nil, issue: nil)
            .hasPrefix("已开启。Leaf 会在 iCloud 云盘 › Leaf 中保留"))
        XCTAssertTrue(traditional.status(wanted: true, folder: "Leaf", removing: false, syncFolder: nil, issue: nil)
            .hasPrefix("已開啟。Leaf 會在 iCloud 雲碟 › Leaf 中保留"))
        XCTAssertTrue(english.status(wanted: true, folder: "Leaf", removing: false, syncFolder: nil, issue: .uploadPending)
            .hasSuffix("iCloud Drive hasn’t confirmed the update yet."))

        let waiting = english.status(wanted: true, folder: nil, removing: false, syncFolder: nil, issue: nil)
        XCTAssertEqual(waiting, "On, but nothing is saved yet. Leaf needs a folder in iCloud Drive. Choose one here, or set up Settings › iCloud and Leaf will use that folder.")
        XCTAssertTrue(simplified.status(wanted: true, folder: nil, removing: false, syncFolder: nil, issue: nil)
            .hasPrefix("已开启，但尚未保存。Leaf 需要一个 iCloud 云盘文件夹。"))
        XCTAssertTrue(traditional.status(wanted: true, folder: nil, removing: false, syncFolder: nil, issue: nil)
            .hasPrefix("已開啟，但尚未儲存。Leaf 需要一個 iCloud 雲碟檔案夾。"))
        XCTAssertTrue(english.status(wanted: true, folder: nil, removing: false, syncFolder: "Leaf", issue: nil)
            .hasSuffix("Leaf will keep the copy in iCloud Drive › Leaf, the folder it syncs with."))

        // Every reason the copy cannot be kept is said in words, in each language.
        for issue in [ReadingPlacesRecovery.Issue.verifyFolder, .notICloud, .sharedFolder, .downloadPending, .uploadPending, .stale, .unavailable] {
            for wording in [english, simplified, traditional] {
                let reason = wording.explanation(for: issue)
                XCTAssertFalse(reason.isEmpty)
                let status = wording.status(wanted: true, folder: nil, removing: false, syncFolder: "Leaf", issue: issue)
                XCTAssertTrue(status.hasSuffix(reason), status)
                XCTAssertNotEqual(status, reason, "The state comes before the reason")
            }
        }
        XCTAssertTrue(english.explanation(for: .notICloud).contains("not in iCloud Drive"))
        XCTAssertTrue(simplified.explanation(for: .notICloud).contains("不在 iCloud 云盘中"))

        XCTAssertEqual(english.status(wanted: false, folder: nil, removing: false, syncFolder: "Leaf", issue: nil),
                       "Off. Losing this device means losing its reading map.")
        XCTAssertTrue(simplified.status(wanted: false, folder: nil, removing: false, syncFolder: nil, issue: nil).hasPrefix("已关闭。"))
        XCTAssertEqual(english.status(wanted: false, folder: nil, removing: false, syncFolder: nil, issue: .stale),
                       "Off. Losing this device means losing its reading map. This copy is older than the reading history Leaf has already verified.")
        XCTAssertTrue(english.status(wanted: false, folder: nil, removing: true, syncFolder: nil, issue: nil)
            .hasPrefix("Off. Leaf is removing this device’s copy"))

        // A removal that failed no longer claims to be under way, in any language, and only the
        // cause the reader can clear adds a second sentence.
        for (wording, begins, removing) in [(english, "Off, but Leaf couldn’t remove this device’s copy from iCloud Drive.", "is removing"),
                                            (simplified, "已关闭，但 Leaf 未能从 iCloud 云盘移除本设备的副本", "正在"),
                                            (traditional, "已關閉，但 Leaf 未能從 iCloud 雲碟移除本裝置的副本", "正在")] {
            let failed = wording.status(wanted: false, folder: nil, removing: true, syncFolder: "Leaf", issue: .unavailable)
            XCTAssertTrue(failed.hasPrefix(begins), failed)
            XCTAssertFalse(failed.contains(removing), failed)
            XCTAssertEqual(wording.status(wanted: false, folder: nil, removing: true, syncFolder: nil, issue: .verifyFolder), failed)
            let shared = wording.status(wanted: false, folder: nil, removing: true, syncFolder: nil, issue: .sharedFolder)
            XCTAssertTrue(shared.hasPrefix(failed) && shared.count > failed.count, shared)
        }
    }

    @MainActor
    func testPendingDeletionAndResetRejectOlderRecoveryCopies() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = ReadingPlaceJournal(directory: directory)
        let source = UUID()
        let visit = sampleVisit()
        XCTAssertTrue(journal.save(sampleEdition()))
        XCTAssertNotNil(journal.record(visit))
        let old = try journal.recoveryCopy(device: source, now: Date())
        XCTAssertTrue(journal.delete(visit: visit.id))

        let reopened = ReadingPlaceJournal(directory: directory)
        XCTAssertGreaterThan(reopened.recoveryHistory.lastDeletionRevision, old.revision)
        XCTAssertNil(reopened.record(visit), "An in-flight update must not recreate a deleted visit")
        let newer = try reopened.recoveryCopy(device: source, now: Date())
        XCTAssertTrue(newer.erasedVisits.contains(visit.id))
        XCTAssertEqual(try ReadingPlacesRecoveryCopy.latest([newer, old], device: source), newer)
        XCTAssertThrowsError(try reopened.restore(old, localDevice: source))
        XCTAssertTrue(reopened.reset())
        let blank = try reopened.recoveryCopy(device: source, now: Date())
        XCTAssertTrue(blank.snapshot.visits.isEmpty)
        XCTAssertGreaterThan(blank.resetVersion, old.resetVersion)
        XCTAssertEqual(try ReadingPlacesRecoveryCopy.latest([old, blank], device: source), blank)
    }

    @MainActor
    func testExplicitRestorePreservesLocalDeletionsAndRejectsRepeatOrConflict() throws {
        let source = UUID()
        let other = UUID()
        let original = ReadingPlaceJournal()
        let visit = sampleVisit()
        XCTAssertTrue(original.save(sampleEdition()))
        XCTAssertNotNil(original.record(visit))
        let copy = try original.recoveryCopy(device: source, now: Date())
        let restored = ReadingPlaceJournal()
        try restored.restore(copy, localDevice: other)
        XCTAssertEqual(restored.visits(for: visit.edition).map(\.id), [visit.id])
        XCTAssertTrue(restored.delete(visit: visit.id))
        XCTAssertThrowsError(try restored.restore(copy, localDevice: other))

        var unrelatedNewer = copy
        unrelatedNewer.revision += 1
        try restored.restore(unrelatedNewer, localDevice: other)
        XCTAssertTrue(restored.visits(for: visit.edition).isEmpty)
        var conflictingCopy = copy
        conflictingCopy.snapshot.editions[visit.edition]?.title = "Unsynchronised conflict"
        XCTAssertThrowsError(try ReadingPlacesRecoveryCopy.latest([copy, conflictingCopy], device: source))
    }

    private func sampleEdition() -> PlaceEdition { PlaceEdition(fingerprint: "fixture", title: "Night Ferry", author: "", format: .epub) }

    private func sampleVisit() -> PlaceVisit {
        let range = VisitRange(start: "epubcfi(/6/2)", end: "epubcfi(/6/4)", startFraction: 0.1, endFraction: 0.2,
                               chapterID: "first", endChapterID: "first", chapter: "Harbor")
        return PlaceVisit(edition: sampleEdition().fingerprint, day: LocalDay(year: 2026, month: 11, day: 7),
                          mode: .read, range: range)
    }

    private func assertFailure(_ expected: Folder.Failure, operation: () throws -> URL,
                               file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try operation(), file: file, line: line) { error in
            XCTAssertEqual(error as? Folder.Failure, expected, file: file, line: line)
        }
    }
}
