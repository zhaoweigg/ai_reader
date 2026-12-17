import Combine
import Foundation

/// The chat's write-only boundary to reading history.
@MainActor
final class AskLeafCounter {
    struct Source {
        let writer: any ReadingHistoryWriting
        let book: Book?
        let entry: QuestionRecord.Entry
        var progress: Double? = nil

        @MainActor func recording(outsideBook: Bool = false) -> AskLeafCounter? {
            let book = outsideBook ? nil : book
            guard writer.records(book?.fingerprint) else { return nil }
            return AskLeafCounter(writer: writer, book: book, entry: entry,
                                  progress: outsideBook || entry != .reader ? nil : progress)
        }
    }

    private let writer: any ReadingHistoryWriting
    private let card: HistoryBookCard?
    private let entry: QuestionRecord.Entry
    private let progress: Int?
    private let epoch: Int
    private let day: LocalDay
    private var changes: AnyCancellable?
    private var interrupted = false

    private init(writer: any ReadingHistoryWriting, book: Book?, entry: QuestionRecord.Entry, progress: Double?) {
        self.writer = writer
        self.entry = entry
        self.progress = progress.flatMap { $0.isFinite ? Int((min(1, max(0, $0)) * 20).rounded()) * 5 : nil }
        epoch = writer.epoch
        let day = LocalDay(Date())
        self.day = day
        card = book.map { HistoryBookCard(fingerprint: $0.fingerprint, title: $0.title, author: $0.author,
                                          format: $0.format, language: nil, firstRecorded: day, startedHere: $0.lastOpenedAt == nil) }
        // Revoking consent during a reply also fences it if consent is restored before it ends.
        changes = writer.changes.sink { [weak self] in
            guard let self else { return }
            if !self.canWrite { self.interrupted = true }
        }
    }

    private var canWrite: Bool {
        !interrupted && writer.epoch == epoch && writer.records(card?.fingerprint)
    }

    func beginQuestion(_ id: UUID, asked: QuestionRecord.Asked, dictated: Bool) -> Bool {
        guard canWrite, writer.beginQuestion(QuestionRecord(id: id, install: writer.install, day: day,
            book: card?.fingerprint, entry: entry, progress: progress, asked: asked, dictated: dictated,
            outcome: nil, tools: [:], attempts: [])) else { return false }
        if let card { writer.noteBook(card) }
        return true
    }

    func noteRecap() {
        guard canWrite else { return }
        if let card { writer.noteBook(card) }
        writer.noteRecap(book: card?.fingerprint, day: day, epoch: epoch)
    }

    func markStopped(_ id: UUID) {
        guard canWrite else { return }
        writer.updateQuestion(id, epoch: epoch) { $0.outcome = .stopped }
    }

    func attempt(_ id: UUID, provider: ChatProviderKind, model: String) -> Attempt? {
        guard canWrite else { return nil }
        return Attempt(provider: provider, model: model) { [self] outcome, attempt, tools in
            guard canWrite else { return }
            writer.updateQuestion(id, epoch: epoch) {
                $0.outcome = outcome
                $0.tools = tools
                $0.attempts.append(attempt)
            }
        }
    }

    @MainActor
    final class Attempt {
        private let start = ContinuousClock.now
        private var totals: QuestionRecord.Attempt
        private var tools: [String: Int] = [:]
        private let commit: (QuestionRecord.Outcome, QuestionRecord.Attempt, [String: Int]) -> Void

        init(provider: ChatProviderKind, model: String,
             commit: @escaping (QuestionRecord.Outcome, QuestionRecord.Attempt, [String: Int]) -> Void) {
            totals = .init(provider: provider.rawValue, model: model, seconds: nil, requests: 0, reported: 0, input: nil, output: nil)
            self.commit = commit
        }

        func requestStarted() { totals.requests += 1 }

        func requestFinished(_ usage: TokenUsage?) {
            guard let usage, !usage.isEmpty else { return }
            totals.reported += 1
            if let input = usage.input { totals.input = (totals.input ?? 0) + input }
            if let output = usage.output { totals.output = (totals.output ?? 0) + output }
        }

        private static let toolNames = Set((AgentTool.all + AgentTool.view + AgentTool.app + [.webSearch]).map(\.name))

        func usedTool(_ name: String) {
            tools[Self.toolNames.contains(name) ? name : "other", default: 0] += 1
        }

        func finish(_ outcome: QuestionRecord.Outcome) {
            let elapsed = start.duration(to: .now).components
            totals.seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
            commit(outcome, totals, tools)
        }
    }
}

extension QuestionRecord.Asked {
    init(_ intent: ReaderSelectionIntent) {
        switch intent {
        case .explain: self = .explain
        case .summarize: self = .summarize
        case .translate: self = .translate
        case .ask: self = .ownWords
        }
    }

    init(_ shortcut: ChatQuickPrompt) {
        if shortcut.normalized.prompt.isEmpty,
           let intent = shortcut.builtIn.flatMap(ReaderSelectionIntent.init(rawValue:)) {
            self.init(intent)
        } else {
            self = .shortcut
        }
    }
}
