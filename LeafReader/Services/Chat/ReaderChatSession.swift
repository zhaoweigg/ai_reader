import Foundation
import UIKit

@MainActor
final class ReaderChatSession: ObservableObject {
    @Published private(set) var messages: [ReaderChatMessage] = []
    @Published var draft = "" {
        didSet {
            guard !restoring else { return }
            if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                preparedPrompt = nil; draftDictated = false
            }
            draftDirty = true; scheduleCheckpoint()
        }
    }
    @Published private(set) var selectedContext: ReadingChatContext?
    @Published private(set) var isSending = false {
        didSet {
            if isSending != oldValue { isSending ? holdInBackground() : releaseBackground() }
            updateRetention()
        }
    }
    @Published private(set) var error: String? { didSet { errorOpensSettings = false } }
    /// The error is about the AI connection, so it is shown with a way to AI settings.
    @Published private(set) var errorOpensSettings = false
    @Published private(set) var notice: String?
    @Published private(set) var historyError: String?
    @Published private(set) var clearCleanupError: String?
    /// The conversation has saved messages before the oldest loaded one.
    @Published private(set) var hasEarlierMessages = false
    /// The newest messages were let go while the reader was far back in the conversation.
    @Published private(set) var hasNewerMessages = false
    /// What the book search agent is doing, shown in place of “Thinking…”.
    @Published private(set) var activity: String?
    private let history: (any ChatHistoryStorage)?
    private var savedHistory: ChatHistoryStore? { history as? ChatHistoryStore }
    /// Where generated pictures are kept: beside the chat database, or a
    /// temporary folder for a conversation that is not saved.
    let imageDirectory: URL
    /// Why this reply's request went out without the image tool, if it did.
    private var imageRefusal: String?
    /// The rest of the app, which every chat's agent can read.
    private var app: ChatAppData?
    weak var comparisonLibrary: LibraryStore?
    private var agentBook: (@MainActor (ReadingChatContext) async throws -> ReadingAgentBook?)?
    /// The app screen this chat was opened from, which the agent reads with view tools.
    private var screen: ChatScreen?
    private var traceStore: AgentTraceStore?
    private var traceSource = (provider: "", model: "")
    private var agentLimits = AgentLimits()
    private var contextLimits = ReadingContextLimits()
    var retryPolicy = ChatRetryPolicy()
    private var activeRecorder: AgentTraceRecorder?
    private var recordTraces = false
    private var historyRequired = false
    private var historyReadable = true
    private var oldest: Int64?
    private var newest: Int64?
    /// Where each loaded message sits in the saved conversation, once that is known.
    private var sequences: [UUID: Int64] = [:]
    /// A conversation opens on this many of its latest messages, and a reply that
    /// finishes while the reader follows it brings the loaded messages back to it.
    static let pageSize = 24
    /// Messages added per step as the reader scrolls towards older or newer ones.
    static let stepSize = 12
    /// Most messages kept loaded. Every loaded message is laid out, so past this the
    /// far end is let go and loads again when the reader scrolls back to it.
    static let windowLimit = 72
    private var restoring = false
    private var draftDirty = false
    private var selectionDirty = false
    /// The prompt last put in the draft for the reader, so the next one can replace it.
    private typealias PreparedPrompt = (text: String, kind: QuestionRecord.Asked, editedKind: QuestionRecord.Asked)
    private var preparedPrompt: PreparedPrompt?
    private var draftDictated = false
    private var countedQuestion: (id: UUID, recording: AskLeafCounter?)?
    private var activeHistoryAttempt: AskLeafCounter.Attempt?
    private var recapHistorySource: AskLeafCounter.Source?
    private var pendingMessageIDs = Set<UUID>()
    private var checkpoint: Task<Void, Never>?
    private var generation = UUID()
    private var task: Task<Void, Never>?
    /// Streamed text reaches the history in batches: a reply arrives a few characters at
    /// a time, and re-laying the history out for each piece made scrolling it stutter.
    private var pendingText: (id: UUID, token: UUID, text: String)?
    private var pendingTextFlush: Task<Void, Never>?
    /// Set by the chat panel while the reader's finger or momentum moves the history, so
    /// new text waits instead of competing with the scroll for frames.
    var holdsStreamedText = false { didSet { if oldValue && !holdsStreamedText { flushPendingText() } } }
    /// The reader has slid away from the newest text (set by the panel): a finished
    /// reply then leaves every loaded message where it is.
    var keepsLoadedMessages = false
    static let streamBatchDelay: Duration = .milliseconds(80)
    static let streamHoldDelay: Duration = .milliseconds(1200)
    var canRetry: Bool { !isSending && !hasNewerMessages && messages.last?.isUser == false && messages.last?.state != .complete }
    /// iOS suspends Leaf seconds after it leaves the screen and cuts its connections. A reply keeps
    /// running for the short extra time iOS grants, and one cut off there continues on return.
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var lifecycleObservers: [NSObjectProtocol] = []
    private var backgroundedDuringReply = false
    private var resumeOnForeground = false { didSet { updateRetention() } }
    private var retentionChanged: ((Bool) -> Void)?
    private static let conversations = ChatSessionRegistry<ReaderChatSession>()
    private static let streamingSessions = NSHashTable<ReaderChatSession>.weakObjects()

    static func hasStreamingReply(in directory: URL) -> Bool {
        let path = directory.standardizedFileURL.resolvingSymlinksInPath().path
        return streamingSessions.allObjects.contains {
            $0.isSending && $0.imageDirectory.standardizedFileURL.resolvingSymlinksInPath().path == path
        }
    }

    /// Library, other tabs and the reader reopen the same live request instead
    /// of interpreting its saved streaming checkpoint as an interrupted reply.
    static func conversation(directory: URL?, id: String) -> ReaderChatSession {
        guard let directory else { return ReaderChatSession(directory: nil, conversation: id) }
        let key = ChatSessionKey(directory: directory, conversation: id)
        let session = conversations.session(for: key) { ReaderChatSession(directory: directory, conversation: id) }
        session.retentionChanged = { [weak session] active in
            guard let session else { return }
            conversations.setActive(active, session: session, for: key)
        }
        session.updateRetention()
        return session
    }
    private func updateRetention() { retentionChanged?(isSending || resumeOnForeground) }
    /// Held strongly: the continue must still have the settings the question was asked with.
    private var replySettings: AISettingsStore?
    var appInBackground: () -> Bool = { UIApplication.shared.applicationState == .background }
    static let resumedNotice = "Leaf left the screen during this reply, so it was asked again."
    var canSaveHistory: Bool { history != nil && historyReadable }

    init(history: (any ChatHistoryStorage)? = nil, imageDirectory: URL? = nil) {
        self.history = history; historyRequired = history != nil
        self.imageDirectory = imageDirectory ?? (history as? ChatHistoryStore)?.imageDirectory
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("LeafChatImages/\(UUID())", isDirectory: true)
        let center = NotificationCenter.default
        lifecycleObservers = [
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.appDidEnterBackground() }
            },
            center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.appWillEnterForeground() }
            }
        ]
        if let history {
            do { draft = try history.loadDraft(); selectedContext = try history.loadSelectedContext(); apply(try history.page(before: nil, after: nil, limit: Self.pageSize)); restoredNotice() }
            catch { historyReadable = false; historyError = ChatHistoryError.unreadable.localizedDescription }
        }
    }
    convenience init(directory: URL?, conversation: String) {
        do {
            guard let directory else { throw ChatHistoryError.unavailable }
            let store = try ChatHistoryStore(directory: directory, conversation: conversation)
            #if DEBUG
            UITestChatHistory.seed(store)
            #endif
            self.init(history: store, imageDirectory: directory.appendingPathComponent("Images", isDirectory: true))
        } catch {
            self.init(); historyRequired = true; historyReadable = false; historyError = ChatHistoryError.unavailable.localizedDescription
        }
    }
    // The history is one conversation the reader scrolls through. The loaded messages
    // are a stretch of it: older ones join above as the reader scrolls back, and a
    // stretch that grows past `windowLimit` lets go of its far end.

    /// Adds the messages before the oldest loaded one above it. True when some were added.
    @discardableResult func loadEarlier() -> Bool {
        guard let history, historyReadable, hasEarlierMessages, let oldest else { return false }
        do {
            let page = try history.page(before: oldest, after: nil, limit: Self.stepSize)
            let known = Set(messages.map(\.id)), added = page.messages.filter { !known.contains($0.id) }
            remember(page)
            self.oldest = page.oldest ?? oldest; hasEarlierMessages = page.hasEarlier
            guard !added.isEmpty else { return false }
            messages.insert(contentsOf: added, at: 0)
            return true
        } catch { historyReadable = false; historyError = ChatHistoryError.unreadable.localizedDescription; return false }
    }
    /// Adds the messages after the newest loaded one below it, after `releaseNewest`
    /// let them go. True when some were added.
    @discardableResult func loadNewer() -> Bool {
        guard let history, historyReadable, hasNewerMessages, !isSending, let newest else { return false }
        do {
            let page = try history.page(before: nil, after: newest, limit: Self.stepSize)
            let known = Set(messages.map(\.id)), added = page.messages.filter { !known.contains($0.id) }
            remember(page)
            self.newest = page.newest ?? newest; hasNewerMessages = page.hasNewer
            messages.append(contentsOf: added)
            // The end of the conversation is back, and with it an unfinished reply's Retry.
            if !hasNewerMessages { restoredNotice() }
            return !added.isEmpty
        } catch { historyReadable = false; historyError = ChatHistoryError.unreadable.localizedDescription; return false }
    }
    /// Shows the conversation's latest messages again, wherever the reader had got to.
    func loadLatest() {
        guard !isSending, flush(), let history else { return }
        do { apply(try history.page(before: nil, after: nil, limit: Self.pageSize)); restoredNotice() }
        catch { historyReadable = false; historyError = ChatHistoryError.unreadable.localizedDescription }
    }
    /// A reply in flight and anything not saved yet stay loaded.
    private var canRelease: Bool {
        history != nil && historyReadable && !isSending && !resumeOnForeground && pendingMessageIDs.isEmpty && pendingQuestion == nil
    }
    /// How many messages must go to leave room for the next step.
    private var excess: Int { messages.count + Self.stepSize - Self.windowLimit }
    /// Lets go of the newest loaded messages, far below a reader near the oldest ones.
    @discardableResult func releaseNewest() -> Bool {
        let count = excess
        guard count > 0, count < messages.count, canRelease, let cursor = sequences[messages[messages.count - count - 1].id] else { return false }
        for message in messages.suffix(count) { sequences[message.id] = nil }
        messages.removeLast(count); newest = cursor; hasNewerMessages = true
        restoredNotice()
        return true
    }
    /// Lets go of the oldest loaded messages, far above a reader on the way back down.
    @discardableResult func releaseOldest() -> Bool {
        let count = excess
        guard count > 0, count < messages.count, canRelease, let cursor = sequences[messages[count].id] else { return false }
        for message in messages.prefix(count) { sequences[message.id] = nil }
        messages.removeFirst(count); oldest = cursor; hasEarlierMessages = true
        return true
    }
    private func apply(_ page: ChatHistoryPage) {
        sequences = [:]; remember(page)
        messages = page.messages; oldest = page.oldest; newest = page.newest
        hasEarlierMessages = page.hasEarlier; hasNewerMessages = page.hasNewer
    }
    private func remember(_ page: ChatHistoryPage) {
        for (message, sequence) in zip(page.messages, page.sequences) { sequences[message.id] = sequence }
    }
    private func restoredNotice() {
        notice = canRetry ? Self.unfinishedNotice : nil
    }
    private func setSavedDraft(_ value: String) {
        restoring = true; draft = value; restoring = false; draftDirty = false
    }
    private func save(_ values: [ReaderChatMessage], draft: String? = nil, selection: ChatDraftSelectionUpdate = .unchanged) -> Bool {
        guard historyReadable else { return false }
        guard let history else { return !historyRequired }
        do { try history.save(values, draft: draft, selection: selection); historyError = nil; return true }
        catch {
            // The answer matters more than its passages: when both cannot be saved
            // together, the answer is saved alone and the reader is told.
            let answers = values.map { value in var copy = value; copy.passages = nil; return copy }
            if answers != values, (try? history.save(answers, draft: draft, selection: selection)) != nil {
                for index in messages.indices where messages[index].passages != nil && answers.contains(where: { $0.id == messages[index].id }) {
                    messages[index].passages = nil
                }
                historyError = nil; notice = Self.passagesNotSavedNotice
                return true
            }
            historyError = ChatHistoryError.write.localizedDescription; return false
        }
    }
    static let passagesNotSavedNotice = "Answer saved. Passages couldn’t be saved."
    @discardableResult func flush() -> Bool {
        flushPendingText()
        checkpoint?.cancel(); checkpoint = nil
        guard historyReadable, history != nil || !historyRequired else { return false }
        defer { if !isSending { try? savedHistory?.finishImageCleanup(in: imageDirectory) } }
        guard !pendingMessageIDs.isEmpty || draftDirty || selectionDirty else {
            return historyError == nil || save([], draft: draft)
        }
        guard save(messages.filter { pendingMessageIDs.contains($0.id) }, draft: draftDirty ? draft : nil, selection: selectionDirty ? .set(selectedContext) : .unchanged) else { return false }
        pendingMessageIDs = []; draftDirty = false; selectionDirty = false
        return true
    }
    private func changed(_ message: ReaderChatMessage) {
        guard history != nil else { return }
        pendingMessageIDs.insert(message.id)
        scheduleCheckpoint()
    }
    private func scheduleCheckpoint() {
        guard history != nil, checkpoint == nil else { return }
        // A fixed interval checkpoints long streams; a continuous stream must not
        // postpone every write until completion, as a debounce would.
        checkpoint = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(500)); self?.flush() } catch { }
        }
    }
    private func refreshLatest() {
        guard let history, pendingMessageIDs.isEmpty else { return }
        do {
            let page = try history.page(before: nil, after: nil, limit: Self.pageSize)
            // While the reader is on earlier text nothing loaded is taken away: rows
            // leaving above them would slide what they are reading out from under them.
            // Only where the new exchange was saved is noted, so it can be let go later.
            if keepsLoadedMessages, !hasNewerMessages, page.messages.last?.id == messages.last?.id { remember(page); newest = page.newest }
            // Following the reply: the loaded messages go back to one page of the latest.
            else { apply(page) }
        } catch { historyReadable = false; historyError = ChatHistoryError.unreadable.localizedDescription }
    }

    func attachSelection(_ context: ReadingChatContext, prompt: String = "") {
        guard !context.isEmpty else { return }
        selectedContext = context.bounded(); selectionDirty = true
        if !prompt.isEmpty {
            draft = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? prompt : draft + "\n\n" + prompt
            preparedPrompt = ReaderSelectionIntent.allCases.first { $0.prompt(for: context.text) == prompt }
                .map { (prompt, .init($0), .ownWords) }
        }
        flush()
    }
    /// Attaches a passage with a request that is complete in itself, such as Translate.
    /// True when that request is the whole draft and no reply is in flight, so the
    /// caller can send it; otherwise it stays a draft beside what the reader wrote.
    func attachSelection(_ context: ReadingChatContext, sending intent: ReaderSelectionIntent) -> Bool {
        guard !context.isEmpty, intent != .ask else { return false }
        let passage = context.bounded()
        selectedContext = passage; selectionDirty = true
        prepareSelectionPrompt(intent)
        return !isSending && draft.trimmingCharacters(in: .whitespacesAndNewlines) == intent.prompt(for: passage.text)
    }
    func attachLiveSelection(_ context: ReadingChatContext?, chatIsPresented: Bool) {
        guard chatIsPresented, let context, !context.isEmpty else { return }
        let bounded = context.bounded()
        guard selectedContext != bounded else { return }
        selectedContext = bounded; selectionDirty = true
        // Selection handles can send many updates. Show the quote immediately,
        // but checkpoint the final snapshot without writing on every handle move.
        scheduleCheckpoint()
    }
    func removeSelection() { selectedContext = nil; selectionDirty = true; flush() }

    func applyDictation(_ text: String) {
        if draft != text && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { draftDictated = true }
        draft = text
    }

    func prepareSelectionPrompt(_ intent: ReaderSelectionIntent) {
        guard let selection = selectedContext, intent != .ask else { return }
        prepare(intent.prompt(for: selection.text), kind: .init(intent), about: selection)
    }
    /// Puts a quick prompt about the selected text in the draft, after anything the
    /// reader has typed. True when no reply is in flight, so the caller can send the
    /// draft at once; otherwise it waits there for the reader to send.
    func applyQuickPrompt(_ prompt: String, kind: QuestionRecord.Asked = .shortcut) -> Bool {
        let prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let selection = selectedContext, !prompt.isEmpty else { return false }
        prepare(prompt, kind: kind, about: selection)
        return !isSending
    }
    /// A prepared prompt replaces the one prepared before it instead of piling up.
    private func prepare(_ prompt: String, kind: QuestionRecord.Asked, about selection: ReadingChatContext) {
        let current = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let presets = ([preparedPrompt?.text].compactMap { $0 } + [ReaderSelectionIntent.explain, .summarize, .translate].map { $0.prompt(for: selection.text) }).filter { !$0.isEmpty }
        if current.isEmpty || presets.contains(current) { draft = prompt }
        else if let previous = presets.first(where: { current.hasSuffix("\n\n" + $0) }) {
            draft = String(current.dropLast(previous.count)) + prompt
        }
        else if !current.hasSuffix(prompt) { draft += "\n\n" + prompt }
        preparedPrompt = (prompt, kind, .other)
        flush()
    }

    func send(settings: AISettingsStore, missingContextNotice: String? = "No readable page text was found. This question is sent without a passage; you can paste one yourself.", app: ChatAppData? = nil, agentBook: (@MainActor (ReadingChatContext) async throws -> ReadingAgentBook?)? = nil, screen: ChatScreen? = nil, traces: AgentTraceStore? = nil, comparison: LibraryBookComparison.Question? = nil, statistics: AskLeafCounter.Source? = nil, context: @escaping @MainActor () async throws -> ReadingChatContext?) {
        let question = comparison?.text ?? draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isSending, !question.isEmpty else { return }
        guard flush() else { return }
        guard question.count <= 4000 else { error = "Keep your question under 4,000 characters."; return }
        let provider: (any ChatProvider)?
        do { provider = comparison == nil ? try settings.provider() : nil }
        catch { fail(error, error.localizedDescription); return }
        let configuration = settings.configuration
        let sharePage = configuration.sharePage
        replySettings = settings
        recap = nil; recapInput = nil
        // Retries reuse the book access of the reader that sent the question.
        if comparison == nil {
            self.app = app; self.agentBook = agentBook; self.screen = screen; traceStore = traces
        }
        adopt(configuration)
        let selected = selectedContext
        let recording = statistics?.recording(outsideBook: comparison != nil)
        let asked: QuestionRecord.Asked
        if comparison == nil, let preparedPrompt, question.contains(preparedPrompt.text) {
            asked = question == preparedPrompt.text ? preparedPrompt.kind : preparedPrompt.editedKind
        } else { asked = .ownWords }
        let dictated = comparison == nil && draftDictated
        if hasNewerMessages { loadLatest(); guard historyError == nil else { return } }
        start { [weak self] token in
            guard let self, self.generation == token else { return }
            // The question and a reply placeholder show at once. Reading the page and
            // looking through the book can take seconds; they attach to the question
            // before the request leaves, and the placeholder names what is happening.
            var message = ReaderChatMessage(isUser: true, text: question)
            message.comparison = comparison
            let nextDraft = comparison == nil && self.draft.trimmingCharacters(in: .whitespacesAndNewlines) == question ? "" : self.draft
            let priorDraft = self.draft
            self.messages.append(message)
            let replyID = self.appendReply()
            self.pendingQuestion = (message.id, replyID, priorDraft, self.preparedPrompt, self.draftDictated)
            self.setSavedDraft(nextDraft)
            if nextDraft.isEmpty { self.preparedPrompt = nil; self.draftDictated = false }
            do {
                var snapshot: ReadingChatContext?
                if comparison == nil && sharePage {
                    if let selected { snapshot = selected }
                    else { self.activity = "Reading the page…"; snapshot = try await context()?.bounded() }
                }
                try Task.checkCancellation()
                guard self.generation == token, let index = self.messages.firstIndex(where: { $0.id == message.id }) else { return }
                self.activity = nil
                self.messages[index].context = snapshot
                let nextSelection = comparison == nil && self.selectedContext == selected ? nil : self.selectedContext
                guard self.save([self.messages[index]], draft: nextDraft, selection: .set(nextSelection)) else {
                    self.withdrawPending(); self.isSending = false; self.task = nil; return
                }
                self.pendingQuestion = nil
                let counted = self.history != nil && recording?.beginQuestion(message.id, asked: asked, dictated: dictated) == true
                self.countedQuestion = (message.id, counted ? recording : nil)
                self.selectedContext = nextSelection; self.selectionDirty = false
                if comparison == nil {
                    if !sharePage && selected != nil { self.notice = "Selected text was not sent because passage sharing is off." }
                    if sharePage && (snapshot?.isEmpty ?? true) { self.notice = missingContextNotice }
                }
                await self.respond(provider: provider, token: token, configuration: configuration, replyID: replyID)
            } catch {
                guard self.generation == token else { return }
                self.withdrawPending()
                self.fail(error, self.errorMessage(error)); self.isSending = false
            }
        }
    }
    /// A question whose passage is still being gathered: nothing has left the device.
    private var pendingQuestion: (question: UUID, reply: UUID, draft: String,
                                  prepared: PreparedPrompt?, dictated: Bool)?
    private func appendReply() -> UUID {
        let id = UUID()
        messages.append(ReaderChatMessage(id: id, isUser: false, text: "", state: .streaming))
        return id
    }
    /// Drops an unsent question and its placeholder and gives the draft back.
    private func withdrawPending() {
        guard let pending = pendingQuestion else { return }
        pendingQuestion = nil; activity = nil
        messages.removeAll { $0.id == pending.question || $0.id == pending.reply }
        setSavedDraft(pending.draft)
        preparedPrompt = pending.prepared; draftDictated = pending.dictated
    }

    func retry(settings: AISettingsStore, statistics: AskLeafCounter.Source? = nil) {
        guard canRetry, flush() else { return }
        do {
            let question = messages.last(where: \.isUser)
            let isComparison = question?.comparison != nil
            let provider = isComparison ? nil : try settings.provider()
            replySettings = settings
            if let id = messages.last?.id { try history?.remove(id) }
            if history == nil { ChatImageStore.remove(messages.last?.images ?? [], in: imageDirectory) }
            try? savedHistory?.finishImageCleanup(in: imageDirectory)
            messages.removeLast() // Retain the original question and passage snapshot.
            let configuration = settings.configuration
            adopt(configuration)
            if let question, question.id != countedQuestion?.id {
                // An older or synced turn can only update an existing local count.
                countedQuestion = (question.id, statistics?.recording(outsideBook: isComparison))
            }
            start { [weak self] token in await self?.respond(provider: provider, token: token, configuration: configuration) }
        } catch { fail(error, error.localizedDescription) }
    }

    func stop() {
        let waitingToResume = resumeOnForeground
        resumeOnForeground = false
        if waitingToResume && !isSending {
            if let countedQuestion { countedQuestion.recording?.markStopped(countedQuestion.id) }
            notice = "Response stopped."; flush()
        }
        guard isSending else { return }
        flushPendingText()
        generation = UUID(); task?.cancel(); task = nil; isSending = false
        finishHistoryAttempt(.stopped)
        // A recap has nothing in the conversation until it is complete: stopping one leaves no trace.
        if recapIsRunning { recap = nil; recapInput = nil; activity = nil; flush(); return }
        if let recorder = activeRecorder {
            recorder.failed("Response stopped.", outcome: .stopped)
            recordTrace(recorder.finish(outcome: .stopped)); activeRecorder = nil
        }
        if pendingQuestion != nil { withdrawPending(); flush(); return }
        if let last = messages.indices.last, messages[last].state == .streaming { messages[last].state = .stopped; changed(messages[last]) }
        notice = "Response stopped."
        flush(); refreshLatest()
    }
    /// Dismissal saves the view's draft and passage; only Stop/Clear cancels a reply.
    func close() { flush() }

    // MARK: Recap of the last scene

    /// What the recap card above the composer shows. A recap enters the conversation
    /// only when it is complete and every point is tied to text that was sent.
    enum RecapState: Equatable {
        /// Cannot be asked for yet, with why; `settings` when AI settings can fix it.
        case unavailable(String, settings: Bool)
        /// Being written, from text that ends before `coverage`.
        case running(coverage: String)
        /// Did not complete. `retry` when the same bounded text can be sent again.
        case failed(String, retry: Bool)
    }
    @Published private(set) var recap: RecapState?
    /// The bounded text of the recap being made; a retry sends exactly this again.
    private var recapInput: RecapSource?
    static let recapQuestion = "Recap the last scene"
    var recapIsRunning: Bool { if case .running = recap { return true } else { return false } }

    /// Says why a recap the reader asked for cannot be made.
    func declineRecap(_ reason: String, settings: Bool = false) {
        guard !isSending else { return }
        recap = .unavailable(reason, settings: settings); recapInput = nil
    }
    /// Takes the card down; a recap in flight is cancelled and leaves nothing behind.
    func dismissRecap() {
        if recapIsRunning { stop() } else { recap = nil; recapInput = nil }
    }
    /// The book, the reader's stop or the permission to share changed: a recap in flight
    /// is cancelled, and a failed one can no longer be sent again.
    func invalidateRecap(because reason: String? = nil) {
        guard recap != nil else { return }
        let running = recapIsRunning
        dismissRecap()
        if running, let reason { notice = reason }
    }
    /// Asks the provider for a recap of the text `source` returns, which must end before
    /// the reader's stop named by `coverage`. `source` receives the most characters it may return.
    func startRecap(settings: AISettingsStore, coverage: String, statistics: AskLeafCounter.Source? = nil, source: @escaping @MainActor (Int) async throws -> RecapSource) {
        guard !isSending else { return }
        recapHistorySource = statistics
        runRecap(settings: settings, coverage: coverage, input: nil, source: source)
    }
    /// Sends the same bounded text again after a failure.
    func retryRecap(settings: AISettingsStore) {
        guard case .failed(_, true) = recap, let input = recapInput else { return }
        runRecap(settings: settings, coverage: input.stop.label, input: input, source: nil)
    }
    private func runRecap(settings: AISettingsStore, coverage: String, input: RecapSource?, source: (@MainActor (Int) async throws -> RecapSource)?) {
        guard !isSending, flush() else { return }
        error = nil; notice = nil
        let provider: any ChatProvider
        do {
            let configured = try settings.provider()
            if var subscription = configured as? ChatGPTSubscriptionProvider {
                subscription.imageGeneration = false
                provider = subscription
            } else {
                provider = configured
            }
        }
        catch { recap = .unavailable(error.localizedDescription, settings: true); return }
        guard settings.configuration.sharePage else { recap = .unavailable(RecapError.sharingOff.localizedDescription, settings: true); return }
        adopt(settings.configuration)
        if hasNewerMessages { loadLatest(); guard historyError == nil else { return } }
        let limit = min(RecapPolicy.windowCharacters, contextLimits.characters)
        let recording = recapHistorySource?.recording()
        // Shown at once, before any text has been read from the book.
        recap = .running(coverage: coverage); recapInput = input
        start { [weak self] token in
            guard let self else { return }
            do {
                let bounded: RecapSource
                if let input { bounded = input } else if let source { bounded = try await source(limit) } else { throw RecapError.noStop }
                try Task.checkCancellation()
                guard self.generation == token else { return }
                self.recapInput = bounded
                let request = RecapBuilder.request(bounded)
                // A fresh request without tools, history or the page: only the bounded text.
                let answer = try await ChatRetryBudget(policy: self.retryPolicy).run(round: 1, onRetry: {}) { attempt in
                    // The sharing switch is read again for every request that leaves.
                    guard settings.configuration.sharePage else { throw RecapError.sharingOff }
                    var text = ""
                    for try await event in provider.stream(request) {
                        try Task.checkCancellation()
                        attempt.received = true
                        guard self.generation == token else { throw CancellationError() }
                        switch event {
                        case .text(let part):
                            text += part
                            guard text.count <= 20_000 else { throw ChatError.tooLarge }
                        case .finished: return text
                        case .imageStarted, .image, .imageToolRefused: break
                        }
                    }
                    throw ChatError.interrupted
                }
                guard self.generation == token else { return }
                // Points that name no block that was sent are dropped before anything shows.
                guard let checked = RecapBuilder.recap(from: answer, source: bounded) else { throw RecapError.unsupportedAnswer }
                let question = ReaderChatMessage(isUser: true, text: Self.recapQuestion)
                var reply = ReaderChatMessage(isUser: false, text: RecapBuilder.text(checked.recap))
                reply.recap = checked.recap; reply.passages = checked.passages
                self.messages.append(contentsOf: [question, reply])
                self.changed(question); self.changed(reply)
                recording?.noteRecap()
                self.recap = nil; self.recapInput = nil
            } catch {
                guard self.generation == token else { return }
                let reason = (error as? RecapError) ?? (ChatRetryBudget.cancelled(error) ? .cancelled : nil)
                switch reason {
                case .cancelled: self.recap = nil; self.recapInput = nil
                case .sharingOff: self.recap = .unavailable(RecapError.sharingOff.localizedDescription, settings: true); self.recapInput = nil
                case .some(let reason) where reason != .unsupportedAnswer: self.recap = .failed(reason.localizedDescription, retry: false); self.recapInput = nil
                default: self.recap = .failed(reason?.localizedDescription ?? self.errorMessage(error), retry: self.recapInput != nil)
                }
            }
            if self.generation == token { self.activity = nil; self.isSending = false; self.task = nil; self.flush(); self.refreshLatest() }
        }
    }

    func appDidEnterBackground() {
        if isSending { backgroundedDuringReply = true }
    }
    func appWillEnterForeground() {
        guard resumeOnForeground else { return }
        resumeOnForeground = false
        resumeInterruptedReply()
    }
    private func holdInBackground() {
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Ask Leaf reply") { [weak self] in
            MainActor.assumeIsolated { self?.releaseBackground() }
        }
    }
    private func releaseBackground() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask); backgroundTask = .invalid
    }
    /// Asks the interrupted question again, as Retry does, once Leaf is back on screen.
    private func resumeInterruptedReply() {
        guard let settings = replySettings, canRetry, error == nil else { return }
        retry(settings: settings)
        if isSending { notice = Self.resumedNotice }
    }
    func clear(traces: AgentTraceStore? = nil) {
        stop(); checkpoint?.cancel(); checkpoint = nil
        generation = UUID()
        guard history != nil || !historyRequired else { return }
        let traces = traces ?? traceStore
        do {
            if let savedHistory {
                try savedHistory.clear(queueTraceCleanup: traces != nil)
            } else {
                try history?.clear()
                if history == nil { ChatImageStore.remove(messages.flatMap { $0.images ?? [] }, in: imageDirectory) }
            }
            pendingMessageIDs = []; setSavedDraft(""); selectedContext = nil; selectionDirty = false
            preparedPrompt = nil; draftDictated = false; countedQuestion = nil; recapHistorySource = nil
            messages = []; error = nil; notice = nil; historyReadable = true; historyError = nil
            recap = nil; recapInput = nil
            oldest = nil; newest = nil; sequences = [:]; hasEarlierMessages = false; hasNewerMessages = false
            finishClearCleanup(traces: traces)
        } catch { historyError = "The saved conversation could not be cleared. Your history has been kept. Try again." }
    }

    func finishClearCleanup(traces: AgentTraceStore?) {
        guard let savedHistory else { return }
        var traceFailure = false
        if let traces {
            do { try savedHistory.finishTraceCleanup(using: traces) }
            catch { traceFailure = true }
        }
        let picturesFinished = try? savedHistory.finishImageCleanup(in: imageDirectory)
        if traceFailure || picturesFinished == nil {
            clearCleanupError = "Some local pictures or agent traces could not be deleted."
        } else if picturesFinished == false {
            clearCleanupError = "Picture cleanup will finish after active replies end."
        } else {
            clearCleanupError = nil
        }
    }

    private func recordTrace(_ trace: AgentTrace) {
        guard let traceStore else { return }
        // A new trace must not enter a conversation with a pending trace deletion.
        // Retry the old deletion first, so a later cleanup cannot remove this reply.
        do {
            try savedHistory?.finishTraceCleanup(using: traceStore)
            traceStore.add(trace)
        } catch {
            clearCleanupError = "Agent traces could not be deleted. This reply’s trace was not saved."
        }
    }
    deinit {
        task?.cancel(); checkpoint?.cancel(); pendingTextFlush?.cancel()
        lifecycleObservers.forEach(NotificationCenter.default.removeObserver)
        if backgroundTask != .invalid { let task = backgroundTask; Task { @MainActor in UIApplication.shared.endBackgroundTask(task) } }
    }

    private func start(_ operation: @escaping @MainActor (UUID) async -> Void) {
        error = nil; notice = nil; backgroundedDuringReply = appInBackground(); resumeOnForeground = false; isSending = true
        Self.streamingSessions.add(self)
        let token = UUID(); generation = token
        task = Task { await operation(token) }
    }
    private func respond(provider: (any ChatProvider)?, token: UUID, configuration: ChatConfiguration, replyID: UUID? = nil) async {
        guard generation == token else { return }
        let sharePage = configuration.sharePage
        let id = replyID ?? UUID()
        // The request is built from the latest messages, however far back the reader
        // had scrolled and loaded before asking.
        let loaded = messages.filter { $0.id != id }
        var history = Array(loaded.suffix(Self.pageSize + 2))
        let older = Array(loaded.dropLast(history.count))
        if !sharePage {
            history.removeAll { $0.comparisonEvidence != nil }
            for index in history.indices { history[index].context = nil }
        }
        if let countedQuestion {
            activeHistoryAttempt = countedQuestion.recording?.attempt(countedQuestion.id,
                provider: configuration.provider, model: configuration.profile.model)
        }
        let historyAttempt = activeHistoryAttempt
        if replyID == nil { messages.append(ReaderChatMessage(id: id, isUser: false, text: "", state: .streaming)) }
        changed(messages.last!)
        guard flush() else {
            messages[messages.count - 1].state = .failed; changed(messages.last!)
            finishHistoryAttempt(.failed)
            notice = "The reply has not been sent. Retry after saving your conversation."
            isSending = false; task = nil; return
        }
        var trace = ChatTrace()
        // Book text this attempt sent. A retry, another provider or a reply without
        // tools starts from none: nothing carries over from an earlier attempt.
        var passages: ChatPassages?
        imageRefusal = nil
        let asked = history.last(where: \.isUser)
        let tools = provider as? any ToolChatProvider
        let recorder: AgentTraceRecorder? = asked?.comparison == nil && recordTraces && traceStore != nil ? AgentTraceRecorder(trace: AgentTrace(
            provider: traceSource.provider, model: traceSource.model, bookTitle: asked?.context?.title ?? "",
            chapter: asked?.context?.chapter ?? "", question: asked?.text ?? "",
            selection: asked?.context?.source == "selection" ? asked?.context?.text : nil, limits: tools == nil ? nil : agentLimits,
            conversationID: savedHistory?.conversation)) : nil
        activeRecorder = recorder
        let recovery = ChatRetryBudget(policy: retryPolicy)
        do {
            let truncated: Bool
            if let comparison = asked?.comparison {
                truncated = try await compare(comparison, settings: replySettings, id: id, token: token, recovery: recovery)
            } else if let tools {
                // Book text leaves the device only through tool results, which passage sharing governs.
                // Catalog and library listings are not book text; passages and notes follow the same switch.
                var book: ReadingAgentBook?
                if sharePage, let context = asked?.context, let agentBook { book = try? await agentBook(context) }
                try Task.checkCancellation()
                let app = self.app
                let toolbox = ReadingAgentToolbox(book: book, screen: book == nil ? screen : nil, app: app) { [weak self] terms in
                    self?.conversationMatches(terms, sharePage: sharePage) ?? "{\"matches\":[]}"
                }
                toolbox.limits = agentLimits; toolbox.sharePassages = sharePage; toolbox.webSearch = true
                toolbox.activity = { [weak self] text in if self?.generation == token { self?.activity = text } }
                do {
                    let request = ChatRequest.conversation(history, earlierMessages: book == nil && app == nil ? earlierDiscussion(before: older, sharePage: sharePage) : [],
                                                           bookTools: book != nil, appTools: app != nil, screen: book == nil ? screen?.name : nil,
                                                           limits: contextLimits, agentLimits: agentLimits)
                    var detail = book.map { Self.traceDetail(asked?.context?.bounded(contextLimits), boundary: $0.boundary, limits: agentLimits) }
                        ?? screen.map { "\($0.name) screen · limits \(agentLimits.maxToolCalls) calls / \(agentLimits.maxRounds) rounds" }
                        ?? "no book open · limits \(agentLimits.maxToolCalls) calls / \(agentLimits.maxRounds) rounds"
                    if app != nil { detail += " · app tools" }
                    if book == nil, sharePage, agentBook != nil { trace.steps = ["book text unavailable"] }
                    recorder?.context(system: request.system, turns: request.turns, detail: detail)
                    // A highlighted name is searched before the model answers, so a
                    // “who is this” reply always starts from the book, not the chat.
                    let selection = asked?.context?.source == "selection" ? asked?.context?.text : nil
                    let followUp = asked.flatMap { asked in asked.context.flatMap { context in
                        ReadingAgentToolbox.followUpTerm(question: asked.text, context: context, previous: Self.previousSubject(history.filter { $0.id != asked.id }))
                    } }
                    let seed = try await toolbox.seed(selection, followUp: followUp, recorder: recorder)
                    let outcome = try await ReadingAgentRunner.run(provider: tools, request: request, toolbox: toolbox, seed: seed,
                                                                   limits: agentLimits, recorder: recorder, recovery: recovery, onRetry: { [weak self] in
                        self?.recover(id, token: token, retry: recovery.retries)
                    }, onText: { [weak self] text in
                        self?.append(text, to: id, token: token)
                    }, onWithdraw: { [weak self] in self?.withdraw(id, token: token) },
                    onImageStarted: { [weak self] in self?.drawing(id, token: token) },
                    onImage: { [weak self] data in try? self?.attachImage(data, to: id, token: token) },
                    onImageRefused: { [weak self] reason in self?.imageToolRefused(reason, token: token) },
                    onRequestStarted: { historyAttempt?.requestStarted() },
                    onRequest: { historyAttempt?.requestFinished($0) },
                    onTool: historyAttempt.map { $0.usedTool })
                    trace.steps += toolbox.steps; truncated = outcome.truncated
                    passages = toolbox.passages(progress: asked?.context?.progress)
                } catch ReadingAgentError.toolsUnsupported {
                    // The model or provider refused tools: answer once without them.
                    trace.steps = []; trace.fellBack = true; recorder?.withoutTools()
                    truncated = try await streamWithoutTools(provider: tools, history: history, older: older, id: id, token: token, trace: &trace,
                                                             recorder: recorder, recovery: recovery, sharePage: sharePage)
                }
            } else if let provider {
                trace.fellBack = true; recorder?.withoutTools()
                truncated = try await streamWithoutTools(provider: provider, history: history, older: older, id: id, token: token, trace: &trace,
                                                         recorder: recorder, recovery: recovery, sharePage: sharePage)
            } else {
                throw ChatError.interrupted
            }
            flushPendingText()
            guard generation == token, let index = messages.firstIndex(where: { $0.id == id }) else { return }
            finishHistoryAttempt(truncated ? .cutShort : .answered)
            if asked?.comparison == nil { messages[index].trace = trace }
            if let recorder { recordTrace(recorder.finish(outcome: truncated ? .truncated : .complete)) }
            if truncated {
                messages[index].state = .stopped
                notice = "The reply ended before completion. Retry or ask for a shorter answer."
            } else { messages[index].state = .complete; messages[index].passages = passages }
            // A picture was asked for but the image tool was refused: say so, rather
            // than leave the model's “I can't draw” as the only explanation.
            if !truncated, let refusal = imageRefusal, !messages[index].hasImages, let asked, Self.asksForPicture(asked.text) {
                notice = "This model or ChatGPT plan didn’t accept drawing (\(refusal)), so Leaf answered in words."
            }
            changed(messages[index])
        } catch {
            guard generation == token else { return }
            finishHistoryAttempt(.failed)
            flushPendingText()
            if let index = messages.firstIndex(where: { $0.id == id }) {
                messages[index].state = .failed
                if asked?.comparison == nil { messages[index].trace = trace }
                changed(messages[index])
            }
            if backgroundedDuringReply, ChatRetryBudget.backgroundInterruption(error) {
                // Not the reader's or the provider's fault: continue on return instead of showing an error.
                recorder?.failed("Interrupted while Leaf was in the background.", outcome: .failed)
                if let recorder { recordTrace(recorder.finish(outcome: .failed)) }
                // Keep an owner until either the foreground notification or the
                // queued foreground continuation takes over. Close may have
                // already removed every view; Stop clears this pending flag.
                resumeOnForeground = true
                if appInBackground() {
                    notice = "Leaf left the screen during this reply. It continues when you come back."
                } else {
                    Task { @MainActor [weak self] in self?.appWillEnterForeground() }
                }
                activeRecorder = nil; activity = nil; isSending = false; task = nil; flush(); refreshLatest()
                return
            }
            fail(error, errorMessage(error))
            if let recorder {
                recorder.failed(self.error ?? "Failed", outcome: .failed)
                recordTrace(recorder.finish(outcome: .failed))
            }
        }
        if generation == token { activeRecorder = nil; activity = nil; isSending = false; task = nil; flush(); refreshLatest() }
    }

    private func finishHistoryAttempt(_ outcome: QuestionRecord.Outcome) {
        activeHistoryAttempt?.finish(outcome)
        activeHistoryAttempt = nil
    }

    private func compare(_ question: LibraryBookComparison.Question, settings: AISettingsStore?, id: UUID, token: UUID, recovery: ChatRetryBudget) async throws -> Bool {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return false }
        messages[index].comparisonEvidence = []
        guard let settings, settings.configuration.sharePage else {
            append(LibraryBookComparison.sharingOff, to: id, token: token)
            return false
        }
        guard let comparisonLibrary else {
            append("Open Ask Leaf in Library to compare these books.", to: id, token: token)
            return false
        }
        let evidence = LibraryBookComparison.search(question, library: comparisonLibrary, sharePassages: true)
        messages[index].comparisonEvidence = evidence
        guard let request = LibraryBookComparison.request(question, evidence: evidence) else {
            append("A comparison needs a relevant excerpt from each book. See what was available below.", to: id, token: token)
            return false
        }
        return try await stream(request, provider: settings.provider(), into: id, token: token, recovery: recovery)
    }
    /// Reuse the frozen request and reply ID. Never re-capture the book or append
    /// a second question when replacing an interrupted attempt.
    private func stream(_ request: ChatRequest, provider: any ChatProvider, into id: UUID, token: UUID,
                        recorder: AgentTraceRecorder? = nil, recovery: ChatRetryBudget, detail: String = "") async throws -> Bool {
        recorder?.context(system: request.system, turns: request.turns, detail: detail)
        return try await recovery.run(round: 1, recorder: recorder, onRetry: { [weak self] in
            self?.recover(id, token: token, retry: recovery.retries)
        }) { attempt in
            try await self.streamAttempt(request, provider: provider, into: id, token: token, recorder: recorder, attempt: attempt)
        }
    }
    /// Streams a plain request into a reply; returns whether it was truncated.
    private func streamAttempt(_ request: ChatRequest, provider: any ChatProvider, into id: UUID, token: UUID,
                               recorder: AgentTraceRecorder?, attempt: ChatRetryBudget.Attempt) async throws -> Bool {
        guard generation == token else { throw CancellationError() }
        var answer = ""
        let historyAttempt = activeHistoryAttempt
        historyAttempt?.requestStarted()
        var usage: TokenUsage?
        defer { historyAttempt?.requestFinished(usage) }
        // A traced reply streams through the agent interface without tools, which also reports token usage.
        if let recorder, let tools = provider as? any ToolChatProvider {
            for try await event in tools.streamAgent(system: request.system, items: request.turns.map(AgentItem.turn), tools: [], allowTools: false) {
                try Task.checkCancellation()
                attempt.received = true
                guard generation == token else { throw CancellationError() }
                switch event {
                case .text(let text): answer += text; append(text, to: id, token: token)
                case .usage(let value): usage = (usage ?? TokenUsage()) + value
                case .imageStarted: drawing(id, token: token)
                case .image(let data): try attachImage(data, to: id, token: token)
                case .imageToolRefused(let reason): imageToolRefused(reason, token: token)
                case .toolCall, .webSearch, .webSearchRefused, .providerContent: break
                case .diagnostic(let title, let detail): recorder.note(title, detail: detail)
                case .finished(let truncated): recorder.round(1, text: answer, calls: [], usage: usage, final: true); return truncated
                }
            }
            throw ChatError.interrupted
        }
        for try await event in provider.stream(request) {
            try Task.checkCancellation()
            attempt.received = true
            guard generation == token else { throw CancellationError() }
            switch event {
            case .text(let text): answer += text; append(text, to: id, token: token)
            case .imageStarted: drawing(id, token: token)
            case .image(let data): try attachImage(data, to: id, token: token)
            case .imageToolRefused(let reason): imageToolRefused(reason, token: token)
            case .finished(let truncated): recorder?.round(1, text: answer, calls: [], usage: nil, final: true); return truncated
            }
        }
        throw ChatError.interrupted
    }
    private func imageToolRefused(_ reason: String, token: UUID) {
        guard generation == token else { return }
        imageRefusal = reason
        activeRecorder?.imageToolRefused(reason)
    }
    /// Whether a question asks for a picture, in Chinese or English.
    static func asksForPicture(_ text: String) -> Bool {
        let lowered = text.lowercased()
        return ["图片", "图像", "插图", "插画", "画一", "画个", "画张", "画幅", "配图", "生成一张", "draw", "picture", "image", "illustrat", "sketch", "paint"]
            .contains { lowered.contains($0) }
    }
    /// Shown in place of “Thinking…” while the model draws.
    private func drawing(_ id: UUID, token: UUID) {
        flushPendingText()
        guard generation == token, let message = messages.first(where: { $0.id == id }), message.text.isEmpty else { return }
        activity = "Drawing the picture…"
    }
    private func attachImage(_ data: Data, to id: UUID, token: UUID) throws {
        guard generation == token, let index = messages.firstIndex(where: { $0.id == id }) else { return }
        let name = try ChatImageStore.save(data, in: imageDirectory)
        flushPendingText()
        activity = nil
        let previous = messages[index].images
        messages[index].images = (previous ?? []) + [name]; changed(messages[index])
        // Publish the file's reference before another session can sweep the shared directory.
        if !flush() {
            messages[index].images = previous
            ChatImageStore.remove([name], in: imageDirectory)
            throw ChatHistoryError.write
        }
    }
    /// The file for one of a reply's pictures, if it is on this device.
    func imageURL(_ name: String) -> URL? { ChatImageStore.url(name, in: imageDirectory) }
    private func adopt(_ configuration: ChatConfiguration) {
        agentLimits = configuration.agentLimits; contextLimits = configuration.contextLimits; recordTraces = configuration.recordTraces
        traceSource = (configuration.provider.title, configuration.profile.model)
    }
    static func traceDetail(_ context: ReadingChatContext?, boundary: BookTextBoundary?, limits: AgentLimits?) -> String {
        guard let context else { return "no passage" }
        var parts = [context.source == "selection" ? "selection “\(context.text.prefix(30))”" : "page \(context.text.count.formatted()) chars"]
        let before = context.precedingText?.count ?? 0, after = context.followingText?.count ?? 0
        if before + after > 0 { parts.append("\(before.formatted()) + \(after.formatted()) chars nearby") }
        if let progress = context.progress { parts.append(String(format: "progress %.1f%%", progress * 100)) }
        if let boundary { parts.append("boundary §\(boundary.section + 1) @ \(boundary.offset)") }
        if let limits { parts.append("limits \(limits.maxToolCalls) calls / \(limits.maxRounds) rounds") }
        return parts.joined(separator: " · ")
    }
    /// The subject of the reader's last lookup or name selection, for follow-up questions.
    static func previousSubject(_ messages: [ReaderChatMessage]) -> String? {
        guard let context = messages.last(where: \.isUser)?.context else { return nil }
        return context.source == "selection" ? ReadingAgentToolbox.nameLike(context.text) : nil
    }
    /// A screen's list for a request without tools: the top items, kept within a few thousand characters.
    static func screenText(_ screen: ChatScreen, sharePassages: Bool) -> (json: String, items: Int) {
        var limit = 30
        while true {
            let view = screen.view(limit, sharePassages)
            let json = ReadingAgentToolbox.json(view)
            let items = (view["items"] as? [Any])?.count ?? 0
            if json.count <= 12_000 || limit <= 5 { return (String(json.prefix(12_000)), items) }
            limit /= 2
        }
    }
    /// Older messages for a request that cannot search them with a tool: the 48 before
    /// the request's own, from the loaded ones (`older`) and then the saved conversation.
    private func earlierDiscussion(before older: [ReaderChatMessage], sharePage: Bool) -> [ReaderChatMessage] {
        var earlier = Array(older.suffix(48))
        if earlier.count < 48, let storage = history, let oldest, hasEarlierMessages {
            do { earlier = try storage.page(before: oldest, after: nil, limit: 48 - earlier.count).messages + earlier }
            catch { notice = "Earlier discussion could not be loaded; this reply uses recent messages." }
        }
        if !sharePage {
            earlier.removeAll { $0.comparisonEvidence != nil }
            for index in earlier.indices { earlier[index].context = nil }
        }
        return earlier
    }
    /// A reply from a provider or model without tool support: the question, its
    /// passage, earlier discussion and, from a screen, the screen's list as text.
    private func streamWithoutTools(provider: any ChatProvider, history: [ReaderChatMessage], older: [ReaderChatMessage], id: UUID, token: UUID, trace: inout ChatTrace,
                                    recorder: AgentTraceRecorder? = nil, recovery: ChatRetryBudget, sharePage: Bool) async throws -> Bool {
        let earlier = earlierDiscussion(before: older, sharePage: sharePage)
        activity = nil
        try Task.checkCancellation()
        if let screen {
            let view = Self.screenText(screen, sharePassages: sharePage)
            trace.steps.append("sent the \(screen.name) screen as text (\(view.items))")
            return try await stream(ChatRequest.conversation(history, earlierMessages: earlier, screen: screen.name, screenView: view.json, limits: contextLimits),
                                    provider: provider, into: id, token: token, recorder: recorder, recovery: recovery, detail: "\(screen.name) screen as text")
        }
        if !sharePage { trace.steps.append("passage sharing off") }
        return try await stream(ChatRequest.conversation(history, earlierMessages: earlier, limits: contextLimits), provider: provider, into: id, token: token,
                                recorder: recorder, recovery: recovery, detail: Self.traceDetail(history.last(where: \.isUser)?.context?.bounded(contextLimits), boundary: nil, limits: nil))
    }
    private func recover(_ id: UUID, token: UUID, retry: Int) {
        guard generation == token else { return }
        withdraw(id, token: token)
        // The interrupted attempt is asked again in full, so its pictures are redrawn.
        if let index = messages.firstIndex(where: { $0.id == id }), let pictures = messages[index].images {
            if history == nil { ChatImageStore.remove(pictures, in: imageDirectory) }
            messages[index].images = nil; changed(messages[index])
        }
        activity = "Connection interrupted. Retrying (\(retry)/\(retryPolicy.delays.count))…"
    }
    private func append(_ text: String, to id: UUID, token: UUID) {
        guard generation == token, let index = messages.firstIndex(where: { $0.id == id }) else { return }
        activity = nil
        // The first words replace “Thinking…” at once; what follows is batched.
        if messages[index].text.isEmpty, pendingText == nil {
            messages[index].text += text; changed(messages[index]); return
        }
        if pendingText?.id == id { pendingText?.text += text } else { flushPendingText(); pendingText = (id, token, text) }
        scheduleTextFlush()
    }
    private func scheduleTextFlush() {
        guard pendingTextFlush == nil else { return }
        pendingTextFlush = Task { [weak self] in
            var delay = self?.holdsStreamedText == true ? Self.streamHoldDelay : Self.streamBatchDelay
            while true {
                try? await Task.sleep(for: delay)
                guard let self, !Task.isCancelled else { return }
                // A scroll that began during the wait keeps the text back a while longer.
                guard self.holdsStreamedText, delay == Self.streamBatchDelay else { break }
                delay = Self.streamHoldDelay
            }
            self?.pendingTextFlush = nil
            self?.flushPendingText()
        }
    }
    /// Puts text waiting in a batch into its reply. Every other change to a streaming
    /// reply goes through here first, so nothing lands out of order or gets lost.
    private func flushPendingText() {
        pendingTextFlush?.cancel(); pendingTextFlush = nil
        guard let pending = pendingText else { return }
        pendingText = nil
        guard generation == pending.token, let index = messages.firstIndex(where: { $0.id == pending.id }) else { return }
        messages[index].text += pending.text; changed(messages[index])
    }
    private func withdraw(_ id: UUID, token: UUID) {
        guard generation == token, let index = messages.firstIndex(where: { $0.id == id }) else { return }
        pendingTextFlush?.cancel(); pendingTextFlush = nil; pendingText = nil
        messages[index].text = ""; changed(messages[index])
    }
    /// Earlier exchanges in this book's conversation that mention any term, for the agent.
    private func conversationMatches(_ terms: [String], sharePage: Bool) -> String {
        let all = ((try? history?.page(before: nil, after: nil, limit: 200).messages) ?? nil) ?? messages
        let needles = terms.map { $0.lowercased() }
        var matches: [[String: String]] = []
        for (index, message) in all.enumerated() where message.isUser && message.state == .complete {
            let next = all.indices.contains(index + 1) ? all[index + 1] : nil
            let answer = next.flatMap { !$0.isUser && (sharePage || $0.comparisonEvidence == nil) ? $0.text : nil } ?? ""
            let haystack = (message.text + " " + answer).lowercased()
            guard needles.contains(where: { haystack.contains($0) }) else { continue }
            var match = ["reader_question": String(message.text.prefix(400)), "assistant_answer": String(answer.prefix(900))]
            if let chapter = message.context?.chapter, !chapter.isEmpty { match["chapter"] = String(chapter.prefix(200)) }
            matches.append(match)
        }
        return ReadingAgentToolbox.json(["matches": Array(matches.suffix(4)), "note": "Earlier answers may be wrong; prefer book text."])
    }
    private static let unfinishedNotice = "The previous reply did not finish. You can retry it."
    private func fail(_ error: Error, _ message: String) {
        self.error = message
        errorOpensSettings = AISettingsStore.canFix(ChatRequestFailure.source(error))
    }
    /// The reader went to AI settings from the error. The draft stays, and a question that
    /// was already asked can still be retried.
    func leaveErrorForSettings() {
        guard errorOpensSettings else { return }
        error = nil; notice = canRetry ? Self.unfinishedNotice : nil
    }
    private func errorMessage(_ error: Error) -> String {
        let error = ChatRequestFailure.source(error)
        if let error = error as? ChatError { return error.localizedDescription }
        if let error = error as? ChatGPTError { return error.localizedDescription }
        if let error = error as? URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost: return "The connection was lost. Check your internet connection and retry."
            case .timedOut: return "The provider took too long to respond. Try again."
            case .cancelled: return "Response stopped."
            default: return "Could not connect to the provider. Check the endpoint and your connection."
            }
        }
        if ChatRetryBudget.socketDropped(error) { return "The connection was lost. Check your internet connection and retry." }
        return "Could not prepare the reading passage. Try again."
    }
}
