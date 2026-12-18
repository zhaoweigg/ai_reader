import Foundation

/// The speeds Listen offers, and the voice rate that really gives each one.
///
/// Apple's rate is not a speed: twice the default rate is about four times as fast, and near
/// the top the voice moves in steps. The rates were chosen by timing Listen's own queue live.
/// `ListenSpeedTests` times them again. Basic voices agree within a few percent;
/// `ListenVoiceCheck` looks at the Enhanced and Premium voices on the device itself.
enum ListenSpeed {
    struct Step: Equatable {
        let speed: Double
        let rate: Float
        /// What `rate` gives a basic voice for the voice check's one sentence, without the gaps between sentences.
        let checked: Double
    }
    static let steps = [
        Step(speed: 0.75, rate: 0.25, checked: 0.77), Step(speed: 1, rate: 0.5, checked: 1),
        Step(speed: 1.25, rate: 0.54, checked: 1.24), Step(speed: 1.5, rate: 0.59, checked: 1.52),
        Step(speed: 1.75, rate: 0.625, checked: 1.74), Step(speed: 2, rate: 0.665, checked: 1.99),
        Step(speed: 2.5, rate: 0.76, checked: 2.55), Step(speed: 3, rate: 0.81, checked: 2.88),
        Step(speed: 4, rate: 1, checked: 4.24)
    ]
    /// The player's menu and the sheet's slider both come from this list.
    static let offered = steps.map(\.speed)

    static func label(_ speed: Double) -> String { String(format: "%g×", speed) }
    static func rate(for speed: Double) -> Float { steps[position(of: speed)].rate }
    /// The place in the list of the offered speed nearest to `speed`.
    static func position(of speed: Double) -> Int {
        offered.indices.min { abs(offered[$0] - speed) < abs(offered[$1] - speed) } ?? 1
    }

    // MARK: The saved choice

    /// Written only when the reader picks a speed.
    static let key = "audio.speed.times"
    /// Speeds saved before 1.80.0, newest first. Their numbers were not true. An older Leaf on
    /// another device still writes and syncs them, so they are read and never written.
    static let oldKeys = ["audio.speed.system", "audio.speed"]
    /// What an old number really sounded like, by offered speed.
    private static let oldNumbers: [Double: Double] = [0.5: 0.75, 0.75: 1, 1: 1, 1.25: 1.75, 1.5: 2.5, 1.75: 3, 2: 4]

    /// The speed to use. One worked out from an old number is not saved: saved, it would look like
    /// a new choice to sync, and could replace one made on another device.
    static func saved(in defaults: UserDefaults) -> Double {
        let chosen = defaults.double(forKey: key)
        if chosen.isFinite, chosen > 0 { return offered[position(of: chosen)] }
        for key in oldKeys {
            let old = defaults.double(forKey: key)
            if old.isFinite, (0.5...2).contains(old), let speed = oldNumbers[(old * 4).rounded() / 4] { return speed }
        }
        return 1
    }
}
