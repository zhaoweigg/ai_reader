import SwiftUI

/// One visit (s2): where and when, its range, mode and highlights, and the two ways into the
/// book. Preview passage shows the page and changes nothing; Read from here opens the book.
struct VisitDetailView: View {
    @Environment(\.leafTheme) private var theme
    @Environment(\.readFromHere) private var readFromHere
    @Environment(\.dynamicTypeSize) private var typeSize
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.placeVisitMenu) private var visitMenu
    /// Nil when the book is no longer in the library: its record stays readable.
    let bookID: UUID?
    let places: BookPlaces
    let visit: BookPlaces.Visit
    /// The place to preview: the visit's start, or a highlight that was tapped.
    @State private var preview: PreviewTarget?

    private struct PreviewTarget: Identifiable { let id = UUID(); let locator: String; let caption: String }
    private var book: Book? { bookID.flatMap(library.book) }
    private var place: BookPlaces.Place? { places.place(visit.placeID) }
    private var highlights: [BookAnnotation] {
        guard let book else { return [] }
        return visit.highlightIDs.compactMap { id in book.annotations.first { $0.id == id } }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .top) {
                    heading
                    Spacer(minLength: 8)
                    if let visitMenu {
                        Menu { visitMenu(visit) } label: { Image(systemName: "ellipsis.circle").font(.title2) }
                            .accessibilityLabel("Visit actions")
                            .accessibilityIdentifier("visitActions")
                    }
                }
                tiles
                if !highlights.isEmpty { highlightList }
                Text("Previewing doesn't move your place. Continue reading, Recap and Listen stay where they are.")
                    .font(.footnote).foregroundStyle(.secondary)
                if typeSize.isAccessibilitySize { actions }
            }
            .padding(.horizontal, 20).padding(.top, 24).padding(.bottom, 28)
        }
        // On the scroll view alone: on the whole screen it would name the pinned buttons too.
        .accessibilityIdentifier("visitDetail")
        .hidesBottomScrollEdge()
        // The two ways into the book stay in view at the sheet's medium height; at the
        // largest sizes they would cover the sheet, so they scroll with it instead.
        .safeAreaInset(edge: .bottom) {
            if !typeSize.isAccessibilitySize {
                actions.padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 8)
                    .background(theme.canvas.ignoresSafeArea())
            }
        }
        .background(theme.canvas.ignoresSafeArea())
        .fullScreenCover(item: $preview) { target in
            Group {
                if let bookID {
                    ReaderPreviewView(bookID: bookID, locator: target.locator, caption: target.caption) { readFromHere(bookID, target.locator) }
                } else {
                    ReaderPreviewView(bookID: UUID(), locator: target.locator, caption: target.caption) {}
                }
            }
            .environmentObject(library)
        }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(book?.title ?? places.title) · \(visit.chapterLabel)".uppercased())
                .font(.caption.weight(.medium)).tracking(0.6).foregroundStyle(.secondary)
            let name = visit.label ?? visit.areaTitle ?? place?.title ?? String(localized: "No place recorded")
            Text(name).font(.title.weight(.bold))
            Text(([place.flatMap { VisitText.broader(visit, $0, name: name) }, visit.areaPrecision, VisitText.longDay(visit.day)] as [String?])
                    .compactMap { $0 }.joined(separator: " · "))
                .font(.subheadline).foregroundStyle(.secondary)
            if visit.finishedHere {
                Label("Finished here", systemImage: "flag.checkered").font(.subheadline.weight(.semibold)).foregroundStyle(theme.accent)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var tiles: some View {
        let items: [(String, String)] = [
            (String(localized: "Range"), visit.shortRange.isEmpty ? visit.range : visit.shortRange),
            (String(localized: "Mode"), VisitText.mode(visit)),
            (String(localized: "Highlights"), "\(visit.highlightIDs.count)")
        ]
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            ForEach(items, id: \.0) { title, value in
                VStack(alignment: .leading, spacing: 4) {
                    Text(title.uppercased()).font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                    Text(value).font(.title3.weight(.semibold))
                }
                .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.surface, in: .rect(cornerRadius: 16))
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("visitTile-\(title)")
            }
        }
    }

    private var highlightList: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Highlights made here").font(.headline)
            ForEach(highlights) { highlight in
                Button { preview = PreviewTarget(locator: highlight.locator, caption: visit.range) } label: {
                    Text("“\(highlight.text)”").font(.system(.body, design: .serif)).multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, 14)
                        .overlay(alignment: .leading) { Rectangle().fill(Color(hex: "#E8B64C")).frame(width: 3) }
                }
                .buttonStyle(.plain)
                .accessibilityHint("Shows this highlight on its page")
                .accessibilityIdentifier("visitHighlight")
            }
        }
    }

    private var actions: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            Button { preview = PreviewTarget(locator: visit.locator, caption: visit.range) } label: {
                Text("Preview passage").font(.headline).frame(maxWidth: .infinity, minHeight: 50)
            }
            .buttonStyle(.bordered).tint(theme.accent)
            .accessibilityIdentifier("visitPreview")
            Button { if let bookID { readFromHere(bookID, visit.locator) } } label: {
                Text("Read from here").font(.headline).frame(maxWidth: .infinity, minHeight: 50)
            }
            .buttonStyle(.borderedProminent).tint(theme.accent).foregroundStyle(theme.onAccent)
            .accessibilityLabel("Read from here: \(book?.title ?? ""), \(visit.range)")
            .disabled(book == nil)
            .accessibilityIdentifier("visitReadFromHere")
        }
    }
}

extension EnvironmentValues {
    /// The visit detail's actions menu (Rename place, Delete this visit), supplied by the
    /// place-editing screens; no menu shows until something provides it. The visit's `id`
    /// is the journal's visit UUID string.
    @Entry var placeVisitMenu: ((BookPlaces.Visit) -> AnyView)? = nil
}

private extension View {
    /// iOS 26 draws a soft copy of the scrolled text over a bottom inset; the pinned buttons
    /// have their own solid backing, so the copy would only show through as ghost text.
    @ViewBuilder func hidesBottomScrollEdge() -> some View {
        if #available(iOS 26.0, *) { scrollEdgeEffectHidden(true, for: .bottom) } else { self }
    }
}
