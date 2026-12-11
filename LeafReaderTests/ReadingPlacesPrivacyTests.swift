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

    private func assertFailure(_ expected: Folder.Failure, operation: () throws -> URL,
                               file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try operation(), file: file, line: line) { error in
            XCTAssertEqual(error as? Folder.Failure, expected, file: file, line: line)
        }
    }
}
