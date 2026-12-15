import PDFKit
import XCTest
@testable import LeafReader

@MainActor
final class ReaderPDFPortionEngineTests: XCTestCase {
    private func openPDF(pages: Int, savedPage: Int = 0) throws -> (ReaderModel, PDFView, URL, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let disk = try LibraryDisk(root: root)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let fixture = root.appendingPathComponent("Portion fixture.pdf")
        let bounds = CGRect(x: 0, y: 0, width: 300, height: 450)
        try UIGraphicsPDFRenderer(bounds: bounds).writePDF(to: fixture) { context in
            for _ in 0..<pages {
                context.beginPage()
                context.cgContext.fill(CGRect(x: 30, y: 70, width: 220, height: 3))
            }
        }
        var book = try disk.prepareImport(fixture, existing: [])
        book.locator = PDFLocator.page(savedPage)
        try disk.save([book])
        let library = LibraryStore(root: root, seedSamples: false)
        library.portions = ReadingPortionStore(directory: ReadingPortionStore.directory(in: root))
        let reader = ReaderModel(bookID: book.id, library: library, initialLocator: nil)
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 390, height: 700))
        let url = disk.fileURL(book)
        reader.configurePDF(view, url: url)
        return (reader, view, url, root)
    }

    func testPageTurnsAdvanceFirstUnreadAndPassTheStopButJumpsDoNeither() async throws {
        let (reader, view, _, _) = try openPDF(pages: 12)
        XCTAssertNotNil(view.document)
        let fingerprint = try XCTUnwrap(reader.book?.fingerprint)
        let portions = try XCTUnwrap(reader.library.portions)
        let source: PortionSource = reader
        XCTAssertEqual(source.portionUnit, .pages)
        XCTAssertEqual(source.portionStarts, [.screen])
        let datePlan = try await source.previewPortion(.finishBy(PortionClock.today.adding(days: 2)), from: .screen)
        try source.markPortion(datePlan, basis: .plan, listenPauses: nil)
        let preview = try await source.previewPortion(.pages(5), from: .screen)
        try source.markPortion(preview, basis: .justForToday, listenPauses: nil)
        let matched = await reader.showPortionStop(preview.stop)
        XCTAssertTrue(matched)
        XCTAssertEqual(preview.stop.locator, "pdf:4")
        XCTAssertNil(preview.aboutMinutes)

        let reachedAtStart = try XCTUnwrap(portions.record(fingerprint))
        XCTAssertEqual(reachedAtStart.reached, datePlan.from)
        reader.pdfPageChanged() // PDFKit can repeat the notification for the restored page.
        XCTAssertEqual(portions.record(fingerprint)?.reached, reachedAtStart.reached)
        XCTAssertEqual(portions.record(fingerprint)?.reachedAt, reachedAtStart.reachedAt)
        reader.send("next"); reader.pdfPageChanged()
        XCTAssertEqual(reader.pdfPortionFirstUnread?.locator, "pdf:1")
        XCTAssertEqual(portions.record(fingerprint)?.reached?.locator, "pdf:1")

        reader.send("seek", value: 0.8); reader.pdfPageChanged()
        XCTAssertEqual(reader.locator, "pdf:9")
        XCTAssertEqual(source.portionStarts, [.readingPlace, .screen])
        let fromReading = try await source.previewPortion(.pages(5), from: .readingPlace)
        XCTAssertEqual(fromReading.from.locator, "pdf:1")
        XCTAssertNil(portions.today(fingerprint)?.passedAt)
        reader.send("previous"); reader.pdfPageChanged()
        XCTAssertEqual(reader.locator, "pdf:8")
        XCTAssertEqual(reader.pdfPortionFirstUnread?.locator, "pdf:8")
        XCTAssertNil(portions.today(fingerprint)?.passedAt, "Paging backward beyond the stop cannot pass it")

        reader.send("navigate", value: reader.chapters[4].href); reader.pdfPageChanged()
        XCTAssertEqual(reader.locator, "pdf:4")
        XCTAssertEqual(reader.pdfPortionFirstUnread?.locator, "pdf:8")
        XCTAssertNil(portions.today(fingerprint)?.passedAt)
        reader.send("next"); reader.pdfPageChanged()
        let passed = try XCTUnwrap(portions.today(fingerprint)?.passedAt)
        XCTAssertEqual(reader.pdfPortionFirstUnread?.locator, "pdf:5")
        reader.send("previous"); reader.pdfPageChanged()
        let another = try reader.previewPDFPortion(.pages(5), from: .screen, after: preview.stop)
        XCTAssertEqual(another.from.locator, "pdf:5")
        reader.send("next"); reader.pdfPageChanged()
        XCTAssertEqual(portions.today(fingerprint)?.passedAt, passed)
    }

    func testPDFReopeningKeepsTheReadingPlaceAndDateShare() async throws {
        let (reader, view, url, root) = try openPDF(pages: 120, savedPage: 40)
        XCTAssertTrue(view.currentPage?.string?.isEmpty ?? true)
        let source: PortionSource = reader
        let fivePages = try await source.previewPortion(.pages(5), from: .screen)
        XCTAssertEqual(fivePages.from.locator, "pdf:40")
        XCTAssertEqual(fivePages.stop.locator, "pdf:44")
        XCTAssertEqual(fivePages.endsAt, "the end of page 45")
        XCTAssertNil(reader.library.portions?.record(try XCTUnwrap(reader.book?.fingerprint)))

        let today = PortionClock.today
        let amount = PortionAmount.finishBy(today.adding(days: 3))
        let first = try await source.previewPortion(amount, from: .screen)
        XCTAssertEqual(first.stop.locator, "pdf:59")
        XCTAssertEqual(first.stop.progress, 59.0 / 119.0)
        try source.markPortion(first, basis: .plan, listenPauses: nil)
        for _ in 0..<10 { reader.send("next"); reader.pdfPageChanged() }
        XCTAssertEqual(reader.pdfPortionFirstUnread?.locator, "pdf:50")
        reader.send("navigate", value: reader.chapters[69].href); reader.pdfPageChanged()
        reader.library.flush()

        let library = LibraryStore(root: root, seedSamples: false)
        library.portions = ReadingPortionStore(directory: ReadingPortionStore.directory(in: root))
        let reopened = ReaderModel(bookID: reader.bookID, library: library, initialLocator: nil)
        let reopenedView = PDFView(frame: view.frame)
        reopened.configurePDF(reopenedView, url: url)
        XCTAssertEqual(reopened.locator, "pdf:69")
        XCTAssertEqual(reopened.pdfPortionFirstUnread?.locator, "pdf:50")
        let store = try XCTUnwrap(library.portions)
        let fingerprint = try XCTUnwrap(reopened.book?.fingerprint)
        let record = try XCTUnwrap(store.record(fingerprint))
        XCTAssertEqual(record.today?.stop, first.stop)
        XCTAssertNil(record.today?.passedAt)
        let tomorrow = today.adding(days: 1)
        let planner = PortionDayPlanner(store: store, fingerprint: fingerprint, engine: nil,
                                        pdfPageCount: reopened.pdfPortionPageCount) { (tomorrow.noon, tomorrow, .gmt) }
        let opening = await planner.open()
        XCTAssertEqual(opening, .newDay)
        let next = try XCTUnwrap(store.today(fingerprint))
        XCTAssertEqual(next.from.locator, "pdf:50")
        XCTAssertEqual(next.stop.locator, "pdf:73")
        XCTAssertNil(next.aboutMinutes)
        XCTAssertEqual(planner.status(showsPace: true)?.numbers, "70 pages · 3 days. 24 pages today, up from 20 at the start.")
        XCTAssertEqual(planner.status(showsPace: true)?.pace, .onTrack)
        XCTAssertNil(planner.status(showsPace: false)?.pace)
    }

    func testReadingBeyondTodaysPDFShareUpdatesTheNextDay() async throws {
        let (reader, view, _, _) = try openPDF(pages: 120, savedPage: 40)
        XCTAssertEqual(view.document?.pageCount, 120)
        let store = try XCTUnwrap(reader.library.portions)
        let fingerprint = try XCTUnwrap(reader.book?.fingerprint)
        let today = PortionClock.today
        let first = try reader.previewPDFPortion(.finishBy(today.adding(days: 3)), from: .screen, today: today)
        try reader.markPDFPortion(first, basis: .plan)
        XCTAssertTrue(reader.showPDFPortionStop(first.stop))
        for _ in 0..<25 { reader.send("next"); reader.pdfPageChanged() }
        XCTAssertNotNil(store.today(fingerprint)?.passedAt)

        let tomorrow = today.adding(days: 1)
        let planner = PortionDayPlanner(store: store, fingerprint: fingerprint, engine: nil,
                                        pdfPageCount: reader.pdfPortionPageCount) { (tomorrow.noon, tomorrow, .gmt) }
        _ = await planner.open()
        let next = try XCTUnwrap(store.today(fingerprint))
        XCTAssertEqual(next.from.locator, "pdf:65")
        XCTAssertEqual(next.stop.locator, "pdf:83")
        XCTAssertEqual(planner.status(showsPace: true)?.numbers, "55 pages · 3 days. 19 pages today, down from 20 at the start.")
    }

    func testOnePagePDFGivesToTheEnd() async throws {
        let (reader, view, _, _) = try openPDF(pages: 1)
        XCTAssertEqual(view.document?.pageCount, 1)
        let source: PortionSource = reader
        let preview = try await source.previewPortion(.pages(5), from: .screen)
        XCTAssertEqual(preview.from, preview.stop)
        XCTAssertEqual(preview.stop.locator, "pdf:0")
        XCTAssertTrue(preview.toEnd)
        XCTAssertEqual(preview.endsAt, "the end of the book")
        XCTAssertNil(preview.aboutMinutes)
        reader.pdfPageChanged()
        XCTAssertEqual(reader.book?.isFinished, false)
    }
}
