import XCTest
@testable import LeafReader

final class FeatureGuideSearchTests: XCTestCase {
    func testRanksTitleThenRealControlThenEitherKeywordThenVisibleTextAndDetail() throws {
        let entries = try [
            entry("detail", title: "Retention", detail: "reading history"),
            entry("body", title: "About", body: "Keep reading history"),
            entry("en", title: "Time", english: ["Reading history"]),
            entry("zh", title: "Switch", chinese: ["Reading history"]),
            entry("control", title: "Record it", controls: ["Keep reading history"]),
            entry("title", title: "Reading history")
        ]
        XCTAssertEqual(search(entries, for: "reading history"), ["title", "control", "en", "zh", "detail", "body"])
    }

    func testExactThenPrefixThenSubstringWithCatalogOrderBreakingTies() throws {
        let entries = try [
            entry("substring", title: "Start Listen"),
            entry("prefix", title: "Listen options"),
            entry("exact-first", title: "Listen"),
            entry("exact-second", title: "Listen")
        ]
        XCTAssertEqual(search(entries, for: "listen"), ["exact-first", "exact-second", "prefix", "substring"])
    }

    func testMultiTermRankingComparesWeakestMatchThenRemainingTiers() throws {
        let entries = try [
            entry("many-body-hits", title: "Weekly", body: "reading reading goal goal"),
            entry("one-title-one-body", title: "Weekly goal", body: "reading time"),
            entry("two-control", title: "Settings", controls: ["reading goal"]),
            entry("one-title-one-control", title: "Goal", controls: ["Reading time"]),
            entry("only-one-term", title: "Reading time"),
            entry("all-title", title: "Reading goal")
        ]
        XCTAssertEqual(search(entries, for: "reading goal"), [
            "all-title", "one-title-one-control", "two-control", "one-title-one-body", "many-body-hits"
        ])
    }

    func testMatchesHanSubstringsMixedScriptsAndBothKeywordSetsOnEveryQuery() throws {
        let entries = try [
            entry("history", title: "Reading history", english: ["time"], chinese: ["每周阅读时间统计"]),
            entry("listen", title: "Listen", english: ["speech"], chinese: ["离线朗读设置"])
        ]
        XCTAssertEqual(search(entries, for: "阅读时间"), ["history"])
        XCTAssertEqual(search(entries, for: "阅 读 时间"), ["history"])
        XCTAssertEqual(search(entries, for: "  TIME阅读  "), ["history"])
        XCTAssertEqual(search(entries, for: "speech 朗读"), ["listen"])
        XCTAssertEqual(search(entries, for: "speech 阅读"), [])
    }

    func testNormalizesCaseWhitespaceAndCompatibilityWidths() throws {
        let entries = try [
            entry("history", title: "Ｒｅａｄｉｎｇ History"),
            entry("notes", title: "カタカナ", english: ["office"])
        ]
        XCTAssertEqual(search(entries, for: "\t ＲＥＡＤＩＮＧ　 HISTORY \n"), ["history"])
        XCTAssertEqual(search(entries, for: "readinghistory"), ["history"])
        XCTAssertEqual(search(entries, for: "ｶﾀｶﾅ"), ["notes"])
        XCTAssertEqual(search(entries, for: "oﬃce"), ["notes"])
        let stop = try [entry("stop", title: "Today's stop"), entry("finish", title: "A book’s last page")]
        XCTAssertEqual(search(stop, for: "today’s stop"), ["stop"])
        XCTAssertEqual(search(stop, for: "book's last"), ["finish"])
        XCTAssertTrue(FeatureGuideSearch.isEmpty(" \n\t　"))
        XCTAssertEqual(search(entries, for: "archive"), [])
    }

    func testReturnsOneRowPerIDWithoutMergingDuplicateTitles() throws {
        let entries = try [
            entry("first", title: "What is kept", controls: ["What is kept"], body: "What is kept"),
            entry("second", title: "What is kept"),
            entry("first", title: "What is kept")
        ]
        XCTAssertEqual(search(entries, for: "what is kept"), ["first", "second"])
    }

    func testGuideThemeTextContrast() throws {
        for theme in ReadingTheme.allCases {
            for background in [theme.canvasHex, theme == .black ? "#141414" : theme.backgroundHex] {
                for foreground in [theme.foregroundHex, theme.guideAccentHex] {
                    let lighter = max(try luminance(foreground), try luminance(background))
                    let darker = min(try luminance(foreground), try luminance(background))
                    XCTAssertGreaterThanOrEqual((lighter + 0.05) / (darker + 0.05), 4.5, theme.rawValue)
                }
            }
        }
    }

    private func luminance(_ hex: String) throws -> Double {
        let rgb = try XCTUnwrap(Int(hex.dropFirst(), radix: 16))
        let components = [16, 8, 0].map { shift -> Double in
            let value = Double((rgb >> shift) & 255) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return components[0] * 0.2126 + components[1] * 0.7152 + components[2] * 0.0722
    }

    private func search(_ entries: [FeatureGuideEntry], for query: String) -> [String] {
        FeatureGuideSearch(entries: entries, areaNames: [:]).results(for: query).map(\.id)
    }

    private func entry(
        _ id: String, title: String, controls: [String] = [], english: [String] = [],
        chinese: [String] = [], body: String = "Example", detail: String = ""
    ) throws -> FeatureGuideEntry {
        let object: [String: Any] = [
            "id": id, "area": "test",
            "copy": ["en": [
                "title": title, "summary": [body], "where": [], "default": [], "limits": [],
                "kept": [], "since": [], "moreDetail": [["kind": "paragraph", "text": detail]]
            ]],
            "controls": controls, "searchWords": ["en": english, "zh-Hans": chinese],
            "firstVersion": NSNull(), "related": []
        ]
        return try JSONDecoder().decode(FeatureGuideEntry.self, from: JSONSerialization.data(withJSONObject: object))
    }
}
