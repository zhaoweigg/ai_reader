import Foundation
import CryptoKit

// Find cover: looks a book's cover up on the open book sites Scores already uses, by the
// file's ISBN first and then by title and author. What each site is sent is listed before
// the reader asks: ISBNs, and the title (and for Open Library the author). Nothing from
// the book's text, the reader's photos, notes or places goes anywhere.

/// The sites a cover can come from.
enum CoverSite: String, CaseIterable, Hashable, Codable, Sendable {
    case douban, openLibrary, weread
    var title: String {
        switch self {
        case .douban: return "Douban"
        case .openLibrary: return "Open Library"
        case .weread: return "WeRead"
        }
    }
}

/// How a cover was matched to the book, as the sheet labels it.
enum CoverMatch: Int, Comparable, Hashable, Sendable {
    /// The site's edition carries the file's own ISBN.
    case isbn = 0
    /// The same title and author; another edition's cover, perhaps.
    case titleAndAuthor = 1
    /// Only the title: the reader left the author blank, or the site gave none.
    case titleOnly = 2
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    var label: String {
        switch self {
        case .isbn: return "ISBN match"
        case .titleAndAuthor: return "Title & author · Edition may differ"
        case .titleOnly: return "Title only · May be a different book"
        }
    }
}

/// What a lookup sends to a site.
enum CoverQueryField: String, Hashable, Sendable {
    case isbn = "ISBN", title = "title", author = "author"
}

/// The book whose cover is wanted, as the sheet's fields say. An author of "Unknown
/// author" counts as none.
struct CoverQuery: Hashable, Sendable {
    var title: String
    var author: String
    var isbns: [String]

    init(title: String, author: String, isbns: [String] = []) {
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let author = author.trimmingCharacters(in: .whitespacesAndNewlines)
        self.author = Self.isUnknownAuthor(author) ? "" : author
        var seen: Set<String> = []
        self.isbns = isbns.compactMap(BestsellerText.canonicalISBN).filter { seen.insert($0).inserted }
    }
    static func isUnknownAuthor(_ author: String) -> Bool {
        let value = author.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty || value.caseInsensitiveCompare("Unknown author") == .orderedSame || value == "未知作者" || value == "佚名"
    }
    var isChinese: Bool { ReaderChatMessage.usesChinese(title + author) }
    var hasAuthor: Bool { !author.isEmpty }
}

/// One step of a lookup: a site and what it is sent.
struct CoverLookup: Hashable, Sendable {
    enum Kind: Hashable, Sendable { case isbn, titleAndAuthor }
    let site: CoverSite
    let kind: Kind
    var fields: [CoverQueryField] {
        switch (kind, site) {
        case (.isbn, _): return [.isbn]
        // Chinese sites get the title only; Leaf checks the author itself.
        case (.titleAndAuthor, .openLibrary): return [.title, .author]
        case (.titleAndAuthor, _): return [.title]
        }
    }

    /// The ISBN step: Douban for every book, Open Library too for one that is not Chinese.
    static func isbnSteps(_ query: CoverQuery) -> [CoverLookup] {
        guard !query.isbns.isEmpty else { return [] }
        return query.isChinese ? [CoverLookup(site: .douban, kind: .isbn)]
            : [CoverLookup(site: .douban, kind: .isbn), CoverLookup(site: .openLibrary, kind: .isbn)]
    }
    /// The title step: Open Library for English, Douban and WeRead for Chinese.
    static func titleSteps(_ query: CoverQuery) -> [CoverLookup] {
        guard !query.title.isEmpty else { return [] }
        return query.isChinese ? [CoverLookup(site: .douban, kind: .titleAndAuthor), CoverLookup(site: .weread, kind: .titleAndAuthor)]
            : [CoverLookup(site: .openLibrary, kind: .titleAndAuthor)]
    }
}

/// How the sheet names failed lookups: ISBN lookups first, then by site; the search is named
/// only when the same site failed twice, so two rows never read alike.
enum CoverFailureText {
    static func ordered(_ failed: [CoverLookup]) -> [CoverLookup] {
        failed.sorted {
            if ($0.kind == .isbn) != ($1.kind == .isbn) { return $0.kind == .isbn }
            return CoverSite.allCases.firstIndex(of: $0.site)! < CoverSite.allCases.firstIndex(of: $1.site)!
        }
    }
    private static func twice(_ lookup: CoverLookup, in failed: [CoverLookup]) -> Bool {
        failed.contains { $0.site == lookup.site && $0.kind != lookup.kind }
    }
    private static func search(_ lookup: CoverLookup) -> String { lookup.kind == .isbn ? "ISBN" : "title" }
    static func note(_ lookup: CoverLookup, among failed: [CoverLookup]) -> String {
        twice(lookup, in: failed) ? "\(lookup.site.title) didn’t answer the \(search(lookup)) search." : "\(lookup.site.title) didn’t answer."
    }
    static func retryLabel(_ lookup: CoverLookup, among failed: [CoverLookup]) -> String {
        twice(lookup, in: failed) ? "Retry the \(search(lookup)) search on \(lookup.site.title)" : "Retry \(lookup.site.title)"
    }
}

/// A cover a site offered, before its image is checked.
struct CoverCandidate: Hashable, Sendable, Identifiable {
    let site: CoverSite
    let title: String
    let author: String
    /// The year of the edition, or of first publication, when the site says.
    var year: String?
    let imageURL: URL
    /// The site's page for the edition, to check where it came from.
    var pageURL: URL?
    /// The site's edition is the file's ISBN.
    var verifiedISBN = false
    var id: String { site.rawValue + "|" + imageURL.absoluteString }
}

/// A checked cover the sheet can show and save.
struct CoverResult: Identifiable, Equatable, Sendable {
    let candidate: CoverCandidate
    let match: CoverMatch
    let image: Data
    let pixelWidth: Int
    var id: String { candidate.id }
}

enum CoverSearchError: LocalizedError, Equatable {
    case unavailable, invalidResponse, blocked
    var errorDescription: String? {
        switch self {
        case .unavailable: return "The site did not answer."
        case .invalidResponse: return "The site answered in an unfamiliar way."
        case .blocked: return "The site asked for a check Leaf does not pass."
        }
    }
}

protocol CoverSearching: Sendable {
    /// The covers one site offers for one step; the matching happens in `CoverMatching`.
    func candidates(_ lookup: CoverLookup, query: CoverQuery) async throws -> [CoverCandidate]
    /// The cover image itself, from the site's image host.
    func image(_ candidate: CoverCandidate) async throws -> Data
}

/// Which offered covers are this book, and how surely.
enum CoverMatching {
    /// Narrower covers look blurred on a large phone.
    static let minimumWidth = 400
    /// The most covers the sheet shows.
    static let maximumResults = 4

    /// The match for one candidate, or nil when it is another book: a different title, a
    /// different author, or a different volume of the same series.
    static func match(_ candidate: CoverCandidate, query: CoverQuery) -> CoverMatch? {
        if candidate.verifiedISBN { return .isbn }
        guard sameTitle(candidate.title, query.title, chinese: query.isChinese) else { return nil }
        if let wanted = SeriesTitle.volume(query.title), let offered = SeriesTitle.volume(candidate.title), wanted != offered { return nil }
        let offeredAuthor = candidate.author.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.hasAuthor, !offeredAuthor.isEmpty else { return .titleOnly }
        return sameAuthor(offeredAuthor, query.author) ? .titleAndAuthor : nil
    }

    static func sameTitle(_ offered: String, _ wanted: String, chinese: Bool) -> Bool {
        if chinese || ReaderChatMessage.usesChinese(offered) {
            let a = WebNovelText.title(offered), b = WebNovelText.title(wanted)
            if !a.isEmpty, a == b { return true }
            // 城南旧事（人文社·语文阅读推荐丛书） or 城南旧事：名家导读版 is still 城南旧事.
            let mainA = WebNovelText.title(offered, mainOnly: true), mainB = WebNovelText.title(wanted, mainOnly: true)
            return !mainA.isEmpty && mainA == mainB
        }
        return BestsellerText.compatibleTitles(offered, wanted)
    }

    static func sameAuthor(_ offered: String, _ wanted: String) -> Bool {
        if ReaderChatMessage.usesChinese(offered + wanted) {
            let a = WebNovelText.author(offered), b = WebNovelText.author(wanted)
            return !a.isEmpty && !b.isEmpty && (a.contains(b) || b.contains(a))
        }
        let a = BestsellerText.normalized(offered), b = BestsellerText.normalized(wanted)
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a == b || a.contains(b) || b.contains(a) { return true }
        let left = Set(a.split(separator: " ")), right = Set(b.split(separator: " "))
        // "J. R. R. Tolkien" and "Tolkien, J.R.R.": the surname and at least one more word agree.
        return left.intersection(right).count >= 2 || (left.count == 1 || right.count == 1) && !left.isDisjoint(with: right)
    }
}

/// The open sites, asked the way Scores asks them, with the same honest user agent.
struct CoverSearchClient: CoverSearching {
    var session: URLSession = URLSession(configuration: .ephemeral)
    static let userAgent = "LeafReader/1.66 (book covers)"
    /// The largest image downloaded for a cover.
    static let maximumImageBytes = 8 * 1024 * 1024

    func candidates(_ lookup: CoverLookup, query: CoverQuery) async throws -> [CoverCandidate] {
        switch (lookup.site, lookup.kind) {
        case (.douban, .isbn):
            for isbn in query.isbns.prefix(2) {
                let (data, address) = try await page(URL(string: "https://book.douban.com/isbn/\(isbn)/")!, missingIsNil: true)
                guard let data, let address else { continue }
                if let book = try DoubanCovers.subject(data, address: address, isbn: isbn) { return [book] }
            }
            return []
        case (.openLibrary, .isbn):
            for isbn in query.isbns.prefix(2) {
                let (edition, address) = try await page(URL(string: "https://openlibrary.org/isbn/\(isbn).json")!, accept: "application/json", missingIsNil: true)
                guard let edition else { continue }
                var search = URLComponents(string: "https://openlibrary.org/search.json")!
                search.queryItems = [URLQueryItem(name: "isbn", value: isbn), URLQueryItem(name: "fields", value: "key,author_name"), URLQueryItem(name: "limit", value: "1")]
                let authors = (try? await get(search.url!)).map(OpenLibraryCovers.authors) ?? []
                let found = try OpenLibraryCovers.edition(edition, isbn: isbn, authors: authors, address: address)
                if !found.isEmpty { return found }
            }
            return []
        case (.openLibrary, .titleAndAuthor):
            var search = URLComponents(string: "https://openlibrary.org/search.json")!
            var items = [URLQueryItem(name: "title", value: String(query.title.prefix(200))),
                         URLQueryItem(name: "fields", value: OpenLibraryCovers.searchFields), URLQueryItem(name: "limit", value: "12")]
            if query.hasAuthor { items.append(URLQueryItem(name: "author", value: String(query.author.prefix(100)))) }
            search.queryItems = items
            return try OpenLibraryCovers.search(try await get(search.url!))
        case (.douban, .titleAndAuthor):
            var suggest = URLComponents(string: "https://book.douban.com/j/subject_suggest")!
            suggest.queryItems = [URLQueryItem(name: "q", value: String(query.title.prefix(100)))]
            return try DoubanCovers.suggestions(try await get(suggest.url!))
        case (.weread, .titleAndAuthor):
            var search = URLComponents(string: "https://weread.qq.com/web/search/global")!
            search.queryItems = [URLQueryItem(name: "keyword", value: String(query.title.prefix(100)))]
            return try WeReadCovers.search(try await get(search.url!))
        case (.weread, .isbn):
            return []
        }
    }

    func image(_ candidate: CoverCandidate) async throws -> Data {
        guard candidate.imageURL.scheme == "https" else { throw CoverSearchError.invalidResponse }
        var request = URLRequest(url: candidate.imageURL, timeoutInterval: 20)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("image/*", forHTTPHeaderField: "Accept")
        // 豆瓣's image host answers 418 without the book site as referrer.
        if candidate.site == .douban { request.setValue("https://book.douban.com/", forHTTPHeaderField: "Referer") }
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw CoverSearchError.unavailable }
        guard !data.isEmpty, data.count <= Self.maximumImageBytes else { throw CoverSearchError.invalidResponse }
        return data
    }

    private func get(_ url: URL) async throws -> Data {
        let (data, _) = try await page(url, accept: "application/json", missingIsNil: false)
        guard let data else { throw CoverSearchError.unavailable }
        return data
    }
    /// The body and the address it finally came from; nothing for a 404 when that means "no entry".
    private func page(_ url: URL, accept: String = "text/html", missingIsNil: Bool) async throws -> (Data?, URL?) {
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let response = response as? HTTPURLResponse else { throw CoverSearchError.invalidResponse }
        if let host = response.url?.host, host.hasPrefix("sec.") { throw CoverSearchError.blocked }
        switch response.statusCode {
        case 200: break
        case 404 where missingIsNil: return (nil, nil)
        case 400, 403, 418: throw CoverSearchError.blocked
        default: throw CoverSearchError.unavailable
        }
        guard !data.isEmpty, data.count <= 3_000_000 else { throw CoverSearchError.invalidResponse }
        return (data, response.url)
    }
}

// MARK: Parsers, each tested against saved answers from the sites

enum DoubanCovers {
    /// A 豆瓣 book page reached through an ISBN: its large cover, when the page is that ISBN.
    static func subject(_ data: Data, address: URL, isbn: String) throws -> CoverCandidate? {
        guard let id = DoubanBooks.subjectID(address) else { return nil }
        guard let html = String(data: data, encoding: .utf8), html.contains("v:itemreviewed") else { throw CoverSearchError.invalidResponse }
        guard let image = first(#"<a class="nbg"\s+href="(https://img\d*\.doubanio\.com/view/subject/[a-z]+/public/[A-Za-z0-9_]+\.(?:jpg|jpeg|png|webp))""#, html)
                .flatMap(URL.init(string:)).flatMap(largeImage) else { return nil }
        let title = first(#"property="v:itemreviewed"[^>]*>([^<]+)<"#, html).map(BestsellerText.plain)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let author = first(#"(?s)<span class="pl">\s*作者</span>:?\s*(?:<[^>]+>\s*)*([^<]+)<"#, html).map(BestsellerText.plain)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let pageISBN = first(#"<span class="pl">ISBN:</span>\s*([0-9Xx-]+)"#, html).flatMap(BestsellerText.canonicalISBN)
        let year = first(#"<span class="pl">出版(?:年|时间):</span>\s*(\d{4})"#, html)
        return CoverCandidate(site: .douban, title: title, author: author, year: year, imageURL: image,
                              pageURL: URL(string: "https://book.douban.com/subject/\(id)/"), verifiedISBN: pageISBN == isbn)
    }

    /// 豆瓣's title suggestions: books only, each with its large cover.
    static func suggestions(_ data: Data) throws -> [CoverCandidate] {
        guard let rows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { throw CoverSearchError.invalidResponse }
        return rows.prefix(10).compactMap { row in
            guard row["type"] as? String == "b", let id = row["id"] as? String, !id.isEmpty, id.allSatisfy(\.isNumber),
                  let title = row["title"] as? String, let pic = row["pic"] as? String, let image = URL(string: pic).flatMap(largeImage)
            else { return nil }
            let year = (row["year"] as? String).flatMap { $0.count == 4 && $0.allSatisfy(\.isNumber) ? $0 : nil }
            return CoverCandidate(site: .douban, title: title, author: row["author_name"] as? String ?? "", year: year,
                                  imageURL: image, pageURL: URL(string: "https://book.douban.com/subject/\(id)/"))
        }
    }

    /// The large size of a 豆瓣 cover; the small one is a thumbnail.
    static func largeImage(_ url: URL) -> URL? {
        guard url.scheme == "https", let host = url.host, host.hasSuffix(".doubanio.com") else { return nil }
        var parts = url.pathComponents
        guard parts.count >= 6, parts[1] == "view", parts[2] == "subject" else { return nil }
        parts[3] = "l"
        var components = URLComponents(); components.scheme = "https"; components.host = host
        components.path = "/" + parts.dropFirst().joined(separator: "/")
        return components.url
    }

    static func first(_ pattern: String, _ text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return Range(match.range(at: match.numberOfRanges > 1 ? 1 : 0), in: text).map { String(text[$0]) }
    }
}

enum OpenLibraryCovers {
    static let searchFields = "key,title,author_name,cover_i,first_publish_year"

    static func coverURL(_ id: Int) -> URL? { id > 0 ? URL(string: "https://covers.openlibrary.org/b/id/\(id)-L.jpg") : nil }

    /// The edition an ISBN names: its own covers, which are this edition's.
    static func edition(_ data: Data, isbn: String, authors: [String], address: URL?) throws -> [CoverCandidate] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw CoverSearchError.invalidResponse }
        let isbns = ((root["isbn_13"] as? [String] ?? []) + (root["isbn_10"] as? [String] ?? [])).compactMap(BestsellerText.canonicalISBN)
        let title = root["title"] as? String ?? ""
        let year = (root["publish_date"] as? String).flatMap { DoubanCovers.first(#"(\d{4})"#, $0) }
        let key = root["key"] as? String ?? ""
        let page = key.hasPrefix("/books/") && key.dropFirst(7).allSatisfy({ $0.isLetter || $0.isNumber }) ? URL(string: "https://openlibrary.org" + key) : nil
        let verified = isbns.contains(isbn)
        return (root["covers"] as? [Int] ?? []).prefix(3).compactMap { id in
            coverURL(id).map { CoverCandidate(site: .openLibrary, title: title, author: authors.first ?? "", year: year, imageURL: $0,
                                              pageURL: page, verifiedISBN: verified) }
        }
    }

    /// The author names of the work an ISBN search found.
    static func authors(_ data: Data) -> [String] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let doc = (root["docs"] as? [[String: Any]])?.first else { return [] }
        return doc["author_name"] as? [String] ?? []
    }

    /// Works found by title and author, each with its cover.
    static func search(_ data: Data) throws -> [CoverCandidate] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let docs = root["docs"] as? [[String: Any]]
        else { throw CoverSearchError.invalidResponse }
        return docs.prefix(12).compactMap { doc in
            guard let id = doc["cover_i"] as? Int, let image = coverURL(id), let title = doc["title"] as? String else { return nil }
            let key = doc["key"] as? String ?? ""
            let page = key.hasPrefix("/works/") && key.dropFirst(7).allSatisfy({ $0.isLetter || $0.isNumber }) ? URL(string: "https://openlibrary.org" + key) : nil
            return CoverCandidate(site: .openLibrary, title: title, author: (doc["author_name"] as? [String])?.first ?? "",
                                  year: (doc["first_publish_year"] as? Int).map(String.init), imageURL: image, pageURL: page)
        }
    }
}

enum WeReadCovers {
    /// 微信读书's search: each book's cover in its largest size.
    static func search(_ data: Data) throws -> [CoverCandidate] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let rows = root["books"] as? [[String: Any]]
        else { throw CoverSearchError.invalidResponse }
        return rows.prefix(10).compactMap { row in
            guard let info = row["bookInfo"] as? [String: Any], let title = info["title"] as? String,
                  let cover = (info["cover"] as? String).flatMap(URL.init(string:)), let image = largeImage(cover) else { return nil }
            let link = (info["deepLink"] as? String).flatMap(URL.init(string:)).flatMap { $0.scheme == "https" && $0.host == "weread.qq.com" ? $0 : nil }
            return CoverCandidate(site: .weread, title: title, author: info["author"] as? String ?? "", imageURL: image, pageURL: link)
        }
    }

    /// 微信读书 names its sizes by prefix: s_ is 70 pixels wide, t9_ about 430.
    static func largeImage(_ url: URL) -> URL? {
        guard url.scheme == "https", let host = url.host, host == "cdn.weread.qq.com" || host.hasSuffix(".myqcloud.com") else { return nil }
        let name = url.lastPathComponent
        let bare = ["s_", "t6_", "t7_", "t9_"].first { name.hasPrefix($0) }.map { String(name.dropFirst($0.count)) } ?? name
        return url.deletingLastPathComponent().appendingPathComponent("t9_" + bare)
    }
}

extension CoverResult {
    /// A content hash, so the same picture from two sites or editions shows once.
    var digest: String { SHA256.hash(data: image).map { String(format: "%02x", $0) }.joined() }
}
