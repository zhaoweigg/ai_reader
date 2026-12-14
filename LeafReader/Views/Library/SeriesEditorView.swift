import SwiftUI

/// Groups owned books into a series and orders them, from one book's menu in Library.
/// Titles that read as other volumes of the same series are offered first, in volume order,
/// with one button to add them all, so grouping takes less time than finding the next file.
struct SeriesEditorView: View {
    let bookID: UUID?
    var initialMembers: [UUID] = []
    var startsNewSeries = false
    let close: () -> Void
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.leafTheme) private var theme
    @State private var seriesID = UUID()
    @State private var name = ""
    @State private var members: [UUID] = []
    @State private var loaded = false
    @State private var pendingReview: SeriesEditReview?
    @State private var confirmsSave = false
    @State private var confirmsEnd = false
    @State private var lastRemoval: IndexSet?
    @State private var confirmedLastRemoval = false
    @State private var merging = false
    /// Always editing: every row, including ones added here, shows its remove and reorder controls.
    @State private var editMode = EditMode.active

    private var book: Book? { bookID.flatMap { library.book($0) } }
    private var existingSeries: Bool { !library.volumes(inSeries: seriesID).isEmpty }
    private var suggestions: [Book] { book.map { library.seriesSuggestions(for: $0, excluding: Set(members)) } ?? [] }
    /// Lead with ungrouped books when there is no starting book, or with the starting book's author.
    private var others: [Book] {
        let suggested = Set(suggestions.map(\.id))
        let author = book?.author ?? ""
        return library.books.filter { !members.contains($0.id) && !suggested.contains($0.id) }
            .sorted { lhs, rhs in
                if bookID == nil, (lhs.series == nil) != (rhs.series == nil) {
                    return lhs.series == nil
                }
                let left = lhs.author == author, right = rhs.author == author
                return left != right ? left : lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
    }
    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        List {
            Section {
                TextField("Series name", text: $name)
                    .onChange(of: name) { _, text in if text.count > BookSeries.nameLimit { name = String(text.prefix(BookSeries.nameLimit)) } }
                    .submitLabel(.done)
                    .accessibilityIdentifier("seriesName")
            } header: { Text("Series") }
            Section {
                ForEach(members, id: \.self) { id in
                    let volume = library.book(id), place = (members.firstIndex(of: id) ?? 0) + 1
                    HStack(spacing: 12) {
                        Text("\(place)").font(.subheadline.weight(.semibold).monospacedDigit()).foregroundStyle(theme.accent).frame(minWidth: 22)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(volume?.title ?? String(localized: "Removed book")).font(.subheadline).lineLimit(2)
                            Text(volume.map { $0.isFinished ? String(localized: "Finished") : $0.lastOpenedAt == nil ? $0.author : $0.progressLabel } ?? "")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Volume \(place), \(volume?.title ?? "Removed book")")
                    .accessibilityIdentifier("seriesVolume-\(place)")
                }
                .onMove { from, to in members.move(fromOffsets: from, toOffset: to) }
                .onDelete { offsets in
                    if existingSeries && members.count == offsets.count { lastRemoval = offsets }
                    else { members.remove(atOffsets: offsets) }
                }
            } header: {
                Text("Reading order")
            } footer: {
                Text(members.count < 2 ? "Add the other volumes you own. At the end of each one, Leaf offers the next."
                                       : "Drag to reorder. At the end of each volume, Leaf offers the next.")
            }
            if !suggestions.isEmpty {
                Section {
                    Button {
                        add(suggestions.map(\.id))
                    } label: {
                        Label(suggestions.count == 1 ? "Add the matching title" : "Add all \(suggestions.count) matching titles", systemImage: "plus.circle.fill")
                            .font(.subheadline.weight(.semibold))
                    }.accessibilityIdentifier("addSeriesSuggestions")
                    ForEach(suggestions) { candidate in candidateRow(candidate) }
                } header: { Text("Looks like the same series") }
            }
            if !others.isEmpty {
                Section { ForEach(others) { candidate in candidateRow(candidate) } } header: { Text("Your library") }
            }
            if existingSeries {
                Section {
                    if library.seriesGroupIDs.count > 1 {
                        Button("Merge series…") { merging = true }.accessibilityIdentifier("mergeSeries")
                    }
                    Button("End series", role: .destructive) { confirmsEnd = true }
                        .accessibilityIdentifier("endSeries")
                } footer: { Text("Books, notes and reading positions stay in your library.") }
            }
        }
        .environment(\.editMode, $editMode)
        .scrollContentBackground(.hidden)
        .background(theme.canvas.ignoresSafeArea())
        .navigationTitle(existingSeries ? "Series" : "New series")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: close).accessibilityIdentifier("cancelSeries") }
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { save() }
                    .fontWeight(.semibold)
                    .disabled(trimmedName.isEmpty || (members.isEmpty && !existingSeries))
                    .accessibilityIdentifier("saveSeries")
            }
        }
        .onAppear(perform: load)
        .sheet(isPresented: $merging, onDismiss: {
            if library.volumes(inSeries: seriesID).isEmpty { close() }
        }) {
            NavigationStack { SeriesMergeView(sourceID: seriesID, close: { merging = false }) }
        }
        .alert("Save series changes?", isPresented: $confirmsSave, presenting: pendingReview) { review in
            Button("Cancel", role: .cancel) { pendingReview = nil }
            Button("Save") { save(confirmed: review) }
        } message: { review in Text(seriesReviewMessage(review, destination: trimmedName)) }
        .alert("End series?", isPresented: $confirmsEnd) {
            Button("Cancel", role: .cancel) {}
            Button("End series", role: .destructive) { library.setSeries(seriesID, name: trimmedName, members: []); close() }
        } message: { Text("Books, notes and reading positions stay in your library.") }
        .alert("Remove the last member?", isPresented: Binding(get: { lastRemoval != nil }, set: { if !$0 { lastRemoval = nil } })) {
            Button("Cancel", role: .cancel) { lastRemoval = nil }
            Button("Remove", role: .destructive) {
                if let offsets = lastRemoval { members.remove(atOffsets: offsets) }
                confirmedLastRemoval = true; lastRemoval = nil
            }
        } message: { Text("Saving will end this series. Books, notes and reading positions stay in your library.") }
    }

    private func candidateRow(_ candidate: Book) -> some View {
        Button { add([candidate.id]) } label: {
            HStack(spacing: 12) {
                Image(systemName: "plus.circle").foregroundStyle(theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(candidate.title).font(.subheadline).foregroundStyle(.primary).lineLimit(2)
                    Text(candidate.series.map { String(localized: "In \($0.name)") } ?? candidate.author).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .accessibilityLabel("Add \(candidate.title)")
        .accessibilityIdentifier("addToSeries-\(candidate.title)")
    }

    /// Adds books keeping volume order: numbered titles go where their number puts them.
    private func add(_ ids: [UUID]) {
        for id in ids where !members.contains(id) {
            guard let title = library.book(id)?.title else { continue }
            if SeriesTitle.volume(title) != nil,
               let index = members.firstIndex(where: { other in library.book(other).map { SeriesTitle.order(title, $0.title) } ?? false }) {
                members.insert(id, at: index)
            } else { members.append(id) }
        }
        // A List gives rows inserted while it is editing no remove or reorder controls; turning
        // editing off and on again gives every row its controls.
        editMode = .inactive
        Task { @MainActor in try? await Task.sleep(for: .milliseconds(60)); editMode = .active }
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        if let series = book?.series, !startsNewSeries {
            seriesID = series.id; name = library.seriesName(for: series.id)
            members = library.volumes(inSeries: series.id).map(\.id)
        } else {
            // A new series starts with this book, named after its title without the volume number.
            members = initialMembers.isEmpty ? book.map { [$0.id] } ?? [] : initialMembers
            let title = (members.first.flatMap { library.book($0)?.title } ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let stem = SeriesTitle.volume(title) == nil ? title : SeriesTitle.displayStem(title)
            name = String(stem.prefix(BookSeries.nameLimit))
        }
    }

    private func save(confirmed: SeriesEditReview? = nil) {
        let review = library.seriesEditReview(seriesID, members: members)
        let needsReview = !review.moves.isEmpty || (review.endsSeries && !confirmedLastRemoval)
        if needsReview && confirmed != review {
            pendingReview = review
            confirmsSave = true
            return
        }
        library.setSeries(seriesID, name: trimmedName, members: members)
        pendingReview = nil; close()
    }
}
