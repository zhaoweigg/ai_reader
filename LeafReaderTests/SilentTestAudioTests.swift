import AVFoundation
import XCTest
@testable import LeafReader

/// Proves that nothing Leaf plays in a test run can be heard. `scripts/simulator_job.py` runs these
/// cases, on the build under test, before any Listen case without a muted output. They only render to
/// memory or read a volume: none of them plays anything, even when the rule is broken.
@MainActor final class SilentTestAudioTests: XCTestCase {
    func testListenRendersOnlySilenceInEnglish() async throws {
        try await verifySilence("The old house stood quietly beside the river. Nobody had lived there for years.", language: "en-US")
    }
    func testListenRendersOnlySilenceInChinese() async throws {
        try await verifySilence("那座老房子静静地立在河边。已经很多年没有人住了。", language: "zh-CN")
    }
    func testVoiceNotesPlayAtVolumeZero() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("silent-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: url) }
        try VoiceNoteFixture.write(to: url, duration: 0.2)
        XCTAssertEqual(try AVAudioPlayer(contentsOf: url).volume, 1)
        XCTAssertEqual(try VoiceNoteSession.player(for: url).volume, 0)
    }
    func testTheRuleHoldsInUnitAndUITestsAndNowhereElse() {
        XCTAssertTrue(SilentTestAudio.isOn)
        XCTAssertTrue(SilentTestAudio.isTestRun(arguments: ["Leaf", "--ui-testing"], environment: [:]))
        XCTAssertTrue(SilentTestAudio.isTestRun(arguments: ["Leaf"], environment: ["XCTestConfigurationFilePath": ""]))
        XCTAssertFalse(SilentTestAudio.isTestRun(arguments: ["Leaf"], environment: ["LEAF_UI_TEST_ID": UUID().uuidString]))
    }

    fileprivate struct Rendered { var frames = 0, nonzero = 0, peak = 0.0, rate = 0.0 }

    /// Renders what Listen would play, and the same utterances at full volume to show the measurement hears them.
    private func verifySilence(_ text: String, language: String) async throws {
        let speaker = SystemReadAloudSpeaker()
        func make() throws -> [AVSpeechUtterance] {
            try speaker.utterances(for: text, language: language, voice: "", speed: 1).map(\.utterance)
        }
        let listen = try make(), audible = try make()
        XCTAssertEqual(listen.count, 2, "Both sentences are spoken")
        XCTAssertTrue(listen.allSatisfy { $0.voice?.language == language }, "\(listen.map { $0.voice?.language ?? "none" })")
        audible.forEach { $0.volume = 1 }
        let silent = try await render(listen), control = try await render(audible)
        let report = "\(language) \(listen[0].voice?.name ?? "?")\nListen in tests: \(silent)\nSame utterances at volume 1: \(control)"
        let note = XCTAttachment(string: report)
        note.name = "Rendered samples \(language)"; note.lifetime = .keepAlways; add(note)
        print("SILENCE " + report.replacingOccurrences(of: "\n", with: " | "))
        XCTAssertGreaterThan(silent.frames, 0)
        XCTAssertEqual(silent.nonzero, 0, report)
        XCTAssertGreaterThan(control.peak, 0.1, report)
        XCTAssertEqual(Double(silent.frames), Double(control.frames), accuracy: Double(control.frames) * 0.1, report)
    }

    /// `write` hands over the samples and never opens an output. Every sample has arrived when the
    /// voice reports that it finished.
    private func render(_ utterances: [AVSpeechUtterance]) async throws -> Rendered {
        var total = Rendered()
        for utterance in utterances {
            let synthesizer = AVSpeechSynthesizer(), box = Box(), end = End()
            let complete = expectation(description: "Rendered")
            end.reached = { complete.fulfill() }; synthesizer.delegate = end
            synthesizer.write(utterance) { buffer in
                guard let pcm = buffer as? AVAudioPCMBuffer else { box.add { $0.nonzero += 1 }; return }
                box.add { $0.measure(pcm) }
            }
            await fulfillment(of: [complete], timeout: 30)
            withExtendedLifetime((synthesizer, end)) {}
            let part = box.value
            total.frames += part.frames; total.nonzero += part.nonzero
            total.peak = max(total.peak, part.peak); total.rate = part.rate
        }
        return total
    }

    private final class End: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
        var reached: () -> Void = {}
        func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) { reached() }
    }
    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var rendered = Rendered()
        var value: Rendered { lock.withLock { rendered } }
        func add(_ change: (inout Rendered) -> Void) { lock.withLock { change(&rendered) } }
    }
}

private extension SilentTestAudioTests.Rendered {
    /// Counts every sample of every channel; an unknown format counts as sound.
    mutating func measure(_ buffer: AVAudioPCMBuffer) {
        rate = buffer.format.sampleRate; frames += Int(buffer.frameLength)
        let interleaved = buffer.format.isInterleaved, channels = Int(buffer.format.channelCount)
        let planes = interleaved ? 1 : channels, length = Int(buffer.frameLength) * (interleaved ? channels : 1)
        for plane in 0..<planes {
            for index in 0..<length {
                let sample: Double
                if let data = buffer.floatChannelData { sample = Double(data[plane][index]) }
                else if let data = buffer.int16ChannelData { sample = Double(data[plane][index]) / 32_768 }
                else if let data = buffer.int32ChannelData { sample = Double(data[plane][index]) / 2_147_483_648 }
                else { sample = 1 }
                if sample != 0 { nonzero += 1; peak = max(peak, abs(sample)) }
            }
        }
    }
}
