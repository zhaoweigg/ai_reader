import Combine
import SwiftUI
#if DEBUG
import UniformTypeIdentifiers
#endif

private struct LibraryGoalSetup: Identifiable {
    let year: Int
    var id: Int { year }
}

private struct LibraryBookSharePresenter: UIViewControllerRepresentable {
    let copy: LibraryBookShareCopy
    let finished: () -> Void

    func makeUIViewController(context: Context) -> Presenter {
        Presenter(copy: copy, finished: finished)
    }

    func updateUIViewController(_ controller: Presenter, context: Context) {}

    final class Presenter: UIViewController {
        private let copy: LibraryBookShareCopy
        private let finished: () -> Void
        private var didPresent = false

        init(copy: LibraryBookShareCopy, finished: @escaping () -> Void) {
            self.copy = copy
            self.finished = finished
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard !didPresent else { return }
            didPresent = true
            let activity = BookActivityController(activityItems: [copy.url], applicationActivities: nil)
            if let popover = activity.popoverPresentationController {
                popover.sourceView = view
                popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
            }
            activity.didClose = { [copy, finished] in
                copy.close()
                finished()
            }
            present(activity, animated: true)
        }
    }

    private final class BookActivityController: UIActivityViewController {
        var didClose: (() -> Void)?

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            guard isBeingDismissed || presentingViewController == nil else { return }
            let closed = didClose
            didClose = nil
            closed?()
        }
    }
}

#if DEBUG
private struct LibrarySharePasteProbe: View {
    @State private var result = ""

    var body: some View {
        VStack {
            PasteButton(supportedContentTypes: [.epub, .fileURL]) { providers in
                guard let provider = providers.first else { result = "No EPUB on the pasteboard"; return }
                if provider.hasItemConformingToTypeIdentifier(UTType.epub.identifier) {
                    _ = provider.loadFileRepresentation(forTypeIdentifier: UTType.epub.identifier) { url, _ in
                        compare(url)
                    }
                } else {
                    provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                        let url = item as? URL ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                        compare(url)
                    }
                }
            }
            .accessibilityIdentifier("sharePasteEPUB")
            Text(result).accessibilityIdentifier("sharePasteResult")
        }
        .padding(8).background(.regularMaterial)
    }

    private nonisolated func compare(_ url: URL?) {
        let scoped = url?.startAccessingSecurityScopedResource() == true
        defer { if scoped { url?.stopAccessingSecurityScopedResource() } }
        let pasted = url.flatMap { try? Data(contentsOf: $0) }
        let sample = Bundle.main.url(forResource: "The Art of Noticing", withExtension: "epub", subdirectory: "Samples")
            .flatMap { try? Data(contentsOf: $0) }
        let matches = pasted != nil && pasted == sample
        Task { @MainActor in result = matches ? "EPUB bytes match" : "EPUB bytes unavailable or different" }
    }
}
#endif

private enum LibrarySort: String, CaseIterable { case recent = "Recently opened", added = "Recently added", title = "Title", author = "Author" }

struct LibraryView: View {
    @Environment(\.leafTheme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var readingPlaces: ReadingPlaceJournal
    @EnvironmentObject private var history: ReadingHistoryStore
    @Environment(\.readingGoals) private var goals
    @EnvironmentObject private var goalLibraryVisibility: GoalLibraryVisibility
    @AppStorage(PortionSettings.showPaceKey) private var showGoalPace = true
    @EnvironmentObject private var catalog: ZLibraryStore
    @EnvironmentObject private var discovery: BestsellerStore
    @EnvironmentObject private var sync: ICloudSync
    @Environment(\.scenePhase) private var scenePhase
    let onImport: () -> Void
    let onOpen: (UUID) -> Void
    let onDiscover: (ZLibraryFeed) -> Void
    let onSearchCatalog: (String) -> Void
    let onBestsellers: () -> Void
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @State private var filter: LibraryFilter = .all
    @State private var sort: LibrarySort = .recent
    @State private var format: BookFormat?
    @AppStorage(LibraryGridSize.defaultsKey) private var savedGridSize: LibraryGridSize = .large
    @State private var libraryWidth: CGFloat = 0
    @State private var visibleBookIDs: Set<UUID> = []
    @State private var pendingGridAnchor: UUID?
    @State private var deleting: Book?
    @State private var deletingWithHistory: Book?
    @StateObject private var chat = TabChat()
    @State private var catalogBook: ZLibraryBook?
    @State private var bestsellerBook: BestsellerBook?
    @State private var catalogPreview: (LibrarySearch, [ZLibraryBook])?
    @State private var showingShareUnavailable = false
    @State private var showingShareError = false
    @State private var sharingBook: LibraryBookShareCopy?
    @State private var aboutBook: Book?
    @State private var pendingAboutOpen: UUID?
    /// Where I read opened from a book's context menu.
    @State private var placesBook: Book?
    /// Read from here inside a sheet: the sheet closes first, then the reader opens.
    @State private var pendingRead: (book: UUID, locator: String)?
    @Environment(\.readFromHere) private var readFromHere
    @State private var seriesBook: Book?
    @State private var showingReadingPlaces = false
    @State private var showingReadingStatistics = false
    @State private var goalOnLibrary: BooksGoalSummary?
    @State private var goalOnFinished: BooksGoalSummary?
    @State private var goalOfferYear: Int?
    @State private var goalBooksYear: Int?
    @State private var goalSetup: LibraryGoalSetup?
    @State private var showingSeries = false
    @State private var quoteDetails: DailyQuoteMoment?
    @State private var initialSeriesID: UUID?

    private var allowsGridSizes: Bool { UIDevice.current.userInterfaceIdiom == .phone }
    private var gridSize: LibraryGridSize { allowsGridSizes ? savedGridSize : .large }
    private var gridTextSize: DynamicTypeSize { allowsGridSizes ? dynamicTypeSize : .large }

    private var searchText: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var localMatches: [Book] {
        LibrarySearch.matches(searchText, books: library.books, series: library.seriesGroups)
    }
    private func catalogLookup(for matches: [Book]) -> LibrarySearch {
        LibrarySearch(query: searchText, filter: filter, format: format,
                      libraryIDs: searchText.isEmpty ? [] : Set(library.books.map(\.id)),
                      hasLocalMatch: !matches.isEmpty)
    }
    private func visibleBooks(from matches: [Book]) -> [Book] {
        matches.filter { filter.includes($0) && (format == nil || format == $0.format) }.sorted { lhs, rhs in
            switch sort {
            case .recent: return (lhs.lastOpenedAt ?? .distantPast) > (rhs.lastOpenedAt ?? .distantPast)
            case .added: return lhs.importedAt > rhs.importedAt
            case .title: return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            case .author: return lhs.author.localizedStandardCompare(rhs.author) == .orderedAscending
            }
        }
    }
    private var shelf: [ZLibraryBook] {
        catalog.shelf.filter { book in !library.books.contains { $0.catalogSource == book.sourceID } }
    }
    /// Changed by hand a moment ago, with the way back.
    @State private var undo: ContinueReadingUndo?
    /// The Library's visible height, and how far the footer ends below "Your library": with
    /// room added under a short grid, a tab or search never shortens the page enough to move it.
    @State private var viewportHeight: CGFloat = 0
    @State private var libraryHeaderY: CGFloat = 0
    @State private var libraryFooterY: CGFloat = 0
    private static let contentSpace = "libraryContent"
    /// The width of the shortcut row on screen, edge to edge.
    @State private var tileRowWidth: CGFloat = 0
    /// Changes when a goal reminder is tapped: the Library returns to its top.
    @Environment(\.libraryTopRequest) private var topRequest
    var body: some View {
        let matches = localMatches
        let visible = visibleBooks(from: matches)
        let lookup = catalogLookup(for: matches)
        return NavigationStack {
            ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    LibraryHeading(details: $quoteDetails, willOpen: { searchFocused = false; chat.close(); chat.isMoving = false },
                                   onOpenBook: openBook, onFind: onSearchCatalog)
                        .padding(.top, 8).id("libraryTop")
                    libraryTiles
                    if showsHistoryOffer { ReadingHistoryOffer(history: history) }
                    // The shelves stay for every tab, format and search, so switching changes only
                    // the grid below the tabs and nothing above them moves.
                    do {
                        let reading = library.continueReading
                        if !reading.isEmpty {
                            continueReadingShelf(Array(reading.prefix(ContinueReadingRules.shelfLimit)), total: reading.count, proxy: proxy)
                        } else if let book = library.books.first(where: { $0.lastOpenedAt == nil }) {
                            // Nothing in progress: a good place to begin, as before.
                            continueReadingShelf([book], total: 1, proxy: proxy)
                        }
                    }
                    if (!shelf.isEmpty || catalog.shelfLoading || catalog.shelfError != nil || (catalog.connected || catalog.hasCurrentRecommendations) && catalog.shelf.isEmpty) {
                        discoverShelf
                    }
                    if discovery.allowsAutomaticShelf {
                        bestsellerShelf
                    }
                    VStack(alignment: .leading, spacing: 16) {
                        HStack {
                            Text("Your library").font(.title2.weight(.semibold)).id("libraryHeader")
                            Text("\(visible.count)").font(.subheadline).foregroundStyle(.secondary)
                                .accessibilityLabel(visible.count == 1 ? "1 book shown" : "\(visible.count) books shown").accessibilityIdentifier("libraryBookCount")
                            Spacer()
                            Menu {
                                Picker("Sort books", selection: $sort) { ForEach(LibrarySort.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                                Picker("Format", selection: $format) {
                                    Text("All formats").tag(Optional<BookFormat>.none)
                                    ForEach(BookFormat.allCases.filter { f in library.books.contains { $0.format == f } }) { Text($0.label).tag(Optional($0)) }
                                }
                            } label: {
                                Image(systemName: format == nil ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
                                    .font(.title3).frame(width: 44, height: 44)
                            }.accessibilityLabel("Sort and filter books")
                        }
                        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.contentSpace)).minY } action: { libraryHeaderY = $0 }
                        HStack(spacing: 9) {
                            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                            TextField("Find a title, author or series", text: $query).focused($searchFocused).accessibilityIdentifier("librarySearch")
                            if !query.isEmpty { Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.accessibilityLabel("Clear search").accessibilityIdentifier("libraryClearSearch") }
                        }.padding(13).background(theme.surface, in: .rect(cornerRadius: 12))
                        Picker("Library filter", selection: $filter) {
                            ForEach(LibraryFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }.pickerStyle(.segmented).accessibilityIdentifier("libraryFilter")
                        if filter == .finished { finishedGoals }
                        if let format {
                            Button { self.format = nil } label: { Label("\(format.label) only", systemImage: "xmark.circle.fill").font(.caption) }
                        }
                    }
                    if sync.isConnected, cloudOnly > 0 {
                        Label("\(cloudOnly) book\(cloudOnly == 1 ? " is" : "s are") in iCloud Drive. Tap a book to download it.", systemImage: "icloud")
                            .font(.footnote).padding(12).frame(maxWidth: .infinity, alignment: .leading)
                            .background(theme.surface, in: .rect(cornerRadius: 12)).accessibilityIdentifier("libraryCloudBanner")
                    }
                    if visible.isEmpty {
                        ContentUnavailableView {
                            Label(library.books.isEmpty ? "Make room for a good book" : "No books here yet", systemImage: "book.closed")
                        } description: {
                            if lookup.hasLocalMatch && !lookup.query.isEmpty {
                                Text("A book in your library matches. Change your filters to see it.")
                                    .accessibilityIdentifier("libraryHiddenMatch")
                            } else {
                                Text(lookup.query.isEmpty ? "Import a book from Files, iCloud Drive, or another app." : "Try another title or author, or change your filters.")
                            }
                        } actions: {
                            if library.books.isEmpty { Button("Import books", action: onImport).buttonStyle(.borderedProminent).foregroundStyle(theme.onAccent) }
                        }.padding(.vertical, 22)
                    } else {
                        bookGrid(visible)
                    }
                    if !lookup.query.isEmpty { catalogSearch(lookup) }
                    HStack(spacing: 6) {
                        Image(systemName: "iphone")
                        Text("Downloaded books are available offline.").accessibilityIdentifier("libraryOfflineFooter")
                    }.font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 8)
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.contentSpace)).maxY } action: { libraryFooterY = $0 }
                    .padding(.bottom, max(0, viewportHeight - (libraryFooterY - libraryHeaderY)))
                }
                .coordinateSpace(.named(Self.contentSpace))
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { libraryWidth = $0 }
                .padding(.horizontal, 24).padding(.bottom, 20).frame(maxWidth: 960, alignment: .leading).frame(maxWidth: .infinity)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewportHeight = $0 }
            .onChange(of: gridSize) {
                if let book = pendingGridAnchor {
                    proxy.scrollTo(book, anchor: .top)
                } else {
                    proxy.scrollTo("libraryHeader", anchor: .top)
                }
                pendingGridAnchor = nil
            }
            .onChange(of: topRequest) {
                goalBooksYear = nil; showingReadingStatistics = false; showingReadingPlaces = false; showingSeries = false
                withAnimation { proxy.scrollTo("libraryTop", anchor: .top) }
            }
            // Searching keeps the search field in view.
            .onChange(of: query.isEmpty) { _, empty in if !empty { proxy.scrollTo("libraryHeader", anchor: .top) } }
            .refreshable {
                async let catalogRefresh: Void = catalog.loadShelf(force: true)
                async let bestsellerRefresh: Void = discovery.loadShelf(force: true)
                _ = await (catalogRefresh, bestsellerRefresh)
            }
            }
            .background(theme.canvas)
            .navigationDestination(item: $goalBooksYear) { year in
                if let goals { GoalBooksView(goals: goals, year: year) }
            }
            .sheet(item: $goalSetup) { setup in
                if let goals { ReadingGoalsSheet(goals: goals, initialYear: setup.year) }
            }
            .onAppear(perform: refreshGoals)
            .onReceive(goals?.changes ?? Empty().eraseToAnyPublisher()) { refreshGoals() }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in refreshGoals() }
            .onChange(of: library.books) { refreshGoals() }
            .navigationDestination(isPresented: $showingReadingStatistics) {
                ReadingStatisticsView(onOpenBook: openBook)
            }
            .navigationDestination(isPresented: $showingReadingPlaces) { LibraryReadingPlacesView() }
            .navigationDestination(isPresented: $showingSeries) {
                SeriesListView(onImport: onImport, onOpen: openBook, initialSeriesID: initialSeriesID)
            }
            .toolbarBackground(theme.canvas, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HStack(alignment: .center, spacing: 7) {
                        Image(systemName: "leaf.fill")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(theme.accent)
                        Text("leaf").font(.system(size: 25, weight: .semibold, design: .serif))
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 44)
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityElement(children: .combine).accessibilityLabel("Leaf reader")
                }
                if allowsGridSizes {
                    if #available(iOS 26.0, *) {
                        ToolbarItem(placement: .topBarTrailing) { gridSizeToolbarItem }
                            .sharedBackgroundVisibility(.hidden)
                    } else {
                        ToolbarItem(placement: .topBarTrailing) { gridSizeToolbarItem }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: onImport) { Label("Import", systemImage: "plus") }.buttonStyle(.borderedProminent).foregroundStyle(theme.onAccent).clipShape(Capsule())
                        .disabled(library.isImporting).accessibilityIdentifier("importBooks")
                }
            }
            .task(id: catalog.shelfContext) { await catalog.loadShelf() }
            .task { await discovery.loadShelf() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    refreshGoals()
                    Task { await catalog.loadShelf() }
                }
            }
            .sheet(item: $bestsellerBook) { entry in
                NavigationStack {
                    BestsellerBookView(book: entry, close: { bestsellerBook = nil })
                        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Close") { bestsellerBook = nil } } }
                }.environment(\.leafTheme, theme).tint(theme.accent)
            }
            .task(id: lookup) {
                guard !Task.isCancelled, lookup == catalogLookup(for: localMatches) else { return }
                catalogPreview = nil
                if let matches = await lookup.preview(using: catalog, current: { catalogLookup(for: localMatches) }) {
                    catalogPreview = (lookup, matches)
                }
            }
            .background {
                if let sharingBook {
                    LibraryBookSharePresenter(copy: sharingBook) { self.sharingBook = nil }
                        .allowsHitTesting(false)
                }
            }
            .alert("Couldn’t share book", isPresented: $showingShareError) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Leaf couldn’t prepare the file for sharing. Try again.")
            }
            .alert("Download to share", isPresented: $showingShareUnavailable) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Sharing needs a local copy of the book. Open the book to download it, then try again.")
            }
            .sheet(item: $catalogBook) { book in
                NavigationStack {
                    ZLibraryBookView(book: book, close: { catalogBook = nil })
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("Close", systemImage: "xmark") { catalogBook = nil }.labelStyle(.iconOnly).accessibilityIdentifier("closeCatalogBook")
                            }
                        }
                }.environment(\.leafTheme, theme).tint(theme.accent)
            }
            .sheet(item: $aboutBook, onDismiss: openAfterAbout) { book in
                NavigationStack {
                    BookAboutView(bookID: book.id) { id in
                        pendingAboutOpen = id
                        aboutBook = nil
                    }
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("Close", systemImage: "xmark") { aboutBook = nil }.labelStyle(.iconOnly).accessibilityIdentifier("closeBookAbout")
                            }
                        }
                }
                .environment(\.leafTheme, theme).tint(theme.accent)
                .environment(\.readFromHere) { id, locator in pendingRead = (id, locator); aboutBook = nil }
            }
            .sheet(item: $placesBook, onDismiss: readPending) { book in
                NavigationStack {
                    WhereIReadView(edition: book.fingerprint)
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("Close", systemImage: "xmark") { placesBook = nil }.labelStyle(.iconOnly).accessibilityIdentifier("closeWhereIRead")
                            }
                        }
                }
                .environment(\.leafTheme, theme).tint(theme.accent)
                .environment(\.readFromHere) { id, locator in pendingRead = (id, locator); placesBook = nil }
            }
            .sheet(item: $seriesBook) { book in
                NavigationStack { SeriesPickerView(bookID: book.id, close: { seriesBook = nil }) }
                    .environment(\.leafTheme, theme).tint(theme.accent)
            }
            // At the top: the floating Ask Leaf button rests above the tab bar and would cover Undo.
            .overlay(alignment: .top) { undoBar }
            #if DEBUG
            .overlay(alignment: .bottomLeading) {
                if UITesting.flag(.bookSharePasteProbe) { LibrarySharePasteProbe() }
            }
            #endif
            .task(id: undo?.id) {
                guard undo != nil else { return }
                try? await Task.sleep(for: .seconds(ContinueReadingRules.undoSeconds))
                if !Task.isCancelled { withAnimation { undo = nil } }
            }
            .safeAreaInset(edge: .bottom) {
                if library.isImporting { HStack { ProgressView(); Text("Importing books… \(library.importCount) added").font(.subheadline) }.padding().frame(maxWidth: .infinity).background(.regularMaterial) }
            }
            .sheet(item: $deletingWithHistory) { book in
                LibraryBookRemoval(book: book, syncIsConnected: sync.isConnected,
                                         cancel: { deletingWithHistory = nil }) {
                    library.remove(book.id)
                    deletingWithHistory = nil
                }
            }
            .alert("Remove \(deleting?.title ?? "book")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { book in
                Button("Remove from library", role: .destructive) { library.remove(book.id); deleting = nil }
                Button("Cancel", role: .cancel) { deleting = nil }
            } message: { _ in Text(LibraryBookRemoval.message(synced: sync.isConnected)) }
        }
        .modifier(TabChatHost(chat: chat, finishMovingIdentifier: "finishMovingLibraryChatButton", screen: {
            ChatScreen.library({ visibleBooks(from: localMatches) }, list: {
                [filter.rawValue, format?.label, query.isEmpty ? nil : "matching “\(query)”", "sorted by \(sort.rawValue.lowercased())"]
                    .compactMap { $0 }.joined(separator: " · ")
            })
        }, onOpen: { searchFocused = false }, allowsBookComparison: true, isEnabled: !showingReadingPlaces && !showingReadingStatistics && !showingSeries && goalBooksYear == nil && goalSetup == nil && aboutBook == nil && quoteDetails == nil))
    }
    private func refreshGoals() {
        guard let goals, goals.isAvailable else {
            goalOnLibrary = nil
            goalOnFinished = nil
            goalOfferYear = nil
            return
        }
        let today = goals.today
        let current = goals.summary(year: today.year, library: library.books)
        let upcoming = today.month == 12 ? goals.summary(year: today.year + 1, library: library.books) : nil
        let recent = goals.years.last { $0 < today.year }
        goalOnLibrary = current?.phase == .open ? current : nil
        goalOnFinished = current ?? upcoming ?? recent.flatMap { goals.summary(year: $0, library: library.books) }
        if today.month == 12 {
            goalOfferYear = upcoming == nil ? today.year + 1 : nil
        } else {
            goalOfferYear = current == nil ? today.year : nil
        }
    }

    private func paceWord(for goal: BooksGoalSummary) -> PaceWord? {
        guard showGoalPace, let goals else { return nil }
        return GoalPace.books(goal, today: goals.today, calendar: goals.calendar).word
    }

    @ViewBuilder private var finishedGoals: some View {
        if goalOnFinished != nil || goalOfferYear != nil {
            VStack(spacing: 6) {
                if let goal = goalOnFinished {
                    Button { openGoalBooks(year: goal.year) } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(GoalWording.line(goal, pace: paceWord(for: goal))).font(.subheadline.weight(.semibold))
                                if goal.phase == .closed {
                                    Text(GoalWording.closedTarget(goal)).font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 6)
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary).accessibilityHidden(true)
                        }
                        .padding(13)
                        .background(theme.surface, in: .rect(cornerRadius: 14))
                        .overlay {
                            if goal.phase != .closed {
                                RoundedRectangle(cornerRadius: 14).strokeBorder(theme.accent, lineWidth: 2)
                            }
                        }
                        .contentShape(.rect(cornerRadius: 14))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("goalLine")
                }
                if let year = goalOfferYear {
                    Button {
                        closeChatForGoal()
                        goalSetup = LibraryGoalSetup(year: year)
                    } label: {
                        HStack {
                            Text(GoalWording.offer(year: year)).font(.subheadline.weight(.semibold))
                            Spacer(minLength: 6)
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).accessibilityHidden(true)
                        }
                        .padding(.horizontal, 10)
                        .frame(minHeight: 44)
                        .overlay {
                            if goalOnFinished == nil {
                                Capsule().strokeBorder(theme.accent, lineWidth: 2)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(theme.accent)
                    .accessibilityIdentifier("goalOffer")
                }
            }
        }
    }

    private func closeChatForGoal() {
        searchFocused = false
        chat.close()
        chat.isMoving = false
    }

    private func openGoalBooks(year: Int) {
        closeChatForGoal()
        goalBooksYear = year
    }

    /// Reading statistics: Keep reading history is offered once, until it is answered here or in
    /// Settings. UI tests see it only when they ask for it, so other Library layouts stay as they are.
    private var showsHistoryOffer: Bool {
        guard history.isAvailable, !history.settings.offerAnswered else { return false }
        #if DEBUG
        if UITesting.isActive { return UITesting.flag(.historyOffer) }
        #endif
        return true
    }
    /// Shortcuts above Continue reading, in one row that slides sideways. The goal label can
    /// wrap at accessibility text sizes. The row runs to the screen edge and peeks the next
    /// tile when they do not all fit (see `LibraryTileRow`).
    private var libraryTiles: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LibraryTileRow(visibleWidth: tileRowWidth, leading: 24, spacing: 12) {
                if let goal = goalOnLibrary, goalLibraryVisibility.shows(goal) {
                    GoalLibraryTile(goal: goal, pace: paceWord(for: goal), rowWidth: tileRowWidth) {
                        openGoalBooks(year: goal.year)
                    }
                }
                libraryTile("Reading places", icon: "map", identifier: "openReadingPlaces") {
                    searchFocused = false; chat.close(); chat.isMoving = false; showingReadingPlaces = true
                }
                libraryTile("Series · \(library.seriesCount)", icon: "books.vertical", identifier: "openSeries") {
                    openSeries(nil)
                }
                libraryTile("Reading statistics", icon: "chart.bar", identifier: "openReadingStatistics") {
                    searchFocused = false
                    chat.close()
                    chat.isMoving = false
                    showingReadingStatistics = true
                }
                #if DEBUG
                if UITesting.flag(.libraryExtraTiles) {
                    // Stand-ins for tiles to come, so tests can scroll the row at any text size.
                    ForEach(1..<3) { n in
                        libraryTile(LocalizedStringKey("Sample tile \(n)"), icon: "square.dashed", identifier: "libraryExtraTile-\(n)") {}
                    }
                }
                #endif
            }
            .padding(.horizontal, 24)
        }
        // The scroll view's own width, edge to edge, before the negative padding shrinks its frame.
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { tileRowWidth = $0 }
        .padding(.horizontal, -24)
        .accessibilityIdentifier("libraryTiles")
    }
    private func libraryTile(_ title: LocalizedStringKey, icon: String, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Label(title, systemImage: icon).font(.subheadline.weight(.semibold))
                    .lineLimit(1).fixedSize()
                Spacer(minLength: 12)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).accessibilityHidden(true)
            }
            .padding(13).frame(minHeight: 44).frame(maxHeight: .infinity)
            .background(theme.surface, in: .rect(cornerRadius: 12))
            .contentShape(.rect(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .foregroundStyle(identifier == "openSeries" ? theme.seriesAccent : theme.accent)
        .accessibilityIdentifier(identifier)
    }
    private func openSeries(_ id: UUID?) {
        searchFocused = false; chat.close(); chat.isMoving = false
        initialSeriesID = id; showingSeries = true
    }

    private var gridSizeToolbarItem: some View {
        // Keep this a custom toolbar view so the system doesn't shrink the menu to its standard glyph button.
        ZStack {
            Color.clear.accessibilityHidden(true)
            gridSizeMenu
        }
        .frame(width: 44, height: 44)
        .fixedSize()
    }

    private var gridSizeMenu: some View {
        Menu {
            Section("Library layout") {
                ForEach(LibraryGridSize.allCases, id: \.self) { size in
                    let count = size.columnCount(width: libraryWidth, textSize: gridTextSize)
                    Toggle(isOn: Binding(get: { gridSize == size }, set: { _ in selectGridSize(size) })) {
                        Text(size.title)
                        Text("\(count) across")
                    }
                    .menuActionDismissBehavior(.enabled)
                }
            }
        } label: {
            Image(systemName: "square.grid.2x2")
                .font(.title3)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityLabel("Library layout")
        .accessibilityValue(Text(gridSize.title))
        .accessibilityIdentifier("libraryLayout")
    }

    private func selectGridSize(_ size: LibraryGridSize) {
        guard size != gridSize else { return }
        pendingGridAnchor = visibleBooks(from: localMatches).first { visibleBookIDs.contains($0.id) }?.id
        savedGridSize = size
    }

    private func bookGrid(_ visible: [Book]) -> some View {
        let trackVisibility = allowsGridSizes
        return LazyVGrid(columns: gridSize.columns(width: libraryWidth, textSize: gridTextSize),
                  alignment: .leading, spacing: gridSize.rowSpacing) {
            ForEach(visible) { book in
                bookCard(book)
                    .onGeometryChange(for: Bool.self) { geometry in
                        let space = NamedCoordinateSpace.scrollView(axis: .vertical)
                        guard trackVisibility, let bounds = geometry.bounds(of: space) else { return false }
                        let intersection = geometry.frame(in: space).intersection(CGRect(origin: .zero, size: bounds.size))
                        return intersection.height > 0
                    } action: { visible in
                        if visible { visibleBookIDs.insert(book.id) }
                        else { visibleBookIDs.remove(book.id) }
                    }
                    .onDisappear { visibleBookIDs.remove(book.id) }
                    .id(book.id)
            }
        }
    }

    private func bookCard(_ book: Book) -> some View {
        let showsProgress = !book.isFinished && book.lastOpenedAt != nil
        let showsCompactHeart = gridSize == .medium && book.isFavorite
        return Button { openBook(book.id) } label: {
            VStack(alignment: .leading, spacing: gridSize == .large ? 9 : 5) {
                BookCover(book: book, coverURL: library.coverURL(book))
                    .overlay(alignment: .top) { coverBadges(book) }
                    .overlay(alignment: .bottomLeading) { absentBadge(book) }
                Text(book.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                if gridSize != .small {
                    Text(book.author).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                if gridSize == .large, let series = book.series {
                    Label("\(series.name) · \(library.volumeNumber(book.id) ?? series.position)", systemImage: "books.vertical")
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        .accessibilityIdentifier("bookSeries-\(book.title)")
                }
                if gridSize == .large {
                    HStack {
                        Text(book.format.label).font(.system(size: 10, weight: .semibold)).padding(.horizontal, 6).padding(.vertical, 3)
                            .background(.quaternary, in: .rect(cornerRadius: 4))
                        Spacer(minLength: 2)
                        if book.isFavorite { favoriteHeart }
                        if showsProgress {
                            Text(book.progressLabel).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                } else if showsProgress || showsCompactHeart {
                    HStack(spacing: 2) {
                        if showsProgress {
                            Text(ReadingStatus(book).localizedLabel).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                        if showsCompactHeart {
                            Spacer(minLength: 0)
                            favoriteHeart
                        }
                    }
                }
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(bookAccessibilityLabel(book))
        .accessibilityValue(bookAccessibilityValue(book))
        .accessibilityIdentifier("book-\(book.title)")
        .contextMenu {
            Button("About this book", systemImage: "info.circle") {
                searchFocused = false
                chat.close()
                chat.isMoving = false
                aboutBook = book
            }
            if readingPlaces.hasPlaces(book) {
                Button(String(localized: "bookMenu.whereIRead", defaultValue: "Where I read"),
                       systemImage: "mappin.and.ellipse") { openWhereIRead(book) }
            }
            if book.isFinished {
                Button("Mark as unfinished", systemImage: "arrow.uturn.backward.circle") { library.markUnfinished(book.id) }
                Button("Read again", systemImage: "arrow.counterclockwise") { library.readAgain(book.id) }
            } else {
                Button("Mark as finished", systemImage: "checkmark.circle") { markFinished(book) }
            }
            Button(book.series == nil ? "Add to a series" : "View series", systemImage: "books.vertical") {
                if let series = book.series { openSeries(series.id) }
                else { searchFocused = false; seriesBook = book }
            }
            if book.series != nil {
                Button("Move to a series…", systemImage: "arrow.right") {
                    searchFocused = false
                    seriesBook = book
                }
            }
            Button(book.isFavorite ? "Remove from favorites" : "Add to favorites", systemImage: book.isFavorite ? "heart.slash" : "heart") { library.toggleFavorite(book.id) }
            if let file = library.fileURL(book), let share = LibraryBookShare(book: book, file: file) {
                Button("Share book", systemImage: "square.and.arrow.up") {
                    guard sharingBook == nil else { return }
                    do { sharingBook = try share.stage() }
                    catch LibraryError.unavailable { showingShareUnavailable = true }
                    catch { showingShareError = true }
                }
            } else {
                Button("Download to share", systemImage: "square.and.arrow.up") { showingShareUnavailable = true }
            }
            Button("Remove book", systemImage: "trash", role: .destructive) { requestRemoval(book) }
        }
    }

    private var favoriteHeart: some View {
        Image(systemName: "heart.fill").font(.caption2).foregroundStyle(theme.accent)
    }

    private func bookAccessibilityLabel(_ book: Book) -> Text {
        if !allowsGridSizes {
            return Text("\(book.title), \(book.author), \(book.format.label)" + (book.series.map {
                ", volume \(library.volumeNumber(book.id) ?? $0.position) of \($0.name)"
            } ?? ""))
        }
        var parts = [book.title, book.author, book.format.label]
        if let series = book.series {
            let number = library.volumeNumber(book.id) ?? series.position
            parts.append(String(localized: "Volume \(number), \(series.name)"))
        }
        if book.isFavorite { parts.append(String(localized: "Favorite")) }
        return Text(parts.filter { !$0.isEmpty }.joined(separator: ", "))
    }

    private func bookAccessibilityValue(_ book: Book) -> Text {
        guard allowsGridSizes else { return book.isFinished ? Text("Finished") : Text("") }
        var parts = [book.isFinished || book.lastOpenedAt != nil ? ReadingStatus(book).localizedLabel : String(localized: "Unread")]
        if sync.downloading.contains(book.id) { parts.append(String(localized: "Downloading…")) }
        else {
            switch sync.file(of: book) {
            case .here: break
            case .inICloud: parts.append(String(localized: "In iCloud Drive"))
            case .notDownloaded: parts.append(String(localized: "Not downloaded"))
            case .missing: parts.append(String(localized: "File missing"))
            }
        }
        return Text(parts.joined(separator: ", "))
    }

    private func requestRemoval(_ book: Book) {
        if readingPlaces.hasHistory(edition: book.fingerprint) || !readingPlaces.isAvailable
            || history.hasHistory(book: book.fingerprint) || !history.isAvailable {
            deletingWithHistory = book
        } else {
            deleting = book
        }
    }

    private func openBook(_ id: UUID) { chat.close(); onOpen(id) }
    private var cloudOnly: Int { library.books.filter { !library.isDownloaded($0) }.count }
    private func coverBadges(_ book: Book) -> some View {
        HStack(alignment: .top, spacing: 2) {
            if book.isFinished {
                cloudBadge(book)
                Spacer(minLength: 0)
                if gridSize == .large {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark")
                        Text("Finished").lineLimit(1).minimumScaleFactor(0.65)
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(theme.onAccent)
                    .padding(.horizontal, 7).padding(.vertical, 5)
                    .background(theme.accent, in: .capsule)
                    .padding(6)
                    .accessibilityHidden(true) // Announced as the book button's value.
                } else {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(theme.onAccent)
                        .frame(width: 22, height: 22)
                        .background(theme.accent, in: .circle)
                        .padding(4)
                        .accessibilityHidden(true)
                }
            } else {
                Spacer(minLength: 0)
                cloudBadge(book)
            }
        }
    }
    /// Books synced from iCloud Drive whose files are not on this device yet.
    @ViewBuilder private func cloudBadge(_ book: Book) -> some View {
        let compact = gridSize != .large
        let innerPadding: CGFloat = compact ? 5 : 7
        let inset: CGFloat = compact ? 4 : 6
        if sync.downloading.contains(book.id) {
            ProgressView().controlSize(compact ? .mini : .regular)
                .padding(innerPadding).background(.thinMaterial, in: .circle).padding(inset)
        } else if sync.isConnected, !library.isDownloaded(book) {
            Image(systemName: "icloud.and.arrow.down")
                .font(compact ? .system(size: 12, weight: .semibold) : .caption.weight(.semibold)).foregroundStyle(.blue)
                .padding(innerPadding).background(.thinMaterial, in: .circle).padding(inset)
                .accessibilityLabel("In iCloud Drive").accessibilityIdentifier("cloudBadge-\(book.title)")
        }
    }
    /// A book whose file is not here while this device does not sync: it cannot open as it is.
    @ViewBuilder private func absentBadge(_ book: Book) -> some View {
        let file = sync.file(of: book)
        if file == .notDownloaded || file == .missing {
            let name = file == .missing ? Text("File missing") : Text("Not downloaded")
            let compact = gridSize != .large
            HStack(spacing: 4) {
                Image(systemName: file == .missing ? "exclamationmark.triangle" : "icloud.slash")
                if !compact { name.lineLimit(1).minimumScaleFactor(0.65) }
            }
            .font(compact ? .system(size: 12, weight: .semibold) : .caption2.weight(.semibold)).foregroundStyle(.primary)
            .padding(.horizontal, compact ? 5 : 7).padding(.vertical, 5)
            .background(.regularMaterial, in: .capsule).padding(compact ? 4 : 6)
            .accessibilityElement(children: .ignore).accessibilityLabel(name).accessibilityIdentifier("absentBadge-\(book.title)")
        }
    }
    private var bestsellerShelf: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Bestsellers").font(.title2.weight(.semibold))
                Spacer()
                Button("See all", action: onBestsellers).font(.subheadline.weight(.semibold)).accessibilityIdentifier("bestsellerSeeAll")
            }
            if discovery.books.isEmpty {
                if discovery.isLoading { ProgressView("Loading bestseller lists…") }
                else { Text("Explore Indie and New York Times lists.").font(.subheadline).foregroundStyle(.secondary) }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(discovery.books.prefix(6)) { entry in
                            Button { searchFocused = false; bestsellerBook = entry } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    BestsellerCover(book: entry)
                                    Text(entry.title).font(.caption.weight(.semibold)).foregroundStyle(.primary).lineLimit(2)
                                    Text(entry.author).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                }.frame(width: 96, alignment: .leading)
                            }.buttonStyle(.plain).accessibilityIdentifier("bestsellerShelfBook-\(entry.rank)")
                        }
                    }.padding(.horizontal, 24)
                }.padding(.horizontal, -24)
            }
        }
    }
    private var discoverShelf: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(catalog.shelfFeed == .recommended ? "Recommended for you" : "Popular on Z-Library").font(.title2.weight(.semibold))
                    .accessibilityIdentifier("discoverShelfTitle")
                Spacer()
                Button("See all") { onDiscover(catalog.shelfFeed) }.font(.subheadline.weight(.semibold)).accessibilityIdentifier("discoverSeeAll")
            }
            if catalog.shelfLoading { ProgressView("Refreshing Z-Library…").font(.caption).accessibilityIdentifier("discoverShelfLoading") }
            if let error = catalog.shelfError {
                Text(error).font(.caption).foregroundStyle(.secondary).accessibilityIdentifier("discoverShelfError")
                HStack {
                    Button("Try again") { Task { await catalog.loadShelf(force: true) } }.accessibilityIdentifier("retryDiscoverShelf")
                    Button("Open in Discover") { onDiscover(catalog.shelfFeed) }
                }.font(.caption).disabled(catalog.shelfLoading)
            } else if shelf.isEmpty, !catalog.shelfLoading, catalog.shelf.isEmpty {
                Text("Z-Library has no recommendations for this account yet.").font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("discoverShelfEmpty")
            }
            if !shelf.isEmpty { catalogRow(shelf, identifier: "discoverShelfBook") }
        }
    }
    private func catalogSearch(_ lookup: LibrarySearch) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Button {
                guard searchText == lookup.query else { return }
                searchFocused = false
                onSearchCatalog(lookup.query)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "magnifyingglass").font(.title3).foregroundStyle(theme.accent).frame(width: 42, height: 42)
                        .background(theme.accent.opacity(0.1), in: .rect(cornerRadius: 11))
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Search Z-Library for “\(lookup.query)”").font(.headline).foregroundStyle(.primary).lineLimit(2)
                        Text("Find it and add it to your library").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
                }.padding(14).frame(maxWidth: .infinity, alignment: .leading).background(theme.surface, in: .rect(cornerRadius: 14)).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("librarySearchZLibrary")
            if lookup.canPreviewCatalog, let (request, catalogMatches) = catalogPreview, request == lookup, !catalogMatches.isEmpty {
                Text("Matches on Z-Library").font(.subheadline).foregroundStyle(.secondary)
                catalogRow(catalogMatches, identifier: "librarySearchMatch")
            }
        }
    }
    private func catalogRow(_ books: [ZLibraryBook], identifier: String) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(books) { book in
                    Button { searchFocused = false; catalogBook = book } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            ZLibraryCover(book: book)
                            Text(book.title).font(.caption.weight(.semibold)).foregroundStyle(.primary).lineLimit(2)
                            Text(book.author.isEmpty ? "Unknown author" : book.author).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }.frame(width: 96, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityIdentifier("\(identifier)-\(book.remoteID)")
                }
            }.padding(.horizontal, 24)
        }.padding(.horizontal, -24)
    }
    private func continueReadingShelf(_ books: [Book], total: Int, proxy: ScrollViewProxy) -> some View {
        ContinueReadingShelf(books: books, total: total, onOpen: openBook, onMarkFinished: markFinished,
                             onRemove: { book in withAnimation { undo = library.removeFromContinueReading(book.id) } },
                             onAbout: { book in searchFocused = false; aboutBook = book },
                             onWhereIRead: openWhereIRead,
                             onSeries: { book in if let id = book.series?.id { openSeries(id) } },
                             onSeeAll: { filter = .reading; withAnimation { proxy.scrollTo("libraryHeader", anchor: .top) } })
    }
    private func openWhereIRead(_ book: Book) {
        searchFocused = false
        placesBook = book
    }
    private func openAfterAbout() {
        if let id = pendingAboutOpen {
            pendingAboutOpen = nil
            openBook(id)
        } else {
            readPending()
        }
    }
    private func readPending() {
        guard let read = pendingRead else { return }
        pendingRead = nil; chat.close(); readFromHere(read.book, read.locator)
    }
    private func markFinished(_ book: Book) { withAnimation { undo = library.markFinished(book.id) } }
    /// Right after a mark or removal by hand: what happened, and Undo.
    @ViewBuilder private var undoBar: some View {
        if let change = undo {
            HStack(spacing: 12) {
                Text(change.message).font(.subheadline).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                Button("Undo") { library.undo(change); withAnimation { undo = nil } }
                    .font(.subheadline.weight(.semibold)).accessibilityIdentifier("undoContinueReading")
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background(.regularMaterial, in: .rect(cornerRadius: 14))
            .padding(.horizontal, 16).padding(.top, 8)
            .transition(.move(edge: .top).combined(with: .opacity))
            .accessibilityElement(children: .contain).accessibilityIdentifier("continueReadingUndo")
        }
    }
}

/// The Library shortcut tiles side by side at their own widths and one common height. When they
/// overflow and the screen edge would fall in a gap, or show only a sliver of the next tile, the
/// last whole tile grows to run `peek` past the edge, so the row always looks cut and scrollable.
struct LibraryTileRow: Layout {
    var visibleWidth: CGFloat
    var leading: CGFloat
    var spacing: CGFloat
    var peek: CGFloat = 32

    /// Which tile grows, and by how much, for natural `widths` starting `leading` from the edge.
    static func stretch(_ widths: [CGFloat], visible: CGFloat, leading: CGFloat, spacing: CGFloat, peek: CGFloat) -> (index: Int, extra: CGFloat)? {
        guard visible > 0 else { return nil }
        var x = leading
        for index in widths.indices {
            let end = x + widths[index]
            if end >= visible + peek { return nil }                       // clearly cut by the edge
            let isLast = index == widths.count - 1
            if isLast { return end <= visible ? nil : (index, visible + peek - end) }
            let next = end + spacing
            if next > visible - peek { return (index, visible + peek - end) } // the next one would barely show
            x = next
        }
        return nil
    }
    private func widths(_ subviews: Subviews) -> [CGFloat] {
        var widths = subviews.map { $0.sizeThatFits(.unspecified).width }
        if let grow = Self.stretch(widths, visible: visibleWidth, leading: leading, spacing: spacing, peek: peek) {
            widths[grow.index] += grow.extra
        }
        return widths
    }
    private func height(_ subviews: Subviews, _ widths: [CGFloat]) -> CGFloat {
        zip(subviews, widths).map { $0.sizeThatFits(ProposedViewSize(width: $1, height: nil)).height }.max() ?? 0
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let widths = widths(subviews)
        return CGSize(width: widths.reduce(0, +) + spacing * CGFloat(max(0, widths.count - 1)), height: height(subviews, widths))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let widths = widths(subviews), height = height(subviews, widths)
        var x = bounds.minX
        for (subview, width) in zip(subviews, widths) {
            subview.place(at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(width: width, height: height))
            x += width + spacing
        }
    }
}
