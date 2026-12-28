import SwiftUI
import PDFKit

struct ReaderChatFrame: PreferenceKey {
    static var defaultValue: CGRect? = nil
    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) { value = nextValue() ?? value }
}

struct ReaderAudioFrame: PreferenceKey {
    static var defaultValue: CGRect? = nil
    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) { value = nextValue() ?? value }
}

struct ReaderReturnPillFrame: PreferenceKey {
    static var defaultValue: CGRect? = nil
    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) { value = nextValue() ?? value }
}

enum ReaderControl: Hashable {
    case header, headerTitle, footer, progressRow, returnPill
}

struct ReaderControlHeights: PreferenceKey {
    static let defaultValue: [ReaderControl: CGFloat] = [:]
    static func reduce(value: inout [ReaderControl: CGFloat], nextValue: () -> [ReaderControl: CGFloat]) {
        value.merge(nextValue()) { _, measured in measured }
    }
}

extension View {
    func measureReaderControl(_ control: ReaderControl) -> some View {
        background {
            GeometryReader { geometry in
                Color.clear.preference(key: ReaderControlHeights.self, value: [control: geometry.size.height])
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// Overlay padding in the book's safe area. Measuring the views themselves
/// keeps the text surface independent of the controls and their contents.
struct ReaderControlInsets {
    let showsControls: Bool
    let headerHeight: CGFloat
    let footerHeight: CGFloat
    let audioHeight: CGFloat?
    let returnPillHeight: CGFloat?
    /// How far the footer reaches into the gap above it at the largest text sizes.
    var footerOverflow: CGFloat = 0

    private static let footerGap: CGFloat = 15
    private static let edgeGap: CGFloat = 12
    private static let tightEdgeGap: CGFloat = 8
    private static let headerGap: CGFloat = 19
    // Preserve the slight overlap of the rounded player and pill edges.
    private static let audioEdgeOverlap: CGFloat = 1.5

    var launcherBottom: CGFloat { footerHeight + Self.footerGap }
    var playerBottom: CGFloat { showsControls ? launcherBottom : Self.edgeGap }
    var playerTopWithChat: CGFloat { showsControls ? headerHeight + Self.headerGap : Self.tightEdgeGap }
    var pillBottom: CGFloat {
        let base = showsControls ? launcherBottom : Self.edgeGap + Self.tightEdgeGap
        return base + (audioHeight.map { $0 - Self.audioEdgeOverlap } ?? 0)
    }
    /// Free room under the way-back pill, which rests on the player while the controls show.
    var pillRoomBelow: CGFloat {
        guard audioHeight == nil else { return showsControls ? 0 : Self.tightEdgeGap - Self.audioEdgeOverlap }
        return showsControls ? max(0, Self.footerGap - footerOverflow) : Self.edgeGap + Self.tightEdgeGap
    }
    var nextVolumeBottom: CGFloat {
        // The card keeps clear of the room the pill's close button takes above the pill.
        pillBottom + (returnPillHeight.map { $0 + max(Self.edgeGap, ReaderReturnPillClose.reach(pillHeight: $0, roomBelow: pillRoomBelow).top) } ?? 0)
    }
}

/// The way-back pill's close button takes touches past the pill's own edges: a finger pad lands
/// below or beside where a long nail aims. Only touches reach out; the pill keeps its size.
enum ReaderReturnPillClose {
    /// The button's part of the pill, from the end of the label to the pill's edge.
    static let column: CGFloat = 48
    static let trailing: CGFloat = 14
    static let minimumHeight: CGFloat = 56
    /// Kept even between the header and a tall player in landscape, where it takes the header's empty lower edge.
    static let leastHeight: CGFloat = 44
    private static let above: CGFloat = 12
    /// Kept free over Ask Leaf's panel, for its grabber.
    static let panelGap: CGFloat = 8

    /// Takes the free room below. Where that is short, it reaches further up instead.
    static func reach(pillHeight: CGFloat, roomBelow: CGFloat, roomAbove: CGFloat = .infinity) -> EdgeInsets {
        let bottom = max(0, roomBelow)
        let top = min(max(above, minimumHeight - pillHeight - bottom), max(0, roomAbove))
        return EdgeInsets(top: max(top, leastHeight - pillHeight - bottom),
                          leading: 0, bottom: bottom, trailing: trailing)
    }
}

extension CGRect {
    /// PDFKit answers with an endless or empty rectangle for text it has no place for.
    var hasPlace: Bool { !isNull && !isInfinite && !isEmpty && [minX, minY, width, height].allSatisfy(\.isFinite) }
}

enum ReaderClearance {
    static func height(book: CGRect, chat: CGRect?) -> CGFloat {
        guard book.height > 0, let chat, book.intersects(chat) else { return 0 }
        // The panel's measured top includes its resize and keyboard position.
        return min(max(0, book.height - 44), max(0, book.maxY - chat.minY + 12))
    }
}

/// PDFKit owns layout and zoom. Only extend its native scroll range, never its
/// page bounds, so highlights, selected ranges and saved PDF locations stay valid.
@MainActor final class PDFReadingClearance {
    private(set) weak var scroll: UIScrollView?
    private var bottom = Edge()
    private var top = Edge()
    /// The room was made for Ask Leaf or the portion cue: at the end of the document, the page stays at the end.
    private var keepsEnd = false
    /// Of the room below, what only the way-back pill needs.
    private var pillRoom: CGFloat = 0

    /// One edge of the scroll view: the inset PDFKit gave it, and what Leaf added.
    private struct Edge {
        private var baseline: CGFloat = 0
        private var applied: CGFloat?
        private(set) var amount: CGFloat = 0

        mutating func follow(_ inset: CGFloat) {
            // PDFKit may recenter a short page after zoom or rotation.
            if applied.map({ abs(inset - $0) > 0.5 }) ?? true { baseline = inset }
        }
        /// The inset to set, or nil when it is already right.
        mutating func set(_ next: CGFloat, over inset: CGFloat) -> CGFloat? {
            guard next > 0 || amount > 0 else { return nil }
            let value = baseline + next
            guard applied == nil || abs(inset - value) > 0.5 else { return nil }
            amount = next; applied = value
            return value
        }
        var native: CGFloat { baseline }
    }

    /// `spoken`: what covers the book while Leaf reads aloud, so that Follow can bring the first
    /// and the last line of the document into clear view. `pill`: the same for the way-back pill
    /// above the player, which goes away by itself; the book does not move then. `startsAtTop`: PDFKit centres a document
    /// shorter than the view, unless there is room enough to scroll.
    func apply(_ height: CGFloat, to view: PDFView, portionCueHeight: CGFloat = 0, spoken: UIEdgeInsets = .zero, pill: CGFloat = 0, startsAtTop: Bool = false) {
        func find(_ parent: UIView) -> UIScrollView? {
            for child in parent.subviews {
                if let scroll = child as? UIScrollView { return scroll }
                if let scroll = find(child) { return scroll }
            }
            return nil
        }
        guard let target = find(view) else { return }
        if scroll !== target { scroll = target; bottom = Edge(); top = Edge(); keepsEnd = false; pillRoom = 0 }
        bottom.follow(target.contentInset.bottom); top.follow(target.contentInset.top)
        func bounded(_ height: CGFloat) -> CGFloat { min(max(0, view.bounds.height - 44), max(0, height.isFinite ? height : 0)) }
        /// A page's paper and its text, as they are on the screen.
        func printed(_ page: PDFPage) -> (paper: CGRect, ink: CGRect)? {
            guard let text = page.string, !text.isEmpty,
                  let selection = page.selection(for: NSRange(location: 0, length: text.utf16.count)) else { return nil }
            let paper = page.bounds(for: view.displayBox), ink = selection.bounds(for: page)
            // PDFKit can have no place for the text: then count on text to the edges of the paper.
            return (view.convert(paper, from: page), view.convert(ink.hasPlace ? ink : paper, from: page))
        }
        let requested = bounded(max(height, spoken.bottom))
        var next = requested
        if requested > 0 || portionCueHeight > 0, let document = view.document,
           let page = document.page(at: document.pageCount - 1) {
            if portionCueHeight > 0 {
                // The cue is below paper, so trailing blank paper cannot clear it. At
                // small scales the native page break can also be shorter than the cue.
                let paper = view.convert(page.bounds(for: view.displayBox), from: page)
                let bottom = view.convert(CGPoint(x: paper.midX, y: paper.maxY), to: target).y
                let safeArea = target.adjustedContentInset.bottom - target.contentInset.bottom
                let trailing = target.contentSize.height + self.bottom.native + safeArea - bottom
                next += max(0, portionCueHeight - trailing)
            } else if requested > 0, let (paper, ink) = printed(page) {
                next = max(0, requested - max(0, paper.maxY - ink.maxY))
            }
        }
        if pill > 0, let document = view.document, let page = document.page(at: document.pageCount - 1), let (paper, ink) = printed(page) {
            pillRoom = max(0, bounded(pill) - max(0, paper.maxY - ink.maxY) - next)
        } else if pillRoom > 0 {
            // The room goes as soon as the book does not rest on it.
            let safeArea = target.adjustedContentInset.bottom - target.contentInset.bottom
            let used = target.contentOffset.y + target.bounds.height - target.contentSize.height - safeArea - bottom.native
            pillRoom = spoken == .zero ? 0 : min(pillRoom, max(0, used - next))
        }
        next += pillRoom
        var above: CGFloat = 0
        if spoken.top > 0, let page = view.document?.page(at: 0), let (paper, ink) = printed(page) {
            above = max(0, bounded(spoken.top) - max(0, ink.minY - paper.minY))
        }
        if startsAtTop { next = max(next, view.bounds.height - target.contentSize.height - top.native - above - bottom.native + 1) }
        let keptEnd = keepsEnd && bottom.amount > 0
        let newBottom = bottom.set(next, over: target.contentInset.bottom), newTop = top.set(above, over: target.contentInset.top)
        keepsEnd = height > 0 || portionCueHeight > 0
        guard newBottom != nil || newTop != nil else { return }
        let followsEnd = newBottom != nil && keptEnd && abs(target.contentOffset.y - Self.range(of: target).upperBound) < 3
        let offset = target.contentOffset
        var inset = target.contentInset
        if let newBottom { inset.bottom = newBottom }
        if let newTop { inset.top = newTop }
        target.contentInset = inset
        let range = Self.range(of: target)
        let y = followsEnd ? range.upperBound : min(max(offset.y, range.lowerBound), range.upperBound)
        if abs(y - target.contentOffset.y) > 0.5 { target.setContentOffset(CGPoint(x: offset.x, y: y), animated: false) }
    }
    /// How far the scroll view goes up and down.
    static func range(of scroll: UIScrollView) -> ClosedRange<CGFloat> {
        let top = -scroll.adjustedContentInset.top
        return top...max(top, scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height)
    }
}
