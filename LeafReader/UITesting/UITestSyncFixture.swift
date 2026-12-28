#if DEBUG
import Foundation
import UIKit

/// A sync folder that another device has already filled: one sample book with
/// a reading position and a note, and its file waiting in Books/. UI tests use
/// it to check how a new device lists and downloads a synced library.
enum UITestSyncFixture {
    static func seed(next root: URL) -> URL? {
        let folder = SyncFolder(root: root.deletingLastPathComponent().appendingPathComponent(root.lastPathComponent + "-iCloud", isDirectory: true))
        guard let source = Bundle.main.url(forResource: "A Field Guide to Slow Days.txt", withExtension: nil, subdirectory: "Samples"),
              let fingerprint = try? LibraryDisk.fingerprint(source) else { return nil }
        do {
            try folder.prepare()
            var book = Book(id: UUID(), title: "A Field Guide to Slow Days", author: "Leaf Editions",
                            fileName: "", format: .txt, fingerprint: fingerprint)
            book.lastOpenedAt = Date(); book.progress = 0.4; book.positionUpdatedAt = Date()
            let destination = folder.books.appendingPathComponent(fingerprint + ".txt")
            if !FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.copyItem(at: source, to: destination) }
            if UITesting.flag(.seriesFixture) || UITesting.flag(.libraryGridFixture) {
                try seedSeries(after: &book, in: folder)
            }
            if UITesting.flag(.syncCover) {
                // Chosen on the other device: the record names a versioned image in CustomCovers/.
                let name = fingerprint + "-0123456789abcdef.jpg"
                let image = try CustomCoverFiles.prepare(UITestCoverSearchClient.draw(label: "SYNCED\nfrom Photos", size: CGSize(width: 800, height: 1200), hue: 0.92))
                try image.write(to: folder.customCovers.appendingPathComponent(name))
                book.coverChoice = BookCoverChoice(image: name, source: "Photos", updatedAt: Date(timeIntervalSince1970: 1_700_000_000))
            }
            if UITesting.flag(.syncMissingRecording) { try seedMissingRecording(on: &book, in: folder) }
            try JSONEncoder().encode(SyncedBook(book)).write(to: folder.library.appendingPathComponent(fingerprint + ".json"))
            if UITesting.flag(.savedSearchFixture) { try seedSavedSearch(in: folder) }
            if UITesting.flag(.syncOtherDevice) { imitateOtherDevice(in: folder) }
            UITestPortionFixture.seedOtherDevice(in: folder)
            UITestGoalFixture.seedOtherDevice(in: folder)
            return folder.root
        } catch { return nil }
    }

    /// One note of the sample names a recording that no device left in the folder. Two more books,
    /// an EPUB and a PDF, wait in iCloud Drive.
    private static func seedMissingRecording(on book: inout Book, in folder: SyncFolder) throws {
        let made = Date(timeIntervalSince1970: 1_700_000_000)
        var note = BookAnnotation(text: "A slow day begins before you notice it.", locator: "epubcfi(/6/2!/4/4)", chapter: "Morning", fraction: 0.1)
        note.note = "Ask about this one"; note.createdAt = made; note.updatedAt = made; note.contentUpdatedAt = made
        note.voiceNote = VoiceNote(id: UUID(uuidString: "A0D10000-0000-4000-8000-000000000001")!, duration: 12, byteCount: 48_000,
                                   sha256: String(repeating: "a", count: 64))
        note.voiceNoteUpdatedAt = made
        book.annotations = [note]
        for (title, format) in [("The Art of Noticing", BookFormat.epub), ("Notes from the Coast", .pdf)] {
            guard let source = Bundle.main.url(forResource: "\(title).\(format.rawValue)", withExtension: nil, subdirectory: "Samples") else { continue }
            let fingerprint = try LibraryDisk.fingerprint(source)
            let file = folder.books.appendingPathComponent("\(fingerprint).\(format.rawValue)")
            if !FileManager.default.fileExists(atPath: file.path) { try FileManager.default.copyItem(at: source, to: file) }
            let other = Book(id: UUID(), title: title, author: "Leaf Editions", fileName: "", format: format, fingerprint: fingerprint, importedAt: made)
            try JSONEncoder().encode(SyncedBook(other)).write(to: folder.library.appendingPathComponent(fingerprint + ".json"))
        }
    }

    /// The sample is volume 1 of a series whose volume 2 waits in iCloud Drive, not yet downloaded.
    private static func seedSeries(after book: inout Book, in folder: SyncFolder) throws {
        let series = UUID(uuidString: "5E81E5F1-0000-4000-8000-000000000001")!, stamp = Date(timeIntervalSince1970: 1_700_000_000)
        book.series = BookSeries(id: series, name: "Slow Days", position: 1); book.seriesUpdatedAt = stamp
        let source = folder.root.appendingPathComponent("slow-days-two.txt")
        try Data("A Second Field Guide\n\nThe second volume begins where the first one ended, on a slow afternoon.\n".utf8).write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }
        let fingerprint = try LibraryDisk.fingerprint(source)
        let file = folder.books.appendingPathComponent(fingerprint + ".txt")
        if !FileManager.default.fileExists(atPath: file.path) { try FileManager.default.copyItem(at: source, to: file) }
        var second = Book(id: UUID(), title: "A Second Field Guide", author: "Leaf Editions", fileName: "", format: .txt, fingerprint: fingerprint)
        second.series = BookSeries(id: series, name: "Slow Days", position: 2); second.seriesUpdatedAt = stamp
        if UITesting.flag(.libraryGridFixture) {
            let chinese = Locale.preferredLanguages.first?.hasPrefix("zh") == true
            second.title = chinese ? "城南旧事" : "Evening Light"
            second.author = chinese ? "林海音" : "Leaf Editions"
            second.lastOpenedAt = Date(timeIntervalSinceNow: -300)
            second.finishedAt = second.lastOpenedAt
            second.finishedUpdatedAt = second.lastOpenedAt
        }
        try JSONEncoder().encode(SyncedBook(second)).write(to: folder.library.appendingPathComponent(fingerprint + ".json"))
    }

    private static func seedSavedSearch(in folder: SyncFolder) throws {
        guard let epub = Bundle.main.url(forResource: "The Art of Noticing", withExtension: "epub", subdirectory: "Samples"),
              let pdf = Bundle.main.url(forResource: "Notes from the Coast", withExtension: "pdf", subdirectory: "Samples") else { return }
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        // Keep IDs stable when the test relaunches and switches Dynamic Type.
        let epubNote = BookAnnotation(id: UUID(uuidString: "B6E67B66-18F1-4389-944A-D96FA8566651")!,
                                      text: "A familiar street contains more than memory allows.", locator: "epubcfi(/6/4!/4/4/1:0)",
                                      chapter: "The ordinary world", fraction: 0.25,
                                      note: "A quiet observation to revisit. 海洋", createdAt: old)
        let pdfNote = BookAnnotation(id: UUID(uuidString: "44384042-C834-4CE5-863F-8C0729CB3B9A")!,
                                     text: "Before the town", locator: "pdf:1", chapter: "", fraction: 0.25,
                                     pdfRanges: [.init(page: 1, location: 0, length: 15)], createdAt: old)
        let source = folder.root.appendingPathComponent("saved-search-book.txt")
        try Data("Harbour Almanac\n\nA familiar street ends at a quiet harbour.\n".utf8).write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }
        let cloudNote = BookAnnotation(id: UUID(uuidString: "DA6A8BED-5989-4CE0-A663-A761ABB7DC8C")!,
                                       text: "A familiar street ends at a quiet harbour.", locator: "epubcfi(/6/2!/4/4/1:0)",
                                       chapter: "Harbour Almanac", fraction: 0, createdAt: old)
        let cloudFingerprint = try LibraryDisk.fingerprint(source)
        let cloudFile = folder.books.appendingPathComponent(cloudFingerprint + ".txt")
        if !FileManager.default.fileExists(atPath: cloudFile.path) { try FileManager.default.copyItem(at: source, to: cloudFile) }

        let books = [
            Book(id: UUID(), title: "The Art of Noticing", author: "Leaf Editions", fileName: "", format: .epub,
                 fingerprint: try LibraryDisk.fingerprint(epub), annotations: [epubNote]),
            Book(id: UUID(), title: "Notes from the Coast", author: "Rowan Hale", fileName: "", format: .pdf,
                 fingerprint: try LibraryDisk.fingerprint(pdf), annotations: [pdfNote]),
            Book(id: UUID(), title: "Harbour Almanac", author: "Leaf Editions", fileName: "", format: .txt,
                 fingerprint: cloudFingerprint, annotations: [cloudNote]),
        ]
        for book in books {
            try JSONEncoder().encode(SyncedBook(book)).write(to: folder.library.appendingPathComponent(book.fingerprint + ".json"))
        }
        var configuration = ChatConfiguration()
        configuration.provider = .anthropic
        configuration.sharePage = false
        UITesting.defaults.set(try JSONEncoder().encode(configuration), forKey: "ai.configuration")
    }

    /// Each time the app leaves the foreground, another device changes shared
    /// settings in the folder: first the AI model, then the model again together
    /// with the quick prompts. The sync on return brings them into the open app.
    private static func imitateOtherDevice(in folder: SyncFolder) {
        otherDevice = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            otherDeviceEdits += 1
            var configuration = ChatConfiguration()
            configuration.provider = .anthropic
            configuration.profile.model = otherDeviceEdits == 1 ? "claude-haiku-4-5" : "claude-opus-5-5"
            do {
                var stored = ["ai.configuration": try JSONEncoder().encode(configuration)]
                if otherDeviceEdits > 1 {
                    let prompts = ChatQuickPrompt.defaults + [ChatQuickPrompt(title: "Words", prompt: "List the hard words.")]
                    stored["chat.quickPrompts"] = try JSONEncoder().encode(prompts)
                }
                var settings = SyncedSettings()
                for (key, value) in stored {
                    // The same wrapping the app gives a stored value.
                    let data = try PropertyListSerialization.data(fromPropertyList: [value], format: .binary, options: 0)
                    settings.values[key] = .init(data: data, updatedAt: Date())
                }
                try JSONEncoder().encode(settings).write(to: folder.settings, options: .atomic)
            } catch {}
        }
    }
    private static var otherDeviceEdits = 0
    private static var otherDevice: NSObjectProtocol?
}
#endif
