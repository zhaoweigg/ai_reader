#if DEBUG
import PDFKit
import UIKit

/// Where I read, with a history already in it (`LEAF_UI_PLACES_FIXTURE`).
///
/// Two more books in the library, made here so both open like any other book:
///
/// - *Night Ferry*, an EPUB in twelve chapters, read to 64 %, in chapter 9. Seven visits:
///   Home (chapters 1–2, 5 and 9, read), Tokyo (chapter 3, listened), Kyoto twice in
///   chapter 4 (the café, read, with two highlights; a return visit at the hotel,
///   listened), and a listened stretch of chapter 4 with no place, named "Train to
///   Osaka". Part of chapter 3, chapters 6–8 and 10–12 have no record.
/// - *Garden Notes*, an 80-page PDF: two Kyoto visits, pages 48–51 at the café with one
///   highlight and pages 60–72 at the hotel's area, that visit named "Train".
///
/// So there are three places (Home, Tokyo, Kyoto) in four areas, and Kyoto has two
/// books and four visits. Every day is in November 2026. No area is hidden.
enum UITestPlacesFixture {
    static let nightFerry = "Night Ferry"
    static let gardenNotes = "Garden Notes"
    static let home = "fixture-home", tokyo = "fixture-tokyo", kyotoCafe = "fixture-kyoto-cafe", kyotoHotel = "fixture-kyoto-hotel"
    static let gardenPages = 80

    private static var ferryTitle: String {
        UITesting.flag(.placesMenuFixture) && UITesting.value(.placesLanguage) == "zh" ? "夜渡" : nightFerry
    }

    // MARK: Library

    /// The library's books with the two fixture books added, already read as described.
    static func books(_ books: [Book], disk: LibraryDisk) throws -> [Book] {
        var books = books
        let now = Date()
        func add(_ name: String, _ data: Data, title: String, author: String, _ prepare: (inout Book) -> Void) throws {
            let url = disk.root.appendingPathComponent(name)
            try data.write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            var book = try disk.prepareImport(url, existing: Set(books.map(\.fingerprint)))
            book.title = title; book.author = author
            prepare(&book)
            books.append(book)
        }
        try add("Night Ferry.epub", nightFerryEPUB(title: ferryTitle), title: ferryTitle, author: "Aiko Maren") { book in
            // With the front-matter journal, barely started: 5.8 % in, which the reader calls 5 %.
            let progress = UITesting.flag(.placesFrontMatter) ? frontMatterProgress : 0.64
            book.progress = progress
            book.locator = locator(at: progress)
            book.lastOpenedAt = now.addingTimeInterval(-900); book.lastReadAt = now.addingTimeInterval(-900); book.positionUpdatedAt = book.lastReadAt
            book.annotations = [highlight(at: 0.32, length: 62, color: .yellow), highlight(at: 0.34, length: 48, color: .green)]
            if UITesting.flag(.placesRemovedHighlight) { book.annotations.removeLast() }
            if UITesting.flag(.placesMenuFixture) {
                book.series = BookSeries(id: book.id, name: "Ferry Tales", position: 1)
            }
        }
        let password = UITesting.flag(.placesLockedPDF) ? "garden-fixture" : nil
        try add("Garden Notes.pdf", gardenNotesPDF(password: password), title: gardenNotes, author: "Tomas Reed") { book in
            book.progress = Double(71) / Double(gardenPages - 1)
            book.locator = PDFLocator.page(71)
            book.lastOpenedAt = now.addingTimeInterval(-7200); book.lastReadAt = now.addingTimeInterval(-7200); book.positionUpdatedAt = book.lastReadAt
            let first = gardenLines(page: 49)[0]
            book.annotations = [BookAnnotation(text: first, locator: PDFLocator.page(48), chapter: "Page 49", fraction: Double(48) / Double(gardenPages - 1),
                                               pdfRanges: [PDFAnnotationRange(page: 48, location: 0, length: (first as NSString).length)])]
        }
        return books
    }

    // MARK: Journal

    /// Fills an empty journal with the visits described above, for the fixture books among `books`.
    @MainActor
    static func seed(_ journal: ReadingPlaceJournal, books: [Book]) {
        guard journal.contents.visits.isEmpty,
              let ferry = books.first(where: { $0.title == ferryTitle }), let garden = books.first(where: { $0.title == gardenNotes }) else { return }
        // `LEAF_UI_PLACES_LANGUAGE=zh`: the same places with Chinese names.
        let zh = UITesting.value(.placesLanguage) == "zh"
        func name(_ en: String, _ chinese: String) -> String { zh ? chinese : en }
        // As the bundled data names them: the region in English, the country by its code too.
        let japan = AreaLabel(city: name("Kyoto", "京都"), region: "Kyoto", country: name("Japan", "日本"), countryCode: "JP")
        journal.save(ReadingArea(id: home, latitude: 45.523, longitude: -122.681, radius: 1000, precision: .neighbourhood,
                                 label: AreaLabel(city: name("Portland", "波特兰"), region: "Oregon", country: name("United States", "美国"), countryCode: "US"),
                                 personalName: name("Home", "家")))
        journal.save(ReadingArea(id: tokyo, latitude: 35.681, longitude: 139.767, radius: 1000, precision: .neighbourhood,
                                 label: AreaLabel(city: name("Tokyo", "东京"), region: "Tokyo", country: name("Japan", "日本"), countryCode: "JP")))
        journal.save(ReadingArea(id: kyotoCafe, latitude: 35.0052, longitude: 135.7716, radius: 150, precision: .spot, label: japan,
                                 personalName: name("Café by the river", "鸭川边的咖啡馆")))
        journal.save(ReadingArea(id: kyotoHotel, latitude: 34.987, longitude: 135.759, radius: 1000, precision: .neighbourhood, label: japan,
                                 personalName: name("Hotel", "酒店")))
        journal.save(PlaceEdition(fingerprint: ferry.fingerprint, title: ferry.title, author: ferry.author, format: .epub, chapters: outline))
        journal.save(PlaceEdition(fingerprint: garden.fingerprint, title: garden.title, author: garden.author, format: .pdf, pageCount: gardenPages))

        func day(_ day: Int) -> LocalDay { LocalDay(year: 2026, month: 11, day: day) }
        func read(_ day: LocalDay, _ from: Double, _ to: Double, _ mode: PlaceVisit.Mode, area: String?, label: String? = nil, highlights: [UUID] = []) {
            journal.record(PlaceVisit(edition: ferry.fingerprint, day: day, mode: mode, range: range(from, to), areaID: area, label: label, highlightIDs: highlights))
        }
        func pages(_ day: LocalDay, _ pages: ClosedRange<Int>, area: String, label: String? = nil, highlights: [UUID] = []) {
            guard !UITesting.flag(.placesMenuFixture) else { return }
            let first = pages.lowerBound - 1, last = pages.upperBound - 1, count = Double(gardenPages - 1)
            let range = VisitRange(start: PDFLocator.page(first), end: PDFLocator.page(last), startFraction: Double(first) / count, endFraction: Double(last) / count,
                                   chapterID: PDFLocator.page(first), endChapterID: PDFLocator.page(last), chapter: "Page \(pages.lowerBound)", pages: pages)
            journal.record(PlaceVisit(edition: garden.fingerprint, day: day, mode: .read, range: range, areaID: area, label: label, highlightIDs: highlights))
        }
        // In the order they happened.
        read(day(8), 0, 0.17, .read, area: home)
        read(day(10), 0.17, 0.24, .listened, area: tokyo)
        read(day(12), 0.31, 0.35, .read, area: kyotoCafe,
             highlights: ferry.annotations.map(\.id) + (UITesting.flag(.placesRemovedHighlight) ? [UUID()] : []))
        pages(day(13), 48...51, area: kyotoCafe, highlights: garden.annotations.map(\.id))
        read(day(14), 0.35, 0.41, .listened, area: kyotoHotel)
        read(day(15), 0.41, 0.44, .listened, area: nil, label: name("Train to Osaka", "去大阪的火车"))
        pages(day(15), 60...72, area: kyotoHotel, label: name("Train", "火车"))
        read(day(20), 0.45, 0.52, .read, area: home)
        read(day(28), 0.60, 0.64, .read, area: home)
        if UITesting.flag(.placesLibraryFixture) {
            journal.setPersonalName("河畔咖啡馆", area: kyotoCafe)
            let edition = PlaceEdition(fingerprint: "fixture-missing-ferry", title: "渡河笔记", author: "林舟", format: .epub)
            journal.save(edition)
            var remembered = range(0.31, 0.34)
            remembered.chapter = "第四章"
            journal.record(PlaceVisit(edition: edition.fingerprint, day: LocalDay(year: 2025, month: 11, day: 12),
                                      mode: .read, range: remembered, areaID: kyotoCafe, highlightIDs: [UUID(), UUID()]))
        }
    }

    // MARK: Seattle, as 1.61 named it

    /// Writes a journal file as Leaf 1.61 left it: areas around Seattle named "United States
    /// of America" and no place-name revision, so opening it renames them. Only when there
    /// is no journal yet.
    static func writeSeattle161(to directory: URL) {
        let file = directory.appendingPathComponent("journal.json")
        guard !FileManager.default.fileExists(atPath: file.path) else { return }
        var contents = ReadingPlaceJournal.Contents()
        contents.placeNames = nil
        let edition = PlaceEdition(fingerprint: "fixture-harbour-lights", title: "Harbour Lights", author: "Mara Quill", format: .epub)
        contents.editions[edition.fingerprint] = edition
        let areas: [(String, Double, Double, ReadingArea.Precision)] = [
            ("seattle-capitol-hill", 47.623, -122.319, .neighbourhood), ("seattle-greenwood", 47.690, -122.355, .neighbourhood),
            ("seattle-redmond", 47.674, -122.121, .neighbourhood), ("seattle-redmond-spot", 47.668, -122.110, .spot),
            ("seattle-bothell", 47.760, -122.205, .neighbourhood)]
        for (index, (id, latitude, longitude, precision)) in areas.enumerated() {
            contents.areas[id] = ReadingArea(id: id, latitude: latitude, longitude: longitude, radius: PlaceAreaGrid.radius(precision),
                                             precision: precision, label: AreaLabel(country: "United States of America"))
            let range = VisitRange(start: "epubcfi(/6/\(2 * index + 2))", end: "epubcfi(/6/\(2 * index + 4))",
                                   startFraction: Double(index) / 10, endFraction: Double(index + 1) / 10,
                                   chapterID: "c\(index)", endChapterID: "c\(index)", chapter: "Chapter \(index + 1)")
            contents.visits.append(PlaceVisit(edition: edition.fingerprint, day: LocalDay(year: 2026, month: 12, day: index + 1),
                                              order: index + 1, mode: .read, range: range, areaID: id))
        }
        contents.nextOrder = areas.count + 1
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(contents).write(to: file)
    }

    // MARK: Bothell, as the owner's book had it

    /// Writes Night Ferry's journal as the owner's book had it on 1.64.0 (2026-12-11): one
    /// chapter in its outline, opened again and again near its start in Bothell the same day.
    /// Each opening's one fix placed its first page and the page after had no place; GPS drift
    /// put one fix two kilometres north, in an area that touches none of the others but is still
    /// Bothell (as on 1.64.1), and another in a coarser area. The first two openings were
    /// written by 1.63 (place names revision 1). Opening it merges them, and the last page read,
    /// into one Bothell visit. Only when there is no journal yet.
    static func writeBothell(to directory: URL, books: [Book]) {
        let file = directory.appendingPathComponent("journal.json")
        guard !FileManager.default.fileExists(atPath: file.path), let ferry = books.first(where: { $0.title == nightFerry }) else { return }
        var contents = ReadingPlaceJournal.Contents()
        contents.placeNames = 1
        contents.editions[ferry.fingerprint] = PlaceEdition(fingerprint: ferry.fingerprint, title: ferry.title, author: ferry.author, format: .epub,
                                                            chapters: [PlaceChapter(id: "0", label: "Chapter 1", start: 0)])
        let label = AreaLabel(city: "Bothell", region: "Washington", country: "United States", countryCode: "US")
        for (id, latitude, longitude, precision) in [("n-home", 47.7623, -122.2054, ReadingArea.Precision.neighbourhood),
                                                     ("n-north", 47.7823, -122.2054, .neighbourhood), ("c-bothell", 47.75, -122.21, .city)] {
            contents.areas[id] = ReadingArea(id: id, latitude: latitude, longitude: longitude, radius: PlaceAreaGrid.radius(precision),
                                             precision: precision, label: label)
        }
        let stretches: [(Double, Double, String?)] = [(0.001, 0.001, "n-home"), (0.001, 0.002, nil), (0.003, 0.003, "n-north"), (0.003, 0.004, nil),
                                                      (0.005, 0.005, "c-bothell"), (0.005, 0.006, nil), (0.007, 0.007, "n-home"), (0.007, 0.008, nil)]
        for (index, (from, to, area)) in stretches.enumerated() {
            let range = VisitRange(start: locator(at: from), end: locator(at: to), startFraction: from, endFraction: to,
                                   chapterID: "0", endChapterID: "0", chapter: "Chapter 1")
            contents.visits.append(PlaceVisit(edition: ferry.fingerprint, day: LocalDay(year: 2026, month: 12, day: 11), order: index + 1,
                                              mode: .read, range: range, areaID: area))
        }
        contents.nextOrder = stretches.count + 1
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(contents).write(to: file)
    }

    // MARK: Remote places, as 1.85 left them

    /// Writes Night Ferry's journal as Leaf 1.85 left it (place names revision 2) after reading in
    /// well-known remote spots (the outback east of Alice Springs, Furnace Creek in Death Valley,
    /// Birdsville, the Tanami Desert), unnamed. Opening it names them. One the reader named keeps that name; the open ocean stays unnamed; Kyoto is a
    /// town and does not change. Only when there is no journal yet.
    static func writeRemote(to directory: URL, books: [Book]) {
        let file = directory.appendingPathComponent("journal.json")
        guard !FileManager.default.fileExists(atPath: file.path), let ferry = books.first(where: { $0.title == nightFerry }) else { return }
        var contents = ReadingPlaceJournal.Contents()
        contents.placeNames = 2
        contents.editions[ferry.fingerprint] = PlaceEdition(fingerprint: ferry.fingerprint, title: ferry.title, author: ferry.author, format: .epub, chapters: outline)
        let kyoto = AreaLabel(city: "Kyoto", region: "Kyoto", country: "Japan", countryCode: "JP")
        let areas: [(id: String, latitude: Double, longitude: Double, label: AreaLabel?, name: String?)] = [
            ("remote-kyoto", 35.0052, 135.7716, kyoto, nil),
            ("remote-outback", -23.55, 134.6, nil, nil),
            ("remote-death-valley", 36.4572, -116.8656, nil, nil),
            ("remote-birdsville", -25.8989, 139.352, nil, nil),
            ("remote-tanami", -20.5, 130.5, nil, "Desert camp"),
            ("remote-pacific", 10, -135, nil, nil)]
        for (index, area) in areas.enumerated() {
            contents.areas[area.id] = ReadingArea(id: area.id, latitude: area.latitude, longitude: area.longitude, radius: PlaceAreaGrid.radius(.neighbourhood),
                                                  precision: .neighbourhood, label: area.label, personalName: area.name)
            contents.visits.append(PlaceVisit(edition: ferry.fingerprint, day: LocalDay(year: 2026, month: 11, day: index + 3), order: index + 1,
                                              mode: .read, range: range(Double(index) / 10, Double(index) / 10 + 0.08), areaID: area.id))
        }
        contents.nextOrder = areas.count + 1
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(contents).write(to: file)
    }

    // MARK: Front matter, as the owner's memoir had it

    /// Where the front-matter book's saved place is: just into Chapter 1.
    static let frontMatterProgress = 0.058
    /// A memoir's contents as the reader reports them: six entries of front matter, then the
    /// chapters. Chapter 1 is the seventh entry, which 1.65 numbered "Ch. 7".
    static func frontMatterOutline(chinese: Bool) -> [PlaceChapter] {
        let front = chinese ? ["封面", "书名页", "版权页", "献词", "题记", "目录"] : ["Cover", "Title Page", "Copyright", "Dedication", "Epigraph", "Contents"]
        let chapters = chinese ? ["第一章", "第二章", "第三章", "第四章", "第五章", "第六章"] : (1...6).map { "Chapter \($0)" }
        let starts = [0, 0.004, 0.008, 0.012, 0.016, 0.02, 0.05, 0.2, 0.35, 0.5, 0.65, 0.8]
        return (front + chapters).enumerated().map { index, label in
            PlaceChapter(id: index < front.count ? "front\(index)" : "chapter\(index - front.count + 1)", label: label, start: starts[index])
        }
    }

    /// Writes Night Ferry's journal as the owner's memoir had it on 1.65.2 (2026-12-13): opened
    /// at its text start and read for a page or two at the start of Chapter 1 in Bothell. Only
    /// when there is no journal yet.
    static func writeFrontMatter(to directory: URL, books: [Book]) {
        let file = directory.appendingPathComponent("journal.json")
        let chinese = UITesting.value(.placesLanguage) == "zh"
        guard !FileManager.default.fileExists(atPath: file.path), let ferry = books.first(where: { $0.title == ferryTitle }) else { return }
        var contents = ReadingPlaceJournal.Contents()
        let outline = frontMatterOutline(chinese: chinese)
        contents.editions[ferry.fingerprint] = PlaceEdition(fingerprint: ferry.fingerprint, title: ferry.title, author: ferry.author, format: .epub,
                                                            chapters: outline)
        let label = AreaLabel(city: chinese ? "博塞尔" : "Bothell", region: "Washington", country: chinese ? "美国" : "United States", countryCode: "US")
        contents.areas["n-bothell"] = ReadingArea(id: "n-bothell", latitude: 47.7623, longitude: -122.2054, radius: PlaceAreaGrid.radius(.neighbourhood),
                                                  precision: .neighbourhood, label: label)
        let chapter = outline[6]
        let range = VisitRange(start: locator(at: 0.0565), end: locator(at: frontMatterProgress), startFraction: 0.0565, endFraction: frontMatterProgress,
                               chapterID: chapter.id, endChapterID: chapter.id, chapter: chapter.label)
        contents.visits.append(PlaceVisit(edition: ferry.fingerprint, day: LocalDay(year: 2026, month: 12, day: 13), order: 1,
                                          mode: .read, range: range, areaID: "n-bothell"))
        contents.nextOrder = 2
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(contents).write(to: file)
    }

    // MARK: Night Ferry

    /// How long each of the twelve chapters is, in hundredths of the book: chapter 4 runs
    /// from 30 % to 45 % and chapter 9 from 60 % to 70 %. Two paragraphs to a hundredth.
    private static let lengths = [9, 8, 13, 15, 8, 3, 2, 2, 10, 10, 10, 10]
    private static let paragraphs = lengths.map { $0 * 2 }
    private static let bytesPerHundredth = 900
    private static let sentences = [
        "The ferry left the quay after dark, and the town slid back until its lamps were one low line on the water.",
        "On the upper deck a woman in a grey coat counted the buoys aloud, as if the crossing were a sum she meant to check.",
        "Below, the engine kept its slow pulse, and the tea in the paper cups shivered in rings.",
        "Nobody on board could say afterwards when the fog had come down, only that the horn began to sound.",
        "The purser carried a ledger from cabin to cabin and wrote each traveller's name in a round, patient hand.",
        "Towards midnight the lights of another boat passed close by, and for a moment both crews stood at the rails without speaking.",
        "A boy asleep against the luggage woke, asked whether they had arrived, and was told to go back to sleep.",
        "The far shore, when it came, was a smell of pine smoke before it was anything that could be seen."
    ]
    private static func paragraph(chapter: Int, index: Int) -> String {
        (0..<3).map { sentences[(chapter * 3 + index * 2 + $0 * 3) % sentences.count] }.joined(separator: " ")
    }
    /// Each file is padded to its exact share of the book, because the reader measures
    /// progress through a book by the size of its files.
    private static let chapterFiles: [Data] = paragraphs.enumerated().map { chapter, count in
        let body = (0..<count).map { "<p>\(paragraph(chapter: chapter, index: $0))</p>" }.joined()
        let head = "<html xmlns=\"http://www.w3.org/1999/xhtml\" lang=\"en\"><head><title>Chapter \(chapter + 1)</title></head><body><h1>Chapter \(chapter + 1)</h1>\(body)"
        let tail = "</body></html>"
        let padding = lengths[chapter] * bytesPerHundredth - head.utf8.count - tail.utf8.count
        return Data((head + String(repeating: " ", count: max(0, padding)) + tail).utf8)
    }
    /// The outline as the reader reports it: contents entries are numbered from 0, and a
    /// chapter starts at the share of the book's bytes before it.
    static let outline: [PlaceChapter] = {
        let total = Double(chapterFiles.reduce(0) { $0 + $1.count })
        var before = 0
        return chapterFiles.enumerated().map { index, file in
            defer { before += file.count }
            return PlaceChapter(id: String(index), label: "Chapter \(index + 1)", start: Double(before) / total)
        }
    }()
    /// The chapter (from 0) and the paragraph in it at a fraction of the book.
    private static func place(at fraction: Double) -> (chapter: Int, paragraph: Int) {
        let chapter = outline.lastIndex { $0.start <= fraction + 0.000_001 } ?? 0
        let end = chapter + 1 < outline.count ? outline[chapter + 1].start : 1
        let within = (fraction - outline[chapter].start) / max(0.000_001, end - outline[chapter].start)
        return (chapter, min(paragraphs[chapter] - 1, max(0, Int(within * Double(paragraphs[chapter])))))
    }
    /// A paragraph is the body's child after the heading, and holds one text node.
    private static func path(_ place: (chapter: Int, paragraph: Int)) -> String { "/6/\((place.chapter + 1) * 2)!/4/\((place.paragraph + 2) * 2)" }
    static func locator(at fraction: Double) -> String { "epubcfi(\(path(place(at: fraction)))/1:0)" }
    static func range(_ from: Double, _ to: Double) -> VisitRange {
        // A stretch that stops where the next chapter starts ends in the chapter before.
        let first = place(at: from).chapter, last = place(at: max(from, to - 0.000_01)).chapter
        return VisitRange(start: locator(at: from), end: locator(at: to), startFraction: from, endFraction: to,
                          chapterID: outline[first].id, endChapterID: outline[last].id, chapter: outline[first].label)
    }
    private static func highlight(at fraction: Double, length: Int, color: BookAnnotationColor) -> BookAnnotation {
        let spot = place(at: fraction)
        let text = String(paragraph(chapter: spot.chapter, index: spot.paragraph).prefix(length))
        return BookAnnotation(text: text, locator: "epubcfi(\(path(spot)),/1:0,/1:\((text as NSString).length))",
                              chapter: outline[spot.chapter].label, fraction: fraction, color: color)
    }
    static func nightFerryEPUB(title: String) -> Data {
        let items = chapterFiles.indices.map { "<item id=\"c\($0 + 1)\" href=\"chapter\($0 + 1).xhtml\" media-type=\"application/xhtml+xml\"/>" }.joined()
        let spine = chapterFiles.indices.map { "<itemref idref=\"c\($0 + 1)\"/>" }.joined()
        let contents = chapterFiles.indices.map { "<li><a href=\"chapter\($0 + 1).xhtml\">Chapter \($0 + 1)</a></li>" }.joined()
        var files: [(String, Data)] = [
            ("mimetype", Data("application/epub+zip".utf8)),
            ("META-INF/container.xml", Data("<?xml version=\"1.0\"?><container version=\"1.0\" xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\"><rootfiles><rootfile full-path=\"OEBPS/content.opf\" media-type=\"application/oebps-package+xml\"/></rootfiles></container>".utf8)),
            ("OEBPS/content.opf", Data("<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\" unique-identifier=\"uid\"><metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\"><dc:identifier id=\"uid\">urn:leaf:night-ferry</dc:identifier><dc:title>\(title)</dc:title><dc:creator>Aiko Maren</dc:creator><dc:language>en</dc:language><meta property=\"dcterms:modified\">2026-11-01T00:00:00Z</meta></metadata><manifest><item id=\"nav\" href=\"nav.xhtml\" media-type=\"application/xhtml+xml\" properties=\"nav\"/>\(items)</manifest><spine>\(spine)</spine></package>".utf8)),
            ("OEBPS/nav.xhtml", Data("<html xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:epub=\"http://www.idpf.org/2007/ops\"><head><title>Contents</title></head><body><nav epub:type=\"toc\"><ol>\(contents)</ol></nav></body></html>".utf8))
        ]
        files += chapterFiles.enumerated().map { ("OEBPS/chapter\($0 + 1).xhtml", $1) }
        return zip(files)
    }

    // MARK: Garden Notes

    /// A page is four notes, one to a line, so a line's place in the page's text is known.
    private static func gardenLines(page: Int) -> [String] {
        let notes = [
            "The beans came up overnight and leaned towards the wall.",
            "Rain before seven, then a clear cold light on the moss.",
            "Moved the two ferns into the shade of the plum tree.",
            "The gardener says the frost is done for the year.",
            "Counted eleven sparrows in the hedge and one wren."
        ]
        return (0..<4).map { notes[(page + $0 * 2) % notes.count] }
    }
    static func gardenNotesPDF(password: String? = nil) -> Data {
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [kCGPDFContextTitle as String: gardenNotes, kCGPDFContextAuthor as String: "Tomas Reed"]
        if let password {
            format.documentInfo[kCGPDFContextOwnerPassword as String] = "garden-owner-fixture"
            format.documentInfo[kCGPDFContextUserPassword as String] = password
        }
        let page = CGRect(x: 0, y: 0, width: 420, height: 595)
        return UIGraphicsPDFRenderer(bounds: page, format: format).pdfData { context in
            let body: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 13), .foregroundColor: UIColor.black]
            let footer: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 11), .foregroundColor: UIColor.darkGray]
            for number in 1...gardenPages {
                context.beginPage()
                for (index, line) in gardenLines(page: number).enumerated() {
                    (line as NSString).draw(at: CGPoint(x: 36, y: 64 + CGFloat(index) * 26), withAttributes: body)
                }
                ("Garden Notes · \(number)" as NSString).draw(at: CGPoint(x: 36, y: page.height - 44), withAttributes: footer)
            }
        }
    }

    // MARK: A stored (uncompressed) ZIP, which is all an EPUB needs

    static func zip(_ files: [(name: String, data: Data)]) -> Data {
        var archive = Data(), directory = Data()
        func append(_ value: UInt32, bytes: Int, to data: inout Data) {
            for shift in 0..<bytes { data.append(UInt8(truncatingIfNeeded: value >> (8 * UInt32(shift)))) }
        }
        for file in files {
            let name = Data(file.name.utf8), offset = UInt32(archive.count), size = UInt32(file.data.count), sum = crc32(file.data)
            // Version 2.0, no flags, stored, no time or date; then the checksum, both sizes and the name.
            func fields(_ data: inout Data) {
                for (value, bytes) in [(20, 2), (0, 2), (0, 2), (0, 2), (0x21, 2), (sum, 4), (size, 4), (size, 4), (UInt32(name.count), 2), (0, 2)] as [(UInt32, Int)] {
                    append(value, bytes: bytes, to: &data)
                }
            }
            append(0x0403_4b50, bytes: 4, to: &archive)
            fields(&archive)
            archive.append(name); archive.append(file.data)
            append(0x0201_4b50, bytes: 4, to: &directory)
            append(20, bytes: 2, to: &directory)
            fields(&directory)
            // No comment, disk 0, no attributes; then where the file starts.
            for (value, bytes) in [(0, 2), (0, 2), (0, 2), (0, 4), (offset, 4)] as [(UInt32, Int)] { append(value, bytes: bytes, to: &directory) }
            directory.append(name)
        }
        let start = UInt32(archive.count), count = UInt32(files.count)
        archive.append(directory)
        for (value, bytes) in [(0x0605_4b50, 4), (0, 2), (0, 2), (count, 2), (count, 2), (UInt32(directory.count), 4), (start, 4), (0, 2)] as [(UInt32, Int)] {
            append(value, bytes: bytes, to: &archive)
        }
        return archive
    }
    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ (0xEDB8_8320 & (0 &- (crc & 1))) }
        }
        return ~crc
    }
}
#endif
