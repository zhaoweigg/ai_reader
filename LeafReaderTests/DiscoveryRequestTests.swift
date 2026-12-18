import XCTest
@testable import LeafReader

private final class DiscoveryRequestProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var requests: [URLRequest] = []

    static func takeRequests() -> [URLRequest] {
        lock.lock(); defer { lock.unlock() }
        let recorded = requests
        requests.removeAll()
        return recorded
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock()
        Self.requests.append(request)
        Self.lock.unlock()
        let url = request.url!
        let status = url.host == "book.douban.com" && url.path.hasPrefix("/isbn/") ? 404 : 503
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class DiscoveryRequestTests: XCTestCase {
    func testProductionClientsIdentifyThemselvesAndRatingsRouteOnlyTheirOwnFields() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DiscoveryRequestProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let reviews = BookReviewClient(session: session)
        let isbn = "9780593135204"

        // The lookup both book pages share never goes to The New York Times.
        let fixture = BookReviewQuery(title: "Fixture", author: "Example Author", isbns: [isbn])
        _ = await reviews.reviews(fixture)
        let sites = DiscoveryRequestProtocol.takeRequests()
        XCTAssertEqual(Set(sites.compactMap { $0.url?.host }), ["openlibrary.org", "book.douban.com"])
        XCTAssertEqual(sites.count, 2)
        // Discover's own question goes there alone.
        _ = try? await reviews.critics(fixture, nytKey: "fixture-key")
        let times = DiscoveryRequestProtocol.takeRequests()
        XCTAssertEqual(times.compactMap { $0.url?.host }, ["api.nytimes.com"])
        let english = sites + times
        let openLibrary = english.first { $0.url?.host == "openlibrary.org" }
        let nyt = english.first { $0.url?.host == "api.nytimes.com" }
        XCTAssertEqual(fields(openLibrary)["isbn"], isbn)
        XCTAssertNil(fields(openLibrary)["title"])
        XCTAssertEqual(fields(nyt), ["isbn": isbn, "api-key": "fixture-key"])
        XCTAssertTrue(english.contains { $0.url?.path == "/isbn/\(isbn)" })

        _ = await reviews.reviews(BookReviewQuery(title: "Fixture", author: "Example Author"))
        let titleSearch = DiscoveryRequestProtocol.takeRequests()
        XCTAssertEqual(titleSearch.count, 1)
        XCTAssertEqual(fields(titleSearch.first)["title"], "Fixture")
        XCTAssertEqual(fields(titleSearch.first)["author"], "Example Author")

        let chinese = BookReviewQuery(title: "示例", author: "作者", isbns: [isbn])
        _ = await reviews.reviews(chinese)
        _ = try? await reviews.critics(chinese, nytKey: "fixture-key")
        let chineseRequests = DiscoveryRequestProtocol.takeRequests()
        XCTAssertEqual(Set(chineseRequests.compactMap { $0.url?.host }), ["book.douban.com", "weread.qq.com"])
        XCTAssertEqual(chineseRequests.count, 3)
        XCTAssertEqual(fields(chineseRequests.first { $0.url?.host == "weread.qq.com" }), ["keyword": "示例"])
        XCTAssertEqual(fields(chineseRequests.first { $0.url?.path == "/j/subject_suggest" }), ["q": "示例"])
        let chartRating = BookRating(site: .weread, score: "90%", stars: 4.5, count: "200 ratings")
        _ = await reviews.reviews(BookReviewQuery(title: chinese.title, author: chinese.author, listed: chartRating))
        let chartRequests = DiscoveryRequestProtocol.takeRequests()
        XCTAssertEqual(chartRequests.compactMap { $0.url?.host }, ["book.douban.com"])

        _ = try? await BestsellerFeedClient(session: session).lists(source: .indie, apiKey: nil)
        _ = try? await WebNovelClient(session: session).list(WebNovelSelection(), offset: 0)
        _ = try? await BookListClient(session: session).list(BookListSelection(chart: .gutenbergPopular), offset: 0)
        let listRequests = DiscoveryRequestProtocol.takeRequests()
        XCTAssertEqual(listRequests.count, 3)
        for request in english + titleSearch + chineseRequests + chartRequests + listRequests {
            XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "LeafReader (book discovery)")
        }
        _ = try? await CoverSearchClient(session: session).candidates(CoverLookup(site: .openLibrary, kind: .titleAndAuthor),
            query: CoverQuery(title: "Fixture", author: "Example Author"))
        let cover = DiscoveryRequestProtocol.takeRequests()
        XCTAssertEqual(cover.count, 1)
        XCTAssertEqual(cover.first?.value(forHTTPHeaderField: "User-Agent"), "LeafReader (book covers)")
    }

    private func fields(_ request: URLRequest?) -> [String: String] {
        let items = request?.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
        return Dictionary(uniqueKeysWithValues: items.compactMap { item in item.value.map { (item.name, $0) } })
    }
}
