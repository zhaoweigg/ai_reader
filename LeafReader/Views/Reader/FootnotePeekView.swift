import SwiftUI

/// A note the reader tapped, read from the book without leaving the page.
struct ReaderFootnote: Identifiable, Equatable {
    /// The most note text kept from the page; `footnote-peek.js` sends no more than this.
    static let textLimit = 4000
    let id = UUID()
    /// The reference's marker ("4", "iv", "*"), or empty when the link had no marker.
    let label: String
    let text: String
    /// The note's place in the book, for opening it there.
    let href: String
    /// The note is longer than the sheet shows.
    let truncated: Bool

    init(label: String, text: String, href: String, truncated: Bool) {
        self.label = label; self.text = text; self.href = href; self.truncated = truncated
    }
    init?(message: [String: Any]) {
        guard let text = message["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let href = message["href"] as? String, !href.isEmpty else { return nil }
        self.init(label: String((message["label"] as? String ?? "").prefix(24)), text: String(text.prefix(Self.textLimit)),
                  href: String(href.prefix(2000)), truncated: message["truncated"] as? Bool ?? false || text.count > Self.textLimit)
    }
    var title: String { label.isEmpty ? "Note" : "Note \(label)" }
}

/// The note's text in the reading theme. Closing it leaves the book where it was;
/// opening it in the book is a jump that offers the way back.
struct FootnotePeekView: View {
    @Environment(\.leafTheme) private var theme
    let note: ReaderFootnote
    let onOpenInBook: () -> Void
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(note.text)
                    .font(.system(.body, design: .serif))
                    .lineSpacing(4)
                    .foregroundStyle(theme.foreground)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("footnoteText")
                if note.truncated {
                    Text("This note continues in the book.").font(.footnote).foregroundStyle(theme.foreground.opacity(0.65))
                }
                Button(action: onOpenInBook) {
                    Label("Show in book", systemImage: "arrow.turn.down.right")
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(theme.accent)
                .accessibilityHint("Goes to this note in the book. A button then brings you back to your place.")
                .accessibilityIdentifier("showFootnoteInBook")
            }
            .padding(.horizontal, 22).padding(.vertical, 18)
        }
        .background(theme.background.ignoresSafeArea())
        .navigationTitle(note.title)
        .accessibilityIdentifier("footnotePeek")
    }
}
