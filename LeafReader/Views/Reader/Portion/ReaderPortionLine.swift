import SwiftUI

/// The one line above the slider while the controls are up: "Today's portion", the way to
/// today's stop, or past it. Tapping the line opens the sheet; the trailing word acts.
/// TP-5 adds a date plan's trailing date through `PortionLine`.
struct ReaderPortionLine: View {
    @Environment(\.leafTheme) private var theme
    let line: PortionLine
    let onOpen: () -> Void
    let onAction: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 12) { label; Spacer(minLength: 8); trailing }
            VStack(alignment: .leading, spacing: 2) { label; trailing }
        }
        .padding(.horizontal, 8)
        .padding(.top, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("portionLineRow")
    }

    private var label: some View {
        Button(action: onOpen) {
            Text(line.text)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(theme.accent)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 28, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(line.text)
        .accessibilityHint("Opens Today's portion")
        .accessibilityIdentifier("portionLine")
    }

    @ViewBuilder private var trailing: some View {
        if let action = line.trailing {
            if case .before = line {
                // A date, not an action: the line itself opens the sheet.
                Text(action).font(.footnote).foregroundStyle(theme.foreground.opacity(0.65))
                    .accessibilityIdentifier("portionLineDate")
            } else {
                Button(action: onAction) {
                    Text(action).font(.subheadline.weight(.semibold)).foregroundStyle(theme.accent)
                        .frame(minHeight: 28).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(action)
                .accessibilityIdentifier("portionLineAction")
            }
        } else {
            Image(systemName: "chevron.forward").font(.caption2.weight(.semibold))
                .foregroundStyle(theme.foreground.opacity(0.45)).accessibilityHidden(true)
        }
    }
}

extension PortionLine {
    /// Whether a stop is placed in the book, so the slider shows its tick.
    var showsTick: Bool {
        switch self {
        case .before, .passed, .beyond: return true
        case .none, .markedFor, .unmatched: return false
        }
    }
}

/// The small tick above the slider at today's stop. SwiftUI's slider exposes no track
/// geometry, so the tick is placed where the thumb's centre would be at that value.
struct ReaderPortionTick: View {
    @Environment(\.leafTheme) private var theme
    let progress: Double
    /// The system slider's thumb is 28 points wide, and its centre travels the track inside it.
    static let thumbWidth: CGFloat = 28

    static func x(for progress: Double, width: CGFloat) -> CGFloat {
        let radius = thumbWidth / 2
        return radius + CGFloat(min(1, max(0, progress.isFinite ? progress : 0))) * max(0, width - thumbWidth)
    }

    var body: some View {
        GeometryReader { geometry in
            Capsule()
                .fill(theme.accent)
                .frame(width: 3, height: 9)
                .position(x: Self.x(for: progress, width: geometry.size.width), y: geometry.size.height / 2 - 12)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
