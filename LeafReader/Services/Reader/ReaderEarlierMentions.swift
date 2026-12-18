import Foundation
import PDFKit
import WebKit

struct ReaderEarlierMention: Decodable, Identifiable {
    var id: String { locator }
    let locator: String
    let label: String
    let snippet: String
}

struct ReaderEarlierMentionsRequest: Identifiable, Equatable {
    let id = UUID()
    let term: String
    let location: String
    let origin: ReaderModel.ReturnPoint
}

struct ReaderEarlierMentions: Decodable {
    static let hitLimit = 6
    static let sectionLimit = 64
    private static let textBefore = 92
    private static let textAfter = 42

    let items: [ReaderEarlierMention]
    let incomplete: Bool

    var coverageNotice: String? {
        incomplete ? "Some earlier sections could not be searched. There may be more mentions." : nil
    }

    fileprivate static func bridgeArguments(_ request: ReaderEarlierMentionsRequest) -> [String: Any] {
        ["id": request.id.uuidString, "term": request.term, "locator": request.location,
         "hitLimit": hitLimit, "sectionLimit": sectionLimit, "before": textBefore, "after": textAfter]
    }

    /// `before` is the selected start on its page, in PDFKit's UTF-16 units.
    /// Previous pages have no selection cutoff. Keep offsets in the original text.
    static func matches(onPage page: Int, text: NSString, term: String, before: Int?, limit: Int) -> [ReaderEarlierMention] {
        guard !term.isEmpty, limit > 0 else { return [] }
        let cutoff = min(text.length, max(0, before ?? text.length))
        var remaining = cutoff
        var items: [ReaderEarlierMention] = []
        while remaining > 0, items.count < limit {
            let range = text.range(of: term, options: [.backwards, .literal], range: NSRange(location: 0, length: remaining))
            guard range.location != NSNotFound else { break }
            remaining = range.location
            let start = max(0, range.location - textBefore)
            let end = min(cutoff, NSMaxRange(range) + textAfter)
            let snippet = text.substring(with: NSRange(location: start, length: end - start))
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            items.append(ReaderEarlierMention(locator: PDFLocator.position(page: page, offset: range.location),
                label: "Page \(page + 1)", snippet: (start > 0 ? "…" : "") + snippet + (end < cutoff ? "…" : "")))
        }
        return items
    }
}

extension ReaderModel {
    func openEarlierMentions(term: String, location: String) {
        guard !isPreview, isReady, !isLocked, error == nil else { return }
        let origin = ReturnPoint(locator: locator, fraction: fraction, label: positionLabel,
                                 isEarlierMentions: true, pdfPosition: (pdfView as? ReaderPDFView)?.earlierMentionsPosition())
        earlierMentionsRequest = ReaderEarlierMentionsRequest(term: term, location: location, origin: origin)
        hideControls()
    }

    func dismissEarlierMentions() {
        guard let request = earlierMentionsRequest else { return }
        earlierMentionsRequest = nil
        // A fresh PDF long press must create a fresh range after cancelling the sheet.
        pdfView?.clearSelection()
        webView?.evaluateJavaScript("window.Leaf?.cancelEarlierMentions?.({id: '\(request.id.uuidString)'})")
    }

    func loadEarlierMentions(_ request: ReaderEarlierMentionsRequest) async throws -> ReaderEarlierMentions {
        if let document = pdfView?.document { return try await earlierPDFMentions(request, in: document) }
        guard let webView else { return ReaderEarlierMentions(items: [], incomplete: true) }
        let value = try await webView.callAsyncJavaScript("return await window.Leaf.earlierMentions(config);",
            arguments: ["config": ReaderEarlierMentions.bridgeArguments(request)], in: nil, contentWorld: .page) as? [String: Any]
        try Task.checkCancellation()
        guard let value else { return ReaderEarlierMentions(items: [], incomplete: true) }
        return try JSONDecoder().decode(ReaderEarlierMentions.self, from: JSONSerialization.data(withJSONObject: value))
    }

    private func earlierPDFMentions(_ request: ReaderEarlierMentionsRequest, in document: PDFDocument) async throws -> ReaderEarlierMentions {
        guard let cursor = PDFLocator.cursor(request.location), cursor.page < document.pageCount else {
            return ReaderEarlierMentions(items: [], incomplete: true)
        }
        let oldest = max(0, cursor.page - ReaderEarlierMentions.sectionLimit + 1)
        var incomplete = oldest > 0
        var items: [ReaderEarlierMention] = []
        for index in stride(from: cursor.page, through: oldest, by: -1) {
            try Task.checkCancellation()
            guard let text = document.page(at: index)?.string, !text.isEmpty else { incomplete = true; continue }
            items += ReaderEarlierMentions.matches(onPage: index, text: text as NSString, term: request.term,
                before: index == cursor.page ? cursor.offset : nil, limit: ReaderEarlierMentions.hitLimit - items.count)
            if items.count == ReaderEarlierMentions.hitLimit { break }
            await Task.yield()
        }
        return ReaderEarlierMentions(items: items, incomplete: incomplete)
    }
}
