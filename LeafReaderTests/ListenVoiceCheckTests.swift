import AVFoundation
import XCTest
@testable import LeafReader

/// The check of an Enhanced or Premium voice, with a stand-in for the renderer: no simulator has such a voice.
@MainActor final class ListenVoiceCheckTests: XCTestCase {
    private struct Failure: Error {}
    /// How a basic voice answers a rate, between the measured points.
    nonisolated private static func basic(_ rate: Float) -> Double {
        let points = [(rate: Float(0), checked: 0.55)] + ListenSpeed.steps.map { (rate: $0.rate, checked: $0.checked) }
        let above = points.firstIndex { $0.rate >= rate } ?? points.count - 1
        guard above > 0 else { return points[0].checked }
        let (low, high) = (points[above - 1], points[above])
        return low.checked + (high.checked - low.checked) * Double((rate - low.rate) / (high.rate - low.rate))
    }
    private func voice(_ name: String, _ language: String = "en-US", _ quality: AVSpeechSynthesisVoiceQuality = .premium) -> AppleReadingVoice {
        AppleReadingVoice(id: name + UUID().uuidString, name: name, language: language, quality: quality)
    }
    private func defaults() -> UserDefaults {
        let name = "ListenVoiceCheckTests.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        return UserDefaults(suiteName: name)!
    }
    private func settle(_ check: ListenVoiceCheck) async throws {
        let deadline = Date().addingTimeInterval(5)
        while check.isChecking, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(check.isChecking)
    }

    func testAVoiceThatFitsKeepsTheTableAfterNineRenders() async throws {
        for slower in [1, 1.04, 0.96] {
            var asked: [Float] = []
            let rates = try await ListenVoiceCheck.rates { rate in
                asked.append(rate); return 5.3 / (rate == 0.5 ? 1 : Self.basic(rate) * slower)
            }
            XCTAssertEqual(rates, [:]); XCTAssertEqual(asked.count, 9)
        }
    }
    func testAVoiceThatIsOffGetsItsClosestRates() async throws {
        // A voice for which Apple's rate really is the speed: 0.5 is 1×, and it ends at 2×.
        var asked = 0
        let linear = try await ListenVoiceCheck.rates { asked += 1; return 5.3 / Double($0 * 2) }
        XCTAssertLessThan(asked, 30)
        for (speed, rate) in [(0.75, 0.385), (1.25, 0.62), (1.5, 0.76), (1.75, 0.87)] {
            XCTAssertEqual(Double(linear[speed] ?? 0), rate, accuracy: 0.02, "\(speed)")
        }
        for speed in [2.0, 2.5, 3] { XCTAssertEqual(Double(linear[speed] ?? 0), 1, accuracy: 0.01, "Its fastest is the closest there is") }
        XCTAssertNil(linear[4], "The table already asks for the fastest"); XCTAssertNil(linear[1])

        // A voice that moves in steps gets a step, not a rate between two.
        let stepped = try await ListenVoiceCheck.rates { rate in 5.3 / (rate < 0.3 ? 0.6 : (Double(rate) * 10).rounded(.down) / 5) }
        XCTAssertEqual(stepped[1.5].map { (Double($0) * 10).rounded(.down) / 5 } ?? 0, 1.6, accuracy: 0.01)
    }
    func testSenselessAnswersAreRefused() async {
        let answers: [(String, (Float) throws -> Double)] = [
            ("nothing", { _ in 0 }), ("no number", { _ in .nan }), ("endless", { _ in 400 }), ("every rate alike", { _ in 5 }),
            ("slower when asked to be faster", { 2 + Double($0) * 8 }), ("an error", { _ in throw Failure() })]
        for (what, answer) in answers {
            do { _ = try await ListenVoiceCheck.rates { try answer($0) }; XCTFail(what) } catch {}
        }
    }

    func testAResultIsKeptPerVoiceAndSystemVersionAndUsedByTheSpeaker() async throws {
        let ava = voice("Ava"), defaults = defaults()
        var renders = 0
        func check(_ system: String) -> ListenVoiceCheck {
            ListenVoiceCheck(defaults: defaults, system: system, installedVoices: { [ava] }) { _, _, rate in renders += 1; return 5.3 / Double(rate * 2) }
        }
        let first = check("27.2"); first.start(chosen: ava.id); try await settle(first)
        XCTAssertGreaterThan(renders, 9)
        XCTAssertEqual(Double(first.rate(for: 1.5, voice: ava.id)), 0.76, accuracy: 0.02)
        XCTAssertEqual(first.rate(for: 1.5, voice: "another"), ListenSpeed.rate(for: 1.5), "Other voices keep the table")
        XCTAssertEqual(first.rate(for: 4, voice: ava.id), 1)

        let done = renders, again = check("27.2"); again.start(chosen: ava.id)
        XCTAssertFalse(again.isChecking); XCTAssertEqual(renders, done, "Once is enough")
        XCTAssertEqual(again.rate(for: 1.5, voice: ava.id), first.rate(for: 1.5, voice: ava.id))

        let updated = check("27.3")
        XCTAssertEqual(updated.rate(for: 1.5, voice: ava.id), ListenSpeed.rate(for: 1.5), "An iOS update can change the voice")
        updated.start(chosen: ava.id); try await settle(updated)
        XCTAssertGreaterThan(renders, done)
        XCTAssertEqual(defaults.dictionary(forKey: ListenVoiceCheck.defaultsKey)?.count, 1, "The older iOS version's result is dropped")
        XCTAssertFalse(SyncedSettings.keys.contains(ListenVoiceCheck.defaultsKey), "Another device has other voices")

        // The speaker asks for the voice it resolved, which here is a basic one with a result of its own.
        let basic = try XCTUnwrap(AVSpeechSynthesisVoice(language: "en-US"))
        defaults.set([basic.identifier + "|27.3": ["2×": 0.7]], forKey: ListenVoiceCheck.defaultsKey)
        let speaker = SystemReadAloudSpeaker(voiceCheck: updated)
        XCTAssertEqual(try speaker.utterances(for: "One.", language: "en-US", voice: "", speed: 2).map(\.utterance.rate), [0.7])
        XCTAssertEqual(try speaker.utterances(for: "One.", language: "en-US", voice: "", speed: 3).map(\.utterance.rate), [ListenSpeed.rate(for: 3)])
    }
    func testAFailedCheckKeepsTheTableAndWaitsForTheNextLaunch() async throws {
        let ava = voice("Ava"), defaults = defaults()
        var renders = 0
        for _ in 0..<2 {
            let check = ListenVoiceCheck(defaults: defaults, installedVoices: { [ava] }) { _, _, _ in renders += 1; throw Failure() }
            check.start(chosen: ava.id); try await settle(check)
            XCTAssertEqual(check.rate(for: 2, voice: ava.id), ListenSpeed.rate(for: 2))
        }
        XCTAssertEqual(renders, 1); XCTAssertNil(defaults.object(forKey: ListenVoiceCheck.defaultsKey))
    }
    func testOnlyTheVoicesListenWouldUseAreChecked() async throws {
        let ava = voice("Ava"), zoe = voice("Zoe", "en-US", .enhanced), li = voice("Li", "zh-CN", .enhanced), basic = voice("Basic", "fr-FR", .default)
        func asked(_ chosen: String, lastUsed: String? = nil) async throws -> [String] {
            var voices: [String] = [], texts: Set<String> = []
            let check = ListenVoiceCheck(defaults: defaults(), installedVoices: { [basic, zoe, li, ava] }) { text, voice, rate in
                if voices.last != voice { voices.append(voice) }
                texts.insert(text); return 5.3 / (rate == 0.5 ? 1 : Self.basic(rate))
            }
            check.lastUsed = lastUsed; check.start(chosen: chosen); try await settle(check)
            XCTAssertEqual(texts, Set(voices.map { ListenVoiceCheck.sentence(for: $0 == li.id ? "zh-CN" : "en-US") }))
            return voices
        }
        var voices = try await asked(zoe.id); XCTAssertEqual(voices, [zoe.id])
        voices = try await asked(""); XCTAssertEqual(Set(voices), [ava.id, li.id], "Automatic takes the best voice for each language")
        voices = try await asked("", lastUsed: li.id); XCTAssertEqual(voices, [li.id, ava.id], "The voice just heard comes first")
        voices = try await asked(basic.id); XCTAssertFalse(voices.contains(basic.id), "Listen never uses a basic voice")
    }

    /// The check ends as Listen starts, adds nothing to what Listen plays, and leaves no result behind.
    func testListenStartingEndsTheCheckAndStoppingStartsItAgain() async throws {
        let ava = voice("Ava"), defaults = defaults()
        var renders = 0, waits = true
        let check = ListenVoiceCheck(defaults: defaults, installedVoices: { [ava] }) { _, _, rate in
            renders += 1
            if waits { try await Task.sleep(for: .seconds(60)) }
            return 5.3 / Double(rate * 2)
        }
        let speaker = RecordingSpeaker(), session = ReadAloudSession(defaults: defaults, speaker: speaker, nowPlaying: RecordingNowPlaying(), voiceCheck: check)
        session.source = { locator, _ in locator == "b" ? nil : ReadAloudPassage(text: "Some words.", locator: "a", nextLocator: "b", language: "en", label: "") }
        session.voice = ava.id
        XCTAssertTrue(check.isChecking, "Choosing a voice while Listen is not in use")
        let deadline = Date().addingTimeInterval(5)
        while renders == 0, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        session.start(at: "a")
        XCTAssertFalse(check.isChecking)
        while session.state != .playing, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        session.checkVoice(); XCTAssertFalse(check.isChecking, "Not while it plays")
        session.pause(); session.checkVoice(); XCTAssertFalse(check.isChecking, "Nor while it is paused")
        session.voice = ""; session.voice = ava.id; XCTAssertFalse(check.isChecking)
        XCTAssertNil(defaults.object(forKey: ListenVoiceCheck.defaultsKey)); XCTAssertEqual(speaker.spoken, ["Some words."])
        waits = false; session.stop()
        XCTAssertTrue(check.isChecking); try await settle(check)
        XCTAssertEqual(Double(check.rate(for: 1.5, voice: ava.id)), 0.76, accuracy: 0.02)
        waits = true; defaults.removeObject(forKey: ListenVoiceCheck.defaultsKey)
        session.checkVoice(); XCTAssertTrue(check.isChecking)
        session.setForeground(false); XCTAssertFalse(check.isChecking, "Nor in the background")
    }

    // MARK: With the simulator's own voice

    func testARealBasicVoicePassesItsOwnCheck() async throws {
        for language in ["en-US", "zh-CN"] {
            let voice = try XCTUnwrap(AVSpeechSynthesisVoice(language: language)), text = ListenVoiceCheck.sentence(for: language)
            let began = ProcessInfo.processInfo.systemUptime
            var lengths: [Float: Double] = [:]
            let rates = try await ListenVoiceCheck.rates { rate in
                let length = try await SpeechLength.seconds(of: text, voice: voice.identifier, rate: rate)
                lengths[rate] = length; return length
            }
            let took = ProcessInfo.processInfo.systemUptime - began
            let note = XCTAttachment(string: "\(voice.name) took \(took) s; \(lengths.sorted { $0.key < $1.key })"); note.lifetime = .keepAlways; add(note)
            print("CHECK \(language) \(voice.name) took \(String(format: "%.2f", took)) s, \(lengths.count) renders")
            XCTAssertEqual(rates, [:], "\(lengths)")
        }
    }
    /// Music from another app must go on during a check. The system does not say whether the app's audio session
    /// is active, so this counts every change asked of it, by Leaf or by the speech framework inside Leaf, and
    /// reads what it can of its state before, during and after. Starting speech shows that the counting works.
    func testACheckLeavesTheAudioSessionAlone() async throws {
        let voice = try XCTUnwrap(AVSpeechSynthesisVoice(language: "en-US")).identifier
        let text = ListenVoiceCheck.sentence(for: "en-US"), watch = AudioSessionWatch()
        defer { watch.end() }
        for (name, before) in [("as Leaf starts", {}), ("after Listen", { try? ReadAloudAudioSession.activate(); ReadAloudAudioSession.deactivate() })] {
            before()
            _ = watch.take()
            let start = AudioSessionWatch.state
            var during: Set<String> = []
            let reader = Task { while !Task.isCancelled { during.insert(AudioSessionWatch.state); try? await Task.sleep(for: .milliseconds(3)) } }
            _ = try await ListenVoiceCheck.rates { try await SpeechLength.seconds(of: text, voice: voice, rate: $0) }
            try await Task.sleep(for: .milliseconds(500))
            reader.cancel()
            let asked = watch.take()
            print("SESSION check, \(name): asked \(asked); before \(start); during \(during); after \(AudioSessionWatch.state)")
            XCTAssertEqual(asked, [], name); XCTAssertEqual(during, [start], name); XCTAssertEqual(AudioSessionWatch.state, start, name)
        }
        let speaker = SystemReadAloudSpeaker(), done = expectation(description: "Spoken")
        speaker.finished = { done.fulfill() }
        try speaker.speak("One short sentence.", language: "en-US", voice: "", speed: 4)
        let speaking = AudioSessionWatch.state
        await fulfillment(of: [done], timeout: 15)
        speaker.stop(); ReadAloudAudioSession.deactivate()
        let asked = watch.take()
        print("SESSION speech: asked \(asked); speaking \(speaking); after \(AudioSessionWatch.state); can tell \(AudioSessionWatch.activeSelectors)")
        XCTAssertTrue(asked.contains("setActive true"), "\(asked)"); XCTAssertTrue(asked.contains("setCategory AVAudioSessionCategoryPlayback"), "\(asked)")
    }
    func testCancellingARealRenderReturnsAtOnce() async throws {
        let voice = try XCTUnwrap(AVSpeechSynthesisVoice(language: "en-US")).identifier
        let long = Array(repeating: ListenSpeedTests.english, count: 6).joined(separator: " ")
        let render = Task { try await SpeechLength.seconds(of: long, voice: voice, rate: 0.25) }
        try await Task.sleep(for: .milliseconds(100))
        let began = ProcessInfo.processInfo.systemUptime
        render.cancel()
        do { _ = try await render.value; XCTFail("A cancelled render gave an answer") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - began, 0.5)
    }
    /// Live at volume 0: the time from Start to the first spoken word, with and without a check under way.
    func testListenStartsAsFastWithACheckUnderWay() async throws {
        let basic = try XCTUnwrap(AVSpeechSynthesisVoice(language: "en-US")).identifier
        let ava = voice("Ava")
        func start(checking: Bool) async throws -> Double {
            let check = ListenVoiceCheck(defaults: defaults(), installedVoices: { checking ? [ava] : [] }) { text, _, rate in
                try await SpeechLength.seconds(of: text, voice: basic, rate: rate)
            }
            let session = ReadAloudSession(defaults: defaults(), speaker: SystemReadAloudSpeaker(voiceCheck: check), nowPlaying: RecordingNowPlaying(), voiceCheck: check)
            session.source = { locator, _ in locator == "b" ? nil : ReadAloudPassage(text: ListenSpeedTests.english, locator: "a", nextLocator: "b", language: "en", label: "") }
            session.checkVoice(); XCTAssertEqual(check.isChecking, checking)
            try await Task.sleep(for: .milliseconds(150))
            let began = ProcessInfo.processInfo.systemUptime
            session.start(at: "a")
            while session.spokenText.isEmpty, ProcessInfo.processInfo.systemUptime - began < 10 { try await Task.sleep(for: .milliseconds(2)) }
            let took = ProcessInfo.processInfo.systemUptime - began
            session.stop(); check.cancel()
            try await Task.sleep(for: .milliseconds(300))
            return took
        }
        _ = try await start(checking: false) // The first speech in a process loads the voice.
        var plain: [Double] = [], during: [Double] = []
        for _ in 0..<5 { plain.append(try await start(checking: false)); during.append(try await start(checking: true)) }
        let text = "Seconds from Start to the first word. Alone: \(plain). With a check under way: \(during)"
        let note = XCTAttachment(string: text); note.lifetime = .keepAlways; add(note); print("LATENCY " + text)
        XCTAssertLessThan(during.sorted()[2], plain.sorted()[2] + 0.1)
    }
}

/// Counts what is asked of the app's audio session, whoever asks, by wrapping its public setters for one test.
private final class AudioSessionWatch: @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [String] = []
    private var originals: [(Method, IMP)] = []
    init() {
        typealias Fail = UnsafeMutablePointer<NSError?>?
        wrap("setActive:error:") { [weak self] original, name in
            let call = unsafeBitCast(original, to: (@convention(c) (AnyObject, Selector, Bool, Fail) -> Bool).self)
            return { (session: AnyObject, on: Bool, error: Fail) -> Bool in self?.note("setActive \(on)"); return call(session, name, on, error) } as @convention(block) (AnyObject, Bool, Fail) -> Bool
        }
        wrap("setActive:withOptions:error:") { [weak self] original, name in
            let call = unsafeBitCast(original, to: (@convention(c) (AnyObject, Selector, Bool, UInt, Fail) -> Bool).self)
            return { (session: AnyObject, on: Bool, options: UInt, error: Fail) -> Bool in self?.note("setActive \(on)"); return call(session, name, on, options, error) } as @convention(block) (AnyObject, Bool, UInt, Fail) -> Bool
        }
        wrap("setCategory:error:") { [weak self] original, name in
            let call = unsafeBitCast(original, to: (@convention(c) (AnyObject, Selector, NSString, Fail) -> Bool).self)
            return { (session: AnyObject, category: NSString, error: Fail) -> Bool in self?.note("setCategory \(category)"); return call(session, name, category, error) } as @convention(block) (AnyObject, NSString, Fail) -> Bool
        }
        wrap("setCategory:withOptions:error:") { [weak self] original, name in
            let call = unsafeBitCast(original, to: (@convention(c) (AnyObject, Selector, NSString, UInt, Fail) -> Bool).self)
            return { (session: AnyObject, category: NSString, options: UInt, error: Fail) -> Bool in self?.note("setCategory \(category)"); return call(session, name, category, options, error) } as @convention(block) (AnyObject, NSString, UInt, Fail) -> Bool
        }
        wrap("setCategory:mode:options:error:") { [weak self] original, name in
            let call = unsafeBitCast(original, to: (@convention(c) (AnyObject, Selector, NSString, NSString, UInt, Fail) -> Bool).self)
            return { (session: AnyObject, category: NSString, mode: NSString, options: UInt, error: Fail) -> Bool in self?.note("setCategory \(category)"); return call(session, name, category, mode, options, error) } as @convention(block) (AnyObject, NSString, NSString, UInt, Fail) -> Bool
        }
        wrap("setMode:error:") { [weak self] original, name in
            let call = unsafeBitCast(original, to: (@convention(c) (AnyObject, Selector, NSString, Fail) -> Bool).self)
            return { (session: AnyObject, mode: NSString, error: Fail) -> Bool in self?.note("setMode \(mode)"); return call(session, name, mode, error) } as @convention(block) (AnyObject, NSString, Fail) -> Bool
        }
    }
    private func wrap(_ name: String, _ replacement: (IMP, Selector) -> Any) {
        let selector = NSSelectorFromString(name)
        guard let method = class_getInstanceMethod(AVAudioSession.self, selector) else { return XCTFail("No \(name)") }
        let original = method_getImplementation(method)
        originals.append((method, original))
        method_setImplementation(method, imp_implementationWithBlock(replacement(original, selector)))
    }
    func end() { for (method, original) in originals { method_setImplementation(method, original) }; originals = [] }
    private func note(_ what: String) { lock.withLock { asked.append(what) } }
    func take() -> [String] { lock.withLock { defer { asked = [] }; return asked } }

    /// The session's own getters that say whether it is active, where this iOS has any.
    static let activeSelectors = ["isActive", "active", "isActivated"].filter { name in
        guard let method = class_getInstanceMethod(AVAudioSession.self, NSSelectorFromString(name)), let type = method_getTypeEncoding(method) else { return false }
        return type.pointee == 66 // B
    }
    static var state: String {
        let session = AVAudioSession.sharedInstance()
        let active = activeSelectors.map { "\($0) \(session.value(forKey: $0) ?? "?")" }
        return ([session.category.rawValue, session.mode.rawValue, "options \(session.categoryOptions.rawValue)", "other audio \(session.isOtherAudioPlaying)",
                 "hint \(session.secondaryAudioShouldBeSilencedHint)"] + active).joined(separator: ", ")
    }
}
