import XCTest
@testable import LeafReader

@MainActor
private final class PassageBookSource: BookTextSource {
    let sections: [BookTextSection]
    init(_ sections: [BookTextSection]) { self.sections = sections }
    func bookSectionCount() async throws -> Int { sections.count }
    func bookSectionText(_ index: Int) async throws -> BookTextSection { sections[index] }
    func bookBoundary(for locator: String) async throws -> BookTextBoundary? { nil }
}

/// A provider that plays one scripted round per request, fails where the script says so,
/// and keeps everything each request carried: the text that actually went out.
@MainActor
private final class PassageProvider: @MainActor ToolChatProvider {
    enum Round { case events([AgentEvent]), failure(Error) }
    var rounds: [Round]
    var requests: [[AgentItem]] = []
    var plainRequests: [ChatRequest] = []
    init(_ rounds: [Round]) { self.rounds = rounds }
    func stream(_ request: ChatRequest) -> AsyncThrowingStream<ChatEvent, Error> {
        plainRequests.append(request)
        return AsyncThrowingStream { continuation in
            continuation.yield(.text("Plain answer.")); continuation.yield(.finished(truncated: false)); continuation.finish()
        }
    }
    func streamAgent(system: String, items: [AgentItem], tools: [AgentTool], allowTools: Bool) -> AsyncThrowingStream<AgentEvent, Error> {
        requests.append(items)
        let round = rounds.isEmpty ? Round.events([.text("Done."), .finished(truncated: false)]) : rounds.removeFirst()
        return AsyncThrowingStream { continuation in
            switch round {
            case .failure(let error): continuation.finish(throwing: error)
            case .events(let events): events.forEach { continuation.yield($0) }; continuation.finish()
            }
        }
    }
    /// The tool results in a request, in order.
    func results(_ request: Int) -> [AgentToolResult] {
        requests[request].flatMap { item -> [AgentToolResult] in if case .toolResults(let results) = item { return results }; return [] }
    }
}

/// Saves nothing that carries passages, as a store with no room for them would.
@MainActor private final class NoRoomForPassages: ChatHistoryStorage {
    let backing: ChatHistoryStore
    init(_ backing: ChatHistoryStore) { self.backing = backing }
    func page(before: Int64?, after: Int64?, limit: Int) throws -> ChatHistoryPage { try backing.page(before: before, after: after, limit: limit) }
    func loadDraft() throws -> String { try backing.loadDraft() }
    func loadSelectedContext() throws -> ReadingChatContext? { try backing.loadSelectedContext() }
    func save(_ messages: [ReaderChatMessage], draft: String?, selection: ChatDraftSelectionUpdate) throws {
        if messages.contains(where: { $0.passages != nil }) { throw ChatHistoryError.write }
        try backing.save(messages, draft: draft, selection: selection)
    }
    func remove(_ id: UUID) throws { try backing.remove(id) }
    func clear() throws { try backing.clear() }
}

@MainActor
final class ChatPassagesTests: XCTestCase {
    // The index holds its source weakly, as the reader owns both in the app.
    private var sources: [PassageBookSource] = []
    private let edition = "fingerprint-of-this-edition"
    private let refrain = "Mara lit the lamp at dusk and counted the ships."

    /// Two sections with the same words, a long one full of characters JSON escapes, and
    /// one the reader has only partly read.
    private func book() -> [BookTextSection] {
        // Every seventh line names the beacon, far enough apart to be separate search results.
        let long = (1...90).map { "Line \($0): \"Keep the lamp lit,\" said Mara's father.\n\tThe tide answered — 潮水 — and the path/back was gone." + ($0 % 7 == 0 ? " The beacon turned." : "") }.joined(separator: "\n")
        return [BookTextSection(label: "One", text: refrain),
                BookTextSection(label: "", text: refrain),
                BookTextSection(label: "Three", text: long),
                BookTextSection(label: "Four", text: "Mara found the logbook. [reader] Mara burned the logbook.")]
    }
    private func boundary(_ sections: [BookTextSection]) -> BookTextBoundary {
        BookTextBoundary(section: 3, offset: (sections[3].text as NSString).range(of: "[reader]").location)
    }
    private func agentBook(_ sections: [BookTextSection], edition: String? = "fingerprint-of-this-edition") -> @MainActor (ReadingChatContext) async throws -> ReadingAgentBook? {
        let source = PassageBookSource(sections); sources.append(source)
        let index = BookTextIndex(source: source, directory: nil), boundary = boundary(sections)
        return { _ in ReadingAgentBook(index: index, boundary: boundary, edition: edition) }
    }
    private func settings(_ provider: any ChatProvider, resultLimit: Int? = nil) throws -> AISettingsStore {
        let name = "LeafPassageTests.\(UUID())", defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        let settings = AISettingsStore(defaults: defaults, credentials: KeychainChatCredentials(service: "com.leafreader.tests.\(UUID())"), providerOverride: provider)
        if let resultLimit {
            var configuration = settings.configuration
            configuration.agentLimits.toolResultLimit = resultLimit
            try settings.save(configuration, replacementKey: nil)
        }
        return settings
    }
    private var immediate: ChatRetryPolicy {
        var policy = ChatRetryPolicy(); policy.jitter = { 1 }; policy.sleep = { _ in try Task.checkCancellation() }; return policy
    }
    private var page: ReadingChatContext {
        ReadingChatContext(title: "The Lamp", author: "", chapter: "Four", text: "Mara found the logbook.", source: "page", locator: "here", progress: 0.62)
    }
    private func search(_ terms: [String], id: String = "c1", results: Int? = nil) -> AgentToolCall {
        var arguments: [String: Any] = ["terms": terms]
        if let results { arguments["max_results"] = results }
        return AgentToolCall(id: id, name: "search_book", arguments: ReadingAgentToolbox.json(arguments))
    }
    private func read(_ section: Int, position: Int = 0, length: Int = 2000, id: String = "c2") -> AgentToolCall {
        AgentToolCall(id: id, name: "read_passage", arguments: ReadingAgentToolbox.json(["section": section, "position": position, "length": length]))
    }
    /// A string as it stands inside a JSON result, without its quotes.
    private func escaped(_ text: String) -> String { String(ReadingAgentToolbox.json([text]).dropFirst(2).dropLast(2)) }

    /// Every saved passage must be text of the place it names, and text that went out in
    /// the given request: exactly, apart from the saved copy ending early.
    private func assertSent(_ passages: ChatPassages, in results: [AgentToolResult], of sections: [BookTextSection],
                            file: StaticString = #filePath, line: UInt = #line) {
        let outgoing = results.filter { ["search_book", "read_passage"].contains($0.name) }.map(\.output)
        for passage in passages.excerpts {
            XCTAssertTrue(outgoing.contains { $0.contains(escaped(passage.text)) }, "Not in the outgoing text: \(passage.text.prefix(60))", file: file, line: line)
            let section = sections[passage.section].text as NSString
            XCTAssertLessThanOrEqual(passage.start + passage.length, section.length, file: file, line: line)
            guard passage.start + passage.length <= section.length else { continue }
            let place = section.substring(with: NSRange(location: passage.start, length: passage.length))
            XCTAssertTrue(outgoing.contains { $0.contains(escaped(place)) }, "The named place went out whole", file: file, line: line)
            XCTAssertEqual(passage.text, String(place.prefix(ChatPassages.savedCharacters)), file: file, line: line)
            XCTAssertEqual(passage.isShortened, place.count > ChatPassages.savedCharacters, file: file, line: line)
        }
    }

    func testSavedPassagesAreWhatTheProviderReceivedAndOutliveTheBookAndTheRequest() async throws {
        let sections = book(), directory = try temporaryFolder()
        // Leaf searches the highlighted name first; the model searches again and reads.
        let provider = PassageProvider([
            .events([.toolCall(search(["Mara", "lamp"])), .toolCall(read(2, position: 40, length: 600)), .finished(truncated: false)]),
            .events([.text("She keeps the lamp."), .finished(truncated: false)])])
        let settings = try settings(provider)
        var session = ReaderChatSession(history: try ChatHistoryStore(directory: directory, conversation: edition))
        session.attachSelection(ReadingChatContext(title: "The Lamp", author: "", chapter: "Four", text: "Mara", source: "selection", locator: "here", progress: 0.62))
        session.draft = "Who is this?"
        session.send(settings: settings, agentBook: agentBook(sections)) { nil }
        try await eventually { !session.isSending && session.messages.count == 2 }
        let reply = try XCTUnwrap(session.messages.last)
        XCTAssertEqual(reply.state, .complete)
        let passages = try XCTUnwrap(reply.passages)

        // The last request is the one the answer came from, and it carried every result.
        let sent = provider.results(provider.requests.count - 1)
        XCTAssertEqual(sent.map(\.id), ["call_leaf_seed", "c1", "c2"])
        assertSent(passages, in: sent, of: sections)
        XCTAssertEqual(passages.edition, edition)
        XCTAssertEqual(passages.cutoff, .init(section: 3, offset: boundary(sections).offset, progress: 0.62))
        XCTAssertEqual(passages.excerpts.first?.kind, .read, "A passage the model read comes before search results")
        XCTAssertEqual(passages.excerpts.first.map { [$0.section, $0.start, $0.length] }, [2, 40, 600])
        XCTAssertEqual(passages.excerpts.dropFirst().map(\.kind), Array(repeating: .search, count: passages.excerpts.count - 1))
        // Leaf's search and the model's found the same places: each is saved once.
        let places = passages.excerpts.map { "\($0.section):\($0.start)" }
        XCTAssertEqual(Set(places).count, places.count)
        XCTAssertEqual(passages.total, passages.excerpts.count)
        // The same words in two sections are two passages; a missing label is a section number.
        let twins = passages.excerpts.filter { $0.text == refrain }
        XCTAssertEqual(twins.map(\.section), [0, 1])
        XCTAssertEqual(twins.map(\.label), ["One", "Section 2"])
        XCTAssertFalse(passages.excerpts.contains { $0.text.contains("burned") }, "Nothing after the reader's place")

        // After a restart the saved reply shows the same passages: no book, no provider.
        session = ReaderChatSession(history: try ChatHistoryStore(directory: directory, conversation: edition))
        XCTAssertEqual(session.messages.last?.passages, passages)
        XCTAssertEqual(provider.requests.count, 2)

        // A later question carries the answer, never the passages saved with it.
        session.draft = "Thanks. What should I read next?"
        session.send(settings: settings) { nil }
        try await eventually { !session.isSending && session.messages.count == 4 }
        let later = try XCTUnwrap(provider.requests.last)
        XCTAssertEqual(later.count, 3)
        for item in later {
            guard case .turn(let turn) = item else { XCTFail("No tool result belongs in this request"); continue }
            XCTAssertFalse(turn.content.contains("counted the ships") || turn.content.contains("Keep the lamp lit"))
        }
        XCTAssertNil(session.messages.last?.passages, "A reply that used no book text has no passages")
    }

    func testAResultCutAtTheLimitSavesOnlyWhatWasSentAndSaysSo() async throws {
        let sections = book()
        // Both results are longer than the smallest result limit.
        let provider = PassageProvider([
            .events([.toolCall(read(2, position: 0, length: 4000)), .toolCall(search(["beacon"], results: 10)), .finished(truncated: false)]),
            .events([.text("The tide took the path."), .finished(truncated: false)])])
        let session = ReaderChatSession()
        session.draft = "What happened to the path?"
        session.send(settings: try settings(provider, resultLimit: 4000), agentBook: agentBook(sections)) { self.page }
        try await eventually { !session.isSending && session.messages.count == 2 }
        let passages = try XCTUnwrap(session.messages.last?.passages)
        let sent = provider.results(1)
        XCTAssertEqual(sent.map(\.output.count), [4000, 4000], "Both results were cut")
        assertSent(passages, in: sent, of: sections)

        let passage = try XCTUnwrap(passages.excerpts.first)
        XCTAssertEqual(passage.kind, .read)
        XCTAssertTrue(passage.cut, "The result ended inside this passage")
        XCTAssertLessThan(passage.length, 4000, "What the limit cut off was never sent, so it is not counted")
        let place = (sections[2].text as NSString).substring(with: NSRange(location: 0, length: passage.length))
        let tail = String(sent[0].output.suffix(escaped(place).count + 1))
        XCTAssertTrue(tail.hasSuffix(escaped(place)) || tail.dropLast().hasSuffix(escaped(place)), "The passage is the end of the cut result, to the character")
        XCTAssertTrue(passage.isShortened)
        XCTAssertEqual(ChatPassagesView.shortening(passage), "Shortened: Leaf shared more of this passage than is saved here.")

        // Search results beyond the cut are not passages; the one it fell inside is marked.
        let hits = ChatPassageCapture.candidates(tool: "search_book", output: sent[1].output, starts: Array(0..<10))
        XCTAssertEqual(hits.count, sent[1].output.components(separatedBy: "\"text\":\"").count - 1)
        XCTAssertLessThan(hits.count, 10, "Ten were found; the limit let fewer through")
        XCTAssertEqual(hits.map(\.cut), Array(repeating: false, count: hits.count - 1) + [true])
        XCTAssertEqual(passages.total, 1 + hits.count)
        XCTAssertEqual(passages.excerpts.count, ChatPassages.savedLimit)
        XCTAssertTrue(passages.isSample)
        let cutHit = ChatPassage(kind: .search, section: 2, chapter: "Three", start: 0, length: 10, text: "Line 1: \"K", cut: true)
        XCTAssertEqual(ChatPassagesView.shortening(cutHit), "Shortened: the result Leaf sent ended here, so no more of this passage was shared.")
    }

    func testAResultCutAnywhereYieldsOnlyTextThatWasInIt() {
        let text = "“Keep the lamp lit,” said Mara's \"father\".\n\tThe tide — 潮水 🌊 — took the path/back.\u{01}"
        let whole = ReadingAgentToolbox.json(["section": 2, "chapter": "Three", "position": 7, "end": 7 + text.utf16.count,
                                              "has_more_before_reader_position": true, "text": text])
        XCTAssertEqual(ChatPassageCapture.candidates(tool: "read_passage", output: whole),
                       [.init(kind: .read, section: 2, chapter: "Three", start: 7, text: text, cut: false)])
        var lengths = Set<Int>()
        for end in 0..<whole.count {
            let cut = String(whole.prefix(end))
            guard let passage = ChatPassageCapture.candidates(tool: "read_passage", output: cut).first else { continue }
            // Losing only the closing brace loses none of the text.
            XCTAssertEqual(passage.cut, end < whole.count - 1, "Cut at \(end)")
            XCTAssertTrue(text.hasPrefix(passage.text), "Cut at \(end)")
            XCTAssertTrue(cut.contains(escaped(passage.text)), "Cut at \(end)")
            XCTAssertEqual([passage.section, passage.start], [2, 7])
            lengths.insert(passage.text.count)
        }
        XCTAssertEqual(lengths, Set(1...text.count), "Every length up to the cut is recovered")

        // A search result names where its match is; the text's own start comes with it.
        let search = ReadingAgentToolbox.json(["results": [["section": 0, "chapter": "One", "position": 150, "text": "first"],
                                                           ["section": 0, "chapter": "One", "position": 900, "text": ""],
                                                           ["section": 1, "chapter": "", "position": 20, "text": "third"]], "note": "n"])
        XCTAssertEqual(ChatPassageCapture.candidates(tool: "search_book", output: search, starts: [0, 750, 0]).map { "\($0.section):\($0.start):\($0.text)" },
                       ["0:0:first", "1:0:third"], "An empty result is no passage")
        XCTAssertEqual(ChatPassageCapture.candidates(tool: "search_book", output: search, starts: []), [], "A place that cannot be named is not saved")
        XCTAssertEqual(ChatPassageCapture.candidates(tool: "search_my_books", output: search, starts: [0, 750, 0]), [], "Other books are not this reply's passages")
        XCTAssertEqual(ChatPassageCapture.candidates(tool: "read_passage", output: #"{"error":"That section could not be read."}"#), [])
    }

    func testPassagesAreDistinctPlacesMostDirectFirstWithinTheSavedLimits() throws {
        func candidate(_ kind: ChatPassage.Kind, _ section: Int, _ start: Int, _ text: String, cut: Bool = false) -> ChatPassageCapture.Candidate {
            .init(kind: kind, section: section, chapter: "C\(section)", start: start, text: text, cut: cut)
        }
        let long = String(repeating: "长", count: 1000)
        let passages: ChatPassages? = try XCTUnwrap(ChatPassageCapture.passages([
            candidate(.search, 0, 10, "same words"), candidate(.search, 4, 10, "same words"),
            candidate(.search, 0, 10, "same words"),                       // The first place again.
            candidate(.read, 2, 0, long), candidate(.search, 5, 0, "e"), candidate(.search, 6, 0, "f"),
            candidate(.source, 9, 3, "block"), candidate(.search, 7, 0, "g"), candidate(.search, 8, 0, "h"),
            candidate(.read, 0, 10, "same words and the rest of the paragraph")], // The first place, read in full.
            edition: edition, cutoff: nil))
        XCTAssertEqual(passages?.excerpts.map { "\($0.kind.rawValue) \($0.section)" },
                       ["source 9", "read 0", "read 2", "search 4", "search 5", "search 6"])
        XCTAssertEqual(passages?.total, 8)
        XCTAssertEqual(passages?.isSample, true)
        XCTAssertEqual(passages?.excerpts[1].text, "same words and the rest of the paragraph", "The same place keeps its longer text")
        XCTAssertEqual(passages?.excerpts[2].text.count, ChatPassages.savedCharacters)
        XCTAssertEqual(passages?.excerpts[2].length, 1000)
        XCTAssertEqual(passages?.excerpts[2].isShortened, true)
        XCTAssertNil(ChatPassageCapture.passages([], edition: edition, cutoff: nil))
        XCTAssertEqual([ChatPassages.savedLimit, ChatPassages.savedCharacters, ChatPassages.previewCount, ChatPassages.previewCharacters], [6, 800, 3, 400])

        // What the list says about itself.
        XCTAssertNil(ChatPassagesView.preview(String(repeating: "a", count: 400)))
        XCTAssertEqual(ChatPassagesView.preview(String(repeating: "a", count: 401)), String(repeating: "a", count: 400) + "…")
        XCTAssertEqual(ChatPassagesView.heading(ChatPassages(edition: edition, cutoff: .init(section: 3, offset: 9, progress: 0.618), excerpts: [], total: 0)),
                       "Book passages shared for this reply, from the book up to your place then (62%).")
        XCTAssertEqual(ChatPassagesView.heading(ChatPassages(edition: edition, cutoff: nil, excerpts: [], total: 0)), "Book passages shared for this reply.")
    }

    func testOnlyTheAttemptThatAnsweredLeavesPassages() async throws {
        let sections = book(), drop = ChatError.interrupted

        // An interrupted round is asked again with the same transcript: one answer, its passages.
        let recovering = PassageProvider([.events([.toolCall(search(["logbook"])), .finished(truncated: false)]), .failure(drop),
                                          .events([.text("In the lamp room."), .finished(truncated: false)])])
        var session = ReaderChatSession(); session.retryPolicy = immediate; session.draft = "Where is the logbook?"
        session.send(settings: try settings(recovering), agentBook: agentBook(sections)) { self.page }
        try await eventually { !session.isSending && session.messages.count == 2 }
        XCTAssertEqual(recovering.requests.count, 3)
        let recovered = try XCTUnwrap(session.messages.last?.passages)
        assertSent(recovered, in: recovering.results(2), of: sections)
        XCTAssertEqual(recovered.excerpts.map(\.text), ["Mara found the logbook. "])

        // A provider that refuses tools answers without them: Leaf's own search was never accepted.
        let refusing = PassageProvider([.failure(ChatError.http(400))])
        session = ReaderChatSession()
        session.attachSelection(ReadingChatContext(title: "The Lamp", author: "", chapter: "Four", text: "Mara", source: "selection", locator: "here", progress: 0.62))
        session.draft = "Who is this?"
        session.send(settings: try settings(refusing), agentBook: agentBook(sections)) { nil }
        try await eventually { !session.isSending && session.messages.count == 2 }
        XCTAssertEqual(session.messages.last?.state, .complete)
        XCTAssertEqual(session.messages.last?.trace?.fellBack, true)
        XCTAssertNil(session.messages.last?.passages)

        // A failed reply has none, and the reply that replaces it starts from none.
        let failing = PassageProvider([.events([.toolCall(search(["logbook"])), .finished(truncated: false)]), .failure(ChatError.http(401)),
                                       .events([.text("I can only say she found it."), .finished(truncated: false)])])
        let retrySettings = try settings(failing)
        session = ReaderChatSession(); session.retryPolicy = immediate; session.draft = "Where is the logbook?"
        session.send(settings: retrySettings, agentBook: agentBook(sections)) { self.page }
        try await eventually { !session.isSending && session.messages.count == 2 }
        XCTAssertEqual(session.messages.last?.state, .failed)
        XCTAssertNil(session.messages.last?.passages)
        let failed = session.messages.last?.id
        session.retry(settings: retrySettings)
        try await eventually { !session.isSending && session.messages.last?.state == .complete }
        XCTAssertNotEqual(session.messages.last?.id, failed)
        XCTAssertNil(session.messages.last?.passages, "The earlier attempt's search does not belong to this answer")
        XCTAssertTrue(failing.results(2).isEmpty)

        // A reply that ended early is not a completed reply.
        let early = PassageProvider([.events([.toolCall(search(["logbook"])), .finished(truncated: false)]), .events([.text("In the"), .finished(truncated: true)])])
        session = ReaderChatSession(); session.draft = "Where is the logbook?"
        session.send(settings: try settings(early), agentBook: agentBook(sections)) { self.page }
        try await eventually { !session.isSending && session.messages.count == 2 }
        XCTAssertEqual(session.messages.last?.state, .stopped)
        XCTAssertNil(session.messages.last?.passages)

        // A search that found nothing, and a book whose replies keep no passages.
        let nothing = PassageProvider([.events([.toolCall(search(["zeppelin"])), .finished(truncated: false)]), .events([.text("Not mentioned so far."), .finished(truncated: false)])])
        session = ReaderChatSession(); session.draft = "Is there a zeppelin?"
        session.send(settings: try settings(nothing), agentBook: agentBook(sections)) { self.page }
        try await eventually { !session.isSending && session.messages.count == 2 }
        XCTAssertTrue(nothing.results(1).first?.output.contains("\"results\":[]") == true)
        XCTAssertEqual(session.messages.last?.state, .complete)
        XCTAssertNil(session.messages.last?.passages)
        let other = PassageProvider([.events([.toolCall(search(["logbook"])), .finished(truncated: false)]), .events([.text("In the lamp room."), .finished(truncated: false)])])
        session = ReaderChatSession(); session.draft = "Where is the logbook?"
        session.send(settings: try settings(other), agentBook: agentBook(sections, edition: nil)) { self.page }
        try await eventually { !session.isSending && session.messages.count == 2 }
        XCTAssertNil(session.messages.last?.passages)
    }

    func testTheAnswerIsSavedAloneWhenItsPassagesCannotBe() async throws {
        let sections = book(), directory = try temporaryFolder()
        let provider = PassageProvider([.events([.toolCall(search(["logbook"])), .finished(truncated: false)]), .events([.text("In the lamp room."), .finished(truncated: false)])])
        let session = ReaderChatSession(history: NoRoomForPassages(try ChatHistoryStore(directory: directory, conversation: edition)))
        session.draft = "Where is the logbook?"
        session.send(settings: try settings(provider), agentBook: agentBook(sections)) { self.page }
        try await eventually { !session.isSending && session.messages.count == 2 }
        XCTAssertEqual(session.notice, "Answer saved. Passages couldn’t be saved.")
        XCTAssertNil(session.historyError)
        XCTAssertEqual(session.messages.last?.state, .complete)
        XCTAssertNil(session.messages.last?.passages, "What is shown is what is saved")
        let saved = try ChatHistoryStore(directory: directory, conversation: edition).page(before: nil, after: nil, limit: 24).messages
        XCTAssertEqual(saved.map(\.text), ["Where is the logbook?", "In the lamp room."])
        XCTAssertNil(saved.last?.passages)
    }

    private func sample(_ text: String = "Mara found the logbook.") -> ChatPassages {
        ChatPassages(edition: edition, cutoff: .init(section: 3, offset: 24, progress: 0.62),
                     excerpts: [ChatPassage(kind: .search, section: 3, chapter: "Four", start: 0, length: text.utf16.count, text: text, cut: false)], total: 1)
    }

    func testRepliesSavedBeforePassagesAndPassagesThatCannotBeReadStillOpen() throws {
        // A reply as Leaf 1.47 saved it.
        let old = #"{"id":"0A0B0C0D-0000-4000-8000-000000000001","isUser":false,"text":"An older answer","state":"complete","trace":{"steps":["searched “Mara” (2)"],"fellBack":false}}"#
        let reply = try JSONDecoder().decode(ReaderChatMessage.self, from: Data(old.utf8))
        XCTAssertEqual(reply.text, "An older answer"); XCTAssertNil(reply.passages)
        XCTAssertEqual(reply.trace?.caption, "Leaf agent · searched “Mara” (2)")
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(reply), as: UTF8.self).contains("passages"), "A reply without passages is saved as before")

        var current = ReaderChatMessage(isUser: false, text: "An answer"); current.passages = sample()
        XCTAssertEqual(try JSONDecoder().decode(ReaderChatMessage.self, from: try JSONEncoder().encode(current)), current)

        // From another device or a later version: unknown kinds and damaged entries are
        // left out, sizes are bounded again, and the reply itself always opens.
        let long = String(repeating: "x", count: 5000)
        let entries = (0..<9).map { #"{"kind":"search","section":\#($0),"chapter":"C","start":0,"length":5000,"text":"\#(long)","cut":false}"# }
        let odd = #"{"id":"0A0B0C0D-0000-4000-8000-000000000002","isUser":false,"text":"A newer answer","state":"complete","passages":{"edition":"e","total":40,"cutoff":"soon","excerpts":[{"kind":"hologram","section":1,"chapter":"C","start":0,"length":4,"text":"text","cut":false},7,"#
            + entries.joined(separator: ",") + "]}}"
        let newer = try JSONDecoder().decode(ReaderChatMessage.self, from: Data(odd.utf8))
        XCTAssertEqual(newer.text, "A newer answer")
        XCTAssertEqual(newer.passages?.excerpts.map(\.section), [0, 1, 2, 3, 4, 5])
        XCTAssertEqual(newer.passages?.excerpts.map(\.text.count), Array(repeating: ChatPassages.savedCharacters, count: 6))
        XCTAssertEqual(newer.passages?.total, 40); XCTAssertNil(newer.passages?.cutoff)
        for damaged in [#""passages":"gone""#, #""passages":[1,2]"#, #""passages":{"excerpts":"none"}"#, #""passages":null"#] {
            let json = #"{"id":"0A0B0C0D-0000-4000-8000-000000000003","isUser":false,"text":"Still here","state":"complete",\#(damaged)}"#
            let message = try JSONDecoder().decode(ReaderChatMessage.self, from: Data(json.utf8))
            XCTAssertEqual(message.text, "Still here")
            XCTAssertTrue(message.passages?.isEmpty ?? true)
        }
    }

    func testPassagesStayWithTheirCompletedReplyThroughSyncAndGoWithIt() throws {
        let conversation = edition
        let phone = try ChatHistoryStore(directory: try temporaryFolder(), conversation: conversation)
        let tablet = try ChatHistoryStore(directory: try temporaryFolder(), conversation: conversation)
        let question = ReaderChatMessage(isUser: true, text: "Where is the logbook?")
        var answer = ReaderChatMessage(isUser: false, text: "In the lamp room."); answer.passages = sample()
        // The tablet saw the reply only while it was still arriving.
        let arriving = ReaderChatMessage(id: answer.id, isUser: false, text: "In the", state: .streaming)
        try phone.save([question, answer], draft: nil)
        try tablet.save([question, arriving], draft: nil)
        func replies(_ store: ChatHistoryStore) throws -> [ReaderChatMessage] { try store.export(conversation).messages.filter { !$0.isUser } }

        // Whichever copy the merge starts from, the completed reply keeps its passages.
        let phoneFirst = try phone.export(conversation).merged(with: try tablet.export(conversation))
        let tabletFirst = try tablet.export(conversation).merged(with: try phone.export(conversation))
        XCTAssertEqual(phoneFirst.messages.last, answer); XCTAssertEqual(tabletFirst.messages.last, answer)
        let stale = try tablet.export(conversation)
        try tablet.adopt(tabletFirst); try phone.adopt(tabletFirst)
        XCTAssertEqual(try replies(tablet), [answer]); XCTAssertEqual(try replies(phone), [answer])
        // A stale copy arriving later does not replace the completed reply.
        try phone.adopt(try phone.export(conversation).merged(with: stale))
        XCTAssertEqual(try replies(phone), [answer])

        // Clearing the conversation on one device removes the passages on the other, and a
        // copy from before the clear cannot bring them back.
        let before = try tablet.export(conversation)
        try phone.clear()
        try tablet.adopt(try tablet.export(conversation).merged(with: try phone.export(conversation)))
        XCTAssertTrue(try tablet.page(before: nil, after: nil, limit: 24).messages.isEmpty)
        try phone.adopt(before.merged(with: try phone.export(conversation)))
        XCTAssertTrue(try phone.page(before: nil, after: nil, limit: 24).messages.isEmpty)
        let merged = try JSONEncoder().encode(try phone.export(conversation).merged(with: before))
        XCTAssertFalse(String(decoding: merged, as: UTF8.self).contains("Mara found the logbook."), "A deleted reply's passages are not kept for syncing")
    }

    func testOpeningPassagesHoldsTheHistoryUntilTheReaderReturnsToTheBottom() {
        var state = ChatScrollFollowing()
        // The tap that opens the list is a touch that begins and ends without moving.
        state.beginDragging(); state.hold(); state.endDragging()
        XCTAssertFalse(state.followsLatest, "The list unfolds below; the bottom is not followed")
        state.updateAtBottom(false)
        XCTAssertFalse(state.followsLatest)
        // Showing more of a passage after sliding down to the end of the list.
        state.beginDragging(); state.updateAtBottom(true); state.endDragging()
        XCTAssertTrue(state.followsLatest)
        state.beginDragging(); state.hold(); state.endDragging()
        XCTAssertFalse(state.followsLatest)
        // Closing the list brings the bottom back into view, and following with it.
        state.updateAtBottom(false); state.beginDragging(); state.hold(); state.endDragging(); state.updateAtBottom(true)
        XCTAssertTrue(state.followsLatest)
        state.hold(); state.resume()
        XCTAssertTrue(state.followsLatest, "A new question follows its reply")

        // The history rises only as far as it takes to show what opened, and never so far
        // that the row the reader tapped leaves the top.
        let low = ChatHistoryHold(opener: 300...344)
        XCTAssertEqual(low.rise(growth: 40, viewport: 400), 0, "It fits under the row")
        XCTAssertEqual(low.rise(growth: 200, viewport: 400), 144, "Raised until its end shows")
        XCTAssertEqual(low.rise(growth: 900, viewport: 400), 300, "A long list starts under the row at the top")
        XCTAssertEqual(ChatHistoryHold(opener: nil).rise(growth: 900, viewport: 400), 0, "More of one passage unfolds in place")
        // A conversation shorter than the history sits at its bottom with empty room above.
        // Here that room is 60 points: the row moves up by it when the list outgrows the
        // history, and the content grows by 60 points less than the list is tall.
        let short = ChatHistoryHold(opener: 300...344, slack: 60)
        XCTAssertEqual(short.rise(growth: 840, viewport: 400), 240, "The row stops at the top, not the room above the conversation beyond it")
        XCTAssertEqual(short.rise(growth: 140, viewport: 400), 84, "Raised until the end of the list shows")
        XCTAssertEqual(short.rise(growth: 20, viewport: 400), 0, "The list fits once the room above is used")
        XCTAssertEqual(ChatHistoryHold(opener: 40...84, slack: 40).rise(growth: 900, viewport: 400), 0, "A row that lands at the top stays there")
    }

    func testALongHistoryKeepsEveryRepliesPassagesAndSendsNoneOfThem() throws {
        let store = try ChatHistoryStore(directory: try temporaryFolder(), conversation: edition)
        var messages: [ReaderChatMessage] = []
        for number in 1...100 {
            messages.append(ReaderChatMessage(isUser: true, text: "Question \(number)"))
            var answer = ReaderChatMessage(isUser: false, text: "Answer \(number)"); answer.passages = sample("Passage only reply \(number) was given.")
            messages.append(answer)
        }
        for start in stride(from: 0, to: messages.count, by: 40) { try store.save(Array(messages[start..<min(start + 40, messages.count)]), draft: nil) }
        var loaded: [ReaderChatMessage] = [], cursor: Int64?
        repeat {
            let page = try store.page(before: cursor, after: nil, limit: 48)
            loaded = page.messages + loaded; cursor = page.hasEarlier ? page.oldest : nil
        } while cursor != nil
        XCTAssertEqual(loaded.count, 200)
        XCTAssertEqual(loaded, messages)

        let session = ReaderChatSession(history: store)
        XCTAssertEqual(session.messages.count, ReaderChatSession.pageSize)
        XCTAssertEqual(session.messages.last?.passages?.excerpts.first?.text, "Passage only reply 100 was given.")
        while session.loadEarlier() { _ = session.releaseNewest() }
        XCTAssertEqual(session.messages.first?.text, "Question 1")
        XCTAssertEqual(session.messages[1].passages?.excerpts.first?.text, "Passage only reply 1 was given.")

        let request = ChatRequest.conversation(loaded + [ReaderChatMessage(isUser: true, text: "And now?")], earlierMessages: [], bookTools: true)
        XCTAssertFalse((request.turns.map(\.content) + [request.system]).contains { $0.contains("Passage only reply") })
        let plain = ChatRequest.conversation(Array(loaded.suffix(26)) + [ReaderChatMessage(isUser: true, text: "And now?")], earlierMessages: Array(loaded.prefix(48)))
        XCTAssertFalse((plain.turns.map(\.content) + [plain.system]).contains { $0.contains("Passage only reply") })
    }
}
