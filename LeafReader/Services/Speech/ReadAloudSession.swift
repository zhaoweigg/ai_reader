import AVFoundation
import Combine
import MediaPlayer
import NaturalLanguage
import UIKit

struct ReadAloudSegment: Codable, Equatable {
    let offset: Int
    let length: Int
    let locator: String
}

struct ReadAloudPassage: Codable, Equatable {
    let text: String
    let locator: String
    let nextLocator: String
    let language: String
    let label: String
    let segments: [ReadAloudSegment]?
    /// Where the passage starts in its chapter's readable text and how long that
    /// text is, in UTF-16 units; the Lock Screen's time bar is estimated from them.
    let chapterOffset: Int?
    let chapterLength: Int?
    /// Today's stop in the spoken text, in UTF-16 units.
    let stopOffset: Int?

    init(text: String, locator: String, nextLocator: String, language: String, label: String, segments: [ReadAloudSegment] = [],
         chapterOffset: Int? = nil, chapterLength: Int? = nil, stopOffset: Int? = nil) {
        self.text = text; self.locator = locator; self.nextLocator = nextLocator
        self.language = language; self.label = label; self.segments = segments
        self.chapterOffset = chapterOffset; self.chapterLength = chapterLength
        self.stopOffset = stopOffset
    }
}

/// How fast narration moves through text, in UTF-16 units per second at 1×,
/// learned from actual speech so the Lock Screen's chapter times stay honest.
/// Chinese, Japanese and Korean read far fewer units per second than Latin text.
struct ReadAloudPace: Equatable {
    static let defaultsKey = "audio.paceAtNormalSpeed"
    /// Learned before 1.80.0 by dividing by speeds that were not true. Nothing tells which ones, so it
    /// cannot be corrected; the pace is learned again from the first stretch of listening.
    static let oldDefaultsKey = "audio.pace"
    static let defaults: [String: Double] = ["cjk": 4.5, "latin": 16]
    private(set) var rates: [String: Double]

    init(stored: [String: Double]? = nil) {
        rates = (stored ?? [:]).filter { $0.value.isFinite && $0.value > 0.5 && $0.value < 60 }
    }
    static func kind(of text: String, language: String) -> String {
        let code = language.lowercased()
        if code.hasPrefix("zh") || code.hasPrefix("ja") || code.hasPrefix("ko") { return "cjk" }
        if !code.isEmpty { return "latin" }
        var cjk = 0, letters = 0
        for scalar in text.unicodeScalars.prefix(300) {
            if scalar.properties.isAlphabetic {
                letters += 1
                switch scalar.value {
                case 0x2E80...0x9FFF, 0xAC00...0xD7AF, 0xF900...0xFAFF, 0x20000...0x3134F: cjk += 1
                default: break
                }
            }
        }
        return letters > 0 && cjk * 10 >= letters * 3 ? "cjk" : "latin"
    }
    func unitsPerSecond(_ kind: String) -> Double { rates[kind] ?? Self.defaults[kind] ?? 16 }
    /// Folds a measured stretch in; a short stretch is noise and leaves the estimate alone.
    mutating func learn(kind: String, units: Int, seconds: Double, speed: Double) {
        guard seconds >= 5, units >= 40, speed > 0 else { return }
        let measured = Double(units) / seconds / speed
        guard measured.isFinite, measured > 0.5, measured < 60 else { return }
        rates[kind] = rates[kind].map { $0 * 0.6 + measured * 0.4 } ?? measured
    }
}

struct ReadAloudBookmark: Codable, Equatable {
    let locator: String
    let offset: Int
}

struct ReadAloudSpokenPosition: Equatable {
    let passage: ReadAloudPassage
    let offset: Int
}

enum ReadAloudError: LocalizedError {
    case unavailable, noText, noVoice
    var errorDescription: String? {
        switch self {
        case .unavailable: return "Open the book before listening."
        case .noText: return "There is no readable text here. Image-only pages cannot be read aloud."
        case .noVoice: return "No matching voice is available. Choose a voice in listening settings."
        }
    }
}

/// The audio session used by Apple narration.
enum ReadAloudAudioSession {
    static let willActivate = Notification.Name("LeafWillActivateReadAloudAudio")
    /// Takes the spoken-audio playback category; other apps' audio ducks or pauses.
    static func activate() throws {
        NotificationCenter.default.post(name: willActivate, object: nil)
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .spokenAudio)
        try session.setActive(true)
    }
    /// Hands audio back to other apps. A failure leaves nothing to recover, so it is ignored.
    static func deactivate() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

/// The book a narration belongs to, as the Lock Screen and Control Center present it.
struct ReadAloudBookInfo: Equatable {
    var title: String
    var author: String
    var coverURL: URL?
}

/// What the Lock Screen and Control Center show and which of their buttons work.
struct ReadAloudNowPlayingInfo: Equatable {
    var title: String
    var author: String
    var chapter: String
    var isPlaying: Bool
    var canGoNext: Bool
    var canGoBack: Bool
    /// Estimated seconds into the chapter and the chapter's estimated length; nil
    /// when the passage carries no chapter extent, which leaves the time bar blank.
    var elapsed: Double? = nil
    var duration: Double? = nil
    /// The second line of the system player: the chapter, then the author. Only
    /// the title and this line are visible on the Lock Screen.
    var subtitle: String { [chapter, author].filter { !$0.isEmpty }.joined(separator: " · ") }
}

enum ReadAloudRemoteCommand { case play, pause, toggle, next, previous }

@MainActor protocol ReadAloudNowPlayingPresenting: AnyObject {
    /// Play, pause, next and previous from the Lock Screen, Control Center, headphones or CarPlay.
    var handler: ((ReadAloudRemoteCommand) -> Void)? { get set }
    func show(_ info: ReadAloudNowPlayingInfo, artwork: UIImage?)
    func clear()
}

/// The system Now Playing surfaces: `MPNowPlayingInfoCenter` fills the Lock Screen and
/// Control Center player, `MPRemoteCommandCenter` routes their buttons back. Passages
/// stand in for tracks, so next/previous move by passage and seeking stays off.
@MainActor final class SystemNowPlayingPresenter: ReadAloudNowPlayingPresenting {
    var handler: ((ReadAloudRemoteCommand) -> Void)?
    private var targets: [(MPRemoteCommand, Any)] = []
    init() {
        let center = MPRemoteCommandCenter.shared()
        for (command, action) in [(center.playCommand, ReadAloudRemoteCommand.play), (center.pauseCommand, .pause), (center.togglePlayPauseCommand, .toggle),
                                  (center.nextTrackCommand, .next), (center.previousTrackCommand, .previous)] {
            targets.append((command, command.addTarget { [weak self] _ in
                Task { @MainActor in self?.handler?(action) }
                return .success
            }))
        }
        for command in [center.skipForwardCommand, center.skipBackwardCommand, center.seekForwardCommand, center.seekBackwardCommand,
                        center.changePlaybackPositionCommand, center.changePlaybackRateCommand] { command.isEnabled = false }
    }
    deinit { for (command, target) in targets { command.removeTarget(target) } }
    func show(_ info: ReadAloudNowPlayingInfo, artwork: UIImage?) {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = true; center.pauseCommand.isEnabled = true; center.togglePlayPauseCommand.isEnabled = true
        center.nextTrackCommand.isEnabled = info.canGoNext; center.previousTrackCommand.isEnabled = info.canGoBack
        var payload: [String: Any] = [
            MPMediaItemPropertyTitle: info.title, MPMediaItemPropertyArtist: info.subtitle, MPMediaItemPropertyAlbumTitle: info.chapter,
            MPNowPlayingInfoPropertyPlaybackRate: info.isPlaying ? 1.0 : 0.0, MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue, MPNowPlayingInfoPropertyIsLiveStream: false
        ]
        // The system advances the elapsed time itself at the playback rate, so the
        // bar keeps moving between passages without a timer here.
        if let duration = info.duration, let elapsed = info.elapsed, duration > 0 {
            payload[MPMediaItemPropertyPlaybackDuration] = duration
            payload[MPNowPlayingInfoPropertyElapsedPlaybackTime] = min(elapsed, duration)
        }
        if let artwork { payload[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: artwork.size) { _ in artwork } }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = payload
    }
    func clear() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        let center = MPRemoteCommandCenter.shared()
        center.nextTrackCommand.isEnabled = false; center.previousTrackCommand.isEnabled = false
    }
    #if DEBUG
    /// What the system player currently holds, for UI tests: the simulator's
    /// Control Center carries no media module, so this is read in-app instead.
    static func probe() -> String {
        let info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        let center = MPRemoteCommandCenter.shared()
        let value: [String: Any] = [
            "title": info[MPMediaItemPropertyTitle] as? String ?? "", "artist": info[MPMediaItemPropertyArtist] as? String ?? "",
            "album": info[MPMediaItemPropertyAlbumTitle] as? String ?? "", "rate": info[MPNowPlayingInfoPropertyPlaybackRate] as? Double ?? -1,
            "artwork": info[MPMediaItemPropertyArtwork] != nil, "present": !info.isEmpty,
            "duration": info[MPMediaItemPropertyPlaybackDuration] as? Double ?? -1,
            "elapsed": info[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double ?? -1,
            "next": center.nextTrackCommand.isEnabled, "previous": center.previousTrackCommand.isEnabled,
            "play": center.playCommand.isEnabled, "pause": center.pauseCommand.isEnabled
        ]
        return (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
    #endif
}

@MainActor protocol ReadAloudSpeaking: AnyObject {
    var finished: (() -> Void)? { get set }
    var progressed: ((NSRange) -> Void)? { get set }
    func speak(_ text: String, language: String, voice: String, speed: Double) throws
    func pause()
    func resume() -> Bool
    func stop()
}
#if DEBUG
/// Exercise the player and its retry affordance without activating audio.
@MainActor private final class UITestFailingSpeaker: ReadAloudSpeaking {
    var finished: (() -> Void)?
    var progressed: ((NSRange) -> Void)?
    func speak(_ text: String, language: String, voice: String, speed: Double) throws { throw AppleReadingVoiceError.downloadRequired }
    func pause() {}
    func resume() -> Bool { false }
    func stop() {}
}
#endif
/// The iPhone voice. A passage is spoken as a queue of sentence/clause-sized
/// utterances rather than one utterance, because only
/// some voices report word ranges through `willSpeakRangeOfSpeechString`; with a
/// voice that reports none, a single utterance per passage left the highlight on
/// the passage's first line until the next passage. Every utterance start is
/// reported exactly through `didStart`, so progress is at least per sentence
/// with any voice and per word where the voice provides words.
@MainActor final class SystemReadAloudSpeaker: NSObject, ReadAloudSpeaking, AVSpeechSynthesizerDelegate {
    private var synthesizer: AVSpeechSynthesizer?
    /// Queued utterances with the UTF-16 offset of each chunk in the spoken text.
    typealias QueuedUtterance = (utterance: AVSpeechUtterance, offset: Int, firstWord: Int)
    private var queue: [QueuedUtterance] = []
    private var last: AVSpeechUtterance?
    /// Test hook: false ignores the voice's word ranges so chunk starts alone drive progress.
    var reportsWordRanges = true
    private let requiresHighQuality: Bool
    private let installedVoices: () -> [AppleReadingVoice]
    private let voiceCheck: ListenVoiceCheck?
    var finished: (() -> Void)?
    var progressed: ((NSRange) -> Void)?
    // Direct speaker adapters can exercise system timing with simulator voices.
    // Production always uses the strict downloaded-quality policy.
    init(requiresHighQuality: Bool = false, installedVoices: @escaping () -> [AppleReadingVoice] = { AppleVoiceCatalog.installed },
         voiceCheck: ListenVoiceCheck? = nil) {
        self.requiresHighQuality = requiresHighQuality; self.installedVoices = installedVoices; self.voiceCheck = voiceCheck
        super.init()
    }
    func speak(_ text: String, language: String, voice: String, speed: Double) throws {
        stop()
        if synthesizer == nil {
            synthesizer = AVSpeechSynthesizer(); synthesizer?.delegate = self
            synthesizer?.usesApplicationAudioSession = true
        }
        // Resolve eligibility before taking over the audio session: a missing
        // download must leave other audio untouched.
        let utterances = try utterances(for: text, language: language, voice: voice, speed: speed)
        try ReadAloudAudioSession.activate()
        queue = utterances
        last = queue.last?.utterance
        for item in queue { synthesizer?.speak(item.utterance) }
    }
    /// The only place Leaf makes utterances, so tests can render exactly what Listen would play.
    func utterances(for text: String, language: String, voice: String, speed: Double) throws -> [QueuedUtterance] {
        let recognizer = NLLanguageRecognizer(); recognizer.processString(text)
        var detected = recognizer.dominantLanguage?.rawValue
        if detected == "zh-Hans" { detected = "zh-CN" }
        if detected == "zh-Hant" { detected = "zh-TW" }
        let selected = try selectedVoice(identifier: voice, detectedLanguage: detected, sourceLanguage: language)
        let rate = voiceCheck?.rate(for: speed, voice: selected.identifier) ?? ListenSpeed.rate(for: speed)
        voiceCheck?.lastUsed = selected.identifier
        // A passage with no letters or digits yields no chunks; speak it whole.
        var chunks = ReadAloudSentenceSplitter.split(text)
        if chunks.isEmpty { chunks = [ReadAloudSentence(text: text, range: NSRange(location: 0, length: (text as NSString).length))] }
        return chunks.map { chunk in
            let utterance = AVSpeechUtterance(string: chunk.text)
            utterance.voice = selected; utterance.rate = rate
            #if DEBUG
            SilentTestAudio.apply(to: utterance)
            #endif
            let units = Array(chunk.text.utf16)
            let word = units.firstIndex { $0 == 0x20 || $0 == 0x0A || $0 == 0x09 || $0 == 0x3000 } ?? units.count
            return (utterance, chunk.range.location, max(1, word))
        }
    }
    private func selectedVoice(identifier: String, detectedLanguage: String?, sourceLanguage: String) throws -> AVSpeechSynthesisVoice {
        if requiresHighQuality {
            let language = detectedLanguage?.isEmpty == false ? detectedLanguage!
                : sourceLanguage.isEmpty ? AVSpeechSynthesisVoice.currentLanguageCode() : sourceLanguage
            guard let id = AppleVoiceCatalog.preferredIdentifier(selected: identifier, language: language, voices: installedVoices()),
                  let selected = AVSpeechSynthesisVoice(identifier: id),
                  selected.quality == .enhanced || selected.quality == .premium else { throw AppleReadingVoiceError.downloadRequired }
            return selected
        }
        guard let selected = AVSpeechSynthesisVoice(identifier: identifier)
            ?? AVSpeechSynthesisVoice(language: detectedLanguage ?? sourceLanguage)
            ?? AVSpeechSynthesisVoice(language: sourceLanguage)
            ?? AVSpeechSynthesisVoice(language: AVSpeechSynthesisVoice.currentLanguageCode()) else { throw ReadAloudError.noVoice }
        return selected
    }
    func pause() { synthesizer?.pauseSpeaking(at: .immediate) }
    func resume() -> Bool { synthesizer?.continueSpeaking() ?? false }
    func stop() { queue = []; last = nil; synthesizer?.stopSpeaking(at: .immediate) }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self, let item = self.queue.first(where: { $0.utterance === utterance }) else { return }
            self.progressed?(NSRange(location: item.offset, length: item.firstWord))
        }
    }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self, self.last === utterance else { return }
            self.queue = []; self.last = nil; self.finished?()
        }
    }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString characterRange: NSRange, utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self, self.reportsWordRanges, let item = self.queue.first(where: { $0.utterance === utterance }) else { return }
            self.progressed?(NSRange(location: item.offset + characterRange.location, length: characterRange.length))
        }
    }
}

/// Only the playing passage and one prefetched passage are retained. Source
/// loading and speech are separate so navigation/reflow cannot alter the cursor.
@MainActor final class ReadAloudSession: ObservableObject {
    enum State: Equatable { case idle, loading, playing, paused, finished, failed }
    @Published private(set) var state: State = .idle { didSet { if state != oldValue { publishNowPlaying() } } }
    @Published private(set) var passage: ReadAloudPassage? { didSet { if passage != oldValue { publishNowPlaying() } } }
    /// The book being read, for the Lock Screen and Control Center.
    var book: ReadAloudBookInfo? { didSet {
        guard book != oldValue else { return }
        artwork = book?.coverURL.flatMap { UIImage(contentsOfFile: $0.path) }
        publishNowPlaying()
    } }
    private var artwork: UIImage?
    private let nowPlaying: any ReadAloudNowPlayingPresenting
    private let clock: () -> TimeInterval
    private(set) var pace: ReadAloudPace
    /// The spoken offset and time at which the current uninterrupted stretch of
    /// speech began; its length and duration teach the pace.
    private var stretch: (offset: Int, start: TimeInterval, speed: Double)?
    private var lastPublishedAt: TimeInterval = -.infinity
    @Published private(set) var error: String?
    @Published private(set) var bookmark: ReadAloudBookmark?
    @Published private(set) var spokenText = ""
    @Published private(set) var pausedAtStop = false
    @Published var isPresented = false
    @Published var followsText: Bool { didSet {
        defaults.set(followsText, forKey: "audio.followsText")
        if followsText != oldValue, state == .playing, let stop = pendingStop, stop.locator == stopLocator {
            restartVoice()
        } else if isForeground, let passage, let spokenRange { highlight?(passage, spokenRange, followsText) }
    } }
    /// Set only when the reader picks a speed: that is what saves it, and what syncs.
    @Published var speed: Double { didSet {
        defaults.set(speed, forKey: ListenSpeed.key)
        guard speed != oldValue else { return }
        restartVoice()
        publishNowPlaying()
    } }
    @Published var voice: String { didSet { defaults.set(voice, forKey: "audio.voice"); restartVoice(); checkVoice() } }
    var source: ((String?, String?) async throws -> ReadAloudPassage?)?
    var stopLocator: String? { didSet { updateStop(previous: oldValue ?? observedStopLocator) } }
    var observedStopLocator: String? { didSet { updateStop(previous: stopLocator ?? oldValue) } }
    var onStopHeard: ((ReadAloudPassage, Int) -> Void)?
    var reveal: ((String) async -> Void)?
    var clearSource: (() -> Void)?
    var highlight: ((ReadAloudPassage?, NSRange, Bool) -> Void)?
    /// Each spoken stretch, in the foreground or not: the book was read now, at this place.
    var onSpoken: ((ReadAloudSpokenPosition) -> Void)?
    /// Narration was sent somewhere else: a new start, or a skip to the next or the previous passage.
    var onJump: (() -> Void)?
    private let speaker: any ReadAloudSpeaking
    private let voiceCheck: ListenVoiceCheck
    private let defaults: UserDefaults
    private let bookmarkURL: URL?
    private var loadTask: Task<Void, Never>?
    private var prefetch: (stop: String?, task: Task<ReadAloudPassage?, Error>)?
    private var stopRefresh: Task<Void, Never>?
    private var revealTask: Task<Void, Never>?
    private var generation = UUID()
    private var offset = 0
    private var utteranceOffset = 0
    private var speechEnd: Int?
    private var passageStop: String?
    private var heardStops: Set<String> = []
    private var spokenRange: NSRange?
    private var lastSpokenPosition: ReadAloudSpokenPosition?
    private var history: [String] = []
    private var isLoading = false
    private var isForeground = true
    private var lastSavedAt = Date.distantPast
    private var notificationTokens: [NSObjectProtocol] = []
    #if DEBUG
    private var backgroundStarts: [TimeInterval] = []
    private var firstBackgroundProgress: TimeInterval?
    private var backgroundStop: TimeInterval?
    /// Opt-in fixture evidence, with no book text, locators, or account data.
    var backgroundPlaybackTestEvidence: String {
        let proof: [String: Any] = ["starts": backgroundStarts, "firstProgress": firstBackgroundProgress ?? -1,
                                    "stop": backgroundStop ?? -1, "stopOffset": passage?.stopOffset ?? -1,
                                    "passageLength": passage?.text.utf16.count ?? 0]
        return (try? JSONSerialization.data(withJSONObject: proof)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
    #endif
    #if DEBUG
    /// A Lock Screen, Control Center or headphone command, sent the way the system sends it (UI tests).
    func receiveRemote(_ command: ReadAloudRemoteCommand) { nowPlaying.handler?(command) }
    #endif
    var canGoBack: Bool { !history.isEmpty }
    var isPlaying: Bool { state == .playing || state == .loading }
    var canTogglePlayback: Bool {
        switch state {
        case .playing, .loading, .paused: return true
        case .failed: return passage != nil
        case .idle, .finished: return false
        }
    }
    var markPosition: ReadAloudSpokenPosition? {
        guard isPresented, let lastSpokenPosition,
              state == .paused || (state == .playing && lastSpokenPosition.passage.locator == passage?.locator) else { return nil }
        return lastSpokenPosition
    }
    var speedLabel: String { ListenSpeed.label(speed) }

    /// Measures the voice Listen will use, while Listen is not in use; see `ListenVoiceCheck`.
    func checkVoice() {
        guard [.idle, .finished, .failed].contains(state), isForeground else { return }
        voiceCheck.start(chosen: voice)
    }

    init(bookmarkURL: URL? = nil, defaults: UserDefaults = .standard, speaker: (any ReadAloudSpeaking)? = nil,
         nowPlaying: (any ReadAloudNowPlayingPresenting)? = nil, voiceCheck: ListenVoiceCheck? = nil, clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.bookmarkURL = bookmarkURL; self.defaults = defaults
        self.nowPlaying = nowPlaying ?? SystemNowPlayingPresenter()
        self.clock = clock
        defaults.removeObject(forKey: ReadAloudPace.oldDefaultsKey)
        pace = ReadAloudPace(stored: defaults.dictionary(forKey: ReadAloudPace.defaultsKey) as? [String: Double])
        var highQuality = true
        var fixtureSpeaker: (any ReadAloudSpeaking)?
        #if DEBUG
        // Explicit simulator UI launches can exercise real AVSpeech playback with
        // the runtime's installed voices; ordinary launches always stay strict.
        if UITesting.testID != nil {
            if UITesting.flag(.failingSpeechFixture) { fixtureSpeaker = UITestFailingSpeaker() }
            else if UITesting.flag(.appleSpeech) { highQuality = false }
        }
        #endif
        let voiceCheck = voiceCheck ?? ListenVoiceCheck(defaults: defaults)
        self.voiceCheck = voiceCheck
        self.speaker = speaker ?? fixtureSpeaker ?? SystemReadAloudSpeaker(requiresHighQuality: highQuality, voiceCheck: voiceCheck)
        speed = ListenSpeed.saved(in: defaults)
        for key in ["audio.engine", "audio.kokoroVoice", "audio.speed.kokoro"] { defaults.removeObject(forKey: key) }
        let savedVoice = defaults.string(forKey: "audio.voice") ?? ""
        // Known legacy compact choices can migrate. An absent download may
        // still be the chosen voice on another device.
        if savedVoice.hasPrefix("com.apple.voice.compact.") {
            voice = ""
            defaults.set("", forKey: "audio.voice")
        } else {
            voice = savedVoice
        }
        followsText = defaults.object(forKey: "audio.followsText") == nil || defaults.bool(forKey: "audio.followsText")
        if let bookmarkURL, let data = try? Data(contentsOf: bookmarkURL) {
            bookmark = try? JSONDecoder().decode(ReadAloudBookmark.self, from: data)
        }
        #if DEBUG
        if UITesting.testID != nil, UITesting.flag(.appleSpeech) { stopLocator = UITesting.value(.audioStop) }
        if UITesting.testID != nil, let rate = UITesting.value(.listenPace).flatMap(Double.init) {
            pace = ReadAloudPace(stored: ["latin": rate, "cjk": rate])
        }
        #endif
        self.nowPlaying.handler = { [weak self] command in
            guard let self else { return }
            switch command {
            case .play: resume()
            case .pause: pause()
            case .toggle: togglePlayback()
            case .next: next()
            case .previous: previous()
            }
        }
        self.speaker.finished = { [weak self] in self?.finishSpeech() }
        self.speaker.progressed = { [weak self] range in
            guard let self, self.state == .playing, let passage = self.passage,
                  range.location != NSNotFound, range.length > 0 else { return }
            guard let end = self.speechEnd, range.location < end - self.utteranceOffset else { return }
            self.offset = self.utteranceOffset + range.location
            let spoken = NSRange(location: self.offset, length: min(range.length, end - self.offset))
            self.spokenRange = spoken
            if spoken.length > 0 { let position = ReadAloudSpokenPosition(passage: passage, offset: spoken.location); self.lastSpokenPosition = position; self.onSpoken?(position) }
            self.spokenText = (passage.text as NSString).substring(with: spoken)
            #if DEBUG
            if !self.isForeground, UITesting.flag(.backgroundAudio), self.firstBackgroundProgress == nil {
                self.firstBackgroundProgress = ProcessInfo.processInfo.systemUptime
            }
            #endif
            if self.isForeground { self.highlight?(passage, spoken, self.followsText) }
            if Date().timeIntervalSince(self.lastSavedAt) > 1 { self.saveBookmark() }
            // Long stretches teach the pace as they go; the Lock Screen's estimate
            // is refreshed now and then so a corrected pace reaches it.
            if let stretch = self.stretch, self.clock() - stretch.start >= 30 { self.learnPace(); self.stretch = (self.offset, self.clock(), self.speed) }
            if self.clock() - self.lastPublishedAt >= 15 { self.publishNowPlaying() }
            // A later utterance or word has begun, so the preceding text was
            // heard. A callback for the last word itself only means it started.
            if let stop = self.pendingStop, stop.locator != self.stopLocator, self.offset >= stop.offset {
                self.reportStop(stop, in: passage)
            }
        }
        notificationTokens.append(NotificationCenter.default.addObserver(forName: ChatDictationSession.willRecord, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.voiceCheck.cancel(); self?.pause() }
        })
        notificationTokens.append(NotificationCenter.default.addObserver(forName: VoiceNoteSession.willActivate, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.voiceCheck.cancel(); self?.pause() }
        })
        notificationTokens.append(NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] notification in
            guard (notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue else { return }
            Task { @MainActor in self?.pause() }
        })
        notificationTokens.append(NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] notification in
            guard (notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt) == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
            Task { @MainActor in self?.pause() }
        })
    }
    deinit { for token in notificationTokens { NotificationCenter.default.removeObserver(token) } }

    /// Locking the phone suspends presentation, not narration. Keep the bounded
    /// source/prefetch and speech cursor running without navigating hidden pages.
    func setForeground(_ active: Bool) {
        guard isForeground != active else { return }
        isForeground = active
        if !active {
            revealTask?.cancel(); revealTask = nil
            voiceCheck.cancel()
            saveBookmark()
        } else if let passage, let spokenRange {
            if let highlight { highlight(passage, spokenRange, followsText) }
            else if followsText { revealCurrent(passage.locator) }
        } else {
            highlight?(nil, NSRange(location: 0, length: 0), false)
        }
    }

    func start(at locator: String? = nil, offset: Int = 0) {
        voiceCheck.cancel()
        onJump?()
        cancelWork(); history = []; passage = nil; self.offset = max(0, offset)
        #if DEBUG
        backgroundStarts = []; firstBackgroundProgress = nil; backgroundStop = nil
        #endif
        error = nil; isPresented = true; state = .loading
        load(at: locator)
    }
    func resumeSaved() { if let bookmark { start(at: bookmark.locator, offset: bookmark.offset) } }
    func togglePlayback() { isPlaying ? pause() : resume() }
    func pause() {
        guard isPlaying else { return }; speaker.pause(); learnPace(); state = .paused; saveBookmark()
    }
    func resume() {
        guard state == .paused else {
            if state == .failed, let passage { start(at: passage.locator, offset: offset) }
            return
        }
        state = .playing
        pausedAtStop = false
        if isLoading { state = .loading; return }
        if passage != nil {
            // Dictation may have changed the category and released the session.
            do { try ReadAloudAudioSession.activate() }
            catch { fail(error); saveBookmark(); return }
            if speaker.resume() { stretch = (offset, clock(), speed) } else { speakCurrent() }
        }
    }
    func next() {
        guard passage != nil, !isLoading else { return }
        lastSpokenPosition = nil
        onJump?()
        advance()
    }
    func previous() {
        guard let target = history.popLast() else { return }
        let paused = state == .paused
        let retained = history
        start(at: target); history = retained
        if paused { pause() }
        publishNowPlaying()
    }
    /// The Lock Screen and Control Center mirror the player while a narration is
    /// open; stopping or reaching the end of the book takes it down.
    private func publishNowPlaying() {
        guard isPresented, [.loading, .playing, .paused, .failed].contains(state) else { nowPlaying.clear(); return }
        lastPublishedAt = clock()
        let timing = chapterTiming()
        nowPlaying.show(ReadAloudNowPlayingInfo(title: book?.title ?? "Leaf", author: book?.author ?? "", chapter: passage?.label ?? "",
                                                isPlaying: state == .playing, canGoNext: passage != nil && state != .loading, canGoBack: canGoBack,
                                                elapsed: timing?.elapsed, duration: timing?.duration),
                        artwork: artwork)
    }
    /// Seconds into the chapter and the chapter's length at the learned pace and
    /// the current speed; a passage without a chapter extent has no time bar.
    func chapterTiming() -> (elapsed: Double, duration: Double)? {
        guard let passage, let length = passage.chapterLength, length > 0 else { return nil }
        let rate = pace.unitsPerSecond(ReadAloudPace.kind(of: passage.text, language: passage.language)) * speed
        let position = max(0, min(length, (passage.chapterOffset ?? 0) + offset))
        return (Double(position) / rate, Double(length) / rate)
    }
    /// Folds the stretch spoken since the last start or resume into the pace.
    private func learnPace() {
        defer { stretch = nil }
        guard let stretch, let passage else { return }
        #if DEBUG
        if UITesting.testID != nil, UITesting.value(.listenPace) != nil { return } // A fixed pace for the run.
        #endif
        var learned = pace
        learned.learn(kind: ReadAloudPace.kind(of: passage.text, language: passage.language), units: offset - stretch.offset,
                      seconds: clock() - stretch.start, speed: stretch.speed)
        guard learned != pace else { return }
        pace = learned
        defaults.set(pace.rates, forKey: ReadAloudPace.defaultsKey)
    }
    func stop() {
        let wasOpen = isPresented
        saveBookmark(); cancelWork(); state = .idle; isPresented = false
        passage = nil; error = nil
        ReadAloudAudioSession.deactivate()
        if wasOpen { checkVoice() }
    }
    private func cancelWork() {
        learnPace()
        lastSpokenPosition = nil
        clearHighlight()
        generation = UUID(); loadTask?.cancel(); loadTask = nil
        isLoading = false
        prefetch?.task.cancel(); prefetch = nil
        stopRefresh?.cancel(); stopRefresh = nil
        speechEnd = nil; pausedAtStop = false
        revealTask?.cancel(); revealTask = nil; speaker.stop()
        clearSource?()
    }
    private func load(at locator: String?, prepared: (stop: String?, task: Task<ReadAloudPassage?, Error>)? = nil) {
        let token = generation
        isLoading = true
        loadTask = Task { [weak self] in
            guard let self else { return }
            defer { if generation == token { isLoading = false } }
            do {
                guard let source else { throw ReadAloudError.unavailable }
                var requestedStop = effectiveStop
                var next: ReadAloudPassage?
                if let prepared, prepared.stop == requestedStop { next = try await prepared.task.value }
                else {
                    prepared?.task.cancel()
                    next = try await source(locator, requestedStop)
                }
                while requestedStop != effectiveStop {
                    try Task.checkCancellation()
                    requestedStop = effectiveStop
                    next = try await source(locator, requestedStop)
                }
                guard !Task.isCancelled, generation == token else { return }
                guard let next else {
                    if passage == nil { throw ReadAloudError.noText }
                    state = .finished; bookmark = nil
                    clearHighlight()
                    clearSource?()
                    ReadAloudAudioSession.deactivate()
                    if let bookmarkURL { try? FileManager.default.removeItem(at: bookmarkURL) }
                    checkVoice()
                    return
                }
                guard !next.text.isEmpty, next.locator != next.nextLocator else { throw ReadAloudError.noText }
                passageStop = requestedStop
                passage = next; saveBookmark()
                let cursor = next.nextLocator
                let stop = requestedStop
                self.prefetch = (stop, Task { try Task.checkCancellation(); return try await source(cursor, stop) })
                if state != .paused { speakCurrent() }
            } catch {
                guard !Task.isCancelled, generation == token else { return }
                fail(error)
            }
        }
    }
    private func speakCurrent() {
        guard let passage else { return }
        let text = passage.text as NSString
        guard offset < text.length else { advance(); return }
        offset = max(0, offset)
        if offset > 0, CFStringIsSurrogateLowCharacter(text.character(at: offset)) { offset -= 1 }
        utteranceOffset = offset
        let end: Int
        if let stop = pendingStop, stop.locator == stopLocator, stop.offset > offset { end = stop.offset }
        else { end = text.length }
        do {
            try speaker.speak(text.substring(with: NSRange(location: offset, length: end - offset)),
                              language: passage.language, voice: voice, speed: speed)
            speechEnd = end
            stretch = (offset, clock(), speed)
            state = .playing
            #if DEBUG
            if !isForeground, UITesting.flag(.backgroundAudio), backgroundStarts.count < 4 {
                backgroundStarts.append(ProcessInfo.processInfo.systemUptime)
            }
            #endif
            // Start/resume at the saved speech offset, not at the beginning of
            // its up-to-800-character passage while waiting for a voice callback.
            let length = CFStringIsSurrogateHighCharacter(text.character(at: offset)) ? 2 : 1
            let range = NSRange(location: offset, length: min(length, text.length - offset))
            spokenRange = range
            if isForeground {
                if let highlight { highlight(passage, range, followsText) }
                else if followsText { revealCurrent(passage.locator) }
            }
        } catch { fail(error) }
    }
    /// Reports an error for the current passage; the cursor is kept so Resume can retry it.
    private func fail(_ error: Error) {
        speechEnd = nil
        self.error = error.localizedDescription; state = .failed
        clearHighlight()
    }
    private var effectiveStop: String? { stopLocator ?? observedStopLocator }

    private var pendingStop: (locator: String, offset: Int)? {
        guard let locator = effectiveStop, locator == passageStop, !heardStops.contains(locator),
              let passage, let end = passage.stopOffset else { return nil }
        let text = passage.text as NSString
        guard end > utteranceOffset, end <= text.length,
              end == text.length || !CFStringIsSurrogateLowCharacter(text.character(at: end)) else { return nil }
        return (locator, end)
    }

    private func updateStop(previous: String?) {
        guard previous != effectiveStop else { applyArmedStop(); return }
        stopRefresh?.cancel(); stopRefresh = nil
        guard let stop = effectiveStop, stop != passageStop, !isLoading, let passage, let source else {
            applyArmedStop()
            return
        }
        stopRefresh = Task { [weak self] in
            guard let updated = try? await source(passage.locator, stop), !Task.isCancelled, let self,
                  self.passage?.locator == passage.locator, updated.locator == passage.locator,
                  updated.text == passage.text, effectiveStop == stop else { return }
            self.passageStop = stop
            self.passage = updated
            applyArmedStop()
        }
    }

    private func applyArmedStop() {
        guard let stop = pendingStop, stop.locator == stopLocator, stop.offset > offset, let speechEnd,
              stop.offset < speechEnd else { return }
        restartVoice()
    }

    private func reportStop(_ stop: (locator: String, offset: Int), in passage: ReadAloudPassage) {
        heardStops.insert(stop.locator)
        onStopHeard?(passage, stop.offset)
    }

    private func finishSpeech() {
        guard let passage, let end = speechEnd, state == .playing || state == .paused else { return }
        speechEnd = nil
        if let stop = pendingStop, end >= stop.offset {
            if end == stop.offset, stop.locator == stopLocator {
                offset = end
                learnPace()
                pausedAtStop = true
                state = .paused
                saveBookmark()
                #if DEBUG
                if !isForeground, UITesting.flag(.backgroundAudio) { backgroundStop = ProcessInfo.processInfo.systemUptime }
                #endif
                reportStop(stop, in: passage)
                return
            }
            let token = generation
            reportStop(stop, in: passage)
            // The reader may navigate or stop from its callback.
            guard generation == token, speechEnd == nil else { return }
        }
        if end == passage.text.utf16.count {
            advance()
        } else {
            // The pause was disarmed after this shorter utterance was queued.
            offset = end
            if state == .playing { speakCurrent() }
        }
    }
    private func advance() {
        guard let passage else { return }
        pausedAtStop = false
        speechEnd = nil
        stopRefresh?.cancel(); stopRefresh = nil
        learnPace()
        clearHighlight()
        let paused = state == .paused
        history.append(passage.locator); if history.count > 50 { history.removeFirst() }
        let prepared = prefetch; prefetch = nil
        speaker.stop(); loadTask?.cancel(); generation = UUID(); offset = 0
        state = paused ? .paused : .loading
        load(at: passage.nextLocator, prepared: prepared)
    }
    private func restartVoice() {
        guard passage != nil else { return }
        let playing = state == .playing
        learnPace()
        speechEnd = nil
        speaker.stop(); if playing { speakCurrent() }
    }
    private func clearHighlight() {
        spokenRange = nil
        spokenText = ""
        if isForeground { highlight?(nil, NSRange(location: 0, length: 0), false) }
    }
    private func revealCurrent(_ locator: String) {
        revealTask?.cancel()
        revealTask = Task { [weak self] in guard !Task.isCancelled else { return }; await self?.reveal?(locator) }
    }
    private func saveBookmark() {
        guard let passage, state != .finished else { return }
        let value = ReadAloudBookmark(locator: passage.locator, offset: offset)
        bookmark = value
        lastSavedAt = Date()
        guard let bookmarkURL, let data = try? JSONEncoder().encode(value) else { return }
        try? FileManager.default.createDirectory(at: bookmarkURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: bookmarkURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
