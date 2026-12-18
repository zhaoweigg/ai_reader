import Foundation
import WebKit

/// Paces actual catalog attempts, including retries. Automatic enrichment leaves
/// part of the rolling budget available for a reader's next request.
struct ZLibraryRequestBudget {
    var spacing: Duration = .seconds(1)
    var automaticSpacing: Duration = .seconds(3)
    var window: Duration = .seconds(60)
    var capacity = 18
    var automaticCapacity = 12
    private var starts: [ContinuousClock.Instant] = []
    private var lastAutomaticStart: ContinuousClock.Instant?

    mutating func admit(at now: ContinuousClock.Instant, automatic: Bool) -> ContinuousClock.Instant {
        let cutoff = now - window
        starts.removeAll { $0 <= cutoff }
        let limit = automatic ? automaticCapacity : capacity
        let spaced = starts.last.map { $0 + spacing } ?? now
        let room = starts.count >= limit ? starts[starts.count - limit] + window : now
        let background = automatic ? lastAutomaticStart.map { $0 + automaticSpacing } ?? now : now
        let next = max(now, spaced, room, background)
        if next == now {
            starts.append(now)
            if automatic { lastAutomaticStart = now }
        }
        return next
    }
}

// Sign-in and catalog JSON share one WebKit cookie jar and browser context.
// A redirect is handed back to the visible website; it is never replayed here.
@MainActor final class ZLibraryBrowserSession: NSObject, ZLibraryTransport, WKNavigationDelegate {
    let webView: WKWebView
    private let origin: URL
    private var ready = false
    private var navigationFailed = false
    private var neutralDocument = true
    private var presented = false
    /// Which opening of the sheet owns the page: an older one closing late must not silence it.
    private var presentation = 0
    // The website sheet. Its page can stop at any time: iOS and WebKit end a page's process
    // without asking, a load can fail or never answer. None of that may leave the sheet dead.
    private var fixtureWebsite = false
    /// The last website page shown, to return to when the website has to be loaded again.
    private var websitePage: URL?
    private var committed = false
    private var mainFrameStatus: Int?
    private var lastProcessEnd: ContinuousClock.Instant?
    private var navigationStarted: ContinuousClock.Instant?
    private var reloadWhenActive = false
    // One wait runs from the moment the sheet starts waiting for the website until its page
    // is ready or has failed. Loads the page starts itself, such as the access check's
    // reload, belong to the same wait: they neither restart its clock nor clear its message.
    private var waitStarted: ContinuousClock.Instant?
    private var waitLoads = 0
    private var notice: String?
    /// Set once a page will not stop reloading: nothing but Leaf may start a load then.
    private var held = false
    private var stallWatch: Task<Void, Never>?
    /// How long the sheet may wait for the website before it says so.
    var stallAfter: Duration = .seconds(20)
    /// A page that has loaded this many times in one wait is stopped: it is going round in circles.
    static let loadLimit = 12
    let log: ZLibraryWebsiteLog
    private var lastFailure: Int?
    /// The address the page was last asked for, to say where a redirect led.
    private var asked: URL?
    private var redirectedFrom: URL?
    // Leaf's own requests must not make things worse. A website that limits requests
    // (HTTP 429) refuses every further one and may count them: nothing is sent until the
    // pause is over. A failed access check is not repeated for every waiting request either.
    private struct RequestPause {
        let id = UUID()
        let since: Date
        let until: Date
    }
    private var requestPause: RequestPause?
    var requestBudget = ZLibraryRequestBudget()
    private var checkFailedAt: ContinuousClock.Instant?
    static let limitPause: ClosedRange<TimeInterval> = 120...900
    static let checkPause: Duration = .seconds(60)
    var now: () -> Date = Date.init
    // A website that sends a browser round in circles is reacting to what the browser sent,
    // and what Leaf's browser sends that a new one does not is the cookies it kept from
    // earlier visits. They are forgotten once, and the website is loaded again.
    private var cleanedAt: ContinuousClock.Instant?
    static let cleanPause: Duration = .seconds(600)
    /// The store forgets its own saved copy of the website's cookies.
    var websiteReset: (() async -> Void)?
    // A website can also refuse a browser for what it left there itself. On the phone, Leaf
    // 1.47.10's connection test showed it: a new browser got in, also one with nothing but
    // the account's two cookies, while Leaf's own was answered 429 every time. Leaf then
    // starts afresh once: it drops every cookie of the website except the account's two and
    // asks again. A limit that is still there after that is a limit, and is waited out.
    private var afreshAt: ContinuousClock.Instant?
    static let accountCookies = ["remix_userid", "remix_userkey"]
    #if DEBUG
    /// Tests: the fixture website's first load never starts, as when WebKit never answers.
    var fixtureStalls = false
    private var fixtureStalled = false
    #endif
    /// The page's process ending again this soon is not answered with another automatic reload.
    static let processEndWindow: Duration = .seconds(30)
    var stateChanged: ((Bool, String?) -> Void)?
    var contextChanged: ((String?) async -> Void)?

    init(origin: ZLibraryOrigin, dataStore: WKWebsiteDataStore, log: ZLibraryWebsiteLog = .shared) {
        self.origin = origin.url; self.log = log
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.isInspectable = false
        observeActivation()
    }

    #if DEBUG
    // Real WebKit network/cookie tests use an ephemeral loopback HTTP server.
    init(testOrigin: URL, dataStore: WKWebsiteDataStore) {
        precondition(testOrigin.scheme == "http" && testOrigin.host == "127.0.0.1")
        origin = testOrigin; log = ZLibraryWebsiteLog()
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        observeActivation()
    }
    #endif
    private func observeActivation() {
        NotificationCenter.default.addObserver(self, selector: #selector(becameActive), name: UIApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(wentToBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
    }

    #if DEBUG
    /// Ends the page's process without warning, as iOS and WebKit can. Tests only.
    func endPageProcessForTesting() {
        guard let process = webView.value(forKey: "_webProcessIdentifier") as? Int32, process > 0 else { return }
        kill(process, SIGKILL)
    }
    #endif

    private func contains(_ url: URL) -> Bool {
        url.scheme == origin.scheme && url.host == origin.host && url.port == origin.port
            && url.user == nil && url.password == nil
    }

    /// Shows the website in the sheet. The result names this opening for `dismissWebsite`.
    @discardableResult func presentWebsite(fixture: Bool = false) -> Int {
        presentation += 1
        presented = true; fixtureWebsite = fixture; notice = nil
        // A website page that is showing or on its way is kept. Everything else is loaded:
        // nothing yet, the hidden request page, a page whose process ended, a failed load.
        let kept = !neutralDocument && webView.url != nil && (ready || webView.isLoading)
        log.note("sheet opened · \(kept ? (ready ? "page kept" : "page still loading") : "website to be loaded")")
        stateChanged?(kept && ready, nil)
        noteBrowser()
        if !kept { loadWebsite(websitePage) } else if !ready { startWait() }
        return presentation
    }

    /// What Leaf's browser is and what it holds for the website: the name it gives, the kind
    /// of connection, and its cookies by name. A limit or a refusal is tied to one of these.
    private func noteBrowser() {
        let network = log.network
        Task { [weak self] in
            guard let self else { return }
            let name = await ZLibraryWebsiteLog.browserName()
            self.log.note("browser · \(name.isEmpty ? "name not known" : ZLibraryWebsiteLog.plain(name, limit: 200)) · connection \(network)")
            self.log.note("cookies held for the website: \(Self.cookieSummary(await self.websiteCookies()))")
        }
    }
    func websiteCookies() async -> [HTTPCookie] {
        let host = origin.host ?? ""
        return await webView.configuration.websiteDataStore.httpCookieStore.allCookies().filter { $0.hostDomain == host || host.hasSuffix("." + $0.hostDomain) }
    }

    /// The sheet's Reload: start the website again, whatever state its page is in.
    func reloadPresentedWebsite() {
        guard presented else { return }
        lastProcessEnd = nil
        log.note("Reload tapped")
        stateChanged?(false, nil)
        loadWebsite(websitePage)
    }

    private func loadWebsite(_ page: URL?) {
        neutralDocument = false; ready = false; navigationFailed = false; reloadWhenActive = false; held = false
        // The wait starts here and not when WebKit reports the load: it may never report it.
        startWait()
        log.note("load asked · \(page == nil ? "front page" : "last page shown")")
        #if DEBUG
        if fixtureWebsite {
            if fixtureStalls, !fixtureStalled { fixtureStalled = true; return }
            webView.loadHTMLString("""
                <html><head><meta name='viewport' content='width=device-width, initial-scale=1'></head>
                <body style='font:17px -apple-system;color:#111;background:white;padding:16px'>
                <h1 style='font-size:24px'>Offline connection fixture</h1>
                <input aria-label='Website draft' style='font-size:17px;width:100%;box-sizing:border-box'>
                <p id='load' style='font-size:13px;color:#555'></p>
                <script>document.cookie='site_access=refreshed-preview; path=/; Secure';
                document.getElementById('load').textContent='Fixture load '+Date.now();</script></body></html>
                """, baseURL: origin)
            return
        }
        #endif
        webView.load(URLRequest(url: page ?? origin))
    }

    /// Closes the sheet. An opening that has since been replaced by a newer one changes nothing.
    func dismissWebsite(_ opening: Int? = nil) {
        if let opening, opening != presentation { return }
        if presented { log.note("sheet closed") }
        presented = false; reloadWhenActive = false
        stallWatch?.cancel(); waitStarted = nil; notice = nil
        stateChanged = nil
        // Retain the document and its browser session after the sheet closes.
    }

    func invalidate() {
        stateChanged = nil; contextChanged = nil
        stallWatch?.cancel(); waitStarted = nil; reloadWhenActive = false
        webView.stopLoading(); webView.navigationDelegate = nil
        ready = false; navigationFailed = true
    }

    private func prepare() async throws {
        if !ready && !webView.isLoading && !presented {
            neutralDocument = true; navigationFailed = false; held = false
            webView.loadHTMLString("<!doctype html><html><body></body></html>", baseURL: origin)
        }
        let deadline = ContinuousClock.now + .seconds(15)
        while !ready {
            try Task.checkCancellation()
            if navigationFailed || ContinuousClock.now >= deadline {
                log.note("request page \(navigationFailed ? "failed to load" : "not ready after 15 s")")
                throw ZLibraryRequestFailure(issue: .unreachable, diagnostic: "website document \(navigationFailed ? "failed to load" : "timed out after 15 s")")
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        guard let url = webView.url, contains(url) else { throw ZLibraryError.address }
    }

    func send(_ request: URLRequest, toFile: Bool, progress: @escaping @Sendable (Double?) -> Void) async throws -> ZLibraryPayload {
        try await send(request, toFile: toFile, progress: progress, recovery: nil)
    }
    private func send(_ request: URLRequest, toFile: Bool, progress: @escaping @Sendable (Double?) -> Void, recovery: UUID?) async throws -> ZLibraryPayload {
        guard let url = request.url else { throw ZLibraryError.address }
        if toFile {
            var download = request
            if contains(url) {
                let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
                let matching = cookies.filter { cookie in
                    cookie.hostDomain == origin.host
                        && (cookie.expiresDate.map { $0 > Date() } ?? true)
                        && (!cookie.isSecure || url.scheme == "https")
                        && ZLibraryWebsiteCookie.pathMatches(cookiePath: cookie.path, url: url)
                }.sorted { $0.path.count > $1.path.count }
                let header = HTTPCookie.requestHeaderFields(with: matching)["Cookie"]
                guard matching.count <= 64, (header?.utf8.count ?? 0) <= 16384 else { throw ZLibraryError.response }
                download.setValue(header, forHTTPHeaderField: "Cookie")
            } else {
                for name in ["Cookie", "Authorization", "remix-userid", "remix-userkey"] { download.setValue(nil, forHTTPHeaderField: name) }
            }
            let payload = try await ZLibraryHTTPTransport().send(download, toFile: true, progress: progress)
            if let responseURL = payload.response.url, contains(responseURL) {
                let fields = payload.response.allHeaderFields.reduce(into: [String: String]()) { result, item in
                    if let key = item.key as? String, let value = item.value as? String { result[key] = value }
                }
                for cookie in payload.challengeCookies + HTTPCookie.cookies(withResponseHeaderFields: fields, for: responseURL)
                    where cookie.hostDomain == origin.host {
                    await webView.configuration.websiteDataStore.httpCookieStore.setCookie(cookie)
                }
                await contextChanged?(nil)
            }
            return payload
        }
        // The app API, and the website's search page when the app search is refused.
        let website = url.path.hasPrefix("/s/") && (request.httpMethod ?? "GET") == "GET"
        guard contains(url), url.path.hasPrefix("/eapi/") || website, ["GET", "POST"].contains(request.httpMethod ?? "GET") else { throw ZLibraryError.address }
        let attempt = "\(request.httpMethod ?? "GET") \(Self.diagnosticPath(url.path))"
        try checkPause(attempt, recovery: recovery)
        if let failed = checkFailedAt {
            let waited = ContinuousClock.now - failed
            if waited < Self.checkPause {
                throw ZLibraryRequestFailure(issue: .accessCheck, diagnostic: "\(attempt) · not sent · the access check failed \(Int(waited / .seconds(1))) s ago · next attempt after \(Int(Self.checkPause / .seconds(1))) s or a visit to the website")
            }
            checkFailedAt = nil
        }
        try await prepare()
        // Cookie/User-Agent/Origin are browser-managed. Credentials only reach this exact origin.
        let headers = (request.allHTTPHeaderFields ?? [:]).filter {
            ["accept", "content-type", "remix-userid", "remix-userkey", "source"].contains($0.key.lowercased())
        }
        let arguments: [String: Any] = ["target": url.absoluteString, "method": request.httpMethod ?? "GET",
                                        "headers": headers, "body": request.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? ""]
        // The provider's access check answers an API request with a redirect to the same
        // URL that only hands out a cookie, then with a small page whose script sets a second
        // one. A browser passes both on its own: it repeats the request once the cookie is
        // stored, and it renders the page. Do the same with fixed bounds: one plain retry,
        // one retry after loading the website document, one delayed retry for its scripts.
        var retries = 0, reload = "not needed", attempts = 0
        var result = try await repeatingDrops(arguments, attempt: attempt, recovery: recovery, attempts: &attempts)
        while retries < Self.challengeRetries, Self.isAccessChallenge(result, website: website) {
            retries += 1
            if retries == 2 { reload = try await reloadWebsite(recovery: recovery) ? "completed" : (presented ? "skipped" : "failed") }
            if retries == 3 { try await Task.sleep(for: .seconds(3)) }
            result = try await repeatingDrops(arguments, attempt: attempt, recovery: recovery, attempts: &attempts)
        }
        guard let result = result as? [String: Any], let kind = result["kind"] as? String else { throw ZLibraryError.response }
        let path = Self.diagnosticPath(url.path)
        if retries > 0 || attempts > 1 || kind != "response" {
            log.note("request \(path) · \(kind)\((result["status"] as? Int).map { " \($0)" } ?? "") · retries \(retries) · attempts \(attempts) · website reload \(reload)")
        }
        if kind == "response", let status = result["status"] as? Int, status >= 400 {
            // Who refused, and for a limit also what it said: that is all there is to tell a
            // limit of the website's front server from one of the catalog itself.
            let text = result["text"] as? String ?? ""
            let said = status == 429 ? " · text (\(text.utf8.count) bytes): “\(ZLibraryWebsiteLog.words(text))”" : ""
            log.note("request \(path) · answer \(status) · \(ZLibraryWebsiteLog.answer(type: result["contentType"] as? String, length: nil, headers: result["headers"] as? [String: String] ?? [:])) · connection \(log.network)\(said)")
        }
        if kind == "response", result["status"] as? Int == 429 {
            let header = (result["retryAfter"] as? String)?.trimmingCharacters(in: .whitespaces)
            let asked = header.flatMap(TimeInterval.init).flatMap { $0.isFinite ? $0 : nil } ?? 0
            let duration = min(max(asked, Self.limitPause.lowerBound), Self.limitPause.upperBound)
            let received = now()
            let fresh = RequestPause(since: received, until: received.addingTimeInterval(duration))
            let previous = requestPause.flatMap { $0.until > received ? $0 : nil }
            let pause = previous.flatMap { $0.until > fresh.until ? $0 : nil } ?? fresh
            requestPause = pause
            await contextChanged?(nil)
            // Leave the account's cookies intact. Only this recovery can pass the
            // provisional pause, and it still spends the same request budget.
            if previous == nil, recovery == nil, !presented, !Task.isCancelled, await startAfresh() {
                do {
                    let answer = try await send(request, toFile: toFile, progress: progress, recovery: pause.id)
                    if requestPause?.id == pause.id { requestPause = nil }
                    return answer
                } catch {
                    try Task.checkCancellation()
                    if requestPause?.id != pause.id { throw error }
                }
            }
            let active = requestPause ?? pause
            let requestWait = asked > 0 ? "\(Int(min(asked, Double(Int32.max)))) s" : "no particular wait"
            log.note("requests paused for \(max(0, Int(active.until.timeIntervalSince(received)))) s after HTTP 429 · the answer asked for \(requestWait)")
            throw Self.limited(attempt, until: active.until, since: active.since, now: now(), sent: true)
        }
        await contextChanged?(nil)
        if kind == "redirect" {
            checkFailedAt = .now
            throw ZLibraryRequestFailure(issue: .accessCheck, diagnostic: "\(request.httpMethod ?? "GET") \(path) · browser redirect · retries: \(retries)/\(Self.challengeRetries) · website reload: \(reload) · website verification required")
        }
        if kind == "timeout" { throw ZLibraryRequestFailure(issue: .unreachable, diagnostic: "\(attempt) · no response after 30 s") }
        if kind == "network" {
            throw ZLibraryRequestFailure(issue: .unreachable, diagnostic: Self.droppedDiagnostic(attempt, attempts: attempts, result: result,
                background: UIApplication.shared.applicationState == .background))
        }
        if kind == "size" { throw ZLibraryError.response }
        guard kind == "response", let status = result["status"] as? Int,
              let text = result["text"] as? String, text.utf8.count <= 2 * 1024 * 1024,
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                             headerFields: ["Content-Type": result["contentType"] as? String ?? ""]) else {
            throw ZLibraryRequestFailure(issue: .response, diagnostic: "\(attempt) · unreadable browser result")
        }
        return ZLibraryPayload(data: Data(text.utf8), file: nil, response: response)
    }

    /// Fixed words, a clock time and numbers only.
    static func limited(_ attempt: String, until: Date, since: Date, now: Date, sent: Bool) -> ZLibraryRequestFailure {
        let clock = DateFormatter(); clock.dateStyle = .none; clock.timeStyle = .short
        let message = "Z-Library is limiting requests from this account or connection. Leaf will not ask again before \(clock.string(from: until)): asking sooner keeps the limit in place."
        let detail = sent ? "HTTP 429" : "not sent · HTTP 429 received \(Int(now.timeIntervalSince(since))) s ago"
        return ZLibraryRequestFailure(issue: .rateLimited(message), diagnostic: "\(attempt) · \(detail) · requests paused for \(max(0, Int(until.timeIntervalSince(now)))) s more")
    }
    static let challengeRetries = 3
    private func checkPause(_ attempt: String, recovery: UUID?) throws {
        guard let pause = requestPause else { return }
        let current = now()
        guard pause.until > current else { requestPause = nil; return }
        if pause.id != recovery { throw Self.limited(attempt, until: pause.until, since: pause.since, now: current, sent: false) }
    }
    private func admit(_ attempt: String, recovery: UUID?) async throws {
        let clock = ContinuousClock()
        while true {
            try Task.checkCancellation()
            try checkPause(attempt, recovery: recovery)
            let now = clock.now
            let next = requestBudget.admit(at: now, automatic: ZLibraryRequestPriority.automatic)
            if next == now { return }
            try await clock.sleep(until: next)
        }
    }
    /// Pauses before repeating a request that got no response at all. Every catalog request
    /// only reads: book/search is the one POST, so repeating one changes nothing.
    static let networkRetryDelays: [Double] = [0.6, 1.5]
    private func repeatingDrops(_ arguments: [String: Any], attempt: String, recovery: UUID?, attempts: inout Int) async throws -> Any? {
        attempts += 1
        var result = try await fetch(arguments, attempt: attempt, recovery: recovery)
        for delay in Self.networkRetryDelays where Self.isDropped(result) {
            try await Task.sleep(for: .seconds(delay))
            // The document may have gone with the connection, for example after the app was suspended.
            try await prepare()
            attempts += 1
            result = try await fetch(arguments, attempt: attempt, recovery: recovery)
        }
        return result
    }
    private static func isDropped(_ result: Any?) -> Bool { (result as? [String: Any])?["kind"] as? String == "network" }
    // Fixed fields only: WebKit reports a failed fetch as a bare TypeError, so the name is all
    // there is to keep. Never the URL query, the request body or anything from the website.
    static func droppedDiagnostic(_ attempt: String, attempts: Int, result: [String: Any], background: Bool) -> String {
        let name = String((result["error"] as? String ?? "unknown").filter { $0.isLetter || $0.isNumber || $0 == " " }.prefix(40))
        let online = (result["online"] as? Bool).map { $0 ? "yes" : "no" } ?? "unknown"
        return "\(attempt) · no response · attempts: \(attempts) · error: \(name) · browser online: \(online) · app: \(background ? "background" : "foreground")"
    }
    private func fetch(_ arguments: [String: Any], attempt: String, recovery: UUID?) async throws -> Any? {
        try await admit(attempt, recovery: recovery)
        let id = UUID().uuidString
        var arguments = arguments; arguments["id"] = id
        let started = Date()
        let result: Any?
        do {
            result = try await withTaskCancellationHandler {
                try await webView.callAsyncJavaScript(Self.fetchScript, arguments: arguments, in: nil, contentWorld: .defaultClient)
            } onCancel: { [weak self] in
                Task { @MainActor in
                    _ = try? await self?.webView.callAsyncJavaScript("globalThis.leafCatalogRequests?.get(id)?.abort();", arguments: ["id": id], in: nil, contentWorld: .defaultClient)
                }
            }
        } catch {
            // The script itself was lost, for example when its page was replaced or its process ended.
            log.note("catalog \(attempt) · \(Task.isCancelled ? "cancelled" : "browser gave no response")", at: started)
            try Task.checkCancellation()
            return ["kind": "network", "error": "web view"]
        }
        let reply = result as? [String: Any]
        let code = reply?["status"] as? Int
        let status = code.map { "HTTP \($0)" } ?? (reply?["kind"] as? String ?? "unreadable result")
        log.note("catalog \(attempt) · \(status)", at: started)
        // A limit returned just as the view disappeared still applies to other callers.
        if code != 429 { try Task.checkCancellation() }
        return result
    }
    // A redirect, or a recognized access-check page in place of JSON. Other HTML (for
    // example a sign-in page) is not retried: reloading the website cannot change it.
    private static func isAccessChallenge(_ result: Any?, website: Bool = false) -> Bool {
        guard let result = result as? [String: Any], let kind = result["kind"] as? String else { return false }
        if kind == "redirect" { return true }
        guard kind == "response", let status = result["status"] as? Int, let text = result["text"] as? String else { return false }
        // Ordinary website pages may load the check's own scripts; only a refused page counts.
        if status == 429 || (website && (200...299).contains(status)) { return false }
        let body = text.prefix(4096).lowercased()
        return status == 517 || body.contains("diamwall") || body.contains("/cdn-cgi/challenge") || body.contains("__cf_chl")
    }
    // Load the same document the Open website sheet shows, without presenting it.
    private func reloadWebsite(recovery: UUID?) async throws -> Bool {
        guard !presented else { return false }
        for round in 0..<2 {
            try await admit("GET / (access check)", recovery: recovery)
            guard !presented else { return false }
            neutralDocument = false; ready = false; navigationFailed = false; held = false; lastFailure = nil
            log.note("catalog GET / (access check) · sent")
            webView.load(URLRequest(url: origin))
            let deadline = ContinuousClock.now + .seconds(15)
            while !ready && !navigationFailed && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(25))
            }
            guard round == 0, !ready, !presented, lastFailure == NSURLErrorHTTPTooManyRedirects, await startClean() else { break }
        }
        if !ready, !presented, webView.isLoading {
            // Nobody is watching this page: do not leave it loading, or reloading, in the background.
            held = true; webView.stopLoading()
        }
        log.note("website loaded out of sight for a request · \(ready ? "finished" : "not finished") · last answer \(mainFrameStatus.map(String.init) ?? "none")")
        return ready
    }

    private static func diagnosticPath(_ path: String) -> String {
        // Never expose book IDs, hashes, queries, website response bodies or credentials.
        if ["/eapi/book/most-popular", "/eapi/book/search", "/eapi/user/book/recommended", "/eapi/user/profile"].contains(path) { return path }
        if path.hasPrefix("/s/") { return "/s/ (website search)" }
        return "/eapi/book/request"
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { decisionHandler(.cancel); return }
        if held, action.targetFrame?.isMainFrame != false { decisionHandler(.cancel); return }
        if url.absoluteString == "about:blank" || contains(url) || (action.targetFrame?.isMainFrame == false && url.scheme == "https" && url.user == nil && url.password == nil) {
            if action.targetFrame?.isMainFrame != false { redirectedFrom = asked; asked = url }
            decisionHandler(.allow)
        } else {
            let host = url.host ?? "another website"
            log.note("load of another website refused · \(host)")
            notice = action.navigationType == .linkActivated
                ? "This link opens another website (\(host)). Leaf only opens the address set in Connection."
                : "The website sent Leaf to \(host). If that is its new address, set it in Connection."
            stateChanged?(false, notice)
            decisionHandler(.cancel)
        }
    }
    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if response.isForMainFrame {
            mainFrameStatus = (response.response as? HTTPURLResponse)?.statusCode
            if !neutralDocument { log.note("answer \(mainFrameStatus.map(String.init) ?? "without a status")\(response.canShowMIMEType ? "" : " · a kind of file the page cannot show") · \(ZLibraryWebsiteLog.answer(response.response))") }
        }
        if response.isForMainFrame, presented, !neutralDocument, mainFrameStatus == 429, canStartAfresh {
            // Not shown: the website is asked again without what it left in Leaf's browser.
            decisionHandler(.cancel)
            stateChanged?(false, nil)
            Task { [weak self] in
                guard let self else { return }
                if await self.startAfresh(), self.presented { self.loadWebsite(nil) }
                else if self.presented { self.notice = Self.limitNotice; self.stateChanged?(false, self.notice) }
            }
            return
        }
        if response.isForMainFrame, !response.canShowMIMEType, !neutralDocument {
            // WebKit reports the refusal as a cancelled load, which says nothing by itself.
            // A limit of the website's front server comes as a bare answer, not as a page.
            notice = mainFrameStatus == 429 ? Self.limitNotice
                : "The website answered with a file instead of a page\(mainFrameStatus.map { " (HTTP \($0))" } ?? ""). Tap Reload to try again."
            stateChanged?(false, notice)
        }
        // What WebKit decides when it is not asked.
        decisionHandler(response.canShowMIMEType ? .allow : .cancel)
    }
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        ready = false; navigationFailed = false; committed = false; mainFrameStatus = nil
        navigationStarted = .now
        guard presented else { return }
        // The reader followed a link on a page that was ready: a new wait.
        if waitStarted == nil { startWait() }
        waitLoads += 1
        log.note("load \(waitLoads) started")
        if waitLoads > Self.loadLimit, !held {
            // The access check reloads its page once. A page that keeps doing so would go on
            // for ever, using the battery, and never show the website.
            held = true; webView.stopLoading()
            notice = "The website kept reloading without opening, so Leaf stopped it. Tap Reload to try again. \(waitDetails())"
            log.note("stopped a page that kept reloading")
        }
        stateChanged?(false, notice)
    }
    static let limitNotice = "Z-Library is limiting requests from Leaf’s browser (HTTP 429), also after Leaf dropped what the website had left in it. Wait a few minutes, then tap Reload. Website log has a test that shows what the limit is tied to."
    func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
        guard presented else { return }
        // Never the address itself: its path or query may name the reader.
        let same = redirectedFrom.map { $0.absoluteString == asked?.absoluteString } ?? false
        log.note("redirected · \(same ? "to the same address" : "to another address on the website")")
    }
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        committed = true
        if !neutralDocument, let url = webView.url, contains(url) { websitePage = url }
        if presented { log.note("page shown") }
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // A page from somewhere else is not the website: the wait goes on and speaks up in time.
        guard let url = webView.url, contains(url) else { if presented { log.note("load finished somewhere else") }; return }
        if presented { log.note("load finished") }
        // The provider's access check first answers with this status and a page whose script
        // works out a cookie and then reloads. That page is not the website yet.
        if !neutralDocument, mainFrameStatus == 503 { return }
        stallWatch?.cancel(); waitStarted = nil
        ready = true; navigationFailed = false
        notice = switch neutralDocument ? nil : mainFrameStatus {
        // The provider's access check answers a refused connection with this status and a page saying so.
        case 517: "The website’s access check refused this connection. Switch between Wi-Fi and mobile data, or turn off a VPN, then tap Reload."
        case 429: Self.limitNotice
        case let status? where status >= 500: "The website answered with an error (HTTP \(status)). Tap Reload to try again."
        default: nil
        }
        // A visit that got through: the next request may try the access check again.
        if !neutralDocument, (mainFrameStatus ?? 200) < 400 { checkFailedAt = nil }
        stateChanged?(true, notice)
        webView.evaluateJavaScript("navigator.userAgent") { [weak self] value, _ in
            Task { @MainActor in await self?.contextChanged?(value as? String) }
        }
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed(error) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(error) }
    private func failed(_ error: Error) {
        let error = error as NSError
        // Usually a newer load took its place. If none did, the wait says so when it runs out.
        guard error.code != NSURLErrorCancelled else { if presented { log.note("load cancelled") }; return }
        if presented { log.note("load failed · \(error.domain) \(error.code)") }
        lastFailure = error.domain == NSURLErrorDomain ? error.code : nil
        stallWatch?.cancel(); waitStarted = nil
        ready = false; navigationFailed = true
        // A load Leaf refused has already said why.
        if error.domain == "WebKitErrorDomain", error.code == 102 { return }
        if lastFailure == NSURLErrorHTTPTooManyRedirects, !neutralDocument {
            guard presented else { return }   // a request's own website load starts clean itself
            stateChanged?(false, nil)
            Task { [weak self] in
                guard let self else { return }
                if await self.startClean(), self.presented {
                    self.loadWebsite(nil)
                } else if self.presented {
                    self.notice = "The website keeps sending Leaf round in circles (too many redirects), also without the cookies Leaf had kept. Tap Reload to try again. If it stays this way, send the website log."
                    self.stateChanged?(false, self.notice)
                }
            }
            return
        }
        var reason = error.localizedDescription
        if let last = reason.last, !".!?。".contains(last) { reason += "." }
        notice = "The website could not be loaded. \(reason) Tap Reload to try again."
        stateChanged?(false, notice)
    }
    // iOS ends the page's process when it wants its memory back, usually while Leaf is in the
    // background, and WebKit can end it too. WebKit then leaves the view blank: it loads
    // nothing again by itself once an app handles this call.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { pageProcessEnded(reason: nil) }
    // WebKit's own, unpublished form of the call above. When a delegate has it, WebKit calls
    // it instead and says why the process ended, which is the only clue there is on a phone.
    @objc(_webView:webContentProcessDidTerminateWithReason:)
    func webView(_ webView: WKWebView, pageProcessEndedWith reason: Int) { pageProcessEnded(reason: reason) }
    /// Fixed words and numbers only: nothing from the website or the account.
    private func processEndDetails(_ reason: Int?) -> String {
        let cause = switch reason {
        case 0: "page used too much memory"
        case 1: "page used too much processor time"
        case 2: "page closed on request"
        case 3: "page ended by iOS or crashed"
        default: "cause not reported"
        }
        let after = navigationStarted.map { " · \(Int((ContinuousClock.now - $0) / .seconds(1))) s after its load started" } ?? ""
        let front = UIApplication.shared.applicationState == .background ? "Leaf in the background" : "Leaf in front"
        return "Details: \(cause)\(after) · \(committed ? "page shown" : "page not shown yet") · \(front)."
    }
    private func pageProcessEnded(reason: Int?) {
        let details = processEndDetails(reason)
        log.note("page process ended · \(details)")
        stallWatch?.cancel(); waitStarted = nil
        ready = false; navigationFailed = true; committed = false
        // Nothing is left of the page: a hidden request loads its own again, the sheet the website.
        neutralDocument = true
        guard presented else { return }
        let now = ContinuousClock.now
        let again = lastProcessEnd.map { now - $0 < Self.processEndWindow } ?? false
        lastProcessEnd = now
        if again {
            // Not a third time by itself: a page that ends its process on every load would loop.
            websitePage = nil
            notice = "The website closed twice in a row. Tap Reload to start it again. \(details)"
            stateChanged?(false, notice)
        } else {
            stateChanged?(false, "The website closed unexpectedly. Loading it again… \(details)")
            if UIApplication.shared.applicationState == .background { reloadWhenActive = true } else { loadWebsite(websitePage) }
        }
    }
    @objc private func becameActive() {
        if presented { log.note("Leaf in front") }
        if reloadWhenActive {
            reloadWhenActive = false
            if presented { loadWebsite(websitePage) }
        } else if presented, waitStarted != nil, !ready {
            // The time Leaf spent in the background is not the website's.
            waitStarted = .now; watchWait()
        }
    }
    @objc private func wentToBackground() {
        if presented { log.note("Leaf in the background") }
    }

    private var canStartAfresh: Bool { afreshAt.map { ContinuousClock.now - $0 >= Self.cleanPause } ?? true }
    /// Drops what the website left in Leaf's browser, and the saved copy of it. The account's
    /// two cookies stay, so the reader stays signed in. False when this was done a short
    /// while ago or when there is nothing to drop: the limit is then not about that.
    private func startAfresh() async -> Bool {
        guard canStartAfresh else { log.note("HTTP 429 again after starting afresh"); return false }
        let store = webView.configuration.websiteDataStore.httpCookieStore
        let left = await websiteCookies().filter { !Self.accountCookies.contains($0.name) }
        guard canStartAfresh else { return false }
        guard !left.isEmpty else { log.note("HTTP 429 · Leaf’s browser holds nothing of the website but the account’s cookies"); return false }
        afreshAt = .now
        log.note("HTTP 429 · starting afresh · dropped what the website left in Leaf’s browser: \(Self.cookieSummary(left)) · the account’s cookies stay")
        for cookie in left { await store.deleteCookie(cookie) }
        await websiteReset?()
        return true
    }
    private func startClean() async -> Bool {
        if let cleanedAt, ContinuousClock.now - cleanedAt < Self.cleanPause { log.note("redirect loop again after a clean start"); return false }
        cleanedAt = .now
        let store = webView.configuration.websiteDataStore.httpCookieStore
        let host = origin.host ?? ""
        let cookies = await store.allCookies().filter { $0.hostDomain == host || host.hasSuffix("." + $0.hostDomain) }
        log.note("redirect loop · starting clean · cookies Leaf held for the website: \(Self.cookieSummary(cookies))")
        for cookie in cookies { await store.deleteCookie(cookie) }
        await websiteReset?()
        return true
    }
    /// Names and kinds only, never a value. Site-chosen names are cut down to plain characters.
    static func cookieSummary(_ cookies: [HTTPCookie]) -> String {
        if cookies.isEmpty { return "none" }
        let rows = cookies.map { cookie -> String in
            let name = String(cookie.name.filter { $0.isASCII && ($0.isLetter || $0.isNumber || "_-.".contains($0)) }.prefix(32))
            let kinds = [cookie.domain.hasPrefix(".") ? "all hosts" : "this host", cookie.expiresDate == nil ? "session" : "kept", cookie.isSecure ? "secure" : nil].compactMap { $0 }
            return "\(name) (\(kinds.joined(separator: ", ")))"
        }.sorted()
        return rows.prefix(40).joined(separator: "; ") + (rows.count > 40 ? "; and \(rows.count - 40) more" : "")
    }

    private func startWait() {
        waitStarted = .now; waitLoads = 0; notice = nil
        watchWait()
    }
    /// Fixed words and numbers only: nothing from the website or the account.
    private func waitDetails() -> String {
        let waited = waitStarted.map { Int((ContinuousClock.now - $0) / .seconds(1)) } ?? 0
        return "Details: \(waitLoads) \(waitLoads == 1 ? "load" : "loads") in \(waited) s · last answer \(mainFrameStatus.map(String.init) ?? "none") · \(committed ? "page shown" : "page not shown yet")."
    }
    // Speaks up when the wait has lasted too long, whatever WebKit did or did not report in
    // the meantime: a load that never started, one that was cancelled with nothing after it,
    // a page that finished somewhere else, an access check that keeps starting over.
    private func watchWait() {
        stallWatch?.cancel()
        guard presented, let began = waitStarted else { return }
        stallWatch = Task { [weak self, stallAfter] in
            try? await Task.sleep(until: began + stallAfter, clock: .continuous)
            guard !Task.isCancelled, let self, self.presented, self.waitStarted == began, !self.ready, !self.navigationFailed, !self.held else { return }
            let shown = self.committed && !self.neutralDocument && (self.webView.url.map(self.contains) ?? false)
            if shown, self.webView.isLoading, (self.mainFrameStatus ?? 200) < 400 {
                // The page is on screen and only something on it is still loading: signing in
                // and Check connection do not have to wait for that.
                self.waitStarted = nil
                self.ready = true; self.stateChanged?(true, nil)
                self.log.note("page taken as ready while something on it still loads")
                return
            }
            let details = self.waitDetails()
            self.notice = self.mainFrameStatus == 503
                ? "The website’s access check is not finishing in Leaf. Tap Reload to try it again. \(details)"
                : "The website is taking a long time to answer. Keep waiting, or tap Reload. \(details)"
            self.log.note("waited too long · \(details)")
            self.stateChanged?(false, self.notice)
        }
    }

    private static let fetchScript = """
    const controller = new AbortController();
    globalThis.leafCatalogRequests ??= new Map();
    globalThis.leafCatalogRequests.set(id, controller);
    const timer = setTimeout(() => controller.abort(), 30000);
    try {
        const response = await fetch(target, {method, headers, body: method === 'POST' ? body : undefined,
            credentials: 'same-origin', mode: 'same-origin', redirect: 'manual', cache: 'no-store', signal: controller.signal});
        if (response.type === 'opaqueredirect' || response.status === 0) return {kind: 'redirect'};
        const answered = {};
        if (response.status >= 400) for (const [name, value] of response.headers) answered[name] = String(value).slice(0, 80);
        const metadata = {status: response.status, contentType: response.headers.get('Content-Type') || '',
            retryAfter: response.headers.get('Retry-After') || '', headers: answered};
        const tooLarge = () => ({...metadata, kind: response.status === 429 ? 'response' : 'size', text: ''});
        if (Number(response.headers.get('Content-Length')) > 2097152) { await response.body?.cancel(); return tooLarge(); }
        const reader = response.body?.getReader(), decoder = new TextDecoder();
        let size = 0, text = '';
        if (reader) {
            while (true) {
                const {done, value} = await reader.read();
                if (done) break;
                size += value.byteLength;
                if (size > 2097152) { await reader.cancel(); return tooLarge(); }
                text += decoder.decode(value, {stream: true});
            }
            text += decoder.decode();
        }
        return {...metadata, kind: 'response', text};
    } catch (error) {
        return controller.signal.aborted ? {kind: 'timeout'} : {kind: 'network', error: String(error?.name || 'Error').slice(0, 40), online: navigator.onLine};
    }
    finally { clearTimeout(timer); globalThis.leafCatalogRequests.delete(id); }
    """
}
