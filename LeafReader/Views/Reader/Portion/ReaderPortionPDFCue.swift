import SwiftUI

/// Placed by the PDF surface below the stop page's bottom edge.
struct ReaderPortionPDFCue: View {
    let theme: ReadingTheme

    var body: some View {
        Text("Stop after this page")
            .font(.footnote.weight(.medium))
            .foregroundStyle(theme.foreground)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .accessibilityIdentifier("readerPortionPDFCue")
    }
}
