import SwiftUI

/// What Ask Leaf needs from the open book for Recap; absent outside the reader.
struct ChatRecapAccess {
    /// The first text of the screen now shown, when it is known, and the progress there.
    var place: BookTextBoundary?
    var progress: Double?
    /// The reader asked for a recap of the last scene.
    var request: () -> Void
}

/// A finished recap in its reply: what it covers, its points, and under each point the
/// book text it rests on. Everything shown was saved with the reply; nothing is looked up.
/// When the reader is at an earlier place than the recap ends at, the points stay behind
/// the coverage label until asked for.
struct ChatRecapView: View {
    let recap: ChatRecap
    /// The points with their saved excerpts (`ChatRecap.supported`).
    let points: [(point: ChatRecap.Point, source: ChatPassage)]
    let accent: Color
    /// The recap ends later in the book than the page now shown.
    let isAhead: Bool
    /// Called before the view changes height, with the control that opens content below itself.
    var onResize: (ClosedRange<CGFloat>?) -> Void = { _ in }
    private final class Frames { var reveal = CGRect.zero; var sources: [Int: CGRect] = [:] }
    @State private var frames = Frames()
    private static let viewport = CoordinateSpace.named("chatHistoryViewport")
    @State private var revealed = false
    /// Points whose excerpt is open, by their place in the list.
    @State private var open = Set<Int>()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Recap · up to \(recap.coverage)", systemImage: "clock.arrow.circlepath")
                .font(.caption.weight(.semibold)).foregroundStyle(accent)
                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel("Recap up to \(recap.coverage)")
                .accessibilityIdentifier("chatRecapCoverage")
            if isAhead && !revealed {
                Text("This recap goes further into the book than the page you are on.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("chatRecapAhead")
                Button { resize(opener: frames.reveal) { revealed = true } } label: { action("Show recap") }
                    .buttonStyle(.plain).fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: Self.viewport) } action: { [frames] in frames.reveal = $0 }
                    .accessibilityHint("Shows the points of this recap")
                    .accessibilityIdentifier("revealChatRecap")
            } else {
                ForEach(Array(points.enumerated()), id: \.offset) { index, supported in
                    point(supported.point, source: supported.source, at: index)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain).accessibilityIdentifier("chatRecap")
    }

    @ViewBuilder private func point(_ point: ChatRecap.Point, source: ChatPassage, at index: Int) -> some View {
        let isOpen = open.contains(index)
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(index + 1).").font(.subheadline.weight(.semibold)).foregroundStyle(accent).accessibilityHidden(true)
                Text(point.text).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("chatRecapPoint-\(index)")
            }
            Button { resize(opener: isOpen ? nil : frames.sources[index]) { if isOpen { open.remove(index) } else { open.insert(index) } } } label: {
                HStack(spacing: 6) {
                    Label(source.label, systemImage: "text.quote").font(.caption.weight(.medium)).multilineTextAlignment(.leading)
                    Spacer(minLength: 8)
                    Image(systemName: isOpen ? "chevron.up" : "chevron.down").font(.caption2)
                }
                .foregroundStyle(accent).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
            }
            // The history offers its content the height of the screen: a button that does
            // not fix its own height is squeezed and drawn over its neighbours at large sizes.
            .buttonStyle(.plain).fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: Self.viewport) } action: { [frames] in frames.sources[index] = $0 }
            .accessibilityLabel("From the book for point \(index + 1), \(source.label)")
            .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
            .accessibilityHint("Shows the passage this point rests on")
            .accessibilityIdentifier("toggleRecapSource-\(index)")
            if isOpen {
                Text(source.text)
                    .font(.caption).fixedSize(horizontal: false, vertical: true)
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(accent.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityIdentifier("chatRecapSource-\(index)")
            }
        }
    }

    private func action(_ title: String) -> some View {
        HStack(spacing: 0) {
            Text(title).font(.caption.weight(.medium)).multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
        .foregroundStyle(accent).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
    }
    private func resize(opener: CGRect? = nil, _ change: () -> Void) {
        onResize(opener.map { $0.minY...max($0.minY, $0.maxY) }); change()
    }
}

/// The recap being made, or why there is none, at the end of the conversation. Nothing of
/// it is a message: a recap enters the conversation only when it is complete.
struct ChatRecapCard: View {
    let state: ReaderChatSession.RecapState
    let accent: Color
    let onCancel: () -> Void
    let onRetry: () -> Void
    let onSettings: () -> Void
    let onKeepReading: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch state {
            case .running(let coverage):
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Reading the last pages…").font(.subheadline.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine).accessibilityIdentifier("recapRunning")
                note("Leaf is sharing a short stretch of the book, ending where you stopped (\(coverage)), to write this recap.")
                buttons { button("Cancel", "cancelRecap", onCancel) }
            case .unavailable(let message, let settings):
                Text(message).font(.subheadline).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("recapMessage")
                buttons {
                    if settings { button("AI settings", "recapSettings", onSettings) }
                    button("Keep reading", "recapKeepReading", onKeepReading)
                }
            case .failed(let message, let retry):
                Text(message).font(.subheadline).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("recapMessage")
                if retry { note("Trying again sends the same pages, nothing more.") }
                buttons {
                    if retry { button("Try again", "retryRecap", onRetry) }
                    button("Keep reading", "recapKeepReading", onKeepReading)
                }
            }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(accent.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .contain).accessibilityIdentifier("chatRecapCard")
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("recapNote")
    }
    /// Side by side where they fit, one under the other at large text sizes.
    private func buttons(@ViewBuilder _ content: () -> some View) -> some View {
        let content = content()
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { content }
            VStack(alignment: .leading, spacing: 8) { content }
        }
    }
    private func button(_ title: String, _ identifier: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.caption.weight(.semibold)).multilineTextAlignment(.leading)
                .foregroundStyle(accent).padding(.horizontal, 14).frame(minWidth: 44, minHeight: 44)
                .background(accent.opacity(0.08), in: Capsule())
                .overlay(Capsule().stroke(accent.opacity(0.2), lineWidth: 0.75))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain).fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier(identifier)
    }
}
