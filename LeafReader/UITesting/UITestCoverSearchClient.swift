#if DEBUG
import Foundation
import UIKit

/// Covers for Find cover's UI tests, in the shape the sites give them, without the network.
/// The images are drawn here: a coloured card with the edition's name, large enough to pass,
/// except one deliberately narrow cover that must be left out.
///
/// - The Keeper's Log (the About fixture, ISBN 9780306406157): Open Library has the ISBN's own
///   edition; by title and author it has two more editions, plus one by another author, one of
///   volume 2 and one too narrow, which are all left out.
/// - 城南旧事: Douban and WeRead each have two editions by 林海音 and one by someone else.
/// - Any other title: no site has a cover.
struct UITestCoverSearchClient: CoverSearching {
    private final class Attempts: @unchecked Sendable {
        private let lock = NSLock(); private var failed: Set<String> = []
        func firstFailure(_ key: String) -> Bool { lock.lock(); defer { lock.unlock() }; return failed.insert(key).inserted }
    }
    private static let attempts = Attempts()

    func candidates(_ lookup: CoverLookup, query: CoverQuery) async throws -> [CoverCandidate] {
        try await Task.sleep(for: .milliseconds(400))
        if UITesting.flag(.coverOffline) { throw CoverSearchError.unavailable }
        if UITesting.flag(.coverSearchFailure), Self.attempts.firstFailure("\(lookup.site.rawValue)|\(lookup.kind)") {
            throw CoverSearchError.unavailable
        }
        switch (lookup.site, lookup.kind) {
        case (.openLibrary, .isbn):
            guard query.isbns.contains("9780306406157") else { return [] }
            return [candidate(.openLibrary, "The Keeper's Log", "Leaf Fixtures", "2026", "keeper-isbn", verified: true)]
        case (.douban, .isbn), (.weread, .isbn):
            return []
        case (.openLibrary, .titleAndAuthor):
            guard WebNovelText.title(query.title) == WebNovelText.title("The Keeper's Log") else { return [] }
            return [
                candidate(.openLibrary, "The Keeper's Log", "Leaf Fixtures", "2019", "keeper-2019"),
                candidate(.openLibrary, "The Keeper's Log", "Someone Else", "2015", "keeper-other-author"),
                candidate(.openLibrary, "The Keeper's Log 2", "Leaf Fixtures", "2021", "keeper-volume-2"),
                candidate(.openLibrary, "The Keeper's Log", "Leaf Fixtures", "2011", "keeper-narrow"),
                candidate(.openLibrary, "The Keeper's Log: A Novel", "Leaf Fixtures", "2022", "keeper-2022"),
            ]
        case (.douban, .titleAndAuthor):
            guard WebNovelText.title(query.title, mainOnly: true) == "城南旧事" else { return [] }
            return [
                candidate(.douban, "城南旧事", "林海音", "2019", "chengnan-douban-2019"),
                candidate(.douban, "城南旧事", "张三", "2010", "chengnan-other-author"),
                candidate(.douban, "城南旧事", "林海音", "2008", "chengnan-douban-2008"),
            ]
        case (.weread, .titleAndAuthor):
            guard WebNovelText.title(query.title, mainOnly: true) == "城南旧事" else { return [] }
            return [
                candidate(.weread, "城南旧事", "林海音", "2020", "chengnan-weread-2020"),
                candidate(.weread, "城南旧事（名家导读版）", "林海音", nil, "chengnan-weread-guide"),
            ]
        }
    }

    func image(_ candidate: CoverCandidate) async throws -> Data {
        let name = candidate.imageURL.deletingPathExtension().lastPathComponent
        let narrow = name.hasSuffix("narrow")
        return Self.draw(label: [candidate.title, candidate.year].compactMap { $0 }.joined(separator: "\n"),
                         size: narrow ? CGSize(width: 300, height: 450) : CGSize(width: 600, height: 900),
                         hue: CGFloat(name.unicodeScalars.reduce(0) { $0 + Int($1.value) } % 360) / 360)
    }

    private func candidate(_ site: CoverSite, _ title: String, _ author: String, _ year: String?, _ image: String, verified: Bool = false) -> CoverCandidate {
        CoverCandidate(site: site, title: title, author: author, year: year,
                       imageURL: URL(string: "https://covers.fixture.invalid/\(image).png")!,
                       pageURL: URL(string: "https://books.fixture.invalid/\(image)"), verifiedISBN: verified)
    }

    /// The photo Choose from Photos hands over in UI tests: a landscape picture, so the
    /// stored cover shows it was scaled to 900 pixels tall.
    static func photo() -> Data {
        draw(label: "PHOTO\nfrom the library", size: CGSize(width: 1600, height: 2400), hue: 0.08)
    }

    static func draw(label: String, size: CGSize, hue: CGFloat) -> Data {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1; format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor(hue: hue, saturation: 0.55, brightness: 0.75, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor(white: 1, alpha: 0.25).setFill()
            context.fill(CGRect(x: 0, y: size.height * 0.62, width: size.width, height: size.height * 0.2))
            let style = NSMutableParagraphStyle(); style.alignment = .center
            let text = NSAttributedString(string: label, attributes: [
                .font: UIFont.systemFont(ofSize: size.width * 0.09, weight: .bold), .foregroundColor: UIColor.white, .paragraphStyle: style])
            text.draw(in: CGRect(x: size.width * 0.08, y: size.height * 0.2, width: size.width * 0.84, height: size.height * 0.4))
        }
        return image.pngData() ?? Data()
    }
}
#endif
