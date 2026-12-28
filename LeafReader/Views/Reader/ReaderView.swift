import SwiftUI

struct ReaderView: View {
    @EnvironmentObject private var library: LibraryStore
    let bookID: UUID
    let initialLocator: String?
    var returnsToSaved = false
    /// Opens another book in the reader's place, for the next volume of a series.
    var onOpenBook: ((UUID) -> Void)? = nil
    var body: some View {
        if let book = library.book(bookID), let url = library.fileURL(book) {
            ReaderContent(book: book, url: url, library: library, initialLocator: initialLocator, returnsToSaved: returnsToSaved, onOpenBook: onOpenBook)
                .id(book.id) // Another book is a new reader, never this one's state.
        } else { ContentUnavailableView("Book unavailable", systemImage: "book.closed", description: Text("Import this book again from Files.")) }
    }
}

private enum ReaderPanel: String, Identifiable { case contents, appearance, bookmarks, aiSettings, buttonAppearance, annotation, audio, footnote, earlierMentions, places, portion; var id: String { rawValue } }

struct ReaderContent: View {
    let book: Book
    let url: URL
    var onOpenBook: ((UUID) -> Void)?
    @EnvironmentObject private var sync: ICloudSync
    @State private var nextVolumeDismissed = false
    /// The end was reached in this reading: rotating or resizing can reflow the last page
    /// back below the Finished threshold, and the offer should not vanish with it.
    @State private var reachedEnd = false
    @State private var nextVolumeFailed: UUID?
    @StateObject private var model: ReaderModel
    @StateObject private var audio: ReadAloudSession
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var library: LibraryStore
    @AppStorage("reader.fontSize") private var fontSize = 19.0
    @AppStorage("reader.lineHeight") private var lineHeight = 1.65
    @AppStorage("reader.font") private var font = "Georgia"
    @AppStorage("reader.boldText") private var boldText = false
    @AppStorage("reader.theme") private var themeName = ReadingTheme.day.rawValue
    @AppStorage("reader.scrolling") private var scrolling = false
    @AppStorage("reader.horizontalMargin") private var horizontalMargin = 20.0
    @AppStorage("reader.verticalMargin") private var verticalMargin = 12.0
    @AppStorage("reader.paragraphSpacing") private var paragraphSpacing = 0.65
    @State private var panel: ReaderPanel?
    /// Where I read is a look aside from the page: closing it leaves the controls as they were.
    @State private var panelKeepsControls = false
    @State private var pendingSeriesBookID: UUID?
    @EnvironmentObject private var placeJournal: ReadingPlaceJournal
    @EnvironmentObject private var placeCapture: ReadingPlaceCapture
    @State private var chatIsPresented = false
    @State private var chatButtonIsMoving = false
    @StateObject private var chat: ReaderChatSession
    @StateObject private var portion: ReaderPortion
    @State private var initialPortionAmount: PortionAmount?
    /// Listen and today's stop: the pause chosen here, hearing the stop, the player's line.
    @StateObject private var portionListen = ReaderPortionListen()
    @EnvironmentObject private var aiSettings: AISettingsStore
    @EnvironmentObject private var agentTraces: AgentTraceStore
    @EnvironmentObject private var askLeafHistory: ReadingHistoryStore
    // Read by Ask Leaf's app-wide tools.
    @EnvironmentObject private var catalog: ZLibraryStore
    @EnvironmentObject private var bestsellers: BestsellerStore
    @EnvironmentObject private var webNovels: WebNovelStore
    @State private var bookViewportHeight: CGFloat = 0
    @State private var bookSafeBottom: CGFloat = 0
    @State private var bookViewportFrame: CGRect = .zero
    @State private var chatFrame: CGRect?
    @State private var audioPlayerFrame: CGRect?
    @State private var returnPillFrame: CGRect?
    @State private var controlHeights = ReaderControlHeights.defaultValue
    @State private var password = ""
    @State private var seek = 0.0
    @State private var seeking = false
    private static let headerButtonHeight: CGFloat = 44
    private static let progressButtonHeight: CGFloat = 40
    private var showsControls: Bool {
        model.controlsVisible || panel != nil || !model.isReady || model.isLocked || model.error != nil || voiceOverEnabled
    }
    private var controlInsets: ReaderControlInsets {
        // Keep the existing anchors at larger type sizes. The title and percent can
        // already grow into those gaps, while new footer content adds its full height.
        let titleOverflow = max(0, controlHeights[.headerTitle, default: 0] - Self.headerButtonHeight)
        let progressOverflow = max(0, controlHeights[.progressRow, default: 0] - Self.progressButtonHeight)
        return ReaderControlInsets(
            showsControls: showsControls,
            headerHeight: controlHeights[.header, default: 0] - titleOverflow,
            footerHeight: controlHeights[.footer, default: 0] - progressOverflow,
            audioHeight: audio.isPresented ? audioPlayerFrame?.height : nil,
            returnPillHeight: model.returnPoint == nil ? nil : controlHeights[.returnPill],
            footerOverflow: progressOverflow
        )
    }
    /// Ask Leaf's resting place: above the player while it is up, so neither covers the other.
    /// A button the reader moved keeps its own place.
    private var launcherBottom: CGFloat {
        guard audio.isPresented, !chatIsPresented, let height = audioPlayerFrame?.height, height > 0 else { return controlInsets.launcherBottom }
        return max(controlInsets.launcherBottom, controlInsets.playerBottom + height + 8)
    }
    private var returnPillBottom: CGFloat {
        chatIsPresented ? ReaderClearance.height(book: bookViewportFrame, chat: chatFrame) + 8 : controlInsets.pillBottom
    }
    /// How far the pill's close button reaches past the pill, by what is around it now.
    private var returnPillCloseReach: EdgeInsets {
        let pill = controlHeights[.returnPill, default: 0], insets = controlInsets
        var top = showsControls ? controlHeights[.header, default: 0] : 0
        var below = insets.pillRoomBelow
        if chatIsPresented {
            if let player = insets.audioHeight { top = max(top, insets.playerTopWithChat + player) }
            below = chatFrame.map { $0.minY - (bookViewportFrame.maxY - returnPillBottom) - ReaderReturnPillClose.panelGap } ?? 0
        }
        return ReaderReturnPillClose.reach(pillHeight: pill, roomBelow: below,
                                           roomAbove: bookViewportFrame.height - returnPillBottom - pill - top)
    }
    private var theme: ReadingTheme { ReadingTheme(rawValue: themeName) ?? .day }
    private var preferences: ReaderPreferences {
        ReaderPreferences(fontSize: fontSize, lineHeight: lineHeight, font: font, theme: theme, scrolling: scrolling,
                          horizontalMargin: horizontalMargin, verticalMargin: verticalMargin, paragraphSpacing: paragraphSpacing, boldText: boldText)
    }

    init(book: Book, url: URL, library: LibraryStore, initialLocator: String?, returnsToSaved: Bool = false, onOpenBook: ((UUID) -> Void)? = nil) {
        self.book = book; self.url = url; self.onOpenBook = onOpenBook
        _model = StateObject(wrappedValue: ReaderModel(bookID: book.id, library: library, initialLocator: initialLocator, returnsToSaved: returnsToSaved))
        #if DEBUG
        let defaults = UITesting.defaults
        #else
        let defaults = UserDefaults.standard
        #endif
        _audio = StateObject(wrappedValue: ReadAloudSession(bookmarkURL: library.disk?.listeningPosition(book.id), defaults: defaults))
        _chat = StateObject(wrappedValue: ReaderChatSession.conversation(directory: library.disk?.root.appendingPathComponent("ChatHistory", isDirectory: true), id: book.fingerprint))
        _portion = StateObject(wrappedValue: ReaderPortion(store: library.portions, fingerprint: book.fingerprint))
    }
    var body: some View {
        ZStack {
            ZStack {
                if book.format == .pdf {
                    PDFBookSurface(model: model, url: url, theme: theme, onReaderTap: handleBookTap,
                                   portionStopPage: model.pdfPortionStopIndex, returnPillFrame: returnPillFrame).id(model.reloadID)
                }
                else { WebBookSurface(model: model, url: url, preferences: preferences, onReaderTap: handleBookTap).id(model.reloadID) }
                if !model.isReady, model.error == nil, !model.isLocked {
                    VStack(spacing: 16) { ProgressView(); Text("Opening your book…").font(.subheadline) }.frame(maxWidth: .infinity, maxHeight: .infinity).background(theme.background)
                }
                if model.isLocked {
                    VStack(spacing: 18) {
                        Image(systemName: "lock.doc").font(.largeTitle)
                        Text("Unlock this PDF").font(.title2)
                        SecureField("PDF password", text: $password).textFieldStyle(.roundedBorder).frame(maxWidth: 300)
                        if let error = model.error { Text(error).font(.footnote).foregroundStyle(.red) }
                        Button("Unlock") { model.unlockPDF(password) }.buttonStyle(.borderedProminent).foregroundStyle(theme.onAccent)
                    }.padding(28).frame(maxWidth: .infinity, maxHeight: .infinity).background(theme.background)
                } else if let error = model.error {
                    ContentUnavailableView {
                        Label("This book could not be opened", systemImage: "book.closed")
                    } description: { Text(error) } actions: {
                        Button("Reload book") { model.reload() }.buttonStyle(.bordered)
                        Button("Back to library") { dismiss() }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity).background(theme.background).accessibilityIdentifier("readerError")
                }
            }.frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity).clipped()
                .overlay {
                    if panel == .appearance {
                        Button {
                            panel = nil
                            model.hideControls()
                        } label: {
                            Color.clear.contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Dismiss appearance")
                        .accessibilityIdentifier("dismissAppearance")
                    }
                }
            if audio.isPresented, panel == nil {
                VStack {
                    if !chatIsPresented { Spacer(minLength: 0) }
                    ReaderAudioPlayer(session: audio, onMark: { try await model.markSpokenSentence($0) },
                                      portion: portionListen.shownStatus, onKeepListening: portionListen.keepListening,
                                      onPauseThere: portionListen.pauseThere) { panel = .audio }
                        .background(GeometryReader { geometry in
                            Color.clear.preference(key: ReaderAudioFrame.self, value: geometry.frame(in: .global))
                        })
                        .padding(.horizontal, 12)
                        .padding(.top, chatIsPresented ? controlInsets.playerTopWithChat : 0)
                        .padding(.bottom, chatIsPresented ? 0 : controlInsets.playerBottom)
                    if chatIsPresented { Spacer(minLength: 0) }
                }.environment(\.leafTheme, theme)
            }
            if showsControls {
                VStack(spacing: 0) {
                    readerHeader.measureReaderControl(.header)
                    Spacer(minLength: 0)
                    readerFooter { portionLineView }.measureReaderControl(.footer)
                }.transition(.opacity)
            }
            returnPill // Under Ask Leaf's button, which can be dragged over it.
            if model.isReady, !model.isLocked, model.error == nil, panel == nil, !chatIsPresented {
                if chatButtonIsMoving {
                    // Consume the finishing tap, including taps over the reader controls.
                    // It must not also turn a page, open a menu, or change the passage.
                    Color.clear.contentShape(Rectangle())
                        .onTapGesture { chatButtonIsMoving = false }
                        .accessibilityLabel("Finish moving Ask Leaf")
                        .accessibilityAddTraits(.isButton)
                        .accessibilityIdentifier("finishMovingChatButton")
                        .accessibilityAction { chatButtonIsMoving = false }
                }
                ReaderChatLauncher(isMoving: $chatButtonIsMoving, location: .reader, defaultBottom: launcherBottom) {
                    model.hideControls()
                    chatIsPresented = true
                }
            }
            if let next = nextVolume, !nextVolumeDismissed, onOpenBook != nil, model.isReady, model.error == nil, panel == nil, !chatIsPresented {
                // Floats above the way-back pill when both show; never moves the text.
                VStack {
                    Spacer(minLength: 0)
                    HStack {
                        ReaderNextVolumeCard(seriesName: next.series.map { library.seriesName(for: $0.id) } ?? "", volumeNumber: library.volumeNumber(next.id), title: next.title,
                                             file: nextVolumeFile(next), onOpen: { onOpenBook?(next.id) },
                                             onDownload: { downloadNextVolume(next) }, onDismiss: { nextVolumeDismissed = true })
                        Spacer(minLength: 0)
                    }
                }
                .padding(.leading, 16)
                .padding(.trailing, 84) // Clear of Ask Leaf's resting place on the trailing edge.
                .padding(.bottom, controlInsets.nextVolumeBottom)
                .transition(.opacity)
                .environment(\.leafTheme, theme)
            }
            recapOffer
            portionFoot
        }
        .background(alignment: .bottom) {
            // The immersive launcher uses the empty footer as its resting reference.
            if !showsControls {
                readerFooter {
                    // A hidden PDF portion row would raise the theme button into the landscape page-turn area.
                    if book.format != .pdf { portionLineView }
                }.measureReaderControl(.footer)
                    .hidden().allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .background {
            GeometryReader { geometry in
                Color.clear
                    .onAppear { updateViewport(geometry.frame(in: .global)); bookSafeBottom = geometry.safeAreaInsets.bottom }
                    .onChange(of: geometry.safeAreaInsets.bottom) { _, bottom in bookSafeBottom = bottom }
                    .onChange(of: geometry.frame(in: .global)) { _, frame in updateViewport(frame) }
            }
        }
        // Keep only the book full-height; the overlay uses the keyboard safe area.
        .ignoresSafeArea(.keyboard)
        .overlay {
            if chatIsPresented {
                ResizableChatPanel(session: chat, location: .reader, fullHeight: bookViewportHeight, bookTitle: book.title, onClose: {
                    chat.close()
                    chatIsPresented = false
                    model.clearNativeSelection()
                    model.hideControls()
                }, onSettings: {
                    chat.stop()
                    panel = .aiSettings
                }, onButtonSettings: {
                    panel = .buttonAppearance
                }, onSend: sendChat, recap: recapAccess, statistics: askLeafStatistics)
                // Dock the chat into the bottom container inset while still
                // following the keyboard. This overlay never resizes the book.
                .ignoresSafeArea(.container, edges: .bottom)
            }
        }
        .onPreferenceChange(ReaderChatFrame.self) { frame in
            chatFrame = frame
            model.setReadingClearance(chatIsPresented ? ReaderClearance.height(book: bookViewportFrame, chat: frame) : 0)
            updateSpokenClearance()
        }
        .onPreferenceChange(ReaderAudioFrame.self) { frame in
            audioPlayerFrame = frame
            updateSpokenClearance()
        }
        .onPreferenceChange(ReaderControlHeights.self) { controlHeights = $0; updateSpokenClearance() }
        .onPreferenceChange(ReaderReturnPillFrame.self) { returnPillFrame = $0; updateSpokenClearance() }
        .onChange(of: chatIsPresented) { _, open in
            model.noteHistoryAskLeaf(open)
            if !open { model.setReadingClearance(0) }
            updateSpokenClearance()
        }
        .task(id: chatIsPresented && model.isReady && aiSettings.configuration.sharePage) {
            // Closing the chat or the book cancels preparation; saved sections are kept.
            if chatIsPresented && model.isReady && aiSettings.configuration.sharePage { await model.warmBookText() }
        }
        .modifier(RecapUpkeep(model: model, chat: chat, stop: library.book(book.id)?.readingMarker?.locator,
                              shares: aiSettings.configuration.sharePage, chatIsPresented: chatIsPresented))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: showsControls)
        .background(theme.background.ignoresSafeArea()).foregroundStyle(theme.foreground).tint(theme.accent)
        .preferredColorScheme(theme.colorScheme)
        .statusBarHidden(!showsControls)
        .persistentSystemOverlays(showsControls ? .automatic : .hidden)
        .accessibilityAction(.escape) { library.flush(); dismiss() }
        .task { [weak model] in
            // Configure the retained StateObjects after installation. Creating
            // them eagerly in init would allocate new readers/synthesizers on
            // every parent refresh as reading progress changes.
            audio.source = { locator, stop in
                guard let model else { throw ReadAloudError.unavailable }
                return try await model.readAloudPassage(at: locator, stop: stop)
            }
            audio.reveal = { locator in await model?.revealReadAloud(at: locator) }
            audio.highlight = { passage, range, follow in model?.highlightReadAloud(passage, range: range, follow: follow) }
            audio.onSpoken = { [portionListen] spoken in
                model?.noteListening(); model?.notePlaceListening(spoken); model?.noteHistorySpoken(spoken); portionListen.noteSpoken(spoken)
            }
            audio.onJump = { library.places?.jump(); model?.noteHistoryListenJump() }
            audio.clearSource = { model?.webView?.evaluateJavaScript("window.Leaf?.clearReadAloud()", completionHandler: nil) }
            audio.book = ReadAloudBookInfo(title: book.title, author: book.author, coverURL: library.coverURL(book))
            if let model { portionListen.attach(audio: audio, keeper: portion, model: model); model.attachHistoryListen(audio) }
            library.open(book.id)
        }
        .onDisappear { model.noteHistoryClosed(); audio.stop(); chat.invalidateRecap(); chat.close(); library.places?.stop(); library.flush(); library.forgetReadingFiles(ofRemoved: book) }
        // Where I read: narration starting or pausing ends the stretch that was being recorded.
        .onChange(of: audio.isPlaying) { _, playing in model.isListening = playing; library.places?.stop() }
        #if DEBUG
        .overlay(alignment: .topLeading) { if UITesting.flag(.placesProbe) { ReadingPlacesProbe() } }
        .overlay(alignment: .topTrailing) { if UITesting.flag(.historyProbe) { ReadingClockProbe(clock: library.clock) } }
        #endif
        .onChange(of: library.book(book.id)?.annotations ?? []) { _, _ in model.synchronizeAnnotations() }
        .onChange(of: model.annotationDraft) { _, draft in if draft != nil { panel = .annotation } }
        .onChange(of: library.book(book.id)?.isFinished == true) { _, finished in if finished { reachedEnd = true } }
        .onChange(of: model.footnote) { _, note in if note != nil { model.hideControls(); panel = .footnote } }
        .onChange(of: model.earlierMentionsRequest) { _, request in if request != nil { panel = .earlierMentions } }
        .alert("Could not save highlight", isPresented: Binding(get: { model.annotationError != nil }, set: { if !$0 { model.annotationError = nil } })) {
            Button("OK") { model.annotationError = nil }
        } message: { Text(model.annotationError ?? "") }
        .onChange(of: model.liveSelection) { _, selection in
            chat.attachLiveSelection(selection, chatIsPresented: chatIsPresented)
        }
        .onChange(of: model.listeningRequest) { _, request in
            guard let request else { return }
            audio.start(at: request.locator)
            model.clearNativeSelection(); model.hideControls(); panel = nil
        }
        .onChange(of: model.reloadID) { _, _ in audio.stop(); chat.invalidateRecap() }
        .modifier(PortionUpkeep(model: model, portion: portion))
        .onChange(of: model.selectionRequest) { _, request in
            guard let request else { return }
            chatButtonIsMoving = false
            model.hideControls()
            chatIsPresented = true
            if request.intent == .translate {
                // Translate is a whole request, so it goes out at once. A question the
                // reader was already writing is kept as a draft and never sent for them.
                if chat.attachSelection(request.context, sending: .translate) { sendChat() }
            } else {
                chat.attachSelection(request.context, prompt: request.intent.prompt(for: request.context.text))
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { chatButtonIsMoving = false; chat.flush() }
            audio.setForeground(phase == .active)
            model.noteHistoryScene(active: phase == .active, background: phase == .background)
        }
        // Only Where I read keeps the controls; a panel that takes its place does not inherit that.
        .onChange(of: panel) { _, new in
            if let new, new != .places { panelKeepsControls = false }
            model.noteHistoryCovered(new != nil)
        }
        .sheet(item: $panel, onDismiss: {
            if panel != .footnote { model.footnote = nil }
            if panel != .earlierMentions { model.dismissEarlierMentions() }
            if panelKeepsControls { panelKeepsControls = false } else { model.hideControls() }
            if let pendingSeriesBookID {
                self.pendingSeriesBookID = nil
                library.flush()
                onOpenBook?(pendingSeriesBookID)
            }
        }) { panel in panelSheet(panel) }
    }
    private func panelSheet(_ panel: ReaderPanel) -> some View {
        NavigationStack {
            Group {
                switch panel {
                case .appearance: ReaderAppearancePanel()
                case .aiSettings: AISettingsView(settings: aiSettings)
                case .audio:
                    ReaderAudioSettings(session: audio, onStart: {
                        audio.start(at: book.format == .pdf ? model.visiblePDFListeningPosition() : model.locator)
                        self.panel = nil; model.hideControls()
                    }, onResume: {
                        audio.resumeSaved(); self.panel = nil; model.hideControls()
                    })
                case .buttonAppearance: ReaderChatButtonSettings()
                case .annotation:
                    if let annotation = model.annotationDraft {
                        let saved = library.book(book.id)?.annotations.contains { $0.id == annotation.id } == true
                        AnnotationEditorView(annotation: annotation, isSaved: saved, voiceFirst: model.annotationStartsWithVoice,
                            onSave: { try await model.saveAnnotation($0, voiceDraft: $1) },
                            onDelete: saved ? { try model.removeAnnotation(annotation.id) } : nil,
                            onClose: { model.annotationDraft = nil; self.panel = nil })
                            .id(annotation.id)
                    }
                case .contents:
                    ReaderContentsView(model: model, seriesID: book.series?.id) { self.panel = nil }
                        .navigationDestination(for: SeriesRoute.self) { route in
                            SeriesPageView(seriesID: route.id, currentBookID: book.id) { id in
                                if id != book.id { pendingSeriesBookID = id }
                                self.panel = nil
                            }
                            .toolbar {
                                ToolbarItem(placement: .cancellationAction) {
                                    Button("Done") { self.panel = nil }
                                        .accessibilityIdentifier("readerSeriesDone")
                                }
                            }
                        }
                case .bookmarks:
                    if let current = library.book(book.id) {
                        ReaderSavedPassagesView(book: current, onNavigate: { model.send("navigate", value: $0); self.panel = nil },
                            onEdit: { model.editAnnotation($0.id) }, onDelete: { try model.removeAnnotation($0) },
                            onRemoveBookmark: { library.removeBookmark(book.id, bookmarkID: $0) })
                    }
                case .footnote:
                    if let note = model.footnote {
                        FootnotePeekView(note: note) { self.panel = nil; model.showFootnoteInBook() }.id(note.id)
                    }
                case .earlierMentions:
                    if let request = model.earlierMentionsRequest {
                        ReaderEarlierMentionsView(request: request, load: { try await model.loadEarlierMentions(request) }) { mention in
                            model.visitEarlierMention(mention, from: request)
                            self.panel = nil
                        }.id(request.id)
                    }
                case .places: WhereIReadView(edition: book.fingerprint)
                case .portion:
                    TodaysPortionSheet(source: model, portion: portion, syncStatus: sync.portionSyncStatus,
                                       feedback: PortionFeedback(defaults: ReaderModel.portionDefaults),
                                       paceNote: { model.portionPaceNote() }, initialAmount: initialPortionAmount,
                                       listenSpeed: model.portionCanStartSpoken ? audio.speedLabel : nil) {
                        self.panel = nil
                    }
                }
            }.navigationBarTitleDisplayMode(.inline).toolbar {
                if panel != .appearance && panel != .annotation && panel != .portion {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { self.panel = nil; if panel != .places { model.hideControls() } }
                            .accessibilityIdentifier("readerPanelDone")
                    }
                }
            }
        }
        // Read from here moves this open book, like a saved passage, and leaves the page to read.
        .environment(\.readFromHere) { id, locator in
            guard id == book.id else { return }
            panelKeepsControls = false
            model.send("navigate", value: locator); self.panel = nil
        }
        .environment(\.leafTheme, theme)
        .preferredColorScheme(theme.colorScheme)
        .tint(theme.accent)
        // Today's portion opens at half height, unless accessibility text sizes need the whole sheet for Mark my stop.
        .presentationDetents(panel == .appearance || panel == .footnote || (panel == .portion && !dynamicTypeSize.isAccessibilitySize)
                             ? [.medium, .large] : [.large])
        .presentationDragIndicator(panel == .appearance || panel == .footnote || panel == .portion ? .visible : .automatic)
        .presentationBackgroundInteraction(panel == .appearance ? .enabled(upThrough: .medium) : .disabled)
    }
    private func updateViewport(_ frame: CGRect) {
        bookViewportHeight = frame.height
        bookViewportFrame = frame
        model.setReadingClearance(chatIsPresented ? ReaderClearance.height(book: frame, chat: chatFrame) : 0)
        updateSpokenClearance()
    }
    private func updateSpokenClearance() {
        if book.format == .pdf { updatePDFSpokenClearance(); return }
        // Chat docks at the bottom; with chat closed the listening bar docks
        // there instead. Its measured top includes controls and rotation.
        model.spokenBottomClearance = ReaderClearance.height(book: bookViewportFrame,
            chat: chatIsPresented ? chatFrame : audioPlayerFrame)
    }
    /// A PDF is also covered from above: by the header, or by the player while Ask Leaf is open.
    private func updatePDFSpokenClearance() {
        guard audio.isPresented else { model.spokenPillClearance = 0; model.spokenBottomClearance = 0; model.spokenTopClearance = 0; return }
        // A sheet takes the player away for a while; the room it needs stays.
        guard let player = audioPlayerFrame else { return }
        model.spokenPillClearance = ReaderClearance.height(book: bookViewportFrame, chat: returnPillFrame)
        // Where the player is now, not where it is going: Ask Leaf's frame can come before or after it.
        let isAbove = player.midY < bookViewportFrame.midY, header = showsControls ? controlHeights[.header, default: 0] + 8 : 0
        model.spokenBottomClearance = max(ReaderClearance.height(book: bookViewportFrame, chat: chatIsPresented ? chatFrame : nil),
                                          isAbove ? 0 : ReaderClearance.height(book: bookViewportFrame, chat: player))
        model.spokenTopClearance = isAbove ? max(header, player.maxY - bookViewportFrame.minY + 12) : header
    }
    /// A floating pill, like the Ask Leaf button: the text keeps its full width.
    @ViewBuilder private var returnPill: some View {
        if let point = model.returnPoint, model.isReady, model.error == nil, panel == nil,
           !chatIsPresented || point.isEarlierMentions {
            VStack {
                Spacer(minLength: 0)
                HStack {
                    ReaderReturnPill(label: point.isEarlierMentions ? "Return to reading" : "Back to \(point.label)", closeReach: returnPillCloseReach,
                        onReturn: model.returnToReadingPoint, onDismiss: model.dismissReturnPoint)
                        .measureReaderControl(.returnPill)
                        .background {
                            if book.format == .pdf {
                                GeometryReader { geometry in
                                    Color.clear.preference(key: ReaderReturnPillFrame.self, value: geometry.frame(in: .global))
                                }
                            }
                        }
                    Spacer(minLength: 0)
                }
            }
            // At large text sizes the label wraps instead of reaching under the Ask Leaf button's corner.
            .padding(.leading, 16).padding(.trailing, 96)
            .padding(.bottom, returnPillBottom)
            .transition(.opacity)
            .environment(\.leafTheme, theme)
        }
    }
    private var askLeafStatistics: AskLeafCounter.Source {
        let progress = model.isReady && !model.isLocked && model.error == nil && !model.locator.isEmpty ? model.fraction : nil
        return .init(writer: askLeafHistory, book: book, entry: .reader, progress: progress)
    }
    private func sendChat() {
        chat.send(settings: aiSettings, app: ChatAppData(catalog: catalog, bestsellers: bestsellers, webNovels: webNovels, library: library, openBook: book.id), agentBook: { context in
            try await model.readingAgentBook(for: context)
        }, traces: agentTraces, statistics: askLeafStatistics) { try await model.readingChatContext() }
    }
    /// The offer is made only when a tap could actually send: a provider is set up and passages may be shared.
    private var recapCanBeSent: Bool {
        aiSettings.configuration.sharePage && (try? aiSettings.provider()) != nil
    }
    private var recapAccess: ChatRecapAccess? {
        guard RecapPolicy.formats.contains(book.format) else { return nil }
        return ChatRecapAccess(place: model.readingPageLocator == model.locator ? model.readingPage : nil,
                               progress: model.fraction, request: requestRecap)
    }
    /// Back after days away, at the page where reading stopped: the offer sits where the way back would be.
    @ViewBuilder private var recapOffer: some View {
        // The next volume's card has this corner while it shows; the offer waits behind it.
        if let stop = model.recapInvitation, model.returnPoint == nil, model.isReady, model.error == nil, !model.isLocked,
           panel == nil, !chatIsPresented, !chatButtonIsMoving, recapCanBeSent, nextVolume == nil || nextVolumeDismissed || onOpenBook == nil {
            VStack {
                Spacer(minLength: 0)
                HStack {
                    ReaderRecapPill(coverage: stop.label, onRecap: {
                        model.hideControls(); chatIsPresented = true; requestRecap()
                    }, onDismiss: { model.recapInvitation = nil })
                    Spacer(minLength: 0)
                }
            }
            // At large text sizes the offer wraps instead of reaching under the Ask Leaf button's corner.
            .padding(.leading, 16).padding(.trailing, 96)
            .padding(.bottom, controlInsets.pillBottom)
            .transition(.opacity)
            .environment(\.leafTheme, theme)
        }
    }
    /// The reader asked for a recap of the last scene, from the offer or from Ask Leaf.
    private func requestRecap() {
        model.recapInvitation = nil
        guard let current = library.book(book.id), let stop = RecapPolicy.stop(for: current) else {
            chat.declineRecap(RecapError.noStop.localizedDescription); return
        }
        chat.startRecap(settings: aiSettings, coverage: stop.label, statistics: askLeafStatistics) { [weak model] limit in
            guard let model else { throw RecapError.cancelled }
            return try await model.recapSource(limit: limit)
        }
    }
    private func handleBookTap() -> Bool {
        guard chatIsPresented else { return false }
        model.toggleControls()
        return true
    }
    // MARK: Today's portion

    private var portionLine: PortionLine? {
        guard model.isReady else { return nil }
        return portion.line(state: model.portionStopState, progress: model.pageStartFraction)
    }
    @ViewBuilder private var portionLineView: some View {
        if let line = portionLine {
            ReaderPortionLine(line: line, onOpen: { openPortion(amount: nil) }, onAction: { portionAction(line) })
        }
    }
    /// Today's stop on the slider, while it is placed in the book.
    private var portionTick: Double? {
        guard let line = portionLine, line.showsTick, let stop = portion.shownStop else { return nil }
        return stop.progress
    }
    /// "Today's stop" in the foot margin under the page's last line, reaching into the bottom safe area.
    @ViewBuilder private var portionFoot: some View {
        if showsPortionFoot {
            VStack { Spacer(minLength: 0); ReaderPortionFoot() }
                .padding(.bottom, max(2, (bookSafeBottom + verticalMargin) / 2 - 8))
                .ignoresSafeArea(.container, edges: .bottom)
                .environment(\.leafTheme, theme)
                .transition(.opacity)
        }
    }
    private var showsPortionFoot: Bool {
        model.portionStopHasFoot && portion.shownStop != nil && !portion.unmatched && !showsControls && !chatIsPresented
            && panel == nil && !audio.isPresented && model.isReady
    }
    private func openPortion(amount: PortionAmount?) {
        initialPortionAmount = amount
        panelKeepsControls = false
        panel = .portion
    }
    private func portionAction(_ line: PortionLine) {
        switch line {
        case .passed(let amount): openPortion(amount: amount)
        case .unmatched: portion.retry()
        case .markedFor: portion.refresh()
        case .none, .before, .beyond: openPortion(amount: nil)
        }
    }
    private var readerHeader: some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                Button { library.flush(); dismiss() } label: { Image(systemName: "chevron.down").frame(width: 44, height: Self.headerButtonHeight) }.accessibilityLabel("Close book").accessibilityIdentifier("closeBook")
                VStack(spacing: 3) {
                    Text(library.book(book.id)?.title ?? book.title).font(.subheadline.weight(.semibold)).lineLimit(1).accessibilityIdentifier("readerBookTitle")
                    Text(model.chapterTitle.isEmpty ? book.author : model.chapterTitle).font(.caption).foregroundStyle(theme.foreground.opacity(0.65)).lineLimit(1).accessibilityIdentifier("readerChapterTitle")
                }.frame(maxWidth: .infinity).measureReaderControl(.headerTitle)
                // The chat panel covers the bottom toolbar, so expose Contents next to the bookmark.
                if chatIsPresented, book.series != nil {
                    Button { panel = .contents } label: {
                        Image(systemName: "list.bullet").frame(width: 44, height: Self.headerButtonHeight)
                    }
                    .disabled(!model.isReady)
                    .accessibilityLabel("Contents")
                    .accessibilityIdentifier("readerChatContents")
                }
                Button { model.toggleBookmark() } label: { Image(systemName: model.isBookmarked ? "bookmark.fill" : "bookmark").frame(width: 44, height: Self.headerButtonHeight) }
                    .disabled(!model.isReady).accessibilityLabel(model.isBookmarked ? "Remove bookmark" : "Add bookmark").accessibilityIdentifier("toggleBookmark")
            }.padding(.horizontal, 8).padding(.top, 4)
            Rectangle().fill(theme.foreground.opacity(0.08)).frame(height: 1)
        }.background(theme.background)
    }
    private func readerFooter<PortionLine: View>(@ViewBuilder portionLine: () -> PortionLine) -> some View {
        VStack(spacing: 0) {
            Rectangle().fill(theme.foreground.opacity(0.08)).frame(height: 1)
            portionLine().padding(.horizontal, 12)
            VStack(spacing: 4) {
                HStack(spacing: 12) {
                    Button { model.send("previous") } label: { Image(systemName: "chevron.left").frame(width: 44, height: Self.progressButtonHeight) }.accessibilityLabel("Previous page")
                    Slider(value: Binding(get: { seeking ? seek : model.fraction }, set: { seek = $0 }), in: 0...1) { Text("Reading progress") } onEditingChanged: { editing in
                        seeking = editing
                        if !editing { model.send("seek", value: seek) }
                    }.accessibilityIdentifier("readingProgress")
                    .overlay { if let stop = portionTick { ReaderPortionTick(progress: stop) } }
                    Text(model.positionLabel).font(.caption.monospacedDigit()).frame(minWidth: 33).accessibilityIdentifier("readerProgressLabel")
                    Button { model.send("next") } label: { Image(systemName: "chevron.right").frame(width: 44, height: Self.progressButtonHeight) }.accessibilityLabel("Next page").accessibilityIdentifier("nextPage")
                }.measureReaderControl(.progressRow)
                // Give each item equal space, with or without Places.
                HStack(spacing: 0) {
                    panelButton("Contents", "list.bullet", .contents)
                    panelButton("Saved", "bookmark", .bookmarks)
                    if showsPlaces {
                        panelButton("Places", "mappin.and.ellipse", .places, keepsControls: true).accessibilityIdentifier("readerPlaces")
                    }
                    panelButton("Listen", "headphones", .audio)
                    panelButton("Appearance", "textformat.size", .appearance)
                }.padding(.horizontal, 16)
            }.padding(.horizontal, 12).padding(.bottom, 8).disabled(!model.isReady)
        }
        .background(theme.background)
    }
    /// The next owned volume, once this one is finished (the same threshold as Library's Finished).
    private var nextVolume: Book? {
        // Finished in this reading, or a finished book open at its end; not a finished book opened to look something up.
        reachedEnd || library.book(book.id)?.isFinished == true && model.fraction >= ContinueReadingRules.end ? library.nextVolume(after: book.id) : nil
    }
    private func nextVolumeFile(_ next: Book) -> ReaderNextVolumeCard.FileState {
        if library.isDownloaded(next) { return .ready }
        if sync.downloading.contains(next.id) { return .downloading }
        if !sync.isConnected { return .unavailable }
        return nextVolumeFailed == next.id ? .failed : .inCloud
    }
    /// Downloads the next volume while this one stays open; opening it is still the reader's tap.
    private func downloadNextVolume(_ next: Book) {
        nextVolumeFailed = nil
        Task {
            do { try await sync.download(next) } catch { nextVolumeFailed = next.id }
        }
    }
    /// This book's Where I read page is offered while the feature is on and the book has
    /// places to show.
    private var showsPlaces: Bool {
        placeCapture.isEnabled && !placeJournal.visits(for: book.fingerprint).isEmpty
    }
    private func panelButton(_ title: String, _ image: String, _ panel: ReaderPanel, keepsControls: Bool = false) -> some View {
        Button { panelKeepsControls = keepsControls; self.panel = panel } label: { VStack(spacing: 4) {
            // One height for every symbol (the map pin is the tallest), so the labels share a line.
            Image(systemName: image).font(.system(size: 18)).frame(height: 22)
            Text(title).font(.system(size: 10))
        }.frame(minWidth: 48, maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }.accessibilityLabel(title)
    }
}

/// Keeps Recap honest while the book is open: a recap rests on one reading stop and on the
/// permission to share, so it is abandoned when either changes; and a saved recap is compared
/// with the first text of the page now shown.
private struct RecapUpkeep: ViewModifier {
    @ObservedObject var model: ReaderModel
    @ObservedObject var chat: ReaderChatSession
    let stop: String?
    let shares: Bool
    let chatIsPresented: Bool
    private struct Place: Equatable { let locator: String; let needed: Bool }
    private var needsPlace: Bool { chatIsPresented && model.isReady && chat.messages.contains { $0.recap != nil } }
    func body(content: Content) -> some View {
        content
            .task(id: Place(locator: model.locator, needed: needsPlace)) { if needsPlace { await model.refreshReadingPage() } }
            .onChange(of: stop) { _, _ in chat.invalidateRecap(because: "Recap stopped because your reading place changed.") }
            .onChange(of: shares) { _, shares in
                if !shares { chat.invalidateRecap(because: RecapError.sharingOff.localizedDescription) }
            }
    }
}

/// Today's portion: the book's stop is painted once the book is open, and announced once when it shows.
private struct PortionUpkeep: ViewModifier {
    @ObservedObject var model: ReaderModel
    let portion: ReaderPortion
    func body(content: Content) -> some View {
        content
            .onChange(of: model.isReady, initial: true) { _, ready in if ready { portion.open(model) } }
            #if DEBUG
            .overlay(alignment: .topTrailing) { if UITesting.flag(.portionProbe) { ReaderPortionProbe(model: model, portion: portion) } }
            #endif
    }
}

/// Offers the way back after a jump; stays until tapped, dismissed, or reached.
struct ReaderReturnPill: View {
    @Environment(\.leafTheme) private var theme
    let label: String
    /// How far the close button takes touches past the pill's edges.
    let closeReach: EdgeInsets
    let onReturn: () -> Void
    let onDismiss: () -> Void
    var body: some View {
        Button(action: onReturn) {
            Label(label, systemImage: "arrow.uturn.backward").font(.footnote.weight(.semibold))
                .padding(.leading, 14).frame(minHeight: 40)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label).accessibilityIdentifier("returnToReading")
        .padding(.trailing, ReaderReturnPillClose.column)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(theme.foreground.opacity(0.12)).allowsHitTesting(false))
        // Reaching past the edges in an overlay leaves the pill's measured size alone.
        .overlay(alignment: .trailing) {
            Button(action: onDismiss) {
                Image(systemName: "xmark").font(.footnote.weight(.semibold))
                    .frame(width: ReaderReturnPillClose.column).frame(maxHeight: .infinity)
                    .padding(closeReach)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Dismiss return point").accessibilityIdentifier("dismissReturnPoint")
            .padding(EdgeInsets(top: -closeReach.top, leading: 0, bottom: -closeReach.bottom, trailing: -closeReach.trailing))
        }
        .buttonStyle(.plain)
        .foregroundStyle(theme.foreground)
    }
}

struct ReaderContentsView: View {
    @Environment(\.leafTheme) private var theme
    @ObservedObject var model: ReaderModel
    var seriesID: UUID? = nil
    let onNavigate: () -> Void
    @State private var query = ""
    @State private var submittedSearch = false

    var body: some View {
        Group {
            if submittedSearch && model.hasSearched { searchResults }
            else { chapters }
        }
        .navigationTitle("Contents")
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search this book")
        .onSubmit(of: .search) {
            submittedSearch = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            model.search(query)
        }
        .onChange(of: query) { _, value in
            if value.isEmpty, submittedSearch {
                submittedSearch = false
                model.search("")
            }
        }
    }

    private var chapters: some View {
        ScrollViewReader { proxy in
            List(model.chapters) { chapter in
                let current = chapter.id == model.currentChapterID
                Button {
                    model.send("navigate", value: chapter.href)
                    onNavigate()
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(chapter.label).fontWeight(current ? .semibold : .regular)
                            if current {
                                Text("Reading here").font(.caption).foregroundStyle(theme.accent)
                            }
                        }
                        .padding(.leading, CGFloat(chapter.depth) * 16)
                        Spacer(minLength: 0)
                        if current {
                            Image(systemName: "book.fill").foregroundStyle(theme.accent).accessibilityHidden(true)
                        }
                    }
                    .foregroundStyle(theme.foreground)
                    .padding(.vertical, 4)
                }
                .accessibilityIdentifier(current ? "currentContentsChapter" : "contentsChapter-\(chapter.id)")
                .accessibilityLabel(chapter.label)
                .accessibilityValue(current ? "Reading here" : "")
                .accessibilityAddTraits(current ? .isSelected : [])
                .listRowBackground(current ? theme.accent.opacity(0.12) : theme.surface)
                .id(chapter.id)
            }
            .leafFormStyle()
            .task(id: model.currentChapterID) {
                // Wait for the sheet's List to lay out before revealing a distant row.
                await Task.yield()
                if let id = model.currentChapterID { proxy.scrollTo(id, anchor: .center) }
            }
            .toolbar {
                // A long table of contents is easy to scroll away from; this brings
                // the chapter being read back into view without leaving the sheet.
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        guard let id = model.currentChapterID else { return }
                        withAnimation { proxy.scrollTo(id, anchor: .center) }
                    } label: {
                        Label("Reading here", systemImage: "book.fill").labelStyle(.titleAndIcon)
                    }
                    .disabled(model.currentChapterID == nil)
                    .accessibilityIdentifier("revealCurrentChapter")
                    .accessibilityHint("Scrolls the contents to the chapter you are reading")
                }
            }
        }
        .overlay {
            if model.chapters.isEmpty {
                ContentUnavailableView("No table of contents", systemImage: "list.bullet", description: Text("Use the progress slider to move through this book."))
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if let seriesID {
                NavigationLink(value: SeriesRoute(id: seriesID)) {
                    HStack {
                        Label("View series", systemImage: "books.vertical")
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.forward").font(.footnote.weight(.semibold))
                            .accessibilityHidden(true)
                    }
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .foregroundStyle(theme.seriesAccent)
                .accessibilityIdentifier("readerViewSeries")
                .padding(.horizontal, 16)
                .background(theme.canvas)
            }
        }
    }

    private var searchResults: some View {
        List(model.searchResults) { result in
            Button { model.send("navigate", value: result.locator); onNavigate() } label: {
                VStack(alignment: .leading, spacing: 7) {
                    Text(result.label).font(.caption.weight(.semibold)).foregroundStyle(theme.accent)
                    Text(result.excerpt).font(.subheadline).foregroundStyle(.primary)
                }.padding(.vertical, 4)
            }
            .accessibilityIdentifier("contentsSearchResult")
            .listRowBackground(theme.surface)
        }.leafFormStyle()
        .overlay {
            if model.isSearching { ProgressView("Searching…") }
            else if model.searchResults.isEmpty {
                ContentUnavailableView("No matching passages", systemImage: "magnifyingglass", description: Text("Try a different word or phrase."))
            }
        }
    }
}
