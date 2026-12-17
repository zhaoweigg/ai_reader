#if DEBUG
import SwiftUI

/// For UI tests (`LEAF_UI_HISTORY_PROBE`): what the reading clock was told and what it filed, as the
/// value of an invisible element. One line per filed span, "mode|seconds|turns|end|ask leaf|last page|sitting".
struct ReadingClockProbe: View {
    let clock: ReadingClock?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            Color.clear.frame(width: 2, height: 2).allowsHitTesting(false)
                .accessibilityElement().accessibilityLabel("Clock probe").accessibilityValue(value).accessibilityIdentifier("historyProbe")
        }
    }
    private var value: String {
        guard let clock else { return "no clock" }
        var sittings: [UUID] = []
        func line(_ span: ReadingSpan) -> String {
            if !sittings.contains(span.sitting) { sittings.append(span.sitting) }
            let last = span.lastPage.map { "\(Self.format($0.visibleSeconds))/\($0.sittingTurns)/\($0.medianPageSeconds.map(Self.format) ?? "-")" } ?? "-"
            return [span.mode.rawValue, Self.format(span.seconds), "\(span.turns)", span.end.rawValue, Self.format(span.askLeafSeconds), last,
                    "s\(sittings.firstIndex(of: span.sitting) ?? -1)", "q\(span.quiet.count)", clock.listenNotes[span.id] ?? "-"].joined(separator: "|")
        }
        let filed = clock.filed.map(line)
        let open = clock.openSpan.map { "open " + line($0) } ?? "open -"
        let finishes = (clock.store as? ReadingHistoryStore)?.finishes.map(\.kind.rawValue).joined(separator: ",") ?? "-"
        return (["confirmations \(clock.confirmations)", "ignored \(clock.ignoredTurns)", "jumps \(clock.jumps)", "finishes \(finishes)", open] + filed)
            .joined(separator: "\n")
    }
    private static func format(_ seconds: Double) -> String { String(format: "%.1f", seconds) }
}
#endif
