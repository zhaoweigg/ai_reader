#if DEBUG
import Foundation

/// Book journey's books and visits (`LEAF_UI_JOURNEY_FIXTURE`), for the player's and the
/// card's UI tests. Every book here is made up for the tests, and so is its text.
///
/// - *Night Ferry* (Aiko Maren), twelve chapters, read to 64 %: the write-up's sample. Three
///   areas and two pins, five visits on five days in November 2026: Tokyo (Read, chapters
///   2–3, 10–24 %), the Kyoto café (Read, chapter 4, 31–35 %), no place (Listened, chapter 4,
///   36–44 %), the Kyoto hotel (Read, chapter 5, 45–52 %) and Tokyo again (Read, chapter 9,
///   60–64 %).
/// - *窗边的树* (林小禾), chapters 第1章 to 第6章: one area the reader named 家, in Bothell,
///   three visits on 3, 6 and 8 December 2026.
/// - *The Lantern Keeper* (Iris Vale), eight chapters: three visits, none with a place.
/// - *A Hundred Mornings* (Noor Halden), thirty chapters: 100 visits at Tokyo and Kyoto and
///   with no place, two to a day every third day, the last one Finished here.
/// - *河边的灯* (沈禾), named Chinese chapters (晨雾 … 归途): one visit in 京都, one with no place.
///
/// Night Ferry is the book read last, so it is the Library's featured book.
enum UITestJourneyFixture {
    static let nightFerry = UITestPlacesFixture.nightFerry
    static let window = "窗边的树", lantern = "The Lantern Keeper", hundred = "A Hundred Mornings", river = "河边的灯"
    static let tokyo = "journey-tokyo", kyotoCafe = "journey-kyoto-cafe", kyotoHotel = "journey-kyoto-hotel"
    static let home = "journey-home", riverKyoto = "journey-river-kyoto"

    /// A made-up book: its title, author, chapter names and how far it was read.
    struct Fixture {
        let title: String
        let author: String
        let chapters: [String]
        let progress: Double
        /// Minutes before launch it was last read: the smallest is the featured book.
        let readMinutesAgo: Double
        var chinese: Bool { AreaLabel.isChinese(title) }
    }
    static let others: [Fixture] = [
        Fixture(title: lantern, author: "Iris Vale", chapters: (1...8).map { "Chapter \($0)" }, progress: 0.4, readMinutesAgo: 30),
        Fixture(title: hundred, author: "Noor Halden", chapters: (1...30).map { "Chapter \($0)" }, progress: 0.97, readMinutesAgo: 45),
        Fixture(title: window, author: "林小禾", chapters: (1...6).map { "第\($0)章" }, progress: 0.62, readMinutesAgo: 60),
        Fixture(title: river, author: "沈禾", chapters: ["晨雾", "渡口", "旧船", "灯塔", "归途"], progress: 0.5, readMinutesAgo: 75)
    ]

    // MARK: Library

    /// The library's books with the five fixture books added.
    static func books(_ books: [Book], disk: LibraryDisk) throws -> [Book] {
        var books = books
        let now = Date()
        func add(_ name: String, _ data: Data, title: String, author: String, progress: Double, locator: String, minutesAgo: Double) throws {
            let url = disk.root.appendingPathComponent(name)
            try data.write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            var book = try disk.prepareImport(url, existing: Set(books.map(\.fingerprint)))
            book.title = title; book.author = author
            book.progress = progress; book.locator = locator
            book.lastOpenedAt = now.addingTimeInterval(-minutesAgo * 60); book.lastReadAt = book.lastOpenedAt; book.positionUpdatedAt = book.lastReadAt
            books.append(book)
        }
        try add("Night Ferry.epub", UITestPlacesFixture.nightFerryEPUB(title: nightFerry), title: nightFerry, author: "Aiko Maren",
                progress: 0.64, locator: UITestPlacesFixture.locator(at: 0.64), minutesAgo: 15)
        for (index, book) in others.enumerated() {
            try add("journey-\(index).epub", epub(book), title: book.title, author: book.author, progress: book.progress,
                    locator: locator(book, at: book.progress), minutesAgo: book.readMinutesAgo)
        }
        return books
    }

    // MARK: Journal

    /// Fills an empty journal with the visits described above, for the fixture books among `books`.
    @MainActor
    static func seed(_ journal: ReadingPlaceJournal, books: [Book]) {
        var fingerprints: [String: String] = [:]
        for book in books where fingerprints[book.title] == nil { fingerprints[book.title] = book.fingerprint }
        seed(journal, fingerprints: fingerprints)
    }

    /// The same, for books known by title → fingerprint; unit tests pass made-up fingerprints.
    @MainActor
    static func seed(_ journal: ReadingPlaceJournal, fingerprints: [String: String]) {
        guard journal.contents.visits.isEmpty else { return }
        let japan = { (city: String, country: String) in AreaLabel(city: city, region: city == "京都" ? "Kyoto" : city, country: country, countryCode: "JP") }
        journal.save(ReadingArea(id: tokyo, latitude: 35.681, longitude: 139.767, radius: 1000, precision: .neighbourhood, label: japan("Tokyo", "Japan")))
        journal.save(ReadingArea(id: kyotoCafe, latitude: 35.0052, longitude: 135.7716, radius: 150, precision: .spot, label: japan("Kyoto", "Japan"),
                                 personalName: "Café by the river"))
        journal.save(ReadingArea(id: kyotoHotel, latitude: 34.987, longitude: 135.759, radius: 1000, precision: .neighbourhood, label: japan("Kyoto", "Japan"),
                                 personalName: "Hotel"))
        journal.save(ReadingArea(id: home, latitude: 47.7623, longitude: -122.2054, radius: 1000, precision: .neighbourhood,
                                 label: AreaLabel(city: "博塞尔", region: "Washington", country: "美国", countryCode: "US"), personalName: "家"))
        journal.save(ReadingArea(id: riverKyoto, latitude: 35.0116, longitude: 135.7681, radius: 1000, precision: .neighbourhood,
                                 label: japan("京都", "日本")))

        if let ferry = fingerprints[nightFerry] {
            journal.save(PlaceEdition(fingerprint: ferry, title: nightFerry, author: "Aiko Maren", format: .epub, chapters: UITestPlacesFixture.outline))
            func visit(_ day: Int, _ from: Double, _ to: Double, _ mode: PlaceVisit.Mode, _ area: String?) {
                journal.record(PlaceVisit(edition: ferry, day: LocalDay(year: 2026, month: 11, day: day), mode: mode,
                                          range: UITestPlacesFixture.range(from, to), areaID: area))
            }
            visit(10, 0.10, 0.24, .read, tokyo)
            visit(12, 0.31, 0.35, .read, kyotoCafe)
            visit(15, 0.36, 0.44, .listened, nil)
            visit(20, 0.45, 0.52, .read, kyotoHotel)
            visit(28, 0.60, 0.64, .read, tokyo)
        }
        for book in others {
            guard let fingerprint = fingerprints[book.title] else { continue }
            journal.save(PlaceEdition(fingerprint: fingerprint, title: book.title, author: book.author, format: .epub, chapters: outline(book)))
            func visit(_ day: LocalDay, _ from: Double, _ to: Double, _ mode: PlaceVisit.Mode, _ area: String?, finished: Bool = false) {
                journal.record(PlaceVisit(edition: fingerprint, day: day, mode: mode, range: range(book, from, to), areaID: area, finishedHere: finished))
            }
            func december(_ day: Int) -> LocalDay { LocalDay(year: 2026, month: 12, day: day) }
            switch book.title {
            case window:
                visit(december(3), 0.02, 0.30, .read, home)
                visit(december(6), 0.38, 0.49, .read, home)
                visit(december(8), 0.52, 0.62, .listened, home)
            case lantern:
                visit(december(1), 0.0, 0.12, .read, nil)
                visit(december(2), 0.12, 0.26, .listened, nil)
                visit(december(4), 0.30, 0.40, .read, nil)
            case hundred:
                // Two visits a day every third visit, one read and one listened, so opening the
                // journal never joins them; every fourth has no place.
                let start = LocalDay(year: 2026, month: 1, day: 1).date() ?? Date()
                for index in 0..<100 {
                    let offset = (index / 3) * 2 + (index % 3 == 2 ? 1 : 0)
                    let day = LocalDay(Calendar.current.date(byAdding: .day, value: offset, to: start) ?? start)
                    let area = index % 4 == 3 ? nil : index % 2 == 0 ? tokyo : kyotoCafe
                    visit(day, Double(index) / 100, (Double(index) + 0.8) / 100, index % 3 == 1 ? .listened : .read, area, finished: index == 99)
                }
            case river:
                visit(december(10), 0.05, 0.18, .read, riverKyoto)
                visit(december(11), 0.62, 0.71, .listened, nil)
            default: break
            }
        }
    }

    // MARK: Books

    /// The outline as the reader reports it: entries numbered from 0, chapters of equal length.
    static func outline(_ book: Fixture) -> [PlaceChapter] {
        book.chapters.enumerated().map { PlaceChapter(id: String($0), label: $1, start: Double($0) / Double(book.chapters.count)) }
    }
    private static let paragraphsPerChapter = 12
    private static func chapter(at fraction: Double, in book: Fixture) -> (chapter: Int, paragraph: Int) {
        let count = Double(book.chapters.count)
        let chapter = min(book.chapters.count - 1, max(0, Int(fraction * count)))
        let within = fraction * count - Double(chapter)
        return (chapter, min(paragraphsPerChapter - 1, max(0, Int(within * Double(paragraphsPerChapter)))))
    }
    static func locator(_ book: Fixture, at fraction: Double) -> String {
        let place = chapter(at: fraction, in: book)
        return "epubcfi(/6/\((place.chapter + 1) * 2)!/4/\((place.paragraph + 2) * 2)/1:0)"
    }
    static func range(_ book: Fixture, _ from: Double, _ to: Double) -> VisitRange {
        let chapters = outline(book)
        let first = chapter(at: from, in: book).chapter, last = chapter(at: max(from, to - 0.000_01), in: book).chapter
        return VisitRange(start: locator(book, at: from), end: locator(book, at: to), startFraction: from, endFraction: to,
                          chapterID: chapters[first].id, endChapterID: chapters[last].id, chapter: chapters[first].label)
    }

    private static let english = [
        "The lamp on the landing was lit every evening at six, whatever the season.",
        "Someone had left a list of errands on the table, half of them crossed out.",
        "By noon the street was quiet again and the bakery had sold its last loaf.",
        "The radio talked about weather in towns nobody in the house had visited.",
        "A bicycle leaned against the fence with a basket full of library books."
    ]
    private static let chinese = [
        "傍晚的风从窗缝里吹进来，桌上的纸轻轻翻了一页。",
        "楼下有人在练琴，同一段曲子弹了一遍又一遍。",
        "雨停以后，巷口的积水里映着一小块蓝天。",
        "她把买来的橘子摆在窗台上，一个挨着一个。",
        "夜里的渡船亮着一盏灯，慢慢靠向对岸。"
    ]
    /// Equal chapters, so a chapter starts where the outline says: the reader measures progress
    /// through a book by the size of its files.
    static func epub(_ book: Fixture) -> Data {
        let sentences = book.chinese ? chinese : english
        let bodies = book.chapters.enumerated().map { index, name in
            let body = (0..<paragraphsPerChapter).map { paragraph in
                "<p>" + (0..<3).map { sentences[(index + paragraph + $0 * 2) % sentences.count] }.joined(separator: book.chinese ? "" : " ") + "</p>"
            }.joined()
            return "<html xmlns=\"http://www.w3.org/1999/xhtml\" lang=\"\(book.chinese ? "zh" : "en")\"><head><title>\(name)</title></head><body><h1>\(name)</h1>\(body)"
        }
        let size = (bodies.map(\.utf8.count).max() ?? 0) + 64
        let files = bodies.map { head in Data((head + String(repeating: " ", count: size - head.utf8.count) + "</body></html>").utf8) }
        let items = files.indices.map { "<item id=\"c\($0 + 1)\" href=\"chapter\($0 + 1).xhtml\" media-type=\"application/xhtml+xml\"/>" }.joined()
        let spine = files.indices.map { "<itemref idref=\"c\($0 + 1)\"/>" }.joined()
        let contents = book.chapters.enumerated().map { "<li><a href=\"chapter\($0 + 1).xhtml\">\($1)</a></li>" }.joined()
        let id = "urn:leaf:journey-\(book.title.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) % 1_000_003 })"
        var entries: [(name: String, data: Data)] = [
            ("mimetype", Data("application/epub+zip".utf8)),
            ("META-INF/container.xml", Data("<?xml version=\"1.0\"?><container version=\"1.0\" xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\"><rootfiles><rootfile full-path=\"OEBPS/content.opf\" media-type=\"application/oebps-package+xml\"/></rootfiles></container>".utf8)),
            ("OEBPS/content.opf", Data("<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\" unique-identifier=\"uid\"><metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\"><dc:identifier id=\"uid\">\(id)</dc:identifier><dc:title>\(book.title)</dc:title><dc:creator>\(book.author)</dc:creator><dc:language>\(book.chinese ? "zh" : "en")</dc:language><meta property=\"dcterms:modified\">2026-12-01T00:00:00Z</meta></metadata><manifest><item id=\"nav\" href=\"nav.xhtml\" media-type=\"application/xhtml+xml\" properties=\"nav\"/>\(items)</manifest><spine>\(spine)</spine></package>".utf8)),
            ("OEBPS/nav.xhtml", Data("<html xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:epub=\"http://www.idpf.org/2007/ops\"><head><title>Contents</title></head><body><nav epub:type=\"toc\"><ol>\(contents)</ol></nav></body></html>".utf8))
        ]
        entries += files.enumerated().map { ("OEBPS/chapter\($0 + 1).xhtml", $1) }
        return UITestPlacesFixture.zip(entries)
    }
}
#endif
