import XCTest
import Security
import CryptoKit
@testable import LeafReader

private final class ChatGPTTestCredentials: ChatCredentialStore {
    var values: [String: String] = [:]
    var failing = false
    func read(account: String) throws -> String? { values[account] }
    func write(_ key: String?, account: String) throws {
        if failing { throw ChatGPTError.storage }
        values[account] = key
    }
}
private final class ChatGPTTestHTTP: ChatGPTHTTPClient {
    var requests: [URLRequest] = []
    var handler: ((URLRequest) async throws -> (Int, Data))!
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        let (status, data) = try await handler(request)
        return (data, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!)
    }
}
private struct ChatGPTTestStream: ChatTransport {
    let status: Int
    let lines: [String]
    var contentType: String? = "text/event-stream"
    func open(_ request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, Error>) {
        (HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: contentType.map { ["Content-Type": $0] } ?? [:])!,
         AsyncThrowingStream { continuation in lines.forEach { continuation.yield($0) }; continuation.finish() })
    }
}

// Reproduces the on-device Responses reply: HTTP 200 without Content-Type.
private final class HeaderlessResponsesURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/2", headerFields: [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let body = [
            ": keepalive", "", "event: response.output_text.delta",
            #"data: {"type":"response.output_text.delta","delta":"你好"}"#, "",
            "event: response.completed", #"data: {"type":"response.completed"}"#, "", ""
        ].joined(separator: "\r\n")
        for byte in body.utf8 { client?.urlProtocol(self, didLoad: Data([byte])) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { }
}

/// Serves one Responses stream whose picture event is far larger than the old
/// 256 KB event limit, in network-sized chunks.
private final class LargePictureResponsesURLProtocol: URLProtocol {
    static var body = Data()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/2",
            headerFields: ["Content-Type": "text/event-stream"])!, cacheStoragePolicy: .notAllowed)
        var offset = 0
        while offset < Self.body.count {
            let end = min(Self.body.count, offset + 65536)
            client?.urlProtocol(self, didLoad: Self.body.subdata(in: offset..<end)); offset = end
        }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { }
}

/// Answers each request with the next canned reply and keeps every request body.
private final class SequencedResponsesStream: ChatTransport {
    var replies: [(status: Int, lines: [String])]
    var bodies: [[String: Any]] = []
    init(_ replies: [(status: Int, lines: [String])]) { self.replies = replies }
    func open(_ request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, Error>) {
        bodies.append((try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any] ?? [:])
        let reply = replies.removeFirst()
        return (HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: nil, headerFields: ["Content-Type": "text/event-stream"])!,
                AsyncThrowingStream { continuation in reply.lines.forEach { continuation.yield($0) }; continuation.finish() })
    }
}

@MainActor private final class ChatGPTTestBrowser: ChatGPTAuthorizing {
    var started = false
    var cancelCount = 0
    var handler: () async throws -> (ChatGPTOAuthAttempt, URL) = { throw ChatGPTError.cancelled }
    func authorize(hostID: String, registration: ChatGPTAccount?, reconsent: Bool) async throws -> (ChatGPTOAuthAttempt, URL) {
        started = true
        return try await handler()
    }
    func cancel() { cancelCount += 1 }
}

private final class ChatGPTTestSigner {
    let key: SecKey
    let jwks: [String: Any]
    init() throws {
        key = try XCTUnwrap(SecKeyCreateRandomKey([kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048] as CFDictionary, nil))
        let publicKey = try XCTUnwrap(SecKeyCopyPublicKey(key))
        let bytes = [UInt8](try XCTUnwrap(SecKeyCopyExternalRepresentation(publicKey, nil)) as Data)
        var index = 0
        func read() throws -> [UInt8] {
            index += 1 // tag
            var length = Int(bytes[index]); index += 1
            if length & 0x80 != 0 {
                let count = length & 0x7f; length = 0
                for _ in 0..<count { length = (length << 8) | Int(bytes[index]); index += 1 }
            }
            let value = Array(bytes[index..<index + length]); index += length
            return value
        }
        // Skip the outer SEQUENCE header, keeping its contents for INTEGER reads.
        index = 1
        let outer = Int(bytes[index]); index += 1
        if outer & 0x80 != 0 { index += outer & 0x7f }
        var n = try read(); while n.count > 1 && n.first == 0 { n.removeFirst() }
        let e = try read()
        jwks = ["keys": [["kid": "test-key", "kty": "RSA", "alg": "RS256", "use": "sig", "n": Data(n).oauthBase64, "e": Data(e).oauthBase64]]]
    }
    func token(clientID: String = "test-client", nonce: String? = "test-nonce", subject: String = "subject-a", changes: [String: Any] = [:], algorithm: String = "RS256") throws -> String {
        var claims: [String: Any] = ["iss": ChatGPTEndpoints.issuer, "aud": clientID, "sub": subject, "email": "reader@example.test",
                                     "exp": Date().addingTimeInterval(3600).timeIntervalSince1970, "iat": Date().timeIntervalSince1970]
        if let nonce { claims["nonce"] = nonce }
        changes.forEach { claims[$0.key] = $0.value }
        let header = try JSONSerialization.data(withJSONObject: ["kid": "test-key", "alg": algorithm]).oauthBase64
        let body = try JSONSerialization.data(withJSONObject: claims).oauthBase64
        let signed = header + "." + body
        let signature = try XCTUnwrap(SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA256, Data(signed.utf8) as CFData, nil)) as Data
        return signed + "." + signature.oauthBase64
    }
}

@MainActor
final class ChatGPTTests: XCTestCase {
    private func json(_ object: Any) throws -> Data { try JSONSerialization.data(withJSONObject: object) }
    private func fields(_ request: URLRequest) -> [String: String] {
        let parts = URLComponents(string: "https://test.invalid/?" + String(decoding: request.httpBody ?? Data(), as: UTF8.self))!
        return Dictionary(uniqueKeysWithValues: (parts.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    }
    private func account(_ client: String = "test-client", expiry: Date = Date().addingTimeInterval(3600), scopes: [String] = ["chatgpt.tokens.use.direct"]) -> ChatGPTAccount {
        ChatGPTAccount(clientID: client, subject: "subject-a", email: "reader@example.test",
                       tokens: ChatGPTTokens(accessToken: "access-\(client)", refreshToken: "refresh-\(client)", idToken: "test-id",
                                             scopes: scopes, expiresAt: expiry))
    }
    private func store(http: ChatGPTTestHTTP = ChatGPTTestHTTP(), credentials: ChatGPTTestCredentials = ChatGPTTestCredentials(), browser: (any ChatGPTAuthorizing)? = nil) -> (ChatGPTAccountStore, UserDefaults) {
        let suite = "ChatGPTOAuthTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return (ChatGPTAccountStore(defaults: defaults, credentials: credentials, client: ChatGPTOAuthClient(http: http), browser: browser), defaults)
    }
    private func callback(_ attempt: ChatGPTOAuthAttempt, state: String? = nil, client: String = "test-client", error: String? = nil) -> URL {
        var parts = URLComponents(url: attempt.redirectURI, resolvingAgainstBaseURL: false)!
        parts.queryItems = [URLQueryItem(name: "state", value: state ?? attempt.state), URLQueryItem(name: "code", value: "one-time-code"), URLQueryItem(name: "client_id", value: client)]
        if let error { parts.queryItems?.append(URLQueryItem(name: "error", value: error)) }
        return parts.url!
    }
    private func attempt(registration: ChatGPTAccount? = nil) throws -> ChatGPTOAuthAttempt {
        try ChatGPTOAuthAttempt(redirectURI: URL(string: "http://127.0.0.1:1455/auth/callback")!, hostID: "urn:uuid:\(UUID())", registration: registration)
    }

    func testAuthorizationUsesFreshPKCEStateAndNonceWithoutClientSecret() throws {
        let first = try attempt(), second = try attempt()
        XCTAssertNotEqual(first.state, second.state); XCTAssertNotEqual(first.nonce, second.nonce); XCTAssertNotEqual(first.verifier, second.verifier)
        XCTAssertEqual(first.verifier.count, 43)
        XCTAssertEqual(first.challenge, Data(SHA256.hash(data: Data(first.verifier.utf8))).oauthBase64)
        let items = URLComponents(url: first.authorizationURL(), resolvingAgainstBaseURL: false)!.queryItems!
        let fields = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value!) })
        XCTAssertEqual(fields["client_id"], "dynamic_agent_client"); XCTAssertEqual(fields["agent_name_hint"], "Leaf")
        XCTAssertEqual(fields["code_challenge_method"], "S256"); XCTAssertEqual(fields["resource"], "https://api.openai.com/v1")
        XCTAssertTrue(fields["scope"]!.contains("chatgpt.tokens.use.direct")); XCTAssertNil(fields["client_secret"])
        XCTAssertNil(fields["prompt"])
    }
    func testReturningSignInReusesRegistrationAndExplicitReconsent() throws {
        let attempt = try attempt(registration: account())
        let items = URLComponents(url: attempt.authorizationURL(reconsent: true), resolvingAgainstBaseURL: false)!.queryItems!
        let fields = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value!) })
        XCTAssertEqual(fields["client_id"], "test-client"); XCTAssertNil(fields["agent_name_hint"])
        XCTAssertEqual(fields["id_token_hint"], "test-id"); XCTAssertEqual(fields["prompt"], "consent")
    }
    func testCallbackRejectsWrongStateDestinationDuplicateParametersAndClient() throws {
        let attempt = try attempt(registration: account())
        XCTAssertEqual(try attempt.callback(callback(attempt)).clientID, "test-client")
        XCTAssertThrowsError(try attempt.callback(callback(attempt, state: "wrong")))
        XCTAssertThrowsError(try attempt.callback(callback(attempt, client: "another-client")))
        XCTAssertThrowsError(try attempt.callback(callback(attempt, client: "dynamic_agent_client")))
        XCTAssertThrowsError(try attempt.callback(callback(attempt, error: "access_denied")))
        let valid = callback(attempt).absoluteString
        for invalid in [valid.replacingOccurrences(of: "127.0.0.1", with: "localhost"), valid.replacingOccurrences(of: ":1455", with: ":1456"), valid + "&state=duplicate", valid.replacingOccurrences(of: "/auth/callback", with: "/other")] {
            XCTAssertThrowsError(try attempt.callback(URL(string: invalid)!))
        }
    }
    func testSignedIdentityValidatesIssuerAudienceNonceAndSignature() throws {
        let signer = try ChatGPTTestSigner()
        let token = try signer.token()
        let identity = try ChatGPTIdentityValidator.validate(token, jwks: signer.jwks, clientID: "test-client", nonce: "test-nonce")
        XCTAssertEqual(identity.subject, "subject-a"); XCTAssertEqual(identity.email, "reader@example.test")
        let payload = token.split(separator: ".").map(String.init)
        let tampered = payload[0] + "." + (try json(["iss": ChatGPTEndpoints.issuer, "sub": "attacker"])).oauthBase64 + "." + payload[2]
        XCTAssertThrowsError(try ChatGPTIdentityValidator.validate(tampered, jwks: signer.jwks, clientID: "test-client", nonce: "test-nonce"))
        let badClaims: [[String: Any]] = [["iss": "https://evil.example"], ["aud": "another-client"], ["nonce": "wrong"], ["exp": 1], ["nbf": Date().addingTimeInterval(600).timeIntervalSince1970], ["aud": ["test-client", "other"], "azp": "other"]]
        for changes in badClaims {
            let token = try signer.token(changes: changes)
            XCTAssertThrowsError(try ChatGPTIdentityValidator.validate(token, jwks: signer.jwks, clientID: "test-client", nonce: "test-nonce"))
        }
        XCTAssertThrowsError(try ChatGPTIdentityValidator.validate(signer.token(algorithm: "none"), jwks: signer.jwks, clientID: "test-client", nonce: "test-nonce"))
    }
    func testAuthorizationCodeExchangeVerifiesIdentityAndScopes() async throws {
        let signer = try ChatGPTTestSigner(), http = ChatGPTTestHTTP(), attempt = try attempt()
        http.handler = { request in
            if request.url == ChatGPTEndpoints.jwks { return (200, try self.json(signer.jwks)) }
            XCTAssertEqual(request.url, ChatGPTEndpoints.token)
            let fields = self.fields(request)
            XCTAssertEqual(fields["client_id"], "test-client"); XCTAssertEqual(fields["code_verifier"], attempt.verifier)
            XCTAssertEqual(fields["redirect_uri"], attempt.redirectURI.absoluteString)
            XCTAssertEqual(fields["grant_type"], "authorization_code"); XCTAssertNil(fields["client_secret"])
            return (200, try self.json(["access_token": "access", "refresh_token": "refresh", "id_token": signer.token(nonce: attempt.nonce),
                                       "token_type": "Bearer", "expires_in": 3600, "scope": ChatGPTEndpoints.scopes]))
        }
        let result = try await ChatGPTOAuthClient(http: http).exchange(attempt, callback: callback(attempt))
        XCTAssertTrue(result.canUsePlan); XCTAssertEqual(result.clientID, "test-client")
        XCTAssertEqual(result.tokens?.refreshToken, "refresh"); XCTAssertEqual(http.requests.count, 2)
    }
    func testWrongAccountDuringReauthorizationCannotReplaceIdentity() async throws {
        let signer = try ChatGPTTestSigner(), http = ChatGPTTestHTTP(), attempt = try attempt(registration: account())
        http.handler = { request in
            if request.url == ChatGPTEndpoints.jwks { return (200, try self.json(signer.jwks)) }
            return (200, try self.json(["access_token": "access", "refresh_token": "refresh", "id_token": signer.token(nonce: attempt.nonce, subject: "different-subject"),
                                       "token_type": "Bearer", "expires_in": 3600, "scope": ChatGPTEndpoints.scopes]))
        }
        do { _ = try await ChatGPTOAuthClient(http: http).exchange(attempt, callback: callback(attempt)); XCTFail("Must reject account substitution") }
        catch { XCTAssertTrue(error is ChatGPTError) }
    }
    func testRefreshRotatesCredentialsAndIsCoalesced() async throws {
        let http = ChatGPTTestHTTP(); let (store, _) = store(http: http)
        try store.accept(account(expiry: Date().addingTimeInterval(-1)))
        http.handler = { request in
            XCTAssertEqual(self.fields(request)["client_id"], "test-client")
            XCTAssertEqual(self.fields(request)["refresh_token"], "refresh-test-client")
            XCTAssertNil(self.fields(request)["scope"])
            try await Task.sleep(for: .milliseconds(30))
            return (200, try self.json(["access_token": "rotated-access", "refresh_token": "rotated-refresh", "token_type": "Bearer", "expires_in": 3600]))
        }
        async let first = store.accessToken(accountID: "test-client|subject-a")
        async let second = store.accessToken(accountID: "test-client|subject-a")
        let tokens = try await [first, second]
        XCTAssertEqual(tokens, ["rotated-access", "rotated-access"])
        XCTAssertEqual(http.requests.count, 1)
        XCTAssertEqual(store.selected?.tokens?.refreshToken, "rotated-refresh")
    }
    private func waitForSignIn(_ store: ChatGPTAccountStore) async throws {
        let deadline = Date().addingTimeInterval(3)
        while store.isBusy && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(store.isBusy)
    }
    func testCancelledAdditionalSignInPreservesConnectionCatalogAndSavedModel() async throws {
        for failure: Error in [ChatGPTError.cancelled, CancellationError(), URLError(.cancelled)] {
            let browser = ChatGPTTestBrowser(), http = ChatGPTTestHTTP(), credentials = ChatGPTTestCredentials()
            browser.handler = { throw failure }
            let (store, defaults) = store(http: http, credentials: credentials, browser: browser)
            try store.accept(account())
            http.handler = { _ in (200, try self.json(["models": [["slug": "chosen-model", "display_name": "Chosen Model", "visibility": "list"]]])) }
            await store.loadModels()
            let settings = AISettingsStore(defaults: defaults, credentials: credentials, chatGPTOverride: store)
            var configuration = settings.configuration; configuration.provider = .chatGPT; configuration.profile.model = "chosen-model"
            try settings.save(configuration, replacementKey: nil)
            let savedCredentials = credentials.values, selected = store.selectedID, models = store.models
            store.signIn()
            try await waitForSignIn(store)
            XCTAssertTrue(browser.started)
            XCTAssertNil(store.error); XCTAssertNil(store.notice)
            XCTAssertEqual(store.selectedID, selected)
            XCTAssertEqual(store.models, models)
            XCTAssertEqual(store.selected?.tokens?.accessToken, "access-test-client")
            XCTAssertEqual(credentials.values, savedCredentials)
            let restored = AISettingsStore(defaults: defaults, credentials: credentials)
            XCTAssertEqual(restored.configuration.profile.model, "chosen-model")
            XCTAssertEqual(restored.chatGPT.selectedID, selected)
        }
    }
    func testExplicitSignInCancellationKeepsExistingCredentials() async throws {
        let browser = ChatGPTTestBrowser(), credentials = ChatGPTTestCredentials()
        browser.handler = { try await Task.sleep(for: .seconds(30)); throw ChatGPTError.cancelled }
        let (store, _) = store(credentials: credentials, browser: browser)
        try store.accept(account())
        let saved = credentials.values
        store.signIn(existing: store.selected)
        let deadline = Date().addingTimeInterval(3)
        while !browser.started && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(browser.started)
        store.cancelSignIn()
        try await waitForSignIn(store)
        XCTAssertEqual(browser.cancelCount, 1)
        XCTAssertNil(store.error); XCTAssertNotNil(store.selected?.tokens)
        XCTAssertEqual(credentials.values, saved)
    }
    func testCancelledFirstSignInIsNotAnError() async throws {
        let browser = ChatGPTTestBrowser(), credentials = ChatGPTTestCredentials()
        let (store, _) = store(credentials: credentials, browser: browser)
        store.signIn()
        try await waitForSignIn(store)
        XCTAssertTrue(store.accounts.isEmpty); XCTAssertNil(store.error); XCTAssertNil(store.notice)
        XCTAssertTrue(credentials.values.isEmpty)
    }
    func testRealSignInFailureStillSurfacesWithoutDisconnectingAccount() async throws {
        let browser = ChatGPTTestBrowser(), credentials = ChatGPTTestCredentials()
        browser.handler = { throw ChatGPTError.network }
        let (store, _) = store(credentials: credentials, browser: browser)
        try store.accept(account())
        let saved = credentials.values
        store.signIn()
        try await waitForSignIn(store)
        XCTAssertEqual(store.error, ChatGPTError.network.localizedDescription)
        XCTAssertNotNil(store.selected?.tokens)
        XCTAssertEqual(credentials.values, saved)
    }
    func testTemporaryRefreshFailureKeepsTokensAndTerminalFailureClearsThem() async throws {
        let http = ChatGPTTestHTTP(); let (store, _) = store(http: http)
        try store.accept(account(expiry: Date().addingTimeInterval(-1)))
        http.handler = { _ in throw ChatGPTError.network }
        do { _ = try await store.accessToken(accountID: "test-client|subject-a"); XCTFail() } catch { }
        XCTAssertNotNil(store.selected?.tokens)
        http.handler = { _ in (400, try self.json(["error": "invalid_grant", "error_description": "never display secrets"])) }
        do { _ = try await store.accessToken(accountID: "test-client|subject-a"); XCTFail() } catch { }
        XCTAssertNil(store.selected?.tokens)
        XCTAssertEqual(store.selected?.clientID, "test-client")
    }
    func testCredentialsStayOutOfDefaultsAndAccountsRemainSeparate() throws {
        let credentials = ChatGPTTestCredentials(); let (store, defaults) = store(credentials: credentials)
        let host = store.hostID
        try store.accept(account("client-a")); try store.accept(account("client-b"))
        XCTAssertEqual(store.accounts.count, 2)
        try store.select("client-a|subject-a")
        XCTAssertEqual(store.selected?.tokens?.accessToken, "access-client-a")
        XCTAssertFalse(String(describing: defaults.dictionaryRepresentation()).contains("access-client-a"))
        let restored = ChatGPTAccountStore(defaults: defaults, credentials: credentials)
        XCTAssertEqual(restored.hostID, host); XCTAssertEqual(restored.selectedID, "client-a|subject-a")
        XCTAssertEqual(restored.accounts.count, 2)
        credentials.failing = true
        XCTAssertThrowsError(try restored.accept(account("must-not-persist")))
        XCTAssertEqual(restored.selectedID, "client-a|subject-a")
    }
    func testMissingPlanPermissionPreventsRefreshAndInference() async throws {
        let http = ChatGPTTestHTTP(); let (store, _) = store(http: http)
        try store.accept(account(scopes: ["openid", "email"]))
        do { _ = try await store.accessToken(accountID: "test-client|subject-a"); XCTFail() }
        catch { XCTAssertTrue(error.localizedDescription.contains("permission")) }
        XCTAssertTrue(http.requests.isEmpty)
    }
    func testSignOutRevokesRefreshAndRetainsRegistration() async throws {
        let http = ChatGPTTestHTTP(), credentials = ChatGPTTestCredentials(); let (store, _) = store(http: http, credentials: credentials)
        try store.accept(account())
        http.handler = { request in
            XCTAssertEqual(request.url, ChatGPTEndpoints.revoke)
            XCTAssertEqual(self.fields(request)["token_type_hint"], "refresh_token")
            XCTAssertEqual(self.fields(request)["client_id"], "test-client")
            return (200, Data())
        }
        await store.signOut()
        XCTAssertNil(store.selected?.tokens); XCTAssertEqual(store.selected?.clientID, "test-client")
        XCTAssertFalse(credentials.values.values.joined().contains("access-test-client"))
    }
    func testFailedRemoteRevocationStillSignsOutLocallyWithNotice() async throws {
        let http = ChatGPTTestHTTP(); let (store, _) = store(http: http)
        try store.accept(account())
        http.handler = { _ in throw ChatGPTError.network }
        await store.signOut()
        XCTAssertNil(store.selected?.tokens)
        XCTAssertTrue(store.notice?.contains("could not be confirmed") == true)
    }
    func testCatalogIsAccountSpecificAndHidesUnlistedModels() async throws {
        let http = ChatGPTTestHTTP(); let (store, _) = store(http: http)
        try store.accept(account("a"))
        http.handler = { request in
            XCTAssertEqual(request.url, ChatGPTEndpoints.models)
            let token = request.value(forHTTPHeaderField: "Authorization") ?? ""
            let slug = token.contains("access-a") ? "model-a" : "model-b"
            return (200, try self.json(["models": [["slug": slug, "display_name": "Visible model", "visibility": "list"], ["slug": "hidden", "display_name": "Hidden", "visibility": "hide"]]]))
        }
        await store.loadModels(); XCTAssertEqual(store.models.map(\.slug), ["model-a"])
        try store.accept(account("b")); XCTAssertTrue(store.models.isEmpty)
        await store.loadModels(); XCTAssertEqual(store.models.map(\.slug), ["model-b"])
        do { try await store.validateModel("model-a", accountID: "b|subject-a"); XCTFail() } catch { }
    }
    func testResponsesRequestPinsEndpointAndOmitsUnsupportedFields() throws {
        let (store, _) = store()
        let client = ChatGPTSubscriptionProvider(accounts: store, accountID: "test", model: "available-model")
        let request = try client.makeRequest(ChatRequest(system: "Be helpful", turns: [ChatTurn(role: "user", content: "Why?"), ChatTurn(role: "assistant", content: "Because.")]), accessToken: "test-only-token")
        XCTAssertEqual(request.url, ChatGPTEndpoints.responses)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-only-token")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(Set(body.keys), Set(["model", "instructions", "store", "stream", "input"]))
        XCTAssertEqual(body["store"] as? Bool, false); XCTAssertEqual(body["stream"] as? Bool, true)
        XCTAssertEqual((body["input"] as? [[String: String]])?.count, 2)
    }
    func testEnrichedReadingPromptReachesSubscriptionRequestUnchanged() throws {
        let (store, _) = store()
        let client = ChatGPTSubscriptionProvider(accounts: store, accountID: "test", model: "available-model")
        let context = ReadingChatContext(title: "A Book", author: "Author", chapter: "Chapter 3", text: "He hid the key.", source: "selection", locator: "private-location", precedingText: "Lin arrived.", progress: 0.3)
        let prompt = ChatRequest.conversation([ReaderChatMessage(isUser: true, text: "Who is he?", context: context)])
        let request = try client.makeRequest(prompt, accessToken: "test-only-token")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(body["instructions"] as? String, ChatRequest.systemPrompt)
        let input = try XCTUnwrap(body["input"] as? [[String: String]])
        XCTAssertEqual(input.last?["content"], prompt.turns.last?.content)
        XCTAssertTrue(input.last?["content"]?.contains("Lin arrived.") == true)
        XCTAssertFalse(input.last?["content"]?.contains("private-location") == true)
    }

    func testReasoningAndAdvertisedFastReachSubscriptionAndToolContinuation() async throws {
        let http = ChatGPTTestHTTP()
        let (store, _) = store(http: http)
        let account = account()
        try store.accept(account)
        http.handler = { _ in
            (200, Data(#"{"models":[{"slug":"gpt-6.2-sol","display_name":"Sol","visibility":"list","service_tiers":[{"id":"priority"}]},{"slug":"gpt-5.5","display_name":"Other Model","visibility":"list"}]}"#.utf8))
        }
        await store.loadModels()
        let question = ChatRequest(system: "Read", turns: [ChatTurn(role: "user", content: "Explain this.")])
        let reasoning = #"{"type":"response.output_item.done","item":{"type":"reasoning","id":"rs_1","summary":[],"encrypted_content":"encrypted"}}"#
        let call = #"{"type":"response.output_item.done","item":{"type":"function_call","call_id":"call-1","name":"search_book","arguments":"{}"}}"#
        let end = #"{"type":"response.completed"}"#
        let transport = SequencedResponsesStream([(200, [reasoning, call, end].flatMap { ["data: " + $0, ""] })])
        let client = ChatGPTSubscriptionProvider(accounts: store, accountID: account.id, model: "gpt-6.2-sol",
                                                transport: transport, imageGeneration: false,
                                                reasoningEffort: "high", prefersFastResponses: true)
        let plain = try client.makeRequest(question, accessToken: "fixture")
        let plainBody = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(plain.httpBody)) as? [String: Any])
        XCTAssertEqual((plainBody["reasoning"] as? [String: String])?["effort"], "high")
        XCTAssertEqual(plainBody["service_tier"] as? String, "priority")
        XCTAssertNil(plainBody["include"])

        let items = question.turns.map(AgentItem.turn)
        var content: Data?
        for try await event in client.streamAgent(system: "Read", items: items, tools: AgentTool.all, allowTools: true) {
            if case .providerContent(let data, _) = event { content = data }
            if case .text = event { XCTFail("Reasoning must stay out of the reply") }
        }
        XCTAssertEqual(transport.bodies.first?["include"] as? [String], ["reasoning.encrypted_content"])
        let continuation = try client.makeAgentRequest(system: "Read", items: items + [
            .providerContent(XCTUnwrap(content), text: "", calls: []),
            .toolResults([AgentToolResult(id: "call-1", name: "search_book", output: "{}")])
        ], tools: AgentTool.all, allowTools: false, accessToken: "fixture")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(continuation.httpBody)) as? [String: Any])
        let input = try XCTUnwrap(body["input"] as? [[String: Any]])
        XCTAssertEqual(input.dropFirst().compactMap { $0["type"] as? String }, ["reasoning", "function_call", "function_call_output"])
        XCTAssertEqual(input[1]["encrypted_content"] as? String, "encrypted")
        XCTAssertEqual((body["reasoning"] as? [String: String])?["effort"], "high")
        XCTAssertEqual(body["service_tier"] as? String, "priority")

        let standard = ChatGPTSubscriptionProvider(accounts: store, accountID: account.id, model: "gpt-5.5",
                                                  reasoningEffort: "medium", prefersFastResponses: true)
        let standardBody = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(standard.makeRequest(question, accessToken: "fixture").httpBody)) as? [String: Any])
        XCTAssertNil(standardBody["service_tier"], "The selected model did not advertise a Fast tier")
        XCTAssertEqual((standardBody["reasoning"] as? [String: String])?["effort"], "medium")
    }

    func testSignedInModelEffortsOverrideFallbackAndKeepCatalogOrder() async throws {
        let http = ChatGPTTestHTTP()
        let (store, _) = store(http: http)
        let account = account()
        try store.accept(account)
        http.handler = { _ in
            (200, Data(#"""
            {"models":[
              {"slug":"gpt-6.2-sol","display_name":"Sol","visibility":"list",
               "supported_reasoning_levels":[{"effort":"medium"},{"effort":"max"},{"effort":"medium"},null,{}]},
              {"slug":"plan-model","display_name":"Plan model","visibility":"list",
               "supported_reasoning_efforts":[{"effort":"none"},{"effort":"ultra"},"persistent"]},
              {"slug":"gpt-5.5","display_name":"No overrides","visibility":"list","supported_reasoning_levels":[]},
              {"slug":"gpt-5.2","display_name":"Fallback","visibility":"list"}
            ]}
            """#.utf8))
        }
        await store.loadModels()
        let items = [AgentItem.turn(ChatTurn(role: "user", content: "Explain this."))]
        func controls(_ model: String) -> ChatModelControls {
            ChatModelControls(provider: .chatGPT, profile: ChatProfile(endpoint: "", model: model),
                              subscriptionEfforts: store.reasoningEfforts(for: model))
        }
        func request(_ model: String, _ effort: String?) throws -> [String: Any] {
            let provider = ChatGPTSubscriptionProvider(accounts: store, accountID: account.id, model: model,
                                                       imageGeneration: false, reasoningEffort: effort)
            let request = try provider.makeAgentRequest(system: "Read", items: items, tools: AgentTool.all,
                                                        allowTools: true, accessToken: "fixture")
            return try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        }
        XCTAssertEqual(controls("gpt-6.2-sol").availableEfforts.map(\.rawValue), ["medium", "max"])
        XCTAssertEqual(controls("plan-model").availableEfforts.map(\.rawValue), ["none", "ultra", "persistent"])
        XCTAssertTrue(controls("gpt-5.5").availableEfforts.isEmpty)
        XCTAssertEqual(controls("gpt-5.2").availableEfforts.map(\.rawValue), ["none", "low", "medium", "high", "xhigh"])
        XCTAssertNil(try request("gpt-6.2-sol", "low")["reasoning"])
        XCTAssertNil(try request("gpt-5.5", "high")["reasoning"])
        XCTAssertNil(try request("plan-model", "unadvertised")["reasoning"])
        XCTAssertNil(try request("plan-model", nil)["reasoning"])
        for (model, choice) in [("gpt-6.2-sol", "max"), ("plan-model", "ultra"), ("plan-model", "persistent"), ("gpt-5.2", "xhigh")] {
            let payload = try request(model, choice)
            XCTAssertEqual((payload["reasoning"] as? [String: String])?["effort"], choice)
            XCTAssertEqual(payload["include"] as? [String], ["reasoning.encrypted_content"])
        }
        let none = try request("plan-model", "none")
        XCTAssertEqual((none["reasoning"] as? [String: String])?["effort"], "none")
        XCTAssertNil(none["include"])
    }

    func testResponsesEventsRequireCompletionAndTranslateSubscriptionFailures() throws {
        XCTAssertEqual(try ChatGPTSubscriptionProvider.decode(#"{"type":"response.output_text.delta","delta":"中文"}"#), [.text("中文")])
        XCTAssertEqual(try ChatGPTSubscriptionProvider.decode(#"{"type":"response.reasoning_text.delta","delta":"private"}"#), [])
        XCTAssertEqual(try ChatGPTSubscriptionProvider.decode(#"{"type":"response.completed"}"#), [.finished(truncated: false)])
        XCTAssertEqual(try ChatGPTSubscriptionProvider.decode(#"{"type":"response.incomplete"}"#), [.finished(truncated: true)])
        XCTAssertThrowsError(try ChatGPTSubscriptionProvider.decode(#"{"type":"response.failed","response":{"error":{"code":"subscription_sharing_usage_limit_exceeded","message":"secret"}}}"#)) { error in
            XCTAssertTrue(error.localizedDescription.contains("allowance")); XCTAssertFalse(error.localizedDescription.contains("secret"))
        }
        for code in ["subscription_sharing_user_not_eligible", "subscription_sharing_usage_unavailable", "subscription_sharing_invalid_user", "subscription_sharing_unsupported_capability"] {
            XCTAssertThrowsError(try ChatGPTSubscriptionProvider.decode(String(decoding: json(["type": "error", "code": code]), as: UTF8.self)))
        }
    }
    func testSwitchingAccountsCancelsBoundRequests() throws {
        let (store, _) = store(); try store.accept(account("a")); try store.accept(account("b"))
        try store.select("a|subject-a")
        var cancelled = false
        try store.registerRequest(UUID(), accountID: "a|subject-a") { cancelled = true }
        try store.select("b|subject-a")
        XCTAssertTrue(cancelled)
        XCTAssertThrowsError(try store.registerRequest(UUID(), accountID: "a|subject-a") {})
    }
    func testSubscriptionStreamRequiresTerminalCompletionAndKeepsPartialErrors() async throws {
        let http = ChatGPTTestHTTP(); let (store, _) = store(http: http)
        try store.accept(account())
        http.handler = { _ in (200, try self.json(["models": [["slug": "test-model", "display_name": "Test", "visibility": "list"]]])) }
        func stream(_ events: [String]) -> ChatGPTSubscriptionProvider {
            ChatGPTSubscriptionProvider(accounts: store, accountID: "test-client|subject-a", model: "test-model",
                transport: ChatGPTTestStream(status: 200, lines: events.flatMap { ["data: " + $0, ""] }))
        }
        let question = ChatRequest(system: "Explain", turns: [ChatTurn(role: "user", content: "A question")])
        let text = #"{"type":"response.output_text.delta","delta":"中文 reply"}"#
        var received: [ChatEvent] = []
        for try await event in stream([text, #"{"type":"response.completed"}"#]).stream(question) { received.append(event) }
        XCTAssertEqual(received, [.text("中文 reply"), .finished(truncated: false)])
        received = []
        do {
            for try await event in stream([text]).stream(question) { received.append(event) }
            XCTFail("EOF must not complete the answer")
        } catch { XCTAssertTrue(error is ChatError) }
        XCTAssertEqual(received, [.text("中文 reply")])
        do {
            for try await _ in stream([text, #"{"type":"response.failed","response":{"error":{"code":"subscription_sharing_usage_limit_exceeded"}}}"#]).stream(question) { }
            XCTFail("Must report plan limit")
        } catch { XCTAssertTrue(error.localizedDescription.contains("allowance")) }
    }
    func testHeaderlessResponsesThroughRealTransportCompleteWithUnicodeText() async throws {
        let http = ChatGPTTestHTTP(); let (store, _) = store(http: http)
        try store.accept(account())
        http.handler = { _ in (200, try self.json(["models": [["slug": "test-model", "display_name": "Test", "visibility": "list"]]])) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HeaderlessResponsesURLProtocol.self]
        let provider = ChatGPTSubscriptionProvider(accounts: store, accountID: "test-client|subject-a", model: "test-model",
            transport: URLSessionChatTransport(configuration: configuration))
        var events: [ChatEvent] = []
        for try await event in provider.stream(ChatRequest(system: "", turns: [ChatTurn(role: "user", content: "Hello")])) { events.append(event) }
        XCTAssertEqual(events, [.text("你好"), .finished(truncated: false)])
    }
    func testSubscriptionOffersTheImageToolWhereverTheModelMayStillAct() throws {
        let (store, _) = store()
        let client = ChatGPTSubscriptionProvider(accounts: store, accountID: "test", model: "available-model")
        func body(_ request: URLRequest) throws -> [String: Any] {
            try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        }
        func types(_ body: [String: Any]) -> [String] { (body["tools"] as? [[String: Any]] ?? []).compactMap { $0["type"] as? String } }
        let ask = ChatRequest(system: "S", turns: [ChatTurn(role: "user", content: "Draw the harbor")])
        let plain = try body(client.makeRequest(ask, accessToken: "test-only-token", images: true))
        XCTAssertEqual(types(plain), ["image_generation"]); XCTAssertEqual(plain["tool_choice"] as? String, "auto")
        XCTAssertNil(plain["parallel_tool_calls"])
        let tool = try XCTUnwrap((plain["tools"] as? [[String: Any]])?.first)
        XCTAssertEqual(tool["output_format"] as? String, "jpeg"); XCTAssertEqual(tool["quality"] as? String, "medium")
        let items = [AgentItem.turn(ChatTurn(role: "user", content: "Draw the harbor"))]
        let searching = try body(client.makeAgentRequest(system: "S", items: items, tools: AgentTool.all, allowTools: true, accessToken: "t", images: true))
        XCTAssertEqual(types(searching), Array(repeating: "function", count: AgentTool.all.count) + ["image_generation"])
        XCTAssertEqual(searching["tool_choice"] as? String, "auto"); XCTAssertEqual(searching["parallel_tool_calls"] as? Bool, true)
        XCTAssertEqual(searching["instructions"] as? String, "S\n\n" + ChatGPTSubscriptionProvider.drawingInstruction)
        let closing = try body(client.makeAgentRequest(system: "S", items: items, tools: AgentTool.all, allowTools: false, accessToken: "t", images: true))
        XCTAssertFalse(types(closing).contains("image_generation")); XCTAssertEqual(closing["tool_choice"] as? String, "none")
        XCTAssertEqual(closing["instructions"] as? String, "S", "No drawing instruction when the tool is not offered")
        let traced = try body(client.makeAgentRequest(system: "S", items: items, tools: [], allowTools: false, accessToken: "t", images: true))
        XCTAssertEqual(types(traced), ["image_generation"]); XCTAssertEqual(traced["tool_choice"] as? String, "auto")
        let without = try body(client.makeAgentRequest(system: "S", items: items, tools: [], allowTools: false, accessToken: "t"))
        XCTAssertNil(without["tools"]); XCTAssertNil(without["tool_choice"])
        // Events: drawing starts, the picture arrives whole; a failed call adds nothing.
        let drawn = Data((0..<3000).map { UInt8(truncatingIfNeeded: $0 &* 37) })
        XCTAssertEqual(try ChatGPTSubscriptionProvider.decode(#"{"type":"response.image_generation_call.in_progress","item_id":"ig_1"}"#), [.imageStarted])
        XCTAssertEqual(try ChatGPTSubscriptionProvider.decode(#"{"type":"response.image_generation_call.generating","item_id":"ig_1"}"#), [.imageStarted])
        XCTAssertEqual(try ChatGPTSubscriptionProvider.decode(#"{"type":"response.output_item.done","item":{"type":"image_generation_call","id":"ig_1","status":"completed","result":"\#(drawn.base64EncodedString())"}}"#), [.image(drawn)])
        XCTAssertEqual(try ChatGPTSubscriptionProvider.decode(#"{"type":"response.output_item.done","item":{"type":"image_generation_call","id":"ig_2","status":"failed","result":null}}"#), [])
        XCTAssertEqual(try ChatGPTSubscriptionProvider.decode(#"{"type":"response.output_item.done","item":{"type":"message","id":"m_1"}}"#), [])
        XCTAssertEqual(try ChatGPTSubscriptionProvider.decodeAgent(#"{"type":"response.output_item.done","item":{"type":"image_generation_call","result":"\#(drawn.base64EncodedString())"}}"#), [.image(drawn)])
    }
    func testMultiMegabytePictureStreamsThroughTheRealTransportAndCanBeTheWholeReply() async throws {
        let http = ChatGPTTestHTTP(); let (store, _) = store(http: http)
        try store.accept(account())
        http.handler = { _ in (200, try self.json(["models": [["slug": "test-model", "display_name": "Test", "visibility": "list"]]])) }
        // 1.5 MB of picture: about 2 MB of base64 in one event, then again in the final response object.
        let drawn = Data((0..<1_500_000).map { UInt8(truncatingIfNeeded: $0 &* 131 &+ $0 >> 7) })
        let encoded = drawn.base64EncodedString()
        func event(_ json: String) -> String { "data: " + json + "\n\n" }
        LargePictureResponsesURLProtocol.body = Data((
            event(#"{"type":"response.image_generation_call.in_progress","item_id":"ig_1"}"#) +
            event(#"{"type":"response.output_item.done","item":{"type":"image_generation_call","id":"ig_1","status":"completed","result":"\#(encoded)"}}"#) +
            event(#"{"type":"response.output_text.delta","delta":"Here it is."}"#) +
            event(#"{"type":"response.completed","response":{"output":[{"type":"image_generation_call","result":"\#(encoded)"}]}}"#)).utf8)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LargePictureResponsesURLProtocol.self]
        let provider = ChatGPTSubscriptionProvider(accounts: store, accountID: "test-client|subject-a", model: "test-model",
            transport: URLSessionChatTransport(configuration: configuration))
        var events: [ChatEvent] = []
        for try await event in provider.stream(ChatRequest(system: "", turns: [ChatTurn(role: "user", content: "Draw")])) { events.append(event) }
        XCTAssertEqual(events, [.imageStarted, .image(drawn), .text("Here it is."), .finished(truncated: false)])
        // A picture with no words is still a complete answer.
        let alone = ChatGPTSubscriptionProvider(accounts: store, accountID: "test-client|subject-a", model: "test-model",
            transport: ChatGPTTestStream(status: 200, lines: [
                #"{"type":"response.output_item.done","item":{"type":"image_generation_call","result":"\#(Data([1, 2, 3]).base64EncodedString())"}}"#,
                #"{"type":"response.completed"}"#].flatMap { ["data: " + $0, ""] }))
        events = []
        for try await event in alone.stream(ChatRequest(system: "", turns: [ChatTurn(role: "user", content: "Draw")])) { events.append(event) }
        XCTAssertEqual(events, [.image(Data([1, 2, 3])), .finished(truncated: false)])
    }
    func testModelWithoutTheImageToolIsAskedAgainWithoutItAndRemembered() async throws {
        let http = ChatGPTTestHTTP(); let (store, _) = store(http: http)
        try store.accept(account())
        let model = "plain-model-\(UUID().uuidString)"
        http.handler = { _ in (200, try self.json(["models": [["slug": model, "display_name": "Plain", "visibility": "list"]]])) }
        let key = "test-client|subject-a\n" + model
        addTeardownBlock { @MainActor in ChatGPTSubscriptionProvider.imageToolRejected.removeValue(forKey: key) }
        let rejected = (status: 400, lines: [#"{"error":{"code":"unsupported_tool","type":"invalid_request_error","param":"tools[0].type","message":"secret reader text <b>"}}"#])
        let answered = (status: 200, lines: [#"{"type":"response.output_text.delta","delta":"In words."}"#, #"{"type":"response.completed"}"#].flatMap { ["data: " + $0, ""] })
        let question = ChatRequest(system: "Base", turns: [ChatTurn(role: "user", content: "Draw")])
        // A failure that persists without the tool is not blamed on the tool.
        let failing = SequencedResponsesStream([rejected, rejected])
        var events: [ChatEvent] = []
        do {
            for try await event in ChatGPTSubscriptionProvider(accounts: store, accountID: "test-client|subject-a", model: model, transport: failing).stream(question) { events.append(event) }
            XCTFail("A persistent rejection must surface")
        } catch { }
        XCTAssertEqual(failing.bodies.count, 2); XCTAssertNotNil(failing.bodies[0]["tools"]); XCTAssertNil(failing.bodies[1]["tools"])
        // The drawing instruction goes out only with the tool.
        XCTAssertEqual(failing.bodies[0]["instructions"] as? String, "Base\n\n" + ChatGPTSubscriptionProvider.drawingInstruction)
        XCTAssertEqual(failing.bodies[1]["instructions"] as? String, "Base")
        XCTAssertNil(ChatGPTSubscriptionProvider.imageToolRejected[key]); XCTAssertEqual(events, [])
        // Rejected with the tool, accepted without it: the answer arrives, the refusal is reported, and the tool is set aside.
        let reason = "HTTP 400 · unsupported_tool · invalid_request_error · tools[0].type"
        let transport = SequencedResponsesStream([rejected, answered, answered])
        events = []
        for try await event in ChatGPTSubscriptionProvider(accounts: store, accountID: "test-client|subject-a", model: model, transport: transport).stream(question) { events.append(event) }
        XCTAssertEqual(events, [.imageToolRefused(reason), .text("In words."), .finished(truncated: false)])
        XCTAssertFalse(reason.contains("secret"), "Server message text is never reported")
        XCTAssertEqual(ChatGPTSubscriptionProvider.imageToolRejected[key], reason)
        events = []
        for try await event in ChatGPTSubscriptionProvider(accounts: store, accountID: "test-client|subject-a", model: model, transport: transport).stream(question) { events.append(event) }
        XCTAssertEqual(transport.bodies.count, 3)
        XCTAssertNil(transport.bodies[2]["tools"], "Later requests skip the tool instead of being rejected again")
        XCTAssertEqual(events.first, .imageToolRefused(reason), "…and still say why")
        XCTAssertEqual(ChatGPTSubscriptionProvider.refusalReason(Data(#"{"error":"bad\nvalue; DROP"}"#.utf8), status: 422), "HTTP 422 · badvalueDROP")
    }
    func testSubscriptionOffersWebSearchOnlyWhileTheModelMayStillUseTools() throws {
        let (store, _) = store()
        let client = ChatGPTSubscriptionProvider(accounts: store, accountID: "test", model: "available-model")
        func body(_ request: URLRequest) throws -> [String: Any] {
            try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        }
        func types(_ body: [String: Any]) -> [String] { (body["tools"] as? [[String: Any]] ?? []).compactMap { $0["type"] as? String } }
        func names(_ body: [String: Any]) -> [String] { (body["tools"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String } }
        let items = [AgentItem.turn(ChatTurn(role: "user", content: "搜索互联网提供更多简洁"))]
        let tools = AgentTool.all + [AgentTool.webSearch]
        let searching = try body(client.makeAgentRequest(system: "S", items: items, tools: tools, allowTools: true, accessToken: "t"))
        XCTAssertEqual(types(searching), Array(repeating: "function", count: AgentTool.all.count) + ["web_search"])
        XCTAssertFalse(names(searching).contains(AgentTool.webSearchName), "Web search is ChatGPT's own tool, never a function")
        XCTAssertEqual(searching["tool_choice"] as? String, "auto"); XCTAssertEqual(searching["parallel_tool_calls"] as? Bool, true)
        XCTAssertEqual(searching["instructions"] as? String, "S\n\n" + AgentTool.webSearchInstruction)
        let both = try body(client.makeAgentRequest(system: "S", items: items, tools: tools, allowTools: true, accessToken: "t", images: true))
        XCTAssertEqual(types(both).suffix(2), ["image_generation", "web_search"])
        XCTAssertEqual(both["instructions"] as? String, "S\n\n" + ChatGPTSubscriptionProvider.drawingInstruction + "\n\n" + AgentTool.webSearchInstruction)
        let closing = try body(client.makeAgentRequest(system: "S", items: items, tools: tools, allowTools: false, accessToken: "t"))
        XCTAssertFalse(types(closing).contains("web_search")); XCTAssertEqual(closing["tool_choice"] as? String, "none")
        XCTAssertEqual(closing["instructions"] as? String, "S", "No web instruction when search is not offered")
        let refused = try body(client.makeAgentRequest(system: "S", items: items, tools: tools, allowTools: true, accessToken: "t", webSearch: false))
        XCTAssertFalse(types(refused).contains("web_search")); XCTAssertEqual(refused["instructions"] as? String, "S")
        let off = try body(client.makeAgentRequest(system: "S", items: items, tools: AgentTool.all, allowTools: true, accessToken: "t"))
        XCTAssertFalse(types(off).contains("web_search"), "A chat that turned web search off never offers it")
        // A reply that came back with its content keeps only the calls for ChatGPT.
        let call = AgentToolCall(id: "c1", name: "search_book", arguments: "{}")
        XCTAssertEqual(ChatGPTSubscriptionProvider.input([.providerContent(Data("[]".utf8), text: "x", calls: [call])]).first?["call_id"] as? String, "c1")
    }
    func testWebSearchEventsAndCitedPagesStayVisibleInTheAnswer() throws {
        var state = ChatGPTSubscriptionProvider.ResponseState()
        func decode(_ json: String) throws -> [AgentEvent] { try ChatGPTSubscriptionProvider.decodeAgent(json, state: &state) }
        // Troubleshooting: the server's own list of accepted tools, and searches that did not complete.
        XCTAssertEqual(try decode(#"{"type":"response.created","response":{"model":"gpt-6.1-sol","tools":[{"type":"function"},{"type":"function"},{"type":"web_search"}]}}"#),
                       [.diagnostic(title: "Server accepted tools", detail: "model gpt-6.1-sol · function×2, web_search")])
        XCTAssertEqual(try decode(#"{"type":"response.created","response":{"tools":[{"type":"function"}]}}"#), [], "Nothing to note without hosted tools")
        XCTAssertEqual(try decode(#"{"type":"response.output_item.done","item":{"type":"web_search_call","id":"ws_0","status":"failed","action":{"type":"search","query":"x"}}}"#),
                       [.diagnostic(title: "Web search call failed", detail: "action search")])
        XCTAssertEqual(try decode(#"{"type":"response.output_item.added","item":{"type":"web_search_call","id":"ws_1","status":"in_progress"}}"#), [.webSearch(nil)])
        XCTAssertEqual(try decode(#"{"type":"response.web_search_call.searching","item_id":"ws_1"}"#), [])
        XCTAssertEqual(try decode(#"{"type":"response.output_item.done","item":{"type":"web_search_call","id":"ws_1","status":"completed","action":{"type":"search","query":" 青山 会说话的肘子 "}}}"#), [.webSearch("青山 会说话的肘子")])
        XCTAssertEqual(try decode(#"{"type":"response.output_item.done","item":{"type":"web_search_call","id":"ws_2","status":"completed","action":{"type":"open_page","url":"https://example.com"}}}"#), [], "Reading a page belongs to the search already shown")
        XCTAssertEqual(try decode(#"{"type":"response.output_text.delta","delta":"《青山》讲述少年闯荡江湖"}"#), [.text("《青山》讲述少年闯荡江湖")])
        XCTAssertEqual(try decode(#"{"type":"response.output_text.annotation.added","annotation":{"type":"url_citation","url":"https://book.qidian.com/info/1","title":"青山_起点中文网","start_index":0,"end_index":4}}"#), [])
        XCTAssertEqual(try decode(#"{"type":"response.output_text.annotation.added","annotation":{"type":"url_citation","url":"javascript:alert(1)","title":"bad"}}"#), [], "Only web links are kept")
        XCTAssertEqual(try decode(#"{"type":"response.output_item.done","item":{"type":"message","content":[{"type":"output_text","annotations":[{"type":"url_citation","url":"https://book.qidian.com/info/1","title":"dup"},{"type":"url_citation","url":"https://zh.wikipedia.org/wiki/x_(y)","title":"[维基]"}]}]}}"#), [])
        XCTAssertEqual(try decode(#"{"type":"response.completed","response":{"usage":{"input_tokens":10,"output_tokens":2}}}"#),
                       [.text("\n\n来源：\n- [青山_起点中文网](https://book.qidian.com/info/1)\n- [(维基)](https://zh.wikipedia.org/wiki/x_%28y%29)"),
                        .usage(TokenUsage(input: 10, output: 2)), .finished(truncated: false)])
        // An answer that already links its source gets no footnote.
        var linked = ChatGPTSubscriptionProvider.ResponseState()
        _ = try ChatGPTSubscriptionProvider.decodeAgent(#"{"type":"response.output_text.delta","delta":"See [Leaf](https://example.com/leaf)."}"#, state: &linked)
        _ = try ChatGPTSubscriptionProvider.decodeAgent(#"{"type":"response.output_text.annotation.added","annotation":{"type":"url_citation","url":"https://example.com/leaf","title":"Leaf"}}"#, state: &linked)
        XCTAssertEqual(try ChatGPTSubscriptionProvider.decodeAgent(#"{"type":"response.completed"}"#, state: &linked), [.finished(truncated: false)])
        XCTAssertEqual(WebSource.footnote([WebSource(url: "https://example.com/a", title: nil)!], after: "English answer."), "\n\nSources:\n- [example.com](https://example.com/a)")
    }
    func testWebSearchRefusedByThePlanIsAskedAgainWithoutItAndRemembered() async throws {
        let http = ChatGPTTestHTTP(); let (store, _) = store(http: http)
        try store.accept(account())
        let model = "search-model-\(UUID().uuidString)"
        http.handler = { _ in (200, try self.json(["models": [["slug": model, "display_name": "Search", "visibility": "list"]]])) }
        let key = "test-client|subject-a\n" + model
        addTeardownBlock { @MainActor in
            ChatGPTSubscriptionProvider.webSearchRejected.removeValue(forKey: key)
            ChatGPTSubscriptionProvider.imageToolRejected.removeValue(forKey: key)
        }
        let rejected = (status: 400, lines: [#"{"error":{"code":"unsupported_tool","type":"invalid_request_error","param":"tools[5].type","message":"echo <secret>"}}"#])
        let answered = (status: 200, lines: [#"{"type":"response.output_text.delta","delta":"From the book."}"#, #"{"type":"response.completed"}"#].flatMap { ["data: " + $0, ""] })
        let items = [AgentItem.turn(ChatTurn(role: "user", content: "Search the web"))]
        let tools = AgentTool.all + [AgentTool.webSearch]
        func run(_ transport: SequencedResponsesStream, images: Bool) async throws -> [AgentEvent] {
            var provider = ChatGPTSubscriptionProvider(accounts: store, accountID: "test-client|subject-a", model: model, transport: transport)
            provider.imageGeneration = images
            var events: [AgentEvent] = []
            for try await event in provider.streamAgent(system: "Base", items: items, tools: tools, allowTools: true) { events.append(event) }
            return events
        }
        func types(_ body: [String: Any]) -> [String] { (body["tools"] as? [[String: Any]] ?? []).compactMap { $0["type"] as? String } }
        // Both hosted tools offered, both requests with a hosted tool refused: the picture
        // tool is dropped first, so only web search, dropped last, is blamed.
        let reason = "HTTP 400 · unsupported_tool · invalid_request_error · tools[5].type"
        let transport = SequencedResponsesStream([rejected, rejected, answered, answered])
        var events = try await run(transport, images: true)
        XCTAssertEqual(transport.bodies.count, 3)
        XCTAssertTrue(types(transport.bodies[0]).contains("image_generation")); XCTAssertTrue(types(transport.bodies[0]).contains("web_search"))
        XCTAssertFalse(types(transport.bodies[1]).contains("image_generation")); XCTAssertTrue(types(transport.bodies[1]).contains("web_search"))
        XCTAssertFalse(types(transport.bodies[2]).contains("web_search")); XCTAssertEqual(types(transport.bodies[2]).count, AgentTool.all.count, "The book tools stay")
        XCTAssertEqual(events, [.webSearchRefused(reason), .diagnostic(title: "Hosted tools", detail: "web_search not sent: refused earlier this launch (\(reason)) · model \(model) · HTTP 200"),
                                .text("From the book."), .finished(truncated: false)])
        XCTAssertEqual(ChatGPTSubscriptionProvider.webSearchRejected[key], reason)
        XCTAssertNil(ChatGPTSubscriptionProvider.imageToolRejected[key])
        XCTAssertFalse(reason.contains("secret"), "Server message text is never reported")
        // Later requests skip web search instead of being refused again, and still say why.
        events = try await run(transport, images: false)
        XCTAssertEqual(transport.bodies.count, 4); XCTAssertFalse(types(transport.bodies[3]).contains("web_search"))
        XCTAssertEqual(events.first, .webSearchRefused(reason))
        // A refusal that persists without web search is not blamed on it.
        ChatGPTSubscriptionProvider.webSearchRejected.removeValue(forKey: key)
        let failing = SequencedResponsesStream([rejected, rejected])
        do { _ = try await run(failing, images: false); XCTFail("A persistent rejection must surface") } catch { }
        XCTAssertEqual(failing.bodies.count, 2); XCTAssertNil(ChatGPTSubscriptionProvider.webSearchRejected[key])
    }
    func testMissingHeaderDoesNotTurnMalformedOrInterruptedResponsesIntoSuccess() async throws {
        let http = ChatGPTTestHTTP(); let (store, _) = store(http: http)
        try store.accept(account())
        http.handler = { _ in (200, try self.json(["models": [["slug": "test-model", "display_name": "Test", "visibility": "list"]]])) }
        let question = ChatRequest(system: "", turns: [ChatTurn(role: "user", content: "Hello")])
        let cases: [(String?, [String])] = [
            (nil, ["<html>not a stream</html>"]),
            (nil, ["data: not JSON", ""]),
            (nil, [#"data: {"type":"response.output_text.delta","delta":"Partial"}"#, ""]),
            ("application/json", [#"data: {"type":"response.completed"}"#, ""]),
            (nil, [#"data: {"type":"response.completed"}"#, ""])
        ]
        for (contentType, lines) in cases {
            let provider = ChatGPTSubscriptionProvider(accounts: store, accountID: "test-client|subject-a", model: "test-model",
                transport: ChatGPTTestStream(status: 200, lines: lines, contentType: contentType))
            var completed = false
            do {
                for try await event in provider.stream(question) { if case .finished = event { completed = true } }
                XCTFail("Malformed, empty or unterminated response must fail")
            } catch { XCTAssertFalse(completed) }
        }
    }
    func testHTTPSubscriptionEligibilityErrorDoesNotUseAnotherBillingPath() async throws {
        let http = ChatGPTTestHTTP(); let (store, _) = store(http: http)
        try store.accept(account())
        http.handler = { _ in (200, try self.json(["models": [["slug": "test-model", "display_name": "Test", "visibility": "list"]]])) }
        let provider = ChatGPTSubscriptionProvider(accounts: store, accountID: "test-client|subject-a", model: "test-model",
            transport: ChatGPTTestStream(status: 403, lines: [#"{"error":{"code":"subscription_sharing_user_not_eligible","message":"do not echo"}}"#]))
        do {
            for try await _ in provider.stream(ChatRequest(system: "", turns: [ChatTurn(role: "user", content: "Why?")])) { }
            XCTFail("Must reject ineligible account")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("not available")); XCTAssertFalse(error.localizedDescription.contains("do not echo"))
        }
        XCTAssertNotNil(store.selected?.tokens, "Eligibility does not mean the credentials were revoked")
    }
    func testOldRefreshFailureCannotEraseANewerValidatedSignIn() async throws {
        let http = ChatGPTTestHTTP(); let (store, _) = store(http: http)
        try store.accept(account(expiry: Date().addingTimeInterval(-1)))
        http.handler = { _ in
            try await Task.sleep(for: .milliseconds(50))
            return (400, try self.json(["error": "invalid_grant"]))
        }
        let refresh = Task { try await store.accessToken(accountID: "test-client|subject-a") }
        while http.requests.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        var newer = account(); newer.tokens?.accessToken = "newly-validated-token"
        try store.accept(newer)
        let token = try await refresh.value
        XCTAssertEqual(token, "newly-validated-token")
        XCTAssertEqual(store.selected?.tokens?.accessToken, "newly-validated-token")
    }
    func testSigningOutDuringRefreshRevokesTheRotatedToken() async throws {
        let http = ChatGPTTestHTTP(); let (store, _) = store(http: http)
        try store.accept(account(expiry: Date().addingTimeInterval(-1)))
        var revoked: String?
        http.handler = { request in
            if request.url == ChatGPTEndpoints.revoke {
                revoked = self.fields(request)["token"]; return (200, Data())
            }
            try await Task.sleep(for: .milliseconds(50))
            return (200, try self.json(["access_token": "rotated-access", "refresh_token": "rotated-refresh", "token_type": "Bearer", "expires_in": 3600]))
        }
        let refresh = Task { try await store.accessToken(accountID: "test-client|subject-a") }
        while http.requests.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        await store.signOut()
        _ = await refresh.result
        XCTAssertEqual(revoked, "rotated-refresh"); XCTAssertNil(store.selected?.tokens)
    }
    func testSubscriptionFactoryRequiresSignInEvenIfAnAPIKeyExists() throws {
        let credentials = ChatGPTTestCredentials(); let (_, defaults) = store(credentials: credentials)
        let settings = AISettingsStore(defaults: defaults, credentials: credentials)
        var config = settings.configuration; config.provider = .chatGPT
        config.profile.model = "test-model"
        credentials.values[config.credentialAccount] = "an-api-key-must-not-be-used"
        try settings.save(config, replacementKey: nil)
        XCTAssertThrowsError(try settings.provider()) { error in XCTAssertTrue(error is ChatGPTError) }
        XCTAssertTrue(credentials.values.values.contains("an-api-key-must-not-be-used"))
    }

    func testLoopbackListenerBindsIPv4AndRejectsWrongHostAndPath() async throws {
        let listener = ChatGPTLoopbackListener()
        let url = try await listener.start()
        defer { listener.stop() }
        XCTAssertEqual(url.host, "127.0.0.1"); XCTAssertEqual(url.path, "/auth/callback")
        listener.onCallback { callback in callback.query == "state=valid" }
        let config = URLSessionConfiguration.ephemeral
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let accepted = try XCTUnwrap(URL(string: url.absoluteString + "?state=valid"))
        let (_, success) = try await session.data(from: accepted)
        XCTAssertEqual((success as? HTTPURLResponse)?.statusCode, 200)
        let (_, failure) = try await session.data(from: URL(string: url.absoluteString + "?state=wrong")!)
        XCTAssertEqual((failure as? HTTPURLResponse)?.statusCode, 400)
        let (_, wrongPath) = try await session.data(from: URL(string: "http://127.0.0.1:\(url.port!)/other")!)
        XCTAssertEqual((wrongPath as? HTTPURLResponse)?.statusCode, 404)
    }
}
