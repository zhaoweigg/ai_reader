import PDFKit
import UIKit

/// Keeps the lines of a PDF's pages, and still lets iOS read the pages that are only pictures.
///
/// PDFKit looks at every page it shows, for two things: text in a picture of a page, and tables.
/// Where it finds a table, such as a contents page, it lays the text of that page out again, and
/// the letters of the table lose their line and place until the file is opened again: a held row
/// then selects pages of text, and Listen marks one letter. PDFView starts this when it hears its
/// own `PDFViewVisiblePagesChanged`, so `ReaderPDFView` stops listening to that. Pages that are
/// only pictures are then read here, one at a time, by a view that is never on the screen.
///
/// Apple does not document any of this. `PDFPageLinesTests` fails when a new iOS does it another
/// way, and `PDFPictureCheck` asks the iOS that Leaf runs on before a PDF is opened this way.
@MainActor final class PDFPictureReader {
    private var looked: Set<Int> = []
    private var reading: Task<Void, Never>?

    /// Reads the pages that show and are only pictures. Each page is looked at once.
    func look(at book: ReaderPDFView) {
        guard reading == nil else { return }
        reading = Task { [weak self, weak book] in
            while !Task.isCancelled, let book, let page = self?.next(in: book) {
                guard !page.hasText else { continue }
                if let index = book.document?.index(for: page) { book.pictures.insert(index) }
                _ = await Self.read(page)
            }
            if !Task.isCancelled { self?.reading = nil }
        }
    }
    func stop() { reading?.cancel() }

    private func next(in book: PDFView) -> PDFPage? {
        guard let document = book.document else { return nil }
        return book.visiblePages.first { looked.insert(document.index(for: $0)).inserted }
    }

    /// A copy of the page goes in a document of its own, so the view shows no other page of the book.
    /// The copy and the page share their text: what iOS reads on one is there on the other.
    /// Each page has a new view: PDFKit takes the first page of a second document for the one it has seen.
    private static func read(_ page: PDFPage, seconds: Double = 3) async -> Bool {
        guard let copy = page.copy() as? PDFPage else { return false }
        let alone = PDFDocument()
        alone.insert(copy, at: 0)
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 200, height: 280))
        view.displayMode = .singlePage
        view.autoScales = true
        view.document = alone
        view.layoutIfNeeded()
        defer { view.document = nil }
        // Counted, not timed: while Leaf is in the background neither iOS nor this goes on.
        for _ in 0..<Int(seconds * 10) where !page.hasText {
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return false }
        }
        return page.hasText
    }

    /// Whether a page that is only a picture gets its text from here on this iOS, tried with a page made here.
    static func readsOwnPicture() async -> Bool {
        guard let page = PDFDocument(data: picture())?.page(at: 0) else { return false }
        return await read(page, seconds: 10)
    }
    private static func picture() -> Data {
        let paper = CGRect(x: 0, y: 0, width: 420, height: 595)
        let image = UIGraphicsImageRenderer(bounds: paper).image { context in
            UIColor.white.setFill(); context.fill(paper)
            for line in 0..<8 {
                ("The quiet harbor in the morning" as NSString).draw(at: CGPoint(x: 40, y: 60 + CGFloat(line) * 40),
                    withAttributes: [.font: UIFont.systemFont(ofSize: 20), .foregroundColor: UIColor.black])
            }
        }
        return UIGraphicsPDFRenderer(bounds: paper).pdfData { $0.beginPage(); image.draw(in: paper) }
    }
}

/// Asks the iOS that Leaf runs on whether `PDFPictureReader` can read a picture there, and remembers
/// the answer: a yes for this version of iOS, a no also only for this build of Leaf. Without a yes,
/// PDFs open the way iOS shows them by itself.
@MainActor final class PDFPictureCheck {
    static var shared = PDFPictureCheck()
    private let defaults: UserDefaults
    private let reads: () async -> Bool
    private var asking: Task<Void, Never>?
    private static let iOS = ProcessInfo.processInfo.operatingSystemVersionString
    private static let iOSAndLeaf = "\(iOS), \(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "")"

    init(defaults: UserDefaults = .standard, reads: @escaping () async -> Bool = PDFPictureReader.readsOwnPicture) {
        self.defaults = defaults; self.reads = reads
    }
    var saysYes: Bool { defaults.string(forKey: "pdf.readsPictures") == Self.iOS }
    var saysNo: Bool { defaults.string(forKey: "pdf.doesNotReadPictures") == Self.iOSAndLeaf }

    /// Called when Leaf has started: asks, or asks again after a no. Nothing waits for it here.
    func start() {
        guard !saysYes, asking == nil else { return }
        asking = Task(priority: .utility) {
            if await reads() {
                defaults.set(Self.iOS, forKey: "pdf.readsPictures")
                defaults.removeObject(forKey: "pdf.doesNotReadPictures")
            } else {
                defaults.set(Self.iOSAndLeaf, forKey: "pdf.doesNotReadPictures")
            }
            asking = nil
        }
    }
    /// Called before a PDF opens. It waits only while there is no answer yet, and 3 seconds at most.
    func answer() async {
        guard !saysYes, !saysNo else { return }
        start()
        let end = ContinuousClock.now + .seconds(3)
        while asking != nil, ContinuousClock.now < end, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(50)) }
    }
}

extension PDFPage {
    /// A page that is only a picture has no text until iOS has read it.
    var hasText: Bool { numberOfCharacters > 0 && string?.contains { !$0.isWhitespace } == true }
}

extension PDFDocument {
    /// Looks at a few pages: the one the book opens at, the first, the middle and the last. A book
    /// that is only scans has no text on any of them.
    func hasText(openingAt index: Int) -> Bool {
        [index, 0, pageCount / 2, pageCount - 1].contains { (0..<pageCount).contains($0) && page(at: $0)?.hasText == true }
    }
}
