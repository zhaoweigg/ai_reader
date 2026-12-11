import Foundation

/// Why a recap cannot be made right now, in words for the reader.
enum RecapError: LocalizedError, Equatable {
    case unsupported, noStop, unmatched, tooLittle, sharingOff, cancelled, unsupportedAnswer
    var errorDescription: String? {
        switch self {
        case .unsupported: return "Recap works in reflowable books such as EPUB and Kindle files for now."
        case .noStop: return "Leaf has no reliable reading stop for this book yet. Read on a page or two and Recap will know where you stopped."
        case .unmatched: return "Leaf couldn’t match where you stopped to this copy of the book."
        case .tooLittle: return "There isn’t enough text before where you stopped to recap."
        case .sharingOff: return "Passage sharing is off, so nothing was sent. Turn on Include current passage in AI settings to use Recap."
        case .cancelled: return "Recap cancelled."
        case .unsupportedAnswer: return "Leaf couldn’t tie the recap to the pages it read, so it isn’t shown."
        }
    }
}

// The reading marker and the text a recap may send. A marker moves only when the
// reader turns a page or scrolls; opening the book, a reflow and jumps leave it alone.
extension ReaderModel {
    /// The reader turned a page or scrolled to `stop`.
    func noteReadingStop(at stop: String) {
        // During a jump the last ordinary stop is kept; listening moves the page by itself.
        guard !isPreview, returnPoint == nil, spokenHighlightLocator == nil, stop == locator, stop.contains("epubcfi("),
              let book, RecapPolicy.formats.contains(book.format) else { return }
        recapInvitation = nil; recapCandidate = nil
        library.setReadingMarker(bookID, ReadingMarker(edition: book.fingerprint, locator: stop, progress: fraction, chapter: chapterTitle, readAt: Date()))
    }
    /// Once the book is open: offers a recap if the screen it reopened on shows where
    /// reading stopped. Compared by text position, because the same text is saved under
    /// another location after a reflow, and listening or another device may have moved
    /// the saved place elsewhere.
    func confirmRecapOffer() {
        guard let candidate = recapCandidate else { return }
        recapCandidate = nil
        let place = locator
        Task { [weak self] in
            guard let self, let stop = try? await self.textStart(of: candidate.locator), let here = try? await self.textSpan(of: place),
                  here.shows(stop), self.book?.readingMarker == candidate, self.returnPoint == nil else { return }
            self.recapInvitation = candidate
        }
    }
    /// The reader jumped away; the stop stays where it was until they return or keep the new place.
    func markJumpPending() {
        recapInvitation = nil; recapCandidate = nil
        guard !isPreview, var marker = book?.readingMarker, !marker.jumpPending else { return }
        marker.jumpPending = true
        library.setReadingMarker(bookID, marker)
    }
    /// The reader came back to where they were before the jump.
    func endJump() {
        guard !isPreview, var marker = book?.readingMarker, marker.jumpPending else { return }
        marker.jumpPending = false
        library.setReadingMarker(bookID, marker)
    }
    /// The reader dismissed the way back: the place they jumped to is where they read now.
    func keepPlaceAsReadingStop() {
        guard !isPreview, isReady, locator.contains("epubcfi("), let book, RecapPolicy.formats.contains(book.format) else { return }
        library.setReadingMarker(bookID, ReadingMarker(edition: book.fingerprint, locator: locator, progress: fraction, chapter: chapterTitle, readAt: Date()))
    }

    /// The text of the screen saved at `locator`, in the book text's coordinates.
    /// Nil when the place cannot be found in this copy of the book.
    func textSpan(of locator: String) async throws -> BookTextSpan? {
        guard let webView, isReady, !locator.isEmpty else { return nil }
        let value = try await webView.callAsyncJavaScript("return await window.Leaf.textStart({locator});",
            arguments: ["locator": locator], in: nil, contentWorld: .page) as? [String: Any]
        guard value?["exact"] as? Bool == true, let section = (value?["section"] as? NSNumber)?.intValue,
              let start = (value?["offset"] as? NSNumber)?.intValue, let end = (value?["end"] as? NSNumber)?.intValue else { return nil }
        return BookTextSpan(section: section, start: start, end: max(start, end))
    }
    /// The first text of that screen.
    func textStart(of locator: String) async throws -> BookTextBoundary? {
        try await textSpan(of: locator)?.first
    }
    /// Refreshes `readingPage` for the screen now shown.
    func refreshReadingPage() async {
        let place = locator
        let page = try? await textSpan(of: place)
        guard !Task.isCancelled, place == locator else { return }
        readingPageLocator = place
        if readingPage != page { readingPage = page }
    }

    /// The text a recap may send: at most `limit` characters ending immediately before
    /// the screen the reader last stopped on, from that section and the one before it.
    func recapSource(limit: Int) async throws -> RecapSource {
        guard let book, RecapPolicy.formats.contains(book.format) else { throw RecapError.unsupported }
        guard isReady, !isLocked, error == nil, let marker = RecapPolicy.stop(for: book) else { throw RecapError.noStop }
        // A section too long to be kept whole ends early in the book text: its end is not the stop.
        guard let cutoff = try await textStart(of: marker.locator), cutoff.offset < BookTextIndex.sectionLimit else { throw RecapError.unmatched }
        try Task.checkCancellation()
        try await bookText.prepareSection(cutoff.section)
        var pieces: [RecapBuilder.Piece] = []
        if let current = bookText.read(section: cutoff.section, position: 0, length: cutoff.offset, within: cutoff)?.text {
            pieces.append(.init(section: cutoff.section, chapter: bookText.label(cutoff.section), text: current))
        }
        // One earlier section with text; sections outside the reading order are empty.
        var index = cutoff.section - 1
        while index >= 0, index >= cutoff.section - RecapBuilder.sectionsBack, (pieces.first?.text.count ?? 0) < limit {
            try Task.checkCancellation()
            try await bookText.prepareSection(index)
            if let earlier = bookText.read(section: index, position: 0, length: BookTextIndex.sectionLimit, within: cutoff)?.text,
               !earlier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                // Text kept only in part does not run up to the next section.
                guard earlier.utf16.count < BookTextIndex.sectionLimit else { break }
                pieces.insert(.init(section: index, chapter: bookText.label(index), text: earlier), at: 0); break
            }
            index -= 1
        }
        let blocks = RecapBuilder.blocks(pieces, limit: limit)
        guard blocks.reduce(0, { $0 + $1.text.filter { !$0.isWhitespace }.count }) >= RecapPolicy.minimumCharacters else { throw RecapError.tooLittle }
        return RecapSource(edition: book.fingerprint, stop: marker,
                           cutoff: .init(section: cutoff.section, offset: cutoff.offset, progress: marker.progress),
                           chapter: marker.chapter.isEmpty ? bookText.label(cutoff.section) : marker.chapter, blocks: blocks)
    }
}
