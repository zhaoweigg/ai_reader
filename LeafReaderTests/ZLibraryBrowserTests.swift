import XCTest
import WebKit
import Network
@testable import LeafReader

// Only loopback traffic. These tests exercise WebKit's actual HTTP/cookie behavior,
// not a replacement fetch function or the live book provider.
private final class CatalogLoopbackServer: @unchecked Sendable {
    struct Request { let path: String; let headers: [String: String]; let body: String }
    struct Reply {
        var status = 200
        var headers: [String: String] = [:]
        var body = "{\"success\":1}"
        var delay: TimeInterval = 0
        /// Closes the connection without answering, as a dropped request looks to WebKit.
        var drop = false
    }
    private let listener: NWListener
    private let queue = DispatchQueue(label: "Leaf.catalog.loopback")
    private let lock = NSLock()
    private var received: [Request] = []
    private var connections: [NWConnection] = []
    let handler: (Request) -> Reply
    var requests: [Request] { lock.lock(); defer { lock.unlock() }; return received }
    var origin: URL { URL(string: "http://127.0.0.1:\(listener.port!.rawValue)")! }
    init(handler: @escaping (Request) -> Reply) throws {
        self.handler = handler
        listener = try NWListener(using: .tcp, on: .any)
    }
    func start() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            nonisolated(unsafe) var finished = false
            listener.stateUpdateHandler = { state in
                guard !finished else { return }
                switch state {
                case .ready: finished = true; continuation.resume()
                case .failed(let error): finished = true; continuation.resume(throwing: error)
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { connection.cancel(); return }
                self.lock.lock(); self.connections.append(connection); self.lock.unlock()
                connection.start(queue: self.queue)
                self.receive(connection, data: Data())
            }
            listener.start(queue: queue)
        }
    }
    func stop() {
        listener.cancel()
        lock.lock(); let active = connections; connections.removeAll(); lock.unlock()
        for connection in active { connection.cancel() }
    }
    private func receive(_ connection: NWConnection, data: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] chunk, _, complete, error in
            guard let self else { return }
            var data = data; if let chunk { data.append(chunk) }
            guard data.count < 65536, error == nil else { connection.cancel(); return }
            guard let separator = data.range(of: Data("\r\n\r\n".utf8)) else {
                if !complete { self.receive(connection, data: data) }; return
            }
            let lines = String(decoding: data[..<separator.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            let fields = lines.first!.components(separatedBy: " ")
            var headers: [String: String] = [:]
            for line in lines.dropFirst() {
                if let index = line.firstIndex(of: ":") { headers[String(line[..<index]).lowercased()] = line[line.index(after: index)...].trimmingCharacters(in: .whitespaces) }
            }
            let body = data[separator.upperBound...]
            if body.count < (Int(headers["content-length"] ?? "0") ?? 0) { self.receive(connection, data: data); return }
            guard fields.count >= 2 else { connection.cancel(); return }
            let request = Request(path: fields[1], headers: headers, body: String(decoding: body, as: UTF8.self))
            self.lock.lock(); self.received.append(request); self.lock.unlock()
            let reply = self.handler(request), payload = Data(reply.body.utf8)
            if reply.drop { connection.cancel(); return }
            var responseHeaders = reply.headers
            responseHeaders["Content-Length"] = String(payload.count)
            responseHeaders["Content-Type"] = responseHeaders["Content-Type"] ?? "application/json"
            responseHeaders["Cache-Control"] = "no-store"
            responseHeaders["Connection"] = "close"
            let text = "HTTP/1.1 \(reply.status) Fixture\r\n" + responseHeaders.map { "\($0.key): \($0.value)" }.joined(separator: "\r\n") + "\r\n\r\n"
            self.queue.asyncAfter(deadline: .now() + reply.delay) {
                connection.send(content: Data(text.utf8) + payload, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
    }
}

@MainActor final class ZLibraryBrowserTests: XCTestCase {
    private func server(_ handler: @escaping (CatalogLoopbackServer.Request) -> CatalogLoopbackServer.Reply) async throws -> CatalogLoopbackServer {
        let server = try CatalogLoopbackServer(handler: handler); try await server.start()
        addTeardownBlock { server.stop() }
        return server
    }
    private func browser(_ server: CatalogLoopbackServer, data: WKWebsiteDataStore? = nil) -> ZLibraryBrowserSession {
        let browser = ZLibraryBrowserSession(testOrigin: server.origin, dataStore: data ?? .nonPersistent())
        addTeardownBlock { await MainActor.run { browser.invalidate() } }
        return browser
    }
    private func request(_ server: CatalogLoopbackServer, _ path: String = "/eapi/book/most-popular") -> URLRequest {
        var request = URLRequest(url: server.origin.appendingPathComponent(path))
        request.setValue("test-account-key", forHTTPHeaderField: "remix-userkey")
        return request
    }
    private func send(_ request: URLRequest, through browser: ZLibraryBrowserSession) async throws -> ZLibraryPayload {
        try await browser.send(request, toFile: false, progress: { _ in })
    }
    func testHttpOnlyCookieRotationReachesNextRequestWithoutReopeningWebsite() async throws {
        let server = try await server { request in
            if request.path.contains("most-popular") { return .init(headers: ["Set-Cookie": "site_access=rotated; Path=/eapi; HttpOnly; SameSite=Lax"]) }
            return .init(status: request.headers["cookie"]?.contains("site_access=rotated") == true ? 200 : 401)
        }
        let browser = browser(server)
        var first = request(server)
        first.setValue("site_access=obsolete", forHTTPHeaderField: "Cookie")
        first.setValue("forged-agent", forHTTPHeaderField: "User-Agent")
        first.setValue("private-extra", forHTTPHeaderField: "X-Untrusted")
        _ = try await send(first, through: browser)
        var search = request(server, "/eapi/book/search")
        search.httpMethod = "POST"; search.httpBody = Data("message=%E5%9F%BA%E7%A1%80&page=1".utf8)
        search.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let result = try await send(search, through: browser)
        XCTAssertEqual(result.response.statusCode, 200)
        XCTAssertEqual(server.requests.count, 2)
        XCTAssertEqual(server.requests.last?.body, "message=%E5%9F%BA%E7%A1%80&page=1")
        XCTAssertEqual(server.requests.last?.headers["remix-userkey"], "test-account-key")
        XCTAssertFalse(server.requests.first?.headers["cookie"]?.contains("obsolete") == true)
        XCTAssertNotEqual(server.requests.first?.headers["user-agent"], "forged-agent")
        XCTAssertNil(server.requests.first?.headers["x-untrusted"])
        let cookies = try await browser.webView.callAsyncJavaScript("return document.cookie;", arguments: [:], in: nil, contentWorld: .page)
        XCTAssertFalse((cookies as? String)?.contains("rotated") == true, "HttpOnly cookies stay inside WebKit")
        let saved = await browser.webView.configuration.websiteDataStore.httpCookieStore.allCookies()
        XCTAssertEqual(saved.first { $0.name == "site_access" }?.isHTTPOnly, true)
    }

    func testClosingWebsiteRetainsDocumentAndUpdatedCookieJar() async throws {
        let server = try await server { request in
            if request.path == "/" {
                return .init(headers: ["Content-Type": "text/html", "Set-Cookie": "site_access=website; Path=/; HttpOnly"],
                             body: "<html><body>Local sign-in fixture<script>window.leafFixtureDraft='keep this browser';</script></body></html>")
            }
            return .init(status: request.headers["cookie"]?.contains("site_access=website") == true ? 200 : 401)
        }
        let browser = browser(server)
        browser.presentWebsite()
        try await eventually(timeout: 8, interval: 0.025) { browser.webView.url?.host == server.origin.host && !browser.webView.isLoading }
        browser.dismissWebsite()
        let result = try await send(request(server), through: browser)
        XCTAssertEqual(result.response.statusCode, 200)
        browser.presentWebsite()
        let draft = try await browser.webView.callAsyncJavaScript("return window.leafFixtureDraft;", arguments: [:], in: nil, contentWorld: .page)
        XCTAssertEqual(draft as? String, "keep this browser")
        XCTAssertEqual(server.requests.filter { $0.path == "/" }.count, 1)
    }

    func testPersistedBrowserCookiesSurviveNewBrowserInstance() async throws {
        let id = UUID(), data = WKWebsiteDataStore(forIdentifier: id)
        addTeardownBlock {
            await Task { @MainActor in
                await withCheckedContinuation { continuation in
                    WKWebsiteDataStore.remove(forIdentifier: id) { _ in continuation.resume() }
                }
            }.value
        }
        let server = try await server { request in
            .init(headers: ["Set-Cookie": "site_access=persistent; Path=/; Max-Age=3600; HttpOnly"])
        }
        let first = browser(server, data: data)
        _ = try await send(request(server), through: first)
        first.invalidate()
        let second = browser(server, data: data)
        _ = try await send(request(server), through: second)
        XCTAssertTrue(server.requests.last?.headers["cookie"]?.contains("site_access=persistent") == true)
        await data.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    }

    // The live provider answers a bare API request with a 307 to the same URL that only
    // hands out a short-lived cookie. A browser stores it and repeats the request.
    func testCookieChallengeRedirectIsRepeatedOnceWithStoredCookie() async throws {
        let server = try await server { request in
            if request.headers["cookie"]?.contains("fixture_gate=updated") == true { return .init() }
            return .init(status: 307, headers: ["Location": request.path, "Set-Cookie": "fixture_gate=updated; Path=/; HttpOnly"], body: "Local browser access fixture")
        }
        let browser = browser(server)
        var search = request(server, "/eapi/book/search")
        search.httpMethod = "POST"; search.httpBody = Data("message=private%20query&page=1".utf8)
        search.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let result = try await send(search, through: browser)
        XCTAssertEqual(result.response.statusCode, 200)
        XCTAssertEqual(server.requests.count, 2, "Exactly one repeat, no website load")
        XCTAssertEqual(server.requests.map(\.path), ["/eapi/book/search", "/eapi/book/search"])
        XCTAssertEqual(server.requests.last?.body, "message=private%20query&page=1", "307 keeps the POST body")
        XCTAssertEqual(server.requests.last?.headers["remix-userkey"], "test-account-key")
        XCTAssertTrue(server.requests.last?.headers["cookie"]?.contains("fixture_gate=updated") == true)
    }

    // The second stage is a small HTML page (HTTP 517) whose script sets another cookie.
    // Loading the website document in the retained browser passes it without the sheet.
    func testAccessCheckPageIsPassedByLoadingTheWebsiteDocument() async throws {
        let server = try await server { request in
            if request.path == "/" {
                return .init(headers: ["Content-Type": "text/html"],
                             body: "<html><body><script>document.cookie='fixture_dwid=set-by-script; path=/';</script>Local website fixture</body></html>")
            }
            if request.headers["cookie"]?.contains("fixture_dwid=set-by-script") == true { return .init() }
            return .init(status: 517, headers: ["Content-Type": "text/html"], body: "<html><head><title>Access Denied | DiamWall</title></head><body>private-body</body></html>")
        }
        let browser = browser(server)
        let result = try await send(request(server), through: browser)
        XCTAssertEqual(result.response.statusCode, 200)
        XCTAssertEqual(server.requests.map(\.path), ["/eapi/book/most-popular", "/eapi/book/most-popular", "/", "/eapi/book/most-popular"])
        XCTAssertEqual(browser.webView.url?.path, "/", "The website document stays loaded for the sheet")
        browser.presentWebsite()
        XCTAssertEqual(server.requests.filter { $0.path == "/" }.count, 1, "Open website reuses the loaded document")
    }

    func testPersistentRedirectStaysBoundedAndLeaksNothing() async throws {
        let server = try await server { request in
            if request.path == "/" { return .init(headers: ["Content-Type": "text/html"], body: "<html><body>Still checking</body></html>") }
            return .init(status: 307, headers: ["Location": request.path, "Set-Cookie": "fixture_gate=private-value; Path=/"], body: "private-body")
        }
        let browser = browser(server)
        do { _ = try await send(request(server), through: browser); XCTFail("Persistent redirect must surface the access check") }
        catch let error as ZLibraryRequestFailure {
            XCTAssertEqual(error.issue, .accessCheck)
            XCTAssertTrue(error.diagnostic.contains("retries: 3/3"), error.diagnostic)
            XCTAssertTrue(error.diagnostic.contains("website reload: completed"), error.diagnostic)
            for secret in ["test-account-key", "private-", "fixture_gate", "127.0.0.1"] { XCTAssertFalse(error.diagnostic.contains(secret), secret) }
        }
        XCTAssertEqual(server.requests.filter { $0.path.hasPrefix("/eapi/") }.count, 1 + ZLibraryBrowserSession.challengeRetries)
        XCTAssertEqual(server.requests.filter { $0.path == "/" }.count, 1)
    }

    func testSignInPageInsteadOfJSONIsNotRetried() async throws {
        let server = try await server { _ in .init(status: 200, headers: ["Content-Type": "text/html"], body: "<html><body>Please sign in</body></html>") }
        let browser = browser(server)
        let result = try await send(request(server), through: browser)
        XCTAssertEqual(result.response.mimeType, "text/html")
        XCTAssertEqual(server.requests.count, 1)
    }

    func testWebsiteSheetIsNotReloadedUnderTheUser() async throws {
        let server = try await server { request in
            if request.path == "/" { return .init(headers: ["Content-Type": "text/html"], body: "<html><body>Signing in</body></html>") }
            return .init(status: 307, headers: ["Location": request.path, "Set-Cookie": "fixture_gate=still-checking; Path=/"])
        }
        let browser = browser(server)
        browser.presentWebsite()
        try await eventually(timeout: 8, interval: 0.025) { browser.webView.url?.path == "/" && !browser.webView.isLoading }
        do { _ = try await send(request(server), through: browser); XCTFail("Persistent redirect must surface the access check") }
        catch let error as ZLibraryRequestFailure { XCTAssertTrue(error.diagnostic.contains("website reload: skipped"), error.diagnostic) }
        XCTAssertEqual(server.requests.filter { $0.path == "/" }.count, 1, "The presented document is left alone")
    }

    private func websiteServer() async throws -> CatalogLoopbackServer {
        try await server { request in
            request.path == "/" ? .init(headers: ["Content-Type": "text/html"], body: "<html><body>Signing in</body></html>") : .init()
        }
    }
    private func websiteLoads(_ server: CatalogLoopbackServer) -> Int { server.requests.filter { $0.path == "/" }.count }

    // The phone showed a blank sheet with "The website stopped responding": the page's
    // process had ended and nothing loaded the website again.
    func testPresentedWebsiteLoadsAgainAfterItsPageProcessEnds() async throws {
        let server = try await websiteServer(), browser = browser(server)
        var states: [(ready: Bool, message: String?)] = []
        browser.stateChanged = { states.append(($0, $1)) }
        browser.presentWebsite()
        try await eventually(timeout: 8, interval: 0.025) { states.last?.ready == true }
        browser.endPageProcessForTesting()
        try await eventually(timeout: 8, interval: 0.025) { states.last?.ready == false }
        try await eventually(timeout: 8, interval: 0.025) { states.last?.ready == true }
        XCTAssertNil(states.last?.message)
        XCTAssertEqual(websiteLoads(server), 2)
        let text = try await browser.webView.callAsyncJavaScript("return document.body.innerText;", arguments: [:], in: nil, contentWorld: .page)
        XCTAssertEqual(text as? String, "Signing in")
    }

    func testWebsiteThatFailedToLoadIsLoadedAgainWhenReopened() async throws {
        nonisolated(unsafe) var refuse = true
        let server = try await server { request in
            if request.path == "/" { return refuse ? .init(drop: true) : .init(headers: ["Content-Type": "text/html"], body: "<html><body>Signing in</body></html>") }
            return .init()
        }
        let browser = browser(server)
        var states: [(ready: Bool, message: String?)] = []
        browser.stateChanged = { states.append(($0, $1)) }
        browser.presentWebsite()
        try await eventually(timeout: 8, interval: 0.025) { states.last?.message?.contains("could not be loaded") == true }
        XCTAssertTrue(states.last?.message?.contains("Tap Reload") == true, states.last?.message ?? "nil")
        browser.dismissWebsite()
        refuse = false; states = []
        browser.stateChanged = { states.append(($0, $1)) }
        browser.presentWebsite()
        try await eventually(timeout: 8, interval: 0.025) { states.last?.ready == true }
        XCTAssertEqual(browser.webView.url?.path, "/")
    }

    func testWebsiteWhosePageKeepsEndingStopsReloadingUntilAsked() async throws {
        let server = try await websiteServer(), browser = browser(server)
        var states: [(ready: Bool, message: String?)] = []
        browser.stateChanged = { states.append(($0, $1)) }
        browser.presentWebsite()
        try await eventually(timeout: 8, interval: 0.025) { states.last?.ready == true }
        browser.endPageProcessForTesting()
        try await eventually(timeout: 8, interval: 0.025) { self.websiteLoads(server) == 2 && states.last?.ready == true }
        browser.endPageProcessForTesting()
        try await eventually(timeout: 8, interval: 0.025) { states.last?.message?.contains("twice in a row") == true }
        XCTAssertTrue(states.last?.message?.contains("Details: page ended by iOS or crashed") == true, states.last?.message ?? "nil")
        XCTAssertTrue(states.last?.message?.contains("page shown · Leaf in front.") == true, states.last?.message ?? "nil")
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(websiteLoads(server), 2, "A page that ends on every load is not loaded for ever")
        XCTAssertEqual(states.last?.ready, false)
        browser.reloadPresentedWebsite()
        try await eventually(timeout: 8, interval: 0.025) { states.last?.ready == true }
        XCTAssertNil(states.last?.message)
        XCTAssertEqual(websiteLoads(server), 3)
    }

    func testHiddenPageProcessEndLeavesRequestsAndTheNextWebsiteVisitWorking() async throws {
        let server = try await websiteServer(), browser = browser(server)
        _ = try await send(request(server), through: browser)
        browser.endPageProcessForTesting()
        try await Task.sleep(for: .milliseconds(500))
        let result = try await send(request(server), through: browser)
        XCTAssertEqual(result.response.statusCode, 200)
        XCTAssertEqual(websiteLoads(server), 0, "Hidden requests never load the website by themselves")
        // The website page's process ends while the sheet is closed: opening it loads the website.
        browser.presentWebsite()
        try await eventually(timeout: 8, interval: 0.025) { self.websiteLoads(server) == 1 && !browser.webView.isLoading }
        browser.dismissWebsite()
        browser.endPageProcessForTesting()
        try await Task.sleep(for: .milliseconds(500))
        var states: [(ready: Bool, message: String?)] = []
        browser.stateChanged = { states.append(($0, $1)) }
        browser.presentWebsite()
        try await eventually(timeout: 8, interval: 0.025) { states.last?.ready == true }
        XCTAssertEqual(websiteLoads(server), 2)
        XCTAssertNil(states.last?.message)
    }

    func testWebsiteThatDoesNotAnswerSaysSoAndReloadWorks() async throws {
        nonisolated(unsafe) var slow = true
        let server = try await server { request in
            guard request.path == "/" else { return .init() }
            return .init(headers: ["Content-Type": "text/html"], body: "<html><body>Signing in</body></html>", delay: slow ? 6 : 0)
        }
        let browser = browser(server)
        browser.stallAfter = .milliseconds(400)
        var states: [(ready: Bool, message: String?)] = []
        browser.stateChanged = { states.append(($0, $1)) }
        browser.presentWebsite()
        try await eventually(timeout: 5, interval: 0.025) { states.last?.message?.contains("taking a long time") == true }
        XCTAssertEqual(states.last?.ready, false)
        slow = false
        browser.reloadPresentedWebsite()
        try await eventually(timeout: 5, interval: 0.025) { states.last?.ready == true }
        XCTAssertNil(states.last?.message)
    }

    func testPageShownWithSomethingStillLoadingDoesNotBlockCheckConnection() async throws {
        let server = try await server { request in
            if request.path == "/" { return .init(headers: ["Content-Type": "text/html"], body: "<html><body>Signing in<img src='/slow.png'></body></html>") }
            return .init(headers: ["Content-Type": "image/png"], body: "", delay: request.path == "/slow.png" ? 6 : 0)
        }
        let browser = browser(server)
        browser.stallAfter = .milliseconds(600)
        var states: [(ready: Bool, message: String?)] = []
        browser.stateChanged = { states.append(($0, $1)) }
        browser.presentWebsite()
        try await eventually(timeout: 4, interval: 0.025) { states.last?.ready == true }
        XCTAssertTrue(browser.webView.isLoading, "The page itself is shown; its picture is still on the way")
        XCTAssertNil(states.last?.message)
    }

    func testRefusedAccessCheckAndMovedAddressSayWhatToDo() async throws {
        let server = try await server { request in
            if request.path == "/" { return .init(status: 517, headers: ["Content-Type": "text/html"], body: "<html><body>Access denied</body></html>") }
            return .init()
        }
        let browser = browser(server)
        var states: [(ready: Bool, message: String?)] = []
        browser.stateChanged = { states.append(($0, $1)) }
        browser.presentWebsite()
        try await eventually(timeout: 8, interval: 0.025) { states.last?.ready == true }
        XCTAssertTrue(states.last?.message?.contains("access check refused") == true, states.last?.message ?? "nil")
        XCTAssertTrue(states.last?.message?.contains("Reload") == true)

        let moved = try await self.server { request in
            // The same server under another name is another address to Leaf.
            request.path == "/" ? .init(status: 302, headers: ["Location": "http://" + (request.headers["host"] ?? "").replacingOccurrences(of: "127.0.0.1", with: "localhost") + "/moved"], body: "") : .init()
        }
        let other = self.browser(moved)
        var otherStates: [(ready: Bool, message: String?)] = []
        other.stateChanged = { otherStates.append(($0, $1)) }
        other.presentWebsite()
        try await eventually(timeout: 8, interval: 0.025) { otherStates.contains { $0.message?.contains("sent Leaf to localhost") == true } }
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(otherStates.last?.message?.contains("sent Leaf to localhost") == true, "The refused redirect keeps its own message: \(otherStates)")
        XCTAssertEqual(otherStates.last?.ready, false)
    }

    // 1.47.7 on the phone: the sheet stayed on "Loading…" on Wi-Fi and ended in "too many
    // HTTP redirects" on mobile data, and Discover's profile request was answered HTTP 429,
    // while another browser on the same phone and network opened the website. The tests below
    // hold what Leaf does about each of these, against a local website that behaves that way.
    private typealias States = [(ready: Bool, message: String?)]
    private static let checkPage = "<html><body>Checking<script>window.onload=function(){document.cookie='fixture_check=passed; path=/';location.reload()}</script></body></html>"
    /// A website behind an access check: a page whose script sets a cookie and reloads.
    private func checkedServer() async throws -> CatalogLoopbackServer {
        try await server { request in
            let passed = request.headers["cookie"]?.contains("fixture_check=passed") == true
            if request.path == "/" {
                return passed ? .init(headers: ["Content-Type": "text/html"], body: "<html><body>Signing in</body></html>")
                    : .init(status: 503, headers: ["Content-Type": "text/html"], body: Self.checkPage)
            }
            return passed ? .init() : .init(status: 517, headers: ["Content-Type": "text/html"], body: "<html><head><title>Access Denied | DiamWall</title></head><body></body></html>")
        }
    }

    func testAccessCheckPageThatReloadsIntoTheWebsiteIsOneWait() async throws {
        let server = try await checkedServer()
        let browser = browser(server)
        var states: States = []
        browser.stateChanged = { states.append(($0, $1)) }
        browser.presentWebsite()
        try await eventually(timeout: 8, interval: 0.025) { states.last?.ready == true }
        XCTAssertEqual(websiteLoads(server), 2)
        XCTAssertEqual(states.filter(\.ready).count, 1, "The check's own page is never offered as the website: \(states)")
        XCTAssertTrue(states.allSatisfy { $0.message == nil }, "\(states)")
    }

    func testRequestWaitsForTheAccessCheckToReloadIntoTheWebsite() async throws {
        let server = try await checkedServer()
        let browser = browser(server)
        let result = try await send(request(server), through: browser)
        XCTAssertEqual(result.response.statusCode, 200)
        XCTAssertEqual(server.requests.map(\.path), ["/eapi/book/most-popular", "/eapi/book/most-popular", "/", "/", "/eapi/book/most-popular"],
                       "The website is loaded until its check has passed, then the request is asked once more")
    }

    func testAccessCheckThatKeepsStartingOverSaysSoAndIsStopped() async throws {
        nonisolated(unsafe) var open = false
        let server = try await server { request in
            guard request.path == "/" else { return .init() }
            if open { return .init(headers: ["Content-Type": "text/html"], body: "<html><body>Signing in</body></html>") }
            return .init(status: 503, headers: ["Content-Type": "text/html"],
                         body: "<html><body>Checking<script>setTimeout(function(){location.reload()},150)</script></body></html>")
        }
        let browser = browser(server)
        browser.stallAfter = .milliseconds(700)
        var states: States = []
        browser.stateChanged = { states.append(($0, $1)) }
        browser.presentWebsite()
        // Each reload is a new load to WebKit. The wait is the reader's, and it is one wait.
        try await eventually(timeout: 5, interval: 0.025) { states.last?.message?.contains("access check is not finishing") == true }
        XCTAssertTrue(states.last?.message?.contains("last answer 503") == true, states.last?.message ?? "nil")
        try await eventually(timeout: 10, interval: 0.025) { states.last?.message?.contains("kept reloading") == true }
        XCTAssertFalse(states.contains { $0.ready }, "\(states)")
        let loads = websiteLoads(server)
        XCTAssertLessThanOrEqual(loads, ZLibraryBrowserSession.loadLimit + 1)
        try await Task.sleep(for: .milliseconds(900))
        XCTAssertEqual(websiteLoads(server), loads, "Stopped: nothing more is asked of the website")
        XCTAssertTrue(states.last?.message?.contains("kept reloading") == true, "The message stays: \(states.last?.message ?? "nil")")
        open = true
        browser.reloadPresentedWebsite()
        try await eventually(timeout: 5, interval: 0.025) { states.last?.ready == true }
        XCTAssertNil(states.last?.message)
    }

    func testLoadThatIsCancelledWithNothingAfterItStillSaysSo() async throws {
        let server = try await server { request in
            request.path == "/" ? .init(headers: ["Content-Type": "text/html"], body: "<html><body>Signing in</body></html>", delay: 6) : .init()
        }
        let browser = browser(server)
        browser.stallAfter = .milliseconds(500)
        var states: States = []
        browser.stateChanged = { states.append(($0, $1)) }
        browser.presentWebsite()
        try await eventually(timeout: 4, interval: 0.025) { self.websiteLoads(server) == 1 }
        browser.webView.stopLoading()
        try await eventually(timeout: 4, interval: 0.025) { states.last?.message?.contains("taking a long time") == true }
        XCTAssertFalse(browser.webView.isLoading, "Nothing is loading, and the sheet still says so")
        XCTAssertEqual(states.last?.ready, false)
    }

    func testOlderSheetClosingLateDoesNotSilenceTheNewerOne() async throws {
        let server = try await websiteServer()
        let browser = browser(server)
        let first = browser.presentWebsite()
        try await eventually(timeout: 8, interval: 0.025) { browser.webView.url?.path == "/" && !browser.webView.isLoading }
        // The reader closes the sheet and opens it again. SwiftUI takes the first one apart afterwards.
        var states: States = []
        browser.stateChanged = { states.append(($0, $1)) }
        let second = browser.presentWebsite()
        browser.dismissWebsite(first)
        XCTAssertNotNil(browser.stateChanged, "The sheet on screen still hears about its page")
        browser.reloadPresentedWebsite()
        try await eventually(timeout: 8, interval: 0.025) { self.websiteLoads(server) == 2 && states.last?.ready == true }
        browser.dismissWebsite(second)
        XCTAssertNil(browser.stateChanged)
    }

    /// A website that sends a browser round in circles for as long as it gets a cookie kept from an earlier visit.
    private func circlingServer(always: Bool = false) async throws -> CatalogLoopbackServer {
        try await server { request in
            let stale = always || request.headers["cookie"]?.contains("fixture_stale") == true
            if request.path == "/" {
                return stale ? .init(status: 302, headers: ["Location": "/"], body: "")
                    : .init(headers: ["Content-Type": "text/html"], body: "<html><body>Signing in</body></html>")
            }
            return stale ? .init(status: 307, headers: ["Location": request.path], body: "") : .init()
        }
    }
    private func staleCookies() async -> WKWebsiteDataStore {
        let data = WKWebsiteDataStore.nonPersistent()
        await data.httpCookieStore.setCookie(HTTPCookie(properties: [.domain: "127.0.0.1", .path: "/", .name: "fixture_stale", .value: "private-old-value"])!)
        return data
    }

    func testWebsiteThatRedirectsInCirclesIsStartedCleanOnce() async throws {
        let server = try await circlingServer(), data = await staleCookies()
        let browser = browser(server, data: data)
        var states: States = [], resets = 0
        browser.stateChanged = { states.append(($0, $1)) }
        browser.websiteReset = { resets += 1 }
        browser.presentWebsite()
        try await eventually(timeout: 15, interval: 0.025) { states.last?.ready == true }
        XCTAssertEqual(resets, 1, "The saved copy of the cookies is forgotten too")
        XCTAssertTrue(states.allSatisfy { $0.message == nil }, "It recovers without the reader doing anything: \(states)")
        let cookies = await data.httpCookieStore.allCookies()
        XCTAssertFalse(cookies.contains { $0.name == "fixture_stale" })
        let log = browser.log.text
        XCTAssertTrue(log.contains("redirect loop · starting clean"), log)
        XCTAssertTrue(log.contains("fixture_stale (this host, session)"), log)
        for secret in ["private-old-value", "127.0.0.1"] { XCTAssertFalse(log.contains(secret), secret) }
    }

    func testRequestWhoseWebsiteRedirectsInCirclesStartsCleanToo() async throws {
        let server = try await circlingServer(), data = await staleCookies()
        let browser = browser(server, data: data)
        var resets = 0
        browser.websiteReset = { resets += 1 }
        let result = try await send(request(server), through: browser)
        XCTAssertEqual(result.response.statusCode, 200)
        XCTAssertEqual(resets, 1)
    }

    func testWebsiteThatStillRedirectsInCirclesAfterACleanStartSaysSoAndStops() async throws {
        let server = try await circlingServer(always: true)
        let browser = browser(server)
        var states: States = [], resets = 0
        browser.stateChanged = { states.append(($0, $1)) }
        browser.websiteReset = { resets += 1 }
        browser.presentWebsite()
        try await eventually(timeout: 15, interval: 0.025) { states.last?.message?.contains("round in circles") == true }
        XCTAssertEqual(resets, 1)
        let loads = websiteLoads(server)
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(websiteLoads(server), loads, "Two tries, then nothing more by itself")
        XCTAssertEqual(states.last?.ready, false)
    }

    func testRequestsPauseAfterTheWebsiteLimitsThem() async throws {
        let server = try await server { _ in .init(status: 429, headers: ["Retry-After": "300"], body: "{\"success\":0,\"error\":\"private-server-text\"}") }
        let browser = browser(server)
        nonisolated(unsafe) var clock = Date()
        browser.now = { clock }
        for sent in [true, false] {
            do { _ = try await send(request(server, "/eapi/user/profile"), through: browser); XCTFail("A limited request must not look answered") }
            catch let error as ZLibraryRequestFailure {
                XCTAssertTrue(error.localizedDescription.contains("limiting requests"), error.localizedDescription)
                XCTAssertTrue(error.diagnostic.contains("GET /eapi/user/profile"), error.diagnostic)
                XCTAssertEqual(error.diagnostic.contains("not sent"), !sent, error.diagnostic)
                XCTAssertTrue(error.diagnostic.contains("HTTP 429"), error.diagnostic)
                for secret in ["private-", "test-account-key", "127.0.0.1"] { XCTAssertFalse(error.diagnostic.contains(secret), secret) }
            }
            XCTAssertEqual(server.requests.count, 1, "Asking again would be refused too and keeps the limit in place")
            clock += 100
        }
        clock += 250
        do { _ = try await send(request(server, "/eapi/user/profile"), through: browser); XCTFail("Still limited") } catch {}
        XCTAssertEqual(server.requests.count, 2, "After the pause Leaf asks once more")
    }

    func testRollingCatalogBudgetSpacesAttemptsAndReservesRoomForReaderActions() {
        let start = ContinuousClock.now
        var paced = ZLibraryRequestBudget()
        XCTAssertEqual(paced.admit(at: start, automatic: true), start)
        XCTAssertEqual(paced.admit(at: start + .seconds(1), automatic: true), start + .seconds(3))
        XCTAssertEqual(paced.admit(at: start + .seconds(1), automatic: false), start + .seconds(1))

        var budget = ZLibraryRequestBudget()
        budget.automaticSpacing = .seconds(1)
        XCTAssertEqual(budget.admit(at: start, automatic: true), start)
        XCTAssertEqual(budget.admit(at: start, automatic: false), start + .seconds(1))
        for second in 1..<12 {
            let now = start + .seconds(second)
            XCTAssertEqual(budget.admit(at: now, automatic: true), now)
        }
        let next = start + .seconds(12)
        XCTAssertEqual(budget.admit(at: next, automatic: true), start + .seconds(60))
        for second in 12..<18 {
            let now = start + .seconds(second)
            XCTAssertEqual(budget.admit(at: now, automatic: false), now)
        }
        XCTAssertEqual(budget.admit(at: start + .seconds(18), automatic: false), start + .seconds(60))
        XCTAssertEqual(budget.admit(at: start + .seconds(60), automatic: false), start + .seconds(60))
        XCTAssertEqual(budget.admit(at: start + .seconds(60), automatic: true), start + .seconds(67))
    }

    func testCatalogBudgetLogsSuccessfulFeedSearchAndDetailsWithoutTheirInputs() async throws {
        let server = try await server { _ in .init() }
        let browser = browser(server)
        browser.requestBudget.spacing = .milliseconds(100)
        var search = request(server, "/eapi/book/search")
        search.httpMethod = "POST"
        search.httpBody = Data("message=private-query".utf8)
        let fallback = request(server, "/s/private-fallback")
        _ = try await send(request(server), through: browser)
        _ = try await send(search, through: browser)
        _ = try await send(request(server, "/eapi/book/private-id/private-hash"), through: browser)
        _ = try await send(fallback, through: browser)
        let log = browser.log.text
        for line in ["catalog GET /eapi/book/most-popular · HTTP 200", "catalog POST /eapi/book/search · HTTP 200",
                     "catalog GET /eapi/book/request · HTTP 200", "catalog GET /s/ (website search) · HTTP 200"] {
            XCTAssertTrue(log.contains(line), log)
        }
        for input in ["private-query", "private-fallback", "private-id", "private-hash", "test-account-key"] {
            XCTAssertFalse(log.contains(input), log)
        }
        XCTAssertEqual(server.requests.count, 4)
    }

    func testQueuedAutomaticCatalogLookupsStopWhenAnotherEndpointIsLimited() async throws {
        let server = try await server { request in
            if request.path == "/eapi/user/profile" {
                return .init(status: 429, headers: ["Retry-After": "120"], body: "diamwall limit", delay: 0.2)
            }
            return .init()
        }
        let browser = browser(server)
        let profile = Task { try await send(request(server, "/eapi/user/profile"), through: browser) }
        try await eventually(timeout: 5, interval: 0.01) { server.requests.count == 1 }
        for path in ["/eapi/book/search", "/eapi/book/id/hash", "/s/fixture"] {
            do {
                _ = try await ZLibraryRequestPriority.$automatic.withValue(true) {
                    try await send(request(server, path), through: browser)
                }
                XCTFail("Automatic catalog requests must wait out the pause")
            } catch let error as ZLibraryRequestFailure {
                XCTAssertTrue(error.diagnostic.contains("not sent"), error.diagnostic)
            }
        }
        do {
            _ = try await profile.value
            XCTFail("The server limited the profile request")
        } catch let error as ZLibraryRequestFailure {
            XCTAssertTrue(error.diagnostic.contains("HTTP 429"), error.diagnostic)
        }
        XCTAssertEqual(server.requests.map(\.path), ["/eapi/user/profile"])
    }

    func testFailedAccessCheckIsNotRepeatedForEveryWaitingRequest() async throws {
        let server = try await server { request in
            if request.path == "/" { return .init(headers: ["Content-Type": "text/html"], body: "<html><body>Still checking</body></html>") }
            return .init(status: 307, headers: ["Location": request.path], body: "")
        }
        let browser = browser(server)
        do { _ = try await send(request(server), through: browser); XCTFail("The access check must surface") } catch {}
        let asked = server.requests.count
        do { _ = try await send(request(server, "/eapi/user/profile"), through: browser); XCTFail("The access check must surface") }
        catch let error as ZLibraryRequestFailure {
            XCTAssertEqual(error.issue, .accessCheck)
            XCTAssertTrue(error.diagnostic.contains("not sent"), error.diagnostic)
        }
        XCTAssertEqual(server.requests.count, asked, "The second request does not run the whole check again")
        // The reader opens the website (the page the request loaded is kept) and reloads it:
        // it opens, so the next request may try again.
        browser.presentWebsite()
        var states: States = []
        browser.stateChanged = { states.append(($0, $1)) }
        browser.reloadPresentedWebsite()
        try await eventually(timeout: 8, interval: 0.025) { self.websiteLoads(server) == 2 && states.last?.ready == true }
        browser.dismissWebsite()
        do { _ = try await send(request(server), through: browser); XCTFail("The access check must surface") }
        catch let error as ZLibraryRequestFailure { XCTAssertFalse(error.diagnostic.contains("not sent"), error.diagnostic) }
        XCTAssertGreaterThan(server.requests.count, asked + 2)
    }

    func testWebsiteAnswersThatAreNotThePageSayWhatHappened() async throws {
        let limited = try await server { request in
            request.path == "/" ? .init(status: 429, headers: ["Content-Type": "text/html"], body: "<html><body></body></html>") : .init()
        }
        let first = browser(limited)
        var states: States = []
        first.stateChanged = { states.append(($0, $1)) }
        first.presentWebsite()
        try await eventually(timeout: 8, interval: 0.025) { states.last?.message?.contains("limiting requests") == true }
        XCTAssertEqual(websiteLoads(limited), 1, "A limited website is not asked again by itself")

        // WebKit reports a file it will not show as a cancelled load, which by itself says nothing.
        let file = try await server { request in
            request.path == "/" ? .init(headers: ["Content-Type": "application/zip"], body: "PK") : .init()
        }
        let second = browser(file)
        var fileStates: States = []
        second.stateChanged = { fileStates.append(($0, $1)) }
        second.presentWebsite()
        try await eventually(timeout: 8, interval: 0.025) { fileStates.last?.message?.contains("file instead of a page") == true }
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(fileStates.last?.message?.contains("file instead of a page") == true, "\(fileStates)")
        XCTAssertEqual(fileStates.last?.ready, false)
    }

    // Leaf 1.47.9 on the phone: the first request after opening Leaf was answered 429, and so
    // was the sheet's page load, after one redirect and with a kind of file a page cannot
    // show. Who answers so, and what the limit is tied to, the log of 1.47.9 could not say.
    private static let limitText = "Too many requests from 203.0.113.9 for user 4471234 someone@example.com key a81f0c2d9e77b6a4f1"
    private func limitingServer() async throws -> CatalogLoopbackServer {
        try await server { request in
            if request.headers["cookie"]?.contains("fixture_wall=issued") != true {
                return .init(status: 307, headers: ["Location": request.path, "Set-Cookie": "fixture_wall=issued; Path=/"], body: "")
            }
            return .init(status: 429, headers: ["Content-Type": "application/octet-stream", "Server": "frontfixture", "Retry-After": "77",
                                                "X-Limit-Rule": "private-header-value"], body: Self.limitText)
        }
    }
    func testLimitThatComesAsAFileSaysSoAndTheLogSaysWhoAnswered() async throws {
        let server = try await limitingServer(), browser = browser(server)
        var states: States = []
        browser.stateChanged = { states.append(($0, $1)) }
        browser.presentWebsite()
        try await eventually(timeout: 8, interval: 0.025) { states.last?.message?.contains("limiting requests") == true }
        XCTAssertEqual(states.last?.ready, false)
        XCTAssertTrue(states.last?.message?.contains("Website log") == true, "\(states)")
        try await eventually(timeout: 8, interval: 0.025) { browser.log.entries.contains { $0.contains("cookies held for the website") } }
        var log = browser.log.text
        for line in ["browser · Mozilla", "connection ", "redirected · to the same address",
                     "answer 429 · a kind of file the page cannot show · type application/octet-stream",
                     "server frontfixture", "retry-after 77", "x-limit-rule"] {
            XCTAssertTrue(log.contains(line), "\(line): \(log)")
        }
        browser.dismissWebsite()

        // The same limit on one of Leaf's own requests: what it said is kept, masked.
        do { _ = try await send(request(server, "/eapi/user/profile"), through: browser); XCTFail("A limited request must not look answered") } catch {}
        log = browser.log.text
        for line in ["request /eapi/user/profile · answer 429 · type application/octet-stream", "server frontfixture",
                     "text (\(Self.limitText.utf8.count) bytes): “Too many requests from # for user # # key #”",
                     "requests paused for 120 s after HTTP 429 · the answer asked for 77 s"] {
            XCTAssertTrue(log.contains(line), "\(line): \(log)")
        }
        for secret in ["203.0.113", "4471234", "someone", "example.com", "a81f0c", "private-header-value", "test-account-key", "issued", "127.0.0.1"] {
            XCTAssertFalse(log.contains(secret), "\(secret): \(log)")
        }
    }

    // Leaf 1.47.10's connection test on the phone: a new browser got in, also with nothing but
    // the account's two cookies, while Leaf's own browser was answered 429 for every page and
    // request. What kept it out was something the website had left in it earlier.
    private static let oops = CatalogLoopbackServer.Reply(status: 429, headers: ["Content-Type": "application/octet-stream", "Retry-After": "15"],
                                                          body: "Oops! Something went wrong. Please reload the page and try again.")
    /// A website that refuses a browser for a cookie it left there itself.
    private func leftoverServer(always: Bool = false) async throws -> CatalogLoopbackServer {
        try await server { request in
            if always || request.headers["cookie"]?.contains("fixture_stale") == true { return Self.oops }
            return request.path == "/" ? Self.page : .init()
        }
    }
    private func cookieNames(_ data: WKWebsiteDataStore) async -> [String] { await data.httpCookieStore.allCookies().map(\.name).sorted() }
    func testLimitTiedToWhatTheWebsiteLeftIsEndedByStartingAfresh() async throws {
        // One of Leaf's own requests.
        let server = try await leftoverServer(), data = await leafStore(stale: true), browser = browser(server, data: data)
        var resets = 0
        browser.websiteReset = { resets += 1 }
        let payload = try await send(request(server), through: browser)
        XCTAssertEqual(payload.response.statusCode, 200)
        XCTAssertEqual(server.requests.count, 2, "Refused once, then asked again without what the website had left")
        let again = server.requests.last?.headers["cookie"] ?? ""
        XCTAssertTrue(again.contains("remix_userid=") && again.contains("remix_userkey="), "The account stays: \(again)")
        XCTAssertFalse(again.contains("fixture_stale"), again)
        XCTAssertEqual(resets, 1, "The saved copy goes too, or the next launch would put it back")
        let names = await cookieNames(data)
        XCTAssertEqual(names, ["remix_userid", "remix_userkey"])
        XCTAssertTrue(browser.log.text.contains("HTTP 429 · starting afresh · dropped what the website left in Leaf’s browser: fixture_stale (this host, session) · the account’s cookies stay"), browser.log.text)
        XCTAssertFalse(browser.log.text.contains("private-"), browser.log.text)
        _ = try await send(request(server), through: browser)
        XCTAssertEqual(server.requests.count, 3, "Nothing is paused: the limit is gone")

        // The website sheet.
        let site = try await leftoverServer(), siteData = await leafStore(stale: true), sheet = self.browser(site, data: siteData)
        var states: States = []
        sheet.stateChanged = { states.append(($0, $1)) }
        sheet.presentWebsite()
        try await eventually(timeout: 8, interval: 0.025) { states.last?.ready == true }
        XCTAssertNil(states.last?.message, "\(states)")
        XCTAssertEqual(websiteLoads(site), 2)
        XCTAssertFalse(states.contains { $0.message?.contains("limiting requests") == true }, "The reader is not told about a limit Leaf ends itself: \(states)")
        let sheetNames = await cookieNames(siteData)
        XCTAssertEqual(sheetNames, ["remix_userid", "remix_userkey"])
    }
    func testLimitThatStaysAfterStartingAfreshIsWaitedOut() async throws {
        let server = try await leftoverServer(always: true), browser = browser(server, data: await leafStore(stale: true))
        for sent in [true, false] {
            do { _ = try await send(request(server), through: browser); XCTFail("A limited request must not look answered") }
            catch let error as ZLibraryRequestFailure { XCTAssertEqual(error.diagnostic.contains("not sent"), !sent, error.diagnostic) }
            XCTAssertEqual(server.requests.count, 2, "Asked again once without what the website left, then not at all")
        }

        // With nothing but the account's cookies there is nothing to drop and nothing to repeat.
        let bare = try await leftoverServer(always: true), account = self.browser(bare, data: await leafStore())
        do { _ = try await send(request(bare), through: account); XCTFail("Limited") } catch {}
        XCTAssertEqual(bare.requests.count, 1)

        // The sheet says so, and its Reload does not drop anything a second time.
        let site = try await leftoverServer(always: true), sheet = self.browser(site, data: await leafStore(stale: true))
        var states: States = []
        sheet.stateChanged = { states.append(($0, $1)) }
        sheet.presentWebsite()
        try await eventually(timeout: 8, interval: 0.025) { states.last?.message?.contains("also after Leaf dropped") == true }
        XCTAssertEqual(websiteLoads(site), 2)
        XCTAssertEqual(states.last?.ready, false)
        sheet.reloadPresentedWebsite()
        try await eventually(timeout: 8, interval: 0.025) { self.websiteLoads(site) == 3 && states.last?.message?.contains("limiting requests") == true }
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(websiteLoads(site), 3)
    }

    func testLogWordsKeepNothingThatCouldNameTheReader() {
        XCTAssertEqual(ZLibraryWebsiteLog.words("{\"success\":0,\"error\":\"Too many requests\",\"user\":{\"id\":7781234,\"email\":\"reader@example.org\"}}"),
                       "{\"success\":#,\"error\":\"Too many requests\",\"user\":{\"id\":#,\"email\":\"#\"}}")
        XCTAssertEqual(ZLibraryWebsiteLog.words("Rate limited\n\nIP 2001:db8::7334 (10.0.0.12) token ZXhhbXBsZXRva2VudmFsdWVsb25nZXJ0aGFuYXdvcmQ"), "Rate limited IP #:#::# (#) token #")
        XCTAssertEqual(ZLibraryWebsiteLog.words(String(repeating: "word ", count: 100)).count, 160)
        XCTAssertEqual(ZLibraryWebsiteLog.words("<html><title>429 Too Many Requests</title>"), "<html><title># Too Many Requests</title>")
        let answer = ZLibraryWebsiteLog.answer(type: "text/html; charset=utf-8", length: 167, headers:
            ["Server": "openresty", "X-ZBackend": "v2-02", "Set-Cookie": "session=private-value", "CF-Ray": "private-ray"])
        XCTAssertEqual(answer, "type text/html; charset=utf-8 · length 167 · server openresty · x-zbackend v2-02 · other headers: cf-ray, set-cookie")
        XCTAssertEqual(ZLibraryWebsiteTest.safariName(from: "Mozilla/5.0 (iPhone; CPU iPhone OS 18_7 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148"),
                       "Mozilla/5.0 (iPhone; CPU iPhone OS 18_7 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.7 Mobile/15E148 Safari/604.1")
    }

    // The connection test loads the front page in browsers that differ in one thing each.
    private static let page = CatalogLoopbackServer.Reply(headers: ["Content-Type": "text/html"], body: "<html><body>Signing in</body></html>")
    private static let limit = CatalogLoopbackServer.Reply(status: 429, headers: ["Content-Type": "application/octet-stream", "Server": "frontfixture"], body: "")
    private func leafStore(stale: Bool = false, account: Bool = true) async -> WKWebsiteDataStore {
        let data = WKWebsiteDataStore.nonPersistent()
        var cookies = account ? [("remix_userid", "private-user-7781"), ("remix_userkey", "private-key-value")] : []
        if stale { cookies.append(("fixture_stale", "private-old-value")) }
        for (name, value) in cookies {
            await data.httpCookieStore.setCookie(HTTPCookie(properties: [.domain: "127.0.0.1", .path: "/", .name: name, .value: value])!)
        }
        return data
    }
    private func connectionTest(_ server: CatalogLoopbackServer, own: WKWebsiteDataStore) async -> (reading: String, log: String) {
        let test = ZLibraryWebsiteTest(), log = ZLibraryWebsiteLog()
        test.gap = .zero; test.probeTimeout = .seconds(8)
        await test.run(origin: server.origin, own: own, log: log)
        for secret in ["private-", "7781"] { XCTAssertFalse(log.text.contains(secret), "\(secret): \(log.text)") }
        return (test.reading ?? "", log.text)
    }
    func testConnectionTestNamesWhatALimitIsTiedTo() async throws {
        // The account: its two cookies alone are enough to be kept out.
        let account = try await server { $0.headers["cookie"]?.contains("remix_userid") == true ? Self.limit : Self.page }
        var result = await connectionTest(account, own: await leafStore())
        XCTAssertTrue(result.reading.contains("tied to the account"), result.log)
        for line in ["test 1 · a new browser without cookies · got in · answers: 200", "test 2 · a new browser with only the account’s two cookies · limited, HTTP 429 · answers: 429",
                     "test 3 · Leaf’s own browser as it is · limited, HTTP 429", "server frontfixture", "a kind of file a page cannot show", "test 4 skipped",
                     "Leaf’s browser holds: remix_userid (this host, session); remix_userkey (this host, session)"] {
            XCTAssertTrue(result.log.contains(line), "\(line): \(result.log)")
        }
        XCTAssertEqual(account.requests.count, 3, "One request for each way")

        // Something else the website left in Leaf's browser.
        let stale = try await server { $0.headers["cookie"]?.contains("fixture_stale") == true ? Self.limit : Self.page }
        result = await connectionTest(stale, own: await leafStore(stale: true))
        XCTAssertTrue(result.reading.contains("what the website left in Leaf’s browser, not to the account"), result.log)
        result = await connectionTest(stale, own: await leafStore(stale: true, account: false))
        XCTAssertTrue(result.reading.contains("tied to what Leaf’s browser holds"), result.log)
        XCTAssertTrue(result.log.contains("test 2 skipped"), result.log)

        // The name the browser gives.
        let named = try await server { $0.headers["user-agent"]?.contains("Safari/") == true ? Self.page : Self.limit }
        result = await connectionTest(named, own: await leafStore())
        XCTAssertTrue(result.reading.contains("tied to the name Leaf’s browser gives"), result.log)
        XCTAssertTrue(result.log.contains("under Safari’s name · got in"), result.log)

        // Nothing the browser sends.
        let everyone = try await server { _ in Self.limit }
        result = await connectionTest(everyone, own: await leafStore())
        XCTAssertTrue(result.reading.contains("not tied to what Leaf’s browser holds or to its name"), result.log)
        XCTAssertEqual(everyone.requests.count, 4)
    }
    func testConnectionTestFollowsTheAccessCheckAndDoesNotRepeatItselfAtOnce() async throws {
        let server = try await checkedServer()
        let test = ZLibraryWebsiteTest(), log = ZLibraryWebsiteLog(), own = await leafStore()
        test.gap = .zero; test.probeTimeout = .seconds(8)
        await test.run(origin: server.origin, own: own, log: log)
        XCTAssertTrue(test.reading?.contains("Leaf’s own browser got in") == true, log.text)
        XCTAssertTrue(log.text.contains("test 3 · Leaf’s own browser as it is · got in · answers: 503, 200"), log.text)
        let asked = server.requests.count
        await test.run(origin: server.origin, own: own, log: log)
        XCTAssertEqual(server.requests.count, asked, "A second run within a minute sends nothing")
        XCTAssertTrue(test.reading?.contains("less than a minute ago") == true)

        // A website that never answers is given up on, one way at a time.
        let silent = try await self.server { _ in .init(delay: 30) }
        let slow = ZLibraryWebsiteTest(); slow.gap = .zero; slow.probeTimeout = .milliseconds(400)
        await slow.run(origin: silent.origin, own: own, log: log)
        XCTAssertTrue(log.text.contains("no answer in time"), log.text)
        XCTAssertTrue(slow.reading?.contains("not tied to what Leaf’s browser holds or to its name") == true, slow.reading ?? "")
    }

    func testForeignOriginAndNonCatalogRequestsNeverReachTheNetwork() async throws {
        let server = try await server { _ in .init() }, browser = browser(server)
        for text in ["http://127.0.0.1:1/eapi/book/search", server.origin.absoluteString + "/account", "https://untrusted.example/eapi/book/search"] {
            do { _ = try await send(URLRequest(url: URL(string: text)!), through: browser); XCTFail("Unexpected request") }
            catch { XCTAssertEqual(error as? ZLibraryError, .address) }
        }
        var invalid = request(server); invalid.httpMethod = "DELETE"
        do { _ = try await send(invalid, through: browser); XCTFail("Unexpected method") }
        catch { XCTAssertEqual(error as? ZLibraryError, .address) }
        XCTAssertTrue(server.requests.isEmpty)
    }

    func testCancellationAbortsAnActiveBrowserRequest() async throws {
        let server = try await server { _ in .init(delay: 2) }, browser = browser(server)
        let request = request(server)
        let task = Task { try await self.send(request, through: browser) }
        try await eventually(timeout: 8, interval: 0.025) { server.requests.count == 1 }
        task.cancel()
        do { _ = try await task.value; XCTFail("Cancelled request completed") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(server.requests.count, 1)
    }

    private final class Counter: @unchecked Sendable { var value = 0 }
    private func search(_ server: CatalogLoopbackServer) -> URLRequest {
        var search = request(server, "/eapi/book/search")
        search.httpMethod = "POST"; search.httpBody = Data("message=private%20query&page=1".utf8)
        search.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        return search
    }

    func testDroppedRequestIsRepeatedWithoutTheReaderSeeingIt() async throws {
        let seen = Counter()
        let server = try await server { _ in seen.value += 1; return .init(drop: seen.value == 1) }
        let browser = browser(server)
        let result = try await send(search(server), through: browser)
        XCTAssertEqual(result.response.statusCode, 200)
        XCTAssertGreaterThanOrEqual(server.requests.count, 2)
        XCTAssertEqual(Set(server.requests.map(\.body)), ["message=private%20query&page=1"], "The repeat is the same request")
    }

    func testRequestThatKeepsDroppingEndsInAReadableBoundedFailure() async throws {
        let server = try await server { _ in .init(drop: true) }, browser = browser(server)
        do {
            _ = try await send(search(server), through: browser); XCTFail("Dropped request succeeded")
        } catch let failure as ZLibraryRequestFailure {
            XCTAssertEqual(failure.issue, .unreachable)
            XCTAssertEqual(failure.errorDescription, "Couldn’t reach Z-Library. Check your connection and try again.")
            XCTAssertTrue(failure.diagnostic.hasPrefix("POST /eapi/book/search · no response · attempts: 3"), failure.diagnostic)
            XCTAssertTrue(failure.diagnostic.contains("browser online: "), failure.diagnostic)
            XCTAssertFalse(failure.diagnostic.contains("private"), "The query never reaches the diagnostic")
        }
        XCTAssertGreaterThanOrEqual(server.requests.count, 1 + ZLibraryBrowserSession.networkRetryDelays.count)
    }

    func testDroppedDiagnosticKeepsOnlyFixedFields() {
        let text = ZLibraryBrowserSession.droppedDiagnostic("GET /eapi/book/request", attempts: 3,
            result: ["kind": "network", "error": "Type<Error>\nhttps://private", "online": false], background: true)
        XCTAssertEqual(text, "GET /eapi/book/request · no response · attempts: 3 · error: TypeErrorhttpsprivate · browser online: no · app: background")
        XCTAssertTrue(ZLibraryBrowserSession.droppedDiagnostic("GET x", attempts: 1, result: [:], background: false).hasSuffix("error: unknown · browser online: unknown · app: foreground"))
        XCTAssertFalse((ZLibraryError.unreachable.errorDescription ?? "").contains("NSURLError"))
    }

    func testBrowserResponseIsBoundedToTwoMegabytes() async throws {
        let server = try await server { _ in .init(body: String(repeating: "x", count: 2 * 1024 * 1024 + 1)) }, browser = browser(server)
        do { _ = try await send(request(server), through: browser); XCTFail("Oversized result accepted") }
        catch { XCTAssertEqual(error as? ZLibraryError, .response) }
        XCTAssertEqual(server.requests.count, 1)
    }

    func testStreamedDownloadUsesCurrentBrowserCookiesAndSavesResponseUpdates() async throws {
        let server = try await server { request in
            if request.path.contains("most-popular") { return .init(headers: ["Set-Cookie": "site_access=latest; Path=/eapi; HttpOnly"]) }
            let accepted = request.headers["cookie"]?.contains("site_access=latest") == true
            return .init(status: accepted ? 200 : 401,
                         headers: ["Content-Type": "application/octet-stream", "Set-Cookie": "site_access=after-download; Path=/eapi; HttpOnly"], body: "%PDF-fixture")
        }
        let browser = browser(server)
        _ = try await send(request(server), through: browser)
        var download = request(server, "/eapi/book/download")
        download.setValue("site_access=obsolete", forHTTPHeaderField: "Cookie")
        let result = try await browser.send(download, toFile: true, progress: { _ in })
        let file = try XCTUnwrap(result.file)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertEqual(try Data(contentsOf: file), Data("%PDF-fixture".utf8))
        XCTAssertEqual(result.response.statusCode, 200)
        let cookies = await browser.webView.configuration.websiteDataStore.httpCookieStore.allCookies()
        XCTAssertEqual(cookies.first { $0.name == "site_access" }?.value, "after-download")
        XCTAssertEqual(server.requests.count, 2)
    }

    func testStreamedDownloadRepeatsCookieChallengeRedirectOnceAndSavesItsCookie() async throws {
        let server = try await server { request in
            if request.headers["cookie"]?.contains("fixture_gate=download") == true {
                return .init(headers: ["Content-Type": "application/octet-stream"], body: "%PDF-fixture")
            }
            return .init(status: 307, headers: ["Location": request.path, "Set-Cookie": "fixture_gate=download; Path=/"], body: "DiamWall")
        }
        let browser = browser(server)
        // The download reads the browser jar, never the request's own Cookie header.
        let kept = try XCTUnwrap(HTTPCookie(properties: [.domain: "127.0.0.1", .path: "/", .name: "site_access", .value: "kept"]))
        await browser.webView.configuration.websiteDataStore.httpCookieStore.setCookie(kept)
        let result = try await browser.send(request(server, "/eapi/book/download"), toFile: true, progress: { _ in })
        let file = try XCTUnwrap(result.file)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertEqual(try Data(contentsOf: file), Data("%PDF-fixture".utf8))
        XCTAssertEqual(server.requests.count, 2)
        XCTAssertEqual(server.requests.last?.headers["cookie"], "site_access=kept; fixture_gate=download", "Jar cookie kept, challenge cookie added")
        let cookies = await browser.webView.configuration.websiteDataStore.httpCookieStore.allCookies()
        XCTAssertEqual(cookies.first { $0.name == "fixture_gate" }?.value, "download")
    }

    func testStreamedDownloadStillRefusesSameURLRedirectWithoutCookies() async throws {
        let server = try await server { request in .init(status: 307, headers: ["Location": request.path]) }
        let browser = browser(server)
        do { _ = try await browser.send(request(server, "/eapi/book/download"), toFile: true, progress: { _ in }); XCTFail("Loop followed") }
        catch { XCTAssertEqual(ZLibraryRequestFailure.issue(error), .challenge) }
        XCTAssertEqual(server.requests.count, 1)
    }
}
