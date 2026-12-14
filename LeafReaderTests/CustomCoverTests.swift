import XCTest
import ImageIO
import UniformTypeIdentifiers
@testable import LeafReader

/// Find cover's store: a separate image per book fingerprint, the file and its own art
/// untouched, and iCloud sync of choices and resets between two devices sharing a folder.
@MainActor
final class CustomCoverTests: XCTestCase {
    @MainActor private struct Device {
        let library: LibraryStore
        let sync: ICloudSync
        let root: URL
    }
    private var cleanup: [URL] = []
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("LeafCoverSync-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        cleanup.append(folder)
    }
    override func tearDown() async throws {
        for url in cleanup { try? FileManager.default.removeItem(at: url) }
    }

    /// The book file's own art, as metadata extraction reads it.
    private static let ownArt = UITestCoverSearchClient.draw(label: "OWN", size: CGSize(width: 400, height: 600), hue: 0.55)

    private func device(art: Bool = true) throws -> Device {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("LeafCoverDevice-\(UUID().uuidString)", isDirectory: true)
        cleanup.append(root)
        let library = LibraryStore(root: root, seedSamples: false, metadataLoader: { _, _ in
            BookMetadata(title: "Harbour Lights", author: "Mira Ellis", cover: art ? Self.ownArt : nil)
        })
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "LeafCoverTests.\(UUID().uuidString)"))
        defaults.set(true, forKey: ICloudSync.Keys.keepBooks)
        let sync = ICloudSync(library: library, defaults: defaults, stateDirectory: root.appendingPathComponent("SyncState"), folderOverride: folder)
        library.onSave = nil
        return Device(library: library, sync: sync, root: root)
    }

    /// An EPUB-named book, so the stand-in metadata loader gives it its own art.
    private func importBook(_ device: Device, name: String = "Harbour Lights.epub") async throws -> Book {
        let file = device.root.appendingPathComponent(name)
        try Data("Harbour Lights — \(name)".utf8).write(to: file)
        await device.library.importBooks([file])
        return try XCTUnwrap(device.library.books.last)
    }

    private func picture(_ label: String, width: Int = 1200, height: Int = 1800) -> Data {
        UITestCoverSearchClient.draw(label: label, size: CGSize(width: width, height: height), hue: 0.1)
    }

    private func cloudCovers(_ fingerprint: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("CustomCovers").path)) ?? [])
            .filter { $0.hasPrefix(fingerprint) }.sorted()
    }
    private func localCovers(_ device: Device) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: device.root.appendingPathComponent("CustomCovers").path)) ?? []).sorted()
    }

    // MARK: Preparing a picture

    func testAStoredCoverHasNoMetadataAndIsAtMost900PixelsTall() throws {
        // A camera photo with a location, sideways by its orientation tag.
        let source = picture("PHOTO", width: 3000, height: 2000)
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(try XCTUnwrap(CGImageSourceCreateWithData(source as CFData, nil)), 0, nil))
        let photo = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(photo, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 47.6, kCGImagePropertyGPSLatitudeRef: "N"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Leaf Camera"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "private note"],
        ] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))

        let stored = try CustomCoverFiles.prepare(photo as Data)
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(try XCTUnwrap(CGImageSourceCreateWithData(stored as CFData, nil)), 0, nil) as? [CFString: Any])
        XCTAssertEqual(properties[kCGImagePropertyPixelHeight] as? Int, 900, "Upright: the sideways photo is now portrait, 900 tall")
        XCTAssertEqual(properties[kCGImagePropertyPixelWidth] as? Int, 600)
        XCTAssertNil(properties[kCGImagePropertyGPSDictionary])
        XCTAssertNil((properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFMake])
        XCTAssertNil((properties[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifUserComment])
        XCTAssertFalse(String(decoding: stored, as: UTF8.self).contains("private note"))
        XCTAssertNotEqual(properties[kCGImagePropertyOrientation] as? Int, 6, "No orientation tag turns it again")

        // A small cover keeps its size.
        let small = try CustomCoverFiles.prepare(picture("SMALL", width: 420, height: 630))
        XCTAssertEqual(CustomCoverFiles.pixelSize(small), CGSize(width: 420, height: 630))
        XCTAssertThrowsError(try CustomCoverFiles.prepare(Data("not a picture".utf8)))
    }

    func testStoredNamesAreCheckedBeforeTheyBecomePaths() {
        let fingerprint = String(repeating: "ab", count: 32)
        let name = CustomCoverFiles.newName(fingerprint: fingerprint)
        XCTAssertTrue(CustomCoverFiles.isValid(name, fingerprint: fingerprint))
        XCTAssertEqual(CustomCoverFiles.fingerprint(of: name), fingerprint)
        XCTAssertFalse(CustomCoverFiles.isValid(fingerprint + "-../../library.jpg", fingerprint: fingerprint))
        XCTAssertFalse(CustomCoverFiles.isValid(String(repeating: "cd", count: 32) + "-0123456789abcdef.jpg", fingerprint: fingerprint))
    }

    // MARK: Choosing, restoring and removing

    func testAChosenCoverReplacesOnlyWhatShowsAndRestoreOriginalBringsBackTheFilesArt() async throws {
        let phone = try device()
        let book = try await importBook(phone)
        let fileBefore = try Data(contentsOf: try XCTUnwrap(phone.library.fileURL(book)))
        let original = try XCTUnwrap(phone.library.originalCoverURL(try XCTUnwrap(phone.library.book(book.id))))
        let originalBytes = try Data(contentsOf: original)
        XCTAssertTrue(phone.library.hasOriginalArt(try XCTUnwrap(phone.library.book(book.id))))

        try await phone.library.setCustomCover(book.id, image: picture("CHOSEN"), source: "Open Library")
        let chosen = try XCTUnwrap(phone.library.book(book.id))
        XCTAssertEqual(chosen.coverChoice?.source, "Open Library")
        XCTAssertEqual(phone.library.coverURL(chosen), phone.library.customCoverURL(chosen), "Every screen's cover is the chosen one")
        XCTAssertEqual(chosen.title, "Harbour Lights", "Choosing a cover never renames the book")
        XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(phone.library.fileURL(chosen))), fileBefore, "The book file is unchanged")
        XCTAssertEqual(try Data(contentsOf: original), originalBytes, "The file's own art is kept")

        // Replacing keeps one image per fingerprint.
        try await phone.library.setCustomCover(book.id, image: picture("AGAIN"), source: "Photos")
        XCTAssertEqual(localCovers(phone).count, 1)

        try phone.library.resetCover(book.id)
        let restored = try XCTUnwrap(phone.library.book(book.id))
        XCTAssertNil(restored.coverChoice?.image)
        XCTAssertNotNil(restored.coverChoice?.updatedAt, "The reset is dated, so sync carries it")
        XCTAssertEqual(phone.library.coverURL(restored), original)
        XCTAssertTrue(localCovers(phone).isEmpty)

        // The choice survives a relaunch.
        try await phone.library.setCustomCover(book.id, image: picture("KEPT"), source: "Photos")
        let relaunched = LibraryStore(root: phone.root, seedSamples: false, metadataLoader: { _, _ in BookMetadata() })
        let reloaded = try XCTUnwrap(relaunched.book(book.id))
        XCTAssertEqual(relaunched.coverURL(reloaded), relaunched.customCoverURL(reloaded))
    }

    func testRemoveCoverReturnsABookWithoutArtToThePlaceholder() async throws {
        let phone = try device(art: false)
        let book = try await importBook(phone)
        XCTAssertFalse(phone.library.hasArtwork(try XCTUnwrap(phone.library.book(book.id))))
        try await phone.library.setCustomCover(book.id, image: picture("CHOSEN"), source: "WeRead")
        XCTAssertTrue(phone.library.hasArtwork(try XCTUnwrap(phone.library.book(book.id))))
        XCTAssertFalse(phone.library.hasOriginalArt(try XCTUnwrap(phone.library.book(book.id))), "So the sheet offers Remove cover")
        try phone.library.resetCover(book.id)
        let removed = try XCTUnwrap(phone.library.book(book.id))
        XCTAssertNil(phone.library.coverURL(removed), "Leaf's title-and-author placeholder shows again")
    }

    func testAnUnreadablePictureKeepsThePriorCover() async throws {
        let phone = try device()
        let book = try await importBook(phone)
        try await phone.library.setCustomCover(book.id, image: picture("FIRST"), source: "Photos")
        let before = try XCTUnwrap(phone.library.book(book.id)).coverChoice
        do {
            try await phone.library.setCustomCover(book.id, image: Data("broken".utf8), source: "Photos")
            XCTFail("An unreadable picture is refused")
        } catch {}
        XCTAssertEqual(phone.library.book(book.id)?.coverChoice, before)
        XCTAssertEqual(localCovers(phone).count, 1)
    }

    func testALaterExtractionOfTheFilesArtKeepsTheChoice() async throws {
        let phone = try device()
        let book = try await importBook(phone)
        try await phone.library.setCustomCover(book.id, image: picture("CHOSEN"), source: "Photos")
        // The file's own art goes missing and the metadata is read again, as after an app update.
        let current = try XCTUnwrap(phone.library.book(book.id))
        try FileManager.default.removeItem(at: try XCTUnwrap(phone.library.originalCoverURL(current)))
        phone.library.update(book.id, { $0.metadataVersion = nil }, immediately: true)
        await phone.library.refreshMissingMetadata()
        let refreshed = try XCTUnwrap(phone.library.book(book.id))
        XCTAssertTrue(phone.library.hasOriginalArt(refreshed), "The file's art was read again")
        XCTAssertEqual(refreshed.coverChoice, current.coverChoice)
        XCTAssertEqual(phone.library.coverURL(refreshed), phone.library.customCoverURL(refreshed))
    }

    func testRemovingABookRemovesItsChosenCover() async throws {
        let phone = try device()
        let book = try await importBook(phone)
        try await phone.library.setCustomCover(book.id, image: picture("CHOSEN"), source: "Photos")
        phone.library.remove(book.id)
        XCTAssertTrue(localCovers(phone).isEmpty)
    }

    func testLibrariesFromEarlierVersionsAndBadChoicesStillLoad() throws {
        let fingerprint = String(repeating: "0", count: 64)
        let old = #"{"id":"6F1C0E0A-55B5-4B7B-9E5B-0C8A3B3F6A11","title":"Old","author":"A","fileName":"x.epub","format":"epub","fingerprint":"\#(fingerprint)","importedAt":0,"progress":0,"locator":"","isFavorite":false,"bookmarks":[]}"#
        XCTAssertNil(try JSONDecoder().decode(Book.self, from: Data(old.utf8)).coverChoice)
        let bad = old.dropLast() + #","coverChoice":{"image":5}}"#
        XCTAssertNil(try JSONDecoder().decode(Book.self, from: Data(bad.utf8)).coverChoice, "An unreadable choice is no choice")
    }

    // MARK: iCloud sync between two devices

    func testAChosenCoverAReplacementAndAResetReachTheOtherDevice() async throws {
        let phone = try device(), tablet = try device()
        let book = try await importBook(phone)
        await phone.sync.syncNow(); await tablet.sync.syncNow()
        let tabletBook = try XCTUnwrap(tablet.library.books.first)

        try await phone.library.setCustomCover(book.id, image: picture("PHONE"), source: "Douban")
        await phone.sync.syncNow(); await tablet.sync.syncNow()
        let name = try XCTUnwrap(phone.library.book(book.id)?.coverChoice?.image)
        XCTAssertEqual(cloudCovers(book.fingerprint), [name], "The chosen image is in iCloud Drive under its versioned name")
        let arrived = try XCTUnwrap(tablet.library.book(tabletBook.id))
        XCTAssertEqual(arrived.coverChoice?.image, name)
        XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(tablet.library.coverURL(arrived))),
                       try Data(contentsOf: try XCTUnwrap(phone.library.customCoverURL(try XCTUnwrap(phone.library.book(book.id))))))

        // The tablet replaces it; the old image leaves both devices and iCloud.
        try await Task.sleep(for: .milliseconds(20))
        try await tablet.library.setCustomCover(tabletBook.id, image: picture("TABLET"), source: "Photos")
        await tablet.sync.syncNow(); await phone.sync.syncNow()
        let replacement = try XCTUnwrap(tablet.library.book(tabletBook.id)?.coverChoice?.image)
        XCTAssertEqual(phone.library.book(book.id)?.coverChoice?.image, replacement)
        XCTAssertEqual(phone.library.book(book.id)?.coverChoice?.source, "Photos")
        XCTAssertEqual(localCovers(phone), [replacement])
        XCTAssertEqual(cloudCovers(book.fingerprint), [replacement])

        // The phone restores the original; the tablet follows.
        try await Task.sleep(for: .milliseconds(20))
        try phone.library.resetCover(book.id)
        await phone.sync.syncNow(); await tablet.sync.syncNow()
        let reset = try XCTUnwrap(tablet.library.book(tabletBook.id))
        XCTAssertNil(reset.coverChoice?.image)
        XCTAssertEqual(tablet.library.coverURL(reset), tablet.library.originalCoverURL(reset))
        XCTAssertTrue(localCovers(tablet).isEmpty)
        XCTAssertTrue(cloudCovers(book.fingerprint).isEmpty)
    }

    func testTheLatestCoverEditWins() async throws {
        let phone = try device(), tablet = try device()
        let book = try await importBook(phone)
        await phone.sync.syncNow(); await tablet.sync.syncNow()
        let tabletBook = try XCTUnwrap(tablet.library.books.first)
        try await phone.library.setCustomCover(book.id, image: picture("EARLIER"), source: "Douban")
        try await Task.sleep(for: .milliseconds(20))
        try await tablet.library.setCustomCover(tabletBook.id, image: picture("LATER"), source: "WeRead")
        // The earlier edit syncs last, and still loses.
        await tablet.sync.syncNow(); await phone.sync.syncNow(); await tablet.sync.syncNow()
        let later = try XCTUnwrap(tablet.library.book(tabletBook.id)?.coverChoice)
        XCTAssertEqual(later.source, "WeRead")
        XCTAssertEqual(phone.library.book(book.id)?.coverChoice, later)
        XCTAssertEqual(cloudCovers(book.fingerprint), [try XCTUnwrap(later.image)])
    }

    func testAMissingImageIsFetchedOnALaterPass() async throws {
        let phone = try device(), tablet = try device()
        let book = try await importBook(phone)
        try await phone.library.setCustomCover(book.id, image: picture("CHOSEN"), source: "Photos")
        await phone.sync.syncNow()
        // The upload has not reached iCloud Drive yet when the tablet syncs.
        let name = try XCTUnwrap(phone.library.book(book.id)?.coverChoice?.image)
        try FileManager.default.removeItem(at: folder.appendingPathComponent("CustomCovers/\(name)"))
        await tablet.sync.syncNow()
        let waiting = try XCTUnwrap(tablet.library.books.first)
        XCTAssertEqual(waiting.coverChoice?.image, name)
        XCTAssertNil(tablet.library.customCoverURL(waiting), "Until the image arrives the book shows its own art")
        XCTAssertEqual(tablet.library.coverURL(waiting), tablet.library.originalCoverURL(waiting))

        await phone.sync.syncNow(); await tablet.sync.syncNow()
        XCTAssertNotNil(tablet.library.customCoverURL(try XCTUnwrap(tablet.library.books.first)), "The image arrives on the next pass")
    }

    func testDeletingABookRemovesItsChosenCoverFromICloud() async throws {
        let phone = try device(), tablet = try device()
        let book = try await importBook(phone)
        try await phone.library.setCustomCover(book.id, image: picture("CHOSEN"), source: "Photos")
        await phone.sync.syncNow(); await tablet.sync.syncNow()
        XCTAssertEqual(localCovers(tablet).count, 1)
        phone.library.remove(book.id)
        await phone.sync.syncNow(); await tablet.sync.syncNow()
        XCTAssertTrue(cloudCovers(book.fingerprint).isEmpty)
        XCTAssertTrue(tablet.library.books.isEmpty)
        XCTAssertTrue(localCovers(tablet).isEmpty)
    }

    func testAnOlderLeafKeepsItsCoverAndCannotEraseTheChoice() async throws {
        let phone = try device()
        let book = try await importBook(phone)
        try await phone.library.setCustomCover(book.id, image: picture("CHOSEN"), source: "Photos")
        await phone.sync.syncNow()
        let current = try XCTUnwrap(phone.library.book(book.id))
        // The one-time cover copy older versions read is still the file's own art.
        let ownCopy = folder.appendingPathComponent("Covers/\(book.fingerprint).png")
        XCTAssertEqual(try Data(contentsOf: ownCopy), try Data(contentsOf: try XCTUnwrap(phone.library.originalCoverURL(current))))

        // An older Leaf rewrites the record without the field it does not know.
        let record = folder.appendingPathComponent("Library/\(book.fingerprint).json")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: record)) as? [String: Any])
        XCTAssertNotNil(json["coverChoice"])
        json.removeValue(forKey: "coverChoice")
        try JSONSerialization.data(withJSONObject: json).write(to: record)
        XCTAssertNoThrow(try JSONDecoder().decode(SyncedBook.self, from: Data(contentsOf: record)))

        // A new device that reads that record deletes nothing; the phone writes its choice back.
        let tablet = try device()
        await tablet.sync.syncNow()
        XCTAssertEqual(cloudCovers(book.fingerprint), [try XCTUnwrap(current.coverChoice?.image)])
        await phone.sync.syncNow(); await tablet.sync.syncNow()
        XCTAssertEqual(phone.library.book(book.id)?.coverChoice, current.coverChoice)
        let tabletBook = try XCTUnwrap(tablet.library.books.first)
        XCTAssertEqual(tabletBook.coverChoice, current.coverChoice)
        XCTAssertNotNil(tablet.library.customCoverURL(tabletBook))
    }
}
