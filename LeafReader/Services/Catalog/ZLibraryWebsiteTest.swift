import Foundation
import WebKit

/// Loads the website's front page a few different ways and writes what each got into the
/// website log. A limit (HTTP 429) or a refusal is tied to something a browser sends: the
/// account's cookies, what else the website left in Leaf's browser, the browser's name, or
/// nothing but the connection it comes from. Each way changes one of them.
/// It finds out; it repairs nothing.
@MainActor final class ZLibraryWebsiteTest: ObservableObject {
    static let shared = ZLibraryWebsiteTest()

    enum Outcome: Equatable {
        case gotIn, limited, refused(Int), failed(String), noAnswer(Int?)
        var words: String {
            switch self {
            case .gotIn: "got in"
            case .limited: "limited, HTTP 429"
            case .refused(let status): "refused, HTTP \(status)"
            case .failed(let reason): "failed, \(reason)"
            case .noAnswer(let status): status == 503 ? "the access check did not finish" : "no answer in time"
            }
        }
    }

    @Published private(set) var running = false
    /// What the last run made of its results.
    @Published private(set) var reading: String?
    private var lastRun: ContinuousClock.Instant?
    /// Each run is some ten requests to a website that may be counting them.
    static let pause: Duration = .seconds(60)
    var probeTimeout: Duration = .seconds(20)
    /// Between two ways, so that the test itself is not a burst.
    var gap: Duration = .seconds(1)

    func run(origin: URL, own: WKWebsiteDataStore, log: ZLibraryWebsiteLog) async {
        guard !running else { return }
        if let lastRun, ContinuousClock.now - lastRun < Self.pause {
            reading = "The last test was less than a minute ago. Its results are in the log."
            return
        }
        running = true; reading = nil
        defer { running = false; lastRun = .now }
        #if DEBUG
        if UITesting.testID != nil {
            // UI tests never reach a real website.
            log.note("test started · fixture, nothing is loaded")
            reading = "Reading: fixture. Nothing was loaded."
            log.note("test finished · \(reading ?? "")")
            return
        }
        #endif
        let host = origin.host ?? ""
        let held = await own.httpCookieStore.allCookies().filter { $0.hostDomain == host || host.hasSuffix("." + $0.hostDomain) }
        let account = held.filter { ["remix_userid", "remix_userkey"].contains($0.name) }
        let name = await ZLibraryWebsiteLog.browserName()
        log.note("test started · the front page, up to four ways · connection \(log.network) · Leaf’s browser holds: \(ZLibraryBrowserSession.cookieSummary(held))")
        log.note("test · Leaf’s browser gives the name: \(ZLibraryWebsiteLog.plain(name, limit: 200))")

        let new = await probe(1, "a new browser without cookies", origin: origin, store: .nonPersistent(), log: log)
        var withAccount: Outcome?
        if account.count == 2 {
            withAccount = await probe(2, "a new browser with only the account’s two cookies", origin: origin, store: .nonPersistent(), cookies: account, log: log)
        } else {
            log.note("test 2 skipped · Leaf’s browser does not hold the account’s two cookies")
        }
        let mine = await probe(3, "Leaf’s own browser as it is", origin: origin, store: own, log: log)
        var safari: Outcome?
        if new != .gotIn, mine != .gotIn {
            safari = await probe(4, "a new browser without cookies, under Safari’s name", origin: origin, store: .nonPersistent(),
                                 userAgent: Self.safariName(from: name), log: log)
        } else {
            log.note("test 4 skipped · Leaf’s name was not what kept a browser out")
        }
        reading = Self.reading(new: new, account: withAccount, own: mine, safari: safari)
        log.note("test finished · \(reading ?? "")")
    }

    private func probe(_ number: Int, _ way: String, origin: URL, store: WKWebsiteDataStore, cookies: [HTTPCookie] = [],
                       userAgent: String? = nil, log: ZLibraryWebsiteLog) async -> Outcome {
        if number > 1 { try? await Task.sleep(for: gap) }
        for cookie in cookies { await store.httpCookieStore.setCookie(cookie) }
        let began = ContinuousClock.now
        let probe = ZLibraryWebsiteProbe(origin: origin, store: store, userAgent: userAgent)
        let outcome = await probe.run(timeout: probeTimeout)
        let seconds = String(format: "%.1f", Double((ContinuousClock.now - began) / .milliseconds(1)) / 1000)
        let redirects = probe.redirects == 0 ? "no redirect"
            : "\(probe.redirects) \(probe.redirects == 1 ? "redirect" : "redirects"), \(probe.elsewhere == 0 ? "to the same address" : "\(probe.elsewhere) to another address on the website")"
        log.note("test \(number) · \(way) · \(outcome.words) · answers: \(probe.answers.isEmpty ? "none" : probe.answers.map(String.init).joined(separator: ", ")) · \(redirects) · \(seconds) s\(probe.last.map { " · last answer: \($0)" } ?? "")")
        return outcome
    }

    /// What the results say the website's refusal is tied to, in a sentence.
    static func reading(new: Outcome, account: Outcome?, own: Outcome, safari: Outcome?) -> String {
        if own == .gotIn {
            let others = [new, account].compactMap { $0 }.filter { $0 != .gotIn }
            return "Reading: Leaf’s own browser got in, so nothing is keeping it out at this moment."
                + (others.isEmpty ? "" : " Another way did not (\(others[0].words)): see the lines above.")
        }
        if new == .gotIn {
            if let account, account != .gotIn {
                return "Reading: tied to the account. A new browser gets in; with nothing but the account’s two cookies it is kept out (\(account.words)), as Leaf’s own browser is (\(own.words))."
            }
            if account == .gotIn {
                return "Reading: tied to what the website left in Leaf’s browser, not to the account. A new browser gets in, also with the account’s cookies; Leaf’s own browser is kept out (\(own.words))."
            }
            return "Reading: tied to what Leaf’s browser holds. A new browser gets in; Leaf’s own is kept out (\(own.words)). It holds no account cookies to test by themselves."
        }
        if safari == .gotIn {
            return "Reading: tied to the name Leaf’s browser gives. A new browser without cookies is kept out under Leaf’s name (\(new.words)) and gets in under Safari’s."
        }
        return "Reading: not tied to what Leaf’s browser holds or to its name. A new browser without cookies is kept out too (\(new.words))\(safari.map { ", also under Safari’s name (\($0.words))" } ?? "")."
    }

    /// The name Safari gives on the same iPhone: Leaf's own with Safari's two words added.
    static func safariName(from name: String) -> String {
        guard !name.isEmpty, !name.contains("Safari/") else { return name }
        var version = "18.0"
        if let range = name.range(of: #"OS (\d+)_(\d+)"#, options: .regularExpression) {
            version = name[range].dropFirst(3).replacingOccurrences(of: "_", with: ".")
        }
        let named = name.contains(" Mobile/") ? name.replacingOccurrences(of: " Mobile/", with: " Version/\(version) Mobile/") : name + " Version/\(version)"
        return named + " Safari/604.1"
    }
}

/// One load of the front page in a browser of its own. It follows the access check (a page
/// with status 503 that works out a cookie and reloads) and stops at the first other answer
/// without showing it, so that nothing of the page itself is requested.
@MainActor final class ZLibraryWebsiteProbe: NSObject, WKNavigationDelegate {
    private let origin: URL
    private let webView: WKWebView
    private(set) var answers: [Int] = []
    private(set) var redirects = 0
    /// Redirects that led to another address than the one asked for.
    private(set) var elsewhere = 0
    private(set) var last: String?
    private var asked: URL?
    private var redirectedFrom: URL?
    private var checks = 0
    private var finish: ((ZLibraryWebsiteTest.Outcome) -> Void)?

    init(origin: URL, store: WKWebsiteDataStore, userAgent: String?) {
        self.origin = origin
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = store
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        if let userAgent, !userAgent.isEmpty { webView.customUserAgent = userAgent }
        webView.navigationDelegate = self
    }

    func run(timeout: Duration) async -> ZLibraryWebsiteTest.Outcome {
        await withCheckedContinuation { continuation in
            var done = false
            finish = { [weak self] outcome in
                guard !done else { return }
                done = true
                self?.webView.navigationDelegate = nil; self?.webView.stopLoading()
                continuation.resume(returning: outcome)
            }
            webView.load(URLRequest(url: origin, cachePolicy: .reloadIgnoringLocalCacheData))
            Task { [weak self] in
                try? await Task.sleep(for: timeout)
                self?.finish?(.noAnswer(self?.answers.last))
            }
        }
    }

    private func same(_ url: URL) -> Bool { url.scheme == origin.scheme && url.host == origin.host && url.port == origin.port }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { decisionHandler(.cancel); return }
        guard action.targetFrame?.isMainFrame != false else { decisionHandler(url.scheme == "https" || same(url) ? .allow : .cancel); return }
        if same(url) || url.absoluteString == "about:blank" {
            redirectedFrom = asked; asked = url
            decisionHandler(.allow)
        } else {
            decisionHandler(.cancel)
            finish?(.failed("sent to another website, \(ZLibraryWebsiteLog.plain(url.host ?? "not named", limit: 60))"))
        }
    }
    func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
        redirects += 1
        if redirectedFrom?.absoluteString != asked?.absoluteString { elsewhere += 1 }
    }
    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        guard response.isForMainFrame else { decisionHandler(.allow); return }
        let status = (response.response as? HTTPURLResponse)?.statusCode
        if let status { answers.append(status) }
        last = ZLibraryWebsiteLog.answer(response.response) + (response.canShowMIMEType ? "" : " · a kind of file a page cannot show")
        if status == 503, response.canShowMIMEType, checks < 3 {
            // The access check's page: it has to run to get any further.
            checks += 1
            decisionHandler(.allow); return
        }
        decisionHandler(.cancel)
        switch status {
        case let status? where (200..<400).contains(status): finish?(.gotIn)
        case 429: finish?(.limited)
        case let status?: finish?(.refused(status))
        default: finish?(.failed("an answer without a status"))
        }
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed(error) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(error) }
    private func failed(_ error: Error) {
        let error = error as NSError
        // A load this probe stopped itself, or one the page replaced with its reload.
        if error.code == NSURLErrorCancelled || (error.domain == "WebKitErrorDomain" && error.code == 102) { return }
        finish?(.failed("\(ZLibraryWebsiteLog.plain(error.domain, limit: 40)) \(error.code)"))
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { finish?(.failed("the page’s process ended")) }
}
