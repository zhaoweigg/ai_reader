import Combine
import SwiftUI
import WebKit
import PDFKit
import OSLog

@MainActor
final class ReaderModel: NSObject, ObservableObject {
    @Published var isReady = false
    @Published var error: String?
    @Published var isLocked = false
    @Published var chapterTitle = ""
    @Published var locator = ""
    @Published var fraction = 0.0
    /// Where the screen starts as a fraction of the book. `fraction` is the page's end in Pages.
    private(set) var pageStartFraction = 0.0
    @Published var chapters: [Chapter] = []
    @Published private(set) var currentChapterID: String?
    @Published var searchResults: [BookSearchResult] = []
    @Published var isSearching = false
    @Published var hasSearched = false
    @Published var controlsVisible = false
    @Published var selectionRequest: ReaderSelectionRequest?
    @Published var listeningRequest: ReaderListeningRequest?
    @Published var annotationDraft: BookAnnotation?
    /// A note opened from a reference on the page; the page itself does not move.
    @Published var footnote: ReaderFootnote?
    @Published var earlierMentionsRequest: ReaderEarlierMentionsRequest?
    var annotationStartsWithVoice = false
    @Published var annotationError: String?
    @Published private(set) var liveSelection: ReadingChatContext?
    /// Where reading was before a jump (progress bar, Contents, Search, a saved
    /// passage). The first spot is kept across further jumps until the reader
    /// returns to it, dismisses it, or the book reloads.
    struct ReturnPoint: Equatable {
        let locator: String; let fraction: Double; let label: String
        /// Set once the reader has moved away; relocates that still report the
        /// spot while the jump is landing must not take the point down.
        var left = false
        var isEarlierMentions = false
        var pdfPosition: ReaderPDFView.EarlierMentionsPosition?
    }
    @Published private(set) var returnPoint: ReturnPoint?
    private var returning = false
    /// Set when the book reopened at its last reading stop long enough after it: the
    /// stop a recap is offered for. Reading on, or dismissing the offer, clears it.
    @Published var recapInvitation: ReadingMarker?
    /// The text of the screen the reader is on, kept while Ask Leaf shows a recap.
    @Published var readingPage: BookTextSpan?
    /// The place `readingPage` was resolved for; it says nothing about another page.
    var readingPageLocator = ""
    /// A reading stop old enough for an offer, until the open book confirms it reopened there.
    var recapCandidate: ReadingMarker?
    private var selectedWebText = ""
    private var selectedWebLocator: String?
    private var selectedWebChapter: String?
    private var selectedWebPreceding: String?
    private var selectedWebFollowing: String?
    private var selectedWebProgress: Double?
    private var selectionTooLong = false
    private var renderedPDFAnnotations: [(PDFPage, PDFAnnotation)] = []
    private var renderedPDFPages: Set<Int> = []
    private var renderedPDFValues: [BookAnnotation] = []
    /// Pages with something saved on them that had no text when it was to be drawn.
    private var unreadPDFPages: Set<Int> = []
    private(set) var pictureWait: Task<Void, Never>?
    @Published private(set) var reloadID = UUID()
    /// Today's portion: where the screen is against today's stop, and whether the foot
    /// margin is free for its label (ReaderModel+Portion.swift). Nil without a stop.
    @Published var portionStopState: PortionStopState?
    @Published var portionStopHasFoot = false
    /// Called for each settled page turn or scroll while a stop is shown.
    var onPortionReading: ((PortionStopState) -> Void)?
    /// The stop shown in this book, painted again when the reader reloads.
    var portionStop: PortionPlace?
    /// Called for each jump (the slider, Contents, a link, a way back), which never counts as reading through the stop.
    var onPortionJump: (() -> Void)?
    /// A portion marked here, in this sitting (the sheet's Mark my stop).
    var onPortionMarked: ((TodaysPortion) -> Void)?
    /// What the last minutes preview counted, for the sheet's pace note.
    var lastPortionPlacement: Placement?
    /// Listen in this reader: while it plays, a portion can start at the sentence being spoken (TP-9).
    weak var listenSession: ReadAloudSession?
    /// A fixed-layout book or comic: Today's portion is not offered.
    @Published private(set) var isFixedLayout = false
    let bookID: UUID
    let library: LibraryStore
    let initialLocator: String?
    /// A preview from Where I read: the book shows at a remembered place, and nothing about it
    /// changes. No saved place, last-read time, Finished, Recap stop or listening is written.
    let isPreview: Bool
    weak var webView: WKWebView?
    weak var pdfView: PDFView?
    var preferences: ReaderPreferences?
    private var readingClearance: CGFloat = 0
    /// Where I read: narration is playing, so positions come from speech and not from the page.
    var isListening = false
    /// Where I read: what the journal keeps about this book, and where its sections start.
    var placeEdition: PlaceEdition?
    var placeSections: [Double] = []
    /// Where Where I read's first sitting picks up: the saved place the book opened at. Cleared by
    /// the first reading reported, and by any jump; a remembered place (Read from here) has none.
    var placeResumedAt: Double?
    var placeOutlineRequested = false
    /// Reading statistics: narration's state, followed in the background as well.
    var historyListen: AnyCancellable?
    /// Reading statistics: touches that began on the book, and Scroll's one-confirmation-per-drag gate.
    var historyTouches = 0
    var historyScrollGate = ScrollTurnGate()

    func setReadingClearance(_ height: CGFloat) {
        let next = max(0, height.isFinite ? height : 0)
        guard abs(next - readingClearance) > 0.5 else { return }
        readingClearance = next
        applyReadingClearance()
    }
    private func applyReadingClearance() {
        if let pdf = pdfView as? ReaderPDFView { pdf.readingClearance = readingClearance }
        else if isReady { evaluate("setReadingClearance", ["height": readingClearance]) }
    }
    var spokenHighlightLocator: String?
    /// Set before a PDF jump, so the page change it causes is not counted as reading.
    var pdfJumpPending = false
    /// Where opening the PDF, going to a place in it, Follow or one of its links last left it.
    /// PDFKit can report the page later, and more than once for one move; a change of page found
    /// at this very spot is not a page the reader turned.
    var pdfMovedOffset: CGPoint?
    /// The first unread PDF page for this sitting, seeded from the library's saved place.
    var pdfPortionReadingIndex = 0
    var spokenHighlightView: ObjectIdentifier?
    /// What covers the book from below, and for a PDF from above, while Leaf reads aloud.
    var spokenBottomClearance: CGFloat = 0 { didSet { applySpokenClearance() } }
    var spokenTopClearance: CGFloat = 0 { didSet { applySpokenClearance() } }
    /// The same for the way-back pill over a PDF. It comes and goes by itself.
    var spokenPillClearance: CGFloat = 0 { didSet { applySpokenClearance() } }
    private func applySpokenClearance() {
        guard let view = pdfView as? ReaderPDFView else { return }
        view.spokenPill = spokenPillClearance
        view.spokenClearance = UIEdgeInsets(top: spokenTopClearance, left: 0, bottom: spokenBottomClearance, right: 0)
    }
    private var searchGeneration = UUID().uuidString
    private var lastAutomaticRecovery: Date?
    private var memoryWarningObserver: NSObjectProtocol?
    private var pdfSelectionObserver: NSObjectProtocol?
    private var initialPDFPage: Int?
    private var memoryWarningCount = 0
    private static let logger = Logger(subsystem: "com.weizhao.leafreader", category: "ReaderLifecycle")

    /// `returnsToSaved`: opened at a remembered place (Read from here), so the saved place
    /// is offered as the way back, like any jump; Recap keeps its stop until the reader stays.
    init(bookID: UUID, library: LibraryStore, initialLocator: String?, isPreview: Bool = false, returnsToSaved: Bool = false) {
        self.bookID = bookID; self.library = library; self.initialLocator = initialLocator; self.isPreview = isPreview
        super.init()
        locator = initialLocator ?? library.book(bookID)?.locator ?? ""
        fraction = library.book(bookID)?.progress ?? 0
        pageStartFraction = fraction
        if let book, book.format == .pdf { pdfPortionReadingIndex = PDFLocator.pageIndex(book.locator) ?? 0 }
        if initialLocator == nil, library.book(bookID)?.locator.isEmpty == false { placeResumedAt = fraction }
        if returnsToSaved, !isPreview, let book = library.book(bookID), !book.locator.isEmpty, book.locator != initialLocator {
            returnPoint = ReturnPoint(locator: book.locator, fraction: book.progress,
                                      label: "\(ReadingStatus.percent(book.progress, finished: book.isFinished))%")
            markJumpPending()
        }
        // Read before opening moves the saved place: a relocation on the way in is not reading.
        // Opening at a bookmark or a search result is a jump, not a return to the stop.
        if initialLocator == nil, let book = library.book(bookID), RecapPolicy.offers(book.readingMarker, book: book) { recapCandidate = book.readingMarker }
        memoryWarningObserver = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.memoryWarningCount += 1
                Self.logger.warning("Received system memory warning; clearing search results.")
                self.search("")
            }
        }
    }
    deinit {
        if let memoryWarningObserver { NotificationCenter.default.removeObserver(memoryWarningObserver) }
        if let pdfSelectionObserver { NotificationCenter.default.removeObserver(pdfSelectionObserver) }
    }
    var book: Book? { library.book(bookID) }
    var isBookmarked: Bool { displayedBookmark != nil }

    private var displayedBookmark: BookBookmark? {
        guard !locator.isEmpty, let book else { return nil }
        if let exact = book.bookmarks.lazy.filter({ $0.locator == self.locator }).min(by: { $0.id.uuidString < $1.id.uuidString }) {
            return exact
        }
        guard book.format != .pdf, !isFixedLayout, let range = BookCFI.displayedRange(locator) else { return nil }
        // Reflow changes the visible range CFI. Use saved text positions in that
        // range and choose the first in reading order when several are visible.
        return book.bookmarks.lazy.compactMap { bookmark -> (BookBookmark, BookCFI)? in
            guard let start = BookCFI(bookmark.locator), range.contains(start) else { return nil }
            return (bookmark, start)
        }.min {
            if $0.1 != $1.1 { return $0.1 < $1.1 }
            return $0.0.id.uuidString < $1.0.id.uuidString
        }?.0
    }
    /// At most 99% until the book is finished.
    var positionLabel: String { "\(ReadingStatus.percent(fraction, finished: library.book(bookID)?.isFinished == true))%" }
    /// Listening moved on: the book was read now. The place itself follows the page as usual.
    func noteListening() { if !isPreview { library.noteReading(bookID, at: fraction, atEnd: false) } }
    func reload() {
        library.flush()
        dismissEarlierMentions()
        error = nil; isReady = false; isSearching = false; selectedWebText = ""; liveSelection = nil
        currentChapterID = nil; returnPoint = nil
        selectedWebLocator = nil; selectedWebChapter = nil
        selectedWebPreceding = nil; selectedWebFollowing = nil; selectedWebProgress = nil
        searchGeneration = UUID().uuidString
        searchResults = []; hasSearched = false
        placeSections = []; placeOutlineRequested = false
        portionStopState = nil; portionStopHasFoot = false
        if !isPreview { library.places?.stop() }
        reloadID = UUID()
    }
    func webProcessTerminated(_ view: WKWebView, now: Date = Date()) {
        guard webView === view else { return }
        Self.logger.error("WebKit reader process stopped; observed native memory warnings: \(self.memoryWarningCount, privacy: .public). Termination cause is unavailable.")
        webView = nil
        // WebKit does not supply a termination cause here. One recovery also
        // handles a suspended process being reclaimed while Leaf is backgrounded.
        if let lastAutomaticRecovery, now.timeIntervalSince(lastAutomaticRecovery) < 60 {
            isReady = false; isSearching = false
            error = "The book renderer stopped again. Reload to continue from your saved place."
        } else {
            lastAutomaticRecovery = now
            reload()
        }
    }
    func readingChatContext() async throws -> ReadingChatContext? {
        guard isReady, !isLocked, error == nil else { throw ChatError.configuration("Wait for the book to finish opening before asking about it.") }
        let title = book?.title ?? ""
        let author = book?.author ?? ""
        var chapter = chapterTitle
        var location = locator
        var text = ""
        var source = "page"
        var preceding: String?, following: String?
        if let pdfView {
            if let selection = pdfView.currentSelection?.string, !selection.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                text = selection; source = "selection"
                location = pdfChatLocator(pdfView.currentSelection) ?? location
                let neighbors = pdfChatNeighbors(pdfView.currentSelection)
                preceding = neighbors.before; following = neighbors.after
            } else { text = pdfView.currentPage?.string ?? "" }
        } else if let webView {
            let result = try await webView.evaluateJavaScript("window.Leaf.chatContext()") as? [String: String]
            text = result?["text"] ?? ""; source = result?["source"] ?? "page"
            if let selectedLocator = result?["locator"], !selectedLocator.isEmpty { location = selectedLocator }
            if let selectedChapter = result?["label"], !selectedChapter.isEmpty { chapter = selectedChapter }
            preceding = result?["precedingText"]; following = result?["followingText"]
        }
        return ReadingChatContext(title: title, author: author, chapter: chapter, text: text,
                                  source: source, locator: location, precedingText: preceding, followingText: following, progress: fraction).bounded()
    }
    /// Book text for the chat agent, kept per book file so later searches are instant.
    private(set) lazy var bookText = BookTextIndex(source: self, directory: book.flatMap { book in
        library.disk?.preparedText(book.fingerprint).appendingPathComponent("v1", isDirectory: true)
    })
    func readingAgentBook(for context: ReadingChatContext) async throws -> ReadingAgentBook? {
        guard isReady, !isLocked, error == nil else { return nil }
        guard let boundary = try await bookBoundary(for: context.locator.isEmpty ? locator : context.locator) else { return nil }
        // Replies keep the passages sent for them for EPUB books first.
        return ReadingAgentBook(index: bookText, boundary: boundary, edition: book?.format == .epub ? book?.fingerprint : nil)
    }
    /// Prepares text up to the reading position, so the agent's first search does
    /// not wait for the whole book, and records that position so Ask Leaf can search
    /// this book from other chats without reading past it.
    func warmBookText() async {
        let position = locator, progress = fraction
        guard !isPreview, isReady, !isLocked, error == nil, !position.isEmpty, let boundary = try? await bookBoundary(for: position) else { return }
        let coverage = try? await bookText.prepare(through: boundary, deadline: Date().addingTimeInterval(120))
        guard !Task.isCancelled, coverage != nil, locator == position else { return }
        bookText.savePosition(locator: position, progress: progress, boundary: boundary)
    }

    func refreshSelectedWebContext() async {
        guard isReady, let view = webView else { return }
        let epoch = reloadID
        guard let value = try? await view.evaluateJavaScript("window.Leaf.chatContext()") as? [String: String],
              !Task.isCancelled, webView === view, reloadID == epoch, isReady else { return }
        let text = value["source"] == "selection" ? value["text"] ?? "" : ""
        receive(["type": "selection", "text": text, "locator": value["locator"] ?? "", "label": value["label"] ?? "",
                 "precedingText": value["precedingText"] ?? "", "followingText": value["followingText"] ?? "",
                 "tooLong": text.utf16.count > 12000])
    }
    func selectedReadingContext() -> ReadingChatContext? {
        let text = pdfView?.currentSelection?.string ?? selectedWebText
        guard isReady, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let neighbors = pdfView == nil ? (before: selectedWebPreceding, after: selectedWebFollowing) : pdfChatNeighbors(pdfView?.currentSelection)
        return ReadingChatContext(title: book?.title ?? "", author: book?.author ?? "", chapter: pdfView != nil ? chapterTitle : selectedWebChapter ?? chapterTitle,
                                  text: text, source: "selection", locator: pdfView != nil ? pdfChatLocator(pdfView?.currentSelection) ?? locator : selectedWebLocator ?? locator,
                                  precedingText: neighbors.before, followingText: neighbors.after,
                                  progress: pdfView != nil ? fraction : selectedWebProgress ?? fraction).bounded()
    }
    private func pdfChatLocator(_ selection: PDFSelection?) -> String? {
        guard let selection, let page = selection.pages.first, let document = pdfView?.document,
              selection.numberOfTextRanges(on: page) > 0 else { return nil }
        let range = selection.range(at: 0, on: page)
        guard range.location != NSNotFound else { return nil }
        return PDFLocator.position(page: document.index(for: page), offset: range.location)
    }
    private func pdfChatNeighbors(_ selection: PDFSelection?) -> (before: String?, after: String?) {
        guard let selection, let first = selection.pages.first, let last = selection.pages.last,
              selection.numberOfTextRanges(on: first) > 0, selection.numberOfTextRanges(on: last) > 0 else { return (nil, nil) }
        let firstRange = selection.range(at: 0, on: first)
        let lastRange = selection.range(at: selection.numberOfTextRanges(on: last) - 1, on: last)
        let firstText = (first.string ?? "") as NSString
        let lastText = first === last ? firstText : (last.string ?? "") as NSString
        guard firstRange.location != NSNotFound, firstRange.location <= firstText.length,
              lastRange.location != NSNotFound, NSMaxRange(lastRange) <= lastText.length else { return (nil, nil) }
        let reach = ReadingContextLimits.capture
        let before = firstText.substring(with: NSRange(location: max(0, firstRange.location - reach.before), length: min(reach.before, firstRange.location)))
        // A PDF page is the context boundary; do not load the next page.
        let after = lastText.substring(with: NSRange(location: NSMaxRange(lastRange), length: min(reach.after, lastText.length - NSMaxRange(lastRange))))
        return (before, after)
    }
    private func updateLiveSelection() {
        let context = selectedReadingContext()
        if liveSelection != context { liveSelection = context }
    }
    func askAboutSelection(_ intent: ReaderSelectionIntent, context: ReadingChatContext) {
        guard !isPreview, !context.isEmpty else { return }
        selectionRequest = ReaderSelectionRequest(intent: intent, context: context.bounded())
        clearNativeSelection()
    }
    func clearNativeSelection() {
        pdfView?.clearSelection()
        pdfView?.endEditing(true)
        if let webView {
            webView.evaluateJavaScript("window.Leaf.clearSelection()") { [weak webView] _, _ in webView?.endEditing(true) }
        }
    }
    func selectedAnnotationSelection() -> BookAnnotationSelection? {
        guard isReady, !isLocked, error == nil else { return nil }
        if let pdfView, let document = pdfView.document, let selected = pdfView.currentSelection, let text = selected.string {
            let ranges = selected.annotationRanges(in: document)
            guard let first = ranges.first else { return nil }
            let selection = BookAnnotationSelection(text: text, locator: PDFLocator.page(first.page), chapter: "Page \(first.page + 1)", fraction: document.pageCount > 1 ? Double(first.page) / Double(document.pageCount - 1) : 0, pdfRanges: ranges)
            return selection.annotation().valid ? selection : nil
        }
        guard !selectionTooLong, let selectedWebLocator else { return nil }
        let selection = BookAnnotationSelection(text: selectedWebText, locator: selectedWebLocator, chapter: selectedWebChapter ?? chapterTitle, fraction: fraction)
        return selection.annotation().valid ? selection : nil
    }
    func annotateSelection(_ intent: ReaderAnnotationIntent, selection: BookAnnotationSelection) {
        guard !isPreview else { return }
        let existing = book?.annotations.first { $0.matches(selection) }
        let draft = existing ?? selection.annotation()
        guard draft.valid else { annotationError = BookAnnotationError.selection.localizedDescription; return }
        if intent == .note || intent == .voiceNote {
            annotationStartsWithVoice = intent == .voiceNote
            annotationDraft = draft
        }
        else if existing == nil {
            do { try saveAnnotation(draft) }
            catch { annotationError = error.localizedDescription; return }
        }
        hideControls()
        clearNativeSelection()
    }
    func editAnnotation(_ id: UUID) {
        guard !isPreview, let annotation = book?.annotations.first(where: { $0.id == id }) else { return }
        annotationStartsWithVoice = annotation.voiceNote != nil
        if annotationDraft?.id != id { annotationDraft = annotation }
    }
    func saveAnnotation(_ annotation: BookAnnotation) throws {
        guard !isPreview else { throw BookAnnotationError.unavailable }
        try library.saveAnnotation(annotation, bookID: bookID)
        synchronizeAnnotations()
    }
    func saveAnnotation(_ annotation: BookAnnotation, voiceDraft: URL?) async throws {
        guard !isPreview else { throw BookAnnotationError.unavailable }
        try await library.saveAnnotation(annotation, bookID: bookID, voiceDraft: voiceDraft)
        synchronizeAnnotations()
    }
    func removeAnnotation(_ id: UUID) throws {
        guard !isPreview else { throw BookAnnotationError.unavailable }
        try library.removeAnnotation(id, bookID: bookID)
        synchronizeAnnotations()
    }
    func synchronizeAnnotations() {
        guard isReady else { return }
        if let pdfView, let document = pdfView.document {
            let proposed = pdfView.currentPage.map { document.index(for: $0) } ?? 0
            let current = (0..<document.pageCount).contains(proposed) ? proposed : 0
            let visible = pdfView.visiblePages.map { document.index(for: $0) }.filter { (0..<document.pageCount).contains($0) }
            let pages = Set(max(0, current - 1)...min(max(0, document.pageCount - 1), current + 1)).union(visible)
            let values = book?.annotations ?? []
            func isRead(_ index: Int) -> Bool { document.page(at: index)?.hasText == true }
            defer { waitForPictures(on: unreadPDFPages.intersection(visible), in: pdfView, isRead: isRead) }
            guard pages != renderedPDFPages || values != renderedPDFValues || unreadPDFPages.contains(where: isRead) else { return }
            renderedPDFPages = pages; renderedPDFValues = values
            for (page, annotation) in renderedPDFAnnotations { page.removeAnnotation(annotation) }
            renderedPDFAnnotations = []; unreadPDFPages = []
            for saved in values where saved.valid {
                // Avoid materializing annotated pages throughout a large PDF.
                for range in saved.pdfRanges where pages.contains(range.page) {
                    guard let page = document.page(at: range.page) else { continue }
                    guard page.hasText else {
                        unreadPDFPages.insert(range.page); (pdfView as? ReaderPDFView)?.pictures.insert(range.page)
                        continue
                    }
                    let text = (page.string ?? "") as NSString
                    guard range.location <= text.length, range.length <= text.length - range.location,
                          (pdfView as? ReaderPDFView)?.pictures.contains(range.page) != true || saved.reads(text, onPDFPage: range.page),
                          let selection = page.selection(for: NSRange(location: range.location, length: range.length)) else { continue }
                    for line in selection.selectionsByLine() {
                        let bounds = line.bounds(for: page)
                        guard !bounds.isEmpty, !bounds.isInfinite else { continue }
                        let annotation = PDFAnnotation(bounds: bounds, forType: .highlight, withProperties: nil)
                        annotation.color = UIColor(saved.color.color).withAlphaComponent(0.4)
                        annotation.userName = "Leaf:\(saved.id.uuidString)"
                        annotation.contents = saved.note
                        page.addAnnotation(annotation); renderedPDFAnnotations.append((page, annotation))
                    }
                }
            }
        } else { evaluate("setAnnotations", ["items": (book?.annotations ?? []).filter { $0.valid && $0.pdfRanges.isEmpty }.map(\.webPayload)]) }
    }
    /// iOS gives a page that is only a picture its text some time after the page shows, and says
    /// nothing when it does. What is saved on such a page is drawn then. This looks only while the
    /// page shows, and not at all when nothing is saved on it.
    private func waitForPictures(on pages: Set<Int>, in view: PDFView, isRead: @escaping (Int) -> Bool) {
        pictureWait?.cancel(); pictureWait = nil
        guard !pages.isEmpty else { return }
        pictureWait = Task { [weak self, weak view] in
            repeat {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                guard let self else { return }
                guard let view, self.pdfView === view else { self.pictureWait = nil; return }
            } while !pages.contains(where: isRead)
            self?.synchronizeAnnotations()
        }
    }
    func openPDFAnnotation(_ annotation: PDFAnnotation) {
        guard let name = annotation.userName, name.hasPrefix("Leaf:"), let id = UUID(uuidString: String(name.dropFirst(5))) else { return }
        editAnnotation(id)
    }
    func toggleControls() {
        // The tap that opened a note can arrive after it; the controls stay down under the note.
        guard isReady, !isLocked, error == nil, footnote == nil else { return }
        controlsVisible.toggle()
        ReaderScrollDiagnostics.shared.note("controls", ["visible": controlsVisible, "via": "toggle"])
    }
    func hideControls() {
        if controlsVisible { ReaderScrollDiagnostics.shared.note("controls", ["visible": false, "via": "hide"]) }
        controlsVisible = false
    }
    func toggleBookmark() {
        guard !isPreview else { return }
        if let bookmark = displayedBookmark {
            library.removeBookmark(bookID, bookmarkID: bookmark.id)
            return
        }
        library.toggleBookmark(bookID, locator: locator, fraction: fraction,
                               label: chapterTitle.isEmpty ? "Saved at \(positionLabel)" : chapterTitle)
    }
    /// Goes back to where reading was before the jumps.
    func returnToReadingPoint() {
        guard let point = returnPoint else { return }
        returnPoint = nil; endJump(); notePlaceJump()
        if let pdfView = pdfView as? ReaderPDFView, let position = point.pdfPosition {
            hideControls(); if let page = position.destination.page { notePDFJump(to: page) }; pdfView.restoreEarlierMentionsPosition(position); return
        }
        if point.isEarlierMentions { navigateEarlierMention(to: point.locator); return }
        returning = true; send("navigate", value: point.locator); returning = false
    }
    func dismissReturnPoint() { returnPoint = nil; keepPlaceAsReadingStop() }
    /// Leaves the note sheet for the note's own place, remembering the line the reader was on.
    func showFootnoteInBook() {
        guard let note = footnote else { return }
        footnote = nil
        send("navigate", value: note.href)
    }
    func visitEarlierMention(_ mention: ReaderEarlierMention, from request: ReaderEarlierMentionsRequest) {
        guard request.id == earlierMentionsRequest?.id, isReady else { return }
        returnPoint = request.origin; markJumpPending(); notePlaceJump()
        clearNativeSelection()
        navigateEarlierMention(to: mention.locator)
    }
    private func navigateEarlierMention(to target: String) {
        hideControls()
        if pdfView != nil { navigatePDF(target) }
        else { evaluate("navigateEarlierMention", ["locator": target]) }
    }
    private func rememberReturnPoint() {
        guard returnPoint == nil, isReady, !returning else { return }
        returnPoint = ReturnPoint(locator: locator, fraction: fraction, label: positionLabel)
        markJumpPending()
    }
    /// Arriving back at the spot by any route takes the return point down, once
    /// the reader has actually left it.
    private func clearReturnPointIfReached() {
        guard let point = returnPoint, !point.isEarlierMentions else { return }
        let atSpot = point.locator == locator || abs(fraction - point.fraction) < 0.0025
        if !point.left { if !atSpot { returnPoint?.left = true } }
        else if atSpot { returnPoint = nil; endJump() }
    }
    func send(_ action: String, value: Any? = nil) {
        if ["seek", "navigate"].contains(action) { rememberReturnPoint(); notePlaceJump() }
        if ["next", "previous", "navigate"].contains(action) { hideControls() }
        if let pdfView {
            // Near the end the next page can already be on screen: turning to it moves nothing.
            if ["next", "previous"].contains(action) { pdfMovedOffset = nil }
            switch action {
            case "next": if pdfView.canGoToNextPage { pdfView.goToNextPage(nil) }
            case "previous": if pdfView.canGoToPreviousPage { pdfView.goToPreviousPage(nil) }
            case "navigate": if let target = value as? String { navigatePDF(target) }
            case "seek":
                if let percent = value as? Double, let doc = pdfView.document, doc.pageCount > 0,
                   let page = doc.page(at: Int((min(1, max(0, percent)) * Double(doc.pageCount - 1)).rounded())) { notePDFJump(to: page); pdfView.go(to: page) }
            default: break
            }
            return
        }
        var payload: [String: Any] = ["action": action]
        if let value { payload["value"] = value }
        evaluate("command", payload)
    }
    func evaluate(_ method: String, _ payload: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: payload), let json = String(data: data, encoding: .utf8) else { return }
        guard let view = webView else { return }
        view.evaluateJavaScript("void window.Leaf.\(method)(\(json))") { [weak self, weak view] _, error in
            guard let self, let view, self.webView === view else { return }
            if let error { self.error = error.localizedDescription; self.isSearching = false }
        }
    }
    func openWebBook() {
        guard let book, let preferences else { return }
        evaluate("open", ["name": book.title + "." + book.format.rawValue, "format": book.format.rawValue,
                          "locator": locator, "preferences": preferences.payload,
                          "annotations": book.annotations.filter { $0.valid && $0.pdfRanges.isEmpty }.map(\.webPayload)])
    }
    func applyPreferences(_ value: ReaderPreferences) {
        guard value != preferences else { return }
        preferences = value
        if isReady, book?.format != .pdf { evaluate("applyPreferences", value.payload) }
    }
    func receive(_ message: [String: Any]) {
        guard let type = message["type"] as? String else { return }
        switch type {
        case "selection":
            selectedWebText = String((message["text"] as? String ?? "").prefix(ReadingContextLimits.capture.characters))
            selectionTooLong = message["tooLong"] as? Bool ?? false
            selectedWebLocator = (message["locator"] as? String).flatMap { $0.isEmpty ? nil : String($0.prefix(2000)) }
            selectedWebChapter = (message["label"] as? String).flatMap { $0.isEmpty ? nil : String($0.prefix(300)) }
            selectedWebPreceding = (message["precedingText"] as? String).map { String($0.suffix(ReadingContextLimits.capture.before)) }
            selectedWebFollowing = (message["followingText"] as? String).map { String($0.prefix(ReadingContextLimits.capture.after)) }
            selectedWebProgress = fraction
            #if DEBUG
            readerSelectionMenuTrace("selection", source: webView, context: !selectedWebText.isEmpty)
            #endif
            updateLiveSelection()
        case "toggleControls": ReaderScrollDiagnostics.shared.note("bridge", ["type": type]); toggleControls()
        case "readingActivity":
            ReaderScrollDiagnostics.shared.note("bridge", ["type": type]); hideControls()
            guard !isPreview else { break }
            if message["locator"] == nil { historyTouches += 1 }
            let atEnd = fraction >= ContinueReadingRules.end, finishing = atEnd && book?.isFinished == false
            library.noteReading(bookID, at: fraction, atEnd: atEnd)
            if message["fixed"] as? Bool != true, let stop = message["locator"] as? String { noteReadingStop(at: stop); notePortionReading(at: stop) }
            // Only a page that settled carries a locator; the touch that starts a turn does not.
            if message["locator"] != nil { notePlaceReading(finishing: finishing); noteHistoryTurn() }
            if message["locator"] != nil, let stop = (message["stop"] as? String).flatMap(PortionStopState.init) { onPortionReading?(stop) }
        case "readingJump": notePlaceJump()
        case "bridgeReady": openWebBook()
        case "ready": isFixedLayout = message["fixedLayout"] as? Bool ?? false; isReady = true; error = nil; synchronizeAnnotations(); applyReadingClearance(); confirmRecapOffer(); restorePortionStop(); noteHistoryOpened()
        case "footnote": if let note = ReaderFootnote(message: message) { footnote = note }
        case "annotationSelected": if let value = message["id"] as? String, let id = UUID(uuidString: value) { editAnnotation(id) }
        case "error": error = message["message"] as? String ?? "This book could not be opened. Try importing a fresh copy."; isSearching = false
        case "relocate":
            locator = message["locator"] as? String ?? locator
            pageStartFraction = min(1, max(0, message["start"] as? Double ?? message["fraction"] as? Double ?? pageStartFraction))
            fraction = min(1, max(0, message["fraction"] as? Double ?? fraction))
            chapterTitle = message["label"] as? String ?? ""
            currentChapterID = message["chapterID"] as? String
            notePortionStop(message)
            if !isPreview { library.setPosition(bookID, locator: locator, fraction: fraction) }
            clearReturnPointIfReached()
        case "metadata":
            guard !isPreview else { break }
            let cover = (message["cover"] as? String).flatMap { Data(base64Encoded: $0) }
            library.setMetadata(bookID, title: message["title"] as? String, author: message["author"] as? String, cover: cover)
        case "toc":
            chapters = (message["items"] as? [[String: Any]] ?? []).compactMap {
                guard let href = $0["href"] as? String, let label = $0["label"] as? String else { return nil }
                return Chapter(label: label, href: href, depth: $0["depth"] as? Int ?? 0, tocID: $0["id"] as? String)
            }
        case "searchResults":
            guard message["generation"] as? String == searchGeneration else { return }
            searchResults = (message["items"] as? [[String: String]] ?? []).compactMap {
                guard let locator = $0["locator"] else { return nil }
                return BookSearchResult(label: $0["label"] ?? "Result", excerpt: $0["excerpt"] ?? "", locator: locator)
            }
            isSearching = false
        default: break
        }
    }
    func search(_ query: String) {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        searchGeneration = UUID().uuidString
        searchResults = []; hasSearched = !text.isEmpty; isSearching = !text.isEmpty
        guard !text.isEmpty else { if pdfView == nil { send("clearSearch") }; return }
        if let pdfView, let doc = pdfView.document {
            let results = doc.findString(text, withOptions: [.caseInsensitive])
            searchResults = results.prefix(200).compactMap { selection in
                guard let page = selection.pages.first else { return nil }
                let index = doc.index(for: page)
                return BookSearchResult(label: "Page \(index + 1)", excerpt: selection.selectionsByLine().compactMap(\.string).joined(separator: " "), locator: PDFLocator.page(index))
            }
            isSearching = false
        } else { evaluate("search", ["query": text, "generation": searchGeneration]) }
    }
    func configurePDF(_ view: PDFView, url: URL) {
        if let pdfSelectionObserver { NotificationCenter.default.removeObserver(pdfSelectionObserver) }
        for (page, annotation) in renderedPDFAnnotations { page.removeAnnotation(annotation) }
        renderedPDFAnnotations = []; renderedPDFPages = []; renderedPDFValues = []
        unreadPDFPages = []; pictureWait?.cancel(); pictureWait = nil
        pdfView = view
        (view as? ReaderPDFView)?.readingClearance = readingClearance
        applySpokenClearance()
        (view as? ReaderPDFView)?.moveForReader = { [weak self, weak view] move in
            guard let self, let view else { return }
            self.movePDF(view, move)
        }
        initialPDFPage = nil
        pdfSelectionObserver = NotificationCenter.default.addObserver(forName: .PDFViewSelectionChanged, object: view, queue: .main) { [weak self, weak view] _ in
            Task { @MainActor [weak self, weak view] in
                guard let self, let view, self.pdfView === view else { return }
                self.updateLiveSelection()
            }
        }
        guard let document = PDFDocument(url: url) else { error = LibraryError.invalidPDF.localizedDescription; return }
        isLocked = document.isLocked
        if !isLocked { keepLines(of: document, in: view) }
        view.document = document
        if !isLocked { finishPDFSetup(view) }
    }
    func unlockPDF(_ password: String) {
        guard let pdfView, let document = pdfView.document else { return }
        // What the view has to know of the book can only be read now, and before the view shows its pages.
        pdfView.document = nil
        let opens = document.unlock(withPassword: password)
        if opens { keepLines(of: document, in: pdfView) }
        pdfView.document = document
        if opens { isLocked = false; error = nil; finishPDFSetup(pdfView) }
        else { error = "That password did not unlock this PDF. Try again." }
    }
    private func keepLines(of document: PDFDocument, in view: PDFView) {
        (view as? ReaderPDFView)?.keepLines(of: document, openingAt: PDFLocator.pageIndex(locator) ?? 0)
    }
    private func finishPDFSetup(_ view: PDFView) {
        guard let doc = view.document else { return }
        chapters = (0..<doc.pageCount).map { Chapter(label: "Page \($0 + 1)", href: PDFLocator.page($0)) }
        initialPDFPage = min(max(0, PDFLocator.pageIndex(locator) ?? 0), max(0, doc.pageCount - 1))
        if let reader = view as? ReaderPDFView {
            reader.afterInitialLayout = { [weak self, weak view] in
                guard self?.initialPDFPage != nil else { return }
                // PDFKit needs its first real bounds before go(to:) is reliable.
                // Defer publishing until the current UIKit layout completes.
                Task { @MainActor [weak self, weak view] in
                    guard let view else { return }
                    self?.restoreInitialPDFPage(in: view)
                }
            }
        }
        isReady = true
        if !isPreview, let cover = doc.page(at: 0)?.thumbnail(of: CGSize(width: 300, height: 440), for: .cropBox).pngData() {
            library.setMetadata(bookID, title: nil, author: nil, cover: cover)
        }
        restoreInitialPDFPage(in: view)
        synchronizeAnnotations()
    }
    private func restoreInitialPDFPage(in view: PDFView) {
        guard pdfView === view, let index = initialPDFPage, view.bounds.width > 0, view.bounds.height > 0,
              let doc = view.document, let page = doc.page(at: index) else { return }
        view.layoutDocumentView()
        movePDF(view) { view.go(to: page) }
        guard view.currentPage === page else { return }
        initialPDFPage = nil
        (view as? ReaderPDFView)?.afterInitialLayout = nil
        pdfJumpPending = true
        // Going to the saved page is not a jump away from it: the first sitting still picks up there.
        let resume = placeResumedAt
        pdfPageChanged()
        placeResumedAt = resume
        noteHistoryOpened()
    }
    /// The page change a jump causes (the slider, Contents, search, a way back) is not reading.
    func notePDFJump(to page: PDFPage) {
        if pdfView?.currentPage !== page { pdfJumpPending = true }
    }
    /// Moves the PDF without the reader turning a page, and remembers where that left it.
    func movePDF(_ view: PDFView, _ move: () -> Void) {
        move()
        pdfMovedOffset = (view as? ReaderPDFView)?.scrollOffset
    }
    private func navigatePDF(_ target: String) {
        guard let cursor = PDFLocator.cursor(target), let pdfView, let page = pdfView.document?.page(at: cursor.page) else { return }
        initialPDFPage = nil
        notePDFJump(to: page)
        if target == PDFLocator.position(page: cursor.page, offset: cursor.offset), cursor.offset < page.numberOfCharacters {
            let bounds = page.characterBounds(at: cursor.offset)
            if !bounds.isEmpty, !bounds.isInfinite { movePDF(pdfView) { pdfView.go(to: bounds, on: page) }; return }
        }
        movePDF(pdfView) { pdfView.go(to: page) }
    }
    func pdfPageChanged(countsAsReading: Bool = true) {
        guard isReady, let view = pdfView, let doc = view.document else { return }
        if initialPDFPage != nil { restoreInitialPDFPage(in: view); return }
        guard let page = view.currentPage else { return }
        let index = doc.index(for: page)
        guard index != NSNotFound else { return }
        // PDFKit also reports the page it was just sent to; only a change of page is a page turned.
        let previous = PDFLocator.pageIndex(locator)
        let turned = previous != index
        if turned { hideControls() }
        locator = PDFLocator.page(index); fraction = doc.pageCount > 1 ? Double(index) / Double(doc.pageCount - 1) : 0
        currentChapterID = PDFLocator.page(index)
        chapterTitle = "Page \(index + 1) of \(doc.pageCount)"
        updatePDFPortionStop(at: index)
        if !isPreview { library.setPosition(bookID, locator: locator, fraction: fraction) }
        // Follow going to the spoken line, or a link to another page, is a jump, as in an EPUB.
        let moved = turned && pdfMovedOffset != nil && pdfMovedOffset == (view as? ReaderPDFView)?.scrollOffset
        if turned, !moved { pdfMovedOffset = nil }
        // A swipe to another page is reading; reaching the last page that way finishes the book.
        if pdfJumpPending || moved { pdfJumpPending = false; notePlaceJump() }
        else if turned, !isPreview, countsAsReading {
            notePDFPortionReading(pageIndex: index, from: previous)
            let atEnd = index == doc.pageCount - 1, finishing = atEnd && book?.isFinished == false
            library.noteReading(bookID, at: fraction, atEnd: atEnd)
            notePlaceReading(finishing: finishing)
            noteHistoryTurn()
        }
        clearReturnPointIfReached()
        synchronizeAnnotations()
    }
}
