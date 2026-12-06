import SwiftUI

/// The row under a completed reply that opens the book passages saved with it. It starts
/// closed every time: an old reply may quote text from later in the book than the reader's
/// place now. Nothing here reads the book or asks the provider; it shows the saved copy.
struct ChatPassagesView: View {
    let passages: ChatPassages
    let accent: Color
    /// Called before the list changes height, so the history can stay where it is. The
    /// range is the top and bottom, in the history's viewport, of a control that opens
    /// content below itself, which the history then brings into view.
    var onResize: (ClosedRange<CGFloat>?) -> Void = { _ in }
    /// Where the controls that open content are, read only when one is tapped.
    private final class Frames { var toggle = CGRect.zero; var showAll = CGRect.zero }
    @State private var frames = Frames()
    private static let viewport = CoordinateSpace.named("chatHistoryViewport")
    @State private var isOpen = false
    @State private var showsAll = false
    /// Saved passages shown in full, by their place in the list.
    @State private var full = Set<Int>()

    private var shown: [ChatPassage] {
        showsAll ? passages.excerpts : Array(passages.excerpts.prefix(ChatPassages.previewCount))
    }
    private var remaining: Int { passages.excerpts.count - shown.count }
    private var count: String {
        passages.isSample ? "\(passages.excerpts.count) of \(passages.total)" : "\(passages.excerpts.count)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { resize(opener: isOpen ? nil : frames.toggle) { isOpen.toggle() } } label: {
                HStack(spacing: 6) {
                    Label("Passages Leaf read · \(count)", systemImage: "text.book.closed")
                        .font(.caption.weight(.medium)).multilineTextAlignment(.leading)
                    Spacer(minLength: 8)
                    Image(systemName: isOpen ? "chevron.up" : "chevron.down").font(.caption2)
                }
                .foregroundStyle(accent).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain).fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel("Passages Leaf read, \(count)")
            .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
            .accessibilityHint("Shows the book passages shared for this reply")
            .accessibilityIdentifier("toggleChatPassages")
            .onGeometryChange(for: CGRect.self) { $0.frame(in: Self.viewport) } action: { [frames] in frames.toggle = $0 }
            if isOpen {
                VStack(alignment: .leading, spacing: 12) {
                    Text(Self.heading(passages))
                        .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("chatPassagesHeading")
                    ForEach(Array(shown.enumerated()), id: \.offset) { index, passage in
                        excerpt(passage, at: index)
                    }
                    if remaining > 0 {
                        Button { resize(opener: frames.showAll) { showsAll = true } } label: {
                            action(remaining == 1 ? "Show 1 more passage" : "Show \(remaining) more passages")
                        }
                            .buttonStyle(.plain).fixedSize(horizontal: false, vertical: true)
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: Self.viewport) } action: { [frames] in frames.showAll = $0 }
                            .accessibilityIdentifier("showAllChatPassages")
                    }
                    if passages.isSample {
                        Text("Leaf shared \(passages.total) passages for this reply and saved these \(passages.excerpts.count).")
                            .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("chatPassagesCoverage")
                    }
                }
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(accent.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                .accessibilityElement(children: .contain).accessibilityIdentifier("chatPassages")
            }
        }
    }

    @ViewBuilder private func excerpt(_ passage: ChatPassage, at index: Int) -> some View {
        let preview = Self.preview(passage.text)
        let isFull = preview == nil || full.contains(index)
        VStack(alignment: .leading, spacing: 4) {
            Text("\(passage.label) · \(Self.kind(passage.kind))")
                .font(.caption2.weight(.semibold)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("chatPassageLabel-\(index)")
            Text(isFull ? passage.text : (preview ?? passage.text))
                .font(.caption).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("chatPassageText-\(index)")
            if isFull, let note = Self.shortening(passage) {
                Text(note).font(.caption2).italic().foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("chatPassageShortened-\(index)")
            }
            if preview != nil {
                Button {
                    resize { if isFull { full.remove(index) } else { full.insert(index) } }
                } label: { action(isFull ? "Show less" : "Show more") }
                .buttonStyle(.plain).fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(isFull ? "Show less of passage \(index + 1)" : "Show more of passage \(index + 1)")
                .accessibilityIdentifier("toggleChatPassage-\(index)")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// A text button of the list: in the chat's colour, and on as many lines as large text needs.
    /// Its button fixes its own height: the history offers its content the height of the screen,
    /// and a button that accepts less than its wrapped title needs is drawn over its neighbours.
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

    /// What the list is and how far into the book it could reach.
    static func heading(_ passages: ChatPassages) -> String {
        var heading = "Book passages shared for this reply"
        if let progress = passages.cutoff?.progress, progress.isFinite {
            heading += ", from the book up to your place then (\(Int((min(1, max(0, progress)) * 100).rounded()))%)"
        }
        return heading + "."
    }
    static func kind(_ kind: ChatPassage.Kind) -> String {
        switch kind {
        case .source: "Recap source"
        case .read: "Read by Leaf"
        case .search: "Search result"
        }
    }
    /// The first characters of a long passage, marked as cut short; nil when it is shown whole.
    static func preview(_ text: String) -> String? {
        text.count > ChatPassages.previewCharacters ? String(text.prefix(ChatPassages.previewCharacters)) + "…" : nil
    }
    /// Why the saved text ends before the passage does, if it does.
    static func shortening(_ passage: ChatPassage) -> String? {
        if passage.isShortened { return "Shortened: Leaf shared more of this passage than is saved here." }
        if passage.cut { return "Shortened: the result Leaf sent ended here, so no more of this passage was shared." }
        return nil
    }
}
