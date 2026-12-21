import SwiftUI
import UIKit

@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var books: [Book] = []
    @Published var notice: LibraryNotice?
    @Published private(set) var isImporting = false
    @Published private(set) var importCount = 0
    private(set) var disk: LibraryDisk?
    private var canSave = false
    /// False when the library file is there but could not be read: `books` is empty then, and
    /// says nothing about which books the reader has.
    var isLoaded: Bool { canSave }
    /// This start made a new library, because there was none on the device.
    private(set) var isNew = false
    private var saveTask: Task<Void, Never>?
    private let metadataLoader: (Book, URL) async throws -> BookMetadata
    private var metadataTasks: [UUID: Task<Void, Never>] = [:]
    /// Called after the library is saved, so iCloud sync can follow local changes.
    var onSave: (() -> Void)?
    /// Where I read: told about reading activity by the open book, and about highlights made and removed.
    var places: ReadingPlaceCapture?
    /// Today's portion: a finish ends a book's plan, Read again clears it, removing the book removes it.
    var portions: ReadingPortionStore?
    /// Reading statistics: the open book reports reading and listening to it; finishes are logged through it.
    var clock: ReadingClock?
    /// Set reading goal: finishes and their corrections are written to the counted-books list as they happen.
    var goals: (any ReadingGoalWriting)?
    /// Every page turn, scroll or spoken passage, before the 20 s guard on the last-read time.
    var onReading: ((Date) -> Void)?

    init(root: URL? = nil, seedSamples: Bool = true,
         metadataLoader: @escaping (Book, URL) async throws -> BookMetadata = { book, url in try await BookMetadataLoader.load(book, from: url) }) {
        self.metadataLoader = metadataLoader
        do {
            let storage = try LibraryDisk(root: root)
            disk = storage
            if let existing = try storage.load() {
                books = existing
                canSave = true
                // Once per library: Finished becomes a status and partly read books get a last-read time.
                let marker = storage.root.appendingPathComponent(".continue-reading-v1")
                if !FileManager.default.fileExists(atPath: marker.path) {
                    let migrated = Self.migratedForContinueReading(existing)
                    if migrated != existing, (try? storage.save(migrated)) != nil { books = migrated }
                    try? Data().write(to: marker)
                }
            } else {
                canSave = true; isNew = true
                if seedSamples { try installSamples(storage) }
                try storage.save(books)
                try? Data().write(to: storage.root.appendingPathComponent(".continue-reading-v1"))
            }
        } catch {
            notice = LibraryNotice(title: "Library could not be loaded", message: "Your existing files have been kept. \(error.localizedDescription)")
        }
    }

    func book(_ id: UUID) -> Book? { books.first { $0.id == id } }
    func fileURL(_ book: Book) -> URL? { disk?.fileURL(book) }
    /// The cover every screen shows: the reader's chosen cover once its image is on this
    /// device, otherwise the art read out of the book file.
    func coverURL(_ book: Book) -> URL? { customCoverURL(book) ?? originalCoverURL(book) }
    /// The art read out of the book file, which a chosen cover never replaces.
    func originalCoverURL(_ book: Book) -> URL? { book.coverFileName.flatMap { disk?.coversDirectory.appendingPathComponent($0) } }
    func voiceNoteURL(_ note: VoiceNote) -> URL? { disk.map { VoiceNoteFiles(directory: $0.voiceNotesDirectory).url(for: note) } }
    /// A synced book can be listed before its file has been downloaded to this device.
    func isDownloaded(_ book: Book) -> Bool { fileURL(book).map { FileManager.default.fileExists(atPath: $0.path) } ?? false }

    func importBooks(_ urls: [URL]) async {
        guard !isImporting, canSave, let disk else {
            if !canSave { notice = LibraryNotice(title: "Library unavailable", message: "Restart the app to try loading your library again.") }
            return
        }
        isImporting = true
        importCount = 0
        var failures: [String] = []
        for url in urls {
            let existing = Set(books.map(\.fingerprint))
            do {
                let imported = try await Task.detached(priority: .userInitiated) { try disk.prepareImport(url, existing: existing) }.value
                try await commit(imported, on: disk)
                importCount += 1
            } catch { failures.append("\(url.lastPathComponent): \(error.localizedDescription)") }
        }
        isImporting = false
        if !failures.isEmpty {
            notice = LibraryNotice(title: importCount > 0 ? "Imported \(importCount) book\(importCount == 1 ? "" : "s")" : "Could not import", message: failures.joined(separator: "\n\n"))
        }
    }

    func importCatalogBook(_ source: URL, catalogID: String, title: String, author: String) async throws -> Book {
        if let existing = books.first(where: { $0.catalogSource == catalogID }) { return existing }
        guard !isImporting else { throw ZLibraryError.busy }
        guard canSave, let disk else { throw LibraryError.unavailable }
        isImporting = true; importCount = 0
        defer { isImporting = false }
        let existing = Set(books.map(\.fingerprint))
        let imported: Book
        do {
            imported = try await Task.detached(priority: .userInitiated) { try disk.prepareImport(source, existing: existing) }.value
        } catch LibraryError.duplicate {
            let fingerprint = try await Task.detached(priority: .userInitiated) { try LibraryDisk.fingerprint(source) }.value
            guard let book = books.first(where: { $0.fingerprint == fingerprint }) else { throw LibraryError.duplicate }
            // A book previously added from Files keeps its position, bookmarks, and chat fingerprint.
            var updated = books; let index = updated.firstIndex(where: { $0.id == book.id })!
            updated[index].catalogSource = catalogID
            try disk.save(updated); books = updated
            return updated[index]
        }
        var book = imported
        book.catalogSource = catalogID
        if !title.isEmpty { book.title = title }
        if !author.isEmpty { book.author = author }
        try await commit(book, on: disk)
        importCount = 1
        return self.book(book.id) ?? book
    }

    /// Publishes a prepared import only after the manifest holds it; a failed
    /// manifest write removes the copied files again. Metadata loads afterwards.
    private func commit(_ book: Book, on disk: LibraryDisk) async throws {
        do { try disk.save(books + [book]); books.append(book) }
        catch { try? disk.removeFiles(book); throw error }
        await refreshMetadata(book.id)
    }

    func refreshMissingMetadata() async {
        guard canSave else { return }
        for book in books where needsMetadata(book) { await refreshMetadata(book.id) }
    }

    private func needsMetadata(_ book: Book) -> Bool {
        guard book.format.hasLibraryArtwork else { return false }
        if let url = originalCoverURL(book), FileManager.default.fileExists(atPath: url.path) { return false }
        return book.metadataVersion != BookMetadataLoader.version || book.coverFileName != nil
    }

    private func refreshMetadata(_ id: UUID) async {
        if let pending = metadataTasks[id] { await pending.value; return }
        guard let book = book(id), needsMetadata(book), let url = fileURL(book) else { return }
        let loader = metadataLoader
        let task = Task { [weak self] in
            do {
                let metadata = try await loader(book, url)
                guard !Task.isCancelled, let self, self.book(id)?.fingerprint == book.fingerprint else { return }
                self.setMetadata(id, title: metadata.title, author: metadata.author, cover: metadata.cover)
                self.update(id, { $0.metadataVersion = BookMetadataLoader.version }, immediately: true)
            } catch { /* Keep the imported book and its placeholder if metadata is unavailable. */ }
        }
        metadataTasks[id] = task
        await task.value
        metadataTasks[id] = nil
    }

    private func installSamples(_ disk: LibraryDisk) throws {
        let samples: [(String, String, String)] = [
            ("The Art of Noticing.epub", "The Art of Noticing", "Leaf Editions"),
            ("A Short History of Stars.fb2", "A Short History of Stars", "Mira Ellis"),
            ("Notes from the Coast.pdf", "Notes from the Coast", "Rowan Hale"),
            ("A Field Guide to Slow Days.txt", "A Field Guide to Slow Days", "Leaf Editions")
        ]
        for (file, title, author) in samples {
            guard let url = Bundle.main.url(forResource: file, withExtension: nil, subdirectory: "Samples") else { continue }
            var book = try disk.prepareImport(url, existing: Set(books.map(\.fingerprint)))
            book.title = title
            book.author = author
            books.append(book)
        }
        #if DEBUG
        if let encoded = UITesting.value(.contentsBook), let data = Data(base64Encoded: encoded) {
            let defaultFormat: BookFormat = data.starts(with: "%PDF-".utf8) ? .pdf : .epub
            let format = UITesting.value(.contentsFormat).flatMap(BookFormat.init(rawValue:)) ?? defaultFormat
            let isPDF = format == .pdf
            let fixture = disk.root.appendingPathComponent("Contents Location.\(format.rawValue)")
            try data.write(to: fixture)
            defer { try? FileManager.default.removeItem(at: fixture) }
            var book = try disk.prepareImport(fixture, existing: Set(books.map(\.fingerprint)))
            book.title = "Contents Location"
            // The usual fixture opens deep in a long book; a case can ask for another place.
            let start = UITesting.value(.contentsLocator)
            book.locator = start ?? (isPDF ? PDFLocator.page(0) : "section:23")
            book.progress = start == nil && !isPDF ? 0.65 : 0
            books.append(book)
        }
        if let count = UITesting.value(.shelfBooks).flatMap(Int.init) {
            books = try UITestShelfFixture.books(books, count: count, disk: disk)
        }
        if let count = UITesting.value(.libraryBooks).flatMap(Int.init) {
            books = try UITestShelfFixture.library(books, count: count, disk: disk)
        }
        if UITesting.flag(.placesFixture) { books = try UITestPlacesFixture.books(books, disk: disk) }
        if UITesting.flag(.journeyFixture) { books = try UITestJourneyFixture.books(books, disk: disk) }
        if UITestGoalFixture.fixture != nil { books = try UITestGoalFixture.books(books, disk: disk) }
        if UITesting.flag(.coverFixture) {
            let fixture = disk.root.appendingPathComponent("城南旧事.txt")
            try Data("城南旧事\n\n惠安馆\n\n我常常想，那时候的北京城南，冬阳底下的骆驼队走过来，伴着叮当的铃声。\n".utf8).write(to: fixture)
            defer { try? FileManager.default.removeItem(at: fixture) }
            books.append(try disk.prepareImport(fixture, existing: Set(books.map(\.fingerprint))))
        }
        #endif
    }

    func update(_ id: UUID, _ change: (inout Book) -> Void, immediately: Bool = false) {
        guard canSave, let index = books.firstIndex(where: { $0.id == id }) else { return }
        change(&books[index])
        if immediately { flush() } else { scheduleSave() }
    }
    func open(_ id: UUID) { update(id, { $0.lastOpenedAt = Date() }, immediately: true) }
    func setPosition(_ id: UUID, locator: String, fraction: Double) {
        update(id) { book in
            book.locator = locator
            book.progress = min(1, max(0, fraction.isFinite ? fraction : 0))
            book.positionUpdatedAt = Date()
        }
    }
    /// Records, or with nil forgets, the book's last ordinary reading stop.
    func setReadingMarker(_ id: UUID, _ marker: ReadingMarker?) {
        guard book(id)?.readingMarker != marker else { return }
        update(id) { $0.readingMarker = marker }
    }
    func setMetadata(_ id: UUID, title: String?, author: String?, cover: Data?) {
        update(id) { book in
            if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { book.title = title }
            if let author, !author.isEmpty { book.author = author }
            if let cover, cover.count < 8 * 1024 * 1024, let image = UIImage(data: cover), let png = image.pngData(), let disk {
                let name = id.uuidString + ".png"
                do {
                    try png.write(to: disk.coversDirectory.appendingPathComponent(name), options: .atomic)
                    book.coverFileName = name
                } catch { /* A missing cover must not interrupt reading. */ }
            }
        }
    }
    func setVerdict(_ id: UUID, text: String, passageID: UUID?) {
        let text = String(text.prefix(BookVerdict.textLimit))
        guard let book = book(id), book.verdict?.text != text || book.verdict?.passageID != passageID else { return }
        // A verdict that was never written stays absent; clearing a written one is kept, so sync carries it.
        if book.verdict == nil, BookVerdict(text: text, passageID: passageID, updatedAt: Date()).isEmpty { return }
        update(id, { $0.verdict = BookVerdict(text: text, passageID: passageID, updatedAt: Date()) }, immediately: true)
    }
    func toggleFavorite(_ id: UUID) { update(id, { $0.isFavorite.toggle(); $0.favoriteUpdatedAt = Date() }, immediately: true) }
    func toggleBookmark(_ id: UUID, locator: String, fraction: Double, label: String) {
        guard !locator.isEmpty else { return }
        update(id, { book in
            if let index = book.bookmarks.firstIndex(where: { $0.locator == locator }) { book.bookmarks.remove(at: index) }
            else { book.bookmarks.append(BookBookmark(label: label, locator: locator, fraction: fraction)) }
        }, immediately: true)
    }
    func removeBookmark(_ bookID: UUID, bookmarkID: UUID) {
        update(bookID, { $0.bookmarks.removeAll { $0.id == bookmarkID } }, immediately: true)
    }
    func saveAnnotation(_ annotation: BookAnnotation, bookID: UUID) throws {
        guard annotation.note.count <= 20_000 else { throw BookAnnotationError.noteTooLong }
        guard annotation.valid else { throw BookAnnotationError.selection }
        guard let book = book(bookID), (book.format == .pdf) == !annotation.pdfRanges.isEmpty else { throw BookAnnotationError.selection }
        var annotation = annotation
        let existing = book.annotations.first(where: { $0.id == annotation.id || $0.locator == annotation.locator && $0.pdfRanges == annotation.pdfRanges })
        if let existing { annotation = annotation.mergingEdits(from: existing) }
        guard annotation.valid else { throw BookAnnotationError.selection }
        // A clip the note already names was checked when it was added. Its audio may be missing here,
        // which must not stop an edit of the words or the colour.
        if let voice = annotation.voiceNote, voice != existing?.voiceNote {
            guard let url = voiceNoteURL(voice) else { throw VoiceNoteError.missingAudio }
            try VoiceNoteFiles.verify(url, note: voice)
        }
        var created = false
        try changeAnnotations(bookID) { annotations in
            if let index = annotations.firstIndex(where: { $0.id == annotation.id }) { annotations[index] = annotation.mergingVoiceNote(from: annotations[index]) }
            else if let index = annotations.firstIndex(where: { $0.locator == annotation.locator && $0.pdfRanges == annotation.pdfRanges }) {
                var replacement = annotation
                replacement.id = annotations[index].id; replacement.createdAt = annotations[index].createdAt
                annotations[index] = replacement.mergingVoiceNote(from: annotations[index])
            }
            else { annotations.append(annotation); created = true }
        }
        // Where I read links a highlight to the visit under way only when it is made, here.
        if created { places?.highlightCreated(annotation.id, edition: book.fingerprint, fraction: annotation.fraction) }
    }
    /// Copy/validate audio off the main actor, then commit its reference together
    /// with the text/highlight. A failed manifest write keeps the prior clip.
    func saveAnnotation(_ annotation: BookAnnotation, bookID: UUID, voiceDraft: URL?) async throws {
        guard let voiceDraft else { try saveAnnotation(annotation, bookID: bookID); return }
        guard canSave, book(bookID) != nil, let disk, let voice = annotation.voiceNote, annotation.valid else { throw BookAnnotationError.unavailable }
        let files = VoiceNoteFiles(directory: disk.voiceNotesDirectory)
        let created = try await Task.detached(priority: .userInitiated) { try files.store(voiceDraft, note: voice) }.value
        do {
            try saveAnnotation(annotation, bookID: bookID)
            if created && !books.contains(where: { $0.annotations.contains { $0.voiceNote?.id == voice.id } }) { files.remove(voice) }
        }
        catch {
            if created && !books.contains(where: { $0.annotations.contains { $0.voiceNote?.id == voice.id } }) { files.remove(voice) }
            throw error
        }
    }
    func removeAnnotation(_ annotationID: UUID, bookID: UUID) throws {
        try changeAnnotations(bookID) { $0.removeAll { $0.id == annotationID } }
        places?.highlightRemoved(annotationID)
    }
    private func changeAnnotations(_ bookID: UUID, change: (inout [BookAnnotation]) -> Void) throws {
        guard canSave, let disk, let index = books.firstIndex(where: { $0.id == bookID }) else { throw BookAnnotationError.unavailable }
        let previousVoiceNotes = books[index].annotations.compactMap(\.voiceNote)
        var updated = books
        change(&updated[index].annotations)
        // Publish only after an atomic disk write succeeds, including pending reading progress.
        try disk.save(updated)
        books = updated
        removeUnreferencedVoiceNotes(from: previousVoiceNotes)
        onSave?()
    }
    /// Changes one book and saves the library at once. Nothing changes when the save fails.
    func saveChange(_ id: UUID, _ change: (inout Book) -> Void) throws {
        guard canSave, let disk, let index = books.firstIndex(where: { $0.id == id }) else { throw LibraryError.unavailable }
        var updated = books
        change(&updated[index])
        try disk.save(updated)
        books = updated
        onSave?()
    }
    func remove(_ id: UUID) {
        guard canSave, let disk, let book = book(id) else { return }
        let remaining = books.filter { $0.id != id }
        do {
            try disk.save(remaining)
            books = remaining
            removeUnreferencedVoiceNotes(from: book.annotations.compactMap(\.voiceNote))
            metadataTasks.removeValue(forKey: id)?.cancel()
            portions?.bookRemoved(book.fingerprint)
            onSave?()
            try disk.removeFiles(book, lastCopy: isLastCopy(book))
        } catch { notice = LibraryNotice(title: "Could not remove book", message: error.localizedDescription) }
    }
    /// Replaces the library with the result of an iCloud merge. Books that were
    /// removed on another device lose their local files; new ones are listed
    /// before their files are downloaded. False when the result could not be saved; the
    /// library is then as it was.
    @discardableResult func adoptSynced(_ updated: [Book]) -> Bool {
        guard canSave, let disk else { return false }
        guard updated != books else { return true }
        saveTask?.cancel()
        let removed = books.filter { old in !updated.contains { $0.id == old.id } }
        let previousVoiceNotes = books.flatMap { $0.annotations.compactMap(\.voiceNote) }
        do {
            try disk.save(updated)
            books = updated
            removeUnreferencedVoiceNotes(from: previousVoiceNotes)
            for book in removed { metadataTasks.removeValue(forKey: book.id)?.cancel(); try? disk.removeFiles(book, lastCopy: isLastCopy(book)) }
            removeUnusedCustomCovers()
            return true
        } catch { notice = LibraryNotice(title: "iCloud changes could not be saved", message: error.localizedDescription); return false }
    }
    /// Closing a book that was removed on another device while it was open here saves its
    /// listening position, and can save prepared text, once more; they go with the book.
    func forgetReadingFiles(ofRemoved book: Book) {
        guard canSave, let disk, self.book(book.id) == nil else { return }
        disk.removeReadingFiles(book, lastCopy: isLastCopy(book))
    }
    private func isLastCopy(_ removed: Book) -> Bool { !books.contains { $0.fingerprint == removed.fingerprint } }
    private func removeUnreferencedVoiceNotes(from previous: [VoiceNote]) {
        removeUnreferencedVoiceNoteFiles(Set(previous.map(\.id)))
    }
    /// Explicit sync tombstones also clean up an old download that finished
    /// after its annotation was removed. Never collect unknown/in-flight media
    /// or a clip still referenced by this device's latest edits.
    func removeUnreferencedVoiceNoteFiles(_ ids: Set<UUID>) {
        guard canSave, let disk else { return }
        let references = Set(books.flatMap { $0.annotations.compactMap { $0.voiceNote?.id } })
        for id in ids.subtracting(references) {
            try? FileManager.default.removeItem(at: disk.voiceNotesDirectory.appendingPathComponent(id.uuidString.lowercased() + ".m4a"))
        }
    }
    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }
    func flush(notifyObservers: Bool = true) {
        saveTask?.cancel()
        guard canSave, let disk else { return }
        do { try disk.save(books); if notifyObservers { onSave?() } }
        catch { notice = LibraryNotice(title: "Reading position could not be saved", message: error.localizedDescription) }
    }
}
