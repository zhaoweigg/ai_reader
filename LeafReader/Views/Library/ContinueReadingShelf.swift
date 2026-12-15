import SwiftUI

/// Continue reading: the books in progress, most recently read first. One book is the
/// single card Library always had; more become a row swiped sideways, the next card's
/// edge peeking in, every card as tall as the tallest so the section keeps its height.
struct ContinueReadingShelf: View {
    /// How much of the next card shows at the right edge.
    static let peek: CGFloat = 20
    static let spacing: CGFloat = 12

    @Environment(\.leafTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var journal: ReadingPlaceJournal
    @EnvironmentObject private var portions: ReadingPortionStore
    /// In landscape the row's scroll view reaches under the trailing safe area to the window's edge,
    /// so the peek is measured from that edge: this is the distance from the row's laid-out end to it.
    @State private var trailingInset: CGFloat = 0
    let books: [Book]
    /// All books in progress, of which `books` are the first.
    let total: Int
    let onOpen: (UUID) -> Void
    let onMarkFinished: (Book) -> Void
    let onRemove: (Book) -> Void
    let onAbout: (Book) -> Void
    /// Where I read, for a book with places on this device.
    var onWhereIRead: ((Book) -> Void)? = nil
    var onSeries: ((Book) -> Void)? = nil
    let onSeeAll: () -> Void

    var body: some View {
        if books.count == 1, total == 1, let book = books.first {
            card(book, first: true)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: Self.spacing) {
                    ForEach(Array(books.enumerated()), id: \.element.id) { index, book in
                        card(book, first: index == 0)
                            // The length excludes the 24 pt margins and the safe area; after the card, the
                            // spacing and the next card's peek fill the trailing margin and safe area on screen.
                            .containerRelativeFrame(.horizontal) { length, _ in length + 24 + trailingInset - Self.spacing - Self.peek }
                    }
                    if total > books.count { seeAll }
                }
                .fixedSize(horizontal: false, vertical: true)
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
            .contentMargins(.horizontal, 24, for: .scrollContent)
            // Measured inside the negative padding: outside it, the frame is the page's content width.
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxX } action: { end in
                let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
                trailingInset = max(0, (window?.bounds.width ?? end) - end)
            }
            .padding(.horizontal, -24)
            .accessibilityIdentifier("continueReadingShelf")
        }
    }

    private func card(_ book: Book, first: Bool) -> some View {
        let status = ReadingStatus(book)
        let opened = book.lastOpenedAt != nil
        let portion = portionCaption(for: book)
        return VStack(alignment: .leading, spacing: 14) {
            Button { onOpen(book.id) } label: {
                HStack(spacing: typeSize.isAccessibilitySize ? 16 : 22) {
                    VStack(alignment: .leading, spacing: 10) {
                        caption(book, first: first).font(.caption.weight(.medium)).foregroundStyle(.white.opacity(0.7))
                        Text(book.title).font(.system(size: 24, weight: .regular, design: .serif)).foregroundStyle(.white).lineLimit(3)
                        Text(book.author).font(.caption).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                        Spacer(minLength: 4)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) { Text(opened ? status.label : "Open book"); Image(systemName: "arrow.up.right") }
                                .font(.caption.weight(.semibold)).foregroundStyle(Color(hex: "#B8DFD4"))
                            if let portion {
                                Text(portion).font(.caption).foregroundStyle(.white.opacity(0.86))
                                    .lineLimit(1).minimumScaleFactor(0.6)
                            }
                        }
                        if opened { ProgressView(value: min(book.progress, status.kind == .finished ? 1 : 0.99)).tint(Color(hex: "#B8DFD4")) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    BookCover(book: book, coverURL: library.coverURL(book))
                        .frame(width: typeSize.isAccessibilitySize ? 72 : 105)
                        .rotationEffect(.degrees(5))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(first ? "featuredBook" : "continueReading-\(book.title)")
            if status.isAlmostDone {
                Button { onMarkFinished(book) } label: {
                    Label("Mark as finished", systemImage: "checkmark.circle").font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered).tint(Color(hex: "#B8DFD4"))
                .accessibilityLabel("Mark \(book.title) as finished")
                .accessibilityIdentifier("markFinished-\(book.title)")
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, minHeight: 208, maxHeight: .infinity, alignment: .top)
        .background(theme.featured, in: .rect(cornerRadius: 18))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("shelfCard-\(book.title)")
        .contentShape(.contextMenuPreview, .rect(cornerRadius: 18))
        .contextMenu {
            if opened {
                Button("Mark as finished", systemImage: "checkmark.circle") { onMarkFinished(book) }
                Button("Remove from Continue reading", systemImage: "minus.circle") { onRemove(book) }
            }
            Button("About this book", systemImage: "info.circle") { onAbout(book) }
            if let onWhereIRead, journal.hasPlaces(book) {
                Button(String(localized: "bookMenu.whereIRead", defaultValue: "Where I read"),
                       systemImage: "mappin.and.ellipse") { onWhereIRead(book) }
            }
            if book.series != nil, let onSeries {
                Button("View series", systemImage: "books.vertical") { onSeries(book) }
            }
        }
    }

    private func portionCaption(for book: Book) -> String? {
        guard let record = portions.record(book.fingerprint), let plan = record.plan,
              case .finishBy(let date) = plan.amount else { return nil }
        if library.isDownloaded(book), let stop = record.libraryStopLabel(for: plan, on: PortionClock.today) {
            return stop
        }
        return String(localized: "Finish by \(date.shortLabel)")
    }

    /// The first card keeps today's words; the others say when they were last read.
    @ViewBuilder private func caption(_ book: Book, first: Bool) -> some View {
        if book.lastOpenedAt == nil { Text("A good place to begin") }
        else if first { Text("Continue reading") }
        else {
            let when = book.continueReadingOrder
            if Calendar.current.isDateInToday(when) { Text("Read today") }
            else if Calendar.current.isDateInYesterday(when) { Text("Read yesterday") }
            else { Text("Read \(when, format: .relative(presentation: .named))") }
        }
    }

    private var seeAll: some View {
        Button(action: onSeeAll) {
            VStack(spacing: 10) {
                Image(systemName: "books.vertical").font(.title2)
                Text("See all").font(.subheadline.weight(.semibold))
                Text("\(total) books").font(.caption).foregroundStyle(.secondary)
            }
            .padding(16)
            .frame(width: 120)
            .frame(maxHeight: .infinity)
            .background(theme.surface, in: .rect(cornerRadius: 18))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("See all \(total) books in progress")
        .accessibilityIdentifier("continueReadingSeeAll")
    }
}
