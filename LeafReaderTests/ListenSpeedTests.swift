import AVFoundation
import XCTest
@testable import LeafReader

/// The speeds Listen offers: the table, what becomes of an older choice, and how fast Listen really speaks.
/// The live cases play Listen's own queue at volume 0 and time it; the rendered ones only write it to memory.
@MainActor final class ListenSpeedTests: XCTestCase {
    private func defaults() -> UserDefaults {
        let name = "ListenSpeedTests.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        return UserDefaults(suiteName: name)!
    }

    // MARK: The table

    func testTheListIsWhatTheOwnerWasToldAndFasterSpeedsHaveFasterRates() {
        XCTAssertEqual(ListenSpeed.offered, [0.75, 1, 1.25, 1.5, 1.75, 2, 2.5, 3, 4])
        XCTAssertEqual(ListenSpeed.rate(for: 1), AVSpeechUtteranceDefaultSpeechRate)
        let rates = ListenSpeed.steps.map(\.rate)
        XCTAssertEqual(rates, rates.sorted()); XCTAssertEqual(Set(rates).count, rates.count)
        XCTAssertEqual(ListenSpeed.offered.map(ListenSpeed.label), ["0.75×", "1×", "1.25×", "1.5×", "1.75×", "2×", "2.5×", "3×", "4×"])
        for (index, speed) in ListenSpeed.offered.enumerated() { XCTAssertEqual(ListenSpeed.position(of: speed), index) }
    }
    func testEveryUtteranceGetsTheRateForItsSpeed() throws {
        for step in ListenSpeed.steps {
            let queue = try SystemReadAloudSpeaker().utterances(for: "One sentence. Another one.", language: "en-US", voice: "", speed: step.speed)
            XCTAssertEqual(queue.map(\.utterance.rate), [step.rate, step.rate], "\(step.speed)")
        }
    }

    // MARK: An older choice

    func testAnOlderChoiceIsReadAsTheSpeedItReallyWasAndIsNotSaved() {
        for (old, speed) in [(0.5, 0.75), (0.75, 1.0), (1, 1), (1.25, 1.75), (1.5, 2.5), (1.75, 3), (2, 4)] {
            for key in ListenSpeed.oldKeys {
                let defaults = defaults(); defaults.set(old, forKey: key)
                // Opened again and again: the second time must not convert the first result.
                for _ in 0..<3 { XCTAssertEqual(ReadAloudSession(defaults: defaults, speaker: RecordingSpeaker()).speed, speed, "\(key) \(old)") }
                XCTAssertNil(defaults.object(forKey: ListenSpeed.key), "Nobody picked this speed")
                XCTAssertEqual(defaults.double(forKey: key), old, "The old number stays as it was")
            }
        }
        let both = defaults(); both.set(2.0, forKey: "audio.speed"); both.set(1.25, forKey: "audio.speed.system")
        XCTAssertEqual(ListenSpeed.saved(in: both), 1.75, "The newer of the two old settings counts")
    }
    func testPickingASpeedSavesItBesideTheOldOne() {
        let defaults = defaults(); defaults.set(1.5, forKey: "audio.speed.system")
        let session = ReadAloudSession(defaults: defaults, speaker: RecordingSpeaker())
        XCTAssertEqual(session.speed, 2.5)
        session.speed = 2.5 // Picking the speed already shown is a choice too.
        XCTAssertEqual(defaults.double(forKey: ListenSpeed.key), 2.5)
        session.speed = 2
        XCTAssertEqual(ReadAloudSession(defaults: defaults, speaker: RecordingSpeaker()).speed, 2)
        XCTAssertEqual(defaults.double(forKey: "audio.speed.system"), 1.5, "An older Leaf keeps its own speed")
    }
    func testASavedNumberThatIsNoSpeedIsReadSafely() {
        for nonsense in [0.0, -2, Double.infinity, Double.nan] {
            let defaults = defaults()
            for key in ListenSpeed.oldKeys + [ListenSpeed.key] { defaults.set(nonsense, forKey: key) }
            XCTAssertEqual(ListenSpeed.saved(in: defaults), 1)
        }
        let later = defaults(); later.set(5.0, forKey: ListenSpeed.key)
        XCTAssertEqual(ListenSpeed.saved(in: later), 4, "A speed only a later Leaf offers: the nearest one")
    }

    // MARK: The pace

    func testAPaceLearnedWithTheOldNumbersIsForgottenOnceAndLearnedAgain() async throws {
        let defaults = defaults(); defaults.set(["latin": 33.0, "cjk": 9.0], forKey: "audio.pace")
        var now = 100.0
        let speaker = RecordingSpeaker(), session = ReadAloudSession(defaults: defaults, speaker: speaker, nowPlaying: RecordingNowPlaying(), clock: { now })
        XCTAssertEqual(session.pace, ReadAloudPace()); XCTAssertNil(defaults.object(forKey: "audio.pace"))
        let passage = ReadAloudPassage(text: String(repeating: "Noticing is a practice. ", count: 30), locator: "a", nextLocator: "b", language: "en", label: "")
        session.source = { locator, _ in locator == "b" ? nil : passage }
        session.speed = 2; session.start(at: "a")
        let deadline = Date().addingTimeInterval(5)
        while session.state != .playing, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        now += 10; speaker.progressed?(NSRange(location: 340, length: 4)); session.pause()
        XCTAssertEqual(session.pace.unitsPerSecond("latin"), 17, accuracy: 0.01, "340 characters in 10 seconds at 2×")
        session.stop()
        let reopened = ReadAloudSession(defaults: defaults, speaker: RecordingSpeaker(), nowPlaying: RecordingNowPlaying())
        XCTAssertEqual(reopened.pace.unitsPerSecond("latin"), 17, accuracy: 0.01, "What is learned now is kept")
    }

    // MARK: How fast Listen really speaks

    nonisolated static let english = "I went to the woods because I wished to live deliberately, to front only the essential facts of life, and see if I could not learn what it had to teach, and not, when I came to die, discover that I had not lived. The old house stood quietly beside the river. Nobody had lived there for years, and the garden had slowly grown over the path that once led down to the water. In my younger and more vulnerable years my father gave me some advice that I have been turning over in my mind ever since."
    nonisolated static let chinese = "这几天心里颇不宁静。今晚在院子里坐着乘凉，忽然想起日日走过的荷塘，在这满月的光里，总该另有一番样子吧。月亮渐渐地升高了，墙外马路上孩子们的欢笑，已经听不见了；妻在屋里拍着闰儿，迷迷糊糊地哼着眠歌。我悄悄地披了大衫，带上门出去。那座老房子静静地立在河边，已经很多年没有人住了。"

    func testEverySpeedRendersAsItSaysInEnglish() async throws { try await renderEverySpeed(Self.english, language: "en-US") }
    func testEverySpeedRendersAsItSaysInChinese() async throws { try await renderEverySpeed(Self.chinese, language: "zh-CN") }
    func testListenSpeaksAsFastAsItSaysInEnglish() async throws { try await timeLive(Self.english, language: "en-US") }
    func testListenSpeaksAsFastAsItSaysInChinese() async throws { try await timeLive(Self.chinese, language: "zh-CN") }

    /// Memory only. Without the gaps of live play the two fastest run a little ahead of their labels.
    private func renderEverySpeed(_ text: String, language: String) async throws {
        var lengths: [Double: Double] = [:]
        for step in ListenSpeed.steps {
            for item in try SystemReadAloudSpeaker().utterances(for: text, language: language, voice: "", speed: step.speed) {
                lengths[step.speed, default: 0] += try await SpeechLength.seconds(of: item.utterance.speechString, voice: XCTUnwrap(item.utterance.voice).identifier, rate: item.utterance.rate)
            }
        }
        report("Rendered \(language)", lengths, tolerance: 0.08)
    }
    private func timeLive(_ text: String, language: String) async throws {
        var lengths: [Double: Double] = [:]
        for speed in ListenSpeed.offered { lengths[speed] = try await speak(text, language: language, speed: speed) }
        report("Live \(language)", lengths, tolerance: 0.06)
    }
    private func report(_ title: String, _ lengths: [Double: Double], tolerance: Double) {
        let lines = ListenSpeed.offered.map { speed in
            let real = (lengths[1] ?? 0) / (lengths[speed] ?? 1)
            XCTAssertEqual(real / speed, 1, accuracy: tolerance, "\(title) \(ListenSpeed.label(speed)) plays at \(real)")
            return String(format: "%@ %.2f s, really %.3f (%+.1f%%)", ListenSpeed.label(speed), lengths[speed] ?? 0, real, (real / speed - 1) * 100)
        }
        print("SPEED \(title): " + lines.joined(separator: "; "))
        let note = XCTAttachment(string: lines.joined(separator: "\n")); note.name = title; note.lifetime = .keepAlways; add(note)
    }
    /// Seconds from the first spoken sentence to the end of the last, as Listen plays a passage.
    private func speak(_ text: String, language: String, speed: Double) async throws -> Double {
        let speaker = SystemReadAloudSpeaker(), done = expectation(description: "Spoken")
        speaker.reportsWordRanges = false
        var started: TimeInterval?, ended: TimeInterval = 0
        speaker.progressed = { _ in if started == nil { started = ProcessInfo.processInfo.systemUptime } }
        speaker.finished = { ended = ProcessInfo.processInfo.systemUptime; done.fulfill() }
        try speaker.speak(text, language: language, voice: "", speed: speed)
        await fulfillment(of: [done], timeout: 90)
        return ended - (try XCTUnwrap(started))
    }
}
