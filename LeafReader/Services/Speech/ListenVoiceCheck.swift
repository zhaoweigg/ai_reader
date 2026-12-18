import AVFoundation

/// Checks, on this device, that an Enhanced or Premium voice keeps to Leaf's speeds.
///
/// `ListenSpeed` was measured with basic voices. Each voice Listen uses is measured once for each
/// iOS version: one fixed sentence is rendered to memory at every speed and never played. Only a
/// voice that is more than 6% off gets its own rates. The check runs while Listen is not in use and
/// ends when Listen starts, so a result first counts the next time Listen starts. A check that
/// fails leaves the voice on the table and is tried again when Leaf is next opened.
@MainActor final class ListenVoiceCheck {
    /// Seconds of speech for `text` by `voice` at `rate`.
    typealias Renderer = @MainActor (_ text: String, _ voice: String, _ rate: Float) async throws -> Double
    struct Senseless: Error {}

    /// This device only: each checked voice and iOS version, with the rates that differ from the table.
    static let defaultsKey = "audio.voiceRates"
    static let tolerance = 0.06
    private static var failed: Set<String> = []

    /// The voice Listen spoke with last; it is checked first.
    var lastUsed: String?
    private let defaults: UserDefaults
    private let system: String
    private let installedVoices: () -> [AppleReadingVoice]
    private let render: Renderer
    private var task: Task<Void, Never>?
    private var checking: [AppleReadingVoice] = []

    init(defaults: UserDefaults, system: String = ProcessInfo.processInfo.operatingSystemVersionString,
         installedVoices: @escaping () -> [AppleReadingVoice] = { AppleVoiceCatalog.installed },
         render: @escaping Renderer = { try await SpeechLength.seconds(of: $0, voice: $1, rate: $2) }) {
        self.defaults = defaults; self.system = system
        self.installedVoices = installedVoices; self.render = render
    }
    deinit { task?.cancel() }

    var isChecking: Bool { task != nil }

    func rate(for speed: Double, voice: String) -> Float {
        guard let own = records[key(voice)]?[ListenSpeed.label(speed)], (0...1).contains(own) else { return ListenSpeed.rate(for: speed) }
        return Float(own)
    }

    /// Measures the voices Listen would use that have not been measured yet, one after the other.
    func start(chosen: String) {
        let waiting = voices(chosen: chosen).filter { records[key($0.id)] == nil && !Self.failed.contains(key($0.id)) }
        guard waiting != checking || task == nil else { return }
        cancel()
        guard !waiting.isEmpty else { return }
        checking = waiting
        let render = render
        task = Task { [weak self] in
            for voice in waiting {
                let text = Self.sentence(for: voice.language)
                do {
                    let rates = try await Self.rates { try await render(text, voice.id, $0) }
                    guard !Task.isCancelled else { return }
                    self?.keep(rates, for: voice.id)
                } catch {
                    guard !Task.isCancelled, let self else { return }
                    Self.failed.insert(self.key(voice.id))
                }
            }
            self?.task = nil
        }
    }
    func cancel() { task?.cancel(); task = nil; checking = [] }

    /// The chosen voice, or with Automatic the voice it picks for each language installed.
    private func voices(chosen: String) -> [AppleReadingVoice] {
        let installed = AppleVoiceCatalog.eligible(installedVoices())
        if let voice = installed.first(where: { $0.id == chosen }) { return [voice] }
        let automatic = Set(installed.compactMap { AppleVoiceCatalog.preferredIdentifier(selected: "", language: $0.language, voices: installed) })
        let picked = installed.filter { automatic.contains($0.id) }
        return picked.filter { $0.id == lastUsed } + picked.filter { $0.id != lastUsed }
    }

    private var records: [String: [String: Double]] { defaults.dictionary(forKey: Self.defaultsKey) as? [String: [String: Double]] ?? [:] }
    private func key(_ voice: String) -> String { voice + "|" + system }
    private func keep(_ rates: [Double: Float], for voice: String) {
        var kept = records.filter { $0.key.hasSuffix("|" + system) } // An iOS update can change a voice.
        kept[key(voice)] = Dictionary(uniqueKeysWithValues: rates.map { (ListenSpeed.label($0.key), Double($0.value)) })
        defaults.set(kept, forKey: Self.defaultsKey)
    }

    /// One sentence, so the gaps between sentences play no part. An English one will do for a voice of
    /// another language: only its length at one rate against another counts.
    static func sentence(for language: String) -> String {
        language.hasPrefix("zh") ? "夏天的傍晚，窗户映着夕阳，路过的人有时会停下来看一看。"
            : "In summer the windows caught the evening light, and people walking past would sometimes stop to look."
    }

    /// The rates a voice needs where the table's are off; empty when the table fits.
    static func rates(seconds: (Float) async throws -> Double) async throws -> [Double: Float] {
        var heard: [Float: Double] = [:]
        let usual = ListenSpeed.rate(for: 1)
        func listen(at rate: Float) async throws -> Double {
            try Task.checkCancellation()
            let length = try await seconds(rate)
            guard length.isFinite, (0.2...60).contains(length) else { throw Senseless() }
            return length
        }
        let base = try await listen(at: usual)
        heard[usual] = 1
        for step in ListenSpeed.steps where step.rate != usual { heard[step.rate] = base / (try await listen(at: step.rate)) }
        // A higher rate has to be faster, or the voice did not do as it was asked.
        let speeds = heard.sorted { $0.key < $1.key }.map(\.value)
        guard zip(speeds, speeds.dropFirst()).allSatisfy({ $1 >= $0 * 0.97 }), speeds[speeds.count - 1] > speeds[0] * 1.3 else { throw Senseless() }

        func distance(_ rate: Float, _ target: Double) -> Double { heard[rate].map { abs(log($0 / target)) } ?? .infinity }
        var result: [Double: Float] = [:]
        for step in ListenSpeed.steps where step.rate != usual && abs((heard[step.rate] ?? 0) / step.checked - 1) > tolerance {
            for _ in 0..<4 {
                let known = heard.sorted { $0.key < $1.key }
                let next: Float
                if let below = known.last(where: { $0.value <= step.checked }), let above = known.first(where: { $0.value > step.checked }) {
                    let share = Float((step.checked - below.value) / (above.value - below.value))
                    let between = ((below.key + (above.key - below.key) * share) * 200).rounded() / 200
                    next = heard[between] == nil ? between : (below.key + above.key) / 2
                } else { next = known[0].value > step.checked ? AVSpeechUtteranceMinimumSpeechRate : AVSpeechUtteranceMaximumSpeechRate }
                guard heard[next] == nil else { break }
                heard[next] = base / (try await listen(at: next))
                if distance(next, step.checked) < 0.02 { break }
            }
            let best = heard.keys.min { distance($0, step.checked) < distance($1, step.checked) } ?? step.rate
            if best != step.rate { result[step.speed] = best }
        }
        return result
    }
}

/// How long a text takes to say, found by rendering it to memory. `write` never opens an output.
@MainActor enum SpeechLength {
    static func seconds(of text: String, voice: String, rate: Float, timeout: TimeInterval = 20) async throws -> Double {
        guard let voice = AVSpeechSynthesisVoice(identifier: voice) else { throw ReadAloudError.noVoice }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice; utterance.rate = rate; utterance.volume = 0
        #if DEBUG
        SilentTestAudio.apply(to: utterance)
        #endif
        let synthesizer = AVSpeechSynthesizer(), run = Run()
        synthesizer.delegate = run
        defer { synthesizer.stopSpeaking(at: .immediate) }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                run.begin(continuation)
                synthesizer.write(utterance) { buffer in
                    if let sound = buffer as? AVAudioPCMBuffer, sound.format.sampleRate > 0 { run.add(Double(sound.frameLength) / sound.format.sampleRate) }
                }
                Task { try? await Task.sleep(for: .seconds(timeout)); run.end(throwing: ListenVoiceCheck.Senseless()) }
            }
        } onCancel: { run.end(throwing: CancellationError()) }
    }

    /// Buffers arrive off the main thread. Whatever ends the run first decides it.
    private final class Run: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var total = 0.0, ended = false
        private var early: Error?
        private var continuation: CheckedContinuation<Double, Error>?
        func begin(_ continuation: CheckedContinuation<Double, Error>) {
            let failure: Error? = lock.withLock { if !ended { self.continuation = continuation }; return early }
            if let failure { continuation.resume(throwing: failure) }
        }
        func add(_ seconds: Double) { lock.withLock { total += seconds } }
        func end(throwing error: Error? = nil) {
            let (waiting, seconds) = lock.withLock { () -> (CheckedContinuation<Double, Error>?, Double) in
                guard !ended else { return (nil, 0) }
                ended = true; early = error
                defer { continuation = nil }
                return (continuation, total)
            }
            if let error { waiting?.resume(throwing: error) } else { waiting?.resume(returning: seconds) }
        }
        func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) { end() }
        func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) { end(throwing: CancellationError()) }
    }
}
