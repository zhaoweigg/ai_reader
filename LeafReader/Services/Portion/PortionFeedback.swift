import Foundation

/// Keeps one pending correction on this device. Showing the question spends one
/// of that script's three asks, even when the reader dismisses it.
@MainActor
struct PortionFeedback {
    struct Question: Codable, Equatable {
        let portionID: UUID
        let minutes: Int
        let script: PortionScript
    }

    enum Response { case lessText, aboutRight, moreText, dismiss }

    let defaults: UserDefaults

    /// The dominant script by reading time, using the counts up to the chosen stop.
    /// A script must make up at least 90% of the estimated time.
    nonisolated static func script(for placement: Placement, latinPerMinute: Double, cjkPerMinute: Double) -> PortionScript? {
        let latin = Double(placement.latinWords) / latinPerMinute
        let cjk = Double(placement.cjkCharacters) / cjkPerMinute
        let total = latin + cjk
        guard total.isFinite, total > 0 else { return nil }
        if latin / total >= 0.9 { return .latin }
        if cjk / total >= 0.9 { return .cjk }
        return nil
    }

    /// Called only on a local crossing of the stop, after saving the pass. A read
    /// through a newer minutes portion supersedes any older pending question.
    func recordPass(_ portion: TodaysPortion, byReading: Bool) {
        guard case .minutes(let minutes) = portion.amount, minutes > 0, portion.passedAt != nil else { return }
        defaults.removeObject(forKey: PortionSettings.pendingQuestionKey)
        guard byReading, !portion.spoken, !portion.toEnd, let script = portion.script,
              askCount(for: script) < 3 else { return }
        let question = Question(portionID: portion.id, minutes: minutes, script: script)
        if let data = try? PropertyListEncoder().encode(question) {
            defaults.set(data, forKey: PortionSettings.pendingQuestionKey)
        }
    }

    /// Use when the sheet for setting the next portion is presented.
    func takeQuestionForNextPortion() -> Question? {
        guard let data = defaults.data(forKey: PortionSettings.pendingQuestionKey) else { return nil }
        defaults.removeObject(forKey: PortionSettings.pendingQuestionKey)
        guard let question = try? PropertyListDecoder().decode(Question.self, from: data) else { return nil }
        let count = askCount(for: question.script)
        guard count < 3 else { return nil }
        defaults.set(count + 1, forKey: askKey(for: question.script))
        return question
    }

    /// Returns whether the estimate changed, so the sheet can rebuild its preview.
    @discardableResult
    func answer(_ response: Response, to question: Question) -> Bool {
        let factor: Double
        switch response {
        case .lessText: factor = 0.85
        case .moreText: factor = 1.15
        case .aboutRight, .dismiss: return false
        }
        let current = PortionSettings.pace(question.script, in: defaults)
        return PortionSettings.setPace(current * factor, for: question.script, in: defaults)
    }

    private func askCount(for script: PortionScript) -> Int {
        max(0, defaults.integer(forKey: askKey(for: script)))
    }

    private func askKey(for script: PortionScript) -> String {
        script == .latin ? PortionSettings.askedLatinKey : PortionSettings.askedCJKKey
    }
}
