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

extension ReaderModel {
    var pdfPortionPageCount: Int? {
        guard !isPreview, isReady, !isLocked, error == nil, book?.format == .pdf,
              let count = pdfView?.document?.pageCount, count > 0 else { return nil }
        return count
    }

    var pdfPortionFirstUnread: PortionPlace? {
        guard let pageCount = pdfPortionPageCount, let book else { return nil }
        if let record = library.portions?.record(book.fingerprint), let plan = record.plan, plan.amount.isDatePlan,
           let index = PDFPortionPages.index(of: record.reached ?? plan.start, pageCount: pageCount) {
            return PDFPortionPages.place(index: index, pageCount: pageCount)
        }
        return PDFPortionPages.place(index: min(pdfPortionReadingIndex, pageCount - 1), pageCount: pageCount)
    }

    func previewPDFPortion(_ amount: PortionAmount, from start: PortionStartKind,
                           today: PortionDay = PortionClock.today, after stop: PortionPlace? = nil) throws -> PortionPreview {
        guard let pageCount = pdfPortionPageCount else { throw PDFPortionError.unavailable }
        let startIndex: Int?
        switch start {
        case .screen: startIndex = PDFLocator.pageIndex(locator)
        case .readingPlace: startIndex = pdfPortionFirstUnread.flatMap { PDFLocator.pageIndex($0.locator) }
        case .spoken: startIndex = pdfSpokenPageIndex // Listen: the page being read (TP-9).
        }
        guard var first = startIndex, first < pageCount else { throw PDFPortionError.unavailable }
        if let stop {
            guard let index = PDFPortionPages.index(of: stop, pageCount: pageCount), index < pageCount - 1 else {
                throw PDFPortionError.unavailable
            }
            first = max(first, index + 1)
        }

        return try PDFPortionPages.preview(amount, start: start, first: first, pageCount: pageCount, today: today)
    }

    @discardableResult
    func markPDFPortion(_ preview: PortionPreview, basis: TodaysPortion.Basis) throws -> TodaysPortion {
        guard let book, let portions = library.portions, let pageCount = pdfPortionPageCount,
              preview.aboutMinutes == nil,
              let start = PDFPortionPages.index(of: preview.from, pageCount: pageCount),
              let stop = PDFPortionPages.index(of: preview.stop, pageCount: pageCount), stop >= start else {
            throw PDFPortionError.unavailable
        }
        switch preview.amount {
        case .pages(let pages) where pages > 0: break
        case .finishBy: break
        default: throw PDFPortionError.invalidAmount
        }
        let portion = try portions.mark(book.fingerprint, preview: preview, basis: basis, spoken: preview.startKind == .spoken)
        onPortionMarked?(portion)
        return portion
    }

    /// The reader arrived here by turning a page. Compare indexes so both sides of the
    /// stop can share a rounded slider percentage without affecting when it is passed.
    func notePDFPortionReading(pageIndex: Int, from previous: Int?) {
        guard !isListening, let pageCount = pdfPortionPageCount else { return }
        pdfPortionReadingIndex = pageIndex
        guard let book, let portions = library.portions else { return }
        let fingerprint = book.fingerprint
        portions.noteReached(fingerprint, place: PDFPortionPages.place(index: pageIndex, pageCount: pageCount))
        guard let previous, let portion = portions.today(fingerprint), portion.passedAt == nil, portion.stop == portionStop,
              let stop = PDFPortionPages.index(of: portion.stop, pageCount: pageCount), previous <= stop, pageIndex > stop else { return }
        try? portions.markPassed(fingerprint, portion: portion.id)
    }

    var pdfPortionStopIndex: Int? {
        guard let stop = portionStop, let pageCount = pdfPortionPageCount else { return nil }
        return PDFPortionPages.index(of: stop, pageCount: pageCount)
    }

    func showPDFPortionStop(_ place: PortionPlace?) -> Bool {
        portionStop = place
        updatePDFPortionStop(at: PDFLocator.pageIndex(currentChapterID ?? ""))
        return pdfPortionStopIndex != nil
    }

    func updatePDFPortionStop(at page: Int?) {
        let state: PortionStopState?
        if let page, let stop = pdfPortionStopIndex {
            state = page < stop ? .ahead : page == stop ? .showing : .past
        } else {
            state = nil
        }
        if portionStopState != state { portionStopState = state }
    }
}

/// Locators and whole-page shares work from the file's page count, with no page text.
enum PDFPortionPages {
    static func preview(_ amount: PortionAmount, start: PortionStartKind, first: Int,
                        pageCount: Int, today: PortionDay) throws -> PortionPreview {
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
                              from: place(index: first, pageCount: pageCount),
                              stop: place(index: last, pageCount: pageCount),
                              toEnd: toEnd, aboutMinutes: nil, endsAt: toEnd ? "the end of the book" : "the end of page \(last + 1)")
    }

    static func place(index: Int, pageCount: Int) -> PortionPlace {
        PortionPlace(locator: PDFLocator.page(index), progress: pageCount > 1 ? Double(index) / Double(pageCount - 1) : 0)
    }

    static func index(of place: PortionPlace, pageCount: Int) -> Int? {
        guard let page = pageNumber(place), page <= pageCount else { return nil }
        return page - 1
    }
    static func pageNumber(_ place: PortionPlace) -> Int? {
        guard let index = PDFLocator.pageIndex(place.locator), index < Int.max,
              PDFLocator.page(index) == place.locator else { return nil }
        return index + 1
    }
}
