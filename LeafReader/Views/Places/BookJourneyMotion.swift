import SwiftUI

/// Every timing, transition and animation of the Book journey player, in one place, so a
/// redesign of how playback moves changes this file. How long each frame plays and how
/// visits are grouped are part 1's rules (`BookJourney.Rules`); the player only waits them out.
///
/// Manual mode (Reduce Motion, VoiceOver, the accessibility text sizes) never animates.
enum BookJourneyMotion {
    /// How long the map may take to load before the run shows "Map unavailable" to the end.
    static let mapPatience: TimeInterval = 2

    /// Moving from one frame or visit to the next. None today: the caption, the stage and the
    /// tiles change at once. The map never moves between frames (it is fitted once).
    static func frameChange(manual: Bool) -> Animation? { nil }

    /// The chapter row bringing the active tiles into view.
    static func tileScroll(manual: Bool) -> Animation? { manual ? nil : .easeInOut(duration: 0.35) }
}
