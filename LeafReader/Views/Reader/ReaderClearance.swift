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
    var nextVolumeBottom: CGFloat {
        pillBottom + (returnPillHeight.map { $0 + Self.edgeGap } ?? 0)
    }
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
    private var baselineBottom: CGFloat = 0
    private var appliedBottom: CGFloat?
    private var amount: CGFloat = 0

    func apply(_ height: CGFloat, to view: PDFView, portionCueHeight: CGFloat = 0) {
        func find(_ parent: UIView) -> UIScrollView? {
            for child in parent.subviews {
                if let scroll = child as? UIScrollView { return scroll }
                if let scroll = find(child) { return scroll }
            }
            return nil
        }
        guard let target = find(view) else { return }
        if scroll !== target {
            scroll = target; baselineBottom = target.contentInset.bottom; appliedBottom = nil; amount = 0
        } else if let appliedBottom, abs(target.contentInset.bottom - appliedBottom) > 0.5 {
            // PDFKit may recenter a short page after zoom or rotation.
            baselineBottom = target.contentInset.bottom
        }
        let requested = min(max(0, view.bounds.height - 44), max(0, height.isFinite ? height : 0))
        var next = requested
        if requested > 0 || portionCueHeight > 0, let document = view.document,
           let page = document.page(at: document.pageCount - 1) {
            if portionCueHeight > 0 {
                // The cue is below paper, so trailing blank paper cannot clear it. At
                // small scales the native page break can also be shorter than the cue.
                let paper = view.convert(page.bounds(for: view.displayBox), from: page)
                let bottom = view.convert(CGPoint(x: paper.midX, y: paper.maxY), to: target).y
                let safeArea = target.adjustedContentInset.bottom - target.contentInset.bottom
                let trailing = target.contentSize.height + baselineBottom + safeArea - bottom
                next += max(0, portionCueHeight - trailing)
            } else if requested > 0, let text = page.string, !text.isEmpty,
                      let selection = page.selection(for: NSRange(location: 0, length: text.utf16.count)) {
                let paper = view.convert(page.bounds(for: view.displayBox), from: page)
                let ink = view.convert(selection.bounds(for: page), from: page)
                next = max(0, requested - max(0, paper.maxY - ink.maxY))
            }
        }
        guard next > 0 || amount > 0 else { return }
        let bottom = baselineBottom + next
        guard appliedBottom == nil || abs(target.contentInset.bottom - bottom) > 0.5 else { return }
        let oldMaximum = max(-target.adjustedContentInset.top,
            target.contentSize.height + target.adjustedContentInset.bottom - target.bounds.height)
        let followsEnd = amount > 0 && abs(target.contentOffset.y - oldMaximum) < 3
        var inset = target.contentInset; inset.bottom = bottom
        amount = next; appliedBottom = bottom
        target.contentInset = inset
        let maximum = max(-target.adjustedContentInset.top,
            target.contentSize.height + target.adjustedContentInset.bottom - target.bounds.height)
        let y = followsEnd ? maximum : min(target.contentOffset.y, maximum)
        if abs(y - target.contentOffset.y) > 0.5 { target.setContentOffset(CGPoint(x: target.contentOffset.x, y: y), animated: false) }
    }
}
