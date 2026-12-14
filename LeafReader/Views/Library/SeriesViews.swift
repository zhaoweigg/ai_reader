import SwiftUI

/// Shared with the reader entry point. Routes carry identity, never a stale book snapshot.
struct SeriesRoute: Identifiable, Hashable { let id: UUID }

struct SeriesListView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.leafTheme) private var theme
    let onImport: () -> Void
    let onOpen: (UUID) -> Void
    var initialSeriesID: UUID? = nil
    @State private var route: SeriesRoute?
    @State private var loaded = false
    @State private var creating = false
    @State private var merging: SeriesRoute?
    @State private var editing: Book?
    @State private var ending: SeriesRoute?
    @ScaledMetric(relativeTo: .body) private var optionsSize: CGFloat = 44

    var body: some View {
        let groups = library.seriesGroups
        let byName = Dictionary(grouping: groups) { $0.name.lowercased() }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                if groups.isEmpty {
                    VStack(spacing: 16) {
                        Image(systemName: "books.vertical").font(.largeTitle).foregroundStyle(theme.seriesAccent)
                            .accessibilityHidden(true)
                        Text("Your series").font(.system(.title, design: .serif)).accessibilityAddTraits(.isHeader)
                        if library.books.isEmpty {
                            Text("Import books to keep your series together.").foregroundStyle(.secondary)
                            Button("Import books", action: onImport).buttonStyle(.borderedProminent).foregroundStyle(theme.onAccent)
                                .accessibilityIdentifier("seriesImportBooks")
                        } else {
                            Text("Touch and hold a book in Library, then choose Add to a series.").foregroundStyle(.secondary)
                            Button("Create a series") { creating = true }
                                .buttonStyle(.borderedProminent).foregroundStyle(theme.onAccent)
                                .accessibilityIdentifier("createSeries")
                            SeriesGroupingSuggestions()
                        }
                    }
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 30)
                } else {
                    ForEach(groups) { group in
                        // The options button is its own control over the card, so tapping it never opens the page.
                        ZStack(alignment: .topTrailing) {
                            Button { route = SeriesRoute(id: group.id) } label: {
                                card(group, needsFirstTitle: (byName[group.name.lowercased()]?.count ?? 0) > 1)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("series-\(group.id.uuidString)")
                            .contextMenu { seriesActions(group) }
                            Menu { seriesActions(group) } label: {
                                Image(systemName: "ellipsis")
                                    .font(.system(size: menuSide * 0.42, weight: .bold))
                                    .foregroundStyle(.white)
                                    .frame(width: menuSide, height: menuSide)
                                    .background(.white.opacity(0.16), in: Circle())
                                    .contentShape(Circle())
                            }
                            .padding(12)
                            .accessibilityLabel(String(localized: "Series options for \(group.name)"))
                            .accessibilityIdentifier("seriesOptions-\(group.id.uuidString)")
                        }
                    }
                }
            }.padding(20).frame(maxWidth: 720).frame(maxWidth: .infinity)
        }
        .background(theme.canvas.ignoresSafeArea())
        .tint(theme.seriesAccent)
        .navigationTitle("Series")
        .toolbar {
            if !library.books.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("New series", systemImage: "plus") { creating = true }
                        .labelStyle(.iconOnly)
                        .accessibilityIdentifier("newSeries")
                }
            }
        }
        .navigationDestination(item: $route) { selection in
            SeriesPageView(seriesID: selection.id, onOpen: onOpen)
        }
        .sheet(isPresented: $creating) {
            NavigationStack { SeriesCreationView(close: { creating = false }) }
                .environment(\.leafTheme, theme).tint(theme.accent)
        }
        .sheet(item: $merging) { selection in
            NavigationStack { SeriesMergeView(sourceID: selection.id, close: { merging = nil }) }
                .environment(\.leafTheme, theme).tint(theme.accent)
        }
        .sheet(item: $editing) { book in
            NavigationStack { SeriesEditorView(bookID: book.id, close: { editing = nil }) }
                .environment(\.leafTheme, theme).tint(theme.accent)
        }
        .alert("End series?", isPresented: Binding(get: { ending != nil }, set: { if !$0 { ending = nil } }), presenting: ending) { selection in
            Button("Cancel", role: .cancel) { ending = nil }
            Button("End series", role: .destructive) {
                library.setSeries(selection.id, name: library.seriesName(for: selection.id), members: [])
                ending = nil
            }
        } message: { _ in Text("Books, notes and reading positions stay in your library.") }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            if let initialSeriesID { route = SeriesRoute(id: initialSeriesID) }
        }
    }

    /// The same items behind the card's options button and its long-press menu.
    @ViewBuilder private func seriesActions(_ group: LibrarySeries) -> some View {
        Button("Edit series", systemImage: "pencil") { editing = group.volumes.first }
            .accessibilityIdentifier("seriesMenuEdit")
        if library.seriesGroupIDs.count > 1 {
            Button("Merge series…", systemImage: "arrow.triangle.merge") { merging = SeriesRoute(id: group.id) }
                .accessibilityIdentifier("seriesMenuMerge")
        }
        Button("End series", systemImage: "xmark.circle", role: .destructive) { ending = SeriesRoute(id: group.id) }
            .accessibilityIdentifier("seriesMenuEnd")
    }

    /// Large enough to hit at default text, and grows with text size without crowding the name.
    private var menuSide: CGFloat { min(max(optionsSize, 44), 64) }

    private func card(_ group: LibrarySeries, needsFirstTitle: Bool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(group.name).font(.system(.title2, design: .serif)).fixedSize(horizontal: false, vertical: true)
                .padding(.trailing, menuSide) // keeps the name clear of the options button
            if needsFirstTitle, let first = group.volumes.first {
                Text(first.title).font(.subheadline).foregroundStyle(.white.opacity(0.8))
            }
            HStack(alignment: .top, spacing: 12) {
                ForEach(group.volumes.prefix(3)) { book in
                    BookCover(book: book, coverURL: library.coverURL(book)).frame(width: 64).accessibilityHidden(true)
                }
                Spacer(minLength: 0)
            }
            Text(group.volumes.count == 1 ? String(localized: "\(group.finishedCount) of 1 book finished")
                 : String(localized: "\(group.finishedCount) of \(group.volumes.count) books finished"))
                .font(.subheadline).foregroundStyle(.white.opacity(0.85))
            if let next = group.next {
                Text(next.kind == .continue ? String(localized: "Continue \(next.book.title) · \(seriesStatus(next.book))")
                     : String(localized: "Read next · \(next.book.title)"))
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Color(hex: "#B8DFD4"))
            } else if group.allFinished {
                Text("All owned books finished").font(.subheadline).foregroundStyle(Color(hex: "#B8DFD4"))
            }
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(.white).background(theme.featured, in: .rect(cornerRadius: 18))
        .contentShape(.rect(cornerRadius: 18))
        .accessibilityElement(children: .combine)
    }
}

/// Reusable browsing page: opening a book is an explicit callback to its presentation host.
/// Merely browsing (including from Contents) never opens a book or changes listening.
struct SeriesPageView: View {
    let seriesID: UUID
    var currentBookID: UUID? = nil
    let onOpen: (UUID) -> Void
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var sync: ICloudSync
    @Environment(\.leafTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var editing: Book?
    @State private var failed: Set<UUID> = []
    private var group: LibrarySeries? { library.seriesGroup(seriesID) }

    var body: some View {
        ScrollView {
            if let group {
                LazyVStack(alignment: .leading, spacing: 20) {
                    Text(group.name).font(.system(.largeTitle, design: .serif))
                        .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("seriesPageName")
                    Text(group.volumes.count == 1 ? String(localized: "1 owned book · \(group.finishedCount) finished")
                         : String(localized: "\(group.volumes.count) owned books · \(group.finishedCount) finished"))
                        .font(.subheadline).foregroundStyle(.secondary).accessibilityIdentifier("seriesCounts")
                    if let next = group.next {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(next.kind == .continue ? "Continue" : "Read next").font(.headline)
                                .accessibilityIdentifier("seriesReadingActionKind")
                            Text(next.book.title).font(.system(.title3, design: .serif))
                            Text(seriesStatus(next.book)).font(.subheadline).foregroundStyle(.secondary)
                            fileAction(next.book, prominent: true)
                        }
                        .padding(18).frame(maxWidth: .infinity, alignment: .leading)
                        .background(theme.surface, in: .rect(cornerRadius: 16))
                        .accessibilityElement(children: .contain).accessibilityIdentifier("seriesReadingAction")
                    } else if group.allFinished {
                        Label("All owned books finished", systemImage: "checkmark.circle.fill")
                            .font(.headline).foregroundStyle(theme.seriesAccent).accessibilityIdentifier("seriesAllFinished")
                    }
                    Text("Order in your library").font(.headline).accessibilityAddTraits(.isHeader)
                    let gaps = SeriesGap.hints(in: group.volumes)
                    ForEach(Array(group.volumes.enumerated()), id: \.element.id) { index, book in
                        if index > 0 { Divider() }
                        if let gap = gaps.first(where: { $0.beforeBookID == book.id }) {
                            Text("Titles jump from Vol. \(gap.from) to Vol. \(gap.to)")
                                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("seriesGap-\(gap.from)-\(gap.to)")
                        }
                        volumeRow(book, order: index + 1)
                    }
                    if group.volumes.count == 1 {
                        Button("Add volumes") { editing = group.volumes.first }.buttonStyle(.bordered)
                            .accessibilityIdentifier("seriesAddVolumes")
                    }
                }.padding(20).frame(maxWidth: 720, alignment: .leading).frame(maxWidth: .infinity)
            }
        }
        .background(theme.canvas.ignoresSafeArea())
        .tint(theme.seriesAccent)
        .navigationTitle("Series").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Edit") { editing = group?.volumes.first }.accessibilityIdentifier("editSeries")
            }
        }
        .sheet(item: $editing) { book in
            NavigationStack { SeriesEditorView(bookID: book.id, close: { editing = nil }) }
                .environment(\.leafTheme, theme).tint(theme.accent)
        }
        .onChange(of: group == nil) { _, gone in if gone { dismiss() } }
        .onAppear { if group == nil { dismiss() } }
    }

    @ViewBuilder private func volumeRow(_ book: Book, order: Int) -> some View {
        if library.isDownloaded(book) {
            Button { onOpen(book.id) } label: {
                volumeDetails(book, order: order, canOpen: true)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("seriesOpenRow-\(book.title)")
        } else {
            VStack(alignment: .leading, spacing: 12) {
                volumeDetails(book, order: order, canOpen: false)
                    .accessibilityElement(children: .combine)
                fileAction(book, prominent: false)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .contain).accessibilityIdentifier("seriesVolumeRow-\(book.title)")
        }
    }

    private func volumeDetails(_ book: Book, order: Int, canOpen: Bool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(order)").font(.subheadline.weight(.semibold).monospacedDigit()).foregroundStyle(theme.seriesAccent)
                .frame(minWidth: 22)
            BookCover(book: book, coverURL: library.coverURL(book)).frame(width: 54).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(book.title).font(.system(.headline, design: .serif)).fixedSize(horizontal: false, vertical: true)
                Text(book.author).font(.subheadline).foregroundStyle(.secondary)
                Text(seriesStatus(book)).font(.subheadline.weight(.medium)).foregroundStyle(theme.seriesAccent)
                    .accessibilityIdentifier("seriesStatus-\(book.title)")
                if currentBookID == book.id { Text("Current volume").font(.caption.weight(.semibold)) }
                if canOpen {
                    Label("Open", systemImage: "arrow.up.right")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(theme.seriesAccent)
                }
            }
        }
    }

    @ViewBuilder private func fileAction(_ book: Book, prominent: Bool) -> some View {
        let suffix = prominent ? "Primary" : "Row"
        if library.isDownloaded(book) {
            Button { onOpen(book.id) } label: {
                Label("Open", systemImage: "book").font(.subheadline.weight(.semibold)).padding(.vertical, 4)
                    .frame(maxWidth: prominent ? .infinity : nil)
            }
            .buttonStyle(.borderedProminent).foregroundStyle(theme.onAccent)
            .accessibilityLabel(String(localized: "Open \(book.title)"))
            .accessibilityIdentifier("seriesOpen\(suffix)-\(book.title)")
        } else if !sync.isConnected {
            Text("The file isn’t on this iPhone.").font(.footnote).foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text(failed.contains(book.id) ? "Couldn’t download it. Check iCloud Drive and try again." : "In iCloud Drive")
                    .font(.footnote).foregroundStyle(.secondary)
                if sync.downloading.contains(book.id) {
                    ProgressView("Downloading…").accessibilityIdentifier("seriesDownloading-\(book.title)")
                } else {
                    Button(failed.contains(book.id) ? "Retry" : "Download") {
                        failed.remove(book.id)
                        Task {
                            guard !sync.downloading.contains(book.id) else { return }
                            do { try await sync.download(book) }
                            catch { failed.insert(book.id) }
                        }
                    }
                    .buttonStyle(.bordered).font(.subheadline.weight(.semibold))
                    .accessibilityIdentifier("seriesDownload\(suffix)-\(book.title)")
                }
            }
        }
    }
}

/// Never opened is distinct from an opened book at zero progress; Finished always wins.
private func seriesStatus(_ book: Book) -> String {
    if book.isFinished { return String(localized: "Finished") }
    if book.lastOpenedAt == nil { return String(localized: "Unread") }
    switch ReadingStatus(book).kind {
    case .finished: return String(localized: "Finished")
    case .almostDone: return String(localized: "Almost done")
    case .justStarted: return String(localized: "Just started")
    case .reading(let percent): return String(localized: "\(percent)% read")
    }
}

extension ReadingTheme {
    var seriesAccent: Color { self == .day || self == .paper ? Color(hex: "#1F7A68") : accent }
}
