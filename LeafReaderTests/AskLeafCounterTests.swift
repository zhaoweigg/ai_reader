import XCTest
@testable import LeafReader

@MainActor
private final class CounterAgent: @MainActor ToolChatProvider {
    var requests: [[AgentItem]] = []
    var streams: [AsyncThrowingStream<AgentEvent, Error>.Continuation] = []
    func streamAgent(system: String, items: [AgentItem], tools: [AgentTool], allowTools: Bool) -> AsyncThrowingStream<AgentEvent, Error> {
        requests.append(items)
        return AsyncThrowingStream { streams.append($0) }
    }
    func stream(_ request: ChatRequest) -> AsyncThrowingStream<ChatEvent, Error> {
        AsyncThrowingStream { stream in
            stream.yield(.text(request.system == RecapBuilder.instruction ? "1. The lamp was lit. [S1]" : "PRIVATE_ANSWER_84"))
            stream.yield(.finished(truncated: false))
            stream.finish()
        }
    }
    func finish(_ events: [AgentEvent]) {
        guard let stream = streams.last else { return XCTFail("Missing provider request") }
        events.forEach { stream.yield($0) }
        stream.finish()
    }
}

@MainActor
private final class CounterBookText: BookTextSource {
    let text = "PRIVATE_PASSAGE_31 shows a light. PRIVATE_SEARCH_62 ended here."
    func bookSectionCount() async throws -> Int { 1 }
    func bookSectionText(_ index: Int) async throws -> BookTextSection { .init(label: "PRIVATE_CHAPTER_48", text: text) }
    func bookBoundary(for locator: String) async throws -> BookTextBoundary? { nil }
}

@MainActor
private struct RejectingQuestionStorage: ChatHistoryStorage {
    let backing: ChatHistoryStore
    func page(before: Int64?, after: Int64?, limit: Int) throws -> ChatHistoryPage {
        try backing.page(before: before, after: after, limit: limit)
    }
    func loadDraft() throws -> String { try backing.loadDraft() }
    func loadSelectedContext() throws -> ReadingChatContext? { try backing.loadSelectedContext() }
    func remove(_ id: UUID) throws { try backing.remove(id) }
    func clear() throws { try backing.clear() }
    func save(_ messages: [ReaderChatMessage], draft: String?, selection: ChatDraftSelectionUpdate) throws {
        if messages.contains(where: \.isUser) { throw ChatHistoryError.write }
        try backing.save(messages, draft: draft, selection: selection)
    }
}

@MainActor
final class AskLeafCounterTests: XCTestCase {
    private let book = Book(id: UUID(), title: "Lamp", author: "Leaf Fixture", fileName: "lamp.epub", format: .epub, fingerprint: "lamp-fingerprint")
    private var passage: ReadingChatContext {
        .init(title: book.title, author: book.author, chapter: "PRIVATE_CHAPTER_48", text: "PRIVATE_PASSAGE_31",
              source: "selection", locator: "PRIVATE_LOCATOR_21", progress: 0.28)
    }
    private func fixture() throws -> (URL, ReadingHistoryStore, ReaderChatSession, AISettingsStore, CounterAgent) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let name = "AskLeafCounterTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }
        let store = ReadingHistoryStore(directory: ReadingHistoryStore.directory(in: root))
        store.setEnabled(true)
        let session = ReaderChatSession(directory: root.appendingPathComponent("Chat"), conversation: book.fingerprint)
        let agent = CounterAgent()
        let settings = AISettingsStore(defaults: defaults, providerOverride: agent)
        var configuration = settings.configuration
        configuration.recordTraces = false
        try settings.save(configuration, replacementKey: nil)
        return (root, store, session, settings, agent)
    }
    private func files(_ root: URL) throws -> [Data] {
        let directory = root.appendingPathComponent("ReadingHistory")
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("questions-") }
            .map { try Data(contentsOf: $0) }
    }
    private func questions(_ root: URL) throws -> [QuestionRecord] {
        struct Month: Decodable { let questions: [QuestionRecord] }
        return try files(root).flatMap { try JSONDecoder().decode(Month.self, from: $0).questions }
    }
    private func reader(_ store: any ReadingHistoryWriting) -> AskLeafCounter.Source {
        .init(writer: store, book: book, entry: .reader, progress: 0.28)
    }

    func testFailureRetryToolsTokensAndPrivacyWithTracesOff() async throws {
        let (root, store, chat, settings, agent) = try fixture()
        let source = CounterBookText()
        let index = BookTextIndex(source: source, directory: nil)
        let boundary = BookTextBoundary(section: 0, offset: source.text.utf16.count)
        let shortcut = ChatQuickPrompt(title: "PRIVATE_SHORTCUT_TITLE_17", prompt: "PRIVATE_SHORTCUT_BODY_77", builtIn: "explain")
        chat.draft = "PRIVATE_QUESTION_93"
        chat.attachSelection(passage)
        XCTAssertTrue(chat.applyQuickPrompt(shortcut.text(for: passage.text), kind: .init(shortcut)))
        chat.send(settings: settings, agentBook: { _ in .init(index: index, boundary: boundary) },
                  statistics: reader(store)) { nil }
        try await eventually { agent.streams.count == 1 }
        XCTAssertTrue(agent.requests[0].contains { item in
            if case .toolCalls(_, let calls) = item { return calls.contains { $0.id == "call_leaf_seed" } }
            return false
        }, "The automatic search ran")
        let accepted = try XCTUnwrap(questions(root).first)
        XCTAssertEqual(accepted.id, chat.messages.first(where: \.isUser)?.id)
        XCTAssertEqual(accepted.progress, 30)
        XCTAssertEqual(accepted.asked, .other)
        XCTAssertNil(accepted.outcome)

        agent.streams[0].finish(throwing: ChatError.http(403))
        try await eventually { !chat.isSending }
        XCTAssertEqual(try questions(root).first?.outcome, .failed)
        chat.retry(settings: settings)
        try await eventually { agent.streams.count == 2 }
        agent.finish([
            .toolCall(.init(id: "search", name: "search_book", arguments: #"{"terms":["PRIVATE_SEARCH_62"]}"#)),
            .toolCall(.init(id: "read", name: "read_passage", arguments: #"{"section":0,"position":0}"#)),
            // A model-generated name and an error payload must never become a stored tool.
            .toolCall(.init(id: "bad", name: "PRIVATE_TOOL_NAME_39", arguments: "{}")),
            .webSearch(nil), .webSearch("PRIVATE_WEB_SEARCH_19"),
            .usage(.init(input: 103, output: nil, cachedInput: 99)), .finished(truncated: false)
        ])
        try await eventually { agent.streams.count == 3 }
        agent.finish([.text("PRIVATE_ANSWER_84"), .usage(.init(input: 10, output: 6, reasoning: 5)), .finished(truncated: false)])
        try await eventually { !chat.isSending }
        XCTAssertEqual(chat.messages.last?.text, "PRIVATE_ANSWER_84")
        let sent = String(describing: agent.requests)
        for marker in ["PRIVATE_QUESTION_93", "PRIVATE_SHORTCUT_BODY_77", "PRIVATE_PASSAGE_31", "PRIVATE_SEARCH_62"] {
            XCTAssertTrue(sent.contains(marker), "Fixture sent the marker to the provider")
        }
        let records = try questions(root)
        XCTAssertEqual(records.count, 1)
        let resolved = try XCTUnwrap(records.first)
        XCTAssertEqual(resolved.id, accepted.id)
        XCTAssertEqual(resolved.day, accepted.day)
        XCTAssertEqual(resolved.outcome, .answered)
        XCTAssertEqual(resolved.tools, ["search_book": 1, "read_passage": 1, "web_search": 1])
        XCTAssertEqual(resolved.attempts.map(\.requests), [1, 2])
        XCTAssertEqual(resolved.attempts.map(\.reported), [0, 2])
        XCTAssertEqual(resolved.attempts.map(\.input), [nil, 113])
        XCTAssertEqual(resolved.attempts.map(\.output), [nil, 6])
        XCTAssertEqual(store.week(containing: accepted.day, rule: .init()).total, 0)
        XCTAssertEqual(store.week(containing: accepted.day, rule: .init()).activeDays, 0)
        for data in try files(root) {
            XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("PRIVATE_"))
        }
        chat.clear()
        XCTAssertEqual(try questions(root), records)
    }

    func testSaveFailureRestoresDraftWithoutRecordingAQuestion() async throws {
        let (root, store, _, settings, agent) = try fixture()
        let backing = try ChatHistoryStore(directory: root.appendingPathComponent("RejectingChat"), conversation: book.fingerprint)
        let chat = ReaderChatSession(history: RejectingQuestionStorage(backing: backing))
        chat.applyDictation("PRIVATE_UNSAVED_63")
        chat.send(settings: settings, statistics: reader(store)) { nil }
        try await eventually { !chat.isSending }
        XCTAssertNotNil(chat.historyError)
        XCTAssertEqual(chat.draft, "PRIVATE_UNSAVED_63")
        XCTAssertTrue(chat.messages.isEmpty)
        XCTAssertTrue(try questions(root).isEmpty)
        XCTAssertTrue(agent.requests.isEmpty)
    }

    func testToolRejectionAndPlainFallbackEachCountOneRequest() async throws {
        let (root, store, chat, settings, agent) = try fixture()
        chat.draft = "A plain answer will do"
        chat.send(settings: settings, statistics: reader(store)) { nil }
        try await eventually { agent.streams.count == 1 }
        agent.streams[0].finish(throwing: ChatError.http(400))
        try await eventually { !chat.isSending }
        let question = try XCTUnwrap(questions(root).first)
        XCTAssertEqual(question.outcome, .answered)
        XCTAssertEqual(question.attempts.count, 1)
        let attempt = try XCTUnwrap(question.attempts.first)
        XCTAssertEqual(attempt.requests, 2)
        XCTAssertEqual(attempt.reported, 0)
        XCTAssertNil(attempt.input)
        XCTAssertNil(attempt.output)
    }

    func testPauseExcludeAndClearFenceLateRepliesEvenWhenReenabled() async throws {
        for mode in ["pause", "exclude", "clear-book", "clear-all"] {
            let (root, store, chat, settings, agent) = try fixture()
            chat.draft = "An accepted question"
            chat.send(settings: settings, statistics: reader(store)) { nil }
            try await eventually { agent.streams.count == 1 }
            let accepted = try XCTUnwrap(questions(root).first)
            switch mode {
            case "pause": store.setPaused(true); store.setPaused(false)
            case "exclude": store.setLeftOut(book.fingerprint, true); store.setLeftOut(book.fingerprint, false)
            case "clear-book": try store.clear(book: book.fingerprint)
            default: try store.clearAll()
            }
            agent.finish([.text("Late reply"), .finished(truncated: false)])
            try await eventually { !chat.isSending }
            let expected = mode.hasPrefix("clear") ? [] : [accepted]
            XCTAssertEqual(try questions(root), expected, mode)
            XCTAssertEqual(chat.messages.last?.state, .complete)
        }
    }

    func testWaysOfAskingDictationResetAndUnreportedUsage() async throws {
        let (root, store, chat, settings, agent) = try fixture()
        let cases: [(ReaderChatSession) -> Void] = [
            { $0.prepareSelectionPrompt(.explain) },
            { $0.prepareSelectionPrompt(.translate) },
            { $0.prepareSelectionPrompt(.summarize) },
            { session in
                let shortcut = ChatQuickPrompt(title: "Explain", prompt: "Explain with a diagram", builtIn: "explain")
                _ = session.applyQuickPrompt(shortcut.text(for: self.passage.text), kind: .init(shortcut))
            },
            { $0.prepareSelectionPrompt(.explain); $0.draft += " Give an example." },
            { $0.applyDictation("Explain the lamp.") },
            { $0.applyDictation("Removed dictation"); $0.draft = ""; $0.draft = "Now typed." }
        ]
        let expected: [QuestionRecord.Asked] = [.explain, .translate, .summarize, .shortcut, .other, .ownWords, .ownWords]
        chat.draft = "Unsent"
        XCTAssertTrue(try questions(root).isEmpty)
        chat.draft = ""
        for (index, prepare) in cases.enumerated() {
            chat.attachSelection(passage)
            prepare(chat)
            chat.send(settings: settings, statistics: reader(store)) { nil }
            try await eventually { agent.streams.count == index + 1 }
            agent.finish([.text("Answer without usage"), .finished(truncated: index == 0)])
            try await eventually { !chat.isSending }
            let id = chat.messages.last(where: \.isUser)?.id
            let record = try XCTUnwrap(questions(root).first { $0.id == id })
            XCTAssertEqual(record.asked, expected[index])
            XCTAssertEqual(record.dictated, index == 5)
            XCTAssertEqual(record.outcome, index == 0 ? .cutShort : .answered)
            let attempt = try XCTUnwrap(record.attempts.first)
            XCTAssertEqual(attempt.requests, 1)
            XCTAssertEqual(attempt.reported, 0)
            XCTAssertNil(attempt.input)
            XCTAssertNil(attempt.output)
        }
    }

    func testSelectionMenuExplainAndSummarizeCountByIntentUntilEdited() async throws {
        let (root, store, chat, settings, agent) = try fixture()
        let cases: [(ReaderSelectionIntent, Bool, QuestionRecord.Asked)] = [
            (.explain, false, .explain), (.summarize, false, .summarize), (.explain, true, .ownWords)
        ]
        for (index, (intent, edit, expected)) in cases.enumerated() {
            chat.attachSelection(passage, prompt: intent.prompt(for: passage.text))
            if edit { chat.draft += " Give an example." }
            chat.send(settings: settings, statistics: reader(store)) { nil }
            try await eventually { agent.streams.count == index + 1 }
            agent.finish([.text("Answer"), .finished(truncated: false)])
            try await eventually { !chat.isSending }
            let id = chat.messages.last(where: \.isUser)?.id
            XCTAssertEqual(try questions(root).first(where: { $0.id == id })?.asked, expected)
        }
    }

    func testGeneralAndCompareAreOutsideABookAndRecapIsSeparate() async throws {
        let (root, store, chat, settings, agent) = try fixture()
        let outside = AskLeafCounter.Source(writer: store, book: nil, entry: .library)
        chat.draft = "General question"
        chat.send(settings: settings, statistics: outside) { nil }
        try await eventually { agent.streams.count == 1 }
        chat.stop()
        XCTAssertEqual(try questions(root).first?.outcome, .stopped)
        XCTAssertEqual(try questions(root).first?.attempts.first?.requests, 1)

        var second = book
        second.fingerprint = "second-edition"
        let compare = try XCTUnwrap(LibraryBookComparison.Question(first: book, second: second, topic: "PRIVATE_COMPARE_TOPIC_11"))
        chat.send(settings: settings, comparison: compare, statistics: .init(writer: store, book: book, entry: .library)) { nil }
        try await eventually { !chat.isSending }
        let records = try questions(root)
        XCTAssertEqual(records.count, 2)
        XCTAssertTrue(records.allSatisfy { $0.book == nil && $0.progress == nil && $0.entry == .library })

        let text = "PRIVATE_RECAP_PASSAGE_11. The lamp was lit."
        let marker = ReadingMarker(edition: book.fingerprint, locator: "somewhere", progress: 0.28, chapter: "Scene", readAt: Date())
        let recap = RecapSource(edition: book.fingerprint, stop: marker, cutoff: .init(section: 0, offset: text.utf16.count, progress: 0.28),
                               chapter: "Scene", blocks: RecapBuilder.blocks([.init(section: 0, chapter: "Scene", text: text)], limit: 2_000))
        chat.startRecap(settings: settings, coverage: "Scene", statistics: reader(store)) { _ in recap }
        try await eventually { !chat.isSending }
        XCTAssertNotNil(chat.messages.last?.recap)
        XCTAssertEqual(try questions(root), records)
        let summary = store.askLeaf(weekContaining: try XCTUnwrap(records.first?.day))
        XCTAssertEqual(summary.recaps, 1)
        XCTAssertEqual(summary.total, 2)
        XCTAssertEqual(summary.books.flatMap(\.days).reduce(0) { $0 + $1.questions }, 2)
        XCTAssertEqual(summary.asked.values.reduce(0, +), 2)
        for data in try files(root) {
            XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("PRIVATE_"))
        }
    }
}
