import PDFKit
import UIKit

/// A viewport label placed between the PDF's rendered pages.
final class ReaderPortionPDFCue: UILabel {
    private static let gap: CGFloat = 4
    static let pillGap: CGFloat = 8

    init() {
        super.init(frame: .zero)
        text = "Stop after this page"
        textAlignment = .center
        adjustsFontForContentSizeCategory = true
        adjustsFontSizeToFitWidth = true
        minimumScaleFactor = 0.75
        font = .preferredFont(forTextStyle: .footnote)
        isUserInteractionEnabled = false
        isHidden = true
        accessibilityIdentifier = "readerPortionPDFCue"
    }

    required init?(coder: NSCoder) { return nil }

    var pageGap: CGFloat { ceil(font.lineHeight) + 2 * Self.gap }
    var minimumWidth: CGFloat { ceil(intrinsicContentSize.width * minimumScaleFactor) }

    func position(in view: PDFView, pageIndex: Int?, avoiding pill: CGRect?) {
        guard let pageIndex, let document = view.document, let page = view.currentPage,
              document.index(for: page) == pageIndex else { isHidden = true; return }
        let paper = view.convert(page.bounds(for: view.displayBox), from: page)
        let visibleWidth = paper.intersection(view.bounds)
        guard !visibleWidth.isNull, !visibleWidth.isEmpty else { isHidden = true; return }
        let nextTop = document.page(at: pageIndex + 1).map {
            view.convert($0.bounds(for: view.displayBox), from: $0).minY
        } ?? .infinity
        let width = min(visibleWidth.width, ceil(intrinsicContentSize.width) + 4)
        var target = CGRect(x: visibleWidth.midX - width / 2, y: paper.maxY + Self.gap,
                            width: width, height: ceil(font.lineHeight))
        if let pill, target.intersects(pill.insetBy(dx: -Self.pillGap, dy: 0)) {
            let leading = max(view.bounds.minX, pill.maxX + Self.pillGap)
            target.size.width = min(width, max(0, view.bounds.maxX - leading))
            target.origin.x = max(leading, min(target.minX, view.bounds.maxX - target.width))
        }
        guard target.width >= minimumWidth, view.bounds.contains(target), target.maxY <= nextTop else {
            isHidden = true
            return
        }
        frame = target
        isHidden = false
        #if DEBUG
        if UITesting.isActive {
            let paperInWindow = view.convert(paper, to: nil)
            accessibilityValue = "page=\(pageIndex + 1);bottom=\(paperInWindow.maxY)"
        }
        #endif
    }
}
