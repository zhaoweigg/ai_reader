import SwiftUI

/// At the end of a volume, the next owned volume of its series, opened only when the reader
/// taps Open. A next volume still in iCloud Drive downloads from here while this one stays
/// open, and offers Open once it has arrived. A floating card: the text keeps its full width.
struct ReaderNextVolumeCard: View {
    /// The widest the card grows, so it never spans a landscape page.
    static let maxWidth: CGFloat = 360

    enum FileState: Equatable { case ready, inCloud, downloading, failed, unavailable }

    @Environment(\.leafTheme) private var theme
    let seriesName: String
    let volumeNumber: Int?
    let title: String
    let file: FileState
    let onOpen: () -> Void
    let onDownload: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "books.vertical.fill").font(.title3).foregroundStyle(theme.accent).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Next in \(seriesName)").font(.caption).foregroundStyle(theme.foreground.opacity(0.7)).lineLimit(2)
                    Text(heading).font(.subheadline.weight(.semibold)).lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(["Next in \(seriesName)", heading, note].compactMap { $0 }.joined(separator: ", "))
                .accessibilityIdentifier("nextVolumeTitle")
                action
                Button(action: onDismiss) { Image(systemName: "xmark").font(.footnote.weight(.semibold)).frame(width: 32, height: 40) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss next volume").accessibilityIdentifier("dismissNextVolume")
            }
            // The note gets the card's full width, so it reads whole beside a Download button.
            if let note {
                Text(note).font(.caption2).foregroundStyle(theme.foreground.opacity(0.7)).lineLimit(2)
                    .padding(.trailing, 10).accessibilityHidden(true)
            }
        }
        .padding(.leading, 14).padding(.trailing, 4).padding(.vertical, 8)
        .frame(maxWidth: Self.maxWidth)
        .foregroundStyle(theme.foreground)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(theme.foreground.opacity(0.12)))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nextVolume")
    }

    private var heading: String { volumeNumber.map { "\($0). \(title)" } ?? title }

    private var note: String? {
        switch file {
        case .ready: return nil
        case .inCloud: return "In iCloud Drive. Keep reading while it downloads."
        case .downloading: return "Downloading. You can keep reading."
        case .failed: return "Couldn’t download it. Check iCloud Drive and try again."
        case .unavailable: return String(localized: "The file isn’t on this device.")
        }
    }

    @ViewBuilder private var action: some View {
        switch file {
        case .ready:
            Button("Open", action: onOpen)
                .buttonStyle(.borderedProminent).foregroundStyle(theme.onAccent).font(.footnote.weight(.semibold))
                .accessibilityLabel("Open \(title)").accessibilityIdentifier("openNextVolume")
        case .inCloud, .failed:
            Button(file == .failed ? "Retry" : "Download", action: onDownload)
                .buttonStyle(.bordered).font(.footnote.weight(.semibold))
                .accessibilityLabel("Download \(title)").accessibilityIdentifier("downloadNextVolume")
        case .downloading:
            ProgressView().frame(width: 44, height: 40).accessibilityLabel("Downloading \(title)").accessibilityIdentifier("nextVolumeDownloading")
        case .unavailable:
            EmptyView()
        }
    }
}
