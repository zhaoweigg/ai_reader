#if DEBUG
import AVFoundation

/// Tests must never be heard. Every place where Leaf makes sound passes what it
/// is about to play through `apply`, which turns it to volume 0 in a test run
/// and leaves it alone otherwise. Speech keeps its timing and its callbacks.
/// Release builds contain none of this. `scripts/simulator_job.py` runs Listen
/// cases without a muted output only when SilentTestAudioTests prove this rule.
enum SilentTestAudio {
    static let isOn = isTestRun(arguments: ProcessInfo.processInfo.arguments, environment: ProcessInfo.processInfo.environment)
    /// A UI test launches Leaf with `--ui-testing`; unit tests run inside Leaf with XCTest's configuration.
    static func isTestRun(arguments: [String], environment: [String: String]) -> Bool {
        arguments.contains(UITesting.launchArgument) || environment["XCTestConfigurationFilePath"] != nil
    }
    static func apply(to utterance: AVSpeechUtterance) { if isOn { utterance.volume = 0 } }
    static func apply(to player: AVAudioPlayer) { if isOn { player.volume = 0 } }
}
#endif
