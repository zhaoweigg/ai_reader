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
        XCTAssertEqual(new.map(\.id), ["places.journey", "places.share-card", "library.daily-quote"])
        XCTAssertEqual(new.map(\.english.title), ["Book journey", "Share a book journey card", "Quote of the day"])
    }

    func testBookJourneyCardGuideMatchesTheSettingsPrivacyCopy() throws {
        let catalog = try bundled()
        let card = try XCTUnwrap(catalog.entry(id: "places.share-card"))
        let search = try XCTUnwrap(FeatureGuideSearch.bundled)
        for query in ["Book journey", "Share card", "share city names", "分享卡片", "分享城市名称"] {
            XCTAssertTrue(search.results(for: query).map(\.id).contains(card.id), query)
        }
        let wording = BookJourneyCardWording(language: OfflineMapLanguage(locale: Locale(identifier: "en")))
        XCTAssertEqual(card.english.summary.first, wording.text("privacy"))
        XCTAssertTrue(wording.text("privacy").hasSuffix("You can add up to two city names each time."))
        for id in ["places.kept", "overview.privacy"] {
            let entry = try XCTUnwrap(catalog.entry(id: id))
            XCTAssertEqual(entry.english.sent?.first { $0.label == "Share card" }?.value, wording.text("privacy"))
        }
    }

    /// Part 4: the map glides now; the entry says so, and "reading order" finds it first.
    func testBookJourneyGuideSaysTheMapGlides() throws {
        let catalog = try bundled()
        let journey = try XCTUnwrap(catalog.entry(id: "places.journey"))
        let search = try XCTUnwrap(FeatureGuideSearch.bundled)
        XCTAssertEqual(search.results(for: "阅读顺序").first?.id, journey.id)
        // "order" also names the Library's sort order, which ranks first in English.
        XCTAssertTrue(search.results(for: "reading order").prefix(3).map(\.id).contains(journey.id))
        for query in ["Book journey", "Play journey", "阅读旅程", "阅读足迹", "读书足迹"] {
            XCTAssertTrue(search.results(for: query).map(\.id).contains(journey.id), query)
        }
        let map = try XCTUnwrap(journey.english.limits.first { $0.label == "The map" })
        XCTAssertTrue(map.value.hasPrefix("Glides from city to city"), map.value)
        XCTAssertFalse(map.value.contains("Stays still"))
    }

    func testChineseWordsFindTheirFeature() throws {
        let catalog = try bundled()
        let search = try XCTUnwrap(FeatureGuideSearch.bundled)
        XCTAssertTrue(search.results(for: "指南").map(\.id).contains("settings.guide"))
        // What people type, and the entry that should come first.
        for (query, id) in [
            ("朗读", "listen.start"), ("阅读时间", "history.recording"), ("书架", "library.search"),
            ("阅读记录", "history.recording"), ("书单", "discover.lists"), ("提醒我", "goals.reminder"),
            ("连续阅读", "history.statistics"), ("怎么换字体", "reader.appearance"), ("怎么导入书", "library.adding"),
            ("怎么开护眼模式", "reader.themes"), ("怎么听书", "listen.start"), ("書籤", "notes.bookmarks"),
            ("閱讀時間", "history.recording"), ("怎麼換字體", "reader.appearance"), ("书签怎么用", "notes.bookmarks"),
            ("朗读怎么用", "listen.start"), ("同步怎么用", "sync.turn-on"), ("笔记怎么用", "notes.written"),
            ("朗读功能", "listen.start"), ("笔记功能", "notes.written"), ("怎么设置提醒", "goals.reminder"),
            ("怎么设置字体", "reader.appearance"), ("怎么设置朗读", "listen.start"), ("怎么删除高亮", "notes.highlights"),
            ("语言", "basics.languages"), ("怎么改语言", "basics.languages"), ("怎么设置中文", "basics.languages"),
            ("格式", "reader.formats"), ("支持什么格式", "reader.formats"), ("我的书在哪", "library.search"),
            ("我的书", "library.search"), ("它会上传我的书吗", "overview.privacy"), ("模型", "ask-leaf.provider"),
            ("怎么换模型", "ask-leaf.provider"), ("怎么清除高亮", "notes.highlights"), ("怎么加书签", "notes.bookmarks"),
            ("怎么删除书签", "notes.bookmarks"), ("怎么改提醒时间", "goals.reminder"), ("怎么使用", "overview.features"),
            ("如何使用", "overview.features"), ("支持epub吗", "reader.formats"), ("能看pdf吗", "reader.formats"),
            ("mac能用吗", "basics.devices"), ("怎么用chatgpt", "ask-leaf.provider"), ("怎么换背景", "reader.themes"),
            ("怎么跳页", "reader.controls"), ("怎么重新读", "library.finished"), ("今天的阅读量", "portion.start"),
            ("今天要读多少", "portion.start"), ("怎么搜索书", "library.search"), ("怎么搜索书里的字", "reader.search"),
            ("怎么导入PDF", "library.adding"), ("这个app怎么用", "overview.features"), ("有什么功能", "overview.features"),
            ("设置在哪", "overview.setup"), ("怎么删除一本图书", "library.removing"), ("帮助", "overview.features"),
            ("功能", "overview.features"), ("怎么用", "overview.features"), ("设置", "overview.setup"),
            ("删除", "library.removing"), ("功能介绍", "overview.features"), ("介绍", "overview.features"),
            ("國語", "ask-leaf.dictation"), ("廣東話", "ask-leaf.dictation"), ("朗讀", "listen.start"),
            ("字體", "reader.appearance"), ("夜间模式怎么开", "reader.themes"), ("怎么导出笔记", "notes.export"),
            ("收听", "listen.background"), ("锁屏收听", "listen.background"), ("后台", "listen.background"),
            ("后台能听吗", "listen.background"), ("复制段落", "reader.selection"), ("怎么复制段落", "reader.selection"),
            ("书签和笔记", "notes.bookmarks"), ("下载超时", "discover.book-page"), ("本地匹配被隐藏", "library.search"),
            ("书库未找到", "library.search"), ("自动查评分", "library.about"), ("纽约时报书评", "discover.ratings"), ("nyt reviews", "discover.ratings"), ("全书库搜索", "library.search"),
            ("怎么删除书里的笔记", "notes.written"), ("怎么删除书中的高亮", "notes.highlights"), ("怎么删除书里的书签", "notes.bookmarks"),
            ("删除书", "library.removing"), ("删掉书", "library.removing"), ("怎么删除书", "library.removing"),
            ("怎么删书", "library.removing"), ("怎么删除书架上的书", "library.removing"), ("怎么删掉书签", "notes.bookmarks"),
            ("怎么删掉笔记", "notes.written"), ("怎么删掉高亮", "notes.highlights"), ("怎么删掉书里的笔记", "notes.written"),
            ("怎么删掉书中的高亮", "notes.highlights"), ("怎么删掉书上的书签", "notes.bookmarks"), ("怎么删掉对话", "ask-leaf.panel"),
            ("怎么删掉书", "library.removing"), ("怎么删掉这本书", "library.removing"), ("听写语言", "ask-leaf.dictation"), ("每日名言", "library.daily-quote"), ("每日一句", "library.daily-quote"),
            ("名人名言", "library.daily-quote"), ("怎么关闭名言", "library.daily-quote"), ("名言", "library.daily-quote"),
        ] {
            XCTAssertEqual(search.results(for: query).first?.id, id, query)
        }
        XCTAssertEqual(search.results(for: "书签和笔记").prefix(2).map(\.id), ["notes.bookmarks", "notes.written"])
        XCTAssertTrue(search.results(for: "天马行空乱写").isEmpty)
        let han = #"\p{Han}"#
        for entry in catalog.entries {
            XCTAssertTrue(entry.searchWords["zh-Hans"]?.contains { $0.range(of: han, options: .regularExpression) != nil } == true, entry.id)
        }
    }

    func testPrivacyPageListsWhatIsSentApartFromWhatIsKept() throws {
        let copy = try XCTUnwrap(bundled().entry(id: "overview.privacy")).english
        XCTAssertEqual(copy.sent?.first?.label, "Ask Leaf")
        XCTAssertEqual(copy.kept.map(\.label), ["Stays here", "Keys and sign-ins", "Agent traces", "Where I read"])
        // Two rows say in one sentence what is kept here and what sync copies.
        let keptAndCopied = ["ask-leaf.sent", "basics.languages"]
        for entry in try bundled().entries {
            XCTAssertFalse(entry.english.kept.contains { $0.value.contains("AI provider you set up") }, entry.id)
            XCTAssertEqual(entry.english.kept.contains { $0.value.contains("when iCloud sync is on") }, keptAndCopied.contains(entry.id), entry.id)
            // What also goes to iCloud Drive or into a backup is not on this device only.
            XCTAssertFalse(entry.english.kept.contains { $0.label == "On this device only" && !$0.value.contains("Keychain") }, entry.id)
        }
    }

    /// About this book never asks the New York Times; only Discover's pages say that Leaf does.
    func testOnlyDiscoverSaysTheTimesReceivesAnISBNAndTheKey() throws {
        let catalog = try bundled()
        let about = try XCTUnwrap(catalog.entry(id: "library.about")).english.sent ?? []
        XCTAssertFalse(about.contains { $0.value.contains("Books key") })
        XCTAssertTrue(about.contains { $0.value.contains("never asks the New York Times") })
        let privacy = try XCTUnwrap(catalog.entry(id: "overview.privacy")).english.sent ?? []
        XCTAssertTrue(privacy.contains { $0.value.contains("Only from a Discover book page, and only if you saved a New York Times Books key") })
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
