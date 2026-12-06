import SwiftUI

/// The offer made when a book reopens at its last reading stop after days away: one tap
/// asks for a recap of the last scene. Showing it sends nothing.
struct ReaderRecapPill: View {
    @Environment(\.leafTheme) private var theme
    /// The chapter and progress of the stop the recap would end at.
    let coverage: String
    let onRecap: () -> Void
    let onDismiss: () -> Void
    var body: some View {
        HStack(spacing: 0) {
            Button(action: onRecap) {
                HStack(spacing: 8) {
                    Image(systemName: "clock.arrow.circlepath").font(.footnote.weight(.semibold))
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Recap the last scene").font(.footnote.weight(.semibold))
                        Text(coverage).font(.caption2).opacity(0.7).lineLimit(2)
                    }.multilineTextAlignment(.leading)
                }
                .padding(.leading, 14).padding(.trailing, 6).padding(.vertical, 6).frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Recap the last scene, up to \(coverage)")
            .accessibilityHint("Shares a short stretch of the book before where you stopped with your AI provider")
            .accessibilityIdentifier("recapLastScene")
            Button(action: onDismiss) { Image(systemName: "xmark").font(.footnote.weight(.semibold)).frame(width: 40, height: 44).contentShape(Rectangle()) }
                .accessibilityLabel("Dismiss recap offer").accessibilityIdentifier("dismissRecapOffer")
        }
        .buttonStyle(.plain)
        .foregroundStyle(theme.foreground)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(theme.foreground.opacity(0.12)))
    }
}
