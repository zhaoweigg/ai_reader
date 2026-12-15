import PDFKit
import UIKit

/// A viewport label placed between the PDF's rendered pages.
final class ReaderPortionPDFCue: UILabel {
    private static let gap: CGFloat = 4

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

    func position(in view: PDFView, pageIndex: Int?) {
        guard let pageIndex, let document = view.document, let page = view.currentPage,
              document.index(for: page) == pageIndex else { isHidden = true; return }
        let paper = view.convert(page.bounds(for: view.displayBox), from: page)
        let visibleWidth = paper.intersection(view.bounds)
        let nextTop = document.page(at: pageIndex + 1).map {
            view.convert($0.bounds(for: view.displayBox), from: $0).minY
        } ?? .infinity
        let target = CGRect(x: visibleWidth.minX, y: paper.maxY + Self.gap,
                            width: visibleWidth.width, height: ceil(font.lineHeight))
        guard !visibleWidth.isNull, !visibleWidth.isEmpty, view.bounds.intersects(target), target.maxY <= nextTop else {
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
