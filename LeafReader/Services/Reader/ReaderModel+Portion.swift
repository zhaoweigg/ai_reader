import Foundation
import WebKit

/// Where the screen is against today's stop: the page's text runs from `a` to `b`;
/// past when `a` is at or after the stop, showing when the stop is after `a` and at or
/// before `b` (or its line is on screen), otherwise ahead.
enum PortionStopState: String { case ahead, showing, past }

/// Readable text from a place forward (portion.js `portionText`). One `\n` per block
/// boundary; `paragraphEnds` and `chapterEnds` are UTF-16 offsets into `text` just after
/// the last character of a block, and of a section or contents entry.
struct PortionText { let text: String; let paragraphEnds: [Int]; let chapterEnds: [Int]; let reachesEnd: Bool }

// Today's portion in flowing text: places as collapsed CFIs found by an uncapped text walk,
// and the stroke at today's stop. Every call is tied to the open copy of the book (`reloadID`)
// and does nothing in a preview or a PDF, which counts in pages.
extension ReaderModel {
    /// The first text on screen.
    func portionStart() async throws -> PortionPlace? {
        Self.portionPlace(try await portionCall("return await window.Leaf.portionStart();", [:]))
    }
    /// Readable text from `from` forward, at most `limit` UTF-16 units, across sections in reading order.
    /// Throws `CancellationError` when the book is not open here (a preview, a PDF, a reload).
    func portionText(from: PortionPlace, limit: Int) async throws -> PortionText {
        guard let value = try await portionCall("return await window.Leaf.portionText({start, limit});",
                                                ["start": from.locator, "limit": max(0, limit)]) as? [String: Any] else { throw CancellationError() }
        let numbers: (String) -> [Int] = { (value[$0] as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.intValue } }
        return PortionText(text: value["text"] as? String ?? "", paragraphEnds: numbers("paragraphs"), chapterEnds: numbers("chapters"),
                           reachesEnd: value["end"] as? Bool ?? false)
    }
    /// The place just after `text[offset - 1]` of `portionText(from:limit:)`. Nil: not matched.
    func portionPlace(from: PortionPlace, offset: Int) async throws -> PortionPlace? {
        Self.portionPlace(try await portionCall("return await window.Leaf.portionLocate({start, offset});",
                                                ["start": from.locator, "offset": offset]))
    }
    /// The place at `locator`, with its progress counted as `portionStart`'s is. Nil: not matched.
    func portionPlace(at locator: String) async throws -> PortionPlace? {
        Self.portionPlace(try await portionCall("return await window.Leaf.portionAt({locator});", ["locator": locator]))
    }
    /// For a date plan: the first paragraph or chapter end at or after `atProgress`, never before `notBefore`.
    /// Cancelling the task stops the walk.
    func portionPlace(atProgress progress: Double, notBefore: PortionPlace) async throws -> PortionPlace? {
        try await portionTarget(atProgress: progress, notBefore: notBefore)?.place
    }
    /// As `portionPlace(atProgress:notBefore:)`, with whether the place is the end of the book.
    func portionTarget(atProgress progress: Double, notBefore: PortionPlace) async throws -> (place: PortionPlace, toEnd: Bool)? {
        let id = UUID().uuidString
        let value = try await withTaskCancellationHandler {
            try await portionCall("return await window.Leaf.portionAtProgress({progress, after, id});",
                                  ["progress": progress, "after": ["locator": notBefore.locator, "progress": notBefore.progress], "id": id])
        } onCancel: {
            Task { @MainActor [weak self] in self?.evaluate("cancelPortion", ["id": id]) }
        }
        try Task.checkCancellation()
        guard let place = Self.portionPlace(value) else { return nil }
        return (place, (value as? [String: Any])?["toEnd"] as? Bool ?? false)
    }
    /// Paints the stroke at `place` on loaded chapters, or clears it with nil. False: not matched in this copy.
    /// The stop is painted again when the reader reloads.
    @discardableResult
    func showPortionStop(_ place: PortionPlace?) async -> Bool {
        guard !isPreview else { return false }
        if pdfView != nil { return showPDFPortionStop(place) }
        portionStop = place
        guard let place else {
            notePortionStop([:])
            if isReady { evaluate("setPortionStop", [:]) }
            return false
        }
        guard let value = try? await portionCall("return await window.Leaf.setPortionStop({locator});",
                                                 ["locator": place.locator]) as? [String: Any],
              portionStop == place else { return false }
        notePortionStop(value)
        return value["matched"] as? Bool == true
    }

    /// The `stop` and `stopFoot` fields of a `relocate` message, or of `setPortionStop`'s answer.
    func notePortionStop(_ message: [String: Any]) {
        let state = (message["stop"] as? String).flatMap(PortionStopState.init)
        let foot = state == .showing && message["stopFoot"] as? Bool == true
        if portionStopState != state { portionStopState = state }
        if portionStopHasFoot != foot { portionStopHasFoot = foot }
    }
    /// The book opened again in a new reader: paint the stop it showed.
    func restorePortionStop() {
        guard let stop = portionStop else { return }
        Task { [weak self] in _ = await self?.showPortionStop(stop) }
    }

    private func portionCall(_ body: String, _ arguments: [String: Any]) async throws -> Any? {
        guard !isPreview, pdfView == nil, isReady, let view = webView else { return nil }
        let epoch = reloadID
        let value = try await view.callAsyncJavaScript(body, arguments: arguments, in: nil, contentWorld: .page)
        guard webView === view, reloadID == epoch else { throw CancellationError() }
        return value
    }
    private static func portionPlace(_ value: Any?) -> PortionPlace? {
        guard let value = value as? [String: Any], let locator = value["locator"] as? String, locator.hasPrefix("epubcfi("),
              let progress = (value["progress"] as? NSNumber)?.doubleValue else { return nil }
        return PortionPlace(locator: locator, progress: min(1, max(0, progress)))
    }
}
