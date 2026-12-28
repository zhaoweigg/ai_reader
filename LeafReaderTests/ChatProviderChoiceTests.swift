import XCTest
@testable import LeafReader

/// The AI settings as Leaf 1.87.0 and 1.87.1 (builds 269 and 270) read and write them, copied
/// from that source: another device in the sync may still run one of them.
private enum OlderLeaf {
    enum Provider: String, Codable { case anthropic, chatCompletions, chatGPT }
    struct Profile: Codable, Equatable {
        var endpoint: String
        var model: String
        var maxOutputTokens = 2048
        var legacyTokenLimit = false
        var reasoningEffort: String?
        var prefersFastResponses: Bool?
    }
    struct Configuration: Codable, Equatable {
        var provider: Provider = .anthropic
        var profiles: [String: Profile] = [:]
        var sharePage = true
        var agentLimits = AgentLimits()
        var contextLimits = ReadingContextLimits()
        var recordTraces = true
        private enum CodingKeys: String, CodingKey { case provider, profiles, sharePage, agentLimits, contextLimits, recordTraces }
        init() {}
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            provider = try container.decodeIfPresent(Provider.self, forKey: .provider) ?? .anthropic
            profiles = try container.decodeIfPresent([String: Profile].self, forKey: .profiles) ?? [:]
            sharePage = try container.decodeIfPresent(Bool.self, forKey: .sharePage) ?? true
            agentLimits = (try? container.decodeIfPresent(AgentLimits.self, forKey: .agentLimits)) ?? AgentLimits()
            contextLimits = (try? container.decodeIfPresent(ReadingContextLimits.self, forKey: .contextLimits)) ?? ReadingContextLimits()
            recordTraces = (try? container.decodeIfPresent(Bool.self, forKey: .recordTraces)) ?? true
        }
    }
}

/// A Keychain that says what was asked of it, never holding a real key.
private final class RecordingCredentials: ChatCredentialStore {
    var values: [String: String] = [:]
    var locked = false
    var undeletable: Set<String> = []
    private(set) var reads: [String] = []
    var onDelete: (String) -> Void = { _ in }
    func read(account: String) throws -> String? {
        reads.append(account)
        if locked { throw ChatError.configuration("Locked") }
        return values[account]
    }
    func write(_ key: String?, account: String) throws {
        if locked || undeletable.contains(account) { throw ChatError.configuration("Locked") }
        if key == nil { onDelete(account) }
        values[account] = key
    }
    func accounts(withPrefix prefix: String) throws -> [String] {
        if locked { throw ChatError.configuration("Locked") }
        return values.keys.filter { $0.hasPrefix(prefix) }.sorted()
    }
}

/// Settings storage that can lose the AI settings it is given.
private final class ForgetfulDefaults: UserDefaults {
    var forgets = false
    override func set(_ value: Any?, forKey key: String) {
        if forgets, key == "ai.configuration" { return }
        super.set(value, forKey: key)
    }
}

private final class CountingHTTP: ChatGPTHTTPClient {
    private(set) var requests: [URLRequest] = []
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request); throw URLError(.notConnectedToInternet)
    }
}

@MainActor
final class ChatProviderChoiceTests: XCTestCase {
    private let key = "ai.configuration"
    private let anthropicKey = "anthropic|https://api.anthropic.com/v1/messages", vault = "chatgpt.oauth.v1"
    private let oldAddress = "https://old.example/v1/chat/completions"

    private func makeDefaults() throws -> ForgetfulDefaults {
        let name = "ChatProviderChoiceTests.\(UUID())"
        let defaults = try XCTUnwrap(ForgetfulDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }
    /// Everything a reader can set, differing from the defaults.
    private func older(_ provider: OlderLeaf.Provider) -> OlderLeaf.Configuration {
        var saved = OlderLeaf.Configuration()
        saved.provider = provider
        saved.profiles = [
            "anthropic": .init(endpoint: "https://api.anthropic.com/v1/messages", model: "claude-opus-5-5", maxOutputTokens: 4096, reasoningEffort: "high", prefersFastResponses: true),
            "chatGPT": .init(endpoint: "https://api.openai.com/v1/responses", model: "chosen-model", reasoningEffort: "low"),
            "chatCompletions": .init(endpoint: oldAddress, model: "old-model", legacyTokenLimit: true)
        ]
        saved.sharePage = false; saved.recordTraces = false
        saved.agentLimits.maxToolCalls = 3; saved.agentLimits.disabledTools = ["web_search"]
        saved.contextLimits = ReadingContextLimits(characters: 6000, before: 400, after: 800)
        return saved
    }
    private func assertRest(_ configuration: ChatConfiguration, equals saved: OlderLeaf.Configuration, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(configuration.sharePage, saved.sharePage, file: file, line: line)
        XCTAssertEqual(configuration.recordTraces, saved.recordTraces, file: file, line: line)
        XCTAssertEqual(configuration.agentLimits, saved.agentLimits, file: file, line: line)
        XCTAssertEqual(configuration.contextLimits, saved.contextLimits, file: file, line: line)
        for name in ["anthropic", "chatGPT"] {
            let now = configuration.profiles[name], then = saved.profiles[name]
            XCTAssertEqual(now?.endpoint, then?.endpoint, file: file, line: line); XCTAssertEqual(now?.model, then?.model, file: file, line: line)
            XCTAssertEqual(now?.maxOutputTokens, then?.maxOutputTokens, file: file, line: line)
            XCTAssertEqual(now?.reasoningEffort, then?.reasoningEffort, file: file, line: line)
            XCTAssertEqual(now?.prefersFastResponses, then?.prefersFastResponses, file: file, line: line)
        }
    }

    // MARK: The default

    func testChatGPTIsTheDefaultAndFirstInTheMenu() throws {
        XCTAssertEqual(ChatProviderKind.allCases.map(\.title), ["ChatGPT subscription", "Anthropic"])
        let defaults = try makeDefaults(), credentials = RecordingCredentials()
        let settings = AISettingsStore(defaults: defaults, credentials: credentials)
        XCTAssertEqual(settings.configuration.provider, .chatGPT); XCTAssertEqual(settings.configuration.profile.model, "")
        XCTAssertNil(defaults.data(forKey: key), "Starting saves nothing")
        XCTAssertThrowsError(try settings.provider()) { XCTAssertTrue(AISettingsStore.canFix($0)) }
    }

    func testSavedAnthropicAndChatGPTSetupsStayAsTheyWere() throws {
        for provider in [OlderLeaf.Provider.anthropic, .chatGPT] {
            let defaults = try makeDefaults(), credentials = RecordingCredentials()
            credentials.values = [anthropicKey: "test-key"]
            let saved = older(provider), data = try JSONEncoder().encode(saved)
            defaults.set(data, forKey: key)
            let settings = AISettingsStore(defaults: defaults, credentials: credentials)
            XCTAssertEqual(settings.configuration.provider.rawValue, provider.rawValue)
            assertRest(settings.configuration, equals: saved)
            XCTAssertEqual(defaults.data(forKey: key), data, "Nothing is written")
            XCTAssertEqual(credentials.values[anthropicKey], "test-key")
            if provider == .anthropic { XCTAssertTrue(try settings.provider() is AnthropicChatProvider) }
        }
    }

    func testSettingsSavedWithoutAProviderOrThatCannotBeReadStayAnthropic() throws {
        for text in [#"{"sharePage":false}"#, "{}", #"{"provider":"someFutureProvider","sharePage":false}"#, "not settings"] {
            let defaults = try makeDefaults(), credentials = RecordingCredentials(), data = Data(text.utf8)
            defaults.set(data, forKey: key)
            let settings = AISettingsStore(defaults: defaults, credentials: credentials)
            XCTAssertEqual(settings.configuration.provider, .anthropic, text)
            XCTAssertEqual(settings.configuration.sharePage, text != #"{"sharePage":false}"#, text)
            XCTAssertEqual(defaults.data(forKey: key), data, text)
        }
    }

    // MARK: The move

    func testTheRetiredProviderMovesToChatGPTAndKeepsTheOtherSettings() async throws {
        let defaults = try makeDefaults(), credentials = RecordingCredentials(), http = CountingHTTP()
        let retired = ["chatCompletions|" + oldAddress, "chatCompletions|https://api.deepseek.com/chat/completions", "chatCompletions|"]
        for account in retired + [anthropicKey, "chatCompletionsNotes"] { credentials.values[account] = "test-key" }
        let saved = older(.chatCompletions)
        defaults.set(try JSONEncoder().encode(saved), forKey: key)
        var savedFirst: [Bool] = []
        credentials.onDelete = { [key] _ in
            savedFirst.append(!ChatConfiguration.usesRetiredProvider(defaults.data(forKey: key) ?? Data()))
        }
        let accounts = ChatGPTAccountStore(defaults: defaults, credentials: credentials, client: ChatGPTOAuthClient(http: http))
        let settings = AISettingsStore(defaults: defaults, credentials: credentials, chatGPTOverride: accounts)

        XCTAssertEqual(settings.configuration.provider, .chatGPT)
        assertRest(settings.configuration, equals: saved)
        XCTAssertNil(settings.configuration.profiles[ChatProviderKind.retired])
        let stored = try XCTUnwrap(defaults.data(forKey: key))
        XCTAssertEqual(try JSONDecoder().decode(ChatConfiguration.self, from: stored), settings.configuration, "The move is saved")
        XCTAssertFalse(String(decoding: stored, as: UTF8.self).contains("old.example"))
        XCTAssertEqual(savedFirst, [true, true, true], "Every key goes, and only after the move is saved")
        XCTAssertEqual(Set(credentials.values.keys), [anthropicKey, "chatCompletionsNotes"])
        XCTAssertFalse(credentials.reads.contains { $0.hasPrefix("chatCompletions") }, "No old key is read")

        // Not connected: a question fails before anything could be sent, and stays in the draft.
        let session = ReaderChatSession(); session.draft = "Why?"
        session.send(settings: settings) { XCTFail("Nothing is read from the book"); return nil }
        XCTAssertEqual(session.draft, "Why?"); XCTAssertTrue(session.messages.isEmpty)
        XCTAssertEqual(session.error, ChatGPTError.signInRequired.localizedDescription); XCTAssertTrue(session.errorOpensSettings)
        session.leaveErrorForSettings()
        XCTAssertNil(session.error); XCTAssertEqual(session.draft, "Why?")
        await Task.yield()
        XCTAssertEqual(http.requests.count, 0)

        let again = AISettingsStore(defaults: defaults, credentials: credentials)
        XCTAssertEqual(again.configuration, settings.configuration)
        XCTAssertEqual(defaults.data(forKey: key), stored, "The next start has nothing left to do")
    }

    func testKeysStayUntilTheMoveIsSavedAndALockedKeychainIsTriedAgain() throws {
        let defaults = try makeDefaults(), credentials = RecordingCredentials()
        let first = "chatCompletions|" + oldAddress, second = "chatCompletions|https://other.example/v1"
        credentials.values = [first: "test-key", second: "test-key", vault: "{}"]
        let original = try JSONEncoder().encode(older(.chatCompletions))
        defaults.set(original, forKey: key)
        func start() -> AISettingsStore { AISettingsStore(defaults: defaults, credentials: credentials) }

        defaults.forgets = true
        XCTAssertEqual(start().configuration.provider, .chatGPT, "The old address is out of use even when saving fails")
        XCTAssertEqual(defaults.data(forKey: key), original); XCTAssertEqual(credentials.values.count, 3)

        defaults.forgets = false; credentials.locked = true
        XCTAssertEqual(start().configuration.provider, .chatGPT)
        XCTAssertNotEqual(defaults.data(forKey: key), original); XCTAssertEqual(credentials.values.count, 3)

        credentials.locked = false; credentials.undeletable = [first]
        _ = start()
        XCTAssertEqual(Set(credentials.values.keys), [first, vault], "One that cannot go does not hold up the others")
        credentials.undeletable = []
        _ = start()
        XCTAssertEqual(Set(credentials.values.keys), [vault])
    }

    func testALeftoverKeyGoesForAnyoneOnAnotherProvider() throws {
        for saved in [try JSONEncoder().encode(older(.anthropic)), try JSONEncoder().encode(older(.chatGPT)), nil] {
            let defaults = try makeDefaults(), credentials = RecordingCredentials()
            credentials.values = ["chatCompletions|" + oldAddress: "test-key", anthropicKey: "test-key", vault: "{}"]
            if let saved { defaults.set(saved, forKey: key) }
            _ = AISettingsStore(defaults: defaults, credentials: credentials)
            XCTAssertEqual(Set(credentials.values.keys), [anthropicKey, vault])
            XCTAssertEqual(defaults.data(forKey: key), saved)
        }
    }

    func testKeychainListsAccountNamesOfItsOwnServiceOnly() throws {
        let name = "ChatProviderChoiceTests.\(UUID())"
        let credentials = KeychainChatCredentials(service: name), other = KeychainChatCredentials(service: name + ".other")
        let accounts = ["chatCompletions|a", "chatCompletions|b", anthropicKey]
        defer { for account in accounts { try? credentials.write(nil, account: account); try? other.write(nil, account: account) } }
        XCTAssertEqual(try credentials.accounts(withPrefix: "chatCompletions|"), [])
        for account in accounts { try credentials.write("test-key", account: account) }
        try other.write("test-key", account: "chatCompletions|a")
        XCTAssertEqual(try credentials.accounts(withPrefix: "chatCompletions|").sorted(), ["chatCompletions|a", "chatCompletions|b"])
        _ = AISettingsStore(defaults: try makeDefaults(), credentials: credentials)
        XCTAssertEqual(try credentials.accounts(withPrefix: ""), [anthropicKey])
        XCTAssertEqual(try other.accounts(withPrefix: ""), ["chatCompletions|a"])
    }

    func testRetiredSettingsArrivingWhileOpenAreReadAsChatGPTAndSavedAtTheNextStart() throws {
        let defaults = try makeDefaults(), credentials = RecordingCredentials()
        defaults.set(try JSONEncoder().encode(older(.anthropic)), forKey: key)
        let settings = AISettingsStore(defaults: defaults, credentials: credentials)
        var sent = older(.chatCompletions); sent.sharePage = true
        let arrived = try JSONEncoder().encode(sent)
        defaults.set(arrived, forKey: key)
        XCTAssertEqual(settings.configuration.provider, .chatGPT); XCTAssertTrue(settings.configuration.sharePage)
        XCTAssertThrowsError(try settings.provider()) { XCTAssertTrue($0 is ChatGPTError) }
        XCTAssertEqual(defaults.data(forKey: key), arrived, "Not answered while Leaf is open")
        let next = AISettingsStore(defaults: defaults, credentials: credentials)
        XCTAssertEqual(next.configuration, settings.configuration)
        XCTAssertFalse(ChatConfiguration.usesRetiredProvider(try XCTUnwrap(defaults.data(forKey: key))))
    }

    // MARK: Older versions and older records

    func testAnOlderLeafReadsWhatThisVersionSaves() throws {
        for provider in ChatProviderKind.allCases {
            var configuration = ChatConfiguration()
            configuration.provider = provider
            configuration.profiles = ["anthropic": ChatProfile(endpoint: "https://api.anthropic.com/v1/messages", model: "claude-opus-5-5", maxOutputTokens: 4096),
                                      "chatGPT": ChatProfile(endpoint: "https://api.openai.com/v1/responses", model: "m", reasoningEffort: "low", prefersFastResponses: true)]
            configuration.sharePage = false; configuration.agentLimits.maxRounds = 4
            let defaults = try makeDefaults()
            try AISettingsStore(defaults: defaults, credentials: RecordingCredentials()).save(configuration, replacementKey: nil)
            let older = try JSONDecoder().decode(OlderLeaf.Configuration.self, from: XCTUnwrap(defaults.data(forKey: key)))
            XCTAssertEqual(older.provider.rawValue, provider.rawValue)
            XCTAssertEqual(Set(older.profiles.keys), ["anthropic", "chatGPT"])
            XCTAssertTrue(older.profiles.values.allSatisfy { !$0.legacyTokenLimit })
            assertRest(configuration, equals: older)
        }
        // The move itself is what an older Leaf on another device receives first.
        let defaults = try makeDefaults()
        defaults.set(try JSONEncoder().encode(older(.chatCompletions)), forKey: key)
        let moved = AISettingsStore(defaults: defaults, credentials: RecordingCredentials())
        let received = try JSONDecoder().decode(OlderLeaf.Configuration.self, from: XCTUnwrap(defaults.data(forKey: key)))
        XCTAssertEqual(received.provider, .chatGPT)
        assertRest(moved.configuration, equals: received)
    }

    func testOldHistoryAndTracesStillOpen() throws {
        let attempt = try JSONDecoder().decode(QuestionRecord.Attempt.self, from: Data(#"{"provider":"chatCompletions","model":"old-model","requests":1,"reported":0}"#.utf8))
        XCTAssertEqual(attempt.provider, "chatCompletions")
        let trace = try JSONDecoder().decode(AgentTrace.self, from: Data(#"{"id":"6F1C5C1E-1111-4444-8888-000000000001","date":0,"harness":"plain","provider":"Chat Completions compatible","model":"m","bookTitle":"b","chapter":"c","question":"q","steps":[],"outcome":"complete","totalSeconds":1,"charactersSent":2}"#.utf8))
        XCTAssertEqual(trace.provider, "Chat Completions compatible")
    }

    // MARK: The first question

    func testSignedInWithoutSavingAModelSaysWhatIsLeftToDo() throws {
        let defaults = try makeDefaults(), credentials = RecordingCredentials()
        let settings = AISettingsStore(defaults: defaults, credentials: credentials)
        try settings.chatGPT.accept(ChatGPTAccount(clientID: "client", subject: "reader", email: "reader@example.test",
            tokens: ChatGPTTokens(accessToken: "test", refreshToken: "test", idToken: "test", scopes: ["chatgpt.tokens.use.direct"],
                                  expiresAt: Date().addingTimeInterval(3600))))
        let session = ReaderChatSession(); session.draft = "Why?"
        session.send(settings: settings) { nil }
        XCTAssertEqual(session.error, "ChatGPT is connected. In AI settings, choose a model and tap Save AI settings.")
        XCTAssertTrue(session.errorOpensSettings); XCTAssertEqual(session.draft, "Why?")

        var configuration = settings.configuration; configuration.profile.model = "chosen-model"
        try settings.save(configuration, replacementKey: nil)
        XCTAssertTrue(try settings.provider() is ChatGPTSubscriptionProvider)
    }

    func testOnlyConnectionErrorsOfferAISettings() {
        let fixable: [Error] = [ChatError.missingKey, ChatGPTError.signInRequired, ChatGPTError.modelNotSaved, ChatGPTError.missingModel,
                                ChatGPTError.permissionMissing, ChatGPTError.invalidRefresh]
        let others: [Error] = [ChatError.http(500), ChatError.interrupted, ChatGPTError.network, ChatGPTError.usageLimit, URLError(.timedOut)]
        XCTAssertTrue(fixable.allSatisfy(AISettingsStore.canFix)); XCTAssertFalse(others.contains(where: AISettingsStore.canFix))
    }
}
