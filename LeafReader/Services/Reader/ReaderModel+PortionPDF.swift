import Foundation
import PDFKit

enum PDFPortionError: LocalizedError {
    case unavailable, invalidAmount, datePassed

    var errorDescription: String? {
        switch self {
        case .unavailable: return "Today's stop couldn't be placed in this PDF."
        case .invalidAmount: return "Choose how many pages to read."
        case .datePassed: return "Choose a finish date from today onward."
        }
    }
}

extension ReaderModel: PortionSource {
    var portionUnit: PortionUnit { .pages }
    var portionStarts: [PortionStartKind] {
        guard pdfPortionPageCount != nil else { return [] }
        return returnPoint == nil ? [.screen] : [.readingPlace, .screen]
    }

    func previewPortion(_ amount: PortionAmount, from start: PortionStartKind) async throws -> PortionPreview {
        try Task.checkCancellation()
        return try previewPDFPortion(amount, from: start)
    }

    func markPortion(_ preview: PortionPreview, basis: TodaysPortion.Basis, listenPauses: Bool?) throws {
        try markPDFPortion(preview, basis: basis)
    }
}

extension ReaderModel {
    var pdfPortionPageCount: Int? {
        guard !isPreview, isReady, !isLocked, error == nil, book?.format == .pdf,
              let count = pdfView?.document?.pageCount, count > 0 else { return nil }
        return count
    }

    var pdfPortionFirstUnread: PortionPlace? {
        guard let pageCount = pdfPortionPageCount, let book else { return nil }
        if let record = library.portions?.record(book.fingerprint), let plan = record.plan, plan.amount.isDatePlan,
           let index = pdfPortionIndex(record.reached ?? plan.start, pageCount: pageCount) {
            return pdfPortionPlace(index: index, pageCount: pageCount)
        }
        return pdfPortionPlace(index: min(pdfPortionReadingIndex, pageCount - 1), pageCount: pageCount)
    }

    func previewPDFPortion(_ amount: PortionAmount, from start: PortionStartKind,
                           today: PortionDay = PortionClock.today, after stop: PortionPlace? = nil) throws -> PortionPreview {
        guard let pageCount = pdfPortionPageCount else { throw PDFPortionError.unavailable }
        let startIndex: Int?
        switch start {
        case .screen: startIndex = PDFLocator.pageIndex(locator)
        case .readingPlace: startIndex = pdfPortionFirstUnread.flatMap { PDFLocator.pageIndex($0.locator) }
        case .spoken: startIndex = nil
        }
        guard var first = startIndex, first < pageCount else { throw PDFPortionError.unavailable }
        if let stop {
            guard let index = pdfPortionIndex(stop, pageCount: pageCount), index < pageCount - 1 else {
                throw PDFPortionError.unavailable
            }
            first = max(first, index + 1)
        }

        let last: Int
        switch amount {
        case .pages(let pages):
            guard pages > 0 else { throw PDFPortionError.invalidAmount }
            last = first + min(pages, pageCount - first) - 1
        case .finishBy(let date):
            let days = PortionShare.daysLeft(today: today, finishBy: date)
            guard days > 0 else { throw PDFPortionError.datePassed }
            last = PortionShare.pdfThroughPage(firstUnread: first + 1, pageCount: pageCount, daysLeft: days) - 1
        case .minutes: throw PDFPortionError.invalidAmount
        }
        let toEnd = last == pageCount - 1
        return PortionPreview(amount: amount, startKind: start,
                              from: pdfPortionPlace(index: first, pageCount: pageCount),
                              stop: pdfPortionPlace(index: last, pageCount: pageCount),
                              toEnd: toEnd, aboutMinutes: nil, endsAt: toEnd ? "the end of the book" : "page \(last + 1)")
    }

    func markPDFPortion(_ preview: PortionPreview, basis: TodaysPortion.Basis) throws {
        guard let book, let portions = library.portions, let pageCount = pdfPortionPageCount,
              preview.startKind != .spoken, preview.aboutMinutes == nil,
              let start = pdfPortionIndex(preview.from, pageCount: pageCount),
              let stop = pdfPortionIndex(preview.stop, pageCount: pageCount), stop >= start else {
            throw PDFPortionError.unavailable
        }
        switch preview.amount {
        case .pages(let pages) where pages > 0: break
        case .finishBy: break
        default: throw PDFPortionError.invalidAmount
        }
        try portions.mark(book.fingerprint, preview: preview, basis: basis)
    }

    /// The reader arrived here by turning a page. Compare indexes so both sides of the
    /// stop can share a rounded slider percentage without affecting when it is passed.
    func notePDFPortionReading(pageIndex: Int, from previous: Int?) {
        guard !isListening, let pageCount = pdfPortionPageCount else { return }
        pdfPortionReadingIndex = pageIndex
        guard let book, let portions = library.portions else { return }
        let fingerprint = book.fingerprint
        portions.noteReached(fingerprint, place: pdfPortionPlace(index: pageIndex, pageCount: pageCount))
        guard let previous, let portion = portions.today(fingerprint), portion.passedAt == nil,
              let stop = pdfPortionIndex(portion.stop, pageCount: pageCount), previous <= stop, pageIndex > stop else { return }
        try? portions.markPassed(fingerprint, portion: portion.id)
    }

    private func pdfPortionPlace(index: Int, pageCount: Int) -> PortionPlace {
        PortionPlace(locator: PDFLocator.page(index), progress: pageCount > 1 ? Double(index) / Double(pageCount - 1) : 0)
    }

    private func pdfPortionIndex(_ place: PortionPlace, pageCount: Int) -> Int? {
        guard let index = PDFLocator.pageIndex(place.locator), index < pageCount,
              PDFLocator.page(index) == place.locator else { return nil }
        return index
    }
}
