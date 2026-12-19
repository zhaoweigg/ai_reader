import SwiftUI
import XCTest
@testable import LeafReader

/// The quote takes the greeting's place at its height, whole. Measured with the real views, so
/// the numbers are those of the device the test runs on.
@MainActor final class DailyQuoteFitTests: XCTestCase {
    /// The Library's side margins.
    private let margins: CGFloat = 48
    /// Every width an iPhone can have from 375 points up.
    private let widths: [CGFloat] = [375, 390, 393, 402, 414, 420, 428, 430, 440]

    private func height(_ view: some View, _ width: CGFloat, _ size: DynamicTypeSize = .large) -> CGFloat {
        UIHostingController(rootView: view.dynamicTypeSize(size)).sizeThatFits(in: CGSize(width: width - margins, height: .greatestFiniteMagnitude)).height
    }

    /// The collection in the app. `TEST_RUNNER_LEAF_QUOTES_FILE` names others, not yet in it.
    private func collections() -> [(name: String, quotes: [DailyQuote])] {
        if let files = ProcessInfo.processInfo.environment["LEAF_QUOTES_FILE"] {
            return files.split(separator: ":").map { file in
                // A working collection may still lack its slots: they do not matter here.
                let data = try? Data(contentsOf: URL(fileURLWithPath: String(file)))
                var records = ((data.flatMap { try? JSONSerialization.jsonObject(with: $0) }) as? [String: Any])?["quotes"] as? [[String: Any]] ?? []
                for index in records.indices { records[index]["slot"] = 1 }
                return (String(file), records.compactMap { record in
                    (try? JSONSerialization.data(withJSONObject: record)).flatMap { try? JSONDecoder().decode(DailyQuote.self, from: $0) }
                })
            }
        }
        return [("the app", Array(DailyQuoteCollection(contentsOf: DailyQuotes.file).quotes.values))]
    }

    func testEveryQuoteFitsUncutAtTheDefaultSize() {
        for (name, quotes) in collections() {
            var report: [String] = [], counts: [DailyQuoteLine.Fit: Int] = [:]
            for quote in quotes {
                for width in widths {
                    let room = height(LibraryGreeting(), width)
                    let fitting = DailyQuoteBlock.fits.first { height(DailyQuoteLine(quote: quote, fit: $0), width) <= room }
                    if width == widths[0], let fitting { counts[fitting, default: 0] += 1 }
                    if fitting == nil {
                        let needed = height(DailyQuoteLine(quote: quote, fit: DailyQuoteBlock.fits.last!), width)
                        report.append("\(Int(width)) pt: \(quote.id) needs \(needed) of \(room)")
                    }
                }
            }
            print("QUOTE FIT \(name): \(quotes.count) quotes; at 375 pt \(counts)")
            report.sorted().forEach { print("QUOTE FIT", $0) }
            XCTAssertTrue(report.isEmpty, "\(name): \(report.count) do not fit")
        }
    }

    /// The bundled face is a subset. A character it lacks would come from another face.
    func testTheChineseFaceHasEveryCharacter() throws {
        let face = try XCTUnwrap(UIFont(name: "LXGWNeoZhiSong", size: 20) ?? UIFont.fontNames(forFamilyName: ReaderTypeface.zhiSong.rawValue).first.flatMap { UIFont(name: $0, size: 20) })
        for (name, quotes) in collections() {
            for quote in quotes where quote.language == .chinese {
                let missing = quote.words.filter { character in
                    var units = Array(String(character).utf16), glyphs = [CGGlyph](repeating: 0, count: units.count)
                    return !CTFontGetGlyphsForCharacters(face, &units, &glyphs, units.count)
                }
                XCTAssertTrue(missing.isEmpty, "\(name) \(quote.id): \(missing)")
            }
        }
    }

    /// The block itself: the greeting's height at the default size, so the tiles and the books
    /// below stand where they stand with Off; and never less than its text needs at any other.
    func testTheBlockKeepsTheGreetingsHeight() throws {
        let quote = { (words: String) in
            try JSONDecoder().decode(DailyQuote.self, from: JSONSerialization.data(withJSONObject: [
                "id": "fit", "language": "en", "slot": 1, "words": words, "work": "The Invented Novel", "kind": "book", "person": ["name": "Invented Writer"]]))
        }
        let short = try quote("Invented."), long = try quote(Array(repeating: "This line is invented for a test.", count: 12).joined(separator: " "))
        for width in [320] + widths {
            for quote in [short, long] {
                XCTAssertEqual(height(DailyQuoteBlock(quote: quote), width), height(LibraryGreeting(), width), accuracy: 0.01, "\(width)")
            }
            // With Bold Text a line may need a smaller style, or only the name fits.
            XCTAssertEqual(height(DailyQuoteBlock(quote: long).environment(\.legibilityWeight, .bold), width),
                           height(LibraryGreeting().environment(\.legibilityWeight, .bold), width), accuracy: 0.01, "Bold Text, \(width)")
            for size in DynamicTypeSize.allCases {
                let needed = height(DailyQuoteShortLine(quote: long), width, size)
                XCTAssertGreaterThanOrEqual(height(DailyQuoteBlock(quote: long), width, size), needed, "\(width) \(size)")
            }
        }
    }
}
