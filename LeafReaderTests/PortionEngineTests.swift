import XCTest
import SwiftUI
import WebKit
@testable import LeafReader

/// Today's portion, Proof 1: a stop placed at a text offset is the same characters in every
/// text format, at every size and in both flows, after reopening, and in a TXT longer than
/// 400,000 characters; before/showing/past come in order; the stroke stands beside the stop's
/// line, over no text. Checked against books rendered by the real reader engine.
@MainActor
final class PortionEngineTests: XCTestCase {
    private var window: UIWindow?
    private var model: ReaderModel?
    private var store: LibraryStore?
    private let preferences = ReaderPreferences(fontSize: 19, lineHeight: 1.65, font: "Georgia", theme: .day, scrolling: false)
    private static let portrait = CGSize(width: 390, height: 720), landscape = CGSize(width: 844, height: 390)

    // MARK: Opening books

    private func prepare(_ name: String, fixtures: Bool = false) throws -> (Book, URL) {
        let source = fixtures
            ? Bundle(for: type(of: self)).url(forResource: name, withExtension: nil, subdirectory: "Fixtures")
            : Bundle.main.url(forResource: name, withExtension: nil, subdirectory: "Samples")
        return try prepare(file: try XCTUnwrap(source, "Missing test book: \(name)"))
    }
    private func prepare(file: URL) throws -> (Book, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let disk = try LibraryDisk(root: directory)
        let book = try disk.prepareImport(file, existing: [])
        try disk.save([book])
        store = LibraryStore(root: directory, seedSamples: false)
        addTeardownBlock { @MainActor [weak self] in
            self?.close(); self?.store = nil
            try? FileManager.default.removeItem(at: directory)
        }
        return (book, disk.fileURL(book))
    }
    private func close() {
        model?.webView?.stopLoading(); window?.isHidden = true; window = nil; model = nil
    }
    /// Opens the book as the reader screen does and loads the test helper into the page.
    private func show(_ book: Book, url: URL, locator: String? = nil, preferences: ReaderPreferences? = nil,
                      size: CGSize = portrait, preview: Bool = false) async throws -> ReaderModel {
        close()
        let model = ReaderModel(bookID: book.id, library: try XCTUnwrap(store), initialLocator: locator, isPreview: preview)
        self.model = model
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = UIHostingController(rootView: WebBookSurface(model: model, url: url, preferences: preferences ?? self.preferences))
        window.makeKeyAndVisible()
        self.window = window
        try await waitUntil("book opens", timeout: 60) { model.isReady || model.error != nil }
        XCTAssertNil(model.error)
        try await waitUntil("first place") { !model.locator.isEmpty }
        try await Task.sleep(for: .milliseconds(400))
        let helper = try XCTUnwrap(Bundle(for: type(of: self)).url(forResource: "portion-check", withExtension: "js", subdirectory: "Fixtures"))
        _ = try await model.webView?.evaluateJavaScript(String(contentsOf: helper, encoding: .utf8))
        return model
    }
    private func waitUntil(_ what: String, timeout: TimeInterval = 20, file: StaticString = #filePath, line: UInt = #line,
                           _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(condition(), "Timed out waiting for: \(what). Reader error: \(model?.error ?? "none")", file: file, line: line)
    }
    /// Waits until the reader has stayed at one place for a moment.
    /// Scroll: whether the last text of a chapter on screen ends above the screen's bottom edge.
    private static let chapterEndsOnScreen = """
        const view = document.querySelector('foliate-view');
        return (view?.renderer?.getContents?.() ?? []).some(({ doc }) => {
            const frame = doc?.defaultView?.frameElement?.getBoundingClientRect();
            if (!frame || !doc.body) return false;
            const walker = doc.createTreeWalker(doc.body, NodeFilter.SHOW_TEXT);
            let last = null;
            for (let node = walker.nextNode(); node; node = walker.nextNode()) if (node.data.trim()) last = node;
            if (!last) return false;
            const range = doc.createRange(); range.selectNodeContents(last);
            const rects = range.getClientRects();
            return rects.length > 0 && rects[rects.length - 1].bottom + frame.top <= innerHeight;
        });
        """
    private func settle(_ model: ReaderModel) async throws {
        var place = model.locator, since = Date()
        let deadline = Date().addingTimeInterval(10)
        while Date().timeIntervalSince(since) < 0.5, Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
            if model.locator != place { place = model.locator; since = Date() }
        }
    }
    @discardableResult
    private func js(_ model: ReaderModel, _ body: String, _ arguments: [String: Any] = [:]) async throws -> Any? {
        try await XCTUnwrap(model.webView).callAsyncJavaScript(body, arguments: arguments, in: nil, contentWorld: .page)
    }
    private func dictionary(_ value: Any?) throws -> [String: Any] { try XCTUnwrap(value as? [String: Any]) }
    private func payload(_ preferences: ReaderPreferences) -> [String: Any] { preferences.payload }
    /// A paragraph end, a sentence end and a mid-word offset in a portion's text.
    private func picks(_ model: ReaderModel, _ portion: PortionText) async throws -> [(kind: String, offset: Int)] {
        let value = try await js(model, "return PortionCheck.picks(text, paragraphs);", ["text": portion.text, "paragraphs": portion.paragraphEnds])
        let list = try XCTUnwrap(value as? [[String: Any]]).compactMap { item -> (String, Int)? in
            guard let kind = item["kind"] as? String, let offset = (item["offset"] as? NSNumber)?.intValue else { return nil }
            return (kind, offset)
        }
        XCTAssertGreaterThanOrEqual(list.count, 2, "Too few places to test in: \(portion.text.prefix(200))")
        return list
    }
    /// The squeezed text on each side of a place, read from the book's own DOM.
    private func around(_ model: ReaderModel, _ locator: String) async throws -> [String: Any] {
        try dictionary(try await js(model, "return await PortionCheck.around(locator);", ["locator": locator]))
    }
    private func milliseconds(_ duration: Duration) -> Int {
        Int(duration.components.seconds * 1000 + duration.components.attoseconds / 1_000_000_000_000_000)
    }
    private func squeezed(_ text: String) -> String { String(text.filter { !$0.isWhitespace }) }
    /// The characters of `portion` just before `offset`, squeezed, as many as `around` reads.
    private func expectedBefore(_ portion: PortionText, _ offset: Int) -> String {
        let units = Array(portion.text.utf16)
        let slice = String(decoding: units[max(0, offset - 120)..<offset], as: UTF16.self)
        return String(squeezed(slice).suffix(40))
    }
    /// The section's text before a place is the portion's text before its offset. Near a section's
    /// start the section holds fewer than 40 characters, and the portion continues from the one before.
    private func assertBefore(_ read: [String: Any], _ portion: PortionText, _ offset: Int, _ context: String,
                              file: StaticString = #filePath, line: UInt = #line) {
        let before = read["before"] as? String ?? "", expected = expectedBefore(portion, offset)
        XCTAssertTrue(before == expected || (before.count < 40 && !before.isEmpty && expected.hasSuffix(before)),
                      "\(context): DOM '\(before)' vs portion '\(expected)'", file: file, line: line)
    }
    private func lastCharacter(_ portion: PortionText, _ offset: Int) -> String {
        let units = Array(portion.text.utf16)
        return String(decoding: units[(offset - 1)..<offset], as: UTF16.self)
    }

    // MARK: Proof 1.1 and 1.2: the round trip in every text format

    func testStopIsTheSameCharactersInEveryTextFormatAfterReflowFlowRotationAndReopening() async throws {
        let books: [(String, Bool)] = [("The Art of Noticing.epub", false), ("RecapChapters.mobi", true), ("A Short History of Stars.fb2", false),
                                       ("A Field Guide to Slow Days.txt", false), ("Portion Notes.md", true), ("Density.html", true),
                                       ("Portion Letters.rtf", true)]
        var night = preferences; night.theme = .night; night.scrolling = true; night.fontSize = 32
        var paper = preferences; paper.theme = .paper; paper.fontSize = 12; paper.horizontalMargin = 36; paper.verticalMargin = 30
        for (name, fixtures) in books {
            let (book, url) = try prepare(name, fixtures: fixtures)
            var model = try await show(book, url: url)
            let start = try await model.portionStart()
            let from = try XCTUnwrap(start, "\(name): no first text on screen")
            let portion = try await model.portionText(from: from, limit: 4000)
            XCTAssertFalse(portion.text.isEmpty, name)
            XCTAssertFalse(portion.text.contains("\n\n"), "\(name): one line break per block boundary")
            XCTAssertEqual(portion.paragraphEnds, portion.paragraphEnds.sorted(), name)
            XCTAssertTrue(Set(portion.chapterEnds).isSubset(of: Set(portion.paragraphEnds)), "\(name): a chapter end is also a paragraph end")
            var placed: [(kind: String, offset: Int, place: PortionPlace, read: [String: Any])] = []
            for (kind, offset) in try await picks(model, portion) {
                let context = "\(name) \(kind) at \(offset)"
                let place = try await model.portionPlace(from: from, offset: offset)
                let found = try XCTUnwrap(place, "\(context): not matched")
                let read = try await around(model, found.locator)
                assertBefore(read, portion, offset, context)
                XCTAssertEqual(read["own"] as? String, lastCharacter(portion, offset), "\(context): the stop is in its last character's own text node")
                XCTAssertEqual(read["textNode"] as? Bool, true, context)
                XCTAssertGreaterThan(found.progress, from.progress - 1e-9, context)
                placed.append((kind, offset, found, read))
            }
            XCTAssertEqual(placed.map(\.place.progress), placed.map(\.place.progress).sorted(), "\(name): progress follows the text")

            // The same offsets name the same places in a reopened book, in Scroll, landscape, 32 pt, Night;
            // and in Pages, portrait, 12 pt, Paper, wide margins. Each stop is painted beside its own line.
            for (layout, size) in [(night, Self.landscape), (paper, Self.portrait)] {
                model = try await show(book, url: url, preferences: layout, size: size)
                for item in placed {
                    let context = "\(name) \(item.kind) scrolling=\(layout.scrolling) size=\(layout.fontSize)"
                    let again = try await model.portionPlace(from: from, offset: item.offset)
                    XCTAssertEqual(again, item.place, context)
                    let read = try await around(model, item.place.locator)
                    XCTAssertEqual(read["before"] as? String, item.read["before"] as? String, context)
                    XCTAssertEqual(read["after"] as? String, item.read["after"] as? String, context)
                    let shown = await model.showPortionStop(item.place)
                    XCTAssertTrue(shown, context)
                    model.send("navigate", value: item.place.locator)
                    try await waitUntil("\(context): stop on screen") { model.portionStopState == .showing }
                    try await settle(model)
                    try await assertStrokeBeside(model, item.place, theme: layout.theme, context: context)
                }
            }
        }
    }

    private func assertStrokeBeside(_ model: ReaderModel, _ place: PortionPlace, theme: ReadingTheme, context: String,
                                    file: StaticString = #filePath, line: UInt = #line) async throws {
        let mark = try dictionary(try await js(model, "return PortionCheck.beside(locator);", ["locator": place.locator]))
        XCTAssertEqual(mark["painted"] as? Bool, true, "\(context): \(mark)", file: file, line: line)
        XCTAssertEqual(mark["sameLine"] as? Bool, true, "\(context): \(mark)", file: file, line: line)
        XCTAssertEqual(mark["sameColumn"] as? Bool, true, "\(context): \(mark)", file: file, line: line)
        XCTAssertEqual(mark["inMargin"] as? Bool, true, "\(context): \(mark)", file: file, line: line)
        XCTAssertEqual((mark["covers"] as? NSNumber)?.intValue, 0, "\(context): the stroke covers text \(mark)", file: file, line: line)
        XCTAssertEqual(mark["fill"] as? String, theme.accentHex, "\(context)", file: file, line: line)
    }

    // MARK: Proof 1.2 and 1.4: long TXT files

    /// A generated TXT of about `characters` UTF-16 units: Chinese paragraphs between blank lines,
    /// or unpunctuated Latin lines with single line breaks (one block of thousands of `<br>`).
    private func longText(chinese: Bool, characters: Int) throws -> URL {
        var generator = SeededGenerator(seed: chinese ? 3 : 5)
        var lines: [String] = [], count = 0
        let phrases = ["清晨的雾气慢慢散开", "他把信折好放进口袋", "河边的柳树轻轻摇动", "远处传来火车的汽笛声", "她在窗前坐了很久",
                       "街角的书店还亮着灯", "我们沿着小路走回家", "桌上的茶已经凉了", "风从山那边吹过来", "孩子们在院子里奔跑"]
        let words = "river stone lantern harbour quiet evening window letter garden morning bridge train orchard candle shadow".split(separator: " ")
        while count < characters {
            let line = chinese
                ? "　　" + (0..<Int.random(in: 4...9, using: &generator)).map { _ in phrases.randomElement(using: &generator)! }.joined(separator: "，") + "。"
                : (0..<Int.random(in: 8...16, using: &generator)).map { _ in String(words.randomElement(using: &generator)!) }.joined(separator: " ")
            lines.append(line); count += line.utf16.count + 2
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .appendingPathComponent(chinese ? "长篇测试.txt" : "Long Unpunctuated.txt")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try lines.joined(separator: chinese ? "\n\n" : "\n").write(to: file, atomically: true, encoding: .utf8)
        addTeardownBlock { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        return file
    }

    func testLongTXTPastFourHundredThousandCharactersRoundTripsQuicklyAndCancels() async throws {
        var timings: [String] = []
        for chinese in [true, false] {
            let name = chinese ? "Chinese TXT" : "unpunctuated TXT"
            let (book, url) = try prepare(file: try longText(chinese: chinese, characters: 1_200_000))
            let model = try await show(book, url: url, preferences: preferences)
            model.send("seek", value: 0.6)
            try await waitUntil("\(name): seek") { model.fraction > 0.55 }
            try await settle(model)

            // A minutes preview: the first text on screen, the text from there, the stop's place.
            let clock = ContinuousClock()
            var start: PortionPlace?, portion: PortionText?, stop: PortionPlace?
            let minutes = try await clock.measure {
                start = try await model.portionStart()
                portion = try await model.portionText(from: try XCTUnwrap(start), limit: 12000)
                let offset = try XCTUnwrap(portion?.paragraphEnds.last(where: { $0 < 9000 }))
                stop = try await model.portionPlace(from: try XCTUnwrap(start), offset: offset)
            }
            let from = try XCTUnwrap(start), text = try XCTUnwrap(portion), placed = try XCTUnwrap(stop)
            let before = try await js(model, """
                const view = document.querySelector('foliate-view'), target = view.resolveCFI(locator);
                const { doc } = view.renderer.getContents().find(item => item.index === target.index);
                const point = target.anchor(doc), range = doc.createRange();
                range.setStart(doc.body, 0); range.setEnd(point.startContainer, point.startOffset);
                return range.toString().length;
                """, ["locator": from.locator]) as? NSNumber
            XCTAssertGreaterThan(before?.intValue ?? 0, 400_000, "\(name): the start is past the old 400,000-character walk")
            XCTAssertEqual(text.text.utf16.count, 12000, name)
            for (kind, offset) in try await picks(model, text) {
                let place = try await model.portionPlace(from: from, offset: offset)
                let found = try XCTUnwrap(place, "\(name) \(kind): not matched")
                let read = try await around(model, found.locator)
                assertBefore(read, text, offset, "\(name) \(kind)")
                XCTAssertEqual(read["own"] as? String, lastCharacter(text, offset), "\(name) \(kind)")
            }
            let shownStop = await model.showPortionStop(placed)
            XCTAssertTrue(shownStop, name)
            XCTAssertEqual(model.portionStopState, .ahead, name)

            // A date preview: the first paragraph end at or after 85%, from the start.
            var target: (place: PortionPlace, toEnd: Bool)?
            let date = try await clock.measure { target = try await model.portionTarget(atProgress: 0.85, notBefore: from) }
            let reached = try XCTUnwrap(target, name)
            XCTAssertFalse(reached.toEnd, name)
            XCTAssertGreaterThanOrEqual(reached.place.progress, 0.85 - 1e-6, name)
            XCTAssertLessThan(reached.place.progress, 0.86, name)
            let end = try await around(model, reached.place.locator)
            // A paragraph end: the character before it ends a line, and the next line follows.
            if chinese { XCTAssertEqual(end["own"] as? String, "。", name) }
            else { XCTAssertTrue((end["own"] as? String)?.first?.isLetter == true, "\(name): \(end)") }
            let units = try await js(model, """
                const view = document.querySelector('foliate-view'), target = view.resolveCFI(locator);
                const { doc } = view.renderer.getContents().find(item => item.index === target.index);
                const point = target.anchor(doc), node = point.startContainer;
                return { atNodeEnd: point.startOffset === node.length,
                    next: node.nextSibling?.nodeName ?? node.parentNode.nextSibling?.nodeName ?? null };
                """, ["locator": reached.place.locator]) as? [String: Any]
            XCTAssertEqual(units?["atNodeEnd"] as? Bool, true, "\(name): \(String(describing: units))")
            // The end of the book runs to its last character.
            let last = try await model.portionTarget(atProgress: 1, notBefore: from)
            XCTAssertEqual(last?.toEnd, true, name)
            let bookEnd = try await around(model, try XCTUnwrap(last?.place.locator))
            XCTAssertEqual(bookEnd["afterLength"] as? Int, 0, name)

            // Cancel: in the page, the walk stops and answers nothing; in Swift, a cancelled task throws.
            let cancelled = try await js(model, """
                const pending = window.Leaf.portionAtProgress({ progress: 0.999, after: start, id: 'cancel' });
                window.Leaf.cancelPortion({ id: 'cancel' });
                return { value: await pending };
                """, ["start": ["locator": from.locator, "progress": from.progress]]) as? [String: Any]
            XCTAssertTrue(cancelled?["value"] is NSNull || cancelled?["value"] == nil, "\(name): \(String(describing: cancelled))")
            let task = Task { try await model.portionTarget(atProgress: 0.999, notBefore: from) }
            task.cancel()
            do { _ = try await task.value; XCTFail("\(name): a cancelled date preview answered") } catch is CancellationError { }

            timings.append("\(name): minutes preview \(milliseconds(minutes)) ms, date preview \(milliseconds(date)) ms")
            XCTAssertLessThan(minutes, .seconds(1), "\(name): minutes preview")
            XCTAssertLessThan(date, .seconds(4), "\(name): date preview")
        }
        print("PORTION-TIMINGS " + timings.joined(separator: "; "))
        let attachment = XCTAttachment(string: timings.joined(separator: "\n"))
        attachment.name = "Portion timings"; attachment.lifetime = .keepAlways
        add(attachment)
    }

    // MARK: Proof 1.3: before, showing and past

    func testBeforeShowingAndPastComeOnceEachWhileTurningPagesInBothFlows() async throws {
        for (name, fixtures) in [("The Art of Noticing.epub", false), ("Portion Notes.md", true)] {
            for scrolling in [false, true] {
                let context = "\(name) scrolling=\(scrolling)"
                let (book, url) = try prepare(name, fixtures: fixtures)
                var layout = preferences; layout.scrolling = scrolling
                let model = try await show(book, url: url, preferences: layout)
                let start = try await model.portionStart()
                let from = try XCTUnwrap(start, context)
                let portion = try await model.portionText(from: from, limit: 3000)
                let offset = try XCTUnwrap(portion.paragraphEnds.first { $0 > 1600 }, context)
                let stop = try await model.portionPlace(from: from, offset: offset)
                let place = try XCTUnwrap(stop, context)
                var reading: [PortionStopState] = [], feet: [Bool] = [], chapterEnds: [Bool] = []
                model.onPortionReading = { reading.append($0) }
                let shown = await model.showPortionStop(place)
                XCTAssertTrue(shown, context)
                XCTAssertEqual(model.portionStopState, .ahead, context)
                var turns = 0
                while turns < 30, reading.filter({ $0 == .past }).count < 2 {
                    let before = model.locator
                    _ = try await js(model, "await window.Leaf.command({action:'next'});")
                    try await waitUntil("\(context): page turn") { model.locator != before }
                    try await settle(model)
                    if model.portionStopState == .showing {
                        feet.append(model.portionStopHasFoot)
                        let ends = try await js(model, Self.chapterEndsOnScreen)
                        chapterEnds.append(ends as? Bool ?? false)
                    }
                    turns += 1
                }
                let runs = reading.reduce(into: [PortionStopState]()) { if $0.last != $1 { $0.append($1) } }
                XCTAssertEqual(runs.drop { $0 == .ahead }.first, .showing, "\(context): \(reading)")
                XCTAssertEqual(Array(runs.drop { $0 == .ahead }), [.showing, .past], "\(context): \(reading)")
                XCTAssertEqual(model.portionStopState, .past, context)
                XCTAssertFalse(feet.isEmpty, context)
                // Pages leaves the foot margin free under every page. Scroll runs text to the bottom
                // edge, unless the chapter's text ends on screen, which depends on the screen's height.
                if scrolling {
                    for (foot, ends) in zip(feet, chapterEnds) where foot { XCTAssertTrue(ends, "\(context): a foot only under a chapter's end: \(feet) \(chapterEnds)") }
                } else {
                    XCTAssertTrue(feet.contains(true), "\(context): \(feet)")
                }
                // Reading back to the stop shows it again, and the start is ahead of it.
                model.send("navigate", value: place.locator)
                try await waitUntil("\(context): back at the stop") { model.portionStopState == .showing }
                model.send("navigate", value: from.locator)
                try await waitUntil("\(context): back at the start") { model.portionStopState == .ahead }
            }
        }
        // No foot margin: the stroke shows and the words do not.
        let (book, url) = try prepare("The Art of Noticing.epub")
        var flush = preferences; flush.verticalMargin = 0
        let model = try await show(book, url: url, preferences: flush)
        let start = try await model.portionStart()
        let from = try XCTUnwrap(start)
        let portion = try await model.portionText(from: from, limit: 600)
        let stop = try await model.portionPlace(from: from, offset: try XCTUnwrap(portion.paragraphEnds.first))
        let shownFlush = await model.showPortionStop(try XCTUnwrap(stop))
        XCTAssertTrue(shownFlush)
        XCTAssertEqual(model.portionStopState, .showing)
        XCTAssertFalse(model.portionStopHasFoot)
        try await assertStrokeBeside(model, try XCTUnwrap(stop), theme: .day, context: "vertical margin 0")
    }

    // MARK: Proof 1.5: the stroke

    func testStrokeStandsBesideTheStopLineAtEverySizeAndThemeWithHighlightsAndDenseNotes() async throws {
        for (name, size) in [("Footnotes.epub", Self.portrait), ("Footnotes.epub", Self.landscape), ("The Art of Noticing.epub", Self.landscape)] {
            let (book, url) = try prepare(name, fixtures: name == "Footnotes.epub")
            let model = try await show(book, url: url, size: size)
            let start = try await model.portionStart()
            let from = try XCTUnwrap(start, name)
            let portion = try await model.portionText(from: from, limit: 2000)
            let picked = try await picks(model, portion)
            // A sentence end on a page with note references, highlighted up to the stop.
            let offset = try XCTUnwrap(picked.first { $0.kind == "sentence" }?.offset ?? picked.first?.offset)
            let stop = try await model.portionPlace(from: from, offset: offset)
            let place = try XCTUnwrap(stop, name)
            let highlightValue = try await js(model, """
                const view = document.querySelector('foliate-view'), target = view.resolveCFI(locator);
                const { doc, index } = view.renderer.getContents().find(item => item.index === target.index);
                const end = target.anchor(doc), range = doc.createRange();
                range.setStart(end.startContainer, Math.max(0, end.startOffset - 12)); range.setEnd(end.startContainer, end.startOffset);
                const value = view.getCFI(index, range);
                await window.Leaf.setAnnotations({ items: [{ id: 'portion-highlight', value, color: '#F2B84B' }] });
                return value;
                """, ["locator": place.locator])
            let highlight = try XCTUnwrap(highlightValue as? String)
            let shown = await model.showPortionStop(place)
            XCTAssertTrue(shown, name)
            let sweep = try await js(model, """
                const sleep = ms => new Promise(resolve => setTimeout(resolve, ms)), rows = [];
                const view = document.querySelector('foliate-view');
                for (const scrolling of [false, true]) {
                    for (let size = 12; size <= 32; size++) {
                        window.Leaf.applyPreferences({ ...base, scrolling, fontSize: size });
                        await sleep(160);
                        const mark = PortionCheck.beside(locator);
                        // A tap on the highlight still reaches the highlight; the stroke takes no taps.
                        const content = view.renderer.getContents().find(item => item.index === view.resolveCFI(locator).index);
                        const highlightRect = content.overlayer.element.querySelector('[data-leaf-highlight] rect');
                        const strokeRect = content.overlayer.element.querySelector('[data-leaf-portion-stop] rect');
                        const centre = rect => ({ x: +rect.getAttribute('x') + +rect.getAttribute('width') / 2, y: +rect.getAttribute('y') + +rect.getAttribute('height') / 2 });
                        const onHighlight = highlightRect ? content.overlayer.hitTest(centre(highlightRect))[0] : null;
                        const onStroke = strokeRect ? content.overlayer.hitTest(centre(strokeRect))[0] ?? null : 'none';
                        rows.push({ scrolling, size, ...mark, onHighlight, onStroke });
                    }
                }
                return rows;
                """, ["base": payload(preferences), "locator": place.locator])
            let rows = try XCTUnwrap(sweep as? [[String: Any]])
            XCTAssertEqual(rows.count, 42, name)
            for row in rows {
                let context = "\(name) \(size) \(row)"
                XCTAssertEqual(row["painted"] as? Bool, true, context)
                XCTAssertEqual(row["sameLine"] as? Bool, true, context)
                XCTAssertEqual(row["sameColumn"] as? Bool, true, context)
                XCTAssertEqual(row["inMargin"] as? Bool, true, context)
                XCTAssertEqual((row["covers"] as? NSNumber)?.intValue, 0, context)
                XCTAssertEqual(row["onHighlight"] as? String, highlight, context)
                XCTAssertTrue(row["onStroke"] is NSNull, context)
            }
            // Every theme's accent.
            for theme in ReadingTheme.allCases {
                var layout = preferences; layout.theme = theme
                let fill = try await js(model, """
                    window.Leaf.applyPreferences(base);
                    await new Promise(resolve => setTimeout(resolve, 160));
                    return PortionCheck.stroke()[0]?.fill ?? null;
                    """, ["base": payload(layout)]) as? String
                XCTAssertEqual(fill, theme.accentHex, "\(name) \(theme)")
            }
        }
    }

    // MARK: Lazy chapters, unmatched places, fixed layout, previews

    func testAStopInAnUnloadedChapterLoadsNothingAndAnUnmatchedOneIsNotPainted() async throws {
        let (book, url) = try prepare("The Art of Noticing.epub")
        let model = try await show(book, url: url)
        let start = try await model.portionStart()
        let from = try XCTUnwrap(start)
        // The text runs through later chapters, read from detached copies.
        let portion = try await model.portionText(from: from, limit: 6000)
        XCTAssertGreaterThanOrEqual(portion.chapterEnds.count, 2, "\(portion.chapterEnds)")
        let offset = try XCTUnwrap(portion.paragraphEnds.first { $0 > portion.chapterEnds[1] })
        let stop = try await model.portionPlace(from: from, offset: offset)
        let place = try XCTUnwrap(stop)
        let loaded = "return document.querySelector('foliate-view').renderer.getContents().map(item => item.index);"
        let before = try await js(model, loaded) as? [Int]
        let shown = await model.showPortionStop(place)
        XCTAssertTrue(shown)
        let after = try await js(model, loaded) as? [Int]
        XCTAssertEqual(after, before, "Showing a stop loads no chapter")
        let strokesBefore = try await js(model, "return PortionCheck.stroke().length;") as? Int
        XCTAssertEqual(strokesBefore, 0)
        XCTAssertEqual(model.portionStopState, .ahead)
        // Reading on to it paints it when its chapter loads.
        model.send("navigate", value: place.locator)
        try await waitUntil("stop's chapter") { model.portionStopState == .showing }
        try await settle(model)
        try await assertStrokeBeside(model, place, theme: .day, context: "after its chapter loaded")

        // A place that does not exist in this copy: nothing painted, no state.
        let unmatched = PortionPlace(locator: "epubcfi(/6/4!/4/400/1:3)", progress: 0.5)
        let matched = await model.showPortionStop(unmatched)
        XCTAssertFalse(matched)
        XCTAssertNil(model.portionStopState)
        let strokesUnmatched = try await js(model, "return PortionCheck.stroke().length;") as? Int
        XCTAssertEqual(strokesUnmatched, 0)
        let notMatched = try await model.portionPlace(from: unmatched, offset: 10)
        XCTAssertNil(notMatched)
        // Clearing removes the stroke.
        let shownAgain = await model.showPortionStop(place)
        XCTAssertTrue(shownAgain)
        _ = await model.showPortionStop(nil)
        XCTAssertNil(model.portionStopState)
        let strokesCleared = try await js(model, "return PortionCheck.stroke().length;") as? Int
        XCTAssertEqual(strokesCleared, 0)

        // A preview does nothing.
        let preview = try await show(book, url: url, preview: true)
        let previewStart = try await preview.portionStart()
        XCTAssertNil(previewStart)
        let previewShown = await preview.showPortionStop(place)
        XCTAssertFalse(previewShown)

        // A fixed-layout book (a comic) answers nothing.
        let (comic, comicURL) = try prepare("Panels.cbz", fixtures: true)
        let fixed = try await show(comic, url: comicURL)
        let fixedStart = try await fixed.portionStart()
        XCTAssertNil(fixedStart)
        let fixedShown = await fixed.showPortionStop(place)
        XCTAssertFalse(fixedShown)
        let fixedTarget = try await fixed.portionTarget(atProgress: 0.5, notBefore: place)
        XCTAssertNil(fixedTarget)
    }
}

/// A small deterministic generator, so generated books are the same on every run.
private struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed &* 0x9E3779B97F4A7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58476D1CE4E5B9
        value = (value ^ (value >> 27)) &* 0x94D049BB133111EB
        return value ^ (value >> 31)
    }
}
