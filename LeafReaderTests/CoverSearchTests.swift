import XCTest
@testable import LeafReader

/// Answers each site from a script, counting what each was sent.
private actor ScriptedCovers: CoverSearching {
    var answers: [CoverLookup: Result<[CoverCandidate], CoverSearchError>]
    var images: [URL: Data]
    private(set) var asked: [(CoverLookup, CoverQuery)] = []
    init(_ answers: [CoverLookup: Result<[CoverCandidate], CoverSearchError>], images: [URL: Data]) { self.answers = answers; self.images = images }
    func candidates(_ lookup: CoverLookup, query: CoverQuery) async throws -> [CoverCandidate] {
        asked.append((lookup, query))
        return try (answers[lookup] ?? .success([])).get()
    }
    func image(_ candidate: CoverCandidate) async throws -> Data {
        guard let data = images[candidate.imageURL] else { throw CoverSearchError.unavailable }
        return data
    }
    func answer(_ lookup: CoverLookup, _ result: Result<[CoverCandidate], CoverSearchError>) { answers[lookup] = result }
}

@MainActor
final class CoverSearchTests: XCTestCase {
    private func fixture(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle(for: type(of: self)).url(forResource: name, withExtension: nil, subdirectory: "Fixtures/CoverSearch"))
        return try Data(contentsOf: url)
    }
    private func image(width: Int, height: Int) -> Data {
        UITestCoverSearchClient.draw(label: "\(width)", size: CGSize(width: width, height: height), hue: CGFloat(width % 360) / 360)
    }
    private func candidate(_ site: CoverSite, _ title: String, _ author: String, _ name: String, verified: Bool = false) -> CoverCandidate {
        CoverCandidate(site: site, title: title, author: author, year: "2020", imageURL: URL(string: "https://img.example/\(name).jpg")!, verifiedISBN: verified)
    }

    // MARK: Parsers, against answers saved from each site

    func testDoubanISBNPageGivesItsLargeCoverAndVerifiesTheEdition() throws {
        let data = try fixture("douban-subject-9787020090006.html")
        let address = URL(string: "https://book.douban.com/subject/11524204/")!
        let book = try XCTUnwrap(DoubanCovers.subject(data, address: address, isbn: "9787020090006"))
        XCTAssertEqual(book.title, "围城")
        XCTAssertEqual(book.author, "钱锺书")
        XCTAssertEqual(book.year, "1991")
        XCTAssertEqual(book.imageURL.absoluteString, "https://img3.doubanio.com/view/subject/l/public/s11276847.jpg")
        XCTAssertEqual(book.pageURL?.absoluteString, "https://book.douban.com/subject/11524204/")
        XCTAssertTrue(book.verifiedISBN)
        // A page that is another ISBN's edition is not labelled an ISBN match.
        XCTAssertFalse(try XCTUnwrap(DoubanCovers.subject(data, address: address, isbn: "9787020024759")).verifiedISBN)
        XCTAssertNil(try DoubanCovers.subject(data, address: URL(string: "https://sec.douban.com/check")!, isbn: "9787020090006"))
        XCTAssertThrowsError(try DoubanCovers.subject(Data("<html>check</html>".utf8), address: address, isbn: "9787020090006"))
    }

    func testDoubanSuggestionsAreBooksWithTheLargeCover() throws {
        let rows = try DoubanCovers.suggestions(try fixture("douban-suggest-chengnan.json"))
        XCTAssertEqual(rows.count, 4)
        XCTAssertEqual(rows[0].title, "城南旧事")
        XCTAssertEqual(rows[0].author, "林海音")
        XCTAssertEqual(rows[0].year, "2008")
        XCTAssertEqual(rows[0].imageURL.absoluteString, "https://img3.doubanio.com/view/subject/l/public/s3053559.jpg")
        XCTAssertTrue(rows.allSatisfy { $0.site == .douban && $0.imageURL.path.contains("/view/subject/l/") })
        XCTAssertNil(DoubanCovers.largeImage(URL(string: "https://evil.example/view/subject/s/public/s1.jpg")!))
    }

    func testOpenLibraryEditionCoversAreThatEditionsAndSearchFindsWorks() throws {
        let authors = OpenLibraryCovers.authors(try fixture("openlibrary-isbn-search-9780141439518.json"))
        XCTAssertEqual(authors, ["Jane Austen"])
        let edition = try OpenLibraryCovers.edition(try fixture("openlibrary-edition-9780141439518.json"), isbn: "9780141439518",
                                                    authors: authors, address: nil)
        XCTAssertEqual(edition.map(\.imageURL.absoluteString), ["https://covers.openlibrary.org/b/id/12645114-L.jpg",
                                                                 "https://covers.openlibrary.org/b/id/15090646-L.jpg"], "A -1 cover id is skipped")
        XCTAssertTrue(edition.allSatisfy { $0.verifiedISBN && $0.title == "Pride and Prejudice" && $0.author == "Jane Austen" && $0.year == "2003" })
        XCTAssertFalse(try OpenLibraryCovers.edition(try fixture("openlibrary-edition-9780141439518.json"), isbn: "9780306406157",
                                                     authors: authors, address: nil).contains { $0.verifiedISBN })

        let works = try OpenLibraryCovers.search(try fixture("openlibrary-search-pride.json"))
        XCTAssertFalse(works.isEmpty)
        XCTAssertEqual(works[0].title, "Pride and Prejudice")
        XCTAssertEqual(works[0].year, "1813")
        XCTAssertEqual(works[0].pageURL?.absoluteString, "https://openlibrary.org/works/OL66554W")
        XCTAssertTrue(works.allSatisfy { !$0.verifiedISBN && $0.imageURL.host == "covers.openlibrary.org" })
    }

    func testWeReadSearchAsksForTheLargestCoverSize() throws {
        let rows = try WeReadCovers.search(try fixture("weread-search-chengnan.json"))
        XCTAssertGreaterThanOrEqual(rows.count, 6)
        XCTAssertEqual(rows[0].title, "城南旧事（人文社·语文阅读推荐丛书）")
        XCTAssertEqual(rows[0].imageURL.absoluteString, "https://cdn.weread.qq.com/weread/cover/71/YueWen_40401040/t9_YueWen_40401040.jpg")
        XCTAssertTrue(rows.allSatisfy { $0.imageURL.lastPathComponent.hasPrefix("t9_") })
        XCTAssertEqual(rows[0].pageURL?.host, "weread.qq.com")
    }

    // MARK: Matching

    func testMatchingKeepsTheBookAndDropsOtherAuthorsAndVolumes() {
        let chinese = CoverQuery(title: "城南旧事", author: "林海音")
        XCTAssertEqual(CoverMatching.match(candidate(.weread, "城南旧事（人文社·语文阅读推荐丛书）", "林海音", "a"), query: chinese), .titleAndAuthor)
        XCTAssertEqual(CoverMatching.match(candidate(.douban, "城南旧事", "林海音 文", "b"), query: chinese), .titleAndAuthor)
        XCTAssertNil(CoverMatching.match(candidate(.douban, "城南旧事", "张三", "c"), query: chinese), "A conflicting author is dropped")
        XCTAssertNil(CoverMatching.match(candidate(.douban, "城南往事", "林海音", "d"), query: chinese))

        let english = CoverQuery(title: "The Fellowship of the Ring", author: "J. R. R. Tolkien")
        XCTAssertEqual(CoverMatching.match(candidate(.openLibrary, "The Fellowship of the Ring", "Tolkien, J.R.R.", "e"), query: english), .titleAndAuthor)
        XCTAssertNil(CoverMatching.match(candidate(.openLibrary, "The Fellowship of the Ring", "Jane Austen", "f"), query: english))

        let volume = CoverQuery(title: "三体 2", author: "刘慈欣")
        XCTAssertNil(CoverMatching.match(candidate(.douban, "三体 3", "刘慈欣", "g"), query: volume), "Another volume is dropped")
        let book2 = CoverQuery(title: "Dune Book 1", author: "Frank Herbert")
        XCTAssertNil(CoverMatching.match(candidate(.openLibrary, "Dune Book 2", "Frank Herbert", "h"), query: book2))

        // A verified ISBN edition is the book whatever its title says.
        XCTAssertEqual(CoverMatching.match(candidate(.openLibrary, "Something Else", "", "i", verified: true), query: english), .isbn)
    }

    func testUnknownAuthorIsBlankAndTitleAloneIsFlagged() {
        let query = CoverQuery(title: "城南旧事", author: "Unknown author")
        XCTAssertEqual(query.author, "")
        XCTAssertFalse(query.hasAuthor)
        XCTAssertEqual(CoverMatching.match(candidate(.douban, "城南旧事", "张三", "a"), query: query), .titleOnly)
        XCTAssertEqual(CoverMatch.titleOnly.label, "Title only · May be a different book")
        XCTAssertEqual(CoverMatching.match(candidate(.openLibrary, "Persuasion", "", "b"), query: CoverQuery(title: "Persuasion", author: "Jane Austen")), .titleOnly,
                       "A cover with no author of its own is only a title match")
    }

    func testLookupStepsSendOnlyTheListedFields() {
        let english = CoverQuery(title: "Persuasion", author: "Jane Austen", isbns: ["978-0-14-143968-6"])
        XCTAssertEqual(CoverLookup.isbnSteps(english).map(\.site), [.douban, .openLibrary])
        XCTAssertEqual(CoverLookup.isbnSteps(english).map(\.fields), [[.isbn], [.isbn]])
        XCTAssertEqual(CoverLookup.titleSteps(english).map(\.site), [.openLibrary])
        XCTAssertEqual(CoverLookup.titleSteps(english).first?.fields, [.title, .author])

        let chinese = CoverQuery(title: "城南旧事", author: "林海音", isbns: ["9787020024759"])
        XCTAssertEqual(CoverLookup.isbnSteps(chinese).map(\.site), [.douban])
        XCTAssertEqual(CoverLookup.titleSteps(chinese).map(\.site), [.douban, .weread])
        XCTAssertEqual(CoverLookup.titleSteps(chinese).map(\.fields), [[.title], [.title]], "Chinese sites never get the author")

        XCTAssertEqual(CoverDisclosure.rows(query: english), ["Douban and Open Library: the ISBN, 9780141439686",
                                                              "If the ISBN finds no cover, Open Library gets the title and author, “Persuasion” by Jane Austen."])
        XCTAssertEqual(CoverDisclosure.rows(query: CoverQuery(title: "城南旧事", author: "林海音")),
                       ["Douban and WeRead get the title, “城南旧事”; Leaf checks the author itself."])
    }

    // MARK: The finder

    func testFailedLookupsReadApartWhenOneSiteFailsTwice() {
        let olTitle = CoverLookup(site: .openLibrary, kind: .titleAndAuthor), olISBN = CoverLookup(site: .openLibrary, kind: .isbn)
        let doubanISBN = CoverLookup(site: .douban, kind: .isbn), weread = CoverLookup(site: .weread, kind: .titleAndAuthor)
        let offline = [olTitle, doubanISBN, olISBN]
        XCTAssertEqual(CoverFailureText.ordered(offline), [doubanISBN, olISBN, olTitle])
        XCTAssertEqual(CoverFailureText.ordered(offline).map { CoverFailureText.note($0, among: offline) },
                       ["Douban didn’t answer.", "Open Library didn’t answer the ISBN search.", "Open Library didn’t answer the title search."])
        XCTAssertEqual(CoverFailureText.retryLabel(olTitle, among: offline), "Retry the title search on Open Library")
        XCTAssertEqual(CoverFailureText.retryLabel(doubanISBN, among: offline), "Retry Douban")
        XCTAssertEqual(CoverFailureText.note(weread, among: [weread]), "WeRead didn’t answer.")
    }

    func testISBNHitOffersOtherEditionsAndKeepsDistinctWideCoversOnly() async throws {
        let isbn = CoverLookup(site: .openLibrary, kind: .isbn), douban = CoverLookup(site: .douban, kind: .isbn)
        let title = CoverLookup(site: .openLibrary, kind: .titleAndAuthor)
        let own = candidate(.openLibrary, "Persuasion", "Jane Austen", "own", verified: true)
        let wide = candidate(.openLibrary, "Persuasion", "Jane Austen", "wide")
        let same = candidate(.openLibrary, "Persuasion", "Jane Austen", "same-picture")
        let narrow = candidate(.openLibrary, "Persuasion", "Jane Austen", "narrow")
        let picture = image(width: 600, height: 900)
        let service = ScriptedCovers([isbn: .success([own]), douban: .failure(.unavailable), title: .success([wide, same, narrow])],
                                     images: [own.imageURL: image(width: 500, height: 800), wide.imageURL: picture, same.imageURL: picture,
                                              narrow.imageURL: image(width: 399, height: 600)])
        let finder = CoverFinder()
        finder.search(CoverQuery(title: "Persuasion", author: "Jane Austen", isbns: ["9780141439686"]), useISBN: true, service: service)
        try await waitUntil { finder.phase == .done }
        XCTAssertEqual(finder.shown.map(\.candidate.imageURL), [own.imageURL])
        XCTAssertEqual(finder.shown.first?.match, .isbn)
        XCTAssertTrue(finder.offersOtherEditions, "An ISBN hit offers other editions instead of searching by title at once")
        XCTAssertEqual(finder.failed.map(\.site), [.douban], "Douban's failure is offered for Retry; the ISBN result stays")
        let asked = await service.asked.map(\.0)
        XCTAssertFalse(asked.contains(title), "Title and author were not sent before Other editions")

        finder.otherEditions(service: service)
        try await waitUntil { finder.phase == .done }
        XCTAssertEqual(finder.shown.map(\.candidate.imageURL), [own.imageURL, wide.imageURL],
                       "The same picture shows once and a cover under 400 px is dropped")

        await service.answer(douban, .success([]))
        finder.retry(douban, service: service)
        try await waitUntil { finder.retrying.isEmpty && finder.failed.isEmpty }
        XCTAssertEqual(finder.shown.count, 2, "Retry keeps the valid results")
    }

    func testEditedSearchSkipsTheISBNAndNoMatchesSaysSo() async throws {
        let service = ScriptedCovers([:], images: [:])
        let finder = CoverFinder()
        finder.search(CoverQuery(title: "Nothing Here", author: ""), useISBN: false, service: service)
        try await waitUntil { finder.phase == .done }
        XCTAssertTrue(finder.shown.isEmpty)
        let asked = await service.asked
        XCTAssertEqual(asked.map(\.0.kind), [.titleAndAuthor])
        XCTAssertTrue(asked.allSatisfy { $0.1.isbns.isEmpty })
    }

    private func waitUntil(_ condition: @escaping @MainActor () -> Bool, timeout: TimeInterval = 5) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { XCTFail("Timed out"); return }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
