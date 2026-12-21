#if DEBUG
import Foundation

/// Things that happen while Book journey plays, for its UI tests (`LEAF_UI_JOURNEY_DURING_PLAY`):
/// a place hidden, shown again or renamed, a visit deleted, VoiceOver coming on, or the screen
/// shared. Each runs a number of seconds after Play, as "4:hide:journey-kyoto-cafe,10:manual".
/// `delete:<n>` deletes the book's nth visit (from 1, in the page's order).
@MainActor
enum UITestJourneyPlayback {
    static func begin(player: BookJourneyPlayer, journal: ReadingPlaceJournal, session: ReadingPlacesPrivacySession?) {
        if UITesting.flag(.journeyMapFails) { player.mapUnavailable() }
        if UITesting.flag(.journeyMapSlow) { player.mapIsSlow() }
        guard let plan = UITesting.value(.journeyDuringPlay) else { return }
        for item in plan.split(separator: ",") {
            let parts = item.split(separator: ":", maxSplits: 2).map(String.init)
            guard let seconds = parts.first.flatMap(Double.init), parts.count >= 2 else { continue }
            let argument = parts.count > 2 ? parts[2] : ""
            Task { @MainActor [weak player, weak journal, weak session] in
                try? await Task.sleep(for: .seconds(seconds))
                guard let player, let journal else { return }
                switch parts[1] {
                case "hide": _ = journal.setHidden(true, area: argument)
                case "show": _ = journal.setHidden(false, area: argument)
                case "rename":
                    let pair = argument.split(separator: ":", maxSplits: 1).map(String.init)
                    if pair.count == 2 { _ = journal.setPersonalName(pair[1], area: pair[0]) }
                case "delete":
                    let ordered = journal.visits(for: player.journey.edition).sorted { ($0.day, $0.order) < ($1.day, $1.order) }
                    if let number = Int(argument), ordered.indices.contains(number - 1) { _ = journal.delete(visit: ordered[number - 1].id) }
                case "manual": player.setManual(true)
                case "cover": session?.observe(sceneActive: true, captured: true)
                case "deactivate": session?.observe(sceneActive: false, captured: false)
                default: break
                }
            }
        }
    }
}
#endif
