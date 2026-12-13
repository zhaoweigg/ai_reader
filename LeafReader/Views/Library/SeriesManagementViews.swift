import SwiftUI

/// A book joins an existing UUID, or starts a draft in the same editor used by Edit.
struct SeriesPickerView: View {
    let bookID: UUID
    let close: () -> Void
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.leafTheme) private var theme
    @State private var destination: UUID?
    @State private var moveReview: SeriesEditReview?
    @State private var confirmsMove = false

    var body: some View {
        List {
            if let book = library.book(bookID), let old = book.series {
                Section { Text("Currently in \(library.seriesChoiceLabel(old.id))") }
            }
            Section {
                NavigationLink {
                    SeriesEditorView(bookID: bookID, startsNewSeries: true, close: close)
                } label: { Label("New series", systemImage: "plus") }
                .accessibilityIdentifier("newSeries")
            }
            Section("Your series") {
                ForEach(library.seriesGroupIDs, id: \.self) { id in
                    Button { choose(id) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(library.seriesName(for: id)).foregroundStyle(.primary)
                            Text(library.volumes(inSeries: id).first?.title ?? "")
                                .font(.caption).foregroundStyle(theme.foreground.opacity(0.72))
                            if library.book(bookID)?.series?.id == id { Text("Current series").font(.caption) }
                        }
                    }
                    .disabled(library.book(bookID)?.series?.id == id)
                    .accessibilityIdentifier("pickSeries-\(id)")
                }
            }
        }
        .leafFormStyle()
        .navigationTitle("Add to a series")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: close) } }
        .alert("Move book?", isPresented: $confirmsMove, presenting: moveReview) { review in
            Button("Cancel", role: .cancel) { destination = nil; moveReview = nil }
            Button("Move") { if let destination { choose(destination, confirmed: review) } }
        } message: { review in
            Text(seriesReviewMessage(review, destination: destination.map { library.seriesChoiceLabel($0) } ?? "Series"))
        }
    }

    private func choose(_ id: UUID, confirmed: SeriesEditReview? = nil) {
        guard library.book(bookID) != nil, !library.volumes(inSeries: id).isEmpty else { return }
        let members = SeriesMergePreview.appendingUnique(library.volumes(inSeries: id).map(\.id), [bookID])
        let review = library.seriesEditReview(id, members: members)
        if review.requiresConfirmation && review != confirmed {
            destination = id; moveReview = review; confirmsMove = true
        } else {
            library.setSeries(id, name: library.seriesName(for: id), members: members)
            moveReview = nil; close()
        }
    }
}

/// Used by the empty Series index as well as its optional grouping suggestions.
struct SeriesCreationView: View {
    var initialMembers: [UUID] = []
    let close: () -> Void
    var body: some View {
        SeriesEditorView(bookID: nil, initialMembers: initialMembers, startsNewSeries: true, close: close)
    }
}

struct SeriesGroupingSuggestions: View {
    @EnvironmentObject private var library: LibraryStore
    @State private var suggestion: SeriesSuggestion?
    var body: some View {
        ForEach(library.ungroupedSeriesSuggestions) { group in
            Button("Group \(group.name)…") { suggestion = group }
                .accessibilityIdentifier("groupSeries-\(group.id)")
        }
        .sheet(item: $suggestion) { group in
            NavigationStack { SeriesCreationView(initialMembers: group.members, close: { suggestion = nil }) }
        }
    }
}

struct SeriesMergeView: View {
    let sourceID: UUID
    let close: () -> Void
    @EnvironmentObject private var library: LibraryStore
    @State private var destinationID: UUID?
    @State private var preview: SeriesMergePreview?
    @State private var refreshed = false
    @State private var loaded = false

    var body: some View {
        List {
            Section {
                Text("Keep the destination’s name and reading order, then append the books from \(library.seriesChoiceLabel(sourceID)).")
                    .font(.subheadline)
                Picker("Merge into", selection: $destinationID) {
                    Text("Choose a series").tag(UUID?.none)
                    ForEach(library.seriesGroupIDs.filter { $0 != sourceID }, id: \.self) { id in
                        Text(library.seriesChoiceLabel(id)).tag(Optional(id))
                    }
                }
                .accessibilityIdentifier("mergeDestination")
            } header: { Text("Destination") }
            if refreshed {
                Section { Text("The series changed. Review the refreshed preview before merging.").foregroundStyle(.secondary) }
            }
            if let preview {
                Section {
                    ForEach(Array(preview.members.enumerated()), id: \.element) { index, id in
                        HStack {
                            Text("\(index + 1)").monospacedDigit().foregroundStyle(.secondary)
                            Text(library.book(id)?.title ?? String(localized: "Removed book"))
                        }
                    }
                } header: { Text("\(preview.name) · Order in your library") }
                footer: { Text("Books, notes and reading positions stay in your library.") }
                .accessibilityIdentifier("mergePreview")
            } else if destinationID != nil {
                Text("This series is no longer available. Choose another destination.")
            }
        }
        .leafFormStyle()
        .navigationTitle("Merge series")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: close).accessibilityIdentifier("cancelSeriesMerge") }
            ToolbarItem(placement: .confirmationAction) {
                Button("Merge") {
                    guard let preview else { return }
                    switch library.mergeSeries(preview) {
                    case .merged: close()
                    case .refreshed(let fresh): self.preview = fresh; refreshed = true
                    }
                }
                .disabled(preview == nil)
                .accessibilityIdentifier("confirmSeriesMerge")
            }
        }
        .onAppear {
            guard !loaded else { return }; loaded = true
            let matches = library.matchingSeries(to: sourceID)
            if matches.count == 1 { destinationID = matches[0]; updatePreview() }
        }
        .onChange(of: destinationID) { _, _ in refreshed = false; updatePreview() }
    }

    private func updatePreview() { preview = destinationID.flatMap { library.mergePreview(source: sourceID, into: $0) } }
}

func seriesReviewMessage(_ review: SeriesEditReview, destination: String) -> String {
    var lines = review.moves.map { move in
        let oldGroup = move.oldGroupFirstTitle.map { "\(move.oldGroupName) · \($0)" } ?? move.oldGroupName
        return String(localized: "Move \(move.title) from \(oldGroup) to \(destination).")
            + (move.endsOldGroup ? " " + String(localized: "This ends \(oldGroup) because no books remain.") : "")
    }
    if review.endsSeries { lines.append(String(localized: "Removing the last member ends this series.")) }
    lines.append(String(localized: "Books, notes and reading positions stay in your library."))
    return lines.joined(separator: "\n\n")
}
