#if DEBUG
import Foundation

/// Launch context for XCUITest runs. Every value is inert unless the app was
/// launched with `--ui-testing`; Release builds contain none of this.
enum UITesting {
    static let launchArgument = "--ui-testing"
    static let isActive = ProcessInfo.processInfo.arguments.contains(launchArgument)
    /// Per-launch identifier that isolates defaults, Keychain and files between parallel test jobs.
    static var testID: UUID? { environment("LEAF_UI_TEST_ID").flatMap(UUID.init(uuidString:)) }
    /// A launch environment value, only while UI testing.
    static func environment(_ key: String) -> String? { isActive ? ProcessInfo.processInfo.environment[key] : nil }
    /// The value of a registered launch key, only while UI testing.
    static func value(_ key: UITestValue) -> String? { environment(key.rawValue) }
    /// True when the launch environment sets the flag to "1".
    static func flag(_ flag: UITestFlag) -> Bool { environment(flag.rawValue) == "1" }
    /// The isolated defaults suite of this test launch, or the standard defaults.
    static var defaults: UserDefaults {
        testID.flatMap { UserDefaults(suiteName: "com.leafreader.uitests.\($0.uuidString)") } ?? .standard
    }
}

/// Every on/off switch the UI tests can set in the launch environment. The raw
/// value is the environment key the test target passes; adding a fixture means
/// adding a case here, so the full list of test seams stays in one place.
enum UITestFlag: String, CaseIterable {
    // About this book
    case aboutFinished = "LEAF_UI_ABOUT_FINISHED"
    // Series: the contents fixture book, then two samples, as three volumes
    case seriesFixture = "LEAF_UI_SERIES_FIXTURE"
    case seriesUnavailable = "LEAF_UI_SERIES_UNAVAILABLE"
    case seriesDownloadRetry = "LEAF_UI_SERIES_DOWNLOAD_RETRY"
    // Speech
    case appleSpeech = "LEAF_UI_APPLE_SPEECH"
    case failingSpeechFixture = "LEAF_UI_FAILING_SPEECH"
    // Audio
    case backgroundAudio = "LEAF_UI_BACKGROUND_AUDIO"
    // Bestsellers
    /// The finished About fixture leads Indie's nonfiction list, so one book has both pages.
    case bestsellersAboutBook = "LEAF_UI_BESTSELLERS_ABOUT_BOOK"
    case bestsellersDisconnected = "LEAF_UI_BESTSELLERS_DISCONNECTED"
    case bestsellersDownloadFailure = "LEAF_UI_BESTSELLERS_DOWNLOAD_FAILURE"
    case bestsellersEditionCounts = "LEAF_UI_BESTSELLERS_EDITION_COUNTS"
    case bestsellersFeedFailure = "LEAF_UI_BESTSELLERS_FEED_FAILURE"
    case bestsellersMock = "LEAF_UI_BESTSELLERS_MOCK"
    case bestsellersQuota = "LEAF_UI_BESTSELLERS_QUOTA"
    case bestsellersSlowDownload = "LEAF_UI_BESTSELLERS_SLOW_DOWNLOAD"
    // Book lists
    case bookListsFailure = "LEAF_UI_BOOK_LISTS_FAILURE"
    case bookListsMock = "LEAF_UI_BOOK_LISTS_MOCK"
    // Book reviews
    case bookReviewsFailure = "LEAF_UI_BOOK_REVIEWS_FAILURE"
    // ChatGPT
    case chatgptBrowser = "LEAF_UI_CHATGPT_BROWSER"
    case chatgptConnected = "LEAF_UI_CHATGPT_CONNECTED"
    // Chat
    case chatAgent = "LEAF_UI_CHAT_AGENT"
    case chatComparison = "LEAF_UI_CHAT_COMPARISON"
    case chatContextProbe = "LEAF_UI_CHAT_CONTEXT_PROBE"
    case chatFollow = "LEAF_UI_CHAT_FOLLOW"
    case chatImage = "LEAF_UI_CHAT_IMAGE"
    case chatMarkdown = "LEAF_UI_CHAT_MARKDOWN"
    case chatMock = "LEAF_UI_CHAT_MOCK"
    case chatPassages = "LEAF_UI_CHAT_PASSAGES"
    case chatRecovery = "LEAF_UI_CHAT_RECOVERY"
    case chatRecoveryAgent = "LEAF_UI_CHAT_RECOVERY_AGENT"
    case chatScrollLegacy = "LEAF_UI_CHAT_SCROLL_LEGACY"
    case chatScrollPerf = "LEAF_UI_CHAT_SCROLL_PERF"
    case chatScrollStream = "LEAF_UI_CHAT_SCROLL_STREAM"
    case chatSlow = "LEAF_UI_CHAT_SLOW"
    case chatSlowStart = "LEAF_UI_CHAT_SLOW_START"
    // Feature guide
    case featureGuideHost = "LEAF_UI_FEATURE_GUIDE_HOST"
    case bookSharePasteProbe = "LEAF_UI_BOOK_SHARE_PASTE_PROBE"
    // Find cover: a Chinese TXT, 城南旧事, with no author, joins the samples
    case coverFixture = "LEAF_UI_COVER_FIXTURE"
    // Find cover: every site fails once, then answers on Retry
    case coverSearchFailure = "LEAF_UI_COVER_SEARCH_FAILURE"
    // Find cover: no site answers at all, as when the phone is offline
    case coverOffline = "LEAF_UI_COVER_OFFLINE"
    // Find cover: Choose from Photos hands over a fixture photo instead of the system picker
    case coverPhotoFixture = "LEAF_UI_COVER_PHOTO_FIXTURE"
    // Dictation
    case dictationMock = "LEAF_UI_DICTATION_MOCK"
    // Empty
    case emptyLibrary = "LEAF_UI_EMPTY_LIBRARY"
    // Offline map
    case readingMapFixture = "LEAF_UI_READING_MAP_FIXTURE"
    case readingMapScrollFixture = "LEAF_UI_READING_MAP_SCROLL_FIXTURE"
    // Now
    case nowPlaying = "LEAF_UI_NOW_PLAYING"
    // Where I read: Night Ferry and Garden Notes in the library, with a journal of visits (UITestPlacesFixture)
    case placesFixture = "LEAF_UI_PLACES_FIXTURE"
    case placesLockedPDF = "LEAF_UI_PLACES_LOCKED_PDF"
    // Where I read: Settings › Where I read lists what was recorded, for capture tests
    case placesProbe = "LEAF_UI_PLACES_PROBE"
    // Book journey: five made-up books with visits for the player and the card (UITestJourneyFixture)
    case journeyFixture = "LEAF_UI_JOURNEY_FIXTURE"
    case journeyCardPrivacyFixture = "LEAF_UI_JOURNEY_CARD_PRIVACY_FIXTURE"
    // Book journey: an invisible element reporting the player's position, timer, map and fitted area
    case journeyProbe = "LEAF_UI_JOURNEY_PROBE"
    // Book journey: the player starts in manual mode, standing in for Reduce Motion or VoiceOver
    case journeyManual = "LEAF_UI_JOURNEY_MANUAL"
    // Book journey: the map counts as unavailable at once, standing in for an offline phone
    case journeyMapFails = "LEAF_UI_JOURNEY_MAP_FAILS"
    // Book journey: the map loads but never finishes, standing in for a slow network (no glide starts)
    case journeyMapSlow = "LEAF_UI_JOURNEY_MAP_SLOW"
    // Reading statistics: Keep reading history is on from launch, the offer answered
    case historyOn = "LEAF_UI_HISTORY_ON"
    // Reading statistics: the reader shows what the clock was told and filed (ReadingClockProbe)
    case historyProbe = "LEAF_UI_HISTORY_PROBE"
    // Reading statistics: the Library offers Keep reading history (UI tests see it only with this flag)
    case historyOffer = "LEAF_UI_HISTORY_OFFER"
    // Today's portion: an invisible element reporting the stop's state, foot label and stroke frame
    case portionProbe = "LEAF_UI_PORTION_PROBE"
    // Add Chinese names and a journal-only edition from another year to that fixture.
    case placesLibraryFixture = "LEAF_UI_PLACES_LIBRARY_FIXTURE"
    // Give the Library menus one book with visits and one without, both in progress.
    case placesMenuFixture = "LEAF_UI_PLACES_MENU_FIXTURE"
    case placesPrivacyFixture = "LEAF_UI_PLACES_PRIVACY_FIXTURE"
    // A journal as Leaf 1.61 left it around Seattle: every area named by its country only.
    case placesSeattle161 = "LEAF_UI_PLACES_SEATTLE_161"
    // With the places fixture: Night Ferry's journal as the owner's Bothell book had it, one
    // chapter opened again and again the same day, written by 1.63 and 1.64.0 (UITestPlacesFixture.writeBothell)
    case placesBothell = "LEAF_UI_PLACES_BOTHELL"
    // With the places fixture: Night Ferry read far from any town, in a journal as Leaf 1.85
    // left it, with those places unnamed (UITestPlacesFixture.writeRemote)
    case placesRemote = "LEAF_UI_PLACES_REMOTE"
    // With the places fixture: Night Ferry's journal with a memoir's contents, six entries of front
    // matter before Chapter 1, read once in Bothell at the start of Chapter 1 (UITestPlacesFixture.writeFrontMatter)
    case placesFrontMatter = "LEAF_UI_PLACES_FRONT_MATTER"
    // With the places fixture: one of the café visit's two highlights was removed on another device,
    // so Night Ferry no longer has it and the journal still names it
    case placesRemovedHighlight = "LEAF_UI_PLACES_REMOVED_HIGHLIGHT"
    // Library: two stand-in tiles after Series, so the shortcut row overflows at any text size
    case libraryExtraTiles = "LEAF_UI_LIBRARY_EXTRA_TILES"
    case libraryGridFixture = "LEAF_UI_LIBRARY_GRID_FIXTURE"
    // Recap
    case recapUnsourcedFirst = "LEAF_UI_RECAP_UNSOURCED_FIRST"
    // Saved
    case savedFixture = "LEAF_UI_SAVED_FIXTURE"
    case savedSearchFixture = "LEAF_UI_SAVED_SEARCH_FIXTURE"
    // Scene geometry
    case sceneGeometryFixture = "LEAF_UI_SCENE_GEOMETRY_FIXTURE"
    // Scroll
    case scrollTouchTrace = "LEAF_UI_SCROLL_TOUCH_TRACE"
    // Sync
    case syncFixture = "LEAF_UI_SYNC_FIXTURE"
    case syncOtherDevice = "LEAF_UI_SYNC_OTHER_DEVICE"
    // With the sync fixture: another device chose a cover from Photos for the synced sample
    case syncCover = "LEAF_UI_SYNC_COVER"
    // With the sync fixture: an EPUB and a PDF still in iCloud Drive, and a voice note on the synced
    // sample whose recording is nowhere (UITestSyncFixture.seedMissingRecording)
    case syncMissingRecording = "LEAF_UI_SYNC_MISSING_RECORDING"
    // The library file is there but cannot be read
    case unreadableLibrary = "LEAF_UI_UNREADABLE_LIBRARY"
    // Voice
    case voiceNotes = "LEAF_UI_VOICE_NOTES"
    // Web novels
    case webNovelsFeedFailure = "LEAF_UI_WEB_NOVELS_FEED_FAILURE"
    case webNovelsMock = "LEAF_UI_WEB_NOVELS_MOCK"
    // Zlib
    case zlibAsyncDetails = "LEAF_UI_ZLIB_ASYNC_DETAILS"
    case zlibFeedFailure = "LEAF_UI_ZLIB_FEED_FAILURE"
    case zlibGrid = "LEAF_UI_ZLIB_GRID"
    case zlibMock = "LEAF_UI_ZLIB_MOCK"
    case zlibPopularRedirect = "LEAF_UI_ZLIB_POPULAR_REDIRECT"
    case zlibRecommendationsEmpty = "LEAF_UI_ZLIB_RECOMMENDATIONS_EMPTY"
    case zlibRecommendationsFailure = "LEAF_UI_ZLIB_RECOMMENDATIONS_FAILURE"
    case zlibRepeatGuard = "LEAF_UI_ZLIB_REPEAT_GUARD"
    case zlibSearchRefused = "LEAF_UI_ZLIB_SEARCH_REFUSED"
    case zlibShelf = "LEAF_UI_ZLIB_SHELF"
    case zlibShelfEmpty = "LEAF_UI_ZLIB_SHELF_EMPTY"
    case zlibShelfRefresh = "LEAF_UI_ZLIB_SHELF_REFRESH"
    case zlibShelfRetry = "LEAF_UI_ZLIB_SHELF_RETRY"
    case zlibSlowDownload = "LEAF_UI_ZLIB_SLOW_DOWNLOAD"
    case zlibThumbnails = "LEAF_UI_ZLIB_THUMBNAILS"
    case zlibTrace = "LEAF_UI_ZLIB_TRACE"
    case zlibWebsiteFixture = "LEAF_UI_ZLIB_WEBSITE_FIXTURE"
    case zlibWebsiteProcessEnd = "LEAF_UI_ZLIB_WEBSITE_PROCESS_END"
    case zlibWebsiteStall = "LEAF_UI_ZLIB_WEBSITE_STALL"
}

/// Launch environment keys whose value is read, not just checked for "1".
enum UITestValue: String, CaseIterable {
    case testID = "LEAF_UI_TEST_ID"
    case audioStop = "LEAF_UI_AUDIO_STOP"
    /// Leaf's speaking pace, in characters a second at 1×, fixed for the run (Today's portion while listening).
    case listenPace = "LEAF_UI_LISTEN_PACE"
    // Chat
    case chatHistory = "LEAF_UI_CHAT_HISTORY"
    // AI settings saved before the first launch: "anthropic", or "retired" for what an older
    // Leaf saved for Chat Completions, with a key (UITestAISetup)
    case aiSetup = "LEAF_UI_AI_SETUP"
    // Contents
    case contentsBook = "LEAF_UI_CONTENTS_BOOK"
    case contentsFormat = "LEAF_UI_CONTENTS_FORMAT"
    case contentsLocator = "LEAF_UI_CONTENTS_LOCATOR"
    case seriesBrowseFixture = "LEAF_UI_SERIES_BROWSE_FIXTURE"
    // Continue reading: how many books are in progress (1–9), the second almost done
    case shelfBooks = "LEAF_UI_SHELF_BOOKS"
    // Library tabs: this many books (up to 16), four in progress, two finished, one favourite
    case libraryBooks = "LEAF_UI_LIBRARY_BOOKS"
    // Series management: ungrouped suggestions, or two same-name UUIDs and one ungrouped book.
    case seriesManagement = "LEAF_UI_SERIES_MANAGEMENT"
    // Offline map
    case readingMapLanguage = "LEAF_UI_READING_MAP_LANGUAGE"
    // Where I read: "zh" names the fixture's places in Chinese
    case placesLanguage = "LEAF_UI_PLACES_LANGUAGE"
    // Book journey: what happens during play, as "seconds:action" items separated by commas
    // (UITestJourneyPlayback): hide:<area>, show:<area>, rename:<area>:<name>, delete:<visit number>,
    // manual (VoiceOver comes on), cover (the screen is shared), deactivate
    case journeyDuringPlay = "LEAF_UI_JOURNEY_DURING_PLAY"
    // Quote of the day: a whole collection as JSON or "none", and the local time at launch (DailyQuotes)
    case dailyQuotes = "LEAF_UI_DAILY_QUOTES"
    case dailyQuoteClock = "LEAF_UI_DAILY_QUOTE_CLOCK"
    // Dictation
    case dictationNativeAudio = "LEAF_UI_DICTATION_NATIVE_AUDIO"
    // Where I read: seconds before the second location request and between later ones, as "3,6"
    case placesSchedule = "LEAF_UI_PLACES_SCHEDULE"
    // Where I read, comma-separated: "private" lets the sync fixture's folder pass as a private
    // iCloud Drive folder; "turned-off" starts with the settings 1.61.0 left after its copy was turned off
    case placesRecovery = "LEAF_UI_PLACES_RECOVERY"
    // Today's portion: this device's record for a sample book, described as in UITestPortionFixture
    case portionFixture = "LEAF_UI_PORTION_FIXTURE"
    // Today's portion: seconds to move "today" forward, optionally "@<time zone>" (PortionClock)
    case portionClock = "LEAF_UI_PORTION_CLOCK"
    // Today's portion, with the sync fixture: the record another device left in its folder
    case portionOtherDevice = "LEAF_UI_PORTION_OTHER_DEVICE"
    // Reading statistics: "week" or "noTokens", the records of 7–13 December 2026 (UITestHistoryFixture)
    case historyFixture = "LEAF_UI_HISTORY_FIXTURE"
    // Recap
    case recapClock = "LEAF_UI_RECAP_CLOCK"
    // Set reading goal (UITestGoalFixture): "2027-02-11" makes noon of that day today for the goal store
    case goalClock = "LEAF_UI_GOAL_CLOCK"
    // Set reading goal: "december", "feb", "june" or "closed", the goal and Library of plan section 3.8;
    // "newer", a goal file this Leaf cannot read
    case goalFixture = "LEAF_UI_GOAL_FIXTURE"
    // Set reading goal, with the sync fixture: "takeOff", "erase" or "target", the goal file another
    // device left in the folder; ",background" leaves it when Leaf first goes to the background
    case goalOtherDevice = "LEAF_UI_GOAL_OTHER_DEVICE"
    // Set reading goal's reminder: "fake", a recording notification centre and a probe; "system", the real one
    case goalReminder = "LEAF_UI_GOAL_REMINDER"
    // Reading statistics: the clock runs this many times faster than real time (ReadingClock)
    case historyClock = "LEAF_UI_HISTORY_CLOCK"
    // Voice
    case voiceNotePermission = "LEAF_UI_VOICE_NOTE_PERMISSION"
    // Zlib
    case zlibDetails = "LEAF_UI_ZLIB_DETAILS"
    case zlibSummary = "LEAF_UI_ZLIB_SUMMARY"
}
#endif
