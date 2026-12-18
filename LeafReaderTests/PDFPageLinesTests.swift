import PDFKit
import SwiftUI
import XCTest
@testable import LeafReader

/// iOS takes a contents page in a PDF for a table, and half a second after the page shows its
/// letters have no line and no place. Leaf prevents that in a way Apple does not document (see
/// `PDFPictureReader`), so a failure here after an update of iOS means iOS does it another way now.
@MainActor
final class PDFPageLinesTests: XCTestCase {
    @MainActor private struct Rig { let model: ReaderModel; let view: PDFView; let document: PDFDocument; let library: LibraryStore; let book: Book }
    private var window: UIWindow?
    private static let paper = CGRect(x: 0, y: 0, width: 420, height: 595)
    private static let names = ["The sea wall", "A lamp still lit", "Two old boats", "The ferry stops", "Bread and salt", "The long sand", "Blue doors", "A quiet street",
                                "The ladder lent", "Gulls at noon", "Rain by night", "The north rocks", "A letter home", "The last cart", "White paint", "Before breakfast"]

    private enum Page { case contents, picture, photo }
    private static func book(_ pages: [Page], password: String? = nil) -> Data {
        let format = UIGraphicsPDFRendererFormat()
        if let password { format.documentInfo = [kCGPDFContextUserPassword as String: password, kCGPDFContextOwnerPassword as String: password] }
        func draw(_ text: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat) { (text as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [.font: UIFont.systemFont(ofSize: size)]) }
        return UIGraphicsPDFRenderer(bounds: paper, format: format).pdfData { context in
            for (number, page) in pages.enumerated() {
                context.beginPage()
                switch page {
                case .contents:
                    draw("Contents", 40, 40, 22)
                    for (index, name) in names.enumerated() {
                        draw("Chapter \(index + 1)  \(name)", 40, 98 + CGFloat(index) * 28, 12)
                        draw("\(index * 13 + number + 1)", 360, 98 + CGFloat(index) * 28, 12)
                    }
                case .picture, .photo:
                    UIGraphicsImageRenderer(bounds: paper).image { image in
                        (page == .photo ? UIColor.systemTeal : .white).setFill(); image.fill(paper)
                        guard page == .picture else { return }
                        for (index, line) in PlainPDF.prose(page: number + 1, lines: 12, width: 34).enumerated() { draw(line, 40, 50 + CGFloat(index) * 30, 17) }
                    }.draw(in: paper)
                }
            }
        }
    }
    /// Opens the book in the surface the reader shows.
    private func open(_ data: Data, password: String? = nil) async throws -> Rig {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let disk = try LibraryDisk(root: root), source = root.appendingPathComponent("Pages.pdf")
        try data.write(to: source)
        let book = try disk.prepareImport(source, existing: [])
        try disk.save([book])
        let library = LibraryStore(root: root, seedSamples: false), model = ReaderModel(bookID: book.id, library: library, initialLocator: nil)
        let window = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene))
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 720)
        window.rootViewController = UIHostingController(rootView: PDFBookSurface(model: model, url: disk.fileURL(book), theme: .day))
        window.makeKeyAndVisible(); self.window = window
        addTeardownBlock { @MainActor [weak self] in
            self?.window?.isHidden = true; self?.window = nil
            try? FileManager.default.removeItem(at: root)
        }
        if let password {
            try await wait("the book asks for its password") { model.isLocked }
            model.unlockPDF("not this one"); XCTAssertTrue(model.isLocked); XCTAssertNotNil(model.pdfView?.document)
            model.unlockPDF(password)
        }
        try await wait("the book opens") { model.isReady && model.pdfView?.currentPage != nil }
        let view = try XCTUnwrap(model.pdfView)
        return Rig(model: model, view: view, document: try XCTUnwrap(view.document), library: library, book: book)
    }
    private func wait(_ what: String, seconds: Double = 10, _ done: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(done(), "Timed out: \(what)")
    }
    private func show(_ rig: Rig, page index: Int) async throws -> PDFPage {
        let page = try XCTUnwrap(rig.document.page(at: index))
        rig.view.go(to: page)
        try await Task.sleep(for: .seconds(3)) // iOS took up to 2.2 s to lose the lines.
        return page
    }
    /// The letters of a page that have no line, or whose line has no place.
    private static func lost(_ page: PDFPage) -> Int {
        let text = (page.string ?? "") as NSString
        return (0..<text.length).filter { index in
            guard !text.substring(with: NSRange(location: index, length: 1)).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            guard let selection = page.selection(for: NSRange(location: index, length: 1)) else { return true }
            selection.extendForLineBoundaries()
            let place = selection.bounds(for: page)
            return place.isEmpty || place.isInfinite || !place.minX.isFinite
        }.count
    }
    private static let guards = "On this iOS a contents page in a PDF loses its lines again: a held row selects pages of text, and Listen marks one letter. See PDFPictureReader."

    func testThisIOSReadsAPictureForLeaf() async throws {
        let reads = await PDFPictureReader.readsOwnPicture()
        XCTAssertTrue(reads, "This iOS does not give a page the text it reads on a copy of it. Leaf then opens PDFs as iOS shows them, and contents pages lose their lines. See PDFPictureReader.")
    }
    func testAContentsPageKeepsItsLines() async throws {
        let rig = try await open(Self.book([.contents, .contents, .contents])), unseen = try XCTUnwrap(PDFDocument(data: Self.book([.contents, .contents, .contents])))
        for index in 0..<3 {
            let page = try await show(rig, page: index)
            XCTAssertEqual(Self.lost(page), 0, "Letters without a line on page \(index + 1). \(Self.guards)")
            XCTAssertEqual(page.string, unseen.page(at: index)?.string, "The letters keep their order. \(Self.guards)")
            let row = CGPoint(x: 112, y: 595 - 98 - 6 * 28 - 8)
            XCTAssertEqual(page.selectionForWord(at: row)?.string, "Blue", Self.guards)
        }
    }
    func testAContentsPageKeepsItsLinesInABookWithAPassword() async throws {
        let rig = try await open(Self.book([.contents, .picture], password: "harbor"), password: "harbor")
        let page = try await show(rig, page: 0)
        XCTAssertEqual(Self.lost(page), 0, Self.guards)
        let picture = try await show(rig, page: 1)
        XCTAssertGreaterThan(picture.numberOfCharacters, 300, "The picture of a page is read")
    }
    /// Selects, highlights and reads aloud on a page that is only a picture.
    private func usePicture(_ rig: Rig, page index: Int, _ what: String) async throws {
        let page = try await show(rig, page: index)
        let lines = PlainPDF.prose(page: index + 1, lines: 12, width: 34)
        try await wait("\(what): iOS reads the picture") { page.numberOfCharacters > 0 }
        let word = try XCTUnwrap(lines[2].split(separator: " ").first.map(String.init))
        let selection = try XCTUnwrap(page.selectionForWord(at: CGPoint(x: 46, y: 595 - 50 - 60 - 10)), what)
        XCTAssertEqual(selection.string, word, what)
        rig.view.setCurrentSelection(selection, animate: false)
        let saved = try XCTUnwrap(rig.model.selectedAnnotationSelection(), what)
        XCTAssertEqual(saved.text, word, what)
        rig.view.clearSelection()
        let range = try XCTUnwrap(saved.pdfRanges.first)
        try rig.model.saveAnnotation(BookAnnotation(text: saved.text, locator: PDFLocator.page(index), chapter: "", fraction: 0, pdfRanges: [range]))
        XCTAssertEqual(page.annotations.filter { $0.userName?.hasPrefix("Leaf:") == true }.count, 1, "\(what): the highlight is drawn")
        let found = try await rig.model.readAloudPassage(at: PDFLocator.position(page: index, offset: 0)), passage = try XCTUnwrap(found)
        XCTAssertEqual(passage.locator, PDFLocator.position(page: index, offset: 0), "\(what): Listen reads this page")
        rig.model.highlightReadAloud(passage, range: NSRange(location: 0, length: 3), follow: false)
        let line = try XCTUnwrap(rig.view.highlightedSelections?.first, what)
        XCTAssertEqual(line.string?.trimmingCharacters(in: .whitespacesAndNewlines), lines[0], "\(what): Listen marks the line")
        rig.model.highlightReadAloud(nil, range: NSRange(location: 0, length: 0), follow: false)
    }
    func testAPictureOfAPageIsReadInABookWithText() async throws {
        let rig = try await open(Self.book([.contents, .photo, .picture, .picture, .contents]))
        try await usePicture(rig, page: 2, "after a photo")
        try await usePicture(rig, page: 3, "after another picture")
        for index in [0, 4] {
            let page = try await show(rig, page: index)
            XCTAssertEqual(Self.lost(page), 0, "Page \(index + 1). \(Self.guards)")
        }
        XCTAssertEqual(rig.document.page(at: 1)?.numberOfCharacters, 0, "A photo has no text")
    }
    func testABookOfPicturesIsReadAsIOSReadsIt() async throws {
        let rig = try await open(Self.book([.picture, .picture, .picture]))
        XCTAssertNil((rig.view as? ReaderPDFView)?.pictureReader, "Nothing is changed for a book of scans")
        try await usePicture(rig, page: 0, "book of scans")
        try await usePicture(rig, page: 2, "book of scans")
    }

    /// An iOS on which the check says no: books open as iOS shows them by itself, at once after the first time.
    func testWithoutAYesTheBookOpensAtOnceAndAsIOSShowsIt() async throws {
        let usual = PDFPictureCheck.shared, suite = "PDFPageLinesTests.\(UUID().uuidString)", defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { @MainActor in PDFPictureCheck.shared = usual; defaults.removePersistentDomain(forName: suite) }
        var asked = 0
        func takes(_ check: PDFPictureCheck) async throws -> (Double, Rig) {
            PDFPictureCheck.shared = check
            let start = Date(), rig = try await open(Self.book([.contents, .picture]))
            return (Date().timeIntervalSince(start), rig)
        }
        // No answer comes at all: the first book waits 3 seconds for it, no longer.
        let silent = PDFPictureCheck(defaults: defaults) { try? await Task.sleep(for: .seconds(60)); return false }
        let (longest, _) = try await takes(silent)
        XCTAssertGreaterThan(longest, 2.9); XCTAssertLessThan(longest, 5)
        XCTAssertFalse(silent.saysYes); XCTAssertFalse(silent.saysNo)
        // The answer is no: the first book waits for it, and it is remembered.
        let first = PDFPictureCheck(defaults: defaults) { asked += 1; try? await Task.sleep(for: .seconds(1)); return false }
        _ = try await takes(first)
        XCTAssertTrue(first.saysNo); XCTAssertEqual(asked, 1)
        // The next start of Leaf asks again, and no book waits for it.
        let next = PDFPictureCheck(defaults: defaults) { asked += 1; try? await Task.sleep(for: .seconds(60)); return false }
        next.start()
        let (time, rig) = try await takes(next)
        XCTAssertLessThan(time, 2, "The book opens without waiting"); XCTAssertEqual(asked, 2)
        XCTAssertNil((rig.view as? ReaderPDFView)?.pictureReader)
        let page = try await show(rig, page: 0), picture = try await show(rig, page: 1)
        XCTAssertGreaterThan(picture.numberOfCharacters, 300, "iOS reads the picture itself: the subscription is still there")
        XCTAssertGreaterThan(Self.lost(page), 0, "Left to itself this iOS keeps the lines of a contents page: PDFPictureReader may not be needed any more")
        // A later yes is for the books opened after it.
        let better = PDFPictureCheck(defaults: defaults) { true }
        better.start(); try await wait("the answer is yes") { better.saysYes && !better.saysNo }
        let (_, kept) = try await takes(better)
        XCTAssertNotNil((kept.view as? ReaderPDFView)?.pictureReader)
    }
}
