import SwiftUI

struct SavedPassageSearchResults: View {
    @Environment(\.leafTheme) private var theme
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var sync: ICloudSync
    let search: SavedPassageSearch
    let onOpen: (UUID, String) -> Void
    let onExport: (Book) -> Void
    @State private var unavailableTitle: String?

    var body: some View {
        let groups = search.groups(in: library.books)
        if groups.isEmpty {
            ContentUnavailableView("No saved passages found", systemImage: "magnifyingglass",
                                   description: Text("Try words from a highlight, written note, or book title."))
                .accessibilityIdentifier("savedSearchNoResults")
        } else {
            List {
                ForEach(groups) { group in
                    let needsDownload = !library.isDownloaded(group.book)
                    let downloading = sync.downloading.contains(group.id)
                    Section {
                        ForEach(group.hits) { hit in
                            Button {
                                if needsDownload && !sync.isConnected { unavailableTitle = group.book.title }
                                else { onOpen(group.id, hit.locator) }
                            } label: {
                                HStack(alignment: .center, spacing: 12) {
                                    VStack(alignment: .leading, spacing: 5) {
                                        if hit.source == .note {
                                            Text("Written note").font(.caption.weight(.semibold)).foregroundStyle(theme.accent)
                                        } else if hit.source == .bookmark {
                                            Text("Bookmark").font(.caption.weight(.semibold)).foregroundStyle(theme.accent)
                                        }
                                        Text(hit.excerpt.attributed).foregroundStyle(.primary)
                                            .fixedSize(horizontal: false, vertical: true)
                                        if !hit.location.isEmpty { Text(hit.location).font(.caption).foregroundStyle(.secondary) }
                                    }
                                    Spacer(minLength: 0)
                                    if downloading { ProgressView().accessibilityHidden(true) }
                                    else { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary).accessibilityHidden(true) }
                                }
                                .padding(.vertical, 4)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(downloading)
                            .accessibilityValue(downloading ? "Downloading book" : needsDownload ? "Book needs downloading" : "")
                            .accessibilityIdentifier("savedSearchResult-\(group.book.title)")
                        }
                        if !group.book.annotations.isEmpty {
                            BookmarkExportButton(book: group.book, onExport: onExport)
                        }
                    } header: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(group.title.attributed).accessibilityAddTraits(.isHeader)
                            if downloading { Text("Downloading book…").font(.caption) }
                            else if needsDownload {
                                Label("Needs download", systemImage: "icloud.and.arrow.down")
                                    .font(.caption).accessibilityIdentifier("savedSearchNeedsDownload-\(group.book.title)")
                            }
                        }.textCase(nil)
                    }.listRowBackground(theme.surface)
                }
            }
            .leafFormStyle()
            .scrollDismissesKeyboard(.interactively)
            .alert("Book needs downloading", isPresented: Binding(get: { unavailableTitle != nil }, set: { if !$0 { unavailableTitle = nil } })) {
                Button("OK") { unavailableTitle = nil }
            } message: {
                Text("Download \(unavailableTitle ?? "this book") before opening this saved passage.")
            }
        }
    }
}

struct BookmarkExportButton: View {
    let book: Book
    let onExport: (Book) -> Void

    var body: some View {
        Button { onExport(book) } label: { Label("Export", systemImage: "square.and.arrow.up") }
            .accessibilityLabel("Export highlights and notes for \(book.title)")
            .accessibilityIdentifier("libraryExportAnnotations-\(book.title)")
    }
}

private extension SavedPassageSearch.Excerpt {
    var attributed: AttributedString {
        var result = AttributedString(before)
        var emphasis = AttributedString(match)
        emphasis.inlinePresentationIntent = .stronglyEmphasized
        result.append(emphasis)
        result.append(AttributedString(after))
        return result
    }
}
