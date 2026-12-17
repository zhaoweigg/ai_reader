import Combine
import Foundation
import PDFKit

// Reading statistics: what the open book tells the clock. The same three signals Where I read
// uses (a settled turn, a jump, a spoken stretch), kept apart from it. A preview tells nothing.
extension ReaderModel {
    private var historyClock: ReadingClock? { isPreview ? nil : library.clock }

    /// Where the screen is now. A locator that is not a CFI or a PDF page is not reliable.
    var historyPlace: HistoryPlace? {
        if pdfView != nil {
            guard let index = PDFLocator.pageIndex(locator) else { return nil }
            return HistoryPlace(progress: fraction, locator: PDFLocator.page(index), page: index + 1)
        }
        guard !locator.isEmpty else { return nil }
        return HistoryPlace(progress: fraction, locator: Self.historyLocator(locator), page: nil)
    }

    static func historyLocator(_ locator: String) -> String? {
        guard locator.count <= 300, locator.hasPrefix("epubcfi(") || PDFLocator.pageIndex(locator) != nil else { return nil }
        return locator
    }

    var historyCard: HistoryBookCard? { book.map { ReadingClock.card(for: $0, on: LocalDay(Date())) } }

    /// The first page is visible: the book opened, reloaded, or a PDF reached its saved page.
    func noteHistoryOpened() {
        guard let clock = historyClock, let card = historyCard else { return }
        clock.opened(card, at: historyPlace)
    }

    /// A settled turn or scroll, or a PDF page reached by reading.
    func noteHistoryTurn() { historyClock?.turned(to: historyPlace) }

    func noteHistoryJump() { historyClock?.jumped() }

    /// A spoken stretch: the place is the spoken passage, wherever the page is.
    func noteHistorySpoken(_ spoken: ReadAloudSpokenPosition) {
        guard let clock = historyClock else { return }
        let position = spokenPosition(spoken)
        clock.spoke(at: position.map { HistoryPlace(progress: $0.fraction, locator: Self.historyLocator($0.locator), page: $0.page) })
    }

    /// Narration's state, from a subscription that also runs in the background (an `.onChange` may not).
    func attachHistoryListen(_ audio: ReadAloudSession) {
        guard let clock = historyClock else { return }
        historyListen = audio.$state.removeDuplicates().dropFirst().sink { [weak clock] state in
            switch state {
            case .playing: clock?.listen(.speaking, at: nil)
            case .loading: clock?.listen(.loading, at: nil)
            case .paused: clock?.listen(.paused, at: nil)
            case .idle, .finished, .failed: clock?.listen(.ended, at: nil)
            }
        }
    }

    func noteHistoryListenJump() { historyClock?.listenJumped() }
    func noteHistoryCovered(_ covered: Bool) { historyClock?.setCovered(covered) }
    func noteHistoryAskLeaf(_ open: Bool) { historyClock?.setAskLeafOpen(open) }
    func noteHistoryScene(active: Bool, background: Bool) {
        guard let clock = historyClock else { return }
        clock.setActive(active)
        if background { clock.enteredBackground() }
    }
    func noteHistoryClosed() {
        historyListen = nil
        historyClock?.closed()
    }
}
