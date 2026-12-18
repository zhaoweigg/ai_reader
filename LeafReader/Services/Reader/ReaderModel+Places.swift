import Foundation
import PDFKit

// Where I read: what the open book tells capture. Only ordinary reading and actual
// speech are reported as activity; opening the book, a reflow and jumps are not.
extension ReaderModel {
    /// Where the reader is now.
    private var placePosition: CapturePosition? {
        if pdfView != nil {
            guard let index = PDFLocator.pageIndex(locator) else { return nil }
            return CapturePosition(locator: PDFLocator.page(index), fraction: fraction, chapterID: PDFLocator.page(index), chapter: "Page \(index + 1)", page: index + 1)
        }
        guard !locator.isEmpty else { return nil }
        return CapturePosition(locator: locator, fraction: fraction, chapterID: currentChapterID ?? "", chapter: chapterTitle,
                               isApproximate: !locator.hasPrefix("epubcfi("))
    }

    /// A page turn or scroll settled, or a PDF page changed by reading. Pages turned by
    /// hand while narration plays are part of listening, not a second kind of reading.
    func notePlaceReading(finishing: Bool) {
        guard !isPreview, !isListening, let places = library.places else { return }
        places.readingStarts()
        guard places.isRecording, let book, let position = placePosition else { return }
        notePlaceEdition(book)
        places.activity(edition: book.fingerprint, mode: .read, at: position, finishing: finishing, resumedAt: placeResumedAt)
        placeResumedAt = nil
    }

    /// A sentence was spoken: the place is the spoken passage, wherever the page is.
    func notePlaceListening(_ spoken: ReadAloudSpokenPosition) {
        guard !isPreview, let places = library.places else { return }
        places.readingStarts()
        guard places.isRecording, let book else { return }
        placeResumedAt = nil
        guard let position = spokenPosition(spoken) else { return }
        notePlaceEdition(book)
        places.activity(edition: book.fingerprint, mode: .listened, at: position)
    }

    /// Where a spoken stretch is in the book, for Where I read and reading statistics. Nil until
    /// the book's sections are known, since there is no honest position to record before then.
    func spokenPosition(_ spoken: ReadAloudSpokenPosition) -> CapturePosition? {
        let passage = spoken.passage
        if let cursor = PDFLocator.cursor(passage.locator) {
            guard let count = pdfView?.document?.pageCount, cursor.page < count else { return nil }
            return CapturePosition(locator: PDFLocator.position(page: cursor.page, offset: cursor.offset + spoken.offset),
                                   fraction: count > 1 ? Double(cursor.page) / Double(count - 1) : 0,
                                   chapterID: PDFLocator.page(cursor.page), chapter: "Page \(cursor.page + 1)", page: cursor.page + 1)
        }
        guard let section = Self.placeSection(of: passage.locator), section + 1 < placeSections.count else { preparePlaceOutline(); return nil }
        let start = placeSections[section], end = placeSections[section + 1]
        var within = 0.0
        if let length = passage.chapterLength, length > 0 { within = Double((passage.chapterOffset ?? 0) + spoken.offset) / Double(length) }
        let fraction = min(1, max(0, start + (end - start) * min(1, max(0, within))))
        let chapters = placeEdition?.chapters ?? []
        let chapter = chapters.last { $0.label == passage.label && $0.start <= fraction + 0.000_001 } ?? chapters.last { $0.start <= fraction + 0.000_001 }
        let spokenSegment = passage.segments?.last { $0.offset <= spoken.offset }
        return CapturePosition(locator: spokenSegment?.locator ?? passage.locator, fraction: fraction, chapterID: chapter?.id ?? "",
                               chapter: passage.label.isEmpty ? chapter?.label ?? "" : passage.label, isApproximate: passage.chapterLength == nil)
    }

    /// A seek, a contents or search jump, a link or a way back: reading does not continue from here.
    /// While narration plays the page moves by itself, and only the narration's own jumps count.
    func notePlaceJump() {
        onPortionJump?()
        noteHistoryJump()
        guard !isListening, !isPreview else { return }
        placeResumedAt = nil
        library.places?.jump()
    }

    /// The section a locator is in: an EPUB CFI names it as the second step of its path.
    static func placeSection(of locator: String) -> Int? {
        guard locator.hasPrefix("epubcfi(/6/") else { return nil }
        let digits = locator.dropFirst("epubcfi(/6/".count).prefix { $0.isNumber }
        guard let step = Int(digits), step >= 2, step % 2 == 0 else { return nil }
        return step / 2 - 1
    }

    /// What the journal keeps about this book: title, and its contents as an outline.
    private func notePlaceEdition(_ book: Book) {
        if placeEdition?.fingerprint != book.fingerprint || placeEdition?.title != book.title {
            placeEdition = PlaceEdition(fingerprint: book.fingerprint, title: book.title, author: book.author, format: book.format,
                                        chapters: placeEdition?.fingerprint == book.fingerprint ? placeEdition?.chapters ?? [] : [],
                                        pageCount: pdfView?.document?.pageCount)
        }
        if let placeEdition { library.places?.noteEdition(placeEdition) }
        preparePlaceOutline()
    }

    /// Asks the open book where each contents entry starts, once. A PDF has pages, not an outline.
    func preparePlaceOutline() {
        guard !placeOutlineRequested, isReady, pdfView == nil, let webView else { return }
        placeOutlineRequested = true
        let epoch = reloadID
        Task { [weak self] in
            let value = try? await webView.callAsyncJavaScript("return await window.Leaf.placeOutline();", arguments: [:], in: nil, contentWorld: .page) as? [String: Any]
            guard let self, self.reloadID == epoch, let value, let book = self.book else { return }
            let fractions = (value["fractions"] as? [NSNumber] ?? []).map { min(1, max(0, $0.doubleValue)) }
            var sections: [String: Int] = [:]
            for item in value["items"] as? [[String: Any]] ?? [] {
                if let id = item["id"] as? String, let section = (item["section"] as? NSNumber)?.intValue { sections[id] = section }
            }
            self.placeSections = fractions
            // An entry whose section is unknown starts where the entry before it does.
            var start = 0.0
            let outline = self.chapters.map { chapter -> PlaceChapter in
                if let section = sections[chapter.id], fractions.indices.contains(section) { start = max(start, fractions[section]) }
                return PlaceChapter(id: chapter.id, label: chapter.label, depth: chapter.depth, start: start)
            }
            let edition = PlaceEdition(fingerprint: book.fingerprint, title: book.title, author: book.author, format: book.format, chapters: outline)
            self.placeEdition = edition
            self.library.places?.noteEdition(edition)
        }
    }
}
