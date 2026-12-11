import SwiftUI

/// Groups owned books into a series and orders them, from one book's menu in Library.
/// Titles that read as other volumes of the same series are offered first, in volume order,
/// with one button to add them all, so grouping takes less time than finding the next file.
struct SeriesEditorView: View {
    let bookID: UUID
    let close: () -> Void
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.leafTheme) private var theme
    @State private var seriesID = UUID()
    @State private var name = ""
    @State private var members: [UUID] = []
    @State private var loaded = false
    /// Always editing: every row, including ones added here, shows its remove and reorder controls.
    @State private var editMode = EditMode.active

    private var book: Book? { library.book(bookID) }
    private var suggestions: [Book] { book.map { library.seriesSuggestions(for: $0, excluding: Set(members)) } ?? [] }
    /// Everything else in the library, the same author first.
    private var others: [Book] {
        let suggested = Set(suggestions.map(\.id))
        let author = book?.author ?? ""
        return library.books.filter { !members.contains($0.id) && !suggested.contains($0.id) }
            .sorted { lhs, rhs in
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
                            Text(volume?.title ?? "Removed book").font(.subheadline).lineLimit(2)
                            Text(volume.map { $0.isFinished ? "Finished" : $0.lastOpenedAt == nil ? $0.author : $0.progressLabel } ?? "")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Volume \(place), \(volume?.title ?? "Removed book")")
                    .accessibilityIdentifier("seriesVolume-\(place)")
                }
                .onMove { from, to in members.move(fromOffsets: from, toOffset: to) }
                .onDelete { offsets in members.remove(atOffsets: offsets) }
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
            if book?.series != nil {
                Section {
                    Button("End this series", role: .destructive) { library.setSeries(seriesID, name: trimmedName, members: []); close() }
                        .accessibilityIdentifier("endSeries")
                } footer: { Text("The books stay in your library.") }
            }
        }
        .environment(\.editMode, $editMode)
        .scrollContentBackground(.hidden)
        .background(theme.canvas.ignoresSafeArea())
        .navigationTitle(book?.series == nil ? "New series" : "Series")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: close).accessibilityIdentifier("cancelSeries") }
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { library.setSeries(seriesID, name: trimmedName, members: members); close() }
                    .fontWeight(.semibold)
                    .disabled(trimmedName.isEmpty || members.isEmpty)
                    .accessibilityIdentifier("saveSeries")
            }
        }
        .onAppear(perform: load)
    }

    private func candidateRow(_ candidate: Book) -> some View {
        Button { add([candidate.id]) } label: {
            HStack(spacing: 12) {
                Image(systemName: "plus.circle").foregroundStyle(theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(candidate.title).font(.subheadline).foregroundStyle(.primary).lineLimit(2)
                    Text(candidate.series.map { "In \($0.name)" } ?? candidate.author).font(.caption).foregroundStyle(.secondary).lineLimit(1)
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
        guard !loaded, let book else { return }
        loaded = true
        if let series = book.series {
            seriesID = series.id
            name = library.seriesGroup(series.id)?.name ?? series.name
            members = library.volumes(inSeries: series.id).map(\.id)
        } else {
            // A new series starts with this book, named after its title without the volume number.
            members = [book.id]
            let title = book.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let stem = SeriesTitle.volume(title) == nil ? title : SeriesTitle.displayStem(title)
            name = String(stem.prefix(BookSeries.nameLimit))
        }
    }
}
