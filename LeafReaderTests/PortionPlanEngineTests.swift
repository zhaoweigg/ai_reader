import XCTest
import SwiftUI
import WebKit
@testable import LeafReader

/// Finish by a date with the real reader engine: the daily share worked out from a reached
/// place in an EPUB and in a TXT longer than 400,000 characters, the last day and a date of
/// today running to the end, and Cancel during the walk leaving the old stop.
@MainActor
final class PortionPlanEngineTests: XCTestCase {
    private var window: UIWindow?
    private var model: ReaderModel?
    private var library: LibraryStore?
    private let preferences = ReaderPreferences(fontSize: 19, lineHeight: 1.65, font: "Georgia", theme: .day, scrolling: false)
    private let tokyo = TimeZone(identifier: "Asia/Tokyo")!
    private func day(_ day: Int) -> PortionDay { PortionDay(year: 2026, month: 12, day: day) }

    private func prepare(file: URL) throws -> (Book, URL, ReadingPortionStore) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let disk = try LibraryDisk(root: directory)
        let book = try disk.prepareImport(file, existing: [])
        try disk.save([book])
        let library = LibraryStore(root: directory, seedSamples: false)
        let portions = ReadingPortionStore(directory: ReadingPortionStore.directory(in: directory))
        library.portions = portions
        self.library = library
        addTeardownBlock { @MainActor [weak self] in
            self?.close(); self?.library = nil
            try? FileManager.default.removeItem(at: directory)
        }
        return (book, disk.fileURL(book), portions)
    }
    private func close() {
        model?.webView?.stopLoading(); window?.isHidden = true; window = nil; model = nil
    }
    private func show(_ book: Book) async throws -> ReaderModel {
        close()
        let library = try XCTUnwrap(library)
        let model = ReaderModel(bookID: book.id, library: library, initialLocator: nil)
        self.model = model
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 720)
        let url = try XCTUnwrap(library.disk).fileURL(try XCTUnwrap(library.book(book.id)))
        window.rootViewController = UIHostingController(rootView: WebBookSurface(model: model, url: url, preferences: preferences))
        window.makeKeyAndVisible()
        self.window = window
        try await waitUntil("book opens", timeout: 60) { model.isReady || model.error != nil }
        XCTAssertNil(model.error)
        try await waitUntil("first place") { !model.locator.isEmpty }
        try await Task.sleep(for: .milliseconds(400))
        return model
    }
    private func waitUntil(_ what: String, timeout: TimeInterval = 20, file: StaticString = #filePath, line: UInt = #line,
                           _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(condition(), "Timed out waiting for: \(what). Reader error: \(model?.error ?? "none")", file: file, line: line)
    }
    private func seek(_ model: ReaderModel, to fraction: Double) async throws {
        // A seek lands at the nearest place it can show, a little either side of the fraction.
        // Straight after opening, a long book may still be laying out and drop the first seek,
        // so ask again every few seconds.
        let deadline = Date().addingTimeInterval(40)
        var asked = Date.distantPast
        while model.fraction <= fraction - 0.1, Date() < deadline {
            if Date().timeIntervalSince(asked) > 4 { model.send("seek", value: fraction); asked = Date() }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertGreaterThan(model.fraction, fraction - 0.1, "Timed out waiting for: seek to \(fraction). Reader error: \(model.error ?? "none")")
        var place = model.locator, since = Date()
        let settle = Date().addingTimeInterval(10)
        while Date().timeIntervalSince(since) < 0.5, Date() < settle {
            try await Task.sleep(for: .milliseconds(50))
            if model.locator != place { place = model.locator; since = Date() }
        }
    }
    private func planner(_ portions: ReadingPortionStore, _ book: Book, _ model: ReaderModel, today: PortionDay) -> PortionDayPlanner {
        PortionDayPlanner(store: portions, fingerprint: book.fingerprint, engine: model) { [tokyo] in (Date(), today, tokyo) }
    }
    private func longChineseText(characters: Int) throws -> URL {
        let phrases = ["清晨的雾气慢慢散开", "他把信折好放进口袋", "河边的柳树轻轻摇动", "远处传来火车的汽笛声", "她在窗前坐了很久"]
        var lines: [String] = [], count = 0, index = 0
        while count < characters {
            let line = "　　" + (0..<(4 + index % 5)).map { phrases[($0 + index) % phrases.count] }.joined(separator: "，") + "。"
            lines.append(line); count += line.utf16.count + 2; index += 1
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("长篇计划.txt")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try lines.joined(separator: "\n\n").write(to: file, atomically: true, encoding: .utf8)
        addTeardownBlock { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        return file
    }

    // MARK: Replanning

    func testReplanningFromAReachedPlaceInAnEPUBAndTheLongTXT() async throws {
        let epub = try XCTUnwrap(Bundle.main.url(forResource: "The Art of Noticing.epub", withExtension: nil, subdirectory: "Samples"))
        for (name, file) in [("EPUB", epub), ("long TXT", try longChineseText(characters: 1_200_000))] {
            let (book, _, portions) = try prepare(file: file)
            let model = try await show(book)
            try await seek(model, to: 0.3)
            let startPlace = try await model.portionStart()
            let start = try XCTUnwrap(startPlace, name)

            // 15 December, Finish by 18 December: a quarter of what is left, moved to a paragraph end.
            let preview = try await model.previewFinishBy(day(18), from: start, startKind: .screen, today: day(15))
            let first = PortionShare.targetProgress(reached: start.progress, daysLeft: 4)
            XCTAssertGreaterThanOrEqual(preview.stop.progress, first - 1e-6, name)
            XCTAssertLessThan(preview.stop.progress, first + 0.05, name)
            XCTAssertFalse(preview.toEnd, name)
            XCTAssertEqual(preview.amount, .finishBy(day(18)))
            try portions.mark(book.fingerprint, preview: preview, basis: .plan, day: day(15), timeZone: tokyo)
            let shown = await model.showPortionStop(preview.stop)
            XCTAssertTrue(shown, "\(name): the share's stop is painted in this copy")

            // Reading reached 40%: the next morning's share starts there.
            try await seek(model, to: 0.4)
            let reachedPlace = try await model.portionStart()
            let reached = try XCTUnwrap(reachedPlace, name)
            portions.noteReached(book.fingerprint, place: reached)
            let next = planner(portions, book, model, today: day(16))
            let opening = await next.open()
            XCTAssertEqual(opening, .newDay, name)
            XCTAssertEqual(next.phase, .idle, name)
            let today = try XCTUnwrap(portions.today(book.fingerprint), name)
            XCTAssertEqual(today.day, day(16), name)
            XCTAssertEqual(today.from, reached, name)
            let second = PortionShare.targetProgress(reached: reached.progress, daysLeft: 3)
            XCTAssertGreaterThanOrEqual(today.stop.progress, second - 1e-6, name)
            XCTAssertLessThan(today.stop.progress, second + 0.05, name)
            XCTAssertFalse(today.toEnd, name)
            let painted = await model.showPortionStop(today.stop)
            XCTAssertTrue(painted, "\(name): the new day's stop is painted in this copy")
            XCTAssertEqual(model.portionStopState, .ahead, name)

            // The last day runs to the end of the book.
            let last = planner(portions, book, model, today: day(18))
            await last.open()
            let final = try XCTUnwrap(portions.today(book.fingerprint), name)
            XCTAssertEqual(final.day, day(18), name)
            XCTAssertTrue(final.toEnd, name)
            XCTAssertGreaterThan(final.stop.progress, 0.99, name)

            // A date of today: one day, so the whole rest.
            let todayOnly = try await model.previewFinishBy(day(15), from: start, startKind: .screen, today: day(15))
            XCTAssertTrue(todayOnly.toEnd, name)
            XCTAssertEqual(todayOnly.endsAt, "the end of the book", name)
        }
    }

    func testCancelDuringTheWalkInTheLongTXTLeavesTheOldStop() async throws {
        let (book, _, portions) = try prepare(file: try longChineseText(characters: 1_200_000))
        let model = try await show(book)
        try await seek(model, to: 0.3)
        let startPlace = try await model.portionStart()
        let start = try XCTUnwrap(startPlace)
        let preview = try await model.previewFinishBy(day(25), from: start, startKind: .screen, today: day(15))
        try portions.mark(book.fingerprint, preview: preview, basis: .plan, day: day(15), timeZone: tokyo)
        let old = try XCTUnwrap(portions.today(book.fingerprint))

        let next = planner(portions, book, model, today: day(16))
        let opening = Task { await next.open() }
        // Cancel as soon as the walk has started, before the page can answer.
        while next.phase != .placing { await Task.yield() }
        next.cancel()
        _ = await opening.value
        XCTAssertEqual(next.phase, .cancelled)
        XCTAssertEqual(portions.today(book.fingerprint), old, "Cancel leaves the stop that was there")
        XCTAssertEqual(next.phaseLine, .markedFor(day(15)))

        // Worked out again, it lands.
        await next.place()
        XCTAssertEqual(next.phase, .idle)
        XCTAssertEqual(portions.today(book.fingerprint)?.day, day(16))
    }
}
