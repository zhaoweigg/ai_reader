import SwiftUI
import UniformTypeIdentifiers

@main
enum LeafReaderEntry {
    @MainActor
    static func main() {
        #if DEBUG
        if UITesting.flag(.featureGuideHost) {
            UITestFeatureGuideApp.main()
            return
        }
        #endif
        LibraryBookShareCopy.discardClosedCopies()
        LeafReaderApp.main()
    }
}

struct LeafReaderApp: App {
    @StateObject private var library: LibraryStore
    @StateObject private var aiSettings: AISettingsStore
    @StateObject private var catalog: ZLibraryStore
    @StateObject private var bestsellers: BestsellerStore
    @StateObject private var webNovels: WebNovelStore
    @StateObject private var bookLists: BookListStore
    @StateObject private var discoverLists: DiscoverListsStore
    @StateObject private var bookReviews: BookReviewStore
    @StateObject private var agentTraces: AgentTraceStore
    @StateObject private var sync: ICloudSync
    @StateObject private var places: ReadingPlaceJournal
    @StateObject private var placeCapture: ReadingPlaceCapture
    @StateObject private var placesRecovery: ReadingPlacesRecovery
    @StateObject private var portions: ReadingPortionStore
    @StateObject private var history: ReadingHistoryStore
    @StateObject private var goals: ReadingGoalStore
    @StateObject private var reminder: GoalReminder
    private let readingDefaults: UserDefaults

    init() {
        var root: URL?
        var seedSamples = true
        var defaults = UserDefaults.standard
        var chatProvider: (any ChatProvider)?
        var chatGPT: ChatGPTAccountStore?
        var chatCredentials = KeychainChatCredentials()
        var catalogClient: (any ZLibraryServing)?
        var catalogDiscovery = true
        var bestsellerService: (any BestsellerServing)?
        var bestsellerShelf = true
        var webNovelService: (any WebNovelServing)?
        var bookListService: (any BookListServing)?
        var reviewService: (any BookReviewServing)?
        var reviewNYTKey: String?
        var syncFolder: URL?
        #if DEBUG
        if let id = UITesting.testID {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("LeafUITests/\(id.uuidString)", isDirectory: true)
            seedSamples = !UITesting.flag(.emptyLibrary)
            // Book pages never ask the live review sites during UI tests.
            reviewService = UITestBookReviewClient(); reviewNYTKey = UITestBookReviewClient.nytKey
            chatCredentials.service = "com.leafreader.uitests.\(id.uuidString)"
            if UITesting.flag(.chatMock) {
                chatProvider = UITestChatProvider(slow: UITesting.flag(.chatSlow))
            }
            if UITesting.flag(.chatRecovery) { chatProvider = UITestRecoveryChatProvider() }
            defaults = UITesting.defaults
            if let setup = UITesting.value(.aiSetup) { UITestAISetup.seed(setup, defaults: defaults, credentials: chatCredentials) }
            if UITesting.flag(.syncFixture), let root {
                syncFolder = UITestSyncFixture.seed(next: root)
                defaults.set(false, forKey: ICloudSync.Keys.keepBooks)
            }
            if UITesting.flag(.unreadableLibrary), let root, let disk = try? LibraryDisk(root: root) { try? Data("{".utf8).write(to: disk.manifest) }
            if UITesting.flag(.chatgptConnected) {
                chatGPT = ChatGPTAccountStore.uiTestConnected(defaults: defaults, credentials: chatCredentials)
            }
            // UI tests never reach the live catalog from the library; shelf cases opt in.
            catalogDiscovery = UITesting.flag(.zlibMock) && UITesting.flag(.zlibShelf)
            bestsellerShelf = UITesting.flag(.bestsellersMock)
            if bestsellerShelf { bestsellerService = UITestBestsellerClient(); catalogClient = UITestZLibraryClient() }
            if UITesting.flag(.webNovelsMock) { webNovelService = UITestWebNovelClient(); catalogClient = UITestZLibraryClient() }
            if UITesting.flag(.bookListsMock) { bookListService = UITestBookListClient(); catalogClient = UITestZLibraryClient() }
            if UITesting.flag(.zlibMock) {
                catalogClient = UITestZLibraryClient()
                if UITesting.flag(.zlibWebsiteFixture) {
                    defaults.set("https://catalog.example", forKey: "zlibrary.origin")
                }
            }
        } else if NSClassFromString("XCTestCase") != nil {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("LeafUnitTests/\(UUID().uuidString)", isDirectory: true)
            seedSamples = false
            catalogDiscovery = false
            bestsellerShelf = false
        }
        #endif
        PortionSettings.adoptGoalPaceSwitch(defaults)
        let libraryStore = LibraryStore(root: root, seedSamples: seedSamples)
        _library = StateObject(wrappedValue: libraryStore)
        #if DEBUG
        if let state = UITesting.value(.seriesBrowseFixture) { try? UITestShelfFixture.seedSeries(libraryStore, state: state) }
        if UITesting.flag(.chatComparison) { UITestComparisonFixture.seed(libraryStore) }
        if let fixture = UITesting.value(.seriesManagement) { UITestSeriesManagement.seed(libraryStore, fixture: fixture) }
        // A saved place for the Bookmarks tab's chat, without opening a book first.
        if UITesting.flag(.savedFixture), let book = libraryStore.books.first(where: { $0.format != .pdf }), book.bookmarks.isEmpty {
            libraryStore.toggleBookmark(book.id, locator: "leaf-ui-saved-fixture", fraction: 0.42, label: "Fixture bookmark")
        }
        // A series of three owned volumes: the contents fixture book, The Art of Noticing, A Short History of Stars.
        if UITesting.flag(.seriesFixture), !libraryStore.books.contains(where: { $0.series != nil }),
           let first = libraryStore.books.first(where: { $0.title == "Contents Location" }) {
            let titles = ["The Art of Noticing", "A Short History of Stars"]
            let rest = titles.compactMap { title in libraryStore.books.first { $0.title == title }?.id }
            libraryStore.setSeries(UUID(), name: "Harbour Tales", members: [first.id] + rest)
        }
        if UITesting.flag(.seriesUnavailable),
           let next = libraryStore.books.first(where: { $0.title == "The Art of Noticing" }),
           let file = libraryStore.fileURL(next) {
            try? FileManager.default.removeItem(at: file)
        }
        // The contents fixture book, finished, with two saved passages to choose a favorite from.
        if UITesting.flag(.aboutFinished), let book = libraryStore.books.first(where: { $0.title == "Contents Location" }), book.annotations.isEmpty {
            libraryStore.update(book.id, { book in
                book.progress = 1; book.lastOpenedAt = Date(); book.finishedAt = Date(); book.finishedUpdatedAt = Date()
                book.annotations = [
                    BookAnnotation(text: "The tide went out slowly over the flats, and the gulls followed it.", locator: "epubcfi(/6/2!/4/4)", chapter: "Chapter One", fraction: 0.1),
                    BookAnnotation(text: "Calling to each other across the shining mud.", locator: "epubcfi(/6/6!/4/6)", chapter: "Chapter Three", fraction: 0.9, color: .green)
                ]
            }, immediately: true)
        }
        #endif
        // Where I read keeps its own journal: on this device only, outside the library and its sync.
        #if DEBUG
        if UITesting.flag(.placesSeattle161) { UITestPlacesFixture.writeSeattle161(to: ReadingPlaceJournal.directory(in: root)) }
        if UITesting.flag(.placesBothell) { UITestPlacesFixture.writeBothell(to: ReadingPlaceJournal.directory(in: root), books: libraryStore.books) }
        if UITesting.flag(.placesRemote) { UITestPlacesFixture.writeRemote(to: ReadingPlaceJournal.directory(in: root), books: libraryStore.books) }
        if UITesting.flag(.placesFrontMatter) { UITestPlacesFixture.writeFrontMatter(to: ReadingPlaceJournal.directory(in: root), books: libraryStore.books) }
        #endif
        let journal = ReadingPlaceJournal(directory: ReadingPlaceJournal.directory(in: root))
        #if DEBUG
        if UITesting.flag(.placesFixture) { UITestPlacesFixture.seed(journal, books: libraryStore.books) }
        if UITesting.flag(.journeyFixture) { UITestJourneyFixture.seed(journal, books: libraryStore.books) }
        #endif
        _places = StateObject(wrappedValue: journal)
        // Today's portion keeps its own records beside the library, outside Documents and backups.
        let portionStore = ReadingPortionStore(directory: ReadingPortionStore.directory(in: root))
        libraryStore.portions = portionStore
        #if DEBUG
        UITestPortionFixture.seed(portionStore, library: libraryStore)
        #endif
        _portions = StateObject(wrappedValue: portionStore)
        // Reading statistics keep their own files in Application Support, in the device backup.
        var historyCalendar = Calendar.autoupdatingCurrent
        var historyNow: () -> Date = Date.init
        #if DEBUG
        if UITestHistoryFixture.isActive { historyCalendar = UITestHistoryFixture.calendar; historyNow = UITestHistoryFixture.clock(calendar: historyCalendar) }
        #endif
        let historyStore = ReadingHistoryStore(directory: ReadingHistoryStore.directory(in: root), calendar: historyCalendar, now: historyNow)
        #if DEBUG
        UITestHistoryFixture.seed(historyStore, library: libraryStore)
        #endif
        var clockNow = ReadingClock.systemNow
        #if DEBUG
        if UITesting.flag(.historyOn) { historyStore.answerOffer(keep: true) }
        // UI tests cannot wait five minutes for a sitting to end: the clock runs faster.
        if let scale = UITesting.value(.historyClock).flatMap(Double.init), scale > 0 {
            let base = ClockTime(steady: ProcessInfo.processInfo.systemUptime, wall: Date(), zone: .current)
            clockNow = {
                let elapsed = (ProcessInfo.processInfo.systemUptime - base.steady) * scale
                return ClockTime(steady: base.steady + elapsed, wall: base.wall.addingTimeInterval(elapsed), zone: .current)
            }
        }
        #endif
        libraryStore.clock = ReadingClock(store: historyStore, now: clockNow)
        _history = StateObject(wrappedValue: historyStore)
        // Set reading goal keeps the counted-books list in Application Support, in the device backup,
        // and in the sync folder when sync is on. It works with reading history off.
        var goalCalendar = ReadingGoalStore.gregorian()
        var goalNow: () -> Date = Date.init
        #if DEBUG
        if UITestGoalFixture.isActive { goalCalendar = ReadingGoalStore.gregorian(.current) }
        if let clock = UITestGoalFixture.clock(calendar: goalCalendar) { goalNow = clock }
        UITestGoalFixture.writeNewer(to: ReadingGoalStore.directory(in: root))
        #endif
        let goalStore = ReadingGoalStore(directory: ReadingGoalStore.directory(in: root), defaults: defaults, calendar: goalCalendar, now: goalNow)
        #if DEBUG
        UITestGoalFixture.seed(goalStore, library: libraryStore)
        #endif
        libraryStore.goals = goalStore
        _goals = StateObject(wrappedValue: goalStore)
        // Set reading goal: the reminder. Its centre is the notification delegate from launch, so a tap that opens Leaf arrives.
        var reminderCenter: (any NotificationScheduling)?
        #if DEBUG
        reminderCenter = GoalReminderProbe.testCenter()
        #endif
        let goalReminder = GoalReminder(center: reminderCenter ?? SystemNotificationCenter(), defaults: defaults, calendar: goalCalendar, now: goalNow)
        goalReminder.attach(goals: goalStore, library: { [weak libraryStore] in libraryStore?.books ?? [] })
        // Every page turn, scroll or spoken passage on this iPhone: no reminder today.
        libraryStore.onReading = { [weak goalReminder] _ in goalReminder?.noteReading(at: goalNow()) }
        _reminder = StateObject(wrappedValue: goalReminder)
        var placeSchedule = ReadingPlaceCapture.Schedule()
        #if DEBUG
        // UI tests cannot wait ten minutes for a second checkpoint.
        if let seconds = UITesting.value(.placesSchedule)?.split(separator: ",").compactMap({ Double($0) }), seconds.count == 2 {
            placeSchedule.second = seconds[0]; placeSchedule.spacing = seconds[1]
        }
        #endif
        let capture = ReadingPlaceCapture(journal: journal, locator: SystemPlaceLocator(), defaults: defaults, schedule: placeSchedule)
        libraryStore.places = capture
        _placeCapture = StateObject(wrappedValue: capture)
        var verifyRecoveryFolder: ReadingPlacesRecovery.Verifier = { try ReadingPlacesRecoveryFolder.verify($0) }
        #if DEBUG
        // The simulator has no iCloud Drive, so a UI test names the outcome of the folder check.
        let recoveryFixture = Set((UITesting.value(.placesRecovery) ?? "").split(separator: ","))
        if recoveryFixture.contains("private") { verifyRecoveryFolder = { $0.standardizedFileURL } }
        if recoveryFixture.contains("turned-off") {
            let directory = ReadingPlaceJournal.directory(in: root)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let legacy = #"{"device":"6F1C0E0A-55B5-4B7B-9E5B-0C8A3B3F6A11","enabled":false,"removeCopy":false,"savedRevision":-1}"#
            try? Data(legacy.utf8).write(to: directory.appendingPathComponent("recovery-settings.json"))
        }
        #endif
        _placesRecovery = StateObject(wrappedValue: ReadingPlacesRecovery(journal: journal,
            directory: ReadingPlaceJournal.directory(in: root), verify: verifyRecoveryFolder))
        _agentTraces = StateObject(wrappedValue: AgentTraceStore(directory: libraryStore.disk?.root.appendingPathComponent("AgentTraces", isDirectory: true)))
        _aiSettings = StateObject(wrappedValue: AISettingsStore(defaults: defaults, credentials: chatCredentials, providerOverride: chatProvider, chatGPTOverride: chatGPT))
        var catalogCredentials = chatCredentials
        catalogCredentials.service += ".zlibrary"
        #if DEBUG
        if UITesting.flag(.bestsellersMock) || UITesting.flag(.webNovelsMock) || UITesting.flag(.bookListsMock), !UITesting.flag(.bestsellersDisconnected) {
            let value = ZLibrarySession(userID: "bestseller-preview", userKey: "fixture-only")
            try? catalogCredentials.write(String(decoding: JSONEncoder().encode(value), as: UTF8.self), account: defaults.string(forKey: "zlibrary.origin") ?? "https://z-library.sk")
        }
        #endif
        _catalog = StateObject(wrappedValue: ZLibraryStore(defaults: defaults, credentials: catalogCredentials, client: catalogClient, discoversFromLibrary: catalogDiscovery))
        var bestsellerCredentials = chatCredentials; bestsellerCredentials.service += ".nytbooks"
        _bestsellers = StateObject(wrappedValue: BestsellerStore(defaults: defaults, credentials: bestsellerCredentials,
            service: bestsellerService ?? BestsellerFeedClient(), allowsAutomaticShelf: bestsellerShelf))
        _webNovels = StateObject(wrappedValue: WebNovelStore(defaults: defaults, service: webNovelService ?? WebNovelClient()))
        _bookLists = StateObject(wrappedValue: BookListStore(defaults: defaults, service: bookListService ?? BookListClient()))
        _discoverLists = StateObject(wrappedValue: DiscoverListsStore(defaults: defaults))
        // NYT reviews, on Discover's book pages, use the reader's own NYT Books key, when they saved one.
        _bookReviews = StateObject(wrappedValue: BookReviewStore(defaults: defaults, service: reviewService ?? BookReviewClient(),
            nytKey: { [bestsellerCredentials, reviewNYTKey] in reviewNYTKey ?? ((try? bestsellerCredentials.read(account: "nyt-books")) ?? nil) }))
        readingDefaults = defaults
        if root == nil, let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            Task.detached(priority: .utility) { try? RetiredVoicePackCleanup.removeDownloadedPack(applicationSupport: support) }
        }
        let syncState = root.map { $0.appendingPathComponent("SyncState", isDirectory: true) }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("LeafSync", isDirectory: true)
        _sync = StateObject(wrappedValue: ICloudSync(library: libraryStore, defaults: defaults, stateDirectory: syncState, folderOverride: syncFolder,
                                                     portions: portionStore, goals: goalStore))
        // The recorder is configured on every launch so Settings › Diagnostics
        // can turn it on and off; the drift UI tests start with it on, so its
        // observer recognizer is proven not to change how reader taps behave.
        var diagnosticsEnvironment = ProcessInfo.processInfo.environment
        #if DEBUG
        if UITesting.flag(.scrollTouchTrace) { diagnosticsEnvironment["LEAF_SCROLL_DIAGNOSTICS"] = "1" }
        #endif
        ReaderScrollDiagnostics.shared.configure(defaults: defaults, environment: diagnosticsEnvironment,
            directory: (root ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first)?.appendingPathComponent("Diagnostics", isDirectory: true))
    }

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if UITesting.flag(.readingMapFixture) {
                UITestReadingMapFixture()
            } else if UITesting.flag(.placesPrivacyFixture) {
                UITestReadingPlacesPrivacy()
            } else if UITesting.flag(.journeyCardPrivacyFixture) {
                UITestBookJourneyCardPrivacy(library: library)
            } else {
                libraryView
            }
            #else
            libraryView
            #endif
        }
    }

    private var libraryView: some View {
        AppView(defaults: readingDefaults).environmentObject(library).environmentObject(aiSettings).environmentObject(catalog).environmentObject(bestsellers).environmentObject(bestsellers.matching).environmentObject(webNovels).environmentObject(bookLists).environmentObject(discoverLists).environmentObject(bookReviews).environmentObject(agentTraces).environmentObject(sync).environmentObject(places).environmentObject(placeCapture).environmentObject(placesRecovery).environmentObject(portions).environmentObject(history).environment(\.readingHistory, history).environmentObject(goals).environment(\.readingGoals, goals).environmentObject(reminder).defaultAppStorage(readingDefaults).tint(LeafStyle.accent)
            .task(priority: .utility) {
                // After the first screen, so that the answer is there when a PDF opens.
                try? await Task.sleep(for: .seconds(1))
                PDFPictureCheck.shared.start()
            }
            #if DEBUG
            .environment(\.coverSearch, UITesting.isActive ? UITestCoverSearchClient() as any CoverSearching : CoverSearchClient())
            .background(UITestSceneGeometryBridge())
            .overlay(alignment: .topTrailing) { if UITesting.flag(.historyProbe) { ReadingClockProbe(clock: library.clock) } }
            .overlay(alignment: .bottom) { if GoalReminderProbe.isShown { GoalReminderProbe(reminder: reminder, goals: goals).padding(.bottom, 64) } }
            .background(UITestScrollTouchProbe())
            #endif
    }
}

struct ReadingDestination: Identifiable {
    let id: UUID
    var locator: String? = nil
    /// Opened from a remembered place: the reader offers the way back to the saved place.
    var returnsToSaved = false
}

extension EnvironmentValues {
    /// Opens the reader at a remembered place (Where I read's Read from here). A view that
    /// presents Where I read in a sheet overrides it to close the sheet first.
    @Entry var readFromHere: (_ book: UUID, _ locator: String) -> Void = { _, _ in }
}

enum AppTab: Hashable { case library, discover, bookmarks, settings }

struct AppView: View {
    @AppStorage("reader.theme") private var themeName = ReadingTheme.day.rawValue
    private var theme: ReadingTheme { ReadingTheme(rawValue: themeName) ?? .day }
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var catalog: ZLibraryStore
    @EnvironmentObject private var bestsellers: BestsellerStore
    @EnvironmentObject private var webNovels: WebNovelStore
    @EnvironmentObject private var bookLists: BookListStore
    @EnvironmentObject private var discoverLists: DiscoverListsStore
    @EnvironmentObject private var sync: ICloudSync
    @EnvironmentObject private var placesRecovery: ReadingPlacesRecovery
    @EnvironmentObject private var reminder: GoalReminder
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab = AppTab.library
    @State private var libraryTop = 0
    @State private var discoverStack = UUID()
    @StateObject private var discoverChat = TabChat()
    @StateObject private var goalLibraryVisibility: GoalLibraryVisibility
    @State private var importing = false
    @State private var destination: ReadingDestination?
    @State private var pendingURLs: [URL] = []
    @State private var drainingImports = false

    init(defaults: UserDefaults = .standard) {
        _goalLibraryVisibility = StateObject(wrappedValue: GoalLibraryVisibility(defaults: defaults))
    }
    var body: some View {
        TabView(selection: $tab) {
            LibraryView(onImport: { importing = true }, onOpen: { open($0) },
                        onDiscover: { showCharts(bestsellers: false); catalog.show($0); tab = .discover },
                        onSearchCatalog: { showCharts(bestsellers: false); catalog.show(query: $0); tab = .discover },
                        onBestsellers: { showCharts(bestsellers: true); catalog.show(catalog.feed); tab = .discover })
                .environment(\.libraryTopRequest, libraryTop)
                .tabItem { Label("Library", systemImage: "books.vertical") }.tag(AppTab.library)
            NavigationStack {
                // Returning to the library also leaves the details of an added book.
                ZLibraryView(close: { tab = .library; discoverStack = UUID() })
            }.id(discoverStack)
                .modifier(TabChatHost(chat: discoverChat, finishMovingIdentifier: "finishMovingDiscoverChatButton",
                                      screen: { ChatScreen.discover(catalog, library: library, bestsellers: bestsellers, webNovels: webNovels, bookLists: bookLists) }))
                .tabItem { Label("Discover", systemImage: "safari") }.tag(AppTab.discover)
            BookmarksView(onOpen: { id, locator in open(id, locator: locator) })
                .tabItem { Label("Bookmarks", systemImage: "bookmark") }.tag(AppTab.bookmarks)
            SettingsView()
                .tabItem { Label("Settings", systemImage: "slider.horizontal.3") }.tag(AppTab.settings)
        }
        .environmentObject(goalLibraryVisibility)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): enqueue(urls)
            case .failure(let error): library.notice = LibraryNotice(title: "Could not open Files", message: error.localizedDescription)
            }
        }
        .onOpenURL { enqueue([$0]) }
        .task {
            // Discover opens on the list last chosen on this device.
            discoverLists.remembered?.show(catalog: catalog, bestsellers: bestsellers, novels: webNovels, lists: bookLists)
            await library.refreshMissingMetadata(); sync.schedule(after: 0)
        }
        .fullScreenCover(item: $destination, onDismiss: { library.flush() }) { target in
            ReaderView(bookID: target.id, initialLocator: target.locator, returnsToSaved: target.returnsToSaved, onOpenBook: { open($0) })
                .environmentObject(library).environment(\.leafTheme, theme)
        }
        .alert(item: $library.notice) { Alert(title: Text($0.title), message: Text($0.message), dismissButton: .default(Text("OK"))) }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                library.flush()
                Task { try? await catalog.saveWebsiteContext() }
            } else { sync.schedule(after: 0) }
        }
        .onChange(of: library.isImporting) { _, busy in if !busy { processQueue() } }
        .onChange(of: scenePhase, initial: true) { _, phase in
            placesRecovery.candidate = { [weak sync] in sync?.readingPlacesRecoveryCandidate }
            placesRecovery.setForeground(phase == .active)
            if phase == .active { reminder.cameToFront() } else { reminder.wentToBack() }
        }
        // A tapped reminder opens the Library at its top; a book already open stays open above it.
        .onChange(of: reminder.taps) { tab = .library; libraryTop += 1 }
        .readingPlacesPrivacyScope()
        .environment(\.leafTheme, theme)
        .environment(\.readFromHere) { id, locator in open(id, locator: locator, returnsToSaved: true) }
        .preferredColorScheme(theme.colorScheme)
        .tint(theme.accent)
        .toolbarBackground(theme.canvas, for: .tabBar)
    }
    /// A book synced from iCloud may not be on this device yet; download it first.
    /// Leaving Library for the catalog or the bestseller lists takes Discover off the other lists.
    private func showCharts(bestsellers show: Bool) { bestsellers.showingBestsellers = show; webNovels.showing = false; bookLists.showing = false }
    private func open(_ id: UUID, locator: String? = nil, returnsToSaved: Bool = false) {
        if let book = library.book(id), let notice = sync.unavailableNotice(for: book) { library.notice = notice; return }
        guard let book = library.book(id), !library.isDownloaded(book) else {
            destination = ReadingDestination(id: id, locator: locator, returnsToSaved: returnsToSaved); return
        }
        Task {
            do {
                try await sync.download(book)
                destination = ReadingDestination(id: id, locator: locator, returnsToSaved: returnsToSaved)
            } catch {
                library.notice = LibraryNotice(title: "Could not download “\(book.title)”",
                    message: "Check that iCloud Drive is on and connected, then try again. \(error.localizedDescription)")
            }
        }
    }
    private func enqueue(_ urls: [URL]) { pendingURLs.append(contentsOf: urls); processQueue() }
    private func processQueue() {
        guard !drainingImports, !library.isImporting, !pendingURLs.isEmpty else { return }
        drainingImports = true
        Task {
            while !pendingURLs.isEmpty {
                let urls = pendingURLs
                pendingURLs.removeAll()
                await library.importBooks(urls)
            }
            drainingImports = false
        }
    }
}
