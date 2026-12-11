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
        assertFailure(.unavailable) { try Folder.verify(folder) { url in
            if url.path == self.folder.path { return self.privateFolder }
            throw CocoaError(.fileReadNoPermission)
        } }
        var unknown = metadata
        unknown[cloud]?.isShared = nil
        assertFailure(.unverified) { try Folder.verify(folder) { try XCTUnwrap(unknown[$0]) } }
        var linked = metadata
        linked[folder]?.isSymbolicLink = true
        assertFailure(.unverified) { try Folder.verify(folder) { try XCTUnwrap(linked[$0]) } }
        let outside = cloud.appendingPathComponent("copied.json")
        assertFailure(.unverified) { try Folder.verifyExistingFile(outside, in: folder) { try XCTUnwrap(metadata[$0]) } }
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
    func testRecoverySettingsStayLocalAndDoNotEnableOnLaunch() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = ReadingPlaceJournal(directory: directory)
        let firstLaunch = ReadingPlacesRecovery(journal: journal, directory: directory)
        firstLaunch.setForeground(true)
        XCTAssertFalse(firstLaunch.isEnabled)
        XCTAssertTrue(firstLaunch.settingsReadable)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path), "An opt-out launch should not create recovery settings")

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("recovery-settings.json")
        let unreadable = Data("{ not recovery settings".utf8)
        try unreadable.write(to: file)
        let reopened = ReadingPlacesRecovery(journal: journal, directory: directory)
        reopened.setForeground(true)
        XCTAssertFalse(reopened.settingsReadable)
        XCTAssertFalse(reopened.isEnabled)
        XCTAssertEqual(try Data(contentsOf: file), unreadable)
        XCTAssertEqual(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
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
