import Foundation
import XCTest
@testable import LeafReader

/// Checks the guide that ships inside the app, not the fixture.
final class FeatureGuideBundleTests: XCTestCase {
    func testOpensEveryShippedEntry() throws {
        let catalog = try bundled()
        XCTAssertEqual(catalog.orderedAreas.map(\.id), [
            "overview", "library", "places", "history", "goals", "reader", "notes", "voice-notes", "listen",
            "portion", "ask-leaf", "discover", "settings", "sync", "basics",
        ])
        XCTAssertEqual(catalog.manifest.groups.map(\.name), ["Library", "In a book", "More in Leaf"])
        XCTAssertEqual(Set(catalog.entries.map(\.id)).count, catalog.entries.count)
        for area in catalog.orderedAreas {
            XCTAssertFalse(catalog.entries(in: area.id).isEmpty, area.id)
        }
        for entry in catalog.entries {
            XCTAssertEqual(catalog.entry(id: entry.id)?.english.title, entry.english.title, entry.id)
        }
        // The four topics that sit above the areas on the guide's first screen.
        XCTAssertEqual(catalog.entries(in: catalog.manifest.overviewArea).map(\.id), [
            "overview.features", "overview.defaults", "overview.setup", "overview.privacy",
        ])
    }

    func testNewInLeafShowsTheLatestFeatures() throws {
        let new = try bundled().newEntries
        XCTAssertEqual(new.map(\.id), ["goals.reminder", "goals.weekly", "goals.books"])
        XCTAssertEqual(new.map(\.english.title), ["Reminder", "Time each week", "Books in a year"])
    }

    func testChineseWordsFindTheirFeature() throws {
        let catalog = try bundled()
        let search = try XCTUnwrap(FeatureGuideSearch.bundled)
        XCTAssertEqual(search.results(for: "朗读").first?.id, "listen.start")
        XCTAssertEqual(search.results(for: "阅读时间").first?.id, "history.recording")
        XCTAssertTrue(search.results(for: "指南").map(\.id).contains("settings.guide"))
        for (query, id) in [
            ("书架", "library.search"), ("阅读记录", "history.recording"), ("书单", "discover.lists"),
            ("提醒我", "goals.reminder"), ("连续阅读", "history.statistics"),
            ("怎么导入书", "library.adding"), ("怎么换字体", "reader.appearance"), ("夜间模式怎么开", "reader.themes"),
            ("怎么导出笔记", "notes.export"), ("書籤", "notes.bookmarks"), ("朗讀", "listen.start"), ("字體", "reader.appearance"),
            ("國語", "ask-leaf.dictation"), ("廣東話", "ask-leaf.dictation"),
        ] {
            XCTAssertEqual(search.results(for: query).first?.id, id, query)
        }
        XCTAssertTrue(search.results(for: "天马行空乱写").isEmpty)
        let han = #"\p{Han}"#
        for entry in catalog.entries {
            XCTAssertTrue(entry.searchWords["zh-Hans"]?.contains { $0.range(of: han, options: .regularExpression) != nil } == true, entry.id)
        }
    }

    func testPrivacyPageListsWhatIsSentApartFromWhatIsKept() throws {
        let copy = try XCTUnwrap(bundled().entry(id: "overview.privacy")).english
        XCTAssertEqual(copy.sent?.first?.label, "Ask Leaf")
        XCTAssertEqual(copy.kept.map(\.label), ["Stays here", "Keys and sign-ins", "Agent traces"])
        for entry in try bundled().entries {
            XCTAssertFalse(entry.english.kept.contains { $0.value.contains("AI provider you set up") || $0.value.contains("when iCloud sync is on") }, entry.id)
        }
    }

    func testEveryDestinationHasAnEntry() throws {
        let catalog = try bundled()
        XCTAssertEqual(Set(catalog.entries.compactMap(\.destination)), Set(FeatureGuideDestination.allCases))
        for help in FeatureGuideHelp.allCases {
            XCTAssertEqual(catalog.entry(id: help.entryID)?.destination, help.destination)
        }
    }

    private func bundled() throws -> FeatureGuideCatalog {
        try FeatureGuideCatalog.bundled.get()
    }
}
