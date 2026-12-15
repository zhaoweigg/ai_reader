import Foundation
import PDFKit
import WebKit

private enum ListeningMarkError: LocalizedError {
    case unverifiedSentence

    var errorDescription: String? { "This sentence couldn’t be matched to the book." }
}

private struct ListeningMarkContext: Decodable {
    static let reach = 12_000
    let text: String
    let offset: Int
    let segments: [ReadAloudSegment]
    let clippedStart: Bool
    let clippedEnd: Bool

    var sentence: ReadAloudSentence? {
        ReadAloudSentenceSplitter.sentence(in: text, at: offset, clippedStart: clippedStart, clippedEnd: clippedEnd)
    }
}

private struct ListeningMarkLocation: Decodable {
    let locator: String
    let startLocator: String
    let chapter: String
    let fraction: Double
}

extension ReaderModel {
    /// Resolve the audio snapshot before checking for duplicates. Both the check
    /// and save then run together on the main actor, including rapid repeated taps.
    func markSpokenSentence(_ position: ReadAloudSpokenPosition) async throws {
        let (selection, _) = try await resolveSpokenSentence(position)
        if book?.annotations.contains(where: { $0.matches(selection) }) == true { return }
        try saveAnnotation(selection.annotation())
    }

    /// Today's portion starts before the first character of the audible sentence.
    func spokenSentenceStart(_ position: ReadAloudSpokenPosition) async throws -> String {
        let (_, locator) = try await resolveSpokenSentence(position)
        return locator
    }

    private func resolveSpokenSentence(_ position: ReadAloudSpokenPosition) async throws -> (BookAnnotationSelection, String) {
        guard isReady, !isLocked, error == nil else { throw ListeningMarkError.unverifiedSentence }
        let epoch = reloadID
        let resolved: (BookAnnotationSelection, String)
        if let document = pdfView?.document {
            let selection = try pdfSpokenSentence(position, in: document)
            resolved = (selection, selection.locator)
        } else if let webView {
            resolved = try await webSpokenSentence(position, in: webView)
            guard self.webView === webView else { throw ListeningMarkError.unverifiedSentence }
        } else {
            throw ListeningMarkError.unverifiedSentence
        }
        try Task.checkCancellation()
        guard reloadID == epoch, isReady else { throw ListeningMarkError.unverifiedSentence }
        return resolved
    }

    private func webSpokenSentence(_ position: ReadAloudSpokenPosition, in webView: WKWebView) async throws -> (BookAnnotationSelection, String) {
        let text = position.passage.text as NSString
        guard let segment = position.passage.segments?.first(where: {
            $0.offset >= 0 && $0.offset <= text.length && $0.length > 0 && $0.length <= text.length - $0.offset
                && NSLocationInRange(position.offset, NSRange(location: $0.offset, length: $0.length))
        }) else {
            throw ListeningMarkError.unverifiedSentence
        }
        let sample = text.substring(with: NSRange(location: segment.offset, length: segment.length))
        let context: ListeningMarkContext = try await markBridge("readAloudMarkContext", in: webView,
            arguments: ["locator": segment.locator, "sample": sample, "offset": position.offset - segment.offset,
                        "reach": ListeningMarkContext.reach])
        guard let sentence = context.sentence else { throw ListeningMarkError.unverifiedSentence }
        let start = sentence.range.location, end = NSMaxRange(sentence.range)
        guard let first = context.segments.first(where: { start >= $0.offset && start < $0.offset + $0.length }),
              let last = context.segments.first(where: { end > $0.offset && end <= $0.offset + $0.length }) else {
            throw ListeningMarkError.unverifiedSentence
        }
        let location: ListeningMarkLocation = try await markBridge("readAloudMarkLocation", in: webView,
            arguments: ["first": first.locator, "last": last.locator, "startOffset": start - first.offset, "endOffset": end - last.offset])
        let selection = BookAnnotationSelection(text: sentence.text, locator: location.locator,
            chapter: String(location.chapter.prefix(300)), fraction: location.fraction)
        return (selection, location.startLocator)
    }

    private func markBridge<Result: Decodable>(_ method: String, in webView: WKWebView, arguments: [String: Any]) async throws -> Result {
        let result = try await webView.callAsyncJavaScript("return await window.Leaf.\(method)(config);",
            arguments: ["config": arguments], in: nil, contentWorld: .page) as? [String: Any]
        try Task.checkCancellation()
        guard let result else { throw ListeningMarkError.unverifiedSentence }
        return try JSONDecoder().decode(Result.self, from: JSONSerialization.data(withJSONObject: result))
    }

    private func pdfSpokenSentence(_ position: ReadAloudSpokenPosition, in document: PDFDocument) throws -> BookAnnotationSelection {
        guard let cursor = PDFLocator.cursor(position.passage.locator), let page = document.page(at: cursor.page),
              let original = page.string else { throw ListeningMarkError.unverifiedSentence }
        let text = original as NSString
        let length = position.passage.text.utf16.count
        guard cursor.offset <= text.length, length <= text.length - cursor.offset, (0..<length).contains(position.offset),
              text.substring(with: NSRange(location: cursor.offset, length: length)) == position.passage.text else {
            throw ListeningMarkError.unverifiedSentence
        }
        let at = cursor.offset + position.offset
        let reach = ListeningMarkContext.reach
        let start = max(0, at - reach), end = min(text.length, at + reach)
        let context = text.substring(with: NSRange(location: start, length: end - start))
        guard let sentence = ReadAloudSentenceSplitter.sentence(in: context, at: at - start,
            clippedStart: start > 0, clippedEnd: end < text.length) else { throw ListeningMarkError.unverifiedSentence }
        let range = PDFAnnotationRange(page: cursor.page, location: start + sentence.range.location, length: sentence.range.length)
        let fraction = document.pageCount > 1 ? Double(cursor.page) / Double(document.pageCount - 1) : 0
        return BookAnnotationSelection(text: sentence.text, locator: PDFLocator.page(cursor.page),
            chapter: "Page \(cursor.page + 1)", fraction: fraction, pdfRanges: [range])
    }
}
